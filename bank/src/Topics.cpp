#include "Bank.h"
#include <sqlite3.h>

static const QString below = "WITH RECURSIVE sub(id) AS (SELECT ? UNION ALL SELECT k.id FROM knowledge_points k JOIN sub ON k.parent_id = sub.id) SELECT id FROM sub";

static QString cleaned(const QString &name) {
    const auto n = name.simplified();
    if (n.isEmpty()) fail("章节名称不能为空");
    if (n.size() > 60) fail("章节名称太长了（最多 60 个字）");
    return n;
}
static void free(sqlite3 *db, const QString &subject, qint64 parent, const QString &name, qint64 except) {
    Query q(db, "SELECT 1 FROM knowledge_points WHERE subject = ? AND ifnull(parent_id, 0) = ? AND name = ? AND id != ?");
    if (q.bind(subject).bind(parent).bind(name).bind(except).next()) fail("这一层已经有“" + name + "”了");
}

QString Bank::topicSubject(qint64 id) const {
    Query q(db, "SELECT subject FROM knowledge_points WHERE id = ?");
    if (!q.bind(id).next()) fail(QString("找不到编号为 %1 的章节").arg(id));
    return q.text(0);
}
void Bank::checkTopic(qint64 id) const { topicSubject(id); }

QJsonArray Bank::topics(const QString &subject) const {
    Query q(db, R"(SELECT k.id, k.parent_id, k.subject, k.name, k."order", k.grade, k.uuid,
                          (SELECT count(*) FROM question_knowledge_points l JOIN questions q ON q.id = l.question_id WHERE l.kp_id = k.id AND q.deleted_at IS NULL)
                   FROM knowledge_points k WHERE ? = '' OR k.subject = ? ORDER BY k.subject, k.parent_id IS NOT NULL, k."order", k.id)");
    q.bind(subject).bind(subject);
    QJsonArray out;
    while (q.next()) out << QJsonObject{{"id", q.number(0)}, {"parent_id", q.isNull(1) ? QJsonValue() : QJsonValue(q.number(1))}, {"subject", q.text(2)}, {"name", q.text(3)}, {"order", q.number(4)},
                                       {"grade", q.isNull(5) ? QJsonValue() : QJsonValue(q.text(5))}, {"uuid", q.text(6)}, {"count", q.number(7)}};
    return out;
}

qint64 Bank::addTopic(const QString &subject, qint64 parent, const QString &name) {
    const auto n = cleaned(name), s = subject.trimmed();
    if (s.isEmpty()) fail("要选学科");
    if (parent && topicSubject(parent) != s) fail("上级章节属于别的学科");
    free(db, s, parent, n, 0);
    Query q(db, R"(INSERT INTO knowledge_points (uuid, parent_id, subject, name, "order") VALUES (?, ?, ?, ?,
                     (SELECT ifnull(max("order"), 0) + 1 FROM knowledge_points WHERE subject = ? AND ifnull(parent_id, 0) = ?)))");
    q.bind(newUuid());
    parent ? q.bind(parent) : q.null();
    q.bind(s).bind(n).bind(s).bind(parent).run();
    touch();
    return sqlite3_last_insert_rowid(db);
}
void Bank::renameTopic(qint64 id, const QString &name) {
    const auto n = cleaned(name), subject = topicSubject(id);
    Query at(db, "SELECT ifnull(parent_id, 0) FROM knowledge_points WHERE id = ?");
    at.bind(id).next();
    free(db, subject, at.number(0), n, id);
    Query(db, "UPDATE knowledge_points SET name = ? WHERE id = ?").bind(n).bind(id).run();
    touch();
}
void Bank::setTopicGrade(qint64 id, const QString &grade) { checkTopic(id); Query(db, "UPDATE knowledge_points SET grade = ? WHERE id = ?").orNull(grade.trimmed()).bind(id).run(); touch(); }

void Bank::moveTopic(qint64 id, qint64 parent, int index) {
    const auto subject = topicSubject(id);
    if (parent) {
        if (topicSubject(parent) != subject) fail("不能移到别的学科下面");
        Query inside(db, "SELECT ? IN (" + below + ")");
        inside.bind(parent).bind(id).next();
        if (inside.number(0)) fail("不能移到它自己或它的下级里面");
    }
    Query named(db, "SELECT name FROM knowledge_points WHERE id = ?");
    named.bind(id).next();
    free(db, subject, parent, named.text(0), id);
    Transaction step(db);
    Ids order;
    { Query q(db, R"(SELECT id FROM knowledge_points WHERE subject = ? AND ifnull(parent_id, 0) = ? AND id != ? ORDER BY "order", id)"); q.bind(subject).bind(parent).bind(id); while (q.next()) order << q.number(0); }
    order.insert(std::clamp<qsizetype>(index, 0, order.size()), id);
    { Query q(db, "UPDATE knowledge_points SET parent_id = ? WHERE id = ?"); parent ? q.bind(parent) : q.null(); q.bind(id).run(); }
    for (qsizetype i = 0; i < order.size(); ++i) Query(db, R"(UPDATE knowledge_points SET "order" = ? WHERE id = ?)").bind(i + 1).bind(order[i]).run();
    step.commit();
    touch();
}
QJsonObject Bank::topicUsage(qint64 id) const {
    checkTopic(id);
    Query a(db, "SELECT count(*) - 1 FROM (" + below + ")"), b(db, "SELECT count(DISTINCT question_id) FROM question_knowledge_points WHERE kp_id IN (" + below + ")");
    a.bind(id).next();
    b.bind(id).next();
    return {{"topics", a.number(0)}, {"questions", b.number(0)}};
}
void Bank::removeTopic(qint64 id) { checkTopic(id); Query(db, "DELETE FROM knowledge_points WHERE id = ?").bind(id).run(); touch(); }

qint64 Bank::topicAt(const QString &subject, const QStringList &path) {
    if (path.isEmpty()) fail("章节路径不能为空");
    Transaction step(db);
    qint64 at = 0;
    for (const auto &name : path) {
        Query q(db, "SELECT id FROM knowledge_points WHERE subject = ? AND ifnull(parent_id, 0) = ? AND name = ?");
        at = q.bind(subject.trimmed()).bind(at).bind(cleaned(name)).next() ? q.number(0) : addTopic(subject, at, name);
    }
    step.commit();
    return at;
}
/// 目录文件：{subject, title, topics: [{name, grade, topics: […]}]}，最里层可以只写名字
void Bank::addOutline(const QJsonObject &outline) {
    const auto subject = outline["subject"].toString();
    Transaction step(db);
    std::function<void(const QJsonArray &, const QStringList &)> add = [&](const QJsonArray &list, const QStringList &path) {
        for (const QJsonValue v : list) {
            const auto here = path + QStringList(v.isString() ? v.toString() : v["name"].toString());
            const auto id = topicAt(subject, here);
            if (const auto grade = v["grade"].toString(); !grade.isEmpty()) setTopicGrade(id, grade);
            add(v["topics"].toArray(), here);
        }
    };
    add(outline["topics"].toArray(), {});
    step.commit();
    touch();
}
