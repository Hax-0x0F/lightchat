import Foundation
import LightStore
import os

/// The way to one account's message store (ADR 0004): everything the app saves and reads
/// goes through one queue, in the order it was asked for, off the main thread.
///
/// What arrives while the store is still opening waits in the queue. What arrives while
/// it is writing is saved in one batch afterwards, so a restore of hundreds of messages
/// takes few transactions. When the store cannot be used, the queue goes on with a store
/// in memory for this launch and leaves the file and the key as they are.
final class StoreQueue {
    enum Output {
        /// The store is open: the chat list as it was last saved, the newest message of each
        /// chat and the unread counts. Always the first output.
        case opened(chats: [Chat], newest: [Message], unread: [Chat.ID: Int])
        /// Messages were saved; `isNew` says for each whether the store did not hold it before.
        /// The new ones raised the unread counts, which are given for all chats.
        case saved([Message], isNew: [Bool], unread: [Chat.ID: Int])
        /// The chat has no unread messages any more.
        case read(Chat.ID)
        /// The pinned message of a chat changed.
        case pinned(Message?, chatID: Chat.ID)
        case page(Page)
    }

    /// One page of a chat, oldest message first.
    nonisolated struct Page {
        var chatID: Chat.ID
        /// Whether it is the newest page and not an older one.
        var isNewest: Bool
        var messages: [Message]
        /// Read with the newest page only.
        var pinned: Message?
        /// Whether there may be more behind it.
        var hasOlder: Bool
    }

    nonisolated static let pageSize = 50

    private enum Work {
        case message(Message)
        case chats([Chat])
        case pin(Message)
        case unpin(Chat.ID)
        case clearUnread(Chat.ID)
        case read(Chat.ID, before: Message?)
        /// Gets nil when there is no store to ask.
        case ask((MessageStore?) async -> Void)
    }

    private enum Ending { case close, delete }

    let account: String
    private let location: StoreLocation
    /// Takes the outputs, on the main actor, in the order of the work.
    private var output: ((Output) -> Void)?
    private var store: MessageStore?
    /// Set once the queue has given up on the file.
    private var isInMemory = false
    private var pending: [Work] = []
    private var ending: Ending?
    private var worker: Task<Bool, Never>?
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "lightchat", category: "store")

    /// Opens the store of `account` after `earlier` has ended: a queue that still closes or
    /// deletes the same file.
    init(account: String, location: StoreLocation, after earlier: Task<Bool, Never>? = nil,
         output: ((Output) -> Void)? = nil) {
        self.account = account
        self.location = location
        self.output = output
        worker = Task {
            _ = await earlier?.value
            await open()
            return await run()
        }
    }

    // MARK: Work

    func save(_ message: Message) { add(.message(message)) }
    /// Replaces the stored chat list.
    func save(_ chats: [Chat]) { add(.chats(chats)) }
    func savePinned(_ message: Message) { add(.pin(message)) }
    func removePinned(in chatID: Chat.ID) { add(.unpin(chatID)) }
    /// Forgets the unread count of a chat, for good.
    func clearUnread(in chatID: Chat.ID) { add(.clearUnread(chatID)) }
    /// Reads the newest page of a chat, or the one before `message`; it comes as an output.
    func read(_ chatID: Chat.ID, before message: Message? = nil) { add(.read(chatID, before: message)) }

    /// Asks the store something, or writes something the app can do without, in its turn. Nil
    /// when that fails or the queue has ended. A failure does not send the queue to memory, as
    /// one of a message does: a thumbnail that was not saved is fetched again.
    func ask<Answer: Sendable>(
        _ body: @escaping @Sendable (MessageStore) async throws(StoreError) -> Answer
    ) async -> Answer? {
        guard ending == nil else { return nil }
        return await withCheckedContinuation { done in
            add(.ask { store in
                do {
                    guard let store else { throw StoreError.closed }
                    done.resume(returning: try await body(store))
                } catch {
                    Self.log(error as? StoreError ?? .closed, "going on without the answer")
                    done.resume(returning: nil)
                }
            })
        }
    }

    /// Saves what waits and closes the store. Nothing comes out any more.
    @discardableResult
    func close() -> Task<Bool, Never> { end(.close) }

    /// Forgets what waits and deletes the store and its key. A write on its way ends first, and
    /// none follows, so nothing brings the file back. The result says whether all of it is gone.
    @discardableResult
    func deleteEverything() -> Task<Bool, Never> {
        let dropped = pending
        pending = []
        for case .ask(let answer) in dropped { Task { await answer(nil) } }
        return end(.delete)
    }

    /// Waits until everything asked for so far is done.
    func settle() async {
        while let worker { _ = await worker.value }
    }

    private func add(_ work: Work) {
        guard ending == nil else { return }
        pending.append(work)
        start()
    }

    private func end(_ ending: Ending) -> Task<Bool, Never> {
        output = nil
        self.ending = ending
        return start()
    }

    @discardableResult
    private func start() -> Task<Bool, Never> {
        if let worker { return worker }
        let task = Task { await run() }
        worker = task
        return task
    }

    /// Works until nothing waits. Nothing suspends between the last look at `pending` and
    /// `ending` and the end of the worker, so no work is left behind.
    private func run() async -> Bool {
        while !pending.isEmpty {
            let work = pending
            pending = []
            await perform(work)
        }
        defer { worker = nil }
        switch ending {
        case nil: return true
        case .close:
            await store?.close()
            return true
        case .delete:
            await store?.close()
            let (kind, succeeded) = await Self.delete(account: account, at: location)
            if let kind { Self.logger.error("Deleting the message store failed: \(kind, privacy: .public)") }
            return succeeded
        }
    }

    private func perform(_ work: [Work]) async {
        var messages: [Message] = []
        var chats: [Chat]?
        for item in work {
            switch item {
            case .message(let message):
                messages.append(message)
            case .chats(let list):
                chats = list // each list replaces the one before
            case .pin(let message):
                await attempt { store throws(StoreError) in try await store.savePinned(message) }
                output?(.pinned(message, chatID: message.chatID))
            case .unpin(let chatID):
                await attempt { store throws(StoreError) in try await store.removePinned(in: chatID) }
                output?(.pinned(nil, chatID: chatID))
            case .clearUnread(let chatID):
                await write(messages) // the person has read what came before
                messages = []
                await attempt { store throws(StoreError) in try await store.setUnread(0, in: chatID) }
                output?(.read(chatID))
            case .read(let chatID, let before):
                await write(messages) // what came before the read has to be in it
                messages = []
                await readPage(chatID, before: before)
            case .ask(let answer):
                await write(messages) // the question may be about one of them
                messages = []
                await answer(store)
            }
        }
        await write(messages)
        if let chats { await attempt { store throws(StoreError) in try await store.saveChats(chats) } }
    }

    private func write(_ messages: [Message]) async {
        guard !messages.isEmpty else { return }
        let account = account
        let isNew = await attempt { store throws(StoreError) in
            try await store.save(messages, countingUnreadFor: account)
        }
        let unread = await unreadCounts()
        output?(.saved(await asStored(messages, isNew: isNew), isNew: isNew ?? messages.map { _ in true }, unread: unread))
    }

    /// The messages with the attachments the store has now: without their sources, and for a
    /// known message with those that only an earlier copy had.
    private func asStored(_ messages: [Message], isNew: [Bool]?) async -> [Message] {
        let changed = messages.indices.filter { !messages[$0].attachments.isEmpty || isNew?[$0] == false }
        guard !changed.isEmpty else { return messages }
        return await attempt { store throws(StoreError) in
            var messages = messages
            for index in changed {
                messages[index].attachments = try await store.attachments(ofMessage: messages[index].id, in: messages[index].chatID)
            }
            return messages
        } ?? messages
    }

    /// The stored counts, without those the person has just cleared.
    private func unreadCounts() async -> [Chat.ID: Int] {
        var counts = await attempt { store throws(StoreError) in try await store.unreadCounts() } ?? [:]
        for case .clearUnread(let chatID) in pending { counts[chatID] = nil }
        return counts
    }

    private func readPage(_ chatID: Chat.ID, before: Message?) async {
        guard output != nil else { return }
        let page = await attempt { store throws(StoreError) in
            let messages = try await store.messages(in: chatID, before: before, limit: Self.pageSize)
            let pinned = before == nil ? try await store.pinnedMessage(in: chatID) : nil
            return Page(chatID: chatID, isNewest: before == nil, messages: messages.reversed(), pinned: pinned,
                        hasOlder: messages.count == Self.pageSize)
        }
        output?(.page(page ?? Page(chatID: chatID, isNewest: before == nil, messages: [], hasOlder: false)))
    }

    // MARK: Opening and failing

    private func open() async {
        // A sign-out may have come first: then there is nothing to open.
        guard ending != .delete else { return }
        do {
            store = try await Self.openFile(account: account, at: location)
        } catch {
            await goOnInMemory(after: error)
        }
        let chats = await attempt { store throws(StoreError) in try await store.chats() }
        let newest = await attempt { store throws(StoreError) in try await store.newestMessages() }
        output?(.opened(chats: chats ?? [], newest: newest ?? [], unread: await unreadCounts()))
    }

    @concurrent
    private nonisolated static func openFile(account: String, at location: StoreLocation) async throws(StoreError) -> MessageStore {
        let key = try location.key(account)
        var store: MessageStore
        do throws(StoreError) {
            store = try await .open(directory: location.directory, account: account, key: key)
        } catch .keyRejected {
            // The key is lost or the file is damaged: nothing can read it again.
            await log(.keyRejected, "starting a new one")
            try MessageStore.deleteEverything(directory: location.directory, account: account)
            store = try await .open(directory: location.directory, account: account, key: key)
        }
        try await location.fill?(store)
        return store
    }

    /// Runs `body` on the store. When it fails, runs it once more on a store in memory,
    /// which the queue then keeps. Nil only when that fails too.
    @discardableResult
    private func attempt<Result: Sendable>(
        _ body: @Sendable (MessageStore) async throws(StoreError) -> Result
    ) async -> Result? {
        guard let store else { return nil }
        do {
            return try await body(store)
        } catch {
            guard !isInMemory else {
                Self.log(error, "giving up")
                return nil
            }
            await goOnInMemory(after: error)
            guard let memory = self.store else { return nil }
            return try? await body(memory)
        }
    }

    /// For a Keychain or a file that cannot be used: goes on with a store in memory and
    /// deletes nothing. When the file was open, the chat list, the unread counts and the newest
    /// page of each chat move along, so that what the app shows stays, and a known message stays known.
    /// Thumbnails do not: they would fill the memory. A photo that comes into view is fetched again.
    private func goOnInMemory(after error: StoreError) async {
        Self.log(error, "using memory for this launch")
        isInMemory = true
        let file = store
        store = try? await MessageStore.inMemory()
        guard let file, let store else { return }
        for (chatID, count) in (try? await file.unreadCounts()) ?? [:] {
            try? await store.setUnread(count, in: chatID)
        }
        if let chats = try? await file.chats() {
            try? await store.saveChats(chats)
            for chat in chats {
                if var page = try? await file.messages(in: chat.id, limit: Self.pageSize) {
                    for index in page.indices {
                        for position in page[index].attachments.indices {
                            page[index].attachments[position].source = try? await file.source(
                                ofAttachment: position, message: page[index].id, in: chat.id)
                        }
                    }
                    _ = try? await store.save(page.reversed())
                }
                if let pinned = try? await file.pinnedMessage(in: chat.id) {
                    try? await store.savePinned(pinned)
                }
            }
        }
        await file.close()
    }

    @concurrent
    private nonisolated static func delete(account: String, at location: StoreLocation) async -> (String?, Bool) {
        var failure: StoreError?
        do {
            try MessageStore.deleteEverything(directory: location.directory, account: account)
        } catch { failure = error }
        // Without its key a file that stayed is unreadable, so this runs in any case.
        do {
            try location.deleteKey(account)
        } catch { failure = failure ?? error }
        return (failure?.kind, failure == nil)
    }

    /// The kind of a failure and nothing else: no text, name, ID or key.
    private static func log(_ error: StoreError, _ outcome: StaticString) {
        logger.error("The message store failed: \(error.kind, privacy: .public); \(outcome, privacy: .public)")
    }
}

nonisolated extension StoreError {
    /// What failed, for the log.
    var kind: String {
        switch self {
        case .invalidKey: "invalid key"
        case .invalidAccount: "invalid account"
        case .keyRejected: "key rejected"
        case .newerSchema(let found, let supported): "schema \(found) is newer than \(supported)"
        case .migrationFailed(let from, let to, let code, _): "migration from \(from) to \(to), SQLite \(code)"
        case .closed: "closed"
        case .database(let code, _): "SQLite \(code)"
        case .file(let code, _): "file \(code)"
        case .keychain(let status): "Keychain \(status)"
        }
    }
}
