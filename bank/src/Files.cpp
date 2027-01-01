#include "FileDisk.h"
#include "Text.h"
#include <QDir>
#include <QHash>
#include <QSet>
#include <algorithm>
#include <tuple>
#include <utility>

using namespace FileDisk;

Files::Files(Bank &bank) : bank(bank), directory(QDir(bank.folder()).canonicalPath() + "/资料") {
    if (directory == "/资料") fail("找不到题库文件夹");
    ensureRoot(directory);
}
QString Files::root() const { return directory; }
QString Files::place(const QString &path) const { return resolve(directory, path); }

namespace {
struct Saved {
    qint64 id, size, time;
    QString path;
    QByteArray hash;
    bool missing;
};
constexpr auto savedColumns = "id, size, modified, path, hash, missing";
Saved saved(const Query &q) { return {q.number(0), q.number(1), q.number(2), q.text(3), q.bytes(4), bool(q.number(5))}; }
Saved savedFile(sqlite3 *db, qint64 id) {
    Query q(db, QString("SELECT ") + savedColumns + " FROM material_files WHERE id = ?");
    if (!q.bind(id).next()) fail(QString("找不到编号为 %1 的资料").arg(id));
    return saved(q);
}
QString fileWords(const QString &text) { return searchText(QJsonValue(nfc(text))); }

qint64 insertFile(sqlite3 *db, const QString &path, qint64 size, qint64 time, const QByteArray &hash, qint64 group) {
    Query q(db, "INSERT INTO material_files (path, size, modified, hash, kind, scan_group) VALUES (?, ?, ?, ?, ?, ?) RETURNING id");
    q.bind(path).bind(size).bind(time).bind(hash).bind(kind(path)).bind(group).next();
    const auto id = q.number(0);
    Query(db, "INSERT INTO material_fts (rowid, name, body) VALUES (?, ?, '')").bind(id).bind(fileWords(leaf(path))).run();
    return id;
}
void updateFile(sqlite3 *db, const Saved &old, const QString &path, qint64 size, qint64 time, const QByteArray &hash) {
    const bool changed = old.hash != hash;
    Query(db, "UPDATE material_files SET path = ?, size = ?, modified = ?, hash = ?, kind = ?, missing = 0, "
              "has_text = CASE WHEN ? THEN 0 ELSE has_text END, scan_group = CASE WHEN missing THEN 0 ELSE scan_group END WHERE id = ?")
        .bind(path).bind(size).bind(time).bind(hash).bind(kind(path)).bind(changed).bind(old.id).run();
    if (changed) Query(db, "UPDATE material_fts SET name = ?, body = '' WHERE rowid = ?").bind(fileWords(leaf(path))).bind(old.id).run();
    else if (leaf(old.path) != leaf(path))
        Query(db, "UPDATE material_fts SET name = ? WHERE rowid = ?").bind(fileWords(leaf(path))).bind(old.id).run();
}
QJsonArray uncertain(sqlite3 *db) {
    Query q(db, "SELECT a.id, a.path, b.path FROM material_files a JOIN material_files b "
                "ON b.scan_group >= a.scan_group AND b.kind = a.kind AND b.missing = 0 "
                "WHERE a.missing = 1 AND a.scan_group != 0 ORDER BY a.id, b.path");
    QJsonArray out, maybe;
    qint64 id = 0;
    QString path;
    while (q.next()) {
        if (id != q.number(0)) {
            if (id) out << QJsonObject{{"id", id}, {"path", path}, {"maybe", maybe}};
            id = q.number(0);
            path = q.text(1);
            maybe = {};
        }
        maybe << q.text(2);
    }
    if (id) out << QJsonObject{{"id", id}, {"path", path}, {"maybe", maybe}};
    return out;
}
}

QJsonObject Files::scan(const Progress &progress) {
    const auto revision = bank.revision();
    auto db = bank.db;
    QList<Saved> before;
    QHash<QString, qsizetype> live;
    QMultiHash<QString, qsizetype> missing;
    {
        Query q(db, QString("SELECT ") + savedColumns + " FROM material_files ORDER BY id");
        while (q.next()) {
            auto old = saved(q);
            if (old.missing) missing.insert(old.path, before.size());
            else live.insert(old.path, before.size());
            before << std::move(old);
        }
    }
    struct Seen { Entry entry; qint64 size, time; QByteArray hash; qsizetype old = -1; bool isBusy = false; };
    QList<Seen> seen;
    QSet<QString> dirs;
    const bool madeRoot = !QFileInfo(directory).exists();
    QJsonArray busy;
    for (const auto &entry : walk(ensureRoot(directory))) {
        if (entry.info.isDir()) dirs.insert(entry.path);
        else seen << Seen{entry, entry.info.size(), modified(entry.info), {}, live.value(entry.path, -1)};
    }
    QList<bool> used(before.size(), false);
    QHash<QByteArray, qsizetype> newByHash, oldByHash;
    auto remember = [](auto &byHash, const QByteArray &hash, qsizetype i) {
        byHash[hash] = byHash.contains(hash) ? -1 : i;
    };
    auto report = [&](qint64 done) {
        if (progress && !progress(done, seen.size())) fail("已取消扫描资料");
    };
    report(0);
    for (qsizetype i = 0; i < seen.size(); ++i) {
        auto &now = seen[i];
        const auto &info = now.entry.info;
        auto hashFile = [&] {
            return digest(info, progress ? std::function<bool()>([&] { return progress(i, seen.size()); }) : std::function<bool()>{});
        };
        if (now.old >= 0) {
            const auto &old = before[now.old];
            if (old.size == now.size && old.time == now.time) now.hash = old.hash;
            // 正在写、读不了的先照旧，下次再看，别的文件不受影响
            else try { now.hash = hashFile(); } catch (const BankError &) { busy << now.entry.path; std::tie(now.size, now.time, now.hash) = std::tuple(old.size, old.time, old.hash); }
        } else {
            // 找回原路径也要核对内容，免得同名的新文件继承旧关联。
            try { now.hash = hashFile(); } catch (const BankError &) { busy << now.entry.path; now.isBusy = true; report(i + 1); continue; }
            const auto matches = missing.values(now.entry.path);
            for (const auto at : matches) {
                if (before[at].hash != now.hash) continue;
                if (now.old >= 0) { now.old = -1; break; }
                now.old = at;
            }
        }
        if (now.hash.isEmpty()) fail("已取消扫描资料");
        if (now.old >= 0) used[now.old] = true;
        else remember(newByHash, now.hash, i);
        report(i + 1);
    }
    if (bank.revision() != revision) fail("题库在扫描时发生变化，请重新扫描");
    for (qsizetype i = 0; i < before.size(); ++i) if (!used[i]) remember(oldByHash, before[i].hash, i);
    for (auto it = newByHash.constBegin(); it != newByHash.constEnd(); ++it) {
        const auto at = oldByHash.value(it.key(), -1);
        if (it.value() < 0 || at < 0) continue;
        seen[it.value()].old = at;
        used[at] = true;
    }

    QJsonArray added, removed, moved, changed;
    bool didChange = madeRoot;
    Transaction step(db, true);
    Query newest(db, "SELECT coalesce(max(scan_group), 0) + 1 FROM material_files");
    newest.next();
    const auto group = newest.number(0);
    for (qsizetype i = 0; i < before.size(); ++i) {
        const auto &old = before[i];
        if (used[i] || old.missing) continue;
        Query(db, "UPDATE material_files SET missing = 1, scan_group = ? WHERE id = ?").bind(group).bind(old.id).run();
        removed << old.id;
    }
    for (const auto &now : std::as_const(seen)) {
        if (now.isBusy) continue;
        const auto &path = now.entry.path;
        const auto time = now.time, size = now.size;
        if (now.old < 0) { added << insertFile(db, path, size, time, now.hash, group); continue; }
        const auto &old = before[now.old];
        if (!old.missing && old.path == path && old.time == time && old.size == size && old.hash == now.hash) continue;
        updateFile(db, old, path, size, time, now.hash);
        if (old.missing) added << old.id;
        if (old.path != path) moved << QJsonObject{{"id", old.id}, {"from", old.path}, {"to", path}};
        if (old.hash != now.hash || old.time != time || old.size != size) changed << old.id;
    }
    QStringList removedDirs;
    {
        Query q(db, "SELECT path FROM material_folders");
        while (q.next()) if (!dirs.remove(q.text(0))) removedDirs << q.text(0);
    }
    for (const auto &path : removedDirs) Query(db, "DELETE FROM material_folders WHERE path = ?").bind(path).run();
    for (const auto &path : std::as_const(dirs)) Query(db, "INSERT INTO material_folders VALUES (?)").bind(path).run();
    didChange |= !added.isEmpty() || !removed.isEmpty() || !moved.isEmpty() || !changed.isEmpty() || !dirs.isEmpty() || !removedDirs.isEmpty();
    const auto unsure = uncertain(db);
    step.commit();
    if (didChange) bank.touch();
    return {{"added", added}, {"removed", removed}, {"moved", moved}, {"changed", changed}, {"unsure", unsure}, {"busy", busy}, {"isSame", !didChange}};
}

void Files::settle(qint64 id, const QString &path) {
    auto db = bank.db;
    const auto old = savedFile(db, id);
    if (!old.missing) fail("这份资料没有丢失");
    if (path.isEmpty()) {
        if (Query(db, "UPDATE material_files SET scan_group = 0 WHERE id = ? AND scan_group != 0").bind(id).run()) bank.touch();
        return;
    }
    const QFileInfo info(place(path));
    const auto hash = digest(info);
    const auto rel = relative(path);
    Query match(db, QString("SELECT ") + savedColumns + " FROM material_files f WHERE path = ? AND missing = 0 AND "
        "EXISTS (SELECT 1 FROM material_files a WHERE a.id = ? AND a.scan_group != 0 AND a.scan_group <= f.scan_group AND a.kind = f.kind)");
    if (!match.bind(rel).bind(id).next()) fail("这份资料不在待确认的名单里，请重新扫描");
    const auto other = saved(match);
    if (other.hash != hash) fail("这份资料已变动，请重新扫描");
    Transaction step(db);
    for (const auto &[table, key] : {std::pair{"material_tags", "tag"}, {"material_topics", "kp_id"}, {"material_questions", "question_id"}})
        Query(db, QString("INSERT OR IGNORE INTO %1 SELECT ?, %2 FROM %1 WHERE file_id = ?").arg(table, key)).bind(id).bind(other.id).run();
    Query(db, "DELETE FROM material_files WHERE id = ?").bind(other.id).run();
    updateFile(db, old, rel, info.size(), modified(info), hash);
    step.commit();
    bank.touch();
}

qint64 Files::record(const QString &path, qint64 size, qint64 time, const QByteArray &hash) {
    auto db = bank.db;
    Transaction step(db);
    Query(db, "UPDATE material_files SET missing = 1, scan_group = 0 WHERE path = ? AND missing = 0 AND hash != ?")
        .bind(path).bind(hash).run();
    const auto prior = [&]() -> std::optional<Saved> {
        Query q(db, QString("SELECT ") + savedColumns + " FROM material_files WHERE path = ? AND hash = ? ORDER BY missing, id DESC LIMIT 1");
        if (q.bind(path).bind(hash).next()) return saved(q);
        return {};
    }();
    const auto id = prior ? prior->id : insertFile(db, path, size, time, hash, 0);
    if (prior) updateFile(db, *prior, path, size, time, hash);
    step.commit();
    bank.touch();
    return id;
}

void Files::relocate(const QString &from, const QString &to, bool tree) {
    auto db = bank.db;
    const QString within = tree ? "path = ? OR substr(path, 1, length(?) + 1) = ? || '/'" : "path = ?";
    auto bind = [&](Query &q) -> Query & { q.bind(from); if (tree) q.bind(from).bind(from); return q; };
    Transaction step(db);
    if (to.isEmpty()) {
        Query q(db, "UPDATE material_files SET missing = 1, scan_group = 0 WHERE missing = 0 AND (" + within + ")");
        bind(q).run();
    } else {
        QList<Saved> rows;
        { Query q(db, QString("SELECT ") + savedColumns + " FROM material_files WHERE missing = 0 AND (" + within + ")"); bind(q); while (q.next()) rows << saved(q); }
        for (const auto &old : rows) {
            const auto path = to + old.path.mid(from.size());
            // 目标路径可能还有一次外部删除留下的未扫描记录。
            Query(db, "UPDATE material_files SET missing = 1, scan_group = 0 WHERE path = ? AND missing = 0 AND id != ?").bind(path).bind(old.id).run();
            updateFile(db, old, path, old.size, old.time, old.hash);
        }
    }
    if (tree) {
        Query folders(db, to.isEmpty() ? "DELETE FROM material_folders WHERE " + within
            : "UPDATE OR REPLACE material_folders SET path = ? || substr(path, length(?) + 1) WHERE " + within);
        if (!to.isEmpty()) folders.bind(to).bind(from);
        bind(folders).run();
        if (!to.isEmpty()) Query(db, "INSERT OR IGNORE INTO material_folders VALUES (?)").bind(to).run();
    }
    step.commit();
    bank.touch();
}

namespace {
constexpr auto fileColumns = "f.id, f.path, f.size, f.modified, f.kind, f.has_text, f.missing, "
                             "(SELECT count(*) FROM material_questions WHERE file_id = f.id)";
QJsonObject describe(sqlite3 *db, const Query &q) {
    const auto id = q.number(0);
    const auto path = q.text(1);
    QJsonArray topics, tags;
    { Query t(db, "SELECT kp_id FROM material_topics WHERE file_id = ? ORDER BY kp_id"); t.bind(id); while (t.next()) topics << t.number(0); }
    { Query t(db, "SELECT tag FROM material_tags WHERE file_id = ? ORDER BY tag"); t.bind(id); while (t.next()) tags << t.text(0); }
    return {{"id", id}, {"path", path}, {"name", leaf(path)}, {"folder", parentOf(path)}, {"size", q.number(2)},
            {"modified", q.number(3)}, {"kind", q.text(4)}, {"hasText", bool(q.number(5))}, {"isMissing", bool(q.number(6))},
            {"questions", q.number(7)}, {"topics", topics}, {"tags", tags}};
}
}

QJsonArray Files::folders() const {
    struct Folder { QStringList children; qint64 files = 0, total = 0; };
    QHash<QString, Folder> dirs;
    dirs.insert({}, {});
    QStringList all;
    for (const auto &entry : walk(directory)) {
        auto &parent = dirs[parentOf(entry.path)];
        if (entry.info.isDir()) { parent.children << entry.path; all << entry.path; }
        else ++parent.files;
    }
    for (auto &dir : dirs) {
        dir.total = dir.files;
        std::sort(dir.children.begin(), dir.children.end(), [](const auto &a, const auto &b) { return nameLess(leaf(a), leaf(b)); });
    }
    for (auto it = all.crbegin(); it != all.crend(); ++it) dirs[parentOf(*it)].total += dirs.value(*it).total;
    QJsonArray out;
    QList<std::pair<QString, int>> more{{{}, 0}};
    while (!more.isEmpty()) {
        const auto [path, depth] = more.takeLast();
        const auto &dir = std::as_const(dirs)[path];
        out << QJsonObject{{"path", path}, {"name", path.isEmpty() ? QString("资料") : leaf(path)}, {"depth", depth},
                           {"files", dir.files}, {"total", dir.total}};
        for (auto it = dir.children.crbegin(); it != dir.children.crend(); ++it) more << std::pair{*it, depth + 1};
    }
    return out;
}

QJsonArray Files::list(const QJsonObject &filter) const {
    const auto rawFolder = filter["folder"].toString();
    const auto onDisk = place(rawFolder);
    const auto canonical = QFileInfo(onDisk).canonicalFilePath();
    const auto folder = canonical.isEmpty() ? relative(rawFolder) : nfc(QDir(directory).relativeFilePath(canonical));
    const bool deep = filter["deep"].toBool(true);
    const auto tag = nfc(filter["tag"].toString().trimmed()), kind = filter["kind"].toString();
    const auto topic = filter["topic"].toInteger();
    const auto words = searchQuery(nfc(filter["query"].toString()));
    QString sql = QString("SELECT ") + fileColumns + " FROM material_files f WHERE f.missing = 0";
    if (!words.isEmpty()) sql += " AND f.id IN (SELECT rowid FROM material_fts WHERE material_fts MATCH ?)";
    if (topic) sql += " AND EXISTS (SELECT 1 FROM material_topics WHERE file_id = f.id AND kp_id IN ("
                      "WITH RECURSIVE sub(id) AS (SELECT ? UNION ALL SELECT k.id FROM knowledge_points k JOIN sub ON k.parent_id = sub.id) SELECT id FROM sub))";
    if (!tag.isEmpty()) sql += " AND EXISTS (SELECT 1 FROM material_tags WHERE file_id = f.id AND tag = ?)";
    if (!kind.isEmpty()) sql += " AND f.kind = ?";
    if (filter["unclassified"].toBool()) sql += " AND NOT EXISTS (SELECT 1 FROM material_topics WHERE file_id = f.id)";
    auto db = bank.db;
    Query q(db, sql);
    if (!words.isEmpty()) q.bind(words);
    if (topic) q.bind(topic);
    if (!tag.isEmpty()) q.bind(tag);
    if (!kind.isEmpty()) q.bind(kind);
    QList<QJsonObject> rows;
    while (q.next()) {
        const auto path = parentOf(q.text(1));
        if (folder != "." && path != folder && (!deep || !below(path, folder))) continue;
        if (folder == "." && !deep && !path.isEmpty()) continue;
        auto row = describe(db, q);
        row.remove("isMissing");
        rows << row;
    }
    const auto sort = filter["sort"].toString();
    std::sort(rows.begin(), rows.end(), [&](const auto &a, const auto &b) {
        if (sort == "modified" || sort == "size") {
            const auto x = a[sort].toInteger(), y = b[sort].toInteger();
            if (x != y) return x > y;
        } else if (sort == "kind" && a["kind"] != b["kind"]) return a["kind"].toString() < b["kind"].toString();
        const auto x = a["name"].toString(), y = b["name"].toString();
        return x != y ? nameLess(x, y) : a["path"].toString() < b["path"].toString();
    });
    QJsonArray out;
    for (const auto &row : std::as_const(rows)) out << row;
    return out;
}
QJsonObject Files::file(qint64 id) const {
    Query q(bank.db, QString("SELECT ") + fileColumns + " FROM material_files f WHERE id = ?");
    if (!q.bind(id).next()) fail(QString("找不到编号为 %1 的资料").arg(id));
    return describe(bank.db, q);
}
QJsonObject Files::topicCounts() const {
    Query q(bank.db, "WITH RECURSIVE up(file_id, kp_id) AS ("
                     "SELECT l.file_id, l.kp_id FROM material_topics l JOIN material_files f ON f.id = l.file_id WHERE f.missing = 0 "
                     "UNION SELECT up.file_id, k.parent_id FROM up JOIN knowledge_points k ON k.id = up.kp_id WHERE k.parent_id IS NOT NULL"
                     ") SELECT k.id, count(up.file_id) FROM knowledge_points k LEFT JOIN up ON up.kp_id = k.id GROUP BY k.id");
    QJsonObject out;
    while (q.next()) out[QString::number(q.number(0))] = q.number(1);
    return out;
}

void Files::setTopic(const Ids &files, qint64 topic, bool isOn) {
    bank.checkTopic(topic);
    Transaction step(bank.db);
    bool changed = false;
    for (auto id : files) {
        savedFile(bank.db, id);
        changed |= Query(bank.db, isOn ? "INSERT OR IGNORE INTO material_topics VALUES (?, ?)" : "DELETE FROM material_topics WHERE file_id = ? AND kp_id = ?")
            .bind(id).bind(topic).run() != 0;
    }
    step.commit();
    if (changed) bank.touch();
}
void Files::setTag(const Ids &files, const QString &tag, bool isOn) {
    const auto name = nfc(tag.trimmed());
    if (name.isEmpty()) fail("标签要有名字");
    Transaction step(bank.db);
    bool changed = false;
    for (auto id : files) {
        savedFile(bank.db, id);
        changed |= Query(bank.db, isOn ? "INSERT OR IGNORE INTO material_tags VALUES (?, ?)" : "DELETE FROM material_tags WHERE file_id = ? AND tag = ?")
            .bind(id).bind(name).run() != 0;
    }
    step.commit();
    if (changed) bank.touch();
}
/// 文件名和章节名有多像：看最长的一段相同的字，从章节名开头起的更像。少于四个字的不算，“函数的”到处都有
static int likeness(const QString &name, const QString &topic) {
    if (name.contains(topic)) return int(qMin<qsizetype>(topic.size(), 99)) * 10 + 9;
    int best = 0;
    for (qsizetype from = 0; from < topic.size(); ++from) {
        qsizetype n = 0;
        while (from + n < topic.size() && name.contains(QStringView(topic).mid(from, n + 1))) ++n;
        if (n >= 4) best = std::max(best, int(n * 10 - std::min<qsizetype>(topic.size() - n, 9) + (from ? 0 : 5)));
    }
    return best;
}
Files::Ids Files::guess(qint64 id) const {
    const auto name = nfc(QFileInfo(savedFile(bank.db, id).path).completeBaseName()).toCaseFolded();
    Query q(bank.db, "SELECT k.id, k.name, (SELECT count(*) FROM material_questions f JOIN question_knowledge_points l "
                     "ON l.question_id = f.question_id WHERE f.file_id = ? AND l.kp_id = k.id) FROM knowledge_points k");
    q.bind(id);
    QList<std::pair<qint64, qint64>> scores;
    while (q.next()) {
        const auto topic = nfc(q.text(1)).toCaseFolded();
        const auto score = q.number(2) * 1000 + likeness(name, topic);
        if (score) scores << std::pair{-score, q.number(0)};
    }
    std::sort(scores.begin(), scores.end());
    Ids out;
    for (const auto &[score, topic] : scores) { out << topic; if (out.size() == 3) break; }
    return out;
}
void Files::setText(qint64 id, const QString &text) {
    const auto old = savedFile(bank.db, id);
    const QFileInfo onDisk(place(old.path));
    if (old.missing || !onDisk.isFile() || old.size != onDisk.size() || old.time != modified(onDisk))
        fail("资料已变动，请扫描后再提取文字");
    Transaction step(bank.db);
    Query(bank.db, "UPDATE material_fts SET body = ? WHERE rowid = ?").bind(fileWords(text)).bind(id).run();
    Query(bank.db, "UPDATE material_files SET has_text = 1 WHERE id = ?").bind(id).run();
    step.commit();
    bank.touch();
}
Files::Ids Files::needText(int limit) const {
    if (limit <= 0) return {};
    Query q(bank.db, "SELECT id FROM material_files WHERE missing = 0 AND has_text = 0 ORDER BY id LIMIT ?");
    q.bind(limit);
    Ids out;
    while (q.next()) out << q.number(0);
    return out;
}
void Files::link(qint64 id, const Bank::Ids &questions) {
    link(id, questions, true);
}
void Files::link(qint64 id, const Bank::Ids &questions, bool notify) {
    savedFile(bank.db, id);
    Transaction step(bank.db);
    bool changed = false;
    for (auto question : questions) {
        Query q(bank.db, "SELECT 1 FROM questions WHERE id = ?");
        if (!q.bind(question).next()) fail(QString("找不到编号为 %1 的题目").arg(question));
        changed |= Query(bank.db, "INSERT OR IGNORE INTO material_questions VALUES (?, ?)").bind(id).bind(question).run() != 0;
    }
    step.commit();
    if (changed && notify) bank.touch();
}
Bank::Ids Files::questionsFrom(qint64 id) const {
    savedFile(bank.db, id);
    Query q(bank.db, "SELECT question_id FROM material_questions WHERE file_id = ? ORDER BY question_id");
    q.bind(id);
    Bank::Ids out;
    while (q.next()) out << q.number(0);
    return out;
}
QJsonArray Files::sourcesOf(qint64 question) const {
    Query q(bank.db, "SELECT f.id, f.path, f.missing FROM material_questions l JOIN material_files f ON f.id = l.file_id WHERE l.question_id = ? ORDER BY f.id");
    q.bind(question);
    QJsonArray out;
    while (q.next()) out << QJsonObject{{"id", q.number(0)}, {"path", q.text(1)}, {"isMissing", bool(q.number(2))}};
    return out;
}
