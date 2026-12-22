import Foundation
import LightCore
import LightStore

// The app shows the store's records, wherever a chat or a message comes from:
// from the store, from core's events or from the demo. Core's own types only
// decode from its JSON and turn into these where an event arrives.
typealias Chat = StoredChat
typealias Message = StoredMessage
typealias AttachmentKind = LightCore.Attachment.Kind

extension StoredMessage {
    /// The mark of a pinned message does not carry over: the caller decides where
    /// the message goes.
    init(_ message: LightCore.Message) {
        self.init(id: message.id, chatID: message.threadID, senderID: message.senderID, text: message.text,
                  timestamp: message.timestamp, encrypted: message.encrypted,
                  undecryptable: message.undecryptable, history: message.history,
                  attachments: message.attachments.map { StoredAttachment($0) })
    }
}

nonisolated extension StoredAttachment {
    /// The source holds media keys and signed addresses: it goes to the store and nowhere else.
    init(_ attachment: LightCore.Attachment) {
        self.init(id: attachment.id, kind: attachment.kind.rawValue, width: attachment.width, height: attachment.height,
                  name: attachment.fileName ?? attachment.title, isViewOnce: attachment.isViewOnce,
                  isDownloadable: attachment.has(.full) || attachment.has(.thumbnail),
                  source: try? JSONEncoder().encode(attachment))
    }

    var type: AttachmentKind { AttachmentKind(rawValue: kind) ?? .other }
    /// Whether it shows as a picture. A view-once photo has nothing to show.
    var isPhoto: Bool { type == .photo && !isViewOnce }
}

extension StoredChat {
    init(_ chat: LightCore.Chat) {
        self.init(id: chat.id, name: chat.name, kind: Kind(rawValue: chat.kind.rawValue) ?? .other,
                  encrypted: chat.encrypted, lastActivity: chat.lastActivity,
                  preview: chat.preview.map {
                      StoredPreview(kind: .init(rawValue: $0.kind.rawValue) ?? .other, text: $0.text, senderID: $0.senderID)
                  },
                  participants: chat.participants.map { StoredParticipant(id: $0.id, name: $0.name) })
    }
}
