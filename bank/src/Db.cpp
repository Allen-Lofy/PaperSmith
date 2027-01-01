#include "Db.h"
#include <sqlite3.h>

void fail(const QString &text) { throw BankError{text}; }
static void check(sqlite3 *db, int code) {
    if (code == SQLITE_OK || code == SQLITE_ROW || code == SQLITE_DONE) return;
    if (code == SQLITE_BUSY || code == SQLITE_LOCKED) fail("题库正被别的程序占用，稍后再试");
    if (code == SQLITE_FULL) fail("磁盘满了，没有存下来");
    fail("题库读写出错：" + QString::fromUtf8(sqlite3_errmsg(db)));
}

Query::Query(sqlite3 *db, const QString &sql) : db(db) {
    const auto text = sql.toUtf8();
    check(db, sqlite3_prepare_v2(db, text.constData(), int(text.size()), &statement, nullptr));
}
Query::~Query() { sqlite3_finalize(statement); }
Query &Query::bind(qint64 v) { check(db, sqlite3_bind_int64(statement, ++bound, v)); return *this; }
Query &Query::bind(double v) { check(db, sqlite3_bind_double(statement, ++bound, v)); return *this; }
Query &Query::bind(const QString &v) { const auto t = v.toUtf8(); check(db, sqlite3_bind_text(statement, ++bound, t.constData(), int(t.size()), SQLITE_TRANSIENT)); return *this; }
Query &Query::bind(const QByteArray &v) { check(db, sqlite3_bind_blob(statement, ++bound, v.constData(), int(v.size()), SQLITE_TRANSIENT)); return *this; }
Query &Query::null() { check(db, sqlite3_bind_null(statement, ++bound)); return *this; }
bool Query::next() { const int code = sqlite3_step(statement); check(db, code); return code == SQLITE_ROW; }
int Query::run() { while (next()) {} return sqlite3_changes(db); }
bool Query::isNull(int c) const { return sqlite3_column_type(statement, c) == SQLITE_NULL; }
qint64 Query::number(int c) const { return sqlite3_column_int64(statement, c); }
double Query::real(int c) const { return sqlite3_column_double(statement, c); }
QString Query::text(int c) const { const auto t = reinterpret_cast<const char *>(sqlite3_column_text(statement, c)); return QString::fromUtf8(t, t ? sqlite3_column_bytes(statement, c) : 0); }
QByteArray Query::bytes(int c) const { const auto b = static_cast<const char *>(sqlite3_column_blob(statement, c)); return {b, b ? sqlite3_column_bytes(statement, c) : 0}; }

void execute(sqlite3 *db, const char *sql) { check(db, sqlite3_exec(db, sql, nullptr, nullptr, nullptr)); }

Transaction::Transaction(sqlite3 *db, bool writes) : db(db), immediate(writes && sqlite3_get_autocommit(db)) {
    execute(db, immediate ? "BEGIN IMMEDIATE" : "SAVEPOINT step");
}
Transaction::~Transaction() { if (!isDone) sqlite3_exec(db, immediate ? "ROLLBACK" : "ROLLBACK TO step; RELEASE step", nullptr, nullptr, nullptr); }
void Transaction::commit() { execute(db, immediate ? "COMMIT" : "RELEASE step"); isDone = true; }
