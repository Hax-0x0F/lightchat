import LightCore
import SwiftUI

/// The sidebar: one row per chat (HIG, Sidebars; Lists and tables).
struct ChatList: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: Chat.ID?

    var body: some View {
        List(model.chats, selection: $selection) { chat in
            let unread = model.unread[chat.id] ?? 0
            ChatRow(chat: chat, unread: unread)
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
/// message goes under the name; the core delivers it with #19, until then
/// `preview` stays nil and the row is one line. The time stays secondary in
/// every state and an unread chat shows a semibold name; the count is a system
/// badge, which keeps its contrast on a selected row (HIG, Sidebars; Color).
struct ChatRow: View {
    let chat: Chat
    let unread: Int
    var preview: String?

    var body: some View {
        HStack(spacing: 10) {
            Initials(name: chat.displayName, group: chat.kind == .group)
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
                if let preview {
                    Text(preview)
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
                if group && letters.isEmpty {
                    Image(systemName: "person.2.fill").font(.caption).foregroundStyle(.primary)
                } else {
                    Text(letters.uppercased()).font(.caption.weight(.medium)).foregroundStyle(.primary)
                }
            }
            .accessibilityHidden(true)
    }
}

extension Chat {
    var displayName: String {
        name.isEmpty ? String(localized: "Unnamed Chat") : name
    }
}
