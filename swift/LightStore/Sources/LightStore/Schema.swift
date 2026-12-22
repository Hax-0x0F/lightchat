/// One step of the schema. `PRAGMA user_version` holds the version of the last
/// step a file has been through.
struct Migration: Sendable {
    let version: Int
    let sql: String
}

enum Schema {
    /// Every step from an empty file, in order. A step that has shipped never
    /// changes: add a new one, and a fixture written by the old version
    /// (Tests/LightStoreTests/Fixtures).
    static let migrations = [
        Migration(version: 1, sql: """
            -- number: stable across VACUUM, so a search index can refer to it. It also
            -- orders messages of the same millisecond by arrival.
            CREATE TABLE messages (
                number INTEGER PRIMARY KEY,
                chat_id TEXT NOT NULL,
                id TEXT NOT NULL,
                sender_id TEXT NOT NULL,
                text TEXT NOT NULL,
                timestamp_ms INTEGER NOT NULL,
                encrypted INTEGER NOT NULL,
                undecryptable INTEGER NOT NULL,
                history INTEGER NOT NULL,
                UNIQUE (chat_id, id)
            ) STRICT;
            CREATE INDEX messages_by_time ON messages (chat_id, timestamp_ms);

            -- Kept apart from messages: Meta sends a pinned message even when it is old,
            -- and the messages between it and the newest ones may be missing.
            CREATE TABLE pinned_messages (
                chat_id TEXT PRIMARY KEY,
                id TEXT NOT NULL,
                sender_id TEXT NOT NULL,
                text TEXT NOT NULL,
                timestamp_ms INTEGER NOT NULL,
                encrypted INTEGER NOT NULL,
                undecryptable INTEGER NOT NULL,
                history INTEGER NOT NULL
            ) STRICT, WITHOUT ROWID;

            CREATE TABLE chats (
                position INTEGER PRIMARY KEY,
                id TEXT NOT NULL UNIQUE,
                name TEXT NOT NULL,
                kind TEXT NOT NULL,
                encrypted INTEGER NOT NULL,
                last_activity_ms INTEGER NOT NULL,
                preview_kind TEXT,
                preview_text TEXT,
                preview_sender_id TEXT
            ) STRICT;

            CREATE TABLE participants (
                chat_id TEXT NOT NULL,
                position INTEGER NOT NULL,
                id TEXT NOT NULL,
                name TEXT NOT NULL,
                PRIMARY KEY (chat_id, position)
            ) STRICT, WITHOUT ROWID;
            """),
        Migration(version: 2, sql: """
            -- Apart from chats, whose rows each new chat list replaces. No row means none unread.
            CREATE TABLE unread (
                chat_id TEXT PRIMARY KEY,
                count INTEGER NOT NULL
            ) STRICT, WITHOUT ROWID;
            """),
        Migration(version: 3, sql: """
            -- source holds everything a download needs, media keys and signed addresses included.
            -- It is the last column, so reading the others does not load it.
            CREATE TABLE attachments (
                message INTEGER NOT NULL, -- messages.number
                position INTEGER NOT NULL,
                id TEXT,
                kind TEXT NOT NULL,
                width INTEGER,
                height INTEGER,
                name TEXT,
                view_once INTEGER NOT NULL,
                downloadable INTEGER NOT NULL,
                source BLOB NOT NULL,
                PRIMARY KEY (message, position)
            ) STRICT;

            -- Small pictures of photos. Apart from attachments, whose rows a later copy updates.
            CREATE TABLE thumbnails (
                message INTEGER NOT NULL,
                position INTEGER NOT NULL,
                data BLOB NOT NULL,
                PRIMARY KEY (message, position)
            ) STRICT;
            """),
    ]
}

extension Database {
    /// Brings the file to the last of `migrations`, in one transaction: either every
    /// step reaches the file or none does, also when the app dies in between.
    func migrate(_ migrations: [Migration]) throws(StoreError) {
        let found = try integer("PRAGMA user_version")
        let supported = migrations.last?.version ?? 0
        guard found <= supported else { throw .newerSchema(found: found, supported: supported) }
        // Set after the key and the version are known to fit, so a refused file is not touched.
        // WAL with synchronous NORMAL: a power cut may lose the last batch, never the file.
        // cache_size in KiB: SQLite would take 2 MB; pages of messages need far less.
        try execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA cache_size = -1024;
            """)
        guard found < supported else { return }
        do throws(StoreError) {
            try transaction { () throws(StoreError) in
                for migration in migrations where migration.version > found {
                    try execute(migration.sql)
                    try execute("PRAGMA user_version = \(migration.version)")
                }
            }
        } catch {
            guard case .database(let code, let message) = error else { throw error }
            throw .migrationFailed(from: found, to: supported, code: code, message: message)
        }
    }
}
