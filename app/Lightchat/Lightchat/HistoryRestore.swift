import LightCore

/// Where restoring encrypted history stands, as the app shows it. It is built
/// from core's `HistoryStatus` and never holds the history PIN.
enum HistoryRestore: Equatable {
    /// Core waits for the PIN and nobody has sent one yet.
    case needsPIN
    /// Meta rejected the PIN; core waits for the next one. `attemptsRemaining`
    /// is nil when Meta does not say.
    case wrongPIN(attemptsRemaining: Int?)
    case restoring
    case restored
    /// No attempts are left. Nothing asks for the PIN again.
    case pinLimit
    /// The account has no PIN backup, or Meta refuses recovery for this session.
    case unavailable
    case failed

    /// Whether core is waiting for a PIN, so the prompt can ask for it.
    var acceptsPIN: Bool {
        switch self {
        case .needsPIN, .wrongPIN: true
        case .restoring, .restored, .pinLimit, .unavailable, .failed: false
        }
    }
}

/// What the app needs of a session to restore history. `Session` is the real
/// one; tests use a fake that records the calls and never sees a real PIN.
protocol HistoryRestorer: AnyObject {
    func restoreHistory(pin: String) throws(RestoreHistoryError)
}

extension Session: HistoryRestorer {}
