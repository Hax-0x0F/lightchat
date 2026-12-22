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
    /// What it carries besides its text, in the order it was sent.
    public var attachments: [StoredAttachment]

    public init(id: String, chatID: String, senderID: String, text: String, timestamp: Date,
                encrypted: Bool = false, undecryptable: Bool = false, history: Bool = false,
                attachments: [StoredAttachment] = []) {
        self.id = id
        self.chatID = chatID
        self.senderID = senderID
        self.text = text
        self.timestamp = timestamp
        self.encrypted = encrypted
        self.undecryptable = undecryptable
        self.history = history
        self.attachments = attachments
    }
}

/// One attachment of a message: what the app needs to show its place. What a download needs is
/// `source`, which may be large and holds secrets, so a message read from the store leaves it
/// out: ask for it with `MessageStore.source(ofAttachment:message:in:)`.
public struct StoredAttachment: Sendable, Equatable {
    /// Meta's ID; nil when it gave none.
    public var id: String?
    public var kind: String
    /// The size in pixels; nil when nobody said and no thumbnail was saved.
    public var width: Int?
    public var height: Int?
    /// A file name, or the title of a link.
    public var name: String?
    public var isViewOnce: Bool
    /// Whether `source` leads to a file.
    public var isDownloadable: Bool
    /// What only LightCore reads. Set it to save an attachment; it is nil in a message that was read.
    public var source: Data?

    public init(id: String? = nil, kind: String, width: Int? = nil, height: Int? = nil, name: String? = nil,
                isViewOnce: Bool = false, isDownloadable: Bool = false, source: Data? = nil) {
        self.id = id
        self.kind = kind
        self.width = width
        self.height = height
        self.name = name
        self.isViewOnce = isViewOnce
        self.isDownloadable = isDownloadable
        self.source = source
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
