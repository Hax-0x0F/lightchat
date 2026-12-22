import AppKit
import LightCore
import LightStore
import Observation
import SwiftUI

/// The app's state: the session, the chat list and the selected chat. The messages
/// are in the account's store (ADR 0004): what arrives goes to `StoreQueue`, and only
/// what comes back from there counts and shows. Messages restored with the encrypted
/// chats PIN (ADR 0007) take the same way: they are old and already read.
@Observable
final class AppModel {
    static let mainWindowID = "main"
    static let photoWindowID = "photo"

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
    /// The selected chat with its loaded messages.
    private(set) var openChat: OpenChat?
    /// The unread count of each chat, as the store has it.
    private(set) var unread: [Chat.ID: Int] = [:]
    var selection: Chat.ID? {
        didSet {
            if selection != openChat?.id {
                openChat = selection.map(OpenChat.init)
                if let selection { store?.read(selection) }
            }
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
    /// The pictures of the open chat.
    let photos = Photos()
    /// The full photo in the photo window; nil while that is closed.
    private(set) var openPhoto: OpenPhoto?
    /// The latest report, so a test can wait for it.
    @ObservationIgnored private(set) var readReport: Task<Void, Never>?
    @ObservationIgnored private var readReports = ReadReports()
    /// The main window, which `MainView` hands over.
    @ObservationIgnored weak var mainWindow: NSWindow?
    /// Tests set it: they have no window in front.
    @ObservationIgnored var isInFront: (() -> Bool)?

    /// The Dock badge as this model set it last.
    @ObservationIgnored private(set) var badge: String? {
        didSet { NSApplication.shared.dockTile.badgeLabel = badge }
    }

    private var session: Session?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storeLocation: StoreLocation
    /// The store of `accountID`; nil until an account is known.
    @ObservationIgnored private(set) var store: StoreQueue?
    /// The end of the store before this one. The next one waits for it, because it may
    /// open the same file.
    @ObservationIgnored private var storeEnding: Task<Bool, Never>?
    /// The newest message of each chat as a preview, with its time.
    private var newest: [Chat.ID: (time: Date, preview: ChatPreview)] = [:]
    /// Whether this session has sent a chat list, which is newer than the stored one.
    @ObservationIgnored private var hasCurrentChats = false
    /// Whether this session has said whose it is. Until then `accountID` is the last account.
    @ObservationIgnored private var isAccountConfirmed = false
    /// Events that came before the session named its account: only then is it known in
    /// which store they belong.
    @ObservationIgnored private var early: [Event] = []
    /// Set for the demo, `-signedOut` and the unit tests: a sign-in then goes nowhere and a
    /// sign-out keeps the stored session.
    private let keychainUntouched: Bool
    private var eventsTask: Task<Void, Never>?
    private var openWindow: OpenWindowAction?

    /// Tests pass their own `defaults` and `storeLocation`. Without them a run that is not
    /// the real app gets throwaway ones, so it never touches the owner's store and account.
    init(defaults: UserDefaults? = nil, storeLocation: StoreLocation? = nil) {
        let isReal = !Self.runsUnitTests && !Self.isDemo && !Self.isSignedOutCheck
        self.defaults = defaults ?? (isReal ? .standard : Self.scratchDefaults())
        self.storeLocation = storeLocation ?? (isReal ? .standard : .temporary())
        keychainUntouched = !isReal
        #if DEBUG
        // `-demo` shows synthetic chats and never starts a session (Demo.swift).
        if Self.isDemo {
            startDemo()
            return
        }
        #endif
        // `-signedOut` starts without a session, so the sign-in sheet can be checked on a Mac
        // that holds a real one. The unit tests run inside the app and must not start one either.
        guard isReal else { return }
        finishSignOut()
        if let cookies = SessionStore.load() {
            start(cookies)
        }
    }

    #if DEBUG
    private static var isDemo: Bool { CommandLine.arguments.contains("-demo") }
    private static var isSignedOutCheck: Bool { CommandLine.arguments.contains("-signedOut") }
    #else
    private static var isDemo: Bool { false }
    private static var isSignedOutCheck: Bool { false }
    #endif

    /// Empty at each launch, so a demo run starts from zero.
    private static func scratchDefaults() -> UserDefaults {
        let name = "lightchat-scratch"
        guard let defaults = UserDefaults(suiteName: name) else { return UserDefaults() }
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    #if DEBUG
    /// Fills a store with the demo chats and shows it the way a start without a network
    /// shows the real one.
    private func startDemo() {
        let demo = Demo(arguments: CommandLine.arguments)
        phase = .online
        accountID = Demo.accountID
        accountName = Demo.accountName
        store = StoreQueue(account: Demo.accountID, location: demo.storeLocation) { [weak self] in self?.take($0) }
        photos.use(store)
        photos.downloader = demo.photos
        if let event = Demo.historyEvent(arguments: CommandLine.arguments) {
            handle(event)
            // The states after a submitted PIN show in the sheet, as they would live.
            if let history, !history.acceptsPIN { isPINSheetPresented = true }
        }
        demo.arrivals { [weak self] in self?.receive($0) }
    }
    #endif

    var needsSignIn: Bool { phase == .signedOut }

    /// What the Dock badge shows: the counts of the listed chats. A chat that is not in
    /// the list cannot be opened, so its count could never go away.
    var totalUnread: Int { chats.reduce(0) { $0 + (unread[$1.id] ?? 0) } }

    static var runsUnitTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
    }

    func chat(_ id: Chat.ID?) -> Chat? {
        chats.first { $0.id == id }
    }

    /// The chat's preview: the newest message in the store, unless the chat list
    /// names a later one. For an encrypted chat Meta's list names none.
    func preview(for chat: Chat) -> ChatPreview? {
        let stored = newest[chat.id]
        if let stored, stored.time >= chat.lastActivity { return stored.preview }
        return chat.preview.map { ChatPreview($0) } ?? stored?.preview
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
        if let store {
            // Remembered until it is done, in case the app ends first.
            defaults.set(store.account, forKey: Self.signedOutKey)
            deleteStore(store)
        }
        defaults.removeObject(forKey: Self.lastAccountKey)
        forgetAccount()
        accountName = nil
        history = nil
        isPINSheetPresented = false
        phase = .signedOut
    }

    /// Empties what belongs to the account and its store.
    private func forgetAccount() {
        store = nil
        photos.use(nil)
        openPhoto = nil
        accountID = nil
        chats = []
        newest = [:]
        unread = [:]
        hasCurrentChats = false
        readReports = ReadReports()
        selection = nil
        updateBadge()
    }

    // MARK: Store

    private static let lastAccountKey = "lastAccountID"
    private static let signedOutKey = "signedOutAccountID"

    /// Shows what the store has of the account used last, before Meta answers and also
    /// without a network.
    func openLastStore() {
        guard store == nil, let account = defaults.string(forKey: Self.lastAccountKey) else { return }
        openStore(of: account)
    }

    /// Makes the store of `account` the one in use, unless it is already.
    private func openStore(of account: String) {
        guard store?.account != account else { return }
        if let store {
            storeEnding = store.close()
            forgetAccount()
        }
        accountID = account
        defaults.set(account, forKey: Self.lastAccountKey)
        // The account is in use again: a deletion that failed must not run at a later start.
        if defaults.string(forKey: Self.signedOutKey) == account { defaults.removeObject(forKey: Self.signedOutKey) }
        store = StoreQueue(account: account, location: storeLocation, after: storeEnding) { [weak self] in self?.take($0) }
        photos.use(store)
        // A chat selected before is one of this account: read it now.
        if let selection { store?.read(selection) }
    }

    /// Deletes the store of an account that signed out just before the app ended.
    func finishSignOut() {
        guard let account = defaults.string(forKey: Self.signedOutKey) else { return }
        deleteStore(StoreQueue(account: account, location: storeLocation))
    }

    private func deleteStore(_ store: StoreQueue) {
        let account = store.account
        let ending = store.deleteEverything()
        storeEnding = ending
        Task {
            guard await ending.value, defaults.string(forKey: Self.signedOutKey) == account else { return }
            defaults.removeObject(forKey: Self.signedOutKey)
        }
    }

    /// Takes what the store hands back, in the order it was asked for.
    private func take(_ output: StoreQueue.Output) {
        switch output {
        case .opened(let chats, let newest, let unread):
            if !hasCurrentChats { self.chats = chats }
            noteNewest(newest)
            self.unread = unread
            updateBadge()
        case .saved(let messages, let isNew, let unread):
            // An undecryptable copy of a known message changed nothing in the store.
            noteNewest(zip(messages, isNew).filter { $1 || !$0.undecryptable }.map(\.0))
            openChat?.add(messages, isNew: isNew)
            // A restored message is old: its photos are fetched when they come into view.
            photos.arrived(messages.filter { !$0.history })
            self.unread = unread
            arrived(zip(messages, isNew).filter(\.1).map(\.0))
        case .read(let chatID):
            unread[chatID] = nil
            updateBadge()
        case .pinned(let message, let chatID):
            if openChat?.id == chatID { openChat?.pin(message) }
        case .page(let page):
            guard openChat?.id == page.chatID else { return }
            openChat?.add(page)
            // The report for the selection waited for the page: it names the messages.
            if page.isNewest { readSelection() }
        }
    }

    private func noteNewest(_ messages: [Message]) {
        var newest = newest
        for message in messages where message.timestamp >= newest[message.chatID]?.time ?? .distantPast {
            newest[message.chatID] = (message.timestamp, ChatPreview(message))
        }
        self.newest = newest
    }

    /// Reads the next older page of the selected chat, unless one is on its way. Called while
    /// the person scrolls, so it changes nothing when there is nothing to do.
    func readOlder() {
        guard let store, let first = openChat?.olderPageStart else { return }
        openChat?.startReadingOlder()
        store.read(first.chatID, before: first)
    }

    /// Saves what has arrived, before the app quits. Meta sends an encrypted message once.
    func prepareToQuit() async {
        let events = eventsTask
        if let session {
            // The last events come out while it stops; after them the stream ends.
            await Task.detached { session.stop() }.value
            await events?.value
        }
        _ = await store?.close().value
        _ = await storeEnding?.value
    }

    // MARK: Events

    private func start(_ cookies: [String: String]) {
        stopSession()
        openLastStore()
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
            photos.downloader = session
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
        photos.downloader = nil
        readReports = ReadReports()
        hasCurrentChats = false
        isAccountConfirmed = false
        early = []
    }

    func handle(_ event: Event) {
        switch event.kind {
        case .account:
            guard let account = event.account else { return }
            openStore(of: account.id)
            accountName = account.name
            isAccountConfirmed = true
            let waiting = early
            early = []
            waiting.forEach(handle)
        case .threads, .message, .unpinned:
            guard isAccountConfirmed, let store else {
                early.append(event)
                return
            }
            if event.kind == .threads {
                chats = event.chats.map { Chat($0) }
                hasCurrentChats = true
                updateBadge()
                store.save(chats)
            } else if let message = event.message {
                // Meta sends the pinned message with the sync even when it is old; it
                // goes to the bar, not into the transcript, and never counts as unread.
                if message.pinned { store.savePinned(Message(message)) } else { receive(Message(message)) }
            } else if let id = event.threadID {
                store.removePinned(in: id)
            }
        case .connected:
            phase = .online
            photos.reconnected()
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

    /// Hands a message to the store. It counts and shows when it comes back in `take`.
    private func receive(_ message: Message) {
        store?.save(message)
    }

    /// Takes messages the store did not hold before. Those of others have raised the unread
    /// counts, and clear them again when the person sees them arrive.
    private func arrived(_ messages: [Message]) {
        // A restored message is old and already read: it never counts as unread,
        // and nothing here moves its chat, which stays where core put it. The
        // notifications (#27) take the same rule.
        let live = messages.filter { !$0.history && !isOwn($0) }
        live.forEach { readReports.note($0) }
        if live.contains(where: { $0.chatID == selection }) { readSelection() }
        updateBadge()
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
        store?.clearUnread(in: id)
        updateBadge()
    }

    /// Tells Meta the chat was read, without holding up the caller. Core logs a
    /// failure; the person is not told, and the next read tries again. An encrypted chat
    /// needs the IDs of the messages, so nothing is reported before they have come from
    /// the store; `take` calls again then.
    private func reportRead(_ id: Chat.ID) {
        guard let readMarker, let openChat, openChat.id == id, openChat.isLoaded,
              let read = readReports.take(chatID: id, lastActivity: chat(id)?.lastActivity,
                                          held: openChat.recent, account: accountID)
        else { return }
        readReport = Task {
            do {
                try await readMarker.markRead(read, in: id)
            } catch {
                readReports.forget(chatID: id, read)
            }
        }
    }

    private func updateBadge() {
        badge = totalUnread > 0 ? totalUnread.formatted() : nil
    }

    // MARK: Sending

    var canSend: Bool { phase == .online }

    /// Sends text to a chat. The confirmed message is shown from the result;
    /// the echo Meta delivers later has the same ID and is dropped by `receive`.
    func send(_ text: String, to chat: Chat) async throws {
        guard let session else { throw SendError(description: "not connected") }
        let message = try await session.send(text, to: chat.id)
        // After a sign-out the message belongs to no store here.
        guard self.session === session else { return }
        receive(Message(message))
    }

    // MARK: Photos

    /// Shows the full photo in a window of its own.
    func open(_ photo: Photo, of message: Message, name: String?) {
        openPhoto = OpenPhoto(photo.id, timestamp: message.timestamp, name: name, photos: photos)
        openWindow?(id: Self.photoWindowID)
    }

    /// The photo window has closed: the full photo leaves memory.
    func closePhoto() {
        openPhoto = nil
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
            photos.historyRestored()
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
