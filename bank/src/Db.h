#pragma once
#include <QByteArray>
#include <QString>
#include <optional>
#include <type_traits>

struct sqlite3;
struct sqlite3_stmt;

/// 题库里的错误，text 直接给用户看
struct BankError { QString text; };

/// 一条 SQL。参数按次序绑定；用完即扔
class Query {
public:
    Query(sqlite3 *db, const QString &sql);
    ~Query();
    Query(const Query &) = delete;
    Query &operator=(const Query &) = delete;

    Query &bind(qint64 v);
    Query &bind(double v);
    Query &bind(const QString &v);
    Query &bind(const QByteArray &v);
    Query &null();
    template <class T> requires(std::is_integral_v<T> && !std::is_same_v<T, qint64>) Query &bind(T v) { return bind(qint64(v)); }
    template <class T> Query &bind(const std::optional<T> &v) { return v ? bind(*v) : null(); }
    /// 空文字当作没填
    Query &orNull(const QString &v) { return v.isEmpty() ? null() : bind(v); }

    /// 走到下一行，没有了返回 false
    bool next();
    /// 执行到底，返回改了几行
    int run();
    bool isNull(int column) const;
    qint64 number(int column) const;
    double real(int column) const;
    QString text(int column) const;
    QByteArray bytes(int column) const;
private:
    sqlite3 *db;
    sqlite3_stmt *statement = nullptr;
    int bound = 0;
};

/// 要么全做完，要么一点不留。没有 commit 就离开时自动撤回；可以套着用
class Transaction {
public:
    explicit Transaction(sqlite3 *db, bool writes = false);
    ~Transaction();
    void commit();
private:
    sqlite3 *db;
    bool isDone = false, immediate = false;
};

void execute(sqlite3 *db, const char *sql);
[[noreturn]] void fail(const QString &text);
