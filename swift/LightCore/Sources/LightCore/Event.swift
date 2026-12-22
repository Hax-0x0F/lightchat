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
        /// Where restoring encrypted history stands; `history` says how.
        case history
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
    /// Where restoring encrypted history stands, set for a `.history` event.
    public let history: HistoryStatus?
    /// The reason of an `.error` event, or of a "history" event that failed.
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case type, account, threads, message, history, error
        case threadID = "thread_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = Kind(rawValue: try c.decode(String.self, forKey: .type)) ?? .unknown
        account = try c.decodeIfPresent(Account.self, forKey: .account)
        chats = try c.decodeIfPresent([Chat].self, forKey: .threads) ?? []
        message = try c.decodeIfPresent(Message.self, forKey: .message)
        threadID = try c.decodeIfPresent(String.self, forKey: .threadID)
        history = try c.decodeIfPresent(HistoryStatus.self, forKey: .history)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// Where restoring encrypted history with the history PIN stands
/// (`History` in core/session/history.go).
public struct HistoryStatus: Decodable, Sendable, Equatable {
    public enum State: String, Sendable {
        /// The account has a backup and this Mac has no history device yet:
        /// ask for the history PIN, or let the person skip it.
        case needsPIN = "needs_pin"
        /// The account has no PIN backup, or Meta refuses recovery for this session.
        case unavailable
        case restoring
        /// Done; `chats` and `messages` count what came back.
        case restored
        /// Meta rejected the PIN; `attemptsRemaining` says how many tries are left
        /// when Meta tells. Core never tries a PIN again on its own.
        case wrongPIN = "wrong_pin"
        /// No attempts are left.
        case pinLimit = "pin_limit"
        /// Something else went wrong; the event's `error` says what.
        case failed
        case unknown
    }

    public let state: State
    public let attemptsRemaining: Int?
    public let chats: Int
    public let messages: Int

    enum CodingKeys: String, CodingKey {
        case state, chats, messages
        case attemptsRemaining = "attempts_remaining"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = State(rawValue: try c.decode(String.self, forKey: .state)) ?? .unknown
        attemptsRemaining = try c.decodeIfPresent(Int.self, forKey: .attemptsRemaining)
        chats = try c.decodeIfPresent(Int.self, forKey: .chats) ?? 0
        messages = try c.decodeIfPresent(Int.self, forKey: .messages) ?? 0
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
    /// The last message as the chat list shows it; nil while core does not know it.
    public let preview: Preview?
    /// The people in the chat, the own account included (match it by `Account.id`);
    /// empty while core does not know them.
    public let participants: [Participant]

    enum CodingKeys: String, CodingKey {
        case id, name, kind, encrypted, preview, participants
        case lastActivity = "last_activity_ms"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .other
        encrypted = try c.decode(Bool.self, forKey: .encrypted)
        lastActivity = Date(milliseconds: try c.decode(Int64.self, forKey: .lastActivity))
        preview = try c.decodeIfPresent(Preview.self, forKey: .preview)
        participants = try c.decodeIfPresent([Participant].self, forKey: .participants) ?? []
    }
}

/// A one-line summary of a chat's last message. The app words every kind but
/// `.text` itself; `text` may still carry Meta's wording for `.other`.
public struct Preview: Decodable, Sendable, Equatable {
    public enum Kind: String, Decodable, Sendable {
        case text, attachment, undecryptable, other
    }

    public let kind: Kind
    public let text: String?
    /// Who sent the message; nil when Meta did not say.
    public let senderID: String?

    enum CodingKeys: String, CodingKey {
        case kind, text
        case senderID = "sender_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .other
        text = try c.decodeIfPresent(String.self, forKey: .text)
        senderID = try c.decodeIfPresent(String.self, forKey: .senderID)
    }
}

/// One person in a chat. `name` is empty when core knows no name for them.
public struct Participant: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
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
    /// Restored from the encrypted backup with the history PIN: old, already
    /// read, and no reason to notify.
    public let history: Bool
    /// Photos and everything else the message carries, in Meta's order. The
    /// caption of a photo is `text`.
    public let attachments: [Attachment]

    enum CodingKeys: String, CodingKey {
        case id, text, encrypted, undecryptable, pinned, history, attachments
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
        history = try c.decodeIfPresent(Bool.self, forKey: .history) ?? false
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
    }
}

extension Date {
    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}
