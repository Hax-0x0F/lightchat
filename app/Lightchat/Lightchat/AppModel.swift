import AppKit
import LightCore
import Observation
import SwiftUI

/// The app's state: the session, the chat list and the messages received since
/// launch. History storage (ADR 0004) comes later; until then messages live in
/// memory only for chats that received them. Messages restored with the
/// encrypted chats PIN (ADR 0007) are such messages too: old and already read.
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
        didSet {
            clearUnread(selection)
            readSelection()
        }
    }

    /// Where restoring encrypted history stands; nil until core says.
    private(set) var history: HistoryRestore?
    /// Whether the encrypted chats PIN sheet is on screen. The main window owns
    /// the sheet; Settings and the history events only set this.
    var isPINSheetPresented = false
    /// What a PIN goes to. Set with the session; tests set a fake.
    @ObservationIgnored var historyRestorer: (any HistoryRestorer)?
    /// What tells Meta a chat was read. Set with the session; tests set a fake.
    @ObservationIgnored var readMarker: (any ReadMarker)?
    /// The latest report, so a test can wait for it.
    @ObservationIgnored private(set) var readReport: Task<Void, Never>?
    @ObservationIgnored private var readReports = ReadReports()
    /// The main window, which `MainView` hands over.
    @ObservationIgnored weak var mainWindow: NSWindow?
    /// Tests set it: they have no window in front.
    @ObservationIgnored var isInFront: (() -> Bool)?

    private var session: Session?
    @ObservationIgnored private let defaults: UserDefaults
    /// The IDs of the messages held per chat, so a restore of hundreds of messages
    /// checks for a duplicate in constant time.
    @ObservationIgnored private var knownMessageIDs: [String: Set<String>] = [:]
    /// Set by `-signedOut` in Debug builds: a sign-in then goes nowhere and a sign-out keeps the Keychain.
    private var keychainUntouched = false
    private var eventsTask: Task<Void, Never>?
    private var openWindow: OpenWindowAction?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
            // Every demo run starts from zero: forget an earlier Not Now.
            skippedPIN = false
            if let event = Demo.historyEvent(arguments: CommandLine.arguments) {
                handle(event)
                // The states after a submitted PIN show in the sheet, as they would live.
                if let history, !history.acceptsPIN { isPINSheetPresented = true }
            }
            return
        }
        // `-signedOut` starts without a session and never touches the Keychain, so the
        // sign-in sheet can be checked on a Mac that holds a real session.
        if CommandLine.arguments.contains("-signedOut") {
            keychainUntouched = true
            return
        }
        #endif
        // The unit tests run inside the app: they must not open the Keychain
        // or start a session on a Mac that holds a real one.
        if Self.runsUnitTests { return }
        if let cookies = SessionStore.load() {
            start(cookies)
        }
    }

    var needsSignIn: Bool { phase == .signedOut }

    var totalUnread: Int { unread.values.reduce(0, +) }

    static var runsUnitTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
    }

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
        skippedPIN = false // before the account goes: the choice is stored per account
        accountID = nil
        accountName = nil
        chats = []
        messages = [:]
        pinned = [:]
        unread = [:]
        knownMessageIDs = [:]
        history = nil
        isPINSheetPresented = false
        selection = nil
        phase = .signedOut
        updateBadge()
    }

    private func start(_ cookies: [String: String]) {
        stopSession()
        phase = .connecting
        history = nil
        isPINSheetPresented = false
        let support = URL.applicationSupportDirectory
        let configuration = SessionConfiguration(
            cookies: cookies,
            dataDirectory: support.appending(path: "Session", directoryHint: .isDirectory),
            encryptedChats: true,
            logFile: URL.libraryDirectory.appending(path: "Logs/lightcore.log"))
        do {
            let session = try Session(configuration: configuration)
            self.session = session
            historyRestorer = session
            readMarker = session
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
        historyRestorer = nil
        readMarker = nil
        readReports = ReadReports()
    }

    func handle(_ event: Event) {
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
        case .history:
            if let status = event.history { update(history: status) }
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
        guard insert(message) else { return }
        // A restored message is old and already read: it never counts as unread,
        // and nothing here moves its chat, which stays where core put it. The
        // notifications (#27) take the same rule.
        guard !message.history else { return }
        guard !isOwn(message) else { return }
        if selection == message.threadID && seesSelection {
            readSelection()
        } else {
            unread[message.threadID, default: 0] += 1
            updateBadge()
        }
    }

    /// Adds a message to its chat at its place in time, unless the chat holds it
    /// already. It finds the place by bisection instead of sorting the chat per
    /// message, so a restore of 50 messages per chat costs no more than live
    /// messages do. A message with the time of another goes after it.
    private func insert(_ message: Message) -> Bool {
        guard knownMessageIDs[message.threadID, default: []].insert(message.id).inserted else { return false }
        let index = messages[message.threadID].map { Self.insertionIndex(of: message.timestamp, in: $0) } ?? 0
        messages[message.threadID, default: []].insert(message, at: index)
        return true
    }

    /// The first index whose message is newer than `date`, in a list sorted by time.
    private static func insertionIndex(of date: Date, in list: [Message]) -> Int {
        var low = 0, high = list.count
        while low < high {
            let middle = (low + high) / 2
            if list[middle].timestamp <= date { low = middle + 1 } else { high = middle }
        }
        return low
    }

    // MARK: Read state

    /// Whether the person can see the selected chat: the app is active and its
    /// main window is open, not closed or minimized.
    private var seesSelection: Bool {
        isInFront?() ?? (NSApplication.shared.isActive && mainWindow?.isVisible == true)
    }

    /// Counts the selected chat as read if the person can see it: its count
    /// clears and Meta hears of it. Called when the selection changes and when
    /// the app or its window comes to the front.
    func readSelection() {
        guard let selection, seesSelection else { return }
        clearUnread(selection)
        reportRead(selection)
    }

    private func clearUnread(_ id: Chat.ID?) {
        guard let id, unread[id] != nil else { return }
        unread[id] = nil
        updateBadge()
    }

    /// Tells Meta the chat was read, without holding up the caller. Core logs a
    /// failure; the person is not told, and the next read tries again.
    private func reportRead(_ id: Chat.ID) {
        guard let readMarker,
              let read = readReports.take(chatID: id, lastActivity: chat(id)?.lastActivity,
                                          held: messages[id] ?? [], account: accountID)
        else { return }
        readReport = Task {
            do {
                try await readMarker.markRead(read, in: id)
            } catch {
                readReports.forget(chatID: id)
            }
        }
    }

    private func updateBadge() {
        NSApplication.shared.dockTile.badgeLabel = totalUnread > 0 ? totalUnread.formatted() : nil
    }

    // MARK: Sending

    var canSend: Bool { phase == .online }

    /// Sends text to a chat. The confirmed message is shown from the result;
    /// the echo Meta delivers later has the same ID and is dropped by `receive`.
    func send(_ text: String, to chat: Chat) async throws {
        guard let session else { throw SendError(description: "not connected") }
        receive(try await session.send(text, to: chat.id))
    }

    // MARK: Encrypted chats PIN

    /// Whether Settings can open the sheet: core waits for a PIN.
    var canEnterPIN: Bool { history?.acceptsPIN ?? false }

    private func update(history status: HistoryStatus) {
        switch status.state {
        case .needsPIN:
            history = .needsPIN
            if !skippedPIN { isPINSheetPresented = true }
        case .wrongPIN:
            history = .wrongPIN(attemptsRemaining: status.attemptsRemaining)
            isPINSheetPresented = true
        case .restoring:
            history = .restoring
        case .restored:
            history = .restored
            isPINSheetPresented = false
            skippedPIN = false
        case .pinLimit:
            history = .pinLimit
        case .unavailable:
            history = .unavailable
        case .failed:
            history = .failed
        case .unknown:
            break
        }
    }

    /// Sends the PIN to core, which sends it to Meta once. Core never retries it,
    /// and neither does the app: a wrong PIN comes back as an event and the person
    /// types the next one. The PIN is not kept here; the caller clears its field.
    func restoreHistory(pin: String) {
        // Without a session there is nowhere to send it: the demo has none.
        guard let historyRestorer else { return }
        do throws(RestoreHistoryError) {
            try historyRestorer.restoreHistory(pin: pin)
            history = .restoring
        } catch {
            switch error {
            case .busy: history = .restoring
            case .alreadyRestored: isPINSheetPresented = false
            case .invalidPIN, .noEncryptionDevice, .failed: history = .failed
            }
        }
    }

    /// Not Now: closes the sheet and remembers it, so the next start does not ask
    /// again. Settings still opens the sheet.
    func skipPIN() {
        skippedPIN = true
        isPINSheetPresented = false
    }

    /// Closes the sheet without remembering anything: for an outcome the person
    /// has read, or to let a restore run on in the background.
    func closePINSheet() {
        isPINSheetPresented = false
    }

    /// Settings opens the sheet again, in the main window.
    func askForPIN() {
        guard canEnterPIN else { return }
        isPINSheetPresented = true
        showMainWindow()
    }

    /// Whether the person chose Not Now for this account. Only that choice is
    /// stored, never the PIN. Cleared when a restore finishes, so the prompt
    /// comes back if the account's history device is ever lost, and at sign-out.
    private var skippedPIN: Bool {
        get { defaults.bool(forKey: Self.skippedKey(accountID)) }
        set {
            if newValue {
                defaults.set(true, forKey: Self.skippedKey(accountID))
            } else {
                defaults.removeObject(forKey: Self.skippedKey(accountID))
            }
        }
    }

    static func skippedKey(_ accountID: String?) -> String {
        "historyPINNotNow." + (accountID ?? "")
    }

    // MARK: Window

    func remember(_ action: OpenWindowAction) {
        openWindow = action
    }

    func showMainWindow() {
        openWindow?(id: Self.mainWindowID)
    }
}
