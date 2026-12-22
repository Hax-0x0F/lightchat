// The SQLite inside LightCore's Go archive, reached through the names the archive
// exports: the copy that core's Go code uses for e2ee.db. Nothing else in the
// binary defines these names, or the link fails or this check does.
#ifndef CGOSQLITE_H
#define CGOSQLITE_H

const char *sqlite3_sourceid(void);

// Writes a database with one row of text; returns an SQLite result code.
int go_sqlite_write(const char *path, const char *text);

#endif
