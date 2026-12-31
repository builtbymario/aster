#ifndef ASTER_SQLITE_SHIM_H
#define ASTER_SQLITE_SHIM_H
#include <sqlite3.h>

// SQLITE_TRANSIENT is a cast macro and sqlite3_db_config is variadic: Swift can import neither.
static inline int aster_bind_text(sqlite3_stmt *statement, int index, const char *text, sqlite3_uint64 bytes) {
    return sqlite3_bind_text64(statement, index, text, bytes, SQLITE_TRANSIENT, SQLITE_UTF8);
}
static inline int aster_bind_blob(sqlite3_stmt *statement, int index, const void *data, sqlite3_uint64 bytes) {
    return sqlite3_bind_blob64(statement, index, data, bytes, SQLITE_TRANSIENT);
}
/// Refuses SQL that could corrupt the file on purpose (writable_schema, writes to shadow tables).
static inline int aster_defensive(sqlite3 *database) {
    return sqlite3_db_config(database, SQLITE_DBCONFIG_DEFENSIVE, 1, (int *)0);
}
#endif
