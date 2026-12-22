import Synchronization
import CLightCore
import Foundation

/// What a session needs to start. `cookies` are the Facebook session cookies
/// from the login web view; `dataDirectory` keeps the encryption device store.
public struct SessionConfiguration: Encodable, Sendable {
    public var cookies: [String: String]
    public var dataDirectory: URL?
    public var encryptedChats: Bool
    public var logFile: URL?
    public var debugLogging: Bool
    /// Whether core may register a new encryption device when
    /// `dataDirectory` holds none. Checks against a real account turn it off.
    public var allowsNewDevice: Bool
    /// Where the history device's keys are kept, one item per account
    /// (`c_user`). Not sent to core as such: `Session` reads the item and saves
    /// what core hands back.
    public var historyDeviceKeychain: HistoryDeviceKeychain

    public init(cookies: [String: String], dataDirectory: URL? = nil, encryptedChats: Bool = true,
                logFile: URL? = nil, debugLogging: Bool = false, allowsNewDevice: Bool = true,
                historyDeviceKeychain: HistoryDeviceKeychain = .standard) {
        self.cookies = cookies
        self.dataDirectory = dataDirectory
        self.encryptedChats = encryptedChats
        self.logFile = logFile
        self.debugLogging = debugLogging
        self.allowsNewDevice = allowsNewDevice
        self.historyDeviceKeychain = historyDeviceKeychain
    }

    /// The account the history device item belongs to.
    var historyDeviceAccount: String { cookies["c_user"] ?? "" }

    enum CodingKeys: String, CodingKey {
        case cookies
        case dataDirectory = "data_dir"
        case encryptedChats = "e2ee"
        case logFile = "log_path"
        case debugLogging = "debug"
        case noNewDevice = "no_new_device"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(cookies, forKey: .cookies)
        try c.encodeIfPresent(dataDirectory?.path, forKey: .dataDirectory)
        try c.encode(encryptedChats, forKey: .encryptedChats)
        try c.encodeIfPresent(logFile?.path, forKey: .logFile)
        try c.encode(debugLogging, forKey: .debugLogging)
        if !allowsNewDevice { try c.encode(true, forKey: .noNewDevice) }
    }
}

/// What `lc_start` gets: the configuration and the stored history device, read
/// from the Keychain only when encrypted chats are on. A read that fails is
/// passed on as text, so core refuses to add a second history device.
struct StartConfiguration: Encodable {
    let configuration: SessionConfiguration
    var historyDevice: Data?
    var historyDeviceError: String?

    init(_ configuration: SessionConfiguration) {
        self.configuration = configuration
        guard configuration.encryptedChats else { return }
        do {
            historyDevice = try configuration.historyDeviceKeychain.load(account: configuration.historyDeviceAccount)
        } catch {
            historyDeviceError = error.description
        }
    }

    enum CodingKeys: String, CodingKey {
        case historyDevice = "history_device"
        case historyDeviceError = "history_device_error"
    }

    func encode(to encoder: any Encoder) throws {
        try configuration.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(historyDevice, forKey: .historyDevice) // base64, as Go decodes []byte
        try c.encodeIfPresent(historyDeviceError, forKey: .historyDeviceError)
    }
}

public struct SessionStartError: Error, Equatable, CustomStringConvertible {
    public let description: String
}

/// Why a message was not sent: core's text, in English, for the log; the app
/// words its own message.
public struct SendError: Error, Equatable, CustomStringConvertible {
    public let description: String

    public init(description: String) {
        self.description = description
    }
}

/// Why a chat was not marked read on Meta: core's text, in English, for the
/// log. The person is not told.
public struct MarkReadError: Error, Equatable, CustomStringConvertible {
    public let description: String

    public init(description: String) {
        self.description = description
    }
}

/// A message the person has read (`ReadMessage` in core/session/read.go). Core
/// keeps no messages, so the app passes back what it read.
public struct ReadMessage: Encodable, Sendable, Equatable {
    public let id: String
    public let senderID: String
    public let timestamp: Date

    public init(_ message: Message) {
        id = message.id
        senderID = message.senderID
        timestamp = message.timestamp
    }

    enum CodingKeys: String, CodingKey {
        case id
        case senderID = "sender_id"
        case timestamp = "timestamp_ms"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(senderID, forKey: .senderID)
        // Rounded: a time decoded from milliseconds must give the same ones back.
        try c.encode(Int64((timestamp.timeIntervalSince1970 * 1000).rounded()), forKey: .timestamp)
    }
}

/// Why restoring encrypted history did not start. Once it starts, the
/// outcome, a wrong PIN included, arrives as an event with `history` set.
public enum RestoreHistoryError: Error, Equatable, CustomStringConvertible {
    /// The history PIN is six digits; nothing was sent to Meta.
    case invalidPIN
    /// Encrypted chats are not connected yet, or are turned off.
    case noEncryptionDevice
    /// A restore is already running.
    case busy
    /// This Mac already has a history device; core restores on each start.
    case alreadyRestored
    /// Core's text, in English, for the log.
    case failed(String)

    public var description: String {
        switch self {
        case .invalidPIN: "invalid history PIN"
        case .noEncryptionDevice: "no encryption device"
        case .busy: "already restoring"
        case .alreadyRestored: "already restored"
        case .failed(let message): message
        }
    }
}

/// One running Messenger account. Events arrive on `events` until `.stopped`,
/// which is always the last one; then the stream finishes.
public final class Session: Sendable {
    public let events: AsyncStream<Event>
    private let handle: Int64
    private let sink: Unmanaged<EventSink>
    private let stopped = Mutex(false)
    private let downloads = DownloadQueue()

    public init(configuration: SessionConfiguration) throws {
        let (stream, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .unbounded)
        let sink = Unmanaged.passRetained(EventSink(
            continuation: continuation,
            keychain: configuration.historyDeviceKeychain,
            account: configuration.historyDeviceAccount))
        let json = String(decoding: try JSONEncoder().encode(StartConfiguration(configuration)), as: UTF8.self)
        var errorOut: UnsafeMutablePointer<CChar>?
        let handle = json.withCString { config in
            lc_start(UnsafeMutablePointer(mutating: config), eventCallback, storeCallback, sink.toOpaque(), &errorOut)
        }
        guard handle != 0 else {
            let message = errorOut.map { String(cString: $0) } ?? "lightcore did not start"
            if let errorOut { lc_free(errorOut) }
            continuation.finish()
            sink.release()
            throw SessionStartError(description: message)
        }
        self.events = stream
        self.handle = handle
        self.sink = sink
    }

    /// Sends a text message to the chat with `chatID` and returns it as Meta
    /// confirmed it. The same message later arrives on `events` again with the
    /// same `id`; show it once. Takes as long as Meta needs to answer, up to
    /// about 45 seconds.
    public func send(_ text: String, to chatID: String) async throws -> Message {
        let handle = handle
        return try await Task.detached { try Session.send(text, to: chatID, handle: handle) }.value
    }

    static func send(_ text: String, to chatID: String, handle: Int64) throws -> Message {
        var errorOut: UnsafeMutablePointer<CChar>?
        let result = chatID.withCString { chat in
            text.withCString { body in
                lc_send(handle, UnsafeMutablePointer(mutating: chat), UnsafeMutablePointer(mutating: body), &errorOut)
            }
        }
        guard let result else {
            let message = errorOut.map { String(cString: $0) } ?? "lightcore did not send the message"
            if let errorOut { lc_free(errorOut) }
            throw SendError(description: message)
        }
        defer { lc_free(result) }
        return try JSONDecoder().decode(Message.self, from: Data(String(cString: result).utf8))
    }

    /// Tells Meta that the chat with `chatID` has been read, which the other
    /// participants see. `messages` are the ones read; pass none for a chat no
    /// message of which is held, and core takes its last activity. Takes as
    /// long as Meta needs to answer, up to about 45 seconds.
    public func markRead(_ messages: [ReadMessage], in chatID: String) async throws {
        let handle = handle
        // The call blocks while it waits for Meta. Several can run at once, so
        // they stay off Swift's cooperative threads.
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try Session.markRead(messages, in: chatID, handle: handle) })
            }
        }
    }

    static func markRead(_ messages: [ReadMessage], in chatID: String, handle: Int64) throws {
        let json = String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
        var errorOut: UnsafeMutablePointer<CChar>?
        let result = chatID.withCString { chat in
            json.withCString { list in
                lc_mark_read(handle, UnsafeMutablePointer(mutating: chat), UnsafeMutablePointer(mutating: list), &errorOut)
            }
        }
        guard result != 0 else { return }
        let message = errorOut.map { String(cString: $0) } ?? "lightcore did not mark the chat read"
        if let errorOut { lc_free(errorOut) }
        throw MarkReadError(description: message)
    }

    /// Downloads the full photo of an attachment, or its thumbnail. The
    /// attachment may come from an event or from a store. Four downloads run at
    /// once and the others wait; stopping the session ends all of them.
    /// Cancelling the task drops a download that still waits, and lets one that
    /// runs finish. Core keeps nothing: the returned `Data` is the only copy.
    public func download(_ attachment: Attachment, _ part: Attachment.Part = .full) async throws(DownloadError) -> Data {
        let handle = handle
        return try await downloads.run { () throws(DownloadError) in
            try Session.download(attachment, part, handle: handle)
        }
    }

    /// Starts restoring encrypted history with the history PIN and returns at
    /// once. Progress and the outcome arrive on `events` with `history` set, and
    /// restored messages as `.message` with `history` set. Core sends the PIN
    /// to Meta once and never keeps or logs it.
    public func restoreHistory(pin: String) throws(RestoreHistoryError) {
        try Session.restoreHistory(pin: pin, handle: handle)
    }

    static func restoreHistory(pin: String, handle: Int64) throws(RestoreHistoryError) {
        var errorOut: UnsafeMutablePointer<CChar>?
        let result = pin.withCString { lc_restore_history(handle, UnsafeMutablePointer(mutating: $0), &errorOut) }
        let message = errorOut.map { String(cString: $0) } ?? "lightcore did not restore history"
        if let errorOut { lc_free(errorOut) }
        switch Int(result) {
        case LC_HISTORY_STARTED: return
        case LC_HISTORY_INVALID_PIN: throw .invalidPIN
        case LC_HISTORY_NO_DEVICE: throw .noEncryptionDevice
        case LC_HISTORY_BUSY: throw .busy
        case LC_HISTORY_RESTORED: throw .alreadyRestored
        default: throw .failed(message)
        }
    }

    /// Disconnects and waits until the last event was delivered. Safe to call twice.
    public func stop() {
        let first = stopped.withLock { done in
            defer { done = true }
            return !done
        }
        if first { lc_stop(handle) }
    }

    deinit {
        stop()
        sink.release()
    }
}

/// Receives events and history device items from Go threads. The
/// continuation and the Keychain are thread-safe.
final class EventSink: Sendable {
    let continuation: AsyncStream<Event>.Continuation
    let keychain: HistoryDeviceKeychain
    let account: String

    init(continuation: AsyncStream<Event>.Continuation, keychain: HistoryDeviceKeychain, account: String) {
        self.continuation = continuation
        self.keychain = keychain
        self.account = account
    }

    /// Saves the history device item core handed over, or deletes it for nil.
    /// Returns 0 on success, else the Keychain status, which core reports.
    func store(_ item: Data?) -> Int32 {
        do {
            if let item {
                try keychain.save(item, account: account)
            } else {
                try keychain.delete(account: account)
            }
            return 0
        } catch {
            return error.status == 0 ? -1 : error.status
        }
    }

    func receive(_ json: String) {
        guard let event = try? JSONDecoder().decode(Event.self, from: Data(json.utf8)) else { return }
        continuation.yield(event)
        if event.kind == .stopped { continuation.finish() }
    }
}

private let eventCallback: lc_event_cb = { context, json in
    guard let context, let json else { return }
    Unmanaged<EventSink>.fromOpaque(context).takeUnretainedValue().receive(String(cString: json))
}

/// Core's bytes are wrapped without a copy: they are valid during the call,
/// which is as long as the Keychain needs them, and core clears them after.
let storeCallback: lc_store_cb = { context, bytes, count in
    guard let context else { return -1 }
    let sink = Unmanaged<EventSink>.fromOpaque(context).takeUnretainedValue()
    guard let bytes else { return sink.store(nil) }
    return sink.store(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: count, deallocator: .none))
}
