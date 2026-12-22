// lightcore-probe runs a real session through LightCore with the spike's saved
// login and reports what arrived and how much memory the process holds. It
// prints counts and kinds only, never message text, cookies or the PIN.
//
//   swift run lightcore-probe [seconds]
//   swift run lightcore-probe [seconds] --history-pin
//   swift run lightcore-probe [seconds] --download
//
// It counts the attachments of the messages by kind. --download also fetches
// the first photo of a plain chat, of an encrypted chat and of the restored
// history, each with its thumbnail, and prints the size and the result. The
// photos are not saved.
//
// --history-pin restores encrypted history: when core asks for the history
// PIN, the probe reads it from the terminal without echo and sends it once.
// It uses only the encryption device the spike registered; without one it
// stops instead of registering a new device. The history device is kept in
// the login Keychain under the service lightcore-probe.history-device, apart
// from the app's item; later runs restore with it without the PIN.
import Darwin
import Foundation
import ImageIO
import LightCore

let arguments = CommandLine.arguments.dropFirst()
let historyMode = arguments.contains("--history-pin")
let downloadMode = arguments.contains("--download")
let seconds = arguments.lazy.compactMap(Double.init).first ?? (historyMode ? 300 : 60)
let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("lightchat-spike", isDirectory: true)
if historyMode && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("e2ee.db").path) {
    print("no encryption device in \(dir.path); run scripts/spike.sh run -e2ee first")
    exit(2)
}
let cookies = try JSONDecoder().decode([String: String].self,
                                       from: Data(contentsOf: dir.appendingPathComponent("cookies.json")))

func footprintMB() -> Double {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return result == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

let session = try Session(configuration: SessionConfiguration(
    cookies: cookies, dataDirectory: dir, encryptedChats: true,
    logFile: dir.appendingPathComponent("lightcore-probe.log"),
    debugLogging: ProcessInfo.processInfo.environment["LIGHTCORE_DEBUG"] == "1",
    allowsNewDevice: !historyMode,
    historyDeviceKeychain: HistoryDeviceKeychain(service: "lightcore-probe.history-device")))
let started = Date()
print(String(format: "started, footprint %.0f MB", footprintMB()))

Task {
    try? await Task.sleep(for: .seconds(seconds))
    print(String(format: "after %.0f s, footprint %.0f MB; stopping", seconds, footprintMB()))
    session.stop()
}

/// Reads the history PIN from the terminal with echo off and sends it once.
/// Runs off the event loop, since reading blocks.
func askForPIN() {
    Thread.detachNewThread {
        var buffer = [CChar](repeating: 0, count: 16)
        defer { buffer.withUnsafeMutableBufferPointer { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        guard readpassphrase("History PIN (6 digits, Enter to skip): ", &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
            print("could not read from the terminal; skipped")
            return
        }
        guard buffer[0] != 0 else {
            print("skipped")
            return
        }
        do {
            try buffer.withUnsafeBufferPointer { try session.restoreHistory(pin: String(cString: $0.baseAddress!)) }
        } catch {
            print("restore did not start:", error)
        }
    }
}

/// Downloads both parts of a photo and prints sizes and results only.
func download(_ photo: Attachment, from source: String) async {
    for (part, name) in [(Attachment.Part.full, "full"), (.thumbnail, "thumbnail")] {
        guard photo.has(part) else {
            print("download: photo of \(source), \(name): Meta sent none")
            continue
        }
        do {
            let data = try await session.download(photo, part)
            let image = CGImageSourceCreateWithData(data as CFData, nil)
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            let pixels = image.map { "\($0[kCGImagePropertyPixelWidth] ?? 0) x \($0[kCGImagePropertyPixelHeight] ?? 0) pixels" }
            print("download: photo of \(source), \(name): \(data.count) bytes, \(pixels ?? "not a readable image")")
        } catch {
            print("download: photo of \(source), \(name): failed, \(error)")
        }
    }
}

var attachmentCounts: [String: Int] = [:]
var downloadedFrom = Set<String>()
var counts: [String: Int] = [:]
var restoredMessages = 0
var restoredChats = Set<String>()
for await event in session.events {
    counts[event.kind.rawValue, default: 0] += 1
    let t = String(format: "%5.1fs", Date().timeIntervalSince(started))
    switch event.kind {
    case .account: print(t, "account ok")
    case .threads:
        let th = event.chats
        print(t, "threads: \(th.count), encrypted \(th.filter(\.encrypted).count), direct \(th.filter { $0.kind == .direct }.count), group \(th.filter { $0.kind == .group }.count), unnamed \(th.filter { $0.name.isEmpty }.count)")
        let kinds = Dictionary(grouping: th.compactMap { $0.preview?.kind.rawValue }, by: { $0 }).mapValues(\.count)
        print(t, "  previews: \(th.filter { $0.preview != nil }.count) \(kinds.sorted { $0.key < $1.key }), encrypted with preview \(th.filter { $0.encrypted && $0.preview != nil }.count), with participants \(th.filter { !$0.participants.isEmpty }.count), participants per chat \(th.map(\.participants.count)), unnamed participants \(th.flatMap(\.participants).filter { $0.name.isEmpty }.count)")
    case .message:
        let m = event.message!
        let source = m.history ? "restored history" : m.encrypted ? "an encrypted chat" : "a plain chat"
        for a in m.attachments {
            attachmentCounts[a.kind.rawValue + (a.isViewOnce ? " (view once)" : ""), default: 0] += 1
            if downloadMode, a.kind == .photo, a.has(.full), downloadedFrom.insert(source).inserted {
                Task { await download(a, from: source) }
            }
        }
        if m.history {
            restoredMessages += 1
            restoredChats.insert(m.threadID)
        } else {
            print(t, "message in \(m.encrypted ? "encrypted" : "plain") chat\(m.undecryptable ? ", undecryptable" : "")")
        }
    case .unknown: print(t, "unknown event")
    case .history:
        guard let h = event.history else {
            print(t, "history event without a state")
            continue
        }
        switch h.state {
        case .needsPIN:
            print(t, "history: needs the PIN")
            if historyMode { askForPIN() }
        case .restored:
            print(t, String(format: "history: restored %d messages in %d chats; %d restored messages arrived in %d chats; footprint %.0f MB",
                            h.messages, h.chats, restoredMessages, restoredChats.count, footprintMB()))
        case .wrongPIN:
            print(t, "history: wrong PIN, attempts remaining \(h.attemptsRemaining.map(String.init) ?? "unknown"); not retried")
        default:
            print(t, "history: \(h.state.rawValue)" + (event.error.map { ": " + $0 } ?? ""))
        }
    case .unpinned: print(t, "unpinned")
    case .connected, .encryptedConnected, .stopped: print(t, event.kind.rawValue)
    case .disconnected, .error: print(t, event.kind.rawValue + ":", event.error ?? "")
    }
}
if historyMode { print("restored messages: \(restoredMessages) in \(restoredChats.count) chats") }
print("attachments:", attachmentCounts.isEmpty ? "none" : attachmentCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
print("events:", counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
