// SQLCipher as one private translation unit; include/CSQLCipher.h says why.

#if !__has_include("../../Vendor/sqlcipher/sqlite3.c")
#error "SQLCipher's source is missing: run swift/LightStore/build-sqlcipher.sh"
#else

// Every public SQLite function becomes local to this file.
#define SQLITE_API static

// What SQLCipher needs, with Apple's CommonCrypto as the cipher.
#define SQLITE_HAS_CODEC 1
#define SQLCIPHER_CRYPTO_CC 1
#define SQLITE_EXTRA_INIT sqlcipher_extra_init
#define SQLITE_EXTRA_INIT_MUTEXED sqlcipher_extra_init
#define SQLITE_EXTRA_SHUTDOWN sqlcipher_extra_shutdown
// SQLCipher writes to the system log by default. This store logs nothing.
#define SQLCIPHER_OMIT_LOG 1
#define SQLCIPHER_OMIT_DEFAULT_LOGGING 1

// Temporary tables and sorts stay in memory: temporary files are not encrypted.
#define SQLITE_TEMP_STORE 3
// One connection, used by one thread at a time (MessageStore is an actor).
#define SQLITE_THREADSAFE 2
// Search (v0.5) needs it inside the encrypted file.
#define SQLITE_ENABLE_FTS5 1
// Smaller and stricter: no memory statistics, no extensions from disk, no shared
// cache, and "text" in double quotes is a name, never a string.
#define SQLITE_DEFAULT_MEMSTATUS 0
#define SQLITE_OMIT_LOAD_EXTENSION 1
#define SQLITE_OMIT_SHARED_CACHE 1
#define SQLITE_DQS 0

// Upstream's warnings are not ours to fix.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#include "../../Vendor/sqlcipher/sqlite3.c"
#pragma clang diagnostic pop

#include "CSQLCipher.h"

_Static_assert(LSQ_OK == SQLITE_OK && LSQ_NOTADB == SQLITE_NOTADB && LSQ_ROW == SQLITE_ROW && LSQ_DONE == SQLITE_DONE,
               "the header repeats SQLite's codes");

#define DB(p) ((sqlite3 *)(p))
#define STATEMENT(p) ((sqlite3_stmt *)(p))

int lsq_open(const char *path, const uint8_t *key, lsq_db **out) {
    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL);
    *out = (lsq_db *)db;
    if (rc != SQLITE_OK) return rc;
    sqlite3_extended_result_codes(db, 1);
    sqlite3_busy_timeout(db, 2000);

    // x'<64 hex digits>' is a raw key: SQLCipher derives no key from a passphrase.
    static const char digits[] = "0123456789abcdef";
    char literal[2 + 2 * LSQ_KEY_BYTES + 1];
    char *p = literal;
    *p++ = 'x';
    *p++ = '\'';
    for (int i = 0; i < LSQ_KEY_BYTES; i++) {
        *p++ = digits[key[i] >> 4];
        *p++ = digits[key[i] & 15];
    }
    *p = '\'';
    rc = sqlite3_key(db, literal, sizeof literal);
    memset_s(literal, sizeof literal, 0, sizeof literal);
    if (rc != SQLITE_OK) return rc;
    // SQLCipher 5 changes the default file format. Naming this one keeps files readable.
    return sqlite3_exec(db, "PRAGMA cipher_compatibility = 4", NULL, NULL, NULL);
}

int lsq_check_key(lsq_db *db) {
    // The first read decrypts and authenticates page 1.
    return sqlite3_exec(DB(db), "SELECT count(*) FROM sqlite_schema", NULL, NULL, NULL);
}

void lsq_close(lsq_db *db) { sqlite3_close_v2(DB(db)); }
int lsq_exec(lsq_db *db, const char *sql) { return sqlite3_exec(DB(db), sql, NULL, NULL, NULL); }
const char *lsq_errmsg(lsq_db *db) { return sqlite3_errmsg(DB(db)); }

int lsq_prepare(lsq_db *db, const char *sql, lsq_statement **out) {
    sqlite3_stmt *s = NULL;
    int rc = sqlite3_prepare_v2(DB(db), sql, -1, &s, NULL);
    *out = (lsq_statement *)s;
    return rc;
}

void lsq_finalize(lsq_statement *s) { sqlite3_finalize(STATEMENT(s)); }
int lsq_step(lsq_statement *s) { return sqlite3_step(STATEMENT(s)); }

void lsq_reset(lsq_statement *s) {
    sqlite3_reset(STATEMENT(s));
    sqlite3_clear_bindings(STATEMENT(s));
}

int lsq_bind_text(lsq_statement *s, int index, const char *text, int64_t bytes) {
    return sqlite3_bind_text64(STATEMENT(s), index, text, (sqlite3_uint64)bytes, SQLITE_TRANSIENT, SQLITE_UTF8);
}

int lsq_bind_blob(lsq_statement *s, int index, const void *data, int64_t bytes) {
    return sqlite3_bind_blob64(STATEMENT(s), index, data, (sqlite3_uint64)bytes, SQLITE_TRANSIENT);
}

int lsq_bind_int(lsq_statement *s, int index, int64_t value) { return sqlite3_bind_int64(STATEMENT(s), index, value); }
int lsq_bind_null(lsq_statement *s, int index) { return sqlite3_bind_null(STATEMENT(s), index); }
int64_t lsq_column_int(lsq_statement *s, int column) { return sqlite3_column_int64(STATEMENT(s), column); }

const uint8_t *lsq_column_text(lsq_statement *s, int column, int64_t *bytes) {
    const unsigned char *text = sqlite3_column_text(STATEMENT(s), column);
    *bytes = sqlite3_column_bytes(STATEMENT(s), column);
    return text;
}

const void *lsq_column_blob(lsq_statement *s, int column, int64_t *bytes) {
    const void *data = sqlite3_column_blob(STATEMENT(s), column);
    *bytes = sqlite3_column_bytes(STATEMENT(s), column);
    return data;
}

const char *lsq_source_id(void) { return sqlite3_sourceid(); }

#endif
