import Foundation

/// Why the store could not do something. No case carries message text, names or
/// keys: values reach SQLite as bound parameters, which its messages never quote.
public enum StoreError: Error, Equatable {
    /// The key is not 32 bytes long.
    case invalidKey
    /// The account ID is empty or holds something other than ASCII letters and digits.
    case invalidAccount
    /// The key does not open the file. A file that is damaged at its start, or that
    /// is no store at all, looks the same. The file is left as it was.
    case keyRejected
    /// A newer version of the app wrote the file. The file is left as it was.
    case newerSchema(found: Int, supported: Int)
    /// The file could not be brought to schema `to` and still has schema `from`,
    /// with everything in it.
    case migrationFailed(from: Int, to: Int, code: Int32, message: String)
    /// The store was closed or deleted.
    case closed
    /// SQLite reported an error, such as a full disk; `code` is its extended result code.
    case database(code: Int32, message: String)
    /// The folder could not be created or a file could not be deleted.
    case file(code: Int, message: String)
    /// The Keychain refused, with the Security framework's status.
    case keychain(OSStatus)
}
