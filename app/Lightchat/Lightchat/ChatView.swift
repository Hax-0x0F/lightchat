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
        // The pinned bar is part of the layout, not an overlay: the transcript
        // starts under it, so no bubble scrolls beneath it and shows through.
        VStack(spacing: 0) {
            if let pinned {
                PinnedBar(message: pinned)
            }
            if messages.isEmpty {
                ContentUnavailableView("Earlier Messages Are Not Shown", systemImage: "text.bubble",
                                       description: Text("Messages that arrive while Lightchat runs appear here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Transcript(chat: chat, messages: messages)
                    .id(chat.id)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Composer(chat: chat)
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
        .padding(.vertical, 12)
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

/// The chat's pinned message above the transcript, like Messenger's. Its
/// background is opaque (HIG, Materials: a bar that has content scrolling under
/// it may be translucent, one that has none gains nothing from it).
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
        .background(.windowBackground)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Pinned message"))
        .accessibilityValue(Text(message.text))
        .help(Text(message.timestamp, format: .dateTime))
    }
}

extension Chat {
    /// The participant count shown under a group's title; empty for 1:1 chats and
    /// while core sent no participants (HIG, Windows: a subtitle adds context to the title).
    var participantSubtitle: String {
        kind == .group && !participants.isEmpty ? String(localized: "\(participants.count) participants") : ""
    }
}
