import Foundation

/// One thing that happened in a session, decoded from the JSON that
/// core/session/event.go defines. Unknown event types decode as `.unknown`, so
/// a newer core never breaks an older app.
public struct Event: Decodable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case account
        case threads
        case message
        case unpinned
        case connected
        case encryptedConnected = "encrypted_connected"
        case disconnected
        case error
        case stopped
        case unknown
    }

    public let kind: Kind
    public let account: Account?
    /// The full chat list; each `.threads` event replaces the previous one.
    public let chats: [Chat]
    public let message: Message?
    /// The chat an `.unpinned` event is about.
    public let threadID: String?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case type, account, threads, message, error
        case threadID = "thread_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = Kind(rawValue: try c.decode(String.self, forKey: .type)) ?? .unknown
        account = try c.decodeIfPresent(Account.self, forKey: .account)
        chats = try c.decodeIfPresent([Chat].self, forKey: .threads) ?? []
        message = try c.decodeIfPresent(Message.self, forKey: .message)
        threadID = try c.decodeIfPresent(String.self, forKey: .threadID)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct Account: Decodable, Sendable, Equatable {
    public let id: String
    public let name: String
}

/// A chat in the chat list; core calls it a thread (`core/session/event.go`).
public struct Chat: Decodable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Decodable, Sendable {
        case direct, group, other
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let encrypted: Bool
    public let lastActivity: Date

    enum CodingKeys: String, CodingKey {
        case id, name, kind, encrypted
        case lastActivity = "last_activity_ms"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .other
        encrypted = try c.decode(Bool.self, forKey: .encrypted)
        lastActivity = Date(milliseconds: try c.decode(Int64.self, forKey: .lastActivity))
    }
}

public struct Message: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let threadID: String
    public let senderID: String
    public let text: String
    public let timestamp: Date
    public let encrypted: Bool
    public let undecryptable: Bool
    /// The chat's pinned message; it belongs in the pinned bar, not the transcript.
    public let pinned: Bool

    enum CodingKeys: String, CodingKey {
        case id, text, encrypted, undecryptable, pinned
        case threadID = "thread_id"
        case senderID = "sender_id"
        case timestamp = "timestamp_ms"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        threadID = try c.decode(String.self, forKey: .threadID)
        senderID = try c.decode(String.self, forKey: .senderID)
        text = try c.decode(String.self, forKey: .text)
        timestamp = Date(milliseconds: try c.decode(Int64.self, forKey: .timestamp))
        encrypted = try c.decode(Bool.self, forKey: .encrypted)
        undecryptable = try c.decodeIfPresent(Bool.self, forKey: .undecryptable) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }
}

extension Date {
    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}
