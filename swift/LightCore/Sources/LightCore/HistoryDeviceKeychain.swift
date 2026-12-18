import Foundation
import Security

/// Where LightCore keeps the history device's keys (ADR 0007): one generic
/// password item per Facebook account in the login Keychain, kept the way the
/// app keeps its session cookies. Core hands the item over when it changes and
/// gets it back in its configuration at the next start; its bytes are opaque
/// here and are never written to a file or a log.
public struct HistoryDeviceKeychain: Sendable, Equatable {
    /// The item's service. Tests and checks use their own, so they never touch
    /// the app's item.
    public var service: String

    public init(service: String) {
        self.service = service
    }

    /// The app's item: its bundle identifier followed by `.history-device`.
    public static var standard: HistoryDeviceKeychain {
        HistoryDeviceKeychain(service: (Bundle.main.bundleIdentifier ?? "lightchat") + ".history-device")
    }

    /// The stored item of `account`, or nil when there is none.
    public func load(account: String) throws(KeychainError) -> Data? {
        var query = self.query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { throw KeychainError(status: errSecDecode) }
        return data
    }

    /// Replaces the item of `account` with `data`. The item is updated in
    /// place when it exists, so a crash never leaves the account without one.
    public func save(_ data: Data, account: String) throws(KeychainError) {
        let query = self.query(account: account)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        let add = SecItemAdd(item as CFDictionary, nil)
        guard add == errSecSuccess else { throw KeychainError(status: add) }
    }

    /// Deletes the item of `account`; deleting one that does not exist is not an error.
    public func delete(account: String) throws(KeychainError) {
        let status = SecItemDelete(query(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    private func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// A Keychain call that failed, with the Security framework's status.
public struct KeychainError: Error, Equatable, CustomStringConvertible {
    public let status: OSStatus

    public var description: String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
    }
}
