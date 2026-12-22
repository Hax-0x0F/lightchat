import Foundation

/// One message as the store keeps it. The package defines its own records, so it
/// does not depend on LightCore; the fields follow `Message` there.
public struct StoredMessage: Sendable, Equatable, Identifiable {
    /// Unique within its chat.
    public var id: String
    public var chatID: String
    public var senderID: String
    public var text: String
    /// Kept in whole milliseconds, as Meta sends it.
    public var timestamp: Date
    public var encrypted: Bool
    public var undecryptable: Bool
    /// Restored from the encrypted backup: old, and already read.
    public var history: Bool

    public init(id: String, chatID: String, senderID: String, text: String, timestamp: Date,
                encrypted: Bool = false, undecryptable: Bool = false, history: Bool = false) {
        self.id = id
        self.chatID = chatID
        self.senderID = senderID
        self.text = text
        self.timestamp = timestamp
        self.encrypted = encrypted
        self.undecryptable = undecryptable
        self.history = history
    }
}

/// One chat of the chat list.
public struct StoredChat: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        case direct, group, other
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var encrypted: Bool
    public var lastActivity: Date
    public var preview: StoredPreview?
    public var participants: [StoredParticipant]

    public init(id: String, name: String, kind: Kind, encrypted: Bool, lastActivity: Date,
                preview: StoredPreview? = nil, participants: [StoredParticipant] = []) {
        self.id = id
        self.name = name
        self.kind = kind
        self.encrypted = encrypted
        self.lastActivity = lastActivity
        self.preview = preview
        self.participants = participants
    }
}

/// The summary of a chat's last message in the chat list.
public struct StoredPreview: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case text, attachment, undecryptable, other
    }

    public var kind: Kind
    public var text: String?
    public var senderID: String?

    public init(kind: Kind, text: String? = nil, senderID: String? = nil) {
        self.kind = kind
        self.text = text
        self.senderID = senderID
    }
}

/// One person in a chat.
public struct StoredParticipant: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

extension Date {
    /// The same conversion as LightCore's, so a date read back equals the one it sent.
    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    var milliseconds: Int64 {
        Int64((timeIntervalSince1970 * 1000).rounded())
    }
}
