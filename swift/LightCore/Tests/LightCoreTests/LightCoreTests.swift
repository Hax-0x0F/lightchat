import Foundation
import Testing
@testable import LightCore

// The same text as TestEventJSONContract in core/session/session_test.go.
let contractJSON = #"""
[{"type":"threads","threads":[{"id":"1000000000000003","name":"Group","kind":"group","encrypted":false,"last_activity_ms":1766052465000,"preview":{"text":"hi","sender_id":"100","kind":"text"},"participants":[{"id":"100","name":"Ala"}]}]},{"type":"message","message":{"id":"mid.1","thread_id":"1000000000000003","sender_id":"100","text":"hi","timestamp_ms":1766052466000,"encrypted":false}},{"type":"stopped"}]
"""#

@Test func decodesTheCoreEventContract() throws {
    let events = try JSONDecoder().decode([Event].self, from: Data(contractJSON.utf8))
    #expect(events.map(\.kind) == [.threads, .message, .stopped])
    let thread = try #require(events[0].chats.first)
    #expect(thread.id == "1000000000000003")
    #expect(thread.kind == .group)
    #expect(thread.lastActivity == Date(timeIntervalSince1970: 1_766_052_465))
    #expect(thread.preview?.kind == .text)
    #expect(thread.preview?.text == "hi")
    #expect(thread.preview?.senderID == "100")
    #expect(thread.participants.map(\.id) == ["100"])
    #expect(thread.participants.first?.name == "Ala")
    let message = try #require(events[1].message)
    #expect(message.threadID == thread.id)
    #expect(message.text == "hi")
    #expect(!message.encrypted && !message.undecryptable)
}

@Test func decodesPinnedMessagesAndUnpinEvents() throws {
    let pinned = try JSONDecoder().decode(Event.self, from: Data(
        #"{"type":"message","message":{"id":"m","thread_id":"7","sender_id":"1","text":"x","timestamp_ms":1,"encrypted":false,"pinned":true}}"#.utf8))
    #expect(pinned.message?.pinned == true)
    let unpinned = try JSONDecoder().decode(Event.self, from: Data(#"{"type":"unpinned","thread_id":"7"}"#.utf8))
    #expect(unpinned.kind == .unpinned && unpinned.threadID == "7")
}

@Test func decodesChatsWithoutPreviewOrParticipants() throws {
    let event = try JSONDecoder().decode(Event.self, from: Data(
        #"{"type":"threads","threads":[{"id":"7","name":"","kind":"direct","encrypted":true,"last_activity_ms":1}]}"#.utf8))
    let chat = try #require(event.chats.first)
    #expect(chat.preview == nil)
    #expect(chat.participants.isEmpty)
}

@Test func decodesPreviewKindsWithoutText() throws {
    let event = try JSONDecoder().decode(Event.self, from: Data(
        #"{"type":"threads","threads":[{"id":"7","name":"","kind":"group","encrypted":true,"last_activity_ms":1,"preview":{"sender_id":"9","kind":"undecryptable"}},{"id":"8","name":"","kind":"group","encrypted":false,"last_activity_ms":1,"preview":{"kind":"from_the_future"}}]}"#.utf8))
    #expect(event.chats[0].preview?.kind == .undecryptable)
    #expect(event.chats[0].preview?.text == nil)
    #expect(event.chats[0].preview?.senderID == "9")
    #expect(event.chats[1].preview?.kind == .other)
}

@Test func unknownEventTypesDoNotFail() throws {
    let event = try JSONDecoder().decode(Event.self, from: Data(#"{"type":"from_the_future"}"#.utf8))
    #expect(event.kind == .unknown)
}

// Crosses the real C boundary without touching the network: core refuses
// incomplete cookies before it starts anything.
@Test func startReportsCoreErrorsThroughTheCBoundary() {
    #expect(throws: SessionStartError.self) {
        _ = try Session(configuration: SessionConfiguration(cookies: ["c_user": "1"], encryptedChats: false))
    }
    do {
        _ = try Session(configuration: SessionConfiguration(cookies: ["c_user": "1"], encryptedChats: false))
    } catch let error as SessionStartError {
        #expect(error.description.contains("missing"))
    } catch {
        Issue.record("unexpected error \(error)")
    }
}

// Core answers a send for a session that does not exist with an error, which
// has to come back as a SendError across the C boundary.
@Test func sendReportsCoreErrorsThroughTheCBoundary() {
    #expect(throws: SendError(description: "lc_send: no such session")) {
        _ = try Session.send("hi", to: "1", handle: 0)
    }
}

// The same text as TestHistoryEventJSONContract in core/session/session_test.go.
let historyContractJSON = #"""
[{"type":"history","history":{"state":"needs_pin"}},{"type":"history","history":{"state":"wrong_pin","attempts_remaining":2},"error":"Messenger recovery failed: invalid (2 attempts remaining)"},{"type":"history","history":{"state":"restored","chats":3,"messages":120}},{"type":"message","message":{"id":"7","thread_id":"555","sender_id":"1","text":"old","timestamp_ms":1766052466000,"encrypted":true,"history":true}}]
"""#

// The same JSON keys as ReadMessage in core/session/read.go.
@Test func readMessagesEncodeAsCoreReadsThem() throws {
    let event = try JSONDecoder().decode(Event.self, from: Data(
        #"{"type":"message","message":{"id":"m","thread_id":"7","sender_id":"9","text":"x","timestamp_ms":1766052466123,"encrypted":true}}"#.utf8))
    let message = try #require(event.message)
    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode([ReadMessage(message)])) as! [[String: Any]]
    #expect(json.count == 1)
    #expect(json[0]["id"] as? String == "m")
    #expect(json[0]["sender_id"] as? String == "9")
    #expect(json[0]["timestamp_ms"] as? Int64 == 1_766_052_466_123)
    #expect(json[0].count == 3)
}

@Test func markReadReportsCoreErrorsThroughTheCBoundary() {
    #expect(throws: MarkReadError(description: "lc_mark_read: no such session")) {
        try Session.markRead([], in: "1", handle: 0)
    }
}

@Test func decodesTheHistoryEventContract() throws {
    let events = try JSONDecoder().decode([Event].self, from: Data(historyContractJSON.utf8))
    #expect(events.map(\.kind) == [.history, .history, .history, .message])
    #expect(events[0].history?.state == .needsPIN)
    #expect(events[0].history?.attemptsRemaining == nil)
    #expect(events[1].history?.state == .wrongPIN)
    #expect(events[1].history?.attemptsRemaining == 2)
    #expect(events[1].error?.isEmpty == false)
    #expect(events[2].history?.state == .restored)
    #expect(events[2].history?.chats == 3)
    #expect(events[2].history?.messages == 120)
    let message = try #require(events[3].message)
    #expect(message.history && message.encrypted)
}

@Test func decodesHistoryStatesFromTheFutureAndPlainMessages() throws {
    let event = try JSONDecoder().decode(Event.self, from: Data(#"{"type":"history","history":{"state":"from_the_future"}}"#.utf8))
    #expect(event.kind == .history)
    #expect(event.history?.state == .unknown)
    let live = try JSONDecoder().decode(Event.self, from: Data(
        #"{"type":"message","message":{"id":"m","thread_id":"7","sender_id":"1","text":"x","timestamp_ms":1,"encrypted":true}}"#.utf8))
    #expect(live.message?.history == false)
}

// Core answers a restore for a session that does not exist with an error,
// which has to come back as a RestoreHistoryError across the C boundary.
@Test func restoreHistoryReportsCoreErrorsThroughTheCBoundary() {
    #expect(throws: RestoreHistoryError.failed("lc_restore_history: no such session")) {
        try Session.restoreHistory(pin: "246810", handle: 0)
    }
}

@Test func configurationAsksCoreNotToRegisterADeviceOnlyWhenTold() throws {
    func json(_ c: SessionConfiguration) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as! [String: Any]
    }
    #expect(try json(SessionConfiguration(cookies: [:]))["no_new_device"] == nil)
    #expect(try json(SessionConfiguration(cookies: [:], allowsNewDevice: false))["no_new_device"] as? Bool == true)
}

// Keychain tests use a service of their own, made unique per test, and delete
// their item; they never read or write the app's or the probe's item.
func testKeychain() -> HistoryDeviceKeychain {
    HistoryDeviceKeychain(service: "lightcore-tests.history-device." + UUID().uuidString)
}

@Test func historyDeviceKeychainSavesLoadsAndDeletesOneItemPerAccount() throws {
    let keychain = testKeychain()
    defer {
        try? keychain.delete(account: "1")
        try? keychain.delete(account: "2")
    }
    #expect(try keychain.load(account: "1") == nil)
    try keychain.save(Data("first".utf8), account: "1")
    try keychain.save(Data("second".utf8), account: "1")
    try keychain.save(Data("other".utf8), account: "2")
    #expect(try keychain.load(account: "1") == Data("second".utf8))
    #expect(try keychain.load(account: "2") == Data("other".utf8))
    try keychain.delete(account: "1")
    #expect(try keychain.load(account: "1") == nil)
    #expect(try keychain.load(account: "2") == Data("other".utf8))
    try keychain.delete(account: "1") // a missing item is not an error
}

// Calls the C callback core uses, with bytes the way core passes them.
@Test func theStoreCallbackSavesAndDeletesCoreItems() throws {
    let keychain = testKeychain()
    defer { try? keychain.delete(account: "1") }
    let (_, continuation) = AsyncStream<Event>.makeStream()
    let sink = Unmanaged.passRetained(EventSink(continuation: continuation, keychain: keychain, account: "1"))
    defer { sink.release() }
    let item: [UInt8] = Array(#"{"identity":"AA==","device":{"id":"d"}}"#.utf8)
    #expect(item.withUnsafeBytes { storeCallback(sink.toOpaque(), $0.baseAddress, $0.count) } == 0)
    #expect(try keychain.load(account: "1") == Data(item))
    #expect(storeCallback(sink.toOpaque(), nil, 0) == 0)
    #expect(try keychain.load(account: "1") == nil)
}

@Test func theStartConfigurationCarriesTheStoredItemOnlyForEncryptedChats() throws {
    let keychain = testKeychain()
    defer { try? keychain.delete(account: "7") }
    func json(_ c: StartConfiguration) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as! [String: Any]
    }
    let cookies = ["c_user": "7"]
    var start = try json(StartConfiguration(SessionConfiguration(cookies: cookies, historyDeviceKeychain: keychain)))
    #expect(start["history_device"] == nil && start["history_device_error"] == nil)
    #expect((start["cookies"] as? [String: String]) == cookies)

    try keychain.save(Data("item".utf8), account: "7")
    start = try json(StartConfiguration(SessionConfiguration(cookies: cookies, historyDeviceKeychain: keychain)))
    #expect(start["history_device"] as? String == Data("item".utf8).base64EncodedString())
    start = try json(StartConfiguration(SessionConfiguration(cookies: cookies, encryptedChats: false, historyDeviceKeychain: keychain)))
    #expect(start["history_device"] == nil)

    var unreadable = StartConfiguration(SessionConfiguration(cookies: cookies, encryptedChats: false))
    unreadable.historyDeviceError = "User interaction is not allowed."
    #expect(try json(unreadable)["history_device_error"] as? String == "User interaction is not allowed.")
}
