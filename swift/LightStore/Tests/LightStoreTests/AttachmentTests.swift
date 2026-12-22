import Foundation
import Testing
@testable import LightStore

private func photo(_ id: String?, _ source: String, width: Int? = 800, height: Int? = 600,
                   downloadable: Bool = true) -> StoredAttachment {
    StoredAttachment(id: id, kind: "photo", width: width, height: height, isDownloadable: downloadable, source: Data(source.utf8))
}

private func message(_ id: String, _ attachments: StoredAttachment...) -> StoredMessage {
    var message = message(id)
    message.attachments = attachments
    return message
}

/// As it comes back from the store: without the source.
private func read(_ attachment: StoredAttachment) -> StoredAttachment {
    var attachment = attachment
    attachment.source = nil
    return attachment
}

private extension MessageStore {
    func sources(_ message: String = "a", count: Int) throws(StoreError) -> [String] {
        var sources: [String] = []
        for position in 0..<count {
            sources.append(try source(ofAttachment: position, message: message, in: "c1").map { String(decoding: $0, as: UTF8.self) } ?? "none")
        }
        return sources
    }
}

@Test func attachmentsAndThumbnailsSurviveReopening() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    let file = StoredAttachment(kind: "file", name: "a.pdf", source: Data("f".utf8))
    let once = StoredAttachment(kind: "photo", isViewOnce: true, source: Data("v".utf8))
    let first = message("a", photo("1", "one"), photo("2", "two"), file, once)
    try await store.save([first, message("b")])
    try await store.saveThumbnail(Data([1, 2, 3]), width: 640, height: 480, ofAttachment: 1, message: "a", in: "c1")
    await store.close()

    let reopened = try await directory.open()
    let messages = try await reopened.messages(in: "c1", limit: 10)
    #expect(messages.map(\.id) == ["b", "a"])
    #expect(messages[0].attachments == [])
    #expect(messages[1].attachments == first.attachments.map(read))
    #expect(try await reopened.newestMessage(in: "c1")?.id == "b")
    #expect(try await reopened.sources(count: 5) == ["one", "two", "f", "v", "none"])
    #expect(try await reopened.thumbnail(ofAttachment: 1, message: "a", in: "c1") == Data([1, 2, 3]))
    #expect(try await reopened.hasThumbnail(ofAttachment: 1, message: "a", in: "c1"))
    #expect(try await reopened.thumbnail(ofAttachment: 0, message: "a", in: "c1") == nil)
    #expect(try await reopened.hasThumbnail(ofAttachment: 0, message: "a", in: "c1") == false)
    // The same message ID in another chat is another message.
    #expect(try await reopened.thumbnail(ofAttachment: 1, message: "a", in: "c2") == nil)
}

@Test func aRepeatedMessageUpdatesItsAttachmentsAndLosesNone() async throws {
    let store = try await MessageStore.inMemory()
    try await store.save([message("a")]) // as an older version saved it
    try await store.save([message("a", photo("1", "one"), photo("2", "two"))])
    try await store.saveThumbnail(Data([9]), width: 1, height: 1, ofAttachment: 0, message: "a", in: "c1")
    #expect(try await store.sources(count: 3) == ["one", "two", "none"])

    // Without attachments, or with a part of them, in another order and with a new one.
    try await store.save([message("a")])
    try await store.save([message("a", photo("2", "two again"))])
    #expect(try await store.sources(count: 3) == ["one", "two again", "none"])
    try await store.save([message("a", photo("3", "three"), photo("1", "one again"))])
    #expect(try await store.sources(count: 4) == ["one again", "two again", "three", "none"])
    #expect(try await store.attachments(ofMessage: "a", in: "c1").map(\.id) == ["1", "2", "3"])
    #expect(try await store.thumbnail(ofAttachment: 0, message: "a", in: "c1") == Data([9]))

    // A copy that leads nowhere does not replace one that can be downloaded, and a missing size
    // does not replace a known one.
    try await store.save([message("a", photo("1", "dead", downloadable: false), photo("2", "fresh", width: nil, height: nil))])
    #expect(try await store.sources(count: 3) == ["one again", "fresh", "three"])
    #expect(try await store.attachments(ofMessage: "a", in: "c1")[1].width == 800)
}

@Test func attachmentsWithoutAnIDAreToldApartByTheirPlace() async throws {
    let store = try await MessageStore.inMemory()
    for source in ["first", "second"] {
        try await store.save([message("a", photo(nil, source + " 0"), photo(nil, source + " 1"))])
    }
    #expect(try await store.sources(count: 3) == ["second 0", "second 1", "none"])
    try await store.save([message("a", photo("x", "third 0"))])
    #expect(try await store.sources(count: 3) == ["third 0", "second 1", "none"])
    #expect(try await store.attachments(ofMessage: "a", in: "c1").map(\.id) == ["x", nil])
    // One message with the same photo twice keeps both.
    try await store.save([message("twice", photo("p", "1"), photo("p", "2"))])
    #expect(try await store.sources("twice", count: 3) == ["1", "2", "none"])
}

@Test func aThumbnailGivesItsSizeToAnAttachmentWithoutOne() async throws {
    let store = try await MessageStore.inMemory()
    try await store.save([message("a", photo(nil, "s", width: nil, height: nil), photo(nil, "s"))])
    for position in 0...2 { // the last one does not exist
        try await store.saveThumbnail(Data([1]), width: 64, height: 32, ofAttachment: position, message: "a", in: "c1")
    }
    try await store.saveThumbnail(Data([1]), width: 64, height: 32, ofAttachment: 0, message: "unknown", in: "c1")
    let sizes = try await store.messages(in: "c1", limit: 1)[0].attachments.map { [$0.width, $0.height] }
    #expect(sizes == [[64, 32], [800, 600]])
    #expect(try await store.integer("SELECT count(*) FROM thumbnails") == 2)
}

@Test func deletingEverythingTakesTheThumbnailsAlong() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save([message("a", photo("1", "one"))])
    try await store.saveThumbnail(Data(count: 60_000), width: 1, height: 1, ofAttachment: 0, message: "a", in: "c1")
    try await store.deleteEverything()
    #expect(try directory.contents().isEmpty)
}
