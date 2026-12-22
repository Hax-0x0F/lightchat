import Foundation
import LightCore

/// What the app needs of a session to tell Meta a chat was read. `Session` is
/// the real one; tests use a fake, and the demo has none, so it sends nothing.
protocol ReadMarker: AnyObject {
    func markRead(_ messages: [ReadMessage], in chatID: String) async throws
}

extension Session: ReadMarker {}

/// What was reported to Meta as read, per chat, so that a chat is reported when
/// there is something new in it and not on every selection. Kept in memory only.
struct ReadReports {
    private struct Report {
        var upTo: Date
        var messageIDs: Set<String>
    }

    private var reported: [String: Report] = [:]

    /// The messages to report now that the chat was read, and notes them as
    /// reported; nil when there is nothing new. The list may be empty: core then
    /// takes the chat's last activity, which covers a chat that was unread before
    /// Lightchat started. A restored message is old, so it goes along with a
    /// report but never causes one (ADR 0007).
    mutating func take(chatID: String, lastActivity: Date?, held: [Message], account: String?) -> [ReadMessage]? {
        let before = reported[chatID]
        let fresh = held.filter { $0.senderID != account && before?.messageIDs.contains($0.id) != true }
        let newest = [lastActivity, held.last { !$0.history }?.timestamp].compactMap(\.self).max() ?? .distantPast
        if let before, newest <= before.upTo, !fresh.contains(where: { !$0.history }) { return nil }
        reported[chatID] = Report(upTo: max(newest, before?.upTo ?? newest),
                                  messageIDs: (before?.messageIDs ?? []).union(fresh.map(\.id)))
        return fresh.map(ReadMessage.init)
    }

    /// After a failed report: the next read of the chat reports it again.
    mutating func forget(chatID: String) {
        reported[chatID] = nil
    }
}
