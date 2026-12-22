#include "CGoSQLite.h"
#include <stddef.h>
#include <stdio.h>

typedef struct sqlite3 sqlite3;
int sqlite3_open(const char *, sqlite3 **);
int sqlite3_exec(sqlite3 *, const char *, void *, void *, char **);
int sqlite3_close(sqlite3 *);

int go_sqlite_write(const char *path, const char *text) {
    char sql[256];
    snprintf(sql, sizeof sql, "CREATE TABLE t (x); INSERT INTO t VALUES ('%s')", text);
    sqlite3 *db = NULL;
    int rc = sqlite3_open(path, &db);
    if (rc == 0) rc = sqlite3_exec(db, sql, NULL, NULL, NULL);
    sqlite3_close(db);
    return rc;
}
