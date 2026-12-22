// The part of SQLite that LightStore uses, under names of its own.
//
// The Go archive of LightCore exports a plain SQLite as sqlite3_*. A second
// library with those names is resolved by link order, and the wrong order writes
// an unencrypted file without an error (docs/findings/storage.md). So SQLCipher
// is compiled into csqlcipher.c with every sqlite3_* function static, and only
// the lsq_* functions below leave that file. Never include sqlite3.h here.
#ifndef CSQLCIPHER_H
#define CSQLCIPHER_H

#include <stdint.h>

typedef struct lsq_db lsq_db;
typedef struct lsq_statement lsq_statement;

// SQLite result codes the Swift side compares with.
#define LSQ_OK 0
#define LSQ_NOTADB 26
#define LSQ_ROW 100
#define LSQ_DONE 101

#define LSQ_KEY_BYTES 32

// Opens or creates the file with a raw 32-byte key. Only lsq_check_key tells
// whether the key fits. *out is set even on failure, unless memory ran out, and
// needs lsq_close.
int lsq_open(const char *_Nonnull path, const uint8_t *_Nonnull key, lsq_db *_Nullable *_Nonnull out);
// LSQ_NOTADB when the key does not open the file.
int lsq_check_key(lsq_db *_Nonnull db);
void lsq_close(lsq_db *_Nonnull db);
int lsq_exec(lsq_db *_Nonnull db, const char *_Nonnull sql);
const char *_Nonnull lsq_errmsg(lsq_db *_Nonnull db);

int lsq_prepare(lsq_db *_Nonnull db, const char *_Nonnull sql, lsq_statement *_Nullable *_Nonnull out);
void lsq_finalize(lsq_statement *_Nonnull s);
int lsq_step(lsq_statement *_Nonnull s);
// Makes the statement ready for its next run and forgets its values.
void lsq_reset(lsq_statement *_Nonnull s);
int lsq_bind_text(lsq_statement *_Nonnull s, int index, const char *_Nonnull text, int64_t bytes);
int lsq_bind_blob(lsq_statement *_Nonnull s, int index, const void *_Nonnull data, int64_t bytes);
int lsq_bind_int(lsq_statement *_Nonnull s, int index, int64_t value);
int lsq_bind_null(lsq_statement *_Nonnull s, int index);
int64_t lsq_column_int(lsq_statement *_Nonnull s, int column);
// NULL for an SQL NULL. Valid until the next step, reset or finalize.
const uint8_t *_Nullable lsq_column_text(lsq_statement *_Nonnull s, int column, int64_t *_Nonnull bytes);
// The same for bytes. NULL for an empty value as well.
const void *_Nullable lsq_column_blob(lsq_statement *_Nonnull s, int column, int64_t *_Nonnull bytes);

// Which SQLite this is: the ID of the source it was built from.
const char *_Nonnull lsq_source_id(void);

#endif
