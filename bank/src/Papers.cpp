#include "Bank.h"
#include <QJsonDocument>
#include <QSet>
#include <sqlite3.h>

static const char *now = "strftime('%Y-%m-%dT%H:%M:%SZ', 'now')";
static QJsonValue orNull(const Query &q, int c) { return q.isNull(c) ? QJsonValue() : QJsonValue(q.text(c)); }
static QString packed(const QJsonValue &v) { return QString::fromUtf8(QJsonDocument(v.toObject()).toJson(QJsonDocument::Compact)); }

/// 写了 total 就是它，否则把各小问、各空加起来
double Bank::total(const QJsonObject &score) {
    if (score["total"].isDouble()) return score["total"].toDouble();
    double sum = 0;
    for (auto key : {"parts", "blanks"}) for (const QJsonValue x : score[key].toArray()) sum += x.toDouble();
    return sum;
}
static void checkScore(const QJsonValue &score, int n) {
    if (!score.isObject() && !score.isUndefined() && !score.isNull()) fail(QString("第 %1 题的分值格式不对").arg(n));
    if (const auto t = score["total"]; !t.isUndefined() && !(t.isDouble() && t.toDouble() >= 0 && t.toDouble() <= 1000)) fail(QString("第 %1 题的分值应该是 0 到 1000 之间的数").arg(n));
    for (auto key : {"parts", "blanks"}) {
        const auto list = score[key];
        if (list.isUndefined()) continue;
        if (!list.isArray()) fail(QString("第 %1 题的分值格式不对").arg(n));
        for (const QJsonValue x : list.toArray()) if (!x.isDouble() || x.toDouble() < 0) fail(QString("第 %1 题的分值格式不对").arg(n));
    }
}

QJsonArray Bank::papers() const {
    QHash<qint64, std::pair<int, double>> sums;
    { Query q(db, "SELECT paper_id, score FROM paper_items"); while (q.next()) { auto &s = sums[q.number(0)]; ++s.first; s.second += total(QJsonDocument::fromJson(q.bytes(1)).object()); } }
    Query q(db, "SELECT id, uuid, title, kind, grade, held_on, template_id, created_at, ifnull(updated_at, created_at) AS changed FROM papers ORDER BY changed DESC, id DESC");
    QJsonArray out;
    while (q.next()) {
        const auto s = sums[q.number(0)];
        out << QJsonObject{{"id", q.number(0)}, {"uuid", q.text(1)}, {"title", q.text(2)}, {"kind", q.text(3)}, {"grade", orNull(q, 4)}, {"held_on", orNull(q, 5)}, {"template_id", orNull(q, 6)},
                           {"created_at", q.text(7)}, {"updated_at", q.text(8)}, {"question_count", s.first}, {"total_score", s.second}};
    }
    return out;
}

QJsonObject Bank::paper(qint64 id) const {
    Query q(db, "SELECT uuid, title, kind, grade, held_on, template_id, overrides, created_at, ifnull(updated_at, created_at) FROM papers WHERE id = ?");
    if (!q.bind(id).next()) fail(QString("找不到编号为 %1 的试卷").arg(id));
    QJsonArray sections;
    Query s(db, R"(SELECT id, title, note FROM paper_sections WHERE paper_id = ? ORDER BY "order", id)");
    s.bind(id);
    while (s.next()) {
        QJsonArray items;
        Query i(db, R"(SELECT question_id, score, figure_overrides FROM paper_items WHERE section_id = ? ORDER BY "order")");
        i.bind(s.number(0));
        while (i.next()) items << QJsonObject{{"question_id", i.number(0)}, {"score", QJsonDocument::fromJson(i.bytes(1)).object()}, {"figure_overrides", i.isNull(2) ? QJsonValue() : QJsonValue(QJsonDocument::fromJson(i.bytes(2)).object())}};
        sections << QJsonObject{{"id", s.number(0)}, {"title", s.text(1)}, {"note", orNull(s, 2)}, {"items", items}};
    }
    return {{"id", id}, {"uuid", q.text(0)}, {"title", q.text(1)}, {"kind", q.text(2)}, {"grade", orNull(q, 3)}, {"held_on", orNull(q, 4)}, {"template_id", orNull(q, 5)},
            {"overrides", QJsonDocument::fromJson(q.bytes(6)).object()}, {"sections", sections}, {"created_at", q.text(7)}, {"updated_at", q.text(8)}};
}

QJsonObject Bank::savePaper(QJsonObject p) {
    const auto title = p["title"].toString().trimmed();
    if (title.isEmpty()) fail("试卷要有标题");
    if (const auto o = p["overrides"]; !o.isUndefined() && !o.isNull() && !o.isObject()) fail("试卷的设置格式不对");
    const auto kind = p["kind"].toString("made");
    if (kind != "made" && kind != "collected") fail("不认识的试卷种类“" + kind + "”");
    QSet<qint64> seen;
    int n = 0;
    for (const QJsonValue section : p["sections"].toArray()) {
        if (section["title"].toString().trimmed().isEmpty()) fail("大题要有标题，如“单项选择题”");
        for (const QJsonValue item : section["items"].toArray()) {
            const auto id = item["question_id"].toInteger();
            ++n;
            if (seen.contains(id)) fail(QString("第 %1 题和前面的题重复了").arg(n));
            seen << id;
            checkScore(item["score"], n);
            Query q(db, "SELECT 1 FROM questions WHERE id = ?");
            if (!q.bind(id).next()) fail(QString("找不到编号为 %1 的题目").arg(id));
        }
    }
    Transaction step(db);
    qint64 id = p["id"].toInteger();
    auto fill = [&](Query &q) { q.bind(title).orNull(p["template_id"].toString()).bind(packed(p["overrides"])).bind(kind).orNull(p["grade"].toString().trimmed()).orNull(p["held_on"].toString().trimmed()); };
    if (id) {
        Query q(db, QString("UPDATE papers SET title = ?, template_id = ?, overrides = ?, kind = ?, grade = ?, held_on = ?, updated_at = %1 WHERE id = ?").arg(now));
        fill(q);
        if (!q.bind(id).run()) fail(QString("找不到编号为 %1 的试卷").arg(id));
        Query(db, "DELETE FROM paper_sections WHERE paper_id = ?").bind(id).run();
    } else {
        Query q(db, QString("INSERT INTO papers (title, template_id, overrides, kind, grade, held_on, uuid, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, %1)").arg(now));
        fill(q);
        const auto uuid = p["uuid"].toString();
        q.bind(uuid.isEmpty() ? newUuid() : uuid).run();
        id = sqlite3_last_insert_rowid(db);
    }
    int at = 0;
    for (const QJsonValue section : p["sections"].toArray()) {
        Query(db, R"(INSERT INTO paper_sections (paper_id, title, note, "order") VALUES (?, ?, ?, ?))").bind(id).bind(section["title"].toString().trimmed()).orNull(section["note"].toString().trimmed()).bind(at++).run();
        const auto made = sqlite3_last_insert_rowid(db);
        int row = 0;
        for (const QJsonValue item : section["items"].toArray()) {
            Query q(db, R"(INSERT INTO paper_items (paper_id, section_id, question_id, "order", score, figure_overrides) VALUES (?, ?, ?, ?, ?, ?))");
            q.bind(id).bind(made).bind(item["question_id"].toInteger()).bind(row++).bind(packed(item["score"]));
            item["figure_overrides"].isObject() ? q.bind(packed(item["figure_overrides"])) : q.null();
            q.run();
        }
    }
    step.commit();
    touch();
    return paper(id);
}
void Bank::removePaper(qint64 id) { if (!Query(db, "DELETE FROM papers WHERE id = ?").bind(id).run()) fail(QString("找不到编号为 %1 的试卷").arg(id)); touch(); }

QJsonArray Bank::papersWith(qint64 question) const {
    // 题号跨大题连续
    Query q(db, R"(SELECT p.id, p.title, p.kind, p.held_on, p.created_at,
                     (SELECT count(*) + 1 FROM paper_items j JOIN paper_sections t ON t.id = j.section_id WHERE j.paper_id = p.id AND (t."order", t.id, j."order") < (s."order", s.id, i."order"))
                   FROM paper_items i JOIN paper_sections s ON s.id = i.section_id JOIN papers p ON p.id = i.paper_id WHERE i.question_id = ? ORDER BY p.kind, ifnull(p.held_on, p.created_at) DESC, p.id DESC)");
    q.bind(question);
    QJsonArray out;
    while (q.next()) out << QJsonObject{{"id", q.number(0)}, {"title", q.text(1)}, {"kind", q.text(2)}, {"held_on", orNull(q, 3)}, {"created_at", q.text(4)}, {"number", q.number(5)}};
    return out;
}

// ---- 组卷 ----

/// 加进同题型的那个大题，没有就照题型的次序插一个。分值跟着同一大题里的，没有就用题型的满分
QJsonObject Bank::addToPaper(qint64 paper, const Ids &ids) { return savePaper(grouped(this->paper(paper), ids)); }
QJsonObject Bank::grouped(QJsonObject p, const Ids &ids) const {
    auto sections = p["sections"].toArray();
    QStringList order;
    for (const QJsonValue t : types()) order << t["id"].toString();
    QSet<qint64> has;
    QStringList kinds;
    for (const QJsonValue s : sections) {
        const auto items = s["items"].toArray();
        for (const QJsonValue i : items) has << i["question_id"].toInteger();
        kinds << (items.isEmpty() ? QString() : question(items.at(0)["question_id"].toInteger())["type_id"].toString());
    }
    for (auto id : ids) {
        if (has.contains(id)) continue;
        has << id;
        const auto kind = question(id)["type_id"].toString();
        const auto type = this->type(kind);
        auto title = type["layout"]["section_title"].toString();
        if (title.isEmpty()) title = type["name"].toString();
        // 老师自己先建好的空大题，名字对得上就用它
        qsizetype at = kinds.indexOf(kind);
        for (qsizetype i = 0; at < 0 && i < sections.size(); ++i) if (kinds[i].isEmpty() && sections.at(i)["title"].toString() == title) at = i;
        if (at < 0) {
            for (at = 0; at < kinds.size() && (kinds[at].isEmpty() || order.indexOf(kinds[at]) < order.indexOf(kind)); ++at) {}
            sections.insert(at, QJsonObject{{"title", title}, {"items", QJsonArray()}});
            kinds.insert(at, kind);
        }
        kinds[at] = kind;
        auto s = sections[at].toObject();
        auto items = s["items"].toArray();
        const auto full = type["scoring"]["full"].toDouble();
        QJsonObject score;
        if (!items.isEmpty() && total(items.last()["score"].toObject()) > 0) score["total"] = total(items.last()["score"].toObject()); else if (full > 0) score["total"] = full;
        items << QJsonObject{{"question_id", id}, {"score", score}};
        s["items"] = items;
        sections[at] = s;
    }
    p["sections"] = sections;
    return p;
}

Bank::Ids Bank::substitutes(qint64 question, const Ids &except, int limit) const {
    const auto q = this->question(question);
    const auto topics = q["knowledge_points"].toArray();
    Ids found;
    for (const QJsonValue t : topics) for (auto id : list({{"knowledge_point", t}, {"type_id", q["type_id"]}})) if (id != question && !except.contains(id) && !found.contains(id)) found << id;
    QHash<qint64, std::pair<bool, int>> rank;
    for (auto id : found) rank[id] = {!papersWith(id).isEmpty(), std::abs(this->question(id)["difficulty"].toInt(3) - q["difficulty"].toInt(3))};
    std::stable_sort(found.begin(), found.end(), [&](qint64 a, qint64 b) { return rank[a] < rank[b]; });
    return found.mid(0, limit);
}
