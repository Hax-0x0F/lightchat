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

    public init(cookies: [String: String], dataDirectory: URL? = nil, encryptedChats: Bool = true,
                logFile: URL? = nil, debugLogging: Bool = false) {
        self.cookies = cookies
        self.dataDirectory = dataDirectory
        self.encryptedChats = encryptedChats
        self.logFile = logFile
        self.debugLogging = debugLogging
    }

    enum CodingKeys: String, CodingKey {
        case cookies
        case dataDirectory = "data_dir"
        case encryptedChats = "e2ee"
        case logFile = "log_path"
        case debugLogging = "debug"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(cookies, forKey: .cookies)
        try c.encodeIfPresent(dataDirectory?.path, forKey: .dataDirectory)
        try c.encode(encryptedChats, forKey: .encryptedChats)
        try c.encodeIfPresent(logFile?.path, forKey: .logFile)
        try c.encode(debugLogging, forKey: .debugLogging)
    }
}

public struct SessionStartError: Error, Equatable, CustomStringConvertible {
    public let description: String
}

/// One running Messenger account. Events arrive on `events` until `.stopped`,
/// which is always the last one; then the stream finishes.
public final class Session: Sendable {
    public let events: AsyncStream<Event>
    private let handle: Int64
    private let sink: Unmanaged<EventSink>
    private let stopped = Mutex(false)

    public init(configuration: SessionConfiguration) throws {
        let (stream, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .unbounded)
        let sink = Unmanaged.passRetained(EventSink(continuation: continuation))
        let json = String(decoding: try JSONEncoder().encode(configuration), as: UTF8.self)
        var errorOut: UnsafeMutablePointer<CChar>?
        let handle = json.withCString { config in
            lc_start(UnsafeMutablePointer(mutating: config), eventCallback, sink.toOpaque(), &errorOut)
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

/// Receives events from Go threads. The continuation is thread-safe.
final class EventSink: Sendable {
    let continuation: AsyncStream<Event>.Continuation

    init(continuation: AsyncStream<Event>.Continuation) {
        self.continuation = continuation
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
