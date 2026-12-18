import AppKit
import LightCore
import Observation
import SwiftUI

/// The app's state: the session, the chat list and the messages received since
/// launch. History storage (ADR 0004) comes later; until then messages live in
/// memory only for chats that received them.
@Observable
final class AppModel {
    static let mainWindowID = "main"

    enum Phase: Equatable {
        case signedOut
        case connecting
        case online
        case offline(String)
    }

    private(set) var phase: Phase = .signedOut
    private(set) var accountID: String?
    private(set) var accountName: String?
    private(set) var chats: [Chat] = []
    private(set) var messages: [String: [Message]] = [:]
    /// Each chat's pinned message, shown above its transcript.
    private(set) var pinned: [String: Message] = [:]
    private(set) var unread: [String: Int] = [:]
    var selection: Chat.ID? {
        didSet { markRead(selection) }
    }

    private var session: Session?
    /// Set by `-signedOut` in Debug builds: a sign-in then goes nowhere and a sign-out keeps the Keychain.
    private var keychainUntouched = false
    private var eventsTask: Task<Void, Never>?
    private var openWindow: OpenWindowAction?

    init() {
        #if DEBUG
        // `-demo` shows synthetic chats and never starts a session (Demo.swift).
        if CommandLine.arguments.contains("-demo") {
            let demo = Demo.make()
            phase = .online
            accountID = demo.accountID
            accountName = demo.accountName
            chats = demo.chats
            messages = demo.messages
            pinned = demo.pinned
            unread = demo.unread
            return
        }
        // `-signedOut` starts without a session and never touches the Keychain, so the
        // sign-in sheet can be checked on a Mac that holds a real session.
        if CommandLine.arguments.contains("-signedOut") {
            keychainUntouched = true
            return
        }
        #endif
        if let cookies = SessionStore.load() {
            start(cookies)
        }
    }

    var needsSignIn: Bool { phase == .signedOut }

    var totalUnread: Int { unread.values.reduce(0, +) }

    func chat(_ id: Chat.ID?) -> Chat? {
        chats.first { $0.id == id }
    }

    /// The chat's preview: the newest message received since launch when there is
    /// one, else the preview the core sent with the chat list.
    func preview(for chat: Chat) -> ChatPreview? {
        if let last = messages[chat.id]?.last, last.timestamp >= chat.lastActivity { return ChatPreview(last) }
        return chat.preview.map { ChatPreview($0) }
    }

    func isOwn(_ message: Message) -> Bool {
        message.senderID == accountID
    }

    // MARK: Session

    func signIn(cookies: [String: String]) {
        guard !keychainUntouched else { return }
        do {
            try SessionStore.save(cookies)
        } catch {
            phase = .offline(String(localized: "Could not save the session to the Keychain."))
            return
        }
        start(cookies)
    }

    func signOut() {
        stopSession()
        if !keychainUntouched { SessionStore.delete() }
        accountID = nil
        accountName = nil
        chats = []
        messages = [:]
        pinned = [:]
        unread = [:]
        selection = nil
        phase = .signedOut
        updateBadge()
    }

    private func start(_ cookies: [String: String]) {
        stopSession()
        phase = .connecting
        let support = URL.applicationSupportDirectory
        let configuration = SessionConfiguration(
            cookies: cookies,
            dataDirectory: support.appending(path: "Session", directoryHint: .isDirectory),
            encryptedChats: true,
            logFile: URL.libraryDirectory.appending(path: "Logs/lightcore.log"))
        do {
            let session = try Session(configuration: configuration)
            self.session = session
            eventsTask = Task { [weak self] in
                for await event in session.events {
                    self?.handle(event)
                }
            }
        } catch {
            phase = .offline(String(describing: error))
        }
    }

    private func stopSession() {
        eventsTask?.cancel()
        eventsTask = nil
        if let session {
            // lc_stop waits for the socket to close; keep that off the main thread.
            Task.detached { session.stop() }
        }
        session = nil
    }

    private func handle(_ event: Event) {
        switch event.kind {
        case .account:
            accountID = event.account?.id
            accountName = event.account?.name
        case .threads:
            chats = event.chats
        case .message:
            if let message = event.message { receive(message) }
        case .unpinned:
            if let id = event.threadID { pinned[id] = nil }
        case .connected:
            phase = .online
        case .encryptedConnected, .unknown:
            break
        case .disconnected:
            if phase == .online { phase = .connecting }
        case .error:
            if session != nil, phase != .online {
                phase = .offline(event.error ?? String(localized: "Unknown error"))
            }
        case .stopped:
            if phase != .signedOut {
                phase = .offline(String(localized: "Disconnected"))
            }
        }
    }

    private func receive(_ message: Message) {
        // Meta sends the pinned message with the sync even when it is old; it
        // goes to the bar, not into the transcript, and never counts as unread.
        if message.pinned {
            pinned[message.threadID] = message
            return
        }
        var list = messages[message.threadID, default: []]
        guard !list.contains(where: { $0.id == message.id }) else { return }
        list.append(message)
        list.sort { $0.timestamp < $1.timestamp }
        messages[message.threadID] = list
        let visible = selection == message.threadID && NSApp.isActive
        if !isOwn(message) && !visible {
            unread[message.threadID, default: 0] += 1
            updateBadge()
        }
    }

    private func markRead(_ id: Chat.ID?) {
        guard let id, unread[id] != nil else { return }
        unread[id] = nil
        updateBadge()
    }

    private func updateBadge() {
        NSApp.dockTile.badgeLabel = totalUnread > 0 ? totalUnread.formatted() : nil
    }

    // MARK: Sending

    var canSend: Bool { phase == .online }

    /// Sends text to a chat. The confirmed message is shown from the result;
    /// the echo Meta delivers later has the same ID and is dropped by `receive`.
    func send(_ text: String, to chat: Chat) async throws {
        guard let session else { throw SendError(description: "not connected") }
        receive(try await session.send(text, to: chat.id))
    }

    // MARK: Window

    func remember(_ action: OpenWindowAction) {
        openWindow = action
    }

    func showMainWindow() {
        openWindow?(id: Self.mainWindowID)
    }
}
