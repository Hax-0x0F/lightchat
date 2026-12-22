import Foundation
import LightCore
import LightStore

/// A message the person has read, as a read report names it.
struct ReadMark: Equatable {
    var id: String
    var senderID: String
    var timestamp: Date

    init(_ message: Message) {
        id = message.id
        senderID = message.senderID
        timestamp = message.timestamp
    }
}

/// What the app needs of a session to tell Meta a chat was read. `Session` is
/// the real one; tests use a fake, and the demo has none, so it sends nothing.
protocol ReadMarker: AnyObject {
    func markRead(_ messages: [ReadMark], in chatID: String) async throws
}

extension Session: ReadMarker {
    func markRead(_ messages: [ReadMark], in chatID: String) async throws {
        try await markRead(messages.map { try ReadMessage($0, in: chatID) }, in: chatID)
    }
}

private extension ReadMessage {
    /// LightCore makes a `ReadMessage` only from its own `Message`, and that only from core's JSON.
    init(_ mark: ReadMark, in chatID: String) throws {
        struct Fields: Encodable {
            let id: String, thread_id: String, sender_id: String, timestamp_ms: Int64
            var text = "", encrypted = false
        }
        let fields = Fields(id: mark.id, thread_id: chatID, sender_id: mark.senderID,
                            timestamp_ms: Int64((mark.timestamp.timeIntervalSince1970 * 1000).rounded()))
        self.init(try JSONDecoder().decode(LightCore.Message.self, from: JSONEncoder().encode(fields)))
    }
}

/// What was reported to Meta as read, per chat, so that a chat is reported when
/// there is something new in it and not on every selection. Kept in memory only.
struct ReadReports {
    private struct Report {
        var upTo: Date
        var messageIDs: Set<String>
    }

    private var reported: [String: Report] = [:]
    /// What others sent since the app started and no report has named yet. It is kept apart from
    /// the open chat, whose messages leave memory with it.
    private var arrived: [String: [ReadMark]] = [:]

    /// Notes a message from someone else that has just arrived: a reason to report its chat.
    mutating func note(_ message: Message) {
        arrived[message.chatID, default: []].append(ReadMark(message))
    }

    /// The messages to report now that the chat was read, and notes them as
    /// reported; nil when there is nothing new. The list may be empty: core then
    /// takes the chat's last activity, which covers a chat that was unread before
    /// Lightchat started. `held` comes from the store or from a restore (ADR 0007): those
    /// messages are old, so they go along with a report but never cause one.
    mutating func take(chatID: String, lastActivity: Date?, held: some Sequence<Message>, account: String?) -> [ReadMark]? {
        let before = reported[chatID]
        let news = arrived[chatID] ?? []
        let newest = (news.map(\.timestamp) + [lastActivity].compactMap(\.self)).max() ?? .distantPast
        if let before, newest <= before.upTo, news.isEmpty { return nil }
        let known = (before?.messageIDs ?? []).union(news.map(\.id))
        let old = held.filter { $0.senderID != account && !known.contains($0.id) }.map(ReadMark.init)
        let marks = (old + news).sorted { $0.timestamp < $1.timestamp }
        arrived[chatID] = nil
        reported[chatID] = Report(upTo: max(newest, before?.upTo ?? newest),
                                  messageIDs: known.union(old.map(\.id)))
        return marks
    }

    /// After a failed report of `marks`: the next read of the chat reports it again.
    mutating func forget(chatID: String, _ marks: [ReadMark]) {
        reported[chatID] = nil
        arrived[chatID] = marks + (arrived[chatID] ?? [])
    }
}
