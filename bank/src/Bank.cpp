#include "Bank.h"
#include "Share.h"
#include "Schema.h"
#include "Text.h"
#include <QDate>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QLockFile>
#include <QUuid>
#include <QtEndian>
#include <map>
#include <mutex>
#include <sqlite3.h>

static const QString file = "library.sqlite";
/// 旧 PaperSmith 用到第几版
static constexpr int oldVersion = 5;

QString newUuid() { return QUuid::createUuid().toString(QUuid::WithoutBraces); }

static sqlite3 *connect(const QString &path) {
    sqlite3 *db = nullptr;
    if (sqlite3_open_v2(path.toUtf8().constData(), &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) != SQLITE_OK) {
        const auto why = QString::fromUtf8(sqlite3_errmsg(db));
        sqlite3_close(db);
        fail("打不开题库：" + why);
    }
    sqlite3_busy_timeout(db, 3000);
    return db;
}

int Bank::version(const QString &folder) {
    // 直接看文件头：版本号在第 60 字节起的 4 个字节。不用打开数据库，也就不会动到别人的题库
    QFile f(QDir(folder).filePath(file));
    if (!f.open(QFile::ReadOnly)) return 0;
    const auto head = f.read(100);
    return head.size() == 100 && head.startsWith("SQLite format 3") ? int(qFromBigEndian<quint32>(head.constData() + 60)) : 0;
}

/// 同一个程序里可以开几次（如后台导入），别的程序和别的电脑同时只能有一个
static std::shared_ptr<QLockFile> locked(const QString &folder) {
    static std::mutex mutex;
    const std::lock_guard guard(mutex);
    static std::map<QString, std::weak_ptr<QLockFile>> held;
    const auto key = QDir(folder).canonicalPath();
    if (auto lock = held[key].lock()) return lock;
    auto lock = std::make_shared<QLockFile>(QDir(folder).filePath(".正在使用"));
    lock->setStaleLockTime(0);
    if (!lock->tryLock(200)) {
        qint64 pid; QString host, app;
        lock->getLockInfo(&pid, &host, &app);
        fail(QString("题库正在被%1使用。先在那边关掉再打开；如果那边已经不开了，删掉题库文件夹里的“.正在使用”").arg(host.isEmpty() ? "别的程序" : "电脑“" + host + "”"));
    }
    held[key] = lock;
    return lock;
}

Bank::Bank(const QString &folder) : root(folder) {
    const int v = version(folder);
    // 不能直接升级，旧版还要用它
    if (v > 0 && v <= oldVersion) fail("这是旧版 PaperSmith 的题库，新版不能用。换个文件夹新建一个");
    if (v > int(migrations().size())) fail(QString("这个题库是更新版本的 PaperSmith 建的（结构第 %1 版），请先升级 PaperSmith").arg(v));
    for (auto dir : {"assets", "types", "资料"}) if (!QDir(root).mkpath(dir)) fail("建不了文件夹：" + QDir(root).filePath(dir));
    lock = locked(root);
    db = connect(QDir(root).filePath(file));
    try {
        execute(db, "PRAGMA foreign_keys = ON");
        execute(db, "PRAGMA journal_mode = WAL");
        execute(db, "PRAGMA synchronous = NORMAL");
        // 临时数据放内存、缓存给到 32 MB。默认的设置在成批存题时反复开临时文件，Windows 上尤其慢
        execute(db, "PRAGMA temp_store = MEMORY");
        execute(db, "PRAGMA cache_size = -32000");
        migrate();
        if (lock.use_count() == 1) {
            Transaction step(db);
            const auto recovered = Query(db, "UPDATE reading_pages SET status = 'waiting' WHERE status = 'reading'").run();
            const auto helpers = Query(db, "UPDATE draft_help SET status = 'waiting' WHERE status = 'working'").run();
            const auto sortings = Query(db, "UPDATE draft_topics SET status = 'waiting' WHERE status = 'working'").run();
            step.commit();
            if (recovered || helpers || sortings) touch();
            Share::recoverFiles(*this);
        }
    } catch (...) { sqlite3_close(db); throw; }
}
Bank::~Bank() { sqlite3_close(db); }

void Bank::migrate() {
    int at = 0;
    { Query q(db, "PRAGMA user_version"); if (q.next()) at = int(q.number(0)); }
    const auto &all = migrations();
    if (at == int(all.size())) return;
    for (; at < int(all.size()); ++at) {
        Transaction step(db);
        execute(db, all[at]);
        execute(db, QString("PRAGMA user_version = %1").arg(at + 1).toLatin1());
        step.commit();
    }
    fillUuids();
    fillPrints();
}
void Bank::fillUuids() {
    Transaction step(db);
    for (auto table : {"questions", "knowledge_points", "papers", "tags"}) {
        Ids missing;
        Query q(db, QString("SELECT id FROM %1 WHERE uuid IS NULL").arg(table));
        while (q.next()) missing << q.number(0);
        for (auto id : missing) Query(db, QString("UPDATE %1 SET uuid = ? WHERE id = ?").arg(table)).bind(newUuid()).bind(id).run();
    }
    step.commit();
}
void Bank::fillPrints() {
    Transaction step(db);
    QList<std::pair<qint64, QByteArray>> missing;
    { Query q(db, "SELECT id, body FROM questions WHERE id NOT IN (SELECT question_id FROM prints)"); while (q.next()) missing << std::pair{q.number(0), q.bytes(1)}; }
    for (const auto &[id, body] : missing) index(id, QJsonDocument::fromJson(body).object());
    step.commit();
}

QString Bank::backUp() {
    const QDir dir(root + "/backups");
    if (!dir.mkpath(".")) fail("建不了备份文件夹");
    const auto name = dir.filePath(QDate::currentDate().toString("yyyy-MM-dd") + ".sqlite");
    if (QFile::exists(name)) return {};
    // 先写成临时文件，完整了再改名
    QFile::remove(name + ".tmp");
    Query(db, "VACUUM INTO ?").bind(name + ".tmp").run();
    if (!QFile::rename(name + ".tmp", name)) fail("备份没有写成");
    auto old = dir.entryList({"20*.sqlite"}, QDir::Files, QDir::Name);
    while (old.size() > 10) QFile::remove(dir.filePath(old.takeFirst()));
    return name;
}

QStringList Bank::subjects() const {
    QStringList out;
    Query q(db, R"(SELECT name FROM subjects ORDER BY "order", id)");
    while (q.next()) out << q.text(0);
    return out;
}
