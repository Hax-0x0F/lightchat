// lightcore-probe runs a real session through LightCore with the spike's saved
// login and reports what arrived and how much memory the process holds. It
// prints counts and kinds only, never message text or cookies.
//
//   swift run lightcore-probe [seconds]
import Darwin
import Foundation
import LightCore

let seconds = CommandLine.arguments.dropFirst().first.flatMap(Double.init) ?? 60
let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("lightchat-spike", isDirectory: true)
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
    debugLogging: ProcessInfo.processInfo.environment["LIGHTCORE_DEBUG"] == "1"))
let started = Date()
print(String(format: "started, footprint %.0f MB", footprintMB()))

Task {
    try? await Task.sleep(for: .seconds(seconds))
    print(String(format: "after %.0f s, footprint %.0f MB; stopping", seconds, footprintMB()))
    session.stop()
}

var counts: [String: Int] = [:]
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
        print(t, "message in \(m.encrypted ? "encrypted" : "plain") chat\(m.undecryptable ? ", undecryptable" : "")")
    case .unpinned: print(t, "unpinned")
    case .connected, .encryptedConnected, .stopped: print(t, event.kind.rawValue)
    case .disconnected, .error: print(t, event.kind.rawValue + ":", event.error ?? "")
    case .unknown: print(t, "unknown event")
    }
}
print("events:", counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
