import Foundation
import Security

/// Where the database key lives: one generic password item per account in the login
/// Keychain, apart from the session cookies and the history device, with the same
/// attributes. The key is 32 random bytes, made once.
public struct StoreKeychain: Sendable, Equatable {
    /// The item's service. Tests use their own, so they never touch the app's item.
    public var service: String

    public init(service: String) {
        self.service = service
    }

    /// The app's item: its bundle identifier followed by `.message-store`.
    public static var standard: StoreKeychain {
        StoreKeychain(service: (Bundle.main.bundleIdentifier ?? "lightchat") + ".message-store")
    }

    /// The key of `account`, made and saved on the first call. A new key is made only
    /// when the Keychain says there is none: any other failure throws, because a new key
    /// would lock out a store that exists.
    public func key(account: String) throws(StoreError) -> Data {
        if let key = try load(account: account) { return key }
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw .keychain(status) }
        var item = query(account: account)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = key
        let add = SecItemAdd(item as CFDictionary, nil)
        // Someone else saved one in between: theirs counts.
        if add == errSecDuplicateItem, let key = try load(account: account) { return key }
        guard add == errSecSuccess else { throw .keychain(add) }
        return key
    }

    /// Deletes the key of `account`; what it encrypted can never be read again. It is not
    /// an error when there is none.
    public func deleteKey(account: String) throws(StoreError) {
        let status = SecItemDelete(query(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
    }

    private func load(account: String) throws(StoreError) -> Data? {
        var query = self.query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .keychain(status) }
        guard let data = result as? Data else { throw .keychain(errSecDecode) }
        return data
    }

    private func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
