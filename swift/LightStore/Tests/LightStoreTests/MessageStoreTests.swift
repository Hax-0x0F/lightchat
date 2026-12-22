import Foundation
import Testing
@testable import LightStore

@Test func messagesSurviveReopening() async throws {
    let directory = try TemporaryDirectory()
    let first = [message("a", "zażółć \u{0}gęślą 🙂", minute: 1, history: true), message("b", "", minute: 2, undecryptable: true)]
    let store = try await directory.open()
    try await store.save(first)
    await store.close()
    await #expect(throws: StoreError.closed) { try await store.messages(in: "c1", limit: 1) }

    let reopened = try await directory.open()
    #expect(try await reopened.messages(in: "c1", limit: 10) == first.reversed())
}

@Test func theSameMessageStaysOneRow() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save([message("a", "first"), message("a", chat: "c2", "other chat"), message("a", "second")])
    try await store.save([message("a", "third", minute: 5, history: true)])
    // The first copy was a live message, so a restored copy does not make it history.
    #expect(try await store.messages(in: "c1", limit: 10) == [message("a", "third", minute: 5)])
    #expect(try await store.messages(in: "c2", limit: 10) == [message("a", chat: "c2", "other chat")])
}

@Test func anUndecryptableCopyNeverReplacesAReadableOne() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save([message("a", undecryptable: true)])
    try await store.save([message("a", "readable")])
    try await store.save([message("a", "", undecryptable: true)])
    #expect(try await store.messages(in: "c1", limit: 10) == [message("a", "readable")])
}

@Test func aChatReadsNewestFirstInPages() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    // Saved out of order; every fourth message shares its time with the one before.
    let inOrder = (0..<25).map { message("m\($0)", minute: Double($0 - ($0 % 4 == 3 ? 1 : 0))) }
    try await store.save(inOrder.filter { $0.id.hasSuffix("1") })
    try await store.save(inOrder.filter { !$0.id.hasSuffix("1") } + [message("x", chat: "c2", minute: 3)])

    var paged: [StoredMessage] = []
    while true {
        let page = try await store.messages(in: "c1", before: paged.last, limit: 4)
        #expect(page.count <= 4)
        if page.isEmpty { break }
        paged += page
    }
    #expect(paged.map(\.timestamp) == inOrder.reversed().map(\.timestamp))
    #expect(Set(paged.map(\.id)) == Set(inOrder.map(\.id)))
    #expect(paged.count == inOrder.count)

    // A message the store does not hold still marks a place in time.
    let unknown = message("unknown", minute: 2)
    #expect(try await store.messages(in: "c1", before: unknown, limit: 9).map(\.id) == ["m1", "m0"])
    #expect(try await store.messages(in: "none", limit: 9).isEmpty)
}

@Test func theNewestMessageIsTheNewestByTime() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    #expect(try await store.newestMessage(in: "c1") == nil)
    try await store.save([message("new", minute: 9), message("old", minute: 1), message("x", chat: "c2", minute: 99)])
    try await store.savePinned(message("pinned", minute: 50))
    #expect(try await store.newestMessage(in: "c1")?.id == "new")
}

@Test func aPinnedMessageStaysOutOfTheChat() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save([message("a", minute: 1)])
    try await store.savePinned(message("p1"))
    try await store.savePinned(message("p2", "pinned"))
    #expect(try await store.pinnedMessage(in: "c1") == message("p2", "pinned"))
    #expect(try await store.messages(in: "c1", limit: 10).map(\.id) == ["a"])
    try await store.removePinned(in: "c1")
    #expect(try await store.pinnedMessage(in: "c1") == nil)
}

@Test func theChatListIsReplacedAndKeepsItsOrder() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    func chat(_ id: String, _ kind: StoredChat.Kind, preview: StoredPreview?, people: [String]) -> StoredChat {
        StoredChat(id: id, name: "Chat \(id)", kind: kind, encrypted: id == "9",
                   lastActivity: Date(timeIntervalSince1970: 1_766_052_465.007), preview: preview,
                   participants: people.map { StoredParticipant(id: $0, name: $0 == "3" ? "" : "Person \($0)") })
    }
    let list = [
        chat("9", .group, preview: StoredPreview(kind: .text, text: "invented", senderID: "2"), people: ["2", "1", "3"]),
        chat("1", .direct, preview: StoredPreview(kind: .attachment), people: ["1"]),
        chat("5", .other, preview: nil, people: []),
    ]
    try await store.saveChats([list[2], list[0]])
    try await store.save([message("kept", chat: "5")])
    try await store.saveChats(list + [list[0]]) // a chat listed twice counts once
    #expect(try await store.chats() == list)
    try await store.saveChats([list[1]])
    #expect(try await store.chats() == [list[1]])
    #expect(try await store.messages(in: "5", limit: 1).count == 1)
}

@Test func deletingAnAccountLeavesNothingOfItAndTheOthersAlone() async throws {
    let directory = try TemporaryDirectory()
    let other = try await directory.open(account: "2")
    try await other.save([message("b")])
    let store = try await directory.open()
    try await store.save([message("a")])
    try await store.deleteEverything()

    #expect(try directory.contents().keys.allSatisfy { $0.hasPrefix("messages-2.db") })
    await #expect(throws: StoreError.closed) { try await store.save([message("a")]) }
    #expect(try await other.messages(in: "c1", limit: 1).count == 1)
    // The next sign-in starts empty, with a new key.
    let next = try await directory.open(key: Data(repeating: 7, count: 32))
    #expect(try await next.messages(in: "c1", limit: 1).isEmpty)
    await next.close()
    try MessageStore.deleteEverything(directory: directory.url, account: "1")
    try MessageStore.deleteEverything(directory: directory.url, account: "1") // nothing left is not an error
}

@Test(arguments: ["", "../1", "a/b", "ż"]) func anAccountCannotNameAnotherPath(account: String) async throws {
    let directory = try TemporaryDirectory()
    await #expect(throws: StoreError.invalidAccount) { _ = try await directory.open(account: account) }
}

@MainActor @Test func theStoreWorksOffTheMainThread() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    #expect(pthread_main_np() != 0)
    #expect(await store.isOnMainThread == false)
}

extension MessageStore {
    var isOnMainThread: Bool { pthread_main_np() != 0 }
}
