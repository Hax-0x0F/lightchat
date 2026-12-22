import Dispatch
import Foundation

/// The messages and the chat list of one account, in one encrypted file
/// (ADR 0004, ADR 0008). Everything runs on a queue of its own, never on the main
/// thread, and nothing read is kept in memory beyond SQLite's small page cache.
public actor MessageStore {
    private let queue: DispatchSerialQueue
    /// Nil for a store in memory.
    private let file: URL?
    /// Nil before `connect` and after `close`.
    private(set) var database: Database?

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Opens the store of `account` in `directory`, or creates both. `key` is 32 random
    /// bytes, normally from `StoreKeychain`.
    public static func open(directory: URL, account: String, key: Data) async throws(StoreError) -> MessageStore {
        try await open(directory: directory, account: account, key: key, migrations: Schema.migrations)
    }

    static func open(directory: URL, account: String, key: Data,
                     migrations: [Migration]) async throws(StoreError) -> MessageStore {
        let store = MessageStore(file: try file(directory: directory, account: account))
        try await store.connect(key: key, migrations: migrations)
        return store
    }

    /// A store that lives in memory only and is gone when it closes: what the app runs on
    /// when it cannot use the file.
    public static func inMemory() async throws(StoreError) -> MessageStore {
        let store = MessageStore(file: nil)
        // The key protects nothing here: this database never reaches a disk.
        try await store.connect(key: Data(count: 32), migrations: Schema.migrations)
        return store
    }

    private init(file: URL?) {
        self.file = file
        queue = DispatchSerialQueue(label: "LightStore", qos: .userInitiated)
    }

    private func connect(key: Data, migrations: [Migration]) throws(StoreError) {
        if let file {
            try Self.files { try $0.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) }
        }
        let database = try Database(url: file, key: key)
        try database.migrate(migrations)
        self.database = database
    }

    private func connection() throws(StoreError) -> Database {
        guard let database else { throw .closed }
        return database
    }

    // MARK: Messages

    private static let messageColumns = "id, chat_id, sender_id, text, timestamp_ms, encrypted, undecryptable, history"

    /// Saves a batch, all of it or none, and says for each message whether it is new: the
    /// chat did not hold it before. A message the chat already holds is updated, except that
    /// an undecryptable copy never replaces a readable one, and that the first copy decides
    /// whether the message counts as restored history.
    ///
    /// With `account`, the unread count of a chat goes up in the same transaction, by one for
    /// each new message that is neither restored history nor sent by that account.
    @discardableResult
    public func save(_ messages: [StoredMessage], countingUnreadFor account: String? = nil) throws(StoreError) -> [Bool] {
        guard !messages.isEmpty else { return [] }
        let database = try connection()
        var isNew: [Bool] = []
        try database.transaction { () throws(StoreError) in
            let insert = try database.prepare("""
                INSERT INTO messages (\(Self.messageColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (chat_id, id) DO NOTHING RETURNING number
                """)
            // ?8, the history mark, is bound with the rest and changes nothing.
            let update = try database.prepare("""
                UPDATE messages SET sender_id = ?3, text = ?4, timestamp_ms = ?5, encrypted = ?6, undecryptable = ?7
                WHERE id = ?1 AND chat_id = ?2 AND (undecryptable OR NOT ?7) AND ?8 IS NOT NULL
                """)
            let count = try database.prepare("""
                INSERT INTO unread (chat_id, count) VALUES (?, 1) ON CONFLICT (chat_id) DO UPDATE SET count = count + 1
                """)
            for message in messages {
                try Self.bind(message, to: insert)
                let inserted = try insert.run()
                if !inserted {
                    try Self.bind(message, to: update)
                    try update.run()
                } else if let account, !message.history, message.senderID != account {
                    try count.bind(1, message.chatID)
                    try count.run()
                }
                isNew.append(inserted)
            }
        }
        return isNew
    }

    /// Up to `limit` messages of a chat, newest first: the newest ones, or those that
    /// come before `message`. Messages of the same millisecond are ordered by arrival.
    public func messages(in chatID: String, before message: StoredMessage? = nil,
                         limit: Int) throws(StoreError) -> [StoredMessage] {
        // number breaks ties; 0 when the store does not hold `message`.
        let older = message == nil ? "" : """
            AND (timestamp_ms, number) <
                (?3, coalesce((SELECT number FROM messages WHERE chat_id = ?1 AND id = ?4), 0))
            """
        let select = try connection().prepare("""
            SELECT \(Self.messageColumns) FROM messages WHERE chat_id = ?1 \(older)
            ORDER BY timestamp_ms DESC, number DESC LIMIT ?2
            """)
        try select.bind(1, chatID)
        try select.bind(2, Int64(max(0, limit)))
        if let message {
            try select.bind(3, message.timestamp.milliseconds)
            try select.bind(4, message.id)
        }
        return try Self.readMessages(select)
    }

    /// The newest message the store holds of a chat; nil when it holds none. What Meta
    /// has after it is new. A pinned message does not count.
    public func newestMessage(in chatID: String) throws(StoreError) -> StoredMessage? {
        try messages(in: chatID, limit: 1).first
    }

    /// The newest message of every chat in the chat list that has one, in no order. For the
    /// previews: Meta names no last message for an encrypted chat.
    public func newestMessages() throws(StoreError) -> [StoredMessage] {
        try Self.readMessages(connection().prepare("""
            SELECT \(Self.messageColumns) FROM messages WHERE number IN (
                SELECT (SELECT number FROM messages WHERE chat_id = chats.id
                        ORDER BY timestamp_ms DESC, number DESC LIMIT 1) FROM chats)
            """))
    }

    /// Keeps `message` as the pinned message of its chat, in place of any other. It does
    /// not become part of the chat's messages.
    public func savePinned(_ message: StoredMessage) throws(StoreError) {
        let replace = try connection().prepare(
            "INSERT OR REPLACE INTO pinned_messages (\(Self.messageColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
        try Self.bind(message, to: replace)
        try replace.run()
    }

    public func pinnedMessage(in chatID: String) throws(StoreError) -> StoredMessage? {
        let select = try connection().prepare(
            "SELECT \(Self.messageColumns) FROM pinned_messages WHERE chat_id = ?")
        try select.bind(1, chatID)
        return try Self.readMessages(select).first
    }

    /// Forgets which message of a chat is pinned.
    public func removePinned(in chatID: String) throws(StoreError) {
        let delete = try connection().prepare("DELETE FROM pinned_messages WHERE chat_id = ?")
        try delete.bind(1, chatID)
        try delete.run()
    }

    private static func bind(_ message: StoredMessage, to statement: Statement) throws(StoreError) {
        try statement.bind(1, message.id)
        try statement.bind(2, message.chatID)
        try statement.bind(3, message.senderID)
        try statement.bind(4, message.text)
        try statement.bind(5, message.timestamp.milliseconds)
        try statement.bind(6, message.encrypted)
        try statement.bind(7, message.undecryptable)
        try statement.bind(8, message.history)
    }

    private static func readMessages(_ select: Statement) throws(StoreError) -> [StoredMessage] {
        var messages: [StoredMessage] = []
        while try select.step() {
            messages.append(StoredMessage(
                id: select.string(0), chatID: select.string(1), senderID: select.string(2), text: select.string(3),
                timestamp: Date(milliseconds: select.integer(4)), encrypted: select.bool(5),
                undecryptable: select.bool(6), history: select.bool(7)))
        }
        return messages
    }

    // MARK: Unread counts

    /// How many messages of each chat are unread; chats with none are left out.
    public func unreadCounts() throws(StoreError) -> [String: Int] {
        let select = try connection().prepare("SELECT chat_id, count FROM unread")
        var counts: [String: Int] = [:]
        while try select.step() { counts[select.string(0)] = Int(select.integer(1)) }
        return counts
    }

    /// Sets the unread count of a chat: 0 once the person has read it.
    public func setUnread(_ count: Int, in chatID: String) throws(StoreError) {
        let statement = try connection().prepare(count > 0
            ? "INSERT OR REPLACE INTO unread (chat_id, count) VALUES (?1, ?2)"
            : "DELETE FROM unread WHERE chat_id = ?1 AND ?2 IS NOT NULL")
        try statement.bind(1, chatID)
        try statement.bind(2, Int64(count))
        try statement.run()
    }

    // MARK: Chat list

    /// Replaces the chat list, all of it or nothing, as each list from core replaces the
    /// one before. The messages and the unread count of a chat that is no longer listed stay.
    public func saveChats(_ chats: [StoredChat]) throws(StoreError) {
        let database = try connection()
        try database.transaction { () throws(StoreError) in
            try database.execute("DELETE FROM chats; DELETE FROM participants")
            let insertChat = try database.prepare("""
                INSERT INTO chats (id, name, kind, encrypted, last_activity_ms, preview_kind, preview_text, preview_sender_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """)
            let insertParticipant = try database.prepare(
                "INSERT INTO participants (chat_id, position, id, name) VALUES (?, ?, ?, ?)")
            var seen = Set<String>()
            for chat in chats where seen.insert(chat.id).inserted {
                try insertChat.bind(1, chat.id)
                try insertChat.bind(2, chat.name)
                try insertChat.bind(3, chat.kind.rawValue)
                try insertChat.bind(4, chat.encrypted)
                try insertChat.bind(5, chat.lastActivity.milliseconds)
                try insertChat.bind(6, chat.preview?.kind.rawValue)
                try insertChat.bind(7, chat.preview?.text)
                try insertChat.bind(8, chat.preview?.senderID)
                try insertChat.run()
                for (position, participant) in chat.participants.enumerated() {
                    try insertParticipant.bind(1, chat.id)
                    try insertParticipant.bind(2, Int64(position))
                    try insertParticipant.bind(3, participant.id)
                    try insertParticipant.bind(4, participant.name)
                    try insertParticipant.run()
                }
            }
        }
    }

    /// The chat list as it was last saved, in the same order.
    public func chats() throws(StoreError) -> [StoredChat] {
        let database = try connection()
        var participants: [String: [StoredParticipant]] = [:]
        let selectParticipants = try database.prepare(
            "SELECT chat_id, id, name FROM participants ORDER BY chat_id, position")
        while try selectParticipants.step() {
            participants[selectParticipants.string(0), default: []].append(
                StoredParticipant(id: selectParticipants.string(1), name: selectParticipants.string(2)))
        }
        let select = try database.prepare("""
            SELECT id, name, kind, encrypted, last_activity_ms, preview_kind, preview_text, preview_sender_id
            FROM chats ORDER BY position
            """)
        var chats: [StoredChat] = []
        while try select.step() {
            let id = select.string(0)
            let preview = select.optionalString(5).map {
                StoredPreview(kind: .init(rawValue: $0) ?? .other, text: select.optionalString(6),
                              senderID: select.optionalString(7))
            }
            chats.append(StoredChat(
                id: id, name: select.string(1), kind: .init(rawValue: select.string(2)) ?? .other,
                encrypted: select.bool(3), lastActivity: Date(milliseconds: select.integer(4)),
                preview: preview, participants: participants[id] ?? []))
        }
        return chats
    }

    // MARK: Closing and deleting

    /// Closes the file. Every later call throws `closed`.
    public func close() {
        database = nil
    }

    /// Closes the store and deletes its files: everything the store has of the account.
    /// Delete the account's key as well (`StoreKeychain.deleteKey`).
    public func deleteEverything() throws(StoreError) {
        close()
        if let file { try Self.deleteFiles(file) }
    }

    /// Deletes the files of an account whose store is not open, for example one whose
    /// key was lost. It is not an error when there are none.
    public static func deleteEverything(directory: URL, account: String) throws(StoreError) {
        try deleteFiles(file(directory: directory, account: account))
    }

    /// One file per account, so that a sign-out deletes a file instead of rows.
    static func file(directory: URL, account: String) throws(StoreError) -> URL {
        // Letters and digits only, since the account becomes a part of the file name.
        guard !account.isEmpty, account.utf8.allSatisfy({ isalnum(Int32($0)) != 0 && $0 < 128 }) else {
            throw .invalidAccount
        }
        return directory.appendingPathComponent("messages-\(account).db", isDirectory: false)
    }

    private static func deleteFiles(_ file: URL) throws(StoreError) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try files { manager in
                do {
                    try manager.removeItem(atPath: file.path(percentEncoded: false) + suffix)
                } catch CocoaError.fileNoSuchFile {}
            }
        }
    }

    private static func files(_ body: (FileManager) throws -> Void) throws(StoreError) {
        do {
            try body(.default)
        } catch {
            let error = error as NSError
            throw .file(code: error.code, message: error.domain)
        }
    }
}
