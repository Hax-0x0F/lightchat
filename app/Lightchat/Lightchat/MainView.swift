import LightCore
import SwiftUI

/// The main window: the chat list in a sidebar and the selected chat beside it
/// (HIG: sidebars, split views).
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            ChatList(selection: $model.selection)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 400)
        } detail: {
            if let chat = model.chat(model.selection) {
                ChatView(chat: chat)
            } else {
                ContentUnavailableView("No Chat Selected", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Choose a chat in the sidebar."))
            }
        }
        .navigationSubtitle(statusText)
        .sheet(isPresented: .constant(model.needsSignIn)) {
            SignInView()
                .interactiveDismissDisabled()
        }
        .onAppear { model.remember(openWindow) }
    }

    private var statusText: String {
        switch model.phase {
        case .signedOut: ""
        case .connecting: String(localized: "Connecting…")
        case .online: ""
        case .offline(let reason): reason
        }
    }
}

struct ChatList: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: Chat.ID?

    var body: some View {
        List(model.chats, selection: $selection) { chat in
            ChatRow(chat: chat, unread: model.unread[chat.id] ?? 0)
        }
        .overlay {
            if model.chats.isEmpty, model.phase == .connecting {
                ProgressView("Loading Chats…")
            }
        }
    }
}

struct ChatRow: View {
    let chat: Chat
    let unread: Int

    var body: some View {
        HStack(spacing: 10) {
            Initials(name: chat.displayName, group: chat.kind == .group)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.displayName)
                    .fontWeight(unread > 0 ? .semibold : .regular)
                    .lineLimit(1)
                Text(chat.lastActivity, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if unread > 0 {
                Text(unread.formatted())
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.tint, in: .capsule)
                    .foregroundStyle(.white)
                    .accessibilityLabel(Text("\(unread) unread"))
            }
        }
        .padding(.vertical, 2)
        // HIG, Accessibility: one element per row, so VoiceOver reads name,
        // time and unread count together. The identifier is the chat ID, the
        // same in every language, for tools that pick a row (.baseline/mac.py).
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(chat.id)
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
            .fill(.quaternary)
            .frame(width: 32, height: 32)
            .overlay {
                if group && letters.isEmpty {
                    Image(systemName: "person.2.fill").font(.caption)
                } else {
                    Text(letters.uppercased()).font(.caption.weight(.medium))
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
