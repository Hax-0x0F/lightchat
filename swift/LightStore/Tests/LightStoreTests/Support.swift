import Foundation
import Testing
@testable import LightStore

/// Made for the tests; it protects nothing but invented messages.
let testKey = Data((0..<32).map { UInt8($0) })

/// A folder of its own for one test, deleted with it.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "lightstore-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func open(account: String = "1", key: Data = testKey,
              migrations: [Migration] = Schema.migrations) async throws(StoreError) -> MessageStore {
        try await MessageStore.open(directory: url, account: account, key: key, migrations: migrations)
    }

    /// The main database file of an account.
    func file(account: String = "1") throws -> URL {
        try MessageStore.file(directory: url, account: account)
    }

    /// Every file in the folder, by name.
    func contents() throws -> [String: Data] {
        var contents: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
            contents[name] = try Data(contentsOf: url.appending(path: name))
        }
        return contents
    }
}

/// An invented message, `minute` minutes after a fixed time.
func message(_ id: String, chat: String = "c1", _ text: String = "invented", minute: Double = 0,
             undecryptable: Bool = false, history: Bool = false) -> StoredMessage {
    StoredMessage(id: id, chatID: chat, senderID: "100", text: text,
                  timestamp: Date(timeIntervalSince1970: 1_766_000_000.123 + minute * 60),
                  encrypted: true, undecryptable: undecryptable, history: history)
}

extension MessageStore {
    func schemaVersion() throws -> Int {
        try #require(database).integer("PRAGMA user_version")
    }

    func execute(_ sql: String) throws {
        try #require(database).execute(sql)
    }

    func integer(_ sql: String) throws -> Int {
        try #require(database).integer(sql)
    }
}
