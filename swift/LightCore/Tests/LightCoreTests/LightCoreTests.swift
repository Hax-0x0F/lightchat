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
