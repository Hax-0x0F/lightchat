import LightCore
import LightStore
import SwiftUI

/// The sidebar: one row per chat (HIG, Sidebars; Lists and tables).
struct ChatList: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: Chat.ID?

    var body: some View {
        List(model.chats, selection: $selection) { chat in
            let unread = model.unread[chat.id] ?? 0
            ChatRow(chat: chat, unread: unread, preview: model.preview(for: chat), accountID: model.accountID)
                .badge(unread)
        }
        .overlay {
            if model.chats.isEmpty, model.phase == .connecting {
                ProgressView("Loading Chats…")
            }
        }
    }
}

/// A chat row: the avatar, the name with the time of the last activity on its
/// baseline, and the unread count as the system badge. The preview of the last
/// message goes under the name, up to two lines; a chat without one is a single
/// line. The time stays secondary in every state and an unread chat shows a semibold name; the count is a system
/// badge, which keeps its contrast on a selected row (HIG, Sidebars; Color).
struct ChatRow: View {
    let chat: Chat
    let unread: Int
    var preview: ChatPreview?
    var accountID: String?

    var body: some View {
        HStack(spacing: 10) {
            Initials(name: chat.name, group: chat.kind == .group)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(chat.displayName)
                        .fontWeight(unread > 0 ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(chat.lastActivity.chatListLabel())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                if let line = previewLine {
                    Text(line)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 1)
        // HIG, Accessibility: one element per row, so VoiceOver reads name and
        // time together. The identifier is the chat ID, the same in every
        // language, for tools that pick a row (.baseline/mac.py).
        .accessibilityElement(children: .combine)
        .accessibilityValue(unread > 0 ? Text("\(unread) unread") : Text(""))
        .accessibilityIdentifier(chat.id)
        .help(Text(chat.lastActivity, format: .dateTime))
    }
}

/// What a row shows of a chat's last message: from the chat list, or from the
/// newest message in the store.
struct ChatPreview: Equatable {
    var kind: StoredPreview.Kind
    var text: String?
    var senderID: String?
    /// What a message without text carries, when it came from the store: Meta's list does not say.
    var attachment: AttachmentKind?

    init(_ preview: StoredPreview) {
        kind = preview.kind
        text = preview.text
        senderID = preview.senderID
    }

    init(_ message: Message) {
        kind = message.undecryptable ? .undecryptable : message.text.isEmpty ? .attachment : .text
        // A row shows two lines. The rest of a long message stays in the store.
        text = String(message.text.prefix(300))
        senderID = message.senderID
        attachment = message.attachments.first?.type
    }
}

struct Initials: View {
    let name: String
    let group: Bool

    var body: some View {
        let letters = name.split(separator: " ")
            .compactMap { word in word.first(where: \.isLetter) }
            .prefix(2)
            .map(String.init)
            .joined()
        Circle()
            .fill(.fill.secondary)
            .frame(width: 28, height: 28)
            .overlay {
                if letters.isEmpty {
                    // An unnamed chat has no initials; the placeholder name would give meaningless ones.
                    Image(systemName: group ? "person.2.fill" : "person.fill").font(.caption).foregroundStyle(.primary)
                } else {
                    Text(letters.uppercased()).font(.caption.weight(.medium)).foregroundStyle(.primary)
                }
            }
            .accessibilityHidden(true)
    }
}

extension ChatRow {
    /// The preview as one styled line: "You: " before your own message, the
    /// sender's first name in a group, and attachment or undecryptable content as
    /// a word in italics (HIG, Typography: emphasis by style, not size). Nil when
    /// there is nothing to show, so the row stays a single line.
    var previewLine: AttributedString? {
        guard let preview else { return nil }
        var body: AttributedString
        switch preview.kind {
        case .text, .other:
            let text = (preview.text ?? "")
                .split(whereSeparator: \.isNewline)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            body = AttributedString(text)
        case .attachment:
            body = AttributedString(String(localized: (preview.attachment ?? .other).name))
            body.inlinePresentationIntent = .emphasized
        case .undecryptable:
            body = AttributedString(String(localized: "Encrypted message"))
            body.inlinePresentationIntent = .emphasized
        }
        guard let who = previewSender else { return body }
        return AttributedString(who + ": ") + body
    }

    private var previewSender: String? {
        guard let senderID = preview?.senderID else { return nil }
        if senderID == accountID { return String(localized: "You") }
        guard chat.kind == .group,
              let name = chat.participants.first(where: { $0.id == senderID })?.name,
              let first = name.split(separator: " ").first else { return nil }
        return String(first)
    }
}

extension Chat {
    var displayName: String {
        name.isEmpty ? String(localized: "Unnamed Chat") : name
    }
}
