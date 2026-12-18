import LightCore
import SwiftUI

/// One chat's messages since launch. Older history and sending come with the
/// history store (ADR 0004) and the send API in core.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    let chat: Chat

    var body: some View {
        let messages = model.messages[chat.id] ?? []
        Group {
            if messages.isEmpty {
                ContentUnavailableView("No New Messages", systemImage: "text.bubble",
                                       description: Text("Messages that arrive while Lightchat runs appear here."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(messages) { message in
                            Bubble(message: message, own: model.isOwn(message))
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .navigationTitle(chat.displayName)
    }
}

struct Bubble: View {
    let message: Message
    let own: Bool

    var body: some View {
        HStack {
            if own { Spacer(minLength: 60) }
            Text(text)
                .textSelection(.enabled)
                .italic(message.undecryptable || message.text.isEmpty)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(own ? AnyShapeStyle(.tint) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 16))
                .foregroundStyle(own ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .help(Text(message.timestamp, format: .dateTime))
            if !own { Spacer(minLength: 60) }
        }
    }

    private var text: String {
        if message.undecryptable { return String(localized: "This message could not be decrypted.") }
        if message.text.isEmpty { return String(localized: "Attachment or other content") }
        return message.text
    }
}
