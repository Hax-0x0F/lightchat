import Foundation
import Testing
@testable import LightStore

private let fixtureMessages = [message("a", "first", minute: 1), message("b", "second", minute: 2, history: true)]
private let fixtureChats = [StoredChat(
    id: "c1", name: "Invented", kind: .direct, encrypted: true, lastActivity: Date(timeIntervalSince1970: 1_766_000_000),
    preview: StoredPreview(kind: .text, text: "second", senderID: "100"),
    participants: [StoredParticipant(id: "100", name: "Ala")])]
private let countFixtureMessages = "SELECT count(*) FROM messages WHERE (id, text) IN (VALUES ('a', 'first'), ('b', 'second'))"
private let fixturePinned = message("p", "pinned", minute: -5)

/// A copy of Fixtures/version-<version>.db, a file as that schema version left it, encrypted with
/// `testKey`. `LIGHTSTORE_WRITE_FIXTURE=1 swift test` writes a fixture for the current
/// version to the folder it prints; add it next to the old ones when the schema changes.
private func store(ofVersion version: Int) throws -> TemporaryDirectory {
    let directory = try TemporaryDirectory()
    let fixture = try #require(Bundle.module.url(forResource: "version-\(version)", withExtension: "db", subdirectory: "Fixtures"))
    try FileManager.default.copyItem(at: fixture, to: directory.file())
    return directory
}

@Test func theFixtureContentRoundTrips() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save(fixtureMessages)
    try await store.saveChats(fixtureChats)
    try await store.savePinned(fixturePinned)
    try await store.setUnread(3, in: "c1")
    await store.close()
    #expect(try await directory.open().chats() == fixtureChats)
    if ProcessInfo.processInfo.environment["LIGHTSTORE_WRITE_FIXTURE"] != nil {
        let target = FileManager.default.temporaryDirectory
            .appending(path: "version-\(Schema.migrations.last!.version)-\(UUID().uuidString).db")
        try FileManager.default.copyItem(at: directory.file(), to: target)
        print("fixture:", target.path)
    }
}

@Test func aVersionOneFileOpensWithEverythingInIt() async throws {
    let directory = try store(ofVersion: 1)
    let store = try await directory.open()
    #expect(try await store.schemaVersion() == Schema.migrations.last?.version)
    #expect(try await store.messages(in: "c1", limit: 10) == fixtureMessages.reversed())
    #expect(try await store.chats() == fixtureChats)
    // Version 2 added the unread counts: none to begin with, and they work.
    #expect(try await store.unreadCounts() == [:])
    try await store.save([message("a"), message("c")], countingUnreadFor: "me")
    #expect(try await store.unreadCounts() == ["c1": 1])
}

@Test func aVersionTwoFileOpensWithEverythingInItAndTakesAttachments() async throws {
    let directory = try store(ofVersion: 2)
    let opened = try await directory.open()
    #expect(try await opened.schemaVersion() == Schema.migrations.last?.version)
    #expect(try await opened.messages(in: "c1", limit: 10) == fixtureMessages.reversed())
    #expect(try await opened.chats() == fixtureChats)
    #expect(try await opened.pinnedMessage(in: "c1") == fixturePinned)
    #expect(try await opened.unreadCounts() == ["c1": 3])

    // Meta sends a message from before again, now with its photo.
    var again = fixtureMessages[0]
    again.attachments = [StoredAttachment(kind: "photo", width: 4, height: 3, isDownloadable: true, source: Data("s".utf8))]
    #expect(try await opened.save([again]) == [false])
    try await opened.saveThumbnail(Data([1, 2]), width: 4, height: 3, ofAttachment: 0, message: "a", in: "c1")
    await opened.close()
    let reopened = try await directory.open()
    #expect(try await reopened.messages(in: "c1", limit: 10).last?.attachments.map(\.kind) == ["photo"])
    #expect(try await reopened.thumbnail(ofAttachment: 0, message: "a", in: "c1") == Data([1, 2]))
}

@Test func laterStepsRunOnceOnAVersionOneFile() async throws {
    let directory = try store(ofVersion: 1)
    let migrations = [
        Schema.migrations[0],
        Migration(version: 2, sql: "ALTER TABLE messages ADD COLUMN edited INTEGER NOT NULL DEFAULT 0"),
        Migration(version: 3, sql: "UPDATE messages SET edited = edited + 1 WHERE id = 'a'"),
    ]
    for _ in 1...2 {
        let store = try await directory.open(migrations: migrations)
        #expect(try await store.schemaVersion() == 3)
        #expect(try await store.integer("SELECT sum(edited) FROM messages") == 1)
        #expect(try await store.integer(countFixtureMessages) == 2) // `messages` needs the newest schema
        await store.close()
    }
}

@Test func aFailedMigrationLeavesTheOldFileIntact() async throws {
    let directory = try store(ofVersion: 1)
    let before = try Data(contentsOf: directory.file())
    let broken = [
        Schema.migrations[0],
        Migration(version: 2, sql: "DELETE FROM messages; DROP TABLE chats"),
        Migration(version: 3, sql: "ALTER TABLE no_such_table ADD COLUMN x"),
    ]
    let error = await #expect(throws: StoreError.self) { _ = try await directory.open(migrations: broken) }
    guard case .migrationFailed(from: 1, to: 3, _, _) = error else { throw try #require(error) }

    #expect(try Data(contentsOf: directory.file()) == before)
    let store = try await directory.open(migrations: [Schema.migrations[0]])
    #expect(try await store.schemaVersion() == 1)
    #expect(try await store.integer(countFixtureMessages) == 2) // `messages` needs the newest schema
    #expect(try await store.chats() == fixtureChats)
}

@Test func aFileFromANewerVersionIsRefusedUntouched() async throws {
    let directory = try TemporaryDirectory()
    let newer = Schema.migrations + [Migration(version: 99, sql: "CREATE TABLE later (x)")]
    await (try directory.open(migrations: newer)).close()
    let before = try directory.contents()
    await #expect(throws: StoreError.newerSchema(found: 99, supported: Schema.migrations.last!.version)) {
        _ = try await directory.open()
    }
    #expect(try directory.contents() == before)
}
