import Foundation
import LightCore
import LightStore

// The app shows the store's records, wherever a chat or a message comes from:
// from the store, from core's events or from the demo. Core's own types only
// decode from its JSON and turn into these where an event arrives.
typealias Chat = StoredChat
typealias Message = StoredMessage

extension StoredMessage {
    /// The mark of a pinned message does not carry over: the caller decides where
    /// the message goes.
    init(_ message: LightCore.Message) {
        self.init(id: message.id, chatID: message.threadID, senderID: message.senderID, text: message.text,
                  timestamp: message.timestamp, encrypted: message.encrypted,
                  undecryptable: message.undecryptable, history: message.history)
    }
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
