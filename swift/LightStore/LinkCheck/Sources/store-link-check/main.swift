// Links LightCore's Go archive and LightStore into one binary, writes a file with the
// SQLite of each, and fails unless the two are different copies and only the store's
// file is encrypted. The plain file also shows that the search for the text works.
import CGoSQLite
import Foundation
import LightCore
import LightStore

let text = "KNOWNTEXT-invented"
let directory = FileManager.default.temporaryDirectory.appending(path: "store-link-check-" + UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
var failures = 0

@MainActor func check(_ passed: Bool, _ claim: String) {
    print(passed ? "ok  " : "FAIL", claim)
    if !passed { failures += 1 }
}

func looksPlain(_ data: Data) -> Bool {
    data.starts(with: Data("SQLite format 3".utf8)) && data.range(of: Data(text.utf8)) != nil
}

func looksEncrypted(_ data: Data) -> Bool {
    !data.isEmpty && data.range(of: Data("SQLite format 3".utf8)) == nil && data.range(of: Data(text.utf8)) == nil
}

// Runs Go code, so that the linker keeps all of the archive. Core refuses a session
// without cookies before it uses the network; encryptedChats: false leaves the Keychain alone.
do {
    try Session(configuration: SessionConfiguration(cookies: [:], encryptedChats: false)).stop()
    check(false, "core refuses a session without cookies")
} catch {
    check(error is SessionStartError, "core runs, and refuses a session without cookies")
}

let goSource = String(cString: sqlite3_sourceid())
print("LightCore's SQLite: ", goSource)
print("LightStore's SQLite:", StoreLibrary.sourceID)
check(goSource != StoreLibrary.sourceID, "each uses its own copy of SQLite")

let store = try await MessageStore.open(directory: directory, account: "1", key: Data(repeating: 0x42, count: 32))
let goFile = directory.appending(path: "go.db")
check(go_sqlite_write(goFile.path, text) == 0, "LightCore's copy writes while the store is open")
let message = StoredMessage(id: "a", chatID: "c", senderID: "1", text: text, timestamp: .now)
try await store.save([message])
check(try await store.newestMessage(in: "c")?.text == text, "LightStore's copy writes and reads")
await store.close()

check(looksPlain(try Data(contentsOf: goFile)), "LightCore's file is plain SQLite, with the text in it")
check(looksEncrypted(try Data(contentsOf: directory.appending(path: "messages-1.db"))),
      "LightStore's file has no SQLite header and not the text")

try? FileManager.default.removeItem(at: directory)
exit(failures == 0 ? 0 : 1)
