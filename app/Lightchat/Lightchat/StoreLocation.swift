import Foundation
import LightStore

/// Where the message stores are and how to reach their database keys. The app has
/// one real location. The demo and the tests use a temporary one, so they never
/// touch the real store or its Keychain items.
nonisolated struct StoreLocation: Sendable {
    var directory: URL
    /// The database key of an account, made on the first call. It may wait for the person
    /// to answer the Keychain, so it never runs on the main thread.
    var key: @Sendable (_ account: String) throws(StoreError) -> Data
    var deleteKey: @Sendable (_ account: String) throws(StoreError) -> Void
    /// Fills a store that has just been opened, before the app reads from it.
    var fill: (@Sendable (MessageStore) async throws(StoreError) -> Void)?

    static let standard = StoreLocation(
        directory: .applicationSupportDirectory.appending(path: "Messages", directoryHint: .isDirectory),
        key: { account throws(StoreError) in try StoreKeychain.standard.key(account: account) },
        deleteKey: { account throws(StoreError) in try StoreKeychain.standard.deleteKey(account: account) })

    /// A folder of its own under the temporary folder, and a key that only this value knows.
    static func temporary() -> StoreLocation {
        let key = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        return StoreLocation(
            directory: .temporaryDirectory.appending(path: "messages-" + UUID().uuidString, directoryHint: .isDirectory),
            key: { _ in key }, deleteKey: { _ in })
    }
}
