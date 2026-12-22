import Foundation
import Testing
@testable import LightStore

@Test func aWrongKeyIsRefusedAndTheFileStaysAsItWas() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save([message("a")])
    await store.close()
    let before = try directory.contents()

    var wrong = testKey
    wrong[31] ^= 1
    await #expect(throws: StoreError.keyRejected) { _ = try await directory.open(key: wrong) }
    await #expect(throws: StoreError.invalidKey) { _ = try await directory.open(key: testKey.dropLast()) }
    #expect(try directory.contents() == before)
    #expect(try await directory.open().messages(in: "c1", limit: 1) == [message("a")])
}

@Test func theFilesHoldNeitherTheSQLiteHeaderNorText() async throws {
    let directory = try TemporaryDirectory()
    let text = "KNOWNTEXT-invented-0123456789"
    let store = try await directory.open()
    var photo = message(text, chat: text, text)
    photo.attachments = [StoredAttachment(id: text, kind: "photo", name: text, isDownloadable: true, source: Data(text.utf8))]
    try await store.save([photo])
    let jpegHeader = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]) + Data("JFIF".utf8)
    try await store.saveThumbnail(jpegHeader + Data(text.utf8), width: 1, height: 1, ofAttachment: 0, message: text, in: text)
    #expect(try await store.thumbnail(ofAttachment: 0, message: text, in: text)?.count == jpegHeader.count + text.utf8.count)
    try await store.savePinned(message(text, chat: text, text))
    try await store.saveChats([StoredChat(
        id: text, name: text, kind: .group, encrypted: true, lastActivity: .now,
        preview: StoredPreview(kind: .text, text: text), participants: [StoredParticipant(id: text, name: text)])])

    func expectNothingReadable() throws {
        let contents = try directory.contents()
        #expect(contents["messages-1.db"]?.isEmpty == false)
        for (name, data) in contents {
            #expect(data.range(of: Data("SQLite format 3".utf8)) == nil, "\(name)")
            #expect(data.range(of: Data("KNOWNTEXT".utf8)) == nil, "\(name)")
            #expect(data.range(of: Data("CREATE TABLE".utf8)) == nil, "\(name)")
            #expect(data.range(of: jpegHeader) == nil, "\(name)")
            #expect(data.range(of: Data("JFIF".utf8)) == nil, "\(name)")
        }
    }
    // While open, the batch is still in the write-ahead log; closing moves it to the file.
    #expect(try directory.contents()["messages-1.db-wal"]?.isEmpty == false)
    try expectNothingReadable()
    await store.close()
    #expect(try Array(directory.contents().keys) == ["messages-1.db"])
    try expectNothingReadable()
}

@Test func aChangedPageIsAnErrorNotAMessage() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save((0..<500).map { message("m\($0)", minute: Double($0)) })
    await store.close()
    var data = try Data(contentsOf: directory.file())
    for page in 1..<(data.count / 4096) { data[page * 4096 + 100] ^= 1 } // all but the first
    try data.write(to: directory.file())

    let damaged = try await directory.open()
    let error = await #expect(throws: StoreError.self) { try await damaged.messages(in: "c1", limit: 500) }
    guard case .database = error else { throw try #require(error) }
}

// Search is a later task; this only proves that the library can do it inside the file.
@Test func fullTextSearchWorksInsideTheEncryptedFile() async throws {
    let directory = try TemporaryDirectory()
    let store = try await directory.open()
    try await store.save([message("a", "KNOWNTEXT zażółć"), message("b", "something else")])
    try await store.execute("""
        CREATE VIRTUAL TABLE search USING fts5(text, content = 'messages', content_rowid = 'number');
        INSERT INTO search(search) VALUES ('rebuild');
        """)
    #expect(try await store.integer("SELECT count(*) FROM search WHERE search MATCH 'zazolc OR zażółć'") == 1)
    await store.close()
    #expect(try Data(contentsOf: directory.file()).range(of: Data("knowntext".utf8)) == nil)
}

// The item's service is unique per test, so no real item is read or written.
@Test func theKeyIsMadeOncePerAccountAndCanBeDeleted() throws {
    let keychain = StoreKeychain(service: "lightstore-tests." + UUID().uuidString)
    defer {
        try? keychain.deleteKey(account: "1")
        try? keychain.deleteKey(account: "2")
    }
    let key = try keychain.key(account: "1")
    #expect(key.count == 32 && key != Data(count: 32))
    #expect(try keychain.key(account: "1") == key)
    #expect(try keychain.key(account: "2") != key)
    try keychain.deleteKey(account: "1")
    #expect(try keychain.key(account: "1") != key)
    try keychain.deleteKey(account: "1")
    try keychain.deleteKey(account: "1") // a missing key is not an error
}
