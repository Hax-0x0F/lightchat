import AppKit
import Foundation
import LightCore
@testable import LightStore
import Synchronization
import Testing
@testable import Lightchat

// The app on top of the message store. Each test has a folder, defaults and a key of its
// own: none touches the real store, its Keychain items or a session.

extension StoreLocation {
    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The names of the files in the folder.
    var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }
}

private extension MessageStore {
    /// SQLite answers as on a full disk: `SQLITE_FULL` for whatever needs another page.
    func refuseToGrow() throws(StoreError) {
        try database?.execute("PRAGMA max_page_count = 1")
    }
}

extension AppModel {
    /// Selects a chat and returns the IDs it shows, once the store has nothing left to do.
    func shown(in chat: String) async -> [String] {
        selection = chat
        await store?.settle()
        return openChat?.messages.map(\.id) ?? []
    }
}

@MainActor
final class StoreTests {
    private let suite = "lightchat-tests." + UUID().uuidString
    private let defaults: UserDefaults
    private var location = StoreLocation.temporary()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suite)
        location.remove()
        NSApplication.shared.dockTile.badgeLabel = nil
    }

    // MARK: Builders

    /// A launch of the app: what it knows comes from the defaults and the store only.
    private func launch() -> AppModel {
        AppModel(defaults: defaults, storeLocation: location)
    }

    /// Ends a launch the way quitting does.
    private func quit(_ model: AppModel) async {
        await model.prepareToQuit()
    }

    private func event(_ json: String) throws -> Event {
        try JSONDecoder().decode(Event.self, from: Data(json.utf8))
    }

    private func account(_ id: String = "me") throws -> Event {
        try event(#"{"type":"account","account":{"id":"\#(id)","name":"Test User"}}"#)
    }

    private func threads(_ ids: String...) throws -> Event {
        let chats = ids.enumerated().map { index, id in
            #"{"id":"\#(id)","name":"Chat \#(id)","kind":"group","encrypted":true,"last_activity_ms":\#((100 - index) * 1000),"participants":[{"id":"other","name":"Someone"}]}"#
        }
        return try event(#"{"type":"threads","threads":[\#(chats.joined(separator: ","))]}"#)
    }

    private func message(_ id: String, in chat: String = "a", from sender: String = "other", _ text: String = "invented",
                         at seconds: Int, extra: String = "") throws -> Event {
        try event(#"{"type":"message","message":{"id":"\#(id)","thread_id":"\#(chat)","sender_id":"\#(sender)","text":"\#(text)","timestamp_ms":\#(seconds * 1000),"encrypted":true\#(extra)}}"#)
    }

    // MARK: Across launches

    @Test func messagesAndTheChatListSurviveARestart() async throws {
        let first = launch()
        for event in [try account(), try threads("a", "b"), try message("1", at: 10), try message("2", from: "me", at: 11)] {
            first.handle(event)
        }
        await quit(first)

        // No event at all, as without a network.
        let second = launch()
        second.openLastStore()
        await second.store?.settle()
        #expect(second.chats == first.chats)
        #expect(second.chats.map(\.id) == ["a", "b"])
        #expect(second.accountID == "me")
        #expect(await second.shown(in: "a") == ["1", "2"])
        #expect(second.openChat?.messages.map(second.isOwn) == [false, true])
        #expect(second.preview(for: second.chats[0]) == ChatPreview(StoredPreview(kind: .text, text: "invented", senderID: "me")))
        #expect(second.openChat?.messages.first?.text == "invented")
    }

    @Test func aStoredListNeverReplacesTheOneFromMeta() async throws {
        let first = launch()
        first.handle(try account())
        first.handle(try threads("old"))
        await quit(first)

        let second = launch()
        second.openLastStore()
        second.handle(try account()) // before the store has opened
        second.handle(try threads("new", "old"))
        await second.store?.settle()
        #expect(second.chats.map(\.id) == ["new", "old"])
        await quit(second)
        let third = launch()
        third.openLastStore()
        await third.store?.settle()
        #expect(third.chats.map(\.id) == ["new", "old"])
    }

    @Test func aKnownMessageDoesNotCountAsUnread() async throws {
        let first = launch()
        first.handle(try account())
        first.handle(try threads("a"))
        first.handle(try message("1", at: 10))
        await first.store?.settle()
        #expect(first.unread == ["a": 1])
        first.handle(try message("1", at: 10))
        await first.store?.settle()
        #expect(first.unread == ["a": 1])
        await quit(first)

        // Meta's first sync carries the last messages again.
        let second = launch()
        second.handle(try account())
        second.handle(try message("1", at: 10))
        await second.store?.settle()
        #expect(second.unread == ["a": 1])
        second.handle(try message("2", at: 11))
        await second.store?.settle()
        #expect(second.unread == ["a": 2])
        #expect(await second.shown(in: "a") == ["1", "2"])
    }

    @Test func theUnreadCountAndTheBadgeSurviveARestartUntilTheChatIsRead() async throws {
        let first = launch()
        first.handle(try account())
        first.handle(try threads("a", "b"))
        first.handle(try message("1", at: 10))
        first.handle(try message("2", at: 11))
        first.handle(try message("3", in: "b", at: 12))
        first.handle(try message("own", in: "b", from: "me", at: 13))
        first.handle(try message("hidden", in: "unlisted", at: 14))
        await quit(first)

        let second = launch()
        second.openLastStore()
        await second.store?.settle()
        #expect(second.unread == ["a": 2, "b": 1, "unlisted": 1])
        #expect(second.totalUnread == 3) // a chat without a row cannot be opened, so it does not count
        #expect(second.badge == 3.formatted())
        // The first sync brings a new chat list and the last messages again.
        second.handle(try account())
        second.handle(try threads("b", "a"))
        second.handle(try message("2", at: 11))
        await second.store?.settle()
        #expect(second.totalUnread == 3)
        second.selection = "a"
        #expect(second.totalUnread == 1) // at once
        await quit(second)

        let third = launch()
        third.openLastStore()
        await third.store?.settle()
        #expect(third.totalUnread == 1)
        #expect(third.badge == 1.formatted())
        #expect(third.unread["a"] == nil)
        third.signOut()
        #expect(third.totalUnread == 0)
        #expect(third.badge == nil)
        third.handle(try account())
        third.handle(try threads("a", "b"))
        await third.store?.settle()
        #expect(third.unread == [:])
    }

    @Test func aMessageThePersonSeesArriveLeavesNoCountBehind() async throws {
        let first = launch()
        first.isInFront = { true }
        first.handle(try account())
        first.handle(try threads("a"))
        #expect(await first.shown(in: "a") == [])
        first.handle(try message("1", at: 10))
        await first.store?.settle()
        #expect(first.unread == [:])
        await quit(first)
        let second = launch()
        second.openLastStore()
        await second.store?.settle()
        #expect(second.unread == [:])
    }

    // MARK: Order

    @Test func eventsBeforeTheStoreOpensAreKeptInOrder() async throws {
        let gate = DispatchSemaphore(value: 0)
        let key = Data(repeating: 1, count: 32)
        location.key = { _ in
            gate.wait() // the Keychain waits for the person
            return key
        }
        let model = launch()
        // Before the account is known, and then before the store is open.
        model.handle(try threads("a"))
        model.handle(try message("1", "first text", at: 10))
        model.handle(try account())
        model.handle(try message("1", "second text", at: 10))
        model.handle(try message("p", at: 1, extra: #","pinned":true"#))
        model.handle(try event(#"{"type":"unpinned","thread_id":"a"}"#))
        for number in 2...300 { model.handle(try message("\(number)", at: 10 + number)) }
        #expect(model.chats.map(\.id) == ["a"]) // the list does not wait
        model.selection = "a"
        #expect(model.openChat?.isLoaded == false)
        gate.signal()
        await model.store?.settle()
        #expect(model.openChat?.messages.map(\.id) == (251...300).map(String.init))
        #expect(model.openChat?.pinned == nil)
        while model.openChat?.hasOlder == true {
            model.readOlder()
            await model.store?.settle()
        }
        #expect(model.openChat?.messages.map(\.id) == (1...300).map(String.init))
        #expect(model.openChat?.messages.first?.text == "second text")
    }

    @Test func pagingReachesTheOldestMessageWithoutGapsOrDuplicates() async throws {
        let model = launch()
        model.handle(try account())
        // Three messages share each second, as encrypted ones may.
        for number in 0..<170 { model.handle(try message("m\(number)", at: 100 + number / 3)) }
        #expect(await model.shown(in: "a") == (120..<170).map { "m\($0)" })
        #expect(model.openChat?.hasOlder == true)

        model.readOlder()
        model.readOlder() // a second call while the page is on its way reads nothing twice
        model.handle(try message("late", at: 500))
        await model.store?.settle()
        #expect(model.openChat?.messages.map(\.id) == (70..<170).map { "m\($0)" } + ["late"])

        // Older than everything loaded: it waits for its page instead of leaving a gap.
        model.handle(try message("ancient", at: 1, extra: #","history":true"#))
        await model.store?.settle()
        #expect(model.openChat?.messages.first?.id == "m70")
        for _ in 0..<5 {
            model.readOlder()
            await model.store?.settle()
        }
        #expect(model.openChat?.messages.map(\.id) == ["ancient"] + (0..<170).map { "m\($0)" } + ["late"])
        #expect(model.openChat?.hasOlder == false)
    }

    @Test func leavingAChatFreesItsMessagesAndAnotherChatGetsItsOwn() async throws {
        let model = launch()
        model.handle(try account())
        for number in 0..<120 { model.handle(try message("a\(number)", at: number)) }
        model.handle(try message("b1", in: "b", at: 5))
        #expect(await model.shown(in: "a").count == 50)
        model.readOlder()
        model.selection = "b" // with a's older page on its way
        #expect(model.openChat?.messages.isEmpty == true)
        model.selection = "a"
        await model.store?.settle()
        #expect(model.openChat?.messages.map(\.id) == (70..<120).map { "a\($0)" })
        #expect(await model.shown(in: "b") == ["b1"])
        model.selection = nil
        #expect(model.openChat == nil)
    }

    @Test func anOwnMessageAndItsEchoStayOne() async throws {
        let model = launch()
        model.handle(try account())
        #expect(await model.shown(in: "a") == [])
        model.handle(try message("sent", from: "me", "hello", at: 10)) // the result of the send
        model.handle(try message("answer", at: 11))
        model.handle(try message("sent", from: "me", "hello", at: 12)) // the echo, with Meta's time
        await model.store?.settle()
        // The same order as when the chat is opened again.
        #expect(model.openChat?.messages.map(\.id) == ["answer", "sent"])
        #expect(await model.shown(in: "b") == [])
        #expect(await model.shown(in: "a") == ["answer", "sent"])
    }

    @Test func aReadableCopyReplacesAnUndecryptableOneButNotTheOtherWayRound() async throws {
        let model = launch()
        model.handle(try account())
        #expect(await model.shown(in: "a") == [])
        model.handle(try message("1", "", at: 10, extra: #","undecryptable":true"#))
        model.handle(try message("1", "readable", at: 10))
        model.handle(try message("1", "", at: 10, extra: #","undecryptable":true"#))
        await model.store?.settle()
        #expect(model.openChat?.messages.map(\.text) == ["readable"])
        let chat = Chat(id: "a", name: "", kind: .direct, encrypted: true, lastActivity: .distantPast)
        #expect(model.preview(for: chat)?.text == "readable")
    }

    @Test func aPinnedMessageGoesToTheBarAndLeavesItAgain() async throws {
        let first = launch()
        first.handle(try account())
        first.handle(try message("1", at: 10))
        first.handle(try message("p", "pinned", at: 1, extra: #","pinned":true"#))
        #expect(await first.shown(in: "a") == ["1"])
        #expect(first.openChat?.pinned?.id == "p")
        #expect(first.unread["a"] ?? 0 <= 1) // the pinned one never counts
        await quit(first)

        let second = launch()
        second.openLastStore()
        #expect(await second.shown(in: "a") == ["1"])
        #expect(second.openChat?.pinned?.text == "pinned")
        second.handle(try account())
        second.handle(try event(#"{"type":"unpinned","thread_id":"a"}"#))
        await second.store?.settle()
        #expect(second.openChat?.pinned == nil)
        #expect(await second.shown(in: "b") == [])
        #expect(await second.shown(in: "a") == ["1"])
        #expect(second.openChat?.pinned == nil)
    }

    // MARK: Accounts

    @Test func anotherAccountGetsItsOwnStore() async throws {
        let first = launch()
        first.handle(try account("one"))
        first.handle(try threads("a"))
        first.handle(try message("1", at: 10))
        await quit(first)

        let second = launch()
        second.openLastStore()
        #expect(await second.shown(in: "a") == ["1"])
        second.handle(try threads("z")) // whose list this is, only the next event says
        second.handle(try account("two"))
        #expect(second.selection == nil)
        #expect(second.accountID == "two")
        await second.store?.settle()
        #expect(second.chats.map(\.id) == ["z"])
        #expect(await second.shown(in: "a") == [])
        second.handle(try message("2", at: 20))
        await quit(second)

        let third = launch()
        third.openLastStore()
        #expect(third.accountID == "two")
        #expect(await third.shown(in: "a") == ["2"])
        third.handle(try account("one"))
        await third.store?.settle()
        #expect(third.chats.map(\.id) == ["a"])
        #expect(await third.shown(in: "a") == ["1"])
    }

    @Test func aSignOutDeletesTheStoreWithAWriteOnItsWay() async throws {
        let deleted = Mutex<[String]>([])
        await confirmation { keyDeleted in
            location.deleteKey = { account in
                deleted.withLock { $0.append(account) }
                keyDeleted()
            }
            let model = launch()
            model.handle(try! account())
            model.handle(try! threads("a"))
            await model.store?.settle()
            #expect(location.files.contains("messages-me.db"))

            // One batch is being written, another one waits.
            let store = model.store
            for number in 0..<400 { model.handle(try! message("\(number)", at: number)) }
            await Task.yield()
            for number in 400..<800 { model.handle(try! message("\(number)", at: number)) }
            model.signOut()
            #expect(model.chats.isEmpty && model.openChat == nil && model.store == nil && model.unread.isEmpty)
            store?.save(Message(id: "late", chatID: "a", senderID: "me", text: "", timestamp: .now)) // a late result
            await store?.settle()
        }
        #expect(location.files == [])
        #expect(deleted.withLock(\.self) == ["me"])

        // Nothing is remembered, and the next sign-in starts empty.
        let next = launch()
        next.openLastStore()
        #expect(next.store == nil)
        next.handle(try account())
        #expect(await next.shown(in: "a") == [])
    }

    @Test func signingInAgainRightAfterASignOutWaitsForTheDeletion() async throws {
        let model = launch()
        model.handle(try account())
        for number in 0..<300 { model.handle(try message("\(number)", at: number)) }
        model.signOut()
        model.handle(try account())
        model.handle(try message("new", at: 1))
        #expect(await model.shown(in: "a") == ["new"])
        await quit(model)
        let next = launch()
        next.finishSignOut() // the finished deletion does not run again
        next.openLastStore()
        #expect(await next.shown(in: "a") == ["new"])
    }

    @Test func aDeletionThatDidNotFinishRunsAtTheNextStart() async throws {
        location.deleteKey = { _ throws(StoreError) in throw .keychain(errSecInteractionNotAllowed) }
        let first = launch()
        first.handle(try account())
        first.handle(try message("1", at: 10))
        await first.store?.settle()
        let store = first.store
        first.signOut()
        await store?.settle()

        await confirmation { keyDeleted in
            location.deleteKey = { _ in keyDeleted() }
            let next = launch()
            next.finishSignOut()
            await next.prepareToQuit()
        }
        #expect(location.files == [])
    }

    // MARK: When the store fails

    @Test func aRejectedKeyStartsANewStore() async throws {
        let first = launch()
        first.handle(try account())
        first.handle(try message("1", at: 10))
        await quit(first)

        let lost = Data(repeating: 9, count: 32) // the item was lost, so there is a new key
        location.key = { _ in lost }
        let second = launch()
        second.openLastStore()
        #expect(await second.shown(in: "a") == [])
        second.handle(try account())
        second.handle(try message("2", at: 20))
        await quit(second)
        let third = launch()
        third.openLastStore()
        #expect(await third.shown(in: "a") == ["2"])
    }

    @Test func anUnreadableKeychainDeletesNothingAndTheAppRunsFromMemory() async throws {
        let first = launch()
        first.handle(try account())
        first.handle(try message("1", at: 10))
        await quit(first)
        let file = location.directory.appending(path: "messages-me.db")
        let before = try Data(contentsOf: file)

        let key = location.key
        location.key = { _ throws(StoreError) in throw .keychain(errSecInteractionNotAllowed) }
        let second = launch()
        second.openLastStore()
        second.handle(try account())
        second.handle(try threads("a"))
        second.handle(try message("2", at: 20))
        #expect(await second.shown(in: "a") == ["2"])
        #expect(second.chats.map(\.id) == ["a"])
        await quit(second)
        #expect(try Data(contentsOf: file) == before)

        location.key = key
        let third = launch()
        third.openLastStore()
        #expect(await third.shown(in: "a") == ["1"])
    }

    @Test func aFullDiskKeepsWhatIsShownAndDeletesNothing() async throws {
        let opened = Mutex<MessageStore?>(nil)
        location.fill = { store in opened.withLock { $0 = store } }
        let model = launch()
        model.handle(try account())
        model.handle(try threads("a"))
        for number in 0..<60 { model.handle(try message("m\(number)", at: number)) }
        model.handle(try message("p", "pinned", at: 1, extra: #","pinned":true"#))
        #expect(await model.shown(in: "a") == (10..<60).map { "m\($0)" })
        model.selection = nil
        let unread = try #require(model.unread["a"])

        try await #require(opened.withLock(\.self)).refuseToGrow()
        let long = String(repeating: "invented ", count: 20_000)
        model.handle(try message("new", long, at: 100))
        model.handle(try message("m59", at: 59)) // known, also without the file
        await model.store?.settle()
        #expect(model.unread["a"] == unread + 1)
        #expect(await model.shown(in: "a") == (11..<60).map { "m\($0)" } + ["new"])
        #expect(model.openChat?.pinned?.id == "p")
        #expect(model.chats.map(\.id) == ["a"])
        await quit(model)

        // The next launch has what was saved before.
        location.fill = nil
        let next = launch()
        next.openLastStore()
        #expect(await next.shown(in: "a") == (10..<60).map { "m\($0)" })
    }

    // MARK: On disk

    @Test func theFilesOfTheAppHoldNoText() async throws {
        let model = launch()
        model.handle(try account())
        model.handle(try threads("KNOWNTEXT"))
        model.handle(try message("1", in: "KNOWNTEXT", "KNOWNTEXT", at: 10))
        await model.store?.settle()
        #expect(location.files.contains("messages-me.db"))
        for name in location.files {
            let data = try Data(contentsOf: location.directory.appending(path: name))
            #expect(data.range(of: Data("SQLite format 3".utf8)) == nil)
            #expect(data.range(of: Data("KNOWNTEXT".utf8)) == nil)
        }
    }
}
