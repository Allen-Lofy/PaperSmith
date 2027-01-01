#include "Bank.h"
#include "Text.h"
#include <QJsonDocument>
#include <QSet>
#include <algorithm>
#include <sqlite3.h>

static const char *now = "strftime('%Y-%m-%dT%H:%M:%SZ', 'now')";
/// 某个章节和它所有的下级
static const QString below = "WITH RECURSIVE sub(id) AS (SELECT ? UNION ALL SELECT k.id FROM knowledge_points k JOIN sub ON k.parent_id = sub.id) SELECT id FROM sub";
/// 题目自己没填年级时，跟着章节，再跟着试卷
static const QString effectiveGrade = R"(coalesce(nullif(q.grade, ''),
    (WITH RECURSIVE up(id, parent_id, grade, depth) AS (
        SELECT k.id, k.parent_id, k.grade, 0 FROM knowledge_points k JOIN question_knowledge_points l ON l.kp_id = k.id WHERE l.question_id = q.id
        UNION ALL SELECT k.id, k.parent_id, k.grade, depth + 1 FROM knowledge_points k JOIN up ON k.id = up.parent_id WHERE up.grade IS NULL)
     SELECT grade FROM up WHERE grade IS NOT NULL ORDER BY depth LIMIT 1),
    (SELECT p.grade FROM papers p JOIN paper_items i ON i.paper_id = p.id WHERE i.question_id = q.id AND p.grade IS NOT NULL ORDER BY p.kind, p.id LIMIT 1)))";

static QByteArray packed(const QJsonObject &o) { return QJsonDocument(o).toJson(QJsonDocument::Compact); }
static QJsonValue orNull(const Query &q, int c) { return q.isNull(c) ? QJsonValue() : QJsonValue(q.text(c)); }
static QString places(qsizetype n) { return QStringList(n, "?").join(","); }

QJsonObject Bank::normalized(QJsonObject q) const {
    for (auto key : {"subject", "grade", "source_region", "source_exam", "source_number"}) q[key] = q[key].isDouble() ? QString::number(q[key].toInteger()) : q[key].toString().trimmed();
    if (q["subject"].toString().isEmpty()) fail("要选学科");
    const auto type = this->type(q["type_id"].toString());
    if (const auto d = q["difficulty"]; !d.isNull() && !d.isUndefined() && !(d.isDouble() && d.toInteger(-1) >= 1 && d.toInteger(-1) <= 5)) fail("难度应该是 1 到 5");
    if (q["origin"].toString().isEmpty()) q["origin"] = "manual";
    if (!QStringList{"manual", "recognized", "imported", "ai"}.contains(q["origin"].toString())) fail("不认识的来源方式“" + q["origin"].toString() + "”");
    if (const auto f = q["fields"]; !f.isNull() && !f.isUndefined() && !f.isObject()) fail("自定义字段应该是一个对象");
    if (!q["body"].isObject()) fail("题目内容应该是一个对象");
    auto body = q["body"].toObject();
    checkBody(type, body);
    for (const auto &key : pictureKeys(body)) if (picture(key).isEmpty()) fail("题目引用的配图 " + key.left(12) + "… 不在题库里");
    fillFigures(body);
    q["body"] = body;
    QStringList tags;
    for (const QJsonValue t : q["tags"].toArray()) if (const auto s = t.toString().trimmed(); !s.isEmpty() && !tags.contains(s)) tags << s;
    q["tags"] = QJsonArray::fromStringList(tags);
    QSet<qint64> topics;
    for (const QJsonValue t : q["knowledge_points"].toArray()) { checkTopic(t.toInteger()); topics << t.toInteger(); }
    auto sorted = topics.values();
    std::sort(sorted.begin(), sorted.end());
    QJsonArray list;
    for (auto t : sorted) list << t;
    q["knowledge_points"] = list;
    return q;
}

void Bank::index(qint64 id, const QJsonObject &body) {
    Query(db, "DELETE FROM questions_fts WHERE rowid = ?").bind(id).run();
    Query(db, "INSERT INTO questions_fts (rowid, text) VALUES (?, ?)").bind(id).bind(searchText(body)).run();
    const auto print = fingerprint(body);
    Query(db, "INSERT OR REPLACE INTO prints (question_id, exact, shape, sketch) VALUES (?, ?, ?, ?)").bind(id).bind(print.exact).bind(print.shape).bind(print.sketch).run();
}

static qint64 tagId(sqlite3 *db, const QString &name) {
    Query(db, "INSERT OR IGNORE INTO tags (name, uuid) VALUES (?, ?)").bind(name).bind(newUuid()).run();
    Query q(db, "SELECT id FROM tags WHERE name = ?");
    q.bind(name).next();
    return q.number(0);
}

QJsonObject Bank::save(QJsonObject given) { return question(store(std::move(given))); }
qint64 Bank::store(QJsonObject given, bool notify) {
    const auto q = normalized(std::move(given));
    qint64 id = q["id"].toInteger();
    Transaction step(db);
    auto fill = [&](Query &s) {
        s.bind(q["subject"].toString()).orNull(q["grade"].toString()).bind(q["type_id"].toString());
        q["difficulty"].isDouble() ? s.bind(q["difficulty"].toInteger()) : s.null();
        s.bind(QString::fromUtf8(packed(q["body"].toObject()))).bind(QString::fromUtf8(packed(q["fields"].toObject())));
        q["source_year"].isDouble() ? s.bind(q["source_year"].toInteger()) : s.null();
        s.orNull(q["source_region"].toString()).orNull(q["source_exam"].toString()).orNull(q["source_number"].toString()).bind(q["origin"].toString());
    };
    if (id) {
        Query s(db, QString("UPDATE questions SET subject = ?, grade = ?, type_id = ?, difficulty = ?, body = ?, fields = ?, source_year = ?, source_region = ?, source_exam = ?, source_number = ?, origin = ?, "
                            "revision = revision + 1, updated_at = %1 WHERE id = ?").arg(now));
        fill(s);
        if (!s.bind(id).run()) fail(QString("找不到编号为 %1 的题目").arg(id));
    } else {
        Query s(db, "INSERT INTO questions (subject, grade, type_id, difficulty, body, fields, source_year, source_region, source_exam, source_number, origin, uuid, variant_of) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
        fill(s);
        const auto uuid = q["uuid"].toString();
        s.bind(uuid.isEmpty() ? newUuid() : uuid).orNull(q["variant_of"].toString()).run();
        id = sqlite3_last_insert_rowid(db);
    }
    index(id, q["body"].toObject());
    Query(db, "DELETE FROM question_tags WHERE question_id = ?").bind(id).run();
    for (const QJsonValue t : q["tags"].toArray()) Query(db, "INSERT INTO question_tags (question_id, tag_id) VALUES (?, ?)").bind(id).bind(tagId(db, t.toString())).run();
    Query(db, "DELETE FROM question_knowledge_points WHERE question_id = ?").bind(id).run();
    for (const QJsonValue t : q["knowledge_points"].toArray()) Query(db, "INSERT INTO question_knowledge_points (question_id, kp_id) VALUES (?, ?)").bind(id).bind(t.toInteger()).run();
    step.commit();
    if (notify) touch();
    return id;
}

Bank::Ids Bank::saveAll(const QList<QJsonObject> &questions) {
    Ids out;
    Transaction step(db);
    for (qsizetype i = 0; i < questions.size(); ++i) {
        try { out << store(questions[i]); } catch (const BankError &e) { fail(QString("第 %1 道：%2").arg(i + 1).arg(e.text)); }
    }
    step.commit();
    return out;
}

QJsonObject Bank::question(qint64 id) const {
    Query s(db, "SELECT uuid, revision, subject, grade, type_id, difficulty, body, fields, source_year, source_region, source_exam, source_number, origin, created_at, updated_at, deleted_at, variant_of, " + effectiveGrade + " FROM questions q WHERE id = ?");
    if (!s.bind(id).next()) fail(QString("找不到编号为 %1 的题目").arg(id));
    QJsonObject o{{"id", id}, {"uuid", s.text(0)}, {"revision", s.number(1)}, {"subject", s.text(2)}, {"grade", orNull(s, 3)}, {"type_id", s.text(4)},
                  {"difficulty", s.isNull(5) ? QJsonValue() : QJsonValue(s.number(5))}, {"body", QJsonDocument::fromJson(s.bytes(6)).object()}, {"fields", QJsonDocument::fromJson(s.bytes(7)).object()},
                  {"source_year", s.isNull(8) ? QJsonValue() : QJsonValue(s.number(8))}, {"source_region", orNull(s, 9)}, {"source_exam", orNull(s, 10)}, {"source_number", orNull(s, 11)}, {"origin", s.text(12)},
                  {"created_at", s.text(13)}, {"updated_at", s.text(14)}, {"deleted_at", orNull(s, 15)}, {"variant_of", orNull(s, 16)}, {"effective_grade", orNull(s, 17)}};
    QJsonArray tags, topics;
    { Query t(db, "SELECT t.name FROM question_tags l JOIN tags t ON t.id = l.tag_id WHERE l.question_id = ? ORDER BY t.name"); t.bind(id); while (t.next()) tags << t.text(0); }
    { Query t(db, "SELECT kp_id FROM question_knowledge_points WHERE question_id = ? ORDER BY kp_id"); t.bind(id); while (t.next()) topics << t.number(0); }
    o["tags"] = tags;
    o["knowledge_points"] = topics;
    return o;
}

Bank::Ids Bank::list(const QJsonObject &f) const {
    QStringList need;
    QList<QJsonValue> given;
    auto add = [&](const QString &sql, const QJsonValue &value) { need << sql; given << value; };
    auto has = [&](const char *key) { return !f[key].toString().isEmpty(); };
    const auto paper = f["paper"].toInteger();
    if (!paper) need << (f["deleted"].toBool() ? "q.deleted_at IS NOT NULL" : "q.deleted_at IS NULL");
    if (paper) add("i.paper_id = ?", paper);
    if (const auto text = searchQuery(f["query"].toString()); !text.isEmpty()) add("q.id IN (SELECT rowid FROM questions_fts WHERE questions_fts MATCH ?)", text);
    if (has("subject")) add("q.subject = ?", f["subject"]);
    if (has("type_id")) add("q.type_id = ?", f["type_id"]);
    if (f["difficulty"].toInt()) add("q.difficulty = ?", f["difficulty"]);
    if (has("grade")) add(effectiveGrade + " = ?", f["grade"]);
    if (f["ungraded"].toBool()) need << effectiveGrade + " IS NULL";
    if (has("since")) add("q.created_at >= ?", f["since"]);
    if (has("tag")) add("q.id IN (SELECT l.question_id FROM question_tags l JOIN tags t ON t.id = l.tag_id WHERE t.name = ?)", f["tag"]);
    if (f["knowledge_point"].toInteger()) add("q.id IN (SELECT question_id FROM question_knowledge_points WHERE kp_id IN (" + below + "))", f["knowledge_point"]);
    if (f["unclassified"].toBool()) need << "q.id NOT IN (SELECT question_id FROM question_knowledge_points)";

    const auto sort = f["sort"].toString();
    // 试卷里的按卷面次序
    const QString order = paper && sort.isEmpty() ? "s.\"order\", s.id, i.\"order\"" : sort == "created" ? "q.created_at DESC, q.id DESC" : sort == "difficulty" ? "q.difficulty IS NULL, q.difficulty, q.id" : "q.updated_at DESC, q.id DESC";
    Query s(db, "SELECT q.id FROM questions q" + QString(paper ? " JOIN paper_items i ON i.question_id = q.id JOIN paper_sections s ON s.id = i.section_id" : "") + (need.isEmpty() ? "" : " WHERE " + need.join(" AND ")) + " ORDER BY " + order);
    for (const QJsonValue v : given) v.isDouble() ? s.bind(v.toInteger()) : s.bind(v.toString());
    Ids out;
    while (s.next()) out << s.number(0);
    return out;
}

// ---- 一批题 ----

static int each(sqlite3 *db, const Bank::Ids &ids, const std::function<int(qint64)> &body) {
    Transaction step(db);
    int n = 0;
    for (auto id : ids) n += body(id);
    step.commit();
    return n;
}
void Bank::remove(const Ids &ids) { each(db, ids, [&](qint64 id) { return Query(db, QString("UPDATE questions SET deleted_at = %1 WHERE id = ? AND deleted_at IS NULL").arg(now)).bind(id).run(); }); touch(); }
void Bank::restore(const Ids &ids) { each(db, ids, [&](qint64 id) { return Query(db, "UPDATE questions SET deleted_at = NULL WHERE id = ?").bind(id).run(); }); touch(); }
Bank::Ids Bank::purge(const Ids &ids) {
    Ids kept;
    each(db, ids, [&](qint64 id) {
        if (!papersWith(id).isEmpty()) { kept << id; return 0; }
        Query(db, "DELETE FROM questions_fts WHERE rowid = ?").bind(id).run();
        return Query(db, "DELETE FROM questions WHERE id = ?").bind(id).run();
    });
    touch();
    return kept;
}
void Bank::change(const Ids &ids, const QJsonObject &fields) {
    Transaction step(db);
    for (auto id : ids) {
        auto q = question(id);
        for (auto it = fields.begin(); it != fields.end(); ++it) {
            if (!QStringList{"subject", "grade", "difficulty", "type_id"}.contains(it.key())) fail("不能成批改“" + it.key() + "”");
            q[it.key()] = it.value();
        }
        save(q);
    }
    step.commit();
}
void Bank::setTopic(const Ids &ids, qint64 topic, bool isOn) {
    checkTopic(topic);
    each(db, ids, [&](qint64 id) { return Query(db, isOn ? "INSERT OR IGNORE INTO question_knowledge_points (question_id, kp_id) VALUES (?, ?)" : "DELETE FROM question_knowledge_points WHERE question_id = ? AND kp_id = ?").bind(id).bind(topic).run(); });
    touch();
}
void Bank::setTag(const Ids &ids, const QString &tag, bool isOn) {
    const auto name = tag.trimmed();
    if (name.isEmpty()) fail("标签要有名字");
    Transaction step(db);
    const auto t = tagId(db, name);
    each(db, ids, [&](qint64 id) { return Query(db, isOn ? "INSERT OR IGNORE INTO question_tags (question_id, tag_id) VALUES (?, ?)" : "DELETE FROM question_tags WHERE question_id = ? AND tag_id = ?").bind(id).bind(t).run(); });
    step.commit();
    touch();
}

// ---- 变式 ----

QJsonObject Bank::saveVariant(qint64 id, QJsonObject q, qint64 paper) {
    const auto from = question(id);
    for (auto key : {"id", "uuid", "revision"}) q.remove(key);
    // 变式的变式也记着最早那道，一家子都找得到
    q["variant_of"] = from["variant_of"].toString().isEmpty() ? from["uuid"] : from["variant_of"];
    Transaction step(db);
    const auto made = save(q);
    if (paper && !Query(db, "UPDATE paper_items SET question_id = ? WHERE paper_id = ? AND question_id = ?").bind(made["id"].toInteger()).bind(paper).bind(id).run()) fail("那份卷里没有这道题");
    step.commit();
    touch();
    return made;
}
Bank::Ids Bank::variants(qint64 id) const {
    const auto q = question(id);
    const auto first = q["variant_of"].toString().isEmpty() ? q["uuid"].toString() : q["variant_of"].toString();
    Query s(db, "SELECT id FROM questions WHERE (uuid = ? OR variant_of = ?) AND id != ? AND deleted_at IS NULL ORDER BY variant_of IS NOT NULL, id");
    s.bind(first).bind(first).bind(id);
    Ids out;
    while (s.next()) out << s.number(0);
    return out;
}

QString Bank::rich(qint64 id) const { Query s(db, "SELECT rich FROM questions WHERE id = ? AND rich_revision = revision"); return s.bind(id).next() ? s.text(0) : QString(); }
void Bank::setRich(qint64 id, const QString &rich) { Query(db, "UPDATE questions SET rich = ?, rich_revision = revision WHERE id = ?").orNull(rich).bind(id).run(); touch(); }

QStringList Bank::tags() const {
    QStringList out;
    Query s(db, "SELECT name FROM tags WHERE id IN (SELECT tag_id FROM question_tags) ORDER BY name");
    while (s.next()) out << s.text(0);
    return out;
}
QJsonArray Bank::grades(const QString &subject) const {
    static const QStringList order{"一年级", "二年级", "三年级", "四年级", "五年级", "六年级", "初一", "七年级", "初二", "八年级", "初三", "九年级", "高一", "高二", "高三"};
    QList<std::pair<QString, qint64>> all;
    Query s(db, "SELECT " + effectiveGrade + " AS g, count(*) FROM questions q WHERE q.deleted_at IS NULL AND (? = '' OR q.subject = ?) GROUP BY g");
    s.bind(subject).bind(subject);
    while (s.next()) all << std::pair{s.text(0), s.number(1)};
    // “高一上”排在“高一”里
    auto rank = [&](const QString &g) { if (g.isEmpty()) return order.size() + 1; for (qsizetype i = 0; i < order.size(); ++i) if (g.startsWith(order[i])) return i; return order.size(); };
    std::sort(all.begin(), all.end(), [&](const auto &a, const auto &b) { return std::pair{rank(a.first), a.first} < std::pair{rank(b.first), b.first}; });
    QJsonArray out;
    for (const auto &[g, n] : all) out << QJsonObject{{"grade", g.isEmpty() ? QJsonValue() : QJsonValue(g)}, {"count", n}};
    return out;
}

// ---- 查重 ----

namespace {
// 64 个值分成 14 段；有 51 个值相同时，至少有一整段相同。
template<class Add>
void printKeys(const QString &exact, const QString &shape, const QByteArray &sketch, Add add) {
    add(qHash(exact, 14));
    add(qHash(shape, 15));
    if (sketch.size() != 256) return;
    for (int i = 0, at = 0; i < 14; ++i) {
        const int size = i < 8 ? 20 : 16;
        add(qHash(QByteArrayView(sketch.constData() + at, size), i));
        at += size;
    }
}
}

Bank::SimilarIndex Bank::similarIndex() const {
    SimilarIndex index;
    Query s(db, "SELECT p.question_id, p.exact, p.shape, p.sketch FROM prints p JOIN questions q ON q.id = p.question_id WHERE q.deleted_at IS NULL");
    while (s.next()) {
        const auto i = index.entries.size();
        SimilarIndex::Entry e{s.number(0), s.text(1), s.text(2), s.bytes(3)};
        printKeys(e.exact, e.shape, e.sketch, [&](size_t key) { index.keys.insert(key, i); });
        if (e.sketch.size() == 256) {
            auto &[first, second] = index.sketchLeaders[e.sketch];
            if (!first || e.id < first) { second = first; first = e.id; }
            else if (!second || e.id < second) second = e.id;
        }
        index.entries << std::move(e);
    }
    return index;
}

QJsonArray Bank::similar(const QJsonObject &q, int limit) const { return similar(q, limit, nullptr); }
QJsonArray Bank::similar(const QJsonObject &q, int limit, const SimilarIndex *index) const {
    // 64 份里有 51 份相同就算只换了数字。自造的例子里只换数字约 100%，换了问法只有 17%，不相干的在 5% 以下
    static constexpr double close = 51.0 / 64;
    const auto own = q["id"].toInteger();
    const auto print = fingerprint(q["body"].toObject());
    QJsonArray out;
    QSet<qint64> seen{own};
    QList<std::pair<double, qint64>> near;
    if (index && limit == 1) {
        auto first = [&](const QString &column, const QString &value) {
            Query s(db, "SELECT p.question_id FROM prints p JOIN questions q ON q.id = p.question_id WHERE p." + column
                        + " = ? AND p.question_id != ? AND q.deleted_at IS NULL ORDER BY p.question_id LIMIT 1");
            return s.bind(value).bind(own).next() ? s.number(0) : 0;
        };
        if (const auto exact = first("exact", print.exact))
            return {QJsonObject{{"id", exact}, {"level", "same"}}};
        const auto shape = first("shape", print.shape);
        const auto [a, b] = index->sketchLeaders.value(print.sketch);
        const auto sketch = a == own ? b : a;
        if (shape || sketch) return {QJsonObject{{"id", shape ? shape : sketch}, {"level", "numbers"}}};
    }
    if (index) {
        QSet<qsizetype> candidates;
        printKeys(print.exact, print.shape, print.sketch, [&](size_t key) {
            for (auto it = index->keys.constFind(key); it != index->keys.constEnd() && it.key() == key; ++it)
                candidates.insert(it.value());
        });
        for (const auto i : candidates) {
            const auto &e = index->entries[i];
            const double score = e.exact == print.exact ? 3 : e.shape == print.shape ? 2 : likeness(print.sketch, e.sketch);
            if (score >= close && e.id != own) near << std::pair{-score, e.id};
        }
    } else {
        Query s(db, "SELECT p.question_id, p.exact = ?, p.shape = ?, p.sketch FROM prints p JOIN questions q ON q.id = p.question_id WHERE q.deleted_at IS NULL");
        s.bind(print.exact).bind(print.shape);
        while (s.next()) {
            const double score = s.number(1) ? 3 : s.number(2) ? 2 : likeness(print.sketch, s.bytes(3));
            if (score >= close && s.number(0) != own) near << std::pair{-score, s.number(0)};
        }
    }
    std::sort(near.begin(), near.end());
    for (const auto &[score, id] : near) if (out.size() < limit) { out << QJsonObject{{"id", id}, {"level", score <= -3 ? "same" : "numbers"}}; seen << id; }

    // 换了问法的比文字认不出来，只能靠章节加题型猜，所以只在出过的卷里找，最多三道
    const auto topics = q["knowledge_points"].toArray();
    if (topics.isEmpty()) return out;
    Query m(db, "SELECT DISTINCT q.id FROM questions q JOIN question_knowledge_points l ON l.question_id = q.id JOIN paper_items i ON i.question_id = q.id JOIN papers p ON p.id = i.paper_id "
                "WHERE q.deleted_at IS NULL AND q.type_id = ? AND l.kp_id IN (" + places(topics.size()) + ") ORDER BY ifnull(p.held_on, p.created_at) DESC, q.id DESC LIMIT 20");
    m.bind(q["type_id"].toString());
    for (const QJsonValue t : topics) m.bind(t.toInteger());
    for (int n = 0; n < 3 && out.size() < limit && m.next();) if (!seen.contains(m.number(0))) { out << QJsonObject{{"id", m.number(0)}, {"level", "maybe"}}; seen << m.number(0); ++n; }
    return out;
}
