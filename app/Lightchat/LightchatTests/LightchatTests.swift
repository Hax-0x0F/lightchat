import AppKit
import Foundation
import LightCore
import LightStore
import Testing
@testable import Lightchat

// These tests run inside the app, so `AppModel` must not start a session or read
// the Keychain under them (see `runsUnitTests`). They use fakes: no test ever
// holds a real PIN, and a PIN is never sent anywhere but to a fake.

@MainActor
struct HistoryTests {
    /// A fake for what `Session` offers: records each PIN it gets, never talks to Meta.
    final class FakeRestorer: HistoryRestorer {
        var pins: [String] = []
        var error: RestoreHistoryError?

        func restoreHistory(pin: String) throws(RestoreHistoryError) {
            pins.append(pin)
            if let error { throw error }
        }
    }

    let suite = "lightchat-tests." + UUID().uuidString
    let defaults: UserDefaults
    let model: AppModel
    let restorer = FakeRestorer()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        model = AppModel(defaults: defaults)
        model.historyRestorer = restorer
        model.handle(accountEvent)
    }

    // MARK: Builders

    private func event(_ json: String) throws -> Event {
        try JSONDecoder().decode(Event.self, from: Data(json.utf8))
    }

    private var accountEvent: Event { try! event(#"{"type":"account","account":{"id":"me","name":"Test User"}}"#) }

    private func historyEvent(_ state: String, attempts: Int? = nil) throws -> Event {
        let extra = attempts.map { #","attempts_remaining":\#($0)"# } ?? ""
        return try event(#"{"type":"history","history":{"state":"\#(state)"\#(extra)}}"#)
    }

    private func messageEvent(_ id: String, thread: String, from sender: String = "other", at seconds: Int,
                              history: Bool = false) throws -> Event {
        try event(#"{"type":"message","message":{"id":"\#(id)","thread_id":"\#(thread)","sender_id":"\#(sender)","text":"text \#(id)","timestamp_ms":\#(seconds * 1000),"encrypted":true,"history":\#(history)}}"#)
    }

    private func threadsEvent(_ ids: [String]) throws -> Event {
        let chats = ids.enumerated().map { index, id in
            #"{"id":"\#(id)","name":"Chat \#(id)","kind":"direct","encrypted":true,"last_activity_ms":\#((100 - index) * 1000)}"#
        }
        return try event(#"{"type":"threads","threads":[\#(chats.joined(separator: ","))]}"#)
    }

    // MARK: The unit tests never reach a real session

    @Test func aModelUnderTestStartsNoSession() {
        #expect(AppModel.runsUnitTests) // the guard sees the test run, so it holds on a Mac with a session
        #expect(model.phase == .signedOut)
        #expect(model.history == nil)
    }

    // MARK: Unread counts and order

    @Test func historyMessagesDoNotChangeUnreadCountsOrTheChatOrder() async throws {
        defer { NSApplication.shared.dockTile.badgeLabel = nil }
        try model.handle(threadsEvent(["a", "b", "c"]))
        let order = model.chats.map(\.id)

        // A live message from someone else counts: the control for what follows.
        try model.handle(messageEvent("live", thread: "a", at: 5000))
        await model.store?.settle()
        #expect(model.unread == ["a": 1])

        // Restored messages, in the same chat and in others, count for nothing.
        try model.handle(messageEvent("old1", thread: "a", at: 10, history: true))
        try model.handle(messageEvent("old2", thread: "b", at: 11, history: true))
        try model.handle(messageEvent("old3", thread: "c", from: "me", at: 12, history: true))
        await model.store?.settle()
        #expect(model.unread == ["a": 1])
        #expect(model.totalUnread == 1)
        #expect(model.chats.map(\.id) == order)
        #expect(await model.shown(in: "b") == ["old2"])
    }

    @Test func aRestoreOf250MessagesKeepsEachChatSortedAndWithoutDuplicates() async throws {
        defer { NSApplication.shared.dockTile.badgeLabel = nil }
        let chats = ["a", "b", "c", "d", "e"]
        try model.handle(threadsEvent(chats))
        // 50 messages per chat, with times in a scrambled but fixed order, and the
        // chats interleaved as core's pages would arrive them.
        let times = (0..<50).map { ($0 * 17) % 50 } // 17 and 50 share no factor: a permutation
        var arrivals: [(thread: String, id: String, at: Int)] = []
        for slot in 0..<50 {
            for chat in chats {
                arrivals.append((chat, "\(chat)\(slot)", 1000 + times[slot] * 60))
            }
        }
        for arrival in arrivals {
            try model.handle(messageEvent(arrival.id, thread: arrival.thread, at: arrival.at, history: true))
        }
        // The same page again, as core fetches it at the next start: nothing doubles.
        for arrival in arrivals.prefix(25) {
            try model.handle(messageEvent(arrival.id, thread: arrival.thread, at: arrival.at, history: true))
        }
        for chat in chats {
            #expect(await model.shown(in: chat).count == 50)
            let list = try #require(model.openChat?.messages)
            #expect(list.map(\.timestamp) == list.map(\.timestamp).sorted())
            #expect(Set(list.map(\.id)).count == 50)
        }
        #expect(model.totalUnread == 0)
    }

    @Test(arguments: [true, false])
    func messagesWithTheSameTimeKeepTheirArrivalOrder(whileOpen: Bool) async throws {
        if whileOpen { #expect(await model.shown(in: "a") == []) }
        for id in ["first", "second", "third"] {
            try model.handle(messageEvent(id, thread: "a", at: 500, history: true))
        }
        try model.handle(messageEvent("earlier", thread: "a", at: 100, history: true))
        try model.handle(messageEvent("later", thread: "a", at: 900))
        #expect(await model.shown(in: "a") == ["earlier", "first", "second", "third", "later"])
    }

    // MARK: The prompt

    @Test func needsPINOpensTheSheetAndNotNowIsRemembered() throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        try model.handle(historyEvent("needs_pin"))
        #expect(model.history == .needsPIN)
        #expect(model.isPINSheetPresented)

        model.skipPIN()
        #expect(!model.isPINSheetPresented)

        // The next start: the same defaults, a new model. Core asks again, the app does not.
        let next = AppModel(defaults: defaults)
        next.handle(accountEvent)
        try next.handle(historyEvent("needs_pin"))
        #expect(next.history == .needsPIN)
        #expect(!next.isPINSheetPresented)

        // Settings still reaches the prompt.
        #expect(next.canEnterPIN)
        next.askForPIN()
        #expect(next.isPINSheetPresented)

        // Another account is asked.
        let other = AppModel(defaults: defaults)
        other.handle(try event(#"{"type":"account","account":{"id":"someone-else","name":"Other"}}"#))
        try other.handle(historyEvent("needs_pin"))
        #expect(other.isPINSheetPresented)
    }

    @Test func aFinishedRestoreForgetsNotNowAndStoresNoPIN() throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        try model.handle(historyEvent("needs_pin"))
        model.skipPIN()
        model.restoreHistory(pin: "135790") // a made-up value; the fake never sends it
        try model.handle(historyEvent("restored"))
        #expect(model.history == .restored)

        let stored = defaults.persistentDomain(forName: suite) ?? [:]
        #expect(!stored.keys.contains { $0.contains("Not") }) // Not Now is gone
        #expect(!String(describing: stored).contains("135790"))

        let next = AppModel(defaults: defaults)
        next.handle(accountEvent)
        try next.handle(historyEvent("needs_pin"))
        #expect(next.isPINSheetPresented) // the history device was lost: ask again
    }

    @Test func thePINGoesToTheSessionOnceAndAWrongPINIsNotRetried() throws {
        try model.handle(historyEvent("needs_pin"))
        model.restoreHistory(pin: "135790")
        #expect(restorer.pins == ["135790"])
        #expect(model.history == .restoring)

        try model.handle(historyEvent("wrong_pin", attempts: 2))
        #expect(model.history == .wrongPIN(attemptsRemaining: 2))
        #expect(model.isPINSheetPresented)
        #expect(restorer.pins == ["135790"]) // not sent again by itself

        model.restoreHistory(pin: "246802")
        try model.handle(historyEvent("pin_limit"))
        #expect(model.history == .pinLimit)
        #expect(model.isPINSheetPresented) // the sheet says so
        #expect(!model.canEnterPIN) // and nothing asks again
        model.closePINSheet()
        #expect(!model.isPINSheetPresented)
        #expect(restorer.pins.count == 2)
    }

    @Test func unavailableAndFailedStopTheAsking() throws {
        for state in ["unavailable", "failed"] {
            let model = AppModel(defaults: defaults)
            try model.handle(historyEvent("needs_pin"))
            try model.handle(historyEvent(state))
            #expect(!model.canEnterPIN)
        }
    }

    @Test func restoreErrorsShowInTheState() throws {
        try model.handle(historyEvent("needs_pin"))
        restorer.error = .busy
        model.restoreHistory(pin: "135790")
        #expect(model.history == .restoring)

        restorer.error = .alreadyRestored
        model.restoreHistory(pin: "135790")
        #expect(!model.isPINSheetPresented)

        restorer.error = .noEncryptionDevice
        model.restoreHistory(pin: "135790")
        #expect(model.history == .failed)
    }

    @Test func aHistoryStateFromTheFutureChangesNothing() throws {
        try model.handle(historyEvent("needs_pin"))
        try model.handle(historyEvent("from_the_future"))
        #expect(model.history == .needsPIN)
    }
}

@MainActor
struct ReadReceiptTests {
    /// A fake for what `Session` offers: records each report, never talks to Meta.
    final class FakeMarker: ReadMarker {
        struct Call: Equatable {
            var chat: String
            var ids: [String]
        }

        var calls: [Call] = []
        var fails = false

        func markRead(_ messages: [ReadMark], in chatID: String) async throws {
            calls.append(Call(chat: chatID, ids: messages.map(\.id)))
            if fails { throw MarkReadError(description: "not connected") }
        }
    }

    /// Whether the app is active with its window open, as a test says.
    final class Front {
        var isInFront = true
    }

    let model: AppModel
    let marker = FakeMarker()
    let front = Front()

    init() throws {
        model = AppModel()
        model.readMarker = marker
        model.isInFront = { [front] in front.isInFront }
        try model.handle(event(#"{"type":"account","account":{"id":"me","name":"Test User"}}"#))
        try chats(lastActivity: ["a": 100, "b": 90])
    }

    // MARK: Builders

    private func event(_ json: String) throws -> Event {
        try JSONDecoder().decode(Event.self, from: Data(json.utf8))
    }

    private func chats(lastActivity: [String: Int]) throws {
        let list = lastActivity.sorted { $0.value > $1.value }.map { id, seconds in
            #"{"id":"\#(id)","name":"Chat","kind":"direct","encrypted":true,"last_activity_ms":\#(seconds * 1000)}"#
        }
        try model.handle(event(#"{"type":"threads","threads":[\#(list.joined(separator: ","))]}"#))
    }

    private func arrive(_ id: String, in chat: String = "a", from sender: String = "other", at seconds: Int,
                        history: Bool = false, pinned: Bool = false) throws {
        try model.handle(event(#"{"type":"message","message":{"id":"\#(id)","thread_id":"\#(chat)","sender_id":"\#(sender)","text":"x","timestamp_ms":\#(seconds * 1000),"encrypted":true,"history":\#(history),"pinned":\#(pinned)}}"#))
    }

    /// The reports made so far, once the store has nothing left to do and the latest one ended.
    private func reports() async -> [FakeMarker.Call] {
        await model.store?.settle()
        await model.readReport?.value
        return marker.calls
    }

    private func call(_ chat: String, _ ids: String...) -> FakeMarker.Call {
        FakeMarker.Call(chat: chat, ids: ids)
    }

    private func clearBadge() {
        NSApplication.shared.dockTile.badgeLabel = nil
    }

    // MARK: Reports

    @Test func aSelectedChatIsReportedOncePerNewPoint() async throws {
        defer { clearBadge() }
        // Nothing held: unread since before the app started.
        model.selection = "a"
        #expect(await reports() == [call("a")])
        model.selection = "b"
        #expect(await reports() == [call("a"), call("b")])
        model.selection = "a"
        model.readSelection()
        #expect(await reports() == [call("a"), call("b")])

        // The chat moved on, with no message held for it: report again.
        try chats(lastActivity: ["a": 200, "b": 90])
        model.readSelection()
        #expect(await reports() == [call("a"), call("b"), call("a")])
    }

    @Test func aMessageInTheVisibleChatIsReportedAndNotCounted() async throws {
        defer { clearBadge() }
        model.selection = "a"
        #expect(await reports() == [call("a")])
        try arrive("1", at: 200)
        #expect(await reports() == [call("a"), call("a", "1")])
        // A second one of the same second is news too.
        try arrive("2", at: 200)
        #expect(await reports() == [call("a"), call("a", "1"), call("a", "2")])
        #expect(model.unread == [:])

        // A message in another chat is counted and not reported.
        try arrive("3", in: "b", at: 201)
        #expect(await reports().count == 3)
        #expect(model.unread == ["b": 1])

        // Own messages, from the phone for instance, are no reason to report.
        try arrive("4", from: "me", at: 202)
        #expect(await reports().count == 3)
    }

    @Test func nothingIsReportedUntilTheAppComesToTheFront() async throws {
        defer { clearBadge() }
        front.isInFront = false
        model.selection = "a"
        try arrive("1", at: 200)
        #expect(await reports() == [])
        model.readSelection()
        #expect(await reports() == [])
        #expect(model.unread == ["a": 1])

        // The app becomes active with the chat selected.
        front.isInFront = true
        model.readSelection()
        #expect(await reports() == [call("a", "1")])
        #expect(model.unread == [:])
        #expect(model.totalUnread == 0)
    }

    @Test func restoredAndPinnedMessagesCauseNoReport() async throws {
        defer { clearBadge() }
        model.selection = "a"
        #expect(await reports() == [call("a")])
        try arrive("old", at: 50, history: true)
        try arrive("pin", at: 60, pinned: true)
        model.readSelection()
        #expect(await reports() == [call("a")])

        // A report for something new takes the restored message along.
        try arrive("new", at: 200)
        #expect(await reports() == [call("a"), call("a", "old", "new")])
    }

    @Test func aFailedReportClearsTheCountAndIsTriedAtTheNextRead() async throws {
        defer { clearBadge() }
        front.isInFront = false
        try arrive("1", at: 200)
        #expect(await reports() == [])
        front.isInFront = true
        marker.fails = true
        model.selection = "a"
        #expect(model.unread == [:])
        #expect(await reports() == [call("a", "1")])
        #expect(await reports().count == 1) // not in a loop

        marker.fails = false
        model.readSelection()
        #expect(await reports() == [call("a", "1"), call("a", "1")])
    }

    @Test func theFirstReportWaitsForThePageAndNamesItsMessages() async throws {
        defer { clearBadge() }
        front.isInFront = false
        try arrive("1", at: 200)
        try arrive("2", at: 201)
        try arrive("mine", from: "me", at: 202)
        #expect(await reports() == [])
        front.isInFront = true
        model.selection = "a"
        #expect(model.readReport == nil) // the messages are still in the store
        #expect(await reports() == [call("a", "1", "2")])
    }

    @Test func messagesFromAnEarlierLaunchGoAlongAndCauseNoReport() async throws {
        defer { clearBadge() }
        let location = StoreLocation.temporary()
        defer { location.remove() }
        // An earlier launch: more than a page, so that an older page exists.
        let earlier = AppModel(storeLocation: location)
        try earlier.handle(event(#"{"type":"account","account":{"id":"me","name":"Test User"}}"#))
        for number in 1...60 {
            try earlier.handle(event(#"{"type":"message","message":{"id":"m\#(number)","thread_id":"a","sender_id":"other","text":"x","timestamp_ms":\#(number * 1000),"encrypted":true}}"#))
        }
        await earlier.prepareToQuit()

        let model = AppModel(storeLocation: location)
        model.readMarker = marker
        model.isInFront = { true }
        try model.handle(event(#"{"type":"account","account":{"id":"me","name":"Test User"}}"#))
        try model.handle(event(#"{"type":"threads","threads":[{"id":"a","name":"Chat","kind":"direct","encrypted":true,"last_activity_ms":60000}]}"#))
        model.selection = "a"
        await model.store?.settle()
        await model.readReport?.value
        let page = (11...60).map { "m\($0)" }
        #expect(marker.calls == [.init(chat: "a", ids: page)])

        // An older page is no news, and a later report leaves it out: it may be a thousand messages.
        model.readOlder()
        await model.store?.settle()
        model.readSelection()
        await model.readReport?.value
        #expect(model.openChat?.messages.count == 60)
        #expect(marker.calls.count == 1)
        try model.handle(event(#"{"type":"message","message":{"id":"new","thread_id":"a","sender_id":"other","text":"x","timestamp_ms":70000,"encrypted":true}}"#))
        await model.store?.settle()
        await model.readReport?.value
        #expect(marker.calls.last == .init(chat: "a", ids: ["new"]))
    }

    @Test func aModelWithNoSessionReportsNothing() async throws {
        let quiet = AppModel()
        quiet.isInFront = { true }
        try quiet.handle(event(#"{"type":"account","account":{"id":"me","name":"Test User"}}"#))
        quiet.selection = "a"
        await quiet.store?.settle()
        #expect(quiet.readReport == nil)
    }
}
