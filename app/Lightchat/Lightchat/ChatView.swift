import LightCore
import SwiftUI

/// One chat's messages since launch. Older history comes with the history
/// store (ADR 0004).
struct ChatView: View {
    @Environment(AppModel.self) private var model
    let chat: Chat

    var body: some View {
        let messages = model.messages[chat.id] ?? []
        let pinned = model.pinned[chat.id]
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Composer(chat: chat)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let pinned {
                PinnedBar(message: pinned)
            }
        }
        .navigationTitle(chat.displayName)
    }
}

/// The message field under the messages. Return sends (HIG, Text fields: Return
/// submits a field that has one purpose). The text
/// stays in the field until Meta confirms the send, so a failure loses nothing.
struct Composer: View {
    @Environment(AppModel.self) private var model
    let chat: Chat
    @State private var draft = ""
    @State private var sending = false
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if failed {
                Text("The message was not sent.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            TextField("Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($focused)
                .disabled(sending)
                .onSubmit(send)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.quinary, in: .rect(cornerRadius: 18))
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .onAppear { focused = true }
        .onChange(of: chat.id) { draft = ""; failed = false; focused = true }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        guard model.canSend else {
            failed = true
            return
        }
        sending = true
        failed = false
        let target = chat
        Task {
            defer { sending = false; focused = true }
            do {
                try await model.send(text, to: target)
                if chat.id == target.id { draft = "" }
            } catch {
                failed = true
            }
        }
    }
}

/// The chat's pinned message above the transcript, like Messenger's.
struct PinnedBar: View {
    let message: Message

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pin.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message.undecryptable || message.text.isEmpty ? String(localized: "Pinned message") : message.text)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Pinned message"))
        .accessibilityValue(Text(message.text))
        .help(Text(message.timestamp, format: .dateTime))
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
