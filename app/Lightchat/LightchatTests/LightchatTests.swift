import AppKit
import Foundation
import LightCore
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

    @Test func historyMessagesDoNotChangeUnreadCountsOrTheChatOrder() throws {
        defer { NSApplication.shared.dockTile.badgeLabel = nil }
        try model.handle(threadsEvent(["a", "b", "c"]))
        let order = model.chats.map(\.id)

        // A live message from someone else counts: the control for what follows.
        try model.handle(messageEvent("live", thread: "a", at: 5000))
        #expect(model.unread == ["a": 1])

        // Restored messages, in the same chat and in others, count for nothing.
        try model.handle(messageEvent("old1", thread: "a", at: 10, history: true))
        try model.handle(messageEvent("old2", thread: "b", at: 11, history: true))
        try model.handle(messageEvent("old3", thread: "c", from: "me", at: 12, history: true))
        #expect(model.unread == ["a": 1])
        #expect(model.totalUnread == 1)
        #expect(model.chats.map(\.id) == order)
        #expect(model.messages["b"]?.map(\.id) == ["old2"])
    }

    @Test func aRestoreOf250MessagesKeepsEachChatSortedAndWithoutDuplicates() throws {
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
            let list = try #require(model.messages[chat])
            #expect(list.count == 50)
            #expect(list.map(\.timestamp) == list.map(\.timestamp).sorted())
            #expect(Set(list.map(\.id)).count == 50)
        }
        #expect(model.totalUnread == 0)
    }

    @Test func messagesWithTheSameTimeKeepTheirArrivalOrder() throws {
        for id in ["first", "second", "third"] {
            try model.handle(messageEvent(id, thread: "a", at: 500, history: true))
        }
        try model.handle(messageEvent("earlier", thread: "a", at: 100, history: true))
        try model.handle(messageEvent("later", thread: "a", at: 900))
        #expect(model.messages["a"]?.map(\.id) == ["earlier", "first", "second", "third", "later"])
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
