#include "Imports.h"
#include "FileDisk.h"
#include "Text.h"
#include <QFileInfo>
#include <QJsonDocument>
#include <QMap>
#include <QRegularExpression>
#include <algorithm>
#include <tuple>

namespace {
QString json(const QJsonDocument &doc) { return QString::fromUtf8(doc.toJson(QJsonDocument::Compact)); }
QJsonDocument read(const Query &q, int col) { return QJsonDocument::fromJson(q.bytes(col)); }
QJsonArray appended(QJsonArray a, const QJsonArray &b) {
    for (const QJsonValue v : b) a << v;
    return a;
}
QString paragraphs(const QString &a, const QString &b) {
    if (a.trimmed().isEmpty()) return b;
    if (b.trimmed().isEmpty()) return a;
    return a.trimmed() + "\n\n" + b.trimmed();
}
const QRegularExpression blankMark(R"(\{\{blank:\s*\d+\s*\}\})");
QString numbered(const QString &stem) {
    QString out;
    qsizetype end = 0;
    int n = 0;
    for (const auto &m : blankMark.globalMatch(stem)) {
        out += stem.mid(end, m.capturedStart() - end) + QString("{{blank:%1}}").arg(++n);
        end = m.capturedEnd();
    }
    return out + stem.mid(end);
}
QString sourceNumber(const QJsonObject &question) {
    auto number = question.value("source_number");
    if (number.isUndefined()) number = question.value("number");
    return number.isDouble() ? QString::number(number.toInteger()) : number.toString().trimmed();
}

struct Draft {
    qint64 id, job;
    int page, idx, seq;
    QJsonObject question, layout;
    QJsonArray members;
    QString status;
    qint64 saved;
    QJsonObject describe() const {
        return {{"id", id}, {"page", page}, {"status", status}, {"question", question}, {"layout", layout},
                {"saved", saved ? QJsonValue(saved) : QJsonValue()}, {"like", QJsonValue()}, {"level", ""}};
    }
};
constexpr auto draftColumns = "SELECT id, job_id, page, idx, seq, question, layout, members, status, question_id FROM reading_drafts";
Draft row(const Query &q) {
    return {q.number(0), q.number(1), int(q.number(2)), int(q.number(3)), int(q.number(4)), read(q, 5).object(),
            read(q, 6).object(), read(q, 7).array(), q.text(8), q.number(9)};
}
Draft findDraft(sqlite3 *db, qint64 id) {
    Query q(db, QString(draftColumns) + " WHERE id = ?");
    if (!q.bind(id).next()) fail(QString("找不到编号为 %1 的草稿").arg(id));
    return row(q);
}
void reviewable(const Draft &d) {
    if (d.status != "waiting") fail("请先把这道草稿放回待校对");
}
qint64 inserted(sqlite3 *db) {
    Query q(db, "SELECT last_insert_rowid()");
    q.next();
    return q.number(0);
}
qint64 insertDraft(sqlite3 *db, const Draft &d, bool fixed) {
    Query(db, "INSERT INTO reading_drafts(job_id, page, idx, seq, question, layout, members, fixed) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
        .bind(d.job).bind(d.page).bind(d.idx).bind(d.seq).bind(json(QJsonDocument(d.question)))
        .bind(json(QJsonDocument(d.layout))).bind(json(QJsonDocument(d.members))).bind(fixed).run();
    return inserted(db);
}
bool writeDraft(sqlite3 *db, const Draft &d, bool fixed) {
    const auto question = json(QJsonDocument(d.question)), layout = json(QJsonDocument(d.layout)), members = json(QJsonDocument(d.members));
    return Query(db, "UPDATE reading_drafts SET question = ?, layout = ?, members = ?, fixed = ?, idx = ? "
                     "WHERE id = ? AND (question != ? OR layout != ? OR members != ? OR fixed != ? OR idx != ?)")
        .bind(question).bind(layout).bind(members).bind(fixed).bind(d.idx).bind(d.id)
        .bind(question).bind(layout).bind(members).bind(fixed).bind(d.idx).run();
}

qint64 jobFile(sqlite3 *db, qint64 id) {
    Query q(db, "SELECT file_id FROM reading_jobs WHERE id = ?");
    if (!q.bind(id).next()) fail(QString("找不到编号为 %1 的入库卷子").arg(id));
    return q.number(0);
}
QString pageStatus(sqlite3 *db, Imports::Page page, bool needsFile = false, bool needsRunning = false) {
    jobFile(db, page.job);
    Query q(db, "SELECT p.status, f.missing, j.paused FROM reading_pages p JOIN reading_jobs j ON j.id = p.job_id "
                "JOIN material_files f ON f.id = j.file_id WHERE p.job_id = ? AND p.page = ?");
    if (!q.bind(page.job).bind(page.page).next()) fail("页码超出这份卷子的范围");
    if (needsFile && q.number(1)) fail("原卷暂时找不到");
    if (needsRunning && q.number(2)) fail("这份卷子已暂停识别");
    return q.text(0);
}
bool setPage(sqlite3 *db, Imports::Page page, const QString &status, const QString &error = {}) {
    return Query(db, "UPDATE reading_pages SET status = ?, error = ? WHERE job_id = ? AND page = ? "
                     "AND (status != ? OR ifnull(error, '') != ?)")
        .bind(status).orNull(error).bind(page.job).bind(page.page).bind(status).bind(error).run();
}
constexpr auto jobColumns = R"(
SELECT j.id, f.id, f.path, j.paused, f.missing,
 (SELECT count(*) FROM reading_pages WHERE job_id = j.id),
 (SELECT count(*) FROM reading_pages WHERE job_id = j.id AND status IN ('waiting', 'reading')),
 (SELECT count(*) FROM reading_pages WHERE job_id = j.id AND status = 'done'),
 (SELECT count(*) FROM reading_pages WHERE job_id = j.id AND status = 'empty'),
 (SELECT count(*) FROM reading_pages WHERE job_id = j.id AND status = 'failed'),
 (SELECT count(*) FROM reading_drafts WHERE job_id = j.id AND status = 'waiting'),
 (SELECT count(*) FROM reading_drafts WHERE job_id = j.id AND status = 'saved'),
 (SELECT count(*) FROM reading_drafts WHERE job_id = j.id AND status = 'skipped'),
 j.needs_open,
 (SELECT min(batch) FROM reading_batch_items WHERE job = j.id),
 (SELECT count(*) FROM reading_drafts d WHERE d.job_id = j.id AND d.status = 'waiting' AND
    (coalesce(json_extract(d.layout, '$.unsure'), '') != '' OR EXISTS (
        SELECT 1 FROM draft_help h WHERE h.draft_id = d.id AND h.kind = 'solve' AND h.status = 'done' AND
        (json_extract(h.result, '$.differs') = 1 OR coalesce(json_extract(h.result, '$.note'), '') != ''))))
FROM reading_jobs j JOIN material_files f ON f.id = j.file_id)";
QJsonObject describeJob(const Query &q) {
    const auto path = q.text(2);
    return {{"id", q.number(0)}, {"file", q.number(1)}, {"path", path}, {"title", QFileInfo(path).completeBaseName()},
            {"isPaused", bool(q.number(3))}, {"isMissing", bool(q.number(4))}, {"pages", q.number(5)},
            {"waiting", q.number(6)}, {"done", q.number(7)}, {"empty", q.number(8)}, {"failed", q.number(9)},
            {"drafts", q.number(10)}, {"saved", q.number(11)}, {"skipped", q.number(12)}, {"needsOpen", bool(q.number(13))}, {"batch", q.number(14)}, {"concerns", q.number(15)}};
}

void validateBody(const Bank &bank, const QJsonObject &question) {
    checkBody(bank.type(question["type_id"].toString()), question["body"].toObject());
}

QJsonArray figurePath(const QJsonObject &figure, const QJsonObject &body) {
    const auto path = figure["path"].toArray();
    const auto key = path.isEmpty() ? QString() : path[0].toString();
    const auto i = path.size() >= 2 ? path[1].toInteger(-1) : -1;
    const auto items = body[key].toArray();
    if (i >= 0 && i < items.size()) {
        if (key == "figures" && path.size() == 2) return path;
        if (key == "options" && path.size() == 3 && path[2] == "figure" && !items[i]["figure"].toString().isEmpty()) return path;
        if (key == "parts" && path.size() == 4 && path[2] == "figures") {
            const auto k = path[3].toInteger(-1);
            if (k >= 0 && k < items[i]["figures"].toArray().size()) return path;
        }
    }
    fail("配图框指向的图片不存在");
}

constexpr auto helpReady = R"(
 d.status = 'waiting' AND j.paused = 0 AND
 NOT EXISTS (SELECT 1 FROM reading_pages p WHERE p.job_id = j.id AND p.status IN ('waiting', 'reading'))
)";
constexpr auto helpAllowed = R"(
 (h.requested = 1 OR (coalesce(h.requested, 0) = 0 AND
 trim(coalesce(json_extract(d.layout, '$.unsure'), '')) IN ('', '0') AND
 json_extract(j.defaults, '$.reading.' || k.kind || 's') = 1))
)";
void checkHelpKind(const QString &kind) {
    if (kind != "solve" && kind != "redraw") fail("不认识的草稿帮手");
}
QJsonValue valueAt(QJsonValue value, const QJsonArray &path) {
    for (const QJsonValue key : path) {
        const QJsonValue next = key.isString() ? value[key.toString()] : value[key.toInteger(-1)];
        value = next;
    }
    return value;
}
QJsonValue replaced(QJsonValue value, const QJsonArray &path, const QJsonValue &next, qsizetype depth = 0) {
    if (depth == path.size()) return next;
    const auto key = path.at(depth);
    if (key.isString() && value.isObject()) {
        auto o = value.toObject();
        const auto name = key.toString();
        const auto item = replaced(o.value(name), path, next, depth + 1);
        if (item.isUndefined()) o.remove(name); else o[name] = item;
        return o;
    }
    auto a = value.toArray();
    const auto i = key.toInteger(-1);
    if (i < 0 || i >= a.size()) return value;
    a[i] = replaced(a.at(i), path, next, depth + 1);
    return a;
}
QJsonArray childPath(QJsonArray path, const QJsonValue &key) { path << key; return path; }
bool blank(const QJsonValue &v) {
    return v.isUndefined() || v.isNull() || (v.isString() && v.toString().trimmed().isEmpty()) ||
           (v.isArray() && v.toArray().isEmpty());
}
QString figureKey(const QJsonValue &v) { return v.isString() ? v.toString() : v["asset"].toString(); }

QJsonArray originals(const Draft &d) {
    QJsonArray out;
    for (const QJsonValue f : d.layout["figures"].toArray()) {
        const auto path = f["path"].toArray();
        if (path.isEmpty()) continue;
        const auto key = figureKey(valueAt(d.question["body"], path));
        if (key.isEmpty() || key.endsWith(".figure") || key.endsWith(".svg")) continue;
        const QJsonValue item = QJsonObject{{"path", path}, {"original", key}};
        if (!out.contains(item)) out << item;
    }
    return out;
}

/// 卷子上本来就印着解析，不自动再写一份；点名要的照写
bool isSolved(const Draft &d) { return !blank(d.question["body"]["solution"]); }

// 只记要补的栏位，原稿里已有的答案和解析优先。
void solveEdits(QJsonArray &edits, const QJsonObject &body, const QJsonObject &result,
                const QJsonArray &locked, const QJsonArray &prefix = {}) {
    for (auto key : {"answer", "solution"}) {
        const auto value = result.value(key);
        const auto path = childPath(prefix, key);
        if (!blank(value) && blank(body.value(key)) && !locked.contains(path))
            edits << QJsonObject{{"path", path}, {"value", value}};
    }
    for (auto key : {"blanks", "parts", "items", "children"}) {
        const auto source = body.value(key).toArray(), given = result.value(key).toArray();
        for (qsizetype i = 0; i < source.size() && i < given.size(); ++i)
            solveEdits(edits, source.at(i).toObject(), given.at(i).toObject(), locked, childPath(childPath(prefix, key), i));
    }
    if (result["answers"].isArray() && !locked.contains(childPath(prefix, "answers"))) {
        auto answers = body["answers"].toArray();
        const auto given = result["answers"].toArray();
        if (answers.isEmpty()) {
            if (!given.isEmpty()) edits << QJsonObject{{"path", childPath(prefix, "answers")}, {"value", given}};
        } else {
            for (qsizetype i = 0; i < answers.size() && i < given.size(); ++i)
                if (blank(answers.at(i)) && !blank(given.at(i)))
                    edits << QJsonObject{{"path", childPath(childPath(prefix, "answers"), i)}, {"value", given.at(i)}};
        }
    }
}
QJsonObject helpResults(sqlite3 *db, qint64 id) {
    QJsonObject out;
    Query q(db, "SELECT kind, result FROM draft_help WHERE draft_id = ?");
    q.bind(id);
    while (q.next()) out[q.text(0)] = read(q, 1).object();
    return out;
}
QJsonArray redrawOriginals(const Draft &d, const QJsonObject &result) {
    const auto locked = result["locked"].toArray();
    QJsonArray out;
    for (const QJsonValue picture : originals(d)) if (!locked.contains(picture["path"])) out << picture;
    return out;
}
QJsonObject combined(Draft d, const QJsonObject &results, bool *hasAi = nullptr) {
    auto body = d.question.value("body");
    for (const QJsonValue edit : results["solve"]["edits"].toArray()) {
        const auto path = edit["path"].toArray();
        if (path.isEmpty() || !blank(valueAt(body, path))) continue;
        body = replaced(body, path, edit["value"]);
        if (hasAi && path.last() == "solution" && !results["solve"]["editedSolution"].toBool()) *hasAi = true;
    }
    for (const QJsonValue entry : results["redraw"]["figures"].toArray()) {
        const auto path = entry["path"].toArray();
        const auto figure = valueAt(body, path);
        if (entry["asset"].toString().isEmpty() || figureKey(figure) != entry["original"].toString()) continue;
        if (figure.isString()) body = replaced(body, path, entry["asset"]);
        else {
            auto object = figure.toObject();
            object["asset"] = entry["asset"];
            if (entry["aspect"].isDouble()) object["aspect"] = entry["aspect"];
            body = replaced(body, path, object);
        }
    }
    d.question["body"] = body;
    return d.question;
}
void releaseJobHelps(sqlite3 *db, qint64 job) {
    Query(db, "UPDATE draft_help SET status = 'waiting' WHERE status = 'working' AND draft_id IN "
              "(SELECT id FROM reading_drafts WHERE job_id = ?)").bind(job).run();
}
void resetHelps(sqlite3 *db, qint64 draft) {
    Query(db, "UPDATE draft_help SET status = CASE WHEN requested = -1 THEN '' ELSE 'waiting' END, "
              "error = '', result = '{}' WHERE draft_id = ?").bind(draft).run();
    Query(db, "UPDATE draft_topics SET status = CASE WHEN requested = -1 THEN '' ELSE 'waiting' END, "
              "error = '', result = '[]' WHERE draft_id = ?").bind(draft).run();
}
QJsonObject textBody(QJsonObject body) {
    body.remove("figures");
    for (auto key : {"parts", "options", "children"}) {
        auto array = body[key].toArray();
        if (array.isEmpty()) continue;
        for (qsizetype i = 0; i < array.size(); ++i) {
            auto item = textBody(array.at(i).toObject());
            item.remove("figure");
            array[i] = item;
        }
        body[key] = array;
    }
    return body;
}
void editedAnswers(const QJsonObject &before, const QJsonObject &after, QJsonArray &locked,
                   bool &editedSolution, const QJsonArray &prefix = {}) {
    for (auto key : {"answer", "solution", "answers"}) {
        const auto a = before.value(key), b = after.value(key);
        if (a == b || (blank(a) && blank(b))) continue;
        const auto path = childPath(prefix, key);
        if (!locked.contains(path)) locked << QJsonValue(path);
        if (QString(key) == "solution") editedSolution = true;
    }
    for (auto key : {"parts", "children", "blanks", "items"}) {
        const auto a = before[key].toArray(), b = after[key].toArray();
        for (qsizetype i = 0; i < std::min(a.size(), b.size()); ++i)
            editedAnswers(a.at(i).toObject(), b.at(i).toObject(), locked, editedSolution, childPath(childPath(prefix, key), i));
    }
}
bool reconcileHelp(sqlite3 *db, const Draft &old, Draft &next) {
    const auto source = old.question["body"];
    auto incoming = next.question.value("body");
    const auto results = helpResults(db, old.id);
    const auto shown = combined(old, results).value("body");
    bool any = false;
    for (const QString kind : {QString("solve"), QString("redraw")}) {
        auto result = results[kind].toObject();
        const bool isSolve = kind == "solve";
        const auto key = isSolve ? "edits" : "figures";
        QJsonArray kept;
        if (isSolve) {
            auto locked = result["locked"].toArray();
            bool edited = result["editedSolution"].toBool();
            editedAnswers(shown.toObject(), incoming.toObject(), locked, edited);
            if (!locked.isEmpty()) result["locked"] = locked;
            if (edited) result["editedSolution"] = true;
        } else {
            auto locked = result["locked"].toArray();
            for (const QJsonValue picture : originals(next)) {
                const auto path = picture["path"].toArray();
                if (figureKey(valueAt(shown, path)) != picture["original"].toString() && !locked.contains(path))
                    locked << QJsonValue(path);
            }
            if (!locked.isEmpty()) result["locked"] = locked;
        }
        for (const QJsonValue edit : result[key].toArray()) {
            auto keptEdit = edit.toObject();
            const auto path = edit["path"].toArray();
            const auto after = valueAt(incoming, path), before = valueAt(shown, path), base = valueAt(source, path);
            if (isSolve) {
                if (after != before) continue;
                incoming = replaced(incoming, path, base);
            } else {
                if (figureKey(after) != figureKey(before)) continue;
                if (!edit["asset"].toString().isEmpty()) {
                    if (after.isString()) incoming = replaced(incoming, path, base);
                    else {
                        auto figure = after.toObject();
                        figure["asset"] = base["asset"];
                        if (after["aspect"] == before["aspect"]) {
                            const auto aspect = base["aspect"];
                            if (aspect.isUndefined()) figure.remove("aspect"); else figure["aspect"] = aspect;
                        } else keptEdit.remove("aspect");
                        incoming = replaced(incoming, path, figure);
                    }
                }
            }
            kept << keptEdit;
        }
        if (result.contains(key)) result[key] = kept;
        if (result == results[kind].toObject()) continue;
        Query(db, "INSERT INTO draft_help(draft_id, kind, status, result) VALUES (?, ?, '', ?) "
                  "ON CONFLICT(draft_id, kind) DO UPDATE SET result = excluded.result")
            .bind(old.id).bind(kind).bind(json(QJsonDocument(result))).run();
        any = true;
    }
    next.question["body"] = incoming;
    return any;
}

void merge(const Bank &bank, Draft &first, const Draft &last) {
    const auto a = first.question["body"].toObject(), b = last.question["body"].toObject();
    for (auto key : {"figures", "parts", "options", "blanks", "items", "children", "answers", "statements", "conditions", "condition_answers"}) {
        const auto bad = [key](const QJsonObject &body) {
            const auto v = body.value(key);
            return !v.isUndefined() && !v.isNull() && !v.isArray();
        };
        if (bad(a) || bad(b)) fail(QString("“%1”应该是列表").arg(key));
    }
    const auto ka = a["kind"].toString(), kb = b["kind"].toString();
    const auto plain = [](const QJsonObject &o) {
        return o["kind"] == "solution" && o["parts"].toArray().isEmpty() && o["answer"].toString().isEmpty() &&
               o["conditions"].toArray().isEmpty() && o["condition_answers"].toArray().isEmpty();
    };
    const auto options = a["options"].toArray(), moreOptions = b["options"].toArray();
    const bool useLast = (options.isEmpty() && !moreOptions.isEmpty()) || (ka != kb && plain(a));
    if (ka != kb && !plain(useLast ? a : b)) fail("两道题的结构不同，不能合并");
    auto body = useLast ? b : a;
    const auto kind = body["kind"].toString();
    auto question = first.question;
    if (sourceNumber(question).isEmpty() && !sourceNumber(last.question).isEmpty())
        question["source_number"] = sourceNumber(last.question);
    if (useLast) question["type_id"] = last.question["type_id"];
    for (auto key : {"stem", "solution", "brief"}) {
        const QJsonValue av = a[key], bv = b[key];
        if ((a.contains(key) && !av.isNull() && !av.isString()) || (b.contains(key) && !bv.isNull() && !bv.isString()))
            fail(QString("“%1”应该是文字").arg(key));
        if (a.contains(key) || b.contains(key)) body[key] = paragraphs(av.toString(), bv.toString());
    }
    if (kind == "fill" || kind == "cloze" || kind == "shared_choice") {
        body["stem"] = numbered(body["stem"].toString());
        const QString key = kind == "fill" ? "blanks" : kind == "cloze" ? "items" : "answers";
        auto left = a[key].toArray(), right = b[key].toArray();
        if (kind == "shared_choice" && (!left.isEmpty() || !right.isEmpty())) {
            while (left.size() < a["stem"].toString().count(blankMark)) left << QJsonValue();
            while (right.size() < b["stem"].toString().count(blankMark)) right << QJsonValue();
        }
        if (kind != "shared_choice" || !left.isEmpty() || !right.isEmpty()) body[key] = appended(left, right);
    }
    const auto parts = a["parts"].toArray();
    if (a.contains("parts") || b.contains("parts")) body["parts"] = appended(parts, b["parts"].toArray());
    if (kind == "group") body["children"] = appended(a["children"].toArray(), b["children"].toArray());
    if (kind == "solution") {
        if (a.contains("answer") || b.contains("answer")) body["answer"] = paragraphs(a["answer"].toString(), b["answer"].toString());
        for (auto key : {"conditions", "condition_answers"})
            if (a.contains(key) || b.contains(key)) body[key] = appended(a[key].toArray(), b[key].toArray());
    }
    if (kind == "judge" && b["answer"].isBool()) {
        if (a["answer"].isBool() && a["answer"] != b["answer"]) fail("两道判断题的答案不同，不能合并");
        body["answer"] = b["answer"];
    }
    if (kind == "essay" && b.contains("sample")) body["sample"] = paragraphs(a["sample"].toString(), b["sample"].toString());
    if (kind == "choice" && (a.contains("statements") || b.contains("statements")))
        body["statements"] = appended(a["statements"].toArray(), b["statements"].toArray());

    auto figures = a["figures"].toArray();
    const auto n = figures.size();
    const auto stem = a["stem"].toString().trimmed();
    const auto offset = stem.isEmpty() ? 0 : stem.count("\n\n") + 1;
    for (const QJsonValue v : b["figures"].toArray()) {
        auto f = v.toObject();
        if (f["at"].toInteger(-1) >= 0) f["at"] = f["at"].toInteger() + offset;
        figures << f;
    }
    if (a.contains("figures") || b.contains("figures")) body["figures"] = figures;

    auto layout = first.layout;
    auto frames = layout["figures"].toArray();
    for (const QJsonValue v : frames) figurePath(v.toObject(), a);
    auto keptOptions = options.isEmpty() ? moreOptions : options;
    QList<qsizetype> optionPositions;
    for (qsizetype i = 0; i < moreOptions.size(); ++i) optionPositions << i;
    if (!options.isEmpty()) {
        for (qsizetype i = 0; i < moreOptions.size(); ++i) {
            const auto image = moreOptions[i]["figure"].toString();
            if (image.isEmpty()) continue;
            const auto label = moreOptions[i]["label"];
            const auto at = std::find_if(options.constBegin(), options.constEnd(), [&](const QJsonValue &v) { return v["label"] == label; });
            if (at == options.constEnd()) fail("两道题的选项配图不能合到同一个选项");
            const auto pos = at - options.constBegin();
            auto item = keptOptions.at(pos).toObject();
            if (!item["figure"].toString().isEmpty() && item["figure"] != image)
                fail("两道题的选项配图不能合到同一个选项");
            item["figure"] = image;
            keptOptions[pos] = item;
            optionPositions[i] = pos;
        }
    }
    if (!keptOptions.isEmpty()) body["options"] = keptOptions;
    if (kind == "choice" && body["answer"].toArray().isEmpty() && options == moreOptions && b["answer"].isArray())
        body["answer"] = b["answer"];
    for (const QJsonValue v : last.layout["figures"].toArray()) {
        auto frame = v.toObject();
        auto path = figurePath(frame, b);
        if (path[0] == "figures") path[1] = path[1].toInteger() + n;
        if (path[0] == "parts") path[1] = path[1].toInteger() + parts.size();
        if (path[0] == "options") path[1] = optionPositions[path[1].toInteger()];
        frame["path"] = path;
        frames << frame;
    }
    if (layout.contains("figures") || last.layout.contains("figures")) layout["figures"] = frames;
    if (layout.contains("regions") || last.layout.contains("regions"))
        layout["regions"] = appended(layout["regions"].toArray(), last.layout["regions"].toArray());
    if (last.layout["unsure"].toBool()) layout["unsure"] = true;
    if (!layout.contains("section") && last.layout.contains("section")) layout["section"] = last.layout["section"];
    question["body"] = body;
    validateBody(bank, question);
    first.question = question;
    first.layout = layout;
    for (const QJsonValue member : last.members) if (!first.members.contains(member)) first.members << member;
}
}

Imports::Imports(Bank &bank, Files &files) : bank(bank), files(files) {}

qint64 Imports::start(qint64 file, int pages) {
    if (pages < 0) ::fail("页数不能小于零");
    auto db = bank.db;
    Transaction step(db, true);
    Query prior(db, "SELECT id FROM reading_jobs WHERE file_id = ?");
    if (prior.bind(file).next()) return prior.number(0);
    if (files.file(file)["isMissing"].toBool()) ::fail("原卷暂时找不到");
    Query(db, "INSERT INTO reading_jobs(file_id) VALUES (?)").bind(file).run();
    const auto id = inserted(db);
    if (pages) Query(db, "WITH RECURSIVE nums(n) AS (VALUES(1) UNION ALL SELECT n + 1 FROM nums WHERE n < ?) "
                         "INSERT INTO reading_pages(job_id, page) SELECT ?, n FROM nums").bind(pages).bind(id).run();
    step.commit();
    bank.touch();
    return id;
}
qint64 Imports::startPending(qint64 file, const QJsonObject &fields) {
    Transaction step(bank.db, true);
    Query prior(bank.db, "SELECT id FROM reading_jobs WHERE file_id = ?");
    const bool exists = prior.bind(file).next();
    const auto id = exists ? prior.number(0) : start(file, 1);
    if (!exists) {
        setDefaults(id, fields);
        Query(bank.db, "UPDATE reading_jobs SET needs_open = 1 WHERE id = ?").bind(id).run();
    }
    step.commit();
    return id;
}
void Imports::opened(qint64 job, int pages) {
    Transaction step(bank.db, true);
    const auto changed = Query(bank.db, "UPDATE reading_jobs SET needs_open = 0 WHERE id = ? AND needs_open = 1").bind(job).run();
    if (changed && pages > 1)
        Query(bank.db, "WITH RECURSIVE nums(n) AS (VALUES(2) UNION ALL SELECT n + 1 FROM nums WHERE n < ?) "
                       "INSERT INTO reading_pages(job_id, page) SELECT ?, n FROM nums").bind(pages).bind(job).run();
    step.commit();
    if (changed) bank.touch();
}
QJsonObject Imports::nextDocument() const {
    Query q(bank.db, "SELECT j.id, f.path, j.needs_open FROM reading_jobs j JOIN material_files f ON f.id = j.file_id "
                     "WHERE j.paused = 0 AND f.missing = 0 AND f.kind IN ('word', 'lesson') "
                     "AND EXISTS (SELECT 1 FROM reading_pages WHERE job_id = j.id AND status = 'waiting') ORDER BY j.id LIMIT 1");
    if (!q.next()) return {};
    return {{"id", q.number(0)}, {"path", q.text(1)}, {"needsOpen", bool(q.number(2))}};
}
QList<qint64> Imports::needsOpening(int limit) const {
    Query q(bank.db, "SELECT j.id FROM reading_jobs j JOIN material_files f ON f.id = j.file_id "
                     "WHERE j.needs_open = 1 AND j.paused = 0 AND f.missing = 0 AND f.kind NOT IN ('word', 'lesson') "
                     "AND EXISTS (SELECT 1 FROM reading_pages WHERE job_id = j.id AND status = 'waiting') ORDER BY j.id LIMIT ?");
    q.bind(limit);
    QList<qint64> out;
    while (q.next()) out << q.number(0);
    return out;
}

qint64 Imports::startBatch(const QString &title, const QJsonObject &fields, const QJsonArray &items, const QJsonArray &skipped) {
    Transaction step(bank.db, true);
    Query(bank.db, "INSERT INTO reading_batches(title, defaults, skipped) VALUES (?, ?, ?)")
        .bind(title).bind(json(QJsonDocument(fields))).bind(json(QJsonDocument(skipped))).run();
    const auto batch = inserted(bank.db);
    for (const QJsonValue item : items)
        Query(bank.db, "INSERT INTO reading_batch_items(batch, sources, target) VALUES (?, ?, ?)")
            .bind(batch).bind(json(QJsonDocument(item["sources"].toArray()))).bind(item["target"].toString()).run();
    step.commit();
    return batch;
}
QJsonArray Imports::batches() const {
    Query q(bank.db, "SELECT id, title, skipped FROM reading_batches ORDER BY id DESC");
    QJsonArray out;
    while (q.next()) out << QJsonObject{{"id", q.number(0)}, {"title", q.text(1)}, {"skipped", read(q, 2).array()}};
    return out;
}
QJsonArray Imports::batchItems(qint64 batch) const {
    Query q(bank.db, "SELECT id, target, job, error, pending FROM reading_batch_items WHERE batch = ? ORDER BY id");
    q.bind(batch);
    QJsonArray out;
    while (q.next()) out << QJsonObject{{"id", q.number(0)}, {"name", q.text(1).section('/', 1)}, {"job", q.number(2)},
                                       {"error", q.text(3)}, {"pending", bool(q.number(4))}};
    return out;
}
QJsonObject Imports::nextCopy() const {
    Query q(bank.db, "SELECT i.id, i.sources, i.target, i.prepared, hex(i.hash), b.defaults FROM reading_batch_items i "
                     "JOIN reading_batches b ON b.id = i.batch WHERE i.pending = 1 ORDER BY i.id LIMIT 1");
    if (!q.next()) return {};
    return {{"id", q.number(0)}, {"sources", read(q, 1).array()}, {"target", q.text(2)}, {"prepared", q.text(3)},
            {"hash", q.text(4)}, {"defaults", read(q, 5).object()}};
}
void Imports::preparedCopy(qint64 item, const QString &path, const QByteArray &hash) {
    Query(bank.db, "UPDATE reading_batch_items SET prepared = ?, hash = ? WHERE id = ?").bind(path).bind(hash).bind(item).run();
}
qint64 Imports::assembledPhotos(qint64 item, const QByteArray &photos) {
    Query(bank.db, "UPDATE reading_batch_items SET photos = ? WHERE id = ?").bind(photos).bind(item).run();
    Query q(bank.db, "SELECT f.id, f.path, f.size, f.modified FROM reading_batch_items i "
                     "JOIN reading_jobs j ON j.id = i.job JOIN material_files f ON f.id = j.file_id "
                     "WHERE i.photos = ? AND i.assembled_hash = f.hash AND f.missing = 0 ORDER BY i.id");
    q.bind(photos);
    while (q.next()) {
        try {
            const QFileInfo info(files.place(q.text(1)));
            if (info.isFile() && info.size() == q.number(2) && FileDisk::modified(info) == q.number(3)) return q.number(0);
        } catch (const BankError &) {}
    }
    return 0;
}
void Imports::finishCopy(qint64 item, qint64 file, const QJsonObject &fields, const QString &error) {
    Transaction step(bank.db, true);
    const auto id = file ? startPending(file, fields) : 0;
    Query q(bank.db, "UPDATE reading_batch_items SET job = ?, error = ?, pending = 0, prepared = '', hash = NULL WHERE id = ?");
    if (id) q.bind(id); else q.null();
    q.bind(error).bind(item).run();
    if (file) Query(bank.db, "UPDATE reading_batch_items SET assembled_hash = (SELECT hash FROM material_files WHERE id = ?) "
                             "WHERE id = ? AND photos IS NOT NULL").bind(file).bind(item).run();
    step.commit();
}
void Imports::cancelCopies() {
    Query(bank.db, "UPDATE reading_batch_items SET pending = 0, error = '已停止复制' WHERE pending = 1").run();
}
void Imports::retryCopy(qint64 item) {
    Query(bank.db, "UPDATE reading_batch_items SET pending = 1, error = '' WHERE id = ? AND job IS NULL AND pending = 0").bind(item).run();
}

QJsonArray Imports::list() const {
    Query q(bank.db, QString(jobColumns) + " ORDER BY j.id DESC");
    QList<QJsonObject> rows;
    QHash<qint64, qint64> newest;
    while (q.next()) {
        rows << describeJob(q);
        const auto batch = rows.last()["batch"].toInteger();
        if (batch && !newest.contains(batch)) newest.insert(batch, rows.last()["id"].toInteger());
    }
    // 后放的在前；一起放进来的挨着，照放进来的次序
    std::stable_sort(rows.begin(), rows.end(), [&](const auto &a, const auto &b) {
        const auto x = a["id"].toInteger(), y = b["id"].toInteger();
        const auto p = newest.value(a["batch"].toInteger(), x), q = newest.value(b["batch"].toInteger(), y);
        return p != q ? p > q : x < y;
    });
    QJsonArray out;
    for (const auto &row : rows) out << row;
    return out;
}
QJsonObject Imports::job(qint64 id) const {
    Query q(bank.db, QString(jobColumns) + " WHERE j.id = ?");
    if (!q.bind(id).next()) ::fail(QString("找不到编号为 %1 的入库卷子").arg(id));
    return describeJob(q);
}
void Imports::setPaused(qint64 id, bool isOn) {
    auto db = bank.db;
    Transaction step(db, true);
    jobFile(db, id);
    const auto changed = Query(db, "UPDATE reading_jobs SET paused = ? WHERE id = ? AND paused != ?")
        .bind(isOn).bind(id).bind(isOn).run();
    if (changed && isOn)
        Query(db, "UPDATE reading_pages SET status = 'waiting', error = NULL WHERE job_id = ? AND status = 'reading'").bind(id).run();
    if (changed && isOn) releaseJobHelps(db, id);
    step.commit();
    if (changed) bank.touch();
}
QJsonObject Imports::defaults(qint64 id) const {
    Query q(bank.db, "SELECT defaults FROM reading_jobs WHERE id = ?");
    if (!q.bind(id).next()) ::fail(QString("找不到编号为 %1 的入库卷子").arg(id));
    auto out = read(q, 0).object();
    auto reading = out["reading"].toObject();
    for (auto key : {"solves", "redraws"}) reading[key] = reading[key].toBool();
    out["reading"] = reading;
    return out;
}
void Imports::setDefaults(qint64 id, const QJsonObject &fields) {
    auto db = bank.db;
    Transaction step(db, true);
    const auto before = defaults(id);
    auto after = before;
    for (auto key : {"subject", "grade", "source_exam", "source_year", "source_region", "topics", "tags", "reading"}) {
        if (!fields.contains(key)) continue;
        if (fields[key].isNull()) after.remove(key);
        else if (QString(key) == "reading") {
            auto reading = before[key].toObject();
            const auto given = fields[key].toObject();
            for (auto it = given.begin(); it != given.end(); ++it) reading[it.key()] = it.value();
            for (auto flag : {"solves", "redraws"}) reading[flag] = reading[flag].toBool();
            after[key] = reading;
        } else after[key] = fields[key];
    }
    if (before == after) return;
    Query(db, "UPDATE reading_jobs SET defaults = ? WHERE id = ?").bind(json(QJsonDocument(after))).bind(id).run();
    if (before["reading"] != after["reading"]) releaseJobHelps(db, id);
    step.commit();
    bank.touch();
}
void Imports::remove(qint64 id) {
    auto db = bank.db;
    Transaction step(db, true);
    jobFile(db, id);
    Query(db, "DELETE FROM reading_jobs WHERE id = ?").bind(id).run();
    step.commit();
    bank.touch();
}

QList<Imports::Page> Imports::waiting(int limit, bool scansOnly) const {
    if (limit <= 0) return {};
    Query q(bank.db, QString("SELECT p.job_id, p.page FROM reading_pages p JOIN reading_jobs j ON j.id = p.job_id "
                     "JOIN material_files f ON f.id = j.file_id WHERE p.status = 'waiting' AND j.paused = 0 AND f.missing = 0 "
                     "AND j.needs_open = 0 ") + (scansOnly ? "AND f.kind NOT IN ('word', 'lesson') " : "") + "ORDER BY p.job_id, p.page LIMIT ?");
    q.bind(limit);
    QList<Page> out;
    while (q.next()) out << Page{q.number(0), int(q.number(1))};
    return out;
}
QJsonArray Imports::pages(qint64 id) const {
    jobFile(bank.db, id);
    Query q(bank.db, "SELECT p.page, p.status, p.error, (SELECT count(*) FROM reading_drafts d WHERE d.job_id = p.job_id "
                     "AND d.page = p.page) FROM reading_pages p WHERE p.job_id = ? ORDER BY p.page");
    q.bind(id);
    QJsonArray out;
    while (q.next()) out << QJsonObject{{"page", q.number(0)}, {"status", q.text(1)}, {"error", q.text(2)}, {"drafts", q.number(3)}};
    return out;
}
bool Imports::isReading(Page page) const {
    Query q(bank.db, "SELECT 1 FROM reading_pages p JOIN reading_jobs j ON j.id = p.job_id "
                     "JOIN material_files f ON f.id = j.file_id WHERE p.job_id = ? AND p.page = ? "
                     "AND p.status = 'reading' AND j.paused = 0 AND f.missing = 0");
    return q.bind(page.job).bind(page.page).next();
}
void Imports::release(Page page) {
    if (Query(bank.db, "UPDATE reading_pages SET status = 'waiting', error = NULL WHERE job_id = ? AND page = ? AND status = 'reading'")
            .bind(page.job).bind(page.page).run()) bank.touch();
}
void Imports::setReading(Page page) {
    auto db = bank.db;
    Transaction step(db, true);
    if (pageStatus(db, page, true, true) != "waiting") ::fail("这一页不在待识别的名单里");
    setPage(db, page, "reading");
    step.commit();
    bank.touch();
}
void Imports::fail(Page page, const QString &why) {
    auto db = bank.db;
    Transaction step(db, true);
    const auto status = pageStatus(db, page);
    if (status != "waiting" && status != "reading" && status != "failed") ::fail("这一页已经识别或跳过");
    const auto changed = setPage(db, page, "failed", why);
    step.commit();
    if (changed) bank.touch();
}
void Imports::retry(Page page) {
    auto db = bank.db;
    Transaction step(db, true);
    pageStatus(db, page);
    const auto changed = setPage(db, page, "waiting");
    if (changed) releaseJobHelps(db, page.job);
    Query(db, "UPDATE reading_pages SET skipped = 0 WHERE job_id = ? AND page = ? AND skipped = 1").bind(page.job).bind(page.page).run();
    step.commit();
    if (changed) bank.touch();
}
void Imports::skipPage(Page page) {
    auto db = bank.db;
    Transaction step(db, true);
    pageStatus(db, page);
    const auto changed = Query(db, "UPDATE reading_pages SET raw = '[]', status = 'empty', error = NULL, skipped = 1 "
                                   "WHERE job_id = ? AND page = ? AND skipped = 0")
        .bind(page.job).bind(page.page).run();
    if (changed) rebuild(page.job);
    step.commit();
    if (changed) bank.touch();
}
static bool storeRaw(sqlite3 *db, Imports::Page page, const QJsonArray &drafts) {
    pageStatus(db, page, true);
    Query skipped(db, "SELECT skipped FROM reading_pages WHERE job_id = ? AND page = ?");
    skipped.bind(page.job).bind(page.page).next();
    if (skipped.number(0)) ::fail("这一页已跳过，请先安排重试");
    skipped.next();
    QJsonArray raw;
    for (const QJsonValue v : drafts) {
        if (!v["question"].isObject() || !v["question"]["body"].isObject() || (!v["layout"].isUndefined() && !v["layout"].isObject()))
            ::fail("识别结果的题目、正文和题框应是对象");
        auto question = v["question"].toObject();
        question.remove("id");
        raw << QJsonObject{{"question", question}, {"layout", v["layout"].toObject()}};
    }
    const auto packed = json(QJsonDocument(raw));
    const QString status = raw.isEmpty() ? "empty" : "done";
    const auto changed = Query(db, "UPDATE reading_pages SET raw = ?, status = ?, error = NULL "
                                   "WHERE job_id = ? AND page = ? AND (status != ? OR raw != ? OR raw IS NULL)")
        .bind(packed).bind(status).bind(page.job).bind(page.page).bind(status).bind(packed).run();
    return changed;
}

void Imports::store(Page page, const QJsonArray &drafts) {
    Transaction step(bank.db, true);
    const bool changed = storeRaw(bank.db, page, drafts);
    if (changed) rebuild(page.job);
    step.commit();
    if (changed) bank.touch();
}

void Imports::storeDocument(qint64 job, const QMap<int, QJsonArray> &drafts) {
    Transaction step(bank.db, true);
    bool changed = false;
    for (const QJsonValue p : pages(job)) {
        if (p["status"] != "waiting") continue;
        const int page = p["page"].toInt();
        changed |= storeRaw(bank.db, {job, page}, drafts.value(page));
    }
    if (changed) rebuild(job);
    step.commit();
    if (changed) bank.touch();
}

void Imports::rebuild(qint64 job) {
    auto db = bank.db;
    using Position = std::pair<int, int>;
    using Fragment = std::tuple<int, int, QString>;
    QMap<Position, qint64> old;
    QMap<std::pair<int, QString>, QList<qint64>> oldKeys;
    const auto identity = [](const QJsonObject &question) {
        const auto number = sourceNumber(question);
        return number.isEmpty() ? json(QJsonDocument(textBody(question["body"].toObject()))) : number;
    };
    QMap<int, QSet<std::pair<int, QString>>> members;
    QList<std::tuple<qint64, int, Fragment>> anchors;
    {
        Query q(db, "SELECT id, page, idx, fixed, members, question FROM reading_drafts WHERE job_id = ?");
        q.bind(job);
        while (q.next()) {
            const auto page = int(q.number(1)), idx = int(q.number(2));
            if (!q.number(3)) {
                old[{page, idx}] = q.number(0);
                oldKeys[{page, identity(read(q, 5).object())}] << q.number(0);
                continue;
            }
            const auto rawMembers = read(q, 4).array();
            const auto anchor = rawMembers.at(0).toArray();
            if (!anchor.isEmpty()) anchors << std::tuple{q.number(0), idx, Fragment{page, anchor.at(1).toInt(), anchor.at(2).toString()}};
            for (const QJsonValue v : rawMembers) {
                const auto pos = v.toArray();
                members[pos[0].toInt()].insert({pos[1].toInt(), pos.at(2).toString()});
            }
        }
    }
    QList<Draft> rebuilt;
    QMap<Fragment, int> newPositions;
    bool canContinue = false;
    {
        Query q(db, "SELECT page, raw FROM reading_pages WHERE job_id = ? ORDER BY page");
        q.bind(job);
        while (q.next()) {
            const auto page = int(q.number(0));
            const auto raw = read(q, 1).array();
            const auto fixed = members.value(page);
            QHash<QString, int> byNumber;
            QSet<int> locked;
            if (!fixed.isEmpty()) {
                for (int i = 0; i < raw.size(); ++i) {
                    const auto number = sourceNumber(raw.at(i)["question"].toObject());
                    if (!number.isEmpty()) byNumber[number] = byNumber.contains(number) ? -1 : i;
                }
                for (const auto &[original, number] : fixed) {
                    const auto known = byNumber.value(number, -1);
                    const auto at = known < 0 ? original : known;
                    newPositions[{page, original, number}] = at;
                    if (known < 0 && !number.isEmpty() && at < raw.size()) {
                        const auto other = sourceNumber(raw.at(at)["question"].toObject());
                        if (!other.isEmpty() && other != number) continue;
                    }
                    locked.insert(at);
                }
            }
            if (q.isNull(1)) canContinue = false;
            for (int i = 0; i < raw.size(); ++i) {
                if (locked.contains(i)) { canContinue = false; continue; }
                const auto v = raw.at(i);
                const auto question = v["question"].toObject();
                Draft d{0, job, page, i, 0, question, v["layout"].toObject(),
                        QJsonArray{QJsonValue(QJsonArray{page, i, sourceNumber(question)})}, "waiting", 0};
                if (i == 0 && canContinue && d.layout["goesOn"].toBool()) merge(bank, rebuilt.last(), d);
                else rebuilt << std::move(d);
                canContinue = true;
            }
            for (auto i : locked) if (i >= raw.size()) canContinue = false;
        }
    }
    for (const auto &[id, idx, anchor] : anchors) {
        const auto at = newPositions.value(anchor, idx);
        if (at != idx) Query(db, "UPDATE reading_drafts SET idx = ? WHERE id = ?").bind(at).bind(id).run();
    }
    QMap<std::pair<int, QString>, int> counts;
    QSet<qint64> claimed;
    for (const auto &d : std::as_const(rebuilt)) ++counts[{d.page, identity(d.question)}];
    for (auto &d : rebuilt) {
        const auto key = std::pair{d.page, identity(d.question)};
        const auto ids = oldKeys.value(key);
        if (ids.size() == 1 && counts.value(key) == 1) {
            d.id = ids.first();
            claimed << d.id;
        }
    }
    for (auto &d : rebuilt) {
        if (!d.id) {
            const auto id = old.value({d.page, d.idx});
            if (id && !claimed.contains(id)) { d.id = id; claimed << id; }
        }
        if (d.id) {
            const auto prior = findDraft(db, d.id);
            if (textBody(prior.question["body"].toObject()) != textBody(d.question["body"].toObject())) resetHelps(db, d.id);
            else if (originals(prior) != originals(d)) {
                auto result = helpResults(db, d.id)["redraw"].toObject();
                auto entries = result["figures"].toArray();
                const auto current = originals(d);
                QJsonArray kept;
                for (const QJsonValue v : entries) {
                    auto entry = v.toObject();
                    for (const QJsonValue item : current) if (item["path"] == entry["path"]) {
                        entry["original"] = item["original"];
                        kept << entry;
                        break;
                    }
                }
                if (!result.isEmpty()) {
                    result["figures"] = kept;
                    Query(db, "UPDATE draft_help SET result = ? WHERE draft_id = ? AND kind = 'redraw'")
                        .bind(json(QJsonDocument(result))).bind(d.id).run();
                }
            }
            if (writeDraft(db, d, false)) Query(db, "UPDATE draft_help SET status = 'waiting' WHERE draft_id = ? AND status = 'working'").bind(d.id).run();
        }
        else insertDraft(db, d, false);
    }
    for (auto id : std::as_const(old))
        if (!claimed.contains(id)) Query(db, "DELETE FROM reading_drafts WHERE id = ?").bind(id).run();
}

namespace {
QJsonObject withDefaults(QJsonObject question, const QJsonObject &defaults) {
    for (auto key : {"subject", "grade", "source_exam", "source_year", "source_region", "knowledge_points", "tags"}) {
        const QJsonValue value = question[key];
        const auto fallback = defaults[QString(key) == "knowledge_points" ? "topics" : key];
        if ((value.isNull() || value.isUndefined() || (value.isString() && value.toString().trimmed().isEmpty()) ||
             (value.isArray() && value.toArray().isEmpty())) && !fallback.isUndefined()) question[key] = fallback;
    }
    if (!question.contains("source_number") && question.contains("number")) question["source_number"] = question["number"];
    question["origin"] = "recognized";
    question.remove("id");
    question.remove("uuid");
    return question;
}
}

QJsonObject Imports::draft(qint64 id) const {
    const auto d = findDraft(bank.db, id);
    for (const QJsonValue v : drafts(d.job)) if (v["id"].toInteger() == id) return v.toObject();
    ::fail("这道草稿已经移除");
}

QJsonArray Imports::drafts(qint64 id) const {
    auto db = bank.db;
    Transaction step(db);
    const auto fields = defaults(id);
    Query version(db, "PRAGMA data_version");
    version.next();
    const auto dataVersion = version.number(0);
    if (matches.size() > 2048 || checkedRevision != bank.revision() || checkedVersion != dataVersion) {
        matches.clear();
        checkedRevision = bank.revision();
        checkedVersion = dataVersion;
    }
    QList<Draft> rows;
    QList<QString> exact;
    QHash<QString, QList<qint64>> twins;
    Query q(db, QString(draftColumns) + " WHERE job_id = ? ORDER BY page, idx, seq, id");
    q.bind(id);
    while (q.next()) {
        auto d = row(q);
        exact << fingerprint(d.question["body"].toObject()).exact;
        twins[exact.last()] << d.id;
        rows << std::move(d);
    }
    QJsonArray out;
    std::optional<Bank::SimilarIndex> index;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto &d = rows[i];
        auto item = d.describe();
        QJsonObject results, help;
        Query states(db, "SELECT kind, status, error, result FROM draft_help WHERE draft_id = ? AND status != ''");
        states.bind(d.id);
        while (states.next()) {
            const auto kind = states.text(0);
            const auto result = read(states, 3).object();
            results[kind] = result;
            QJsonObject info{{"status", states.text(1)}, {"error", states.text(2)}};
            if (kind == "solve") info["differs"] = result["differs"].toBool(), info["note"] = result["note"].toString();
            else {
                QJsonArray figures;
                for (const QJsonValue entry : result["figures"].toArray()) {
                    auto figure = entry.toObject();
                    figure.remove("aspect");
                    figures << figure;
                }
                info["figures"] = figures;
            }
            help[kind] = info;
        }
        if (d.status == "waiting" && !d.layout["unsure"].toBool() && d.layout["unsure"].toString().trimmed().isEmpty()) {
            const auto options = fields["reading"].toObject();
            auto pending = [&](const QString &kind) {
                if (help.contains(kind) || !options[kind + "s"].toBool()) return;
                Query undone(db, "SELECT 1 FROM draft_help WHERE draft_id = ? AND kind = ? AND requested = -1");
                if (undone.bind(d.id).bind(kind).next()) return;
                QJsonObject info{{"status", "waiting"}, {"error", ""}};
                if (kind == "solve") info["differs"] = false;
                else info["figures"] = QJsonArray();
                help[kind] = info;
            };
            if (!isSolved(d)) pending("solve");
            if (options["redraws"].toBool() && !redrawOriginals(d, helpResults(db, d.id)["redraw"].toObject()).isEmpty()) pending("redraw");
        }
        const auto sort = topicsOf(d.id);
        if (!sort.isEmpty()) help["sort"] = sort;
        if (!help.isEmpty()) item["help"] = help;
        auto shown = combined(d, results);
        if (blank(shown["knowledge_points"]) && !blank(sort["topics"])) shown["knowledge_points"] = sort["topics"];
        item["question"] = shown;
        const auto &same = std::as_const(twins)[exact[i]];
        if (same.size() > 1) {
            item["level"] = "twin";
            item["twin"] = same.first() == d.id ? same[1] : same.first();
        }
        {
            auto question = withDefaults(d.question, fields);
            if (d.saved) question["id"] = d.saved;
            if (!matches.contains(d.id)) {
                if (!index && rows.size() > 8) index = bank.similarIndex();
                matches.insert(d.id, bank.similar(question, 1, index ? &*index : nullptr).at(0).toObject());
            }
            const auto match = matches.value(d.id);
            if (!match.isEmpty() && (same.size() == 1 || match["level"] == "same")) {
                item["like"] = match["id"];
                item["level"] = match["level"];
            }
        }
        out << item;
    }
    step.commit();
    return out;
}
void Imports::change(qint64 id, const QJsonObject &question, const QJsonObject &layout) {
    auto db = bank.db;
    Transaction step(db, true);
    auto d = findDraft(db, id);
    reviewable(d);
    if (!question["body"].isObject()) ::fail("题目内容应该是一个对象");
    const auto number = sourceNumber(d.question);
    const auto old = d;
    d.question = question;
    if (!d.question.contains("source_number") && !d.question.contains("number") && !number.isEmpty())
        d.question["source_number"] = number;
    d.question.remove("id");
    d.layout = layout;
    const auto edited = reconcileHelp(db, old, d);
    // AI 归的章节没动过，就还当它是 AI 的；清空了，就不再归
    if (const QJsonValue given = topicsOf(id).value("topics"); blank(old.question["knowledge_points"]) && !blank(given)) {
        if (d.question["knowledge_points"] == given) d.question.remove("knowledge_points");
        else if (blank(d.question["knowledge_points"])) dropTopics(id);
    }
    const auto changed = writeDraft(db, d, true);
    if (changed || edited) Query(db, "UPDATE draft_help SET status = 'waiting' WHERE draft_id = ? AND status = 'working'").bind(id).run();
    step.commit();
    if (changed || edited) bank.touch();
}
Imports::Ids Imports::accept(const Ids &ids, bool asPaper) {
    auto db = bank.db;
    Transaction step(db, true);
    Ids out;
    bool changed = false;
    QHash<qint64, QJsonObject> fields;
    for (auto id : ids) {
        const auto d = findDraft(db, id);
        if (d.status == "saved" && d.saved) { out << d.saved; continue; }
        reviewable(d);
        if (!fields.contains(d.job)) fields.insert(d.job, defaults(d.job));
        bool hasAi = false;
        auto question = combined(d, helpResults(db, id), &hasAi);
        if (blank(question["knowledge_points"])) question["knowledge_points"] = topicsOf(id).value("topics").toArray();
        question = withDefaults(question, fields.value(d.job));
        QJsonArray topics;
        for (auto topic : madeTopics(question["knowledge_points"].toArray(), question["subject"].toString())) topics << topic;
        question["knowledge_points"] = topics;
        auto tags = question["tags"].toArray();
        if (hasAi && !tags.contains("AI 解析")) {
            tags << "AI 解析";
            question["tags"] = tags;
        }
        if (d.saved) question["id"] = d.saved;
        qint64 saved;
        try { saved = bank.store(question, false); }
        catch (const BankError &e) { ::fail(QString("草稿 %1：%2").arg(id).arg(e.text)); }
        files.link(jobFile(db, d.job), {saved}, false);
        Query(db, "UPDATE reading_drafts SET status = 'saved', fixed = 1, question_id = ? WHERE id = ?").bind(saved).bind(id).run();
        Query(db, "UPDATE draft_help SET status = 'waiting' WHERE draft_id = ? AND status = 'working'").bind(id).run();
        out << saved;
        changed = true;
    }
    if (asPaper && !ids.isEmpty()) gather(ids, findDraft(db, ids.first()).job);
    step.commit();
    if (changed) bank.touch();
    return out;
}
void Imports::reuse(qint64 id, qint64 question) {
    bank.question(question); // 没有这道题时抛错
    auto db = bank.db;
    Transaction step(db, true);
    const auto d = findDraft(db, id);
    reviewable(d);
    files.link(jobFile(db, d.job), {question}, false);
    Query(db, "UPDATE reading_drafts SET status = 'saved', fixed = 1, question_id = ? WHERE id = ?").bind(question).bind(id).run();
    Query(db, "UPDATE draft_help SET status = 'waiting' WHERE draft_id = ? AND status = 'working'").bind(id).run();
    step.commit();
    bank.touch();
}
Imports::Ids Imports::gather(const Ids &ids) { return gather(ids, 0); }
Imports::Ids Imports::gather(const Ids &ids, qint64 wholeJob) {
    struct Item { qint64 question; QString section; int number; };
    QStringList titles;
    QHash<QString, QList<Item>> wanted;
    QHash<QString, QString> grades;
    QHash<QString, qint64> jobsByTitle;
    for (auto id : ids) {
        const auto d = findDraft(bank.db, id);
        const auto saved = d.saved;
        if (!saved) continue;
        const auto q = bank.question(saved);
        const auto where = d.job;
        if (wholeJob && where != wholeJob) ::fail("要按一份卷子一起入库");
        auto title = wholeJob && !titles.isEmpty() ? titles.first() : q["source_exam"].toString().trimmed();
        if (title.isEmpty()) title = job(where)["title"].toString();
        auto section = d.layout["section"].toString().trimmed();
        // “一、填空题（每题 4 分）”只留“填空题”
        static const QRegularExpression extra("^[一二三四五六七八九十]+[、.．]\\s*|[（(].*$");
        section.remove(extra);
        if (section.isEmpty()) section = bank.type(q["type_id"].toString())["name"].toString();
        if (!titles.contains(title)) {
            titles << title;
            jobsByTitle.insert(title, where);
        } else if (jobsByTitle.value(title) != where) jobsByTitle[title] = 0;
        grades[title] = q["grade"].toString();
        wanted[title] << Item{saved, section, q["source_number"].toString().toInt()};
    }
    Ids out;
    for (const auto &title : titles) {
        QJsonObject paper;
        if (const auto from = jobsByTitle.value(title)) {
            Query linked(bank.db, "SELECT p.id FROM reading_jobs j JOIN papers p ON p.id = j.collected_paper "
                                  "WHERE j.id = ? AND (? OR p.title = ?)");
            if (linked.bind(from).bind(wholeJob != 0).bind(title).next()) paper = bank.paper(linked.number(0));
        }
        if (paper.isEmpty()) {
            if (wholeJob) {
                Query prior(bank.db, "SELECT p.id FROM papers p JOIN paper_items i ON i.paper_id = p.id "
                                     "JOIN reading_drafts d ON d.question_id = i.question_id "
                                     "WHERE p.kind = 'collected' AND p.title = ? AND d.job_id = ? ORDER BY p.id DESC LIMIT 1");
                if (prior.bind(title).bind(wholeJob).next()) paper = bank.paper(prior.number(0));
            } else {
                Query prior(bank.db, "SELECT id FROM papers WHERE kind = 'collected' AND title = ? "
                                     "ORDER BY ifnull(updated_at, created_at) DESC, id DESC LIMIT 1");
                if (prior.bind(title).next()) paper = bank.paper(prior.number(0));
            }
        }
        if (paper.isEmpty()) paper = {{"title", title}, {"kind", "collected"}, {"grade", grades[title]}, {"sections", QJsonArray()}};
        auto sections = paper["sections"].toArray();
        QHash<qint64, int> numbers;
        for (const auto &item : wanted[title]) numbers.insert(item.question, item.number);
        auto numberOf = [&](const QJsonValue &item) {
            const auto id = item["question_id"].toInteger();
            if (!numbers.contains(id)) numbers.insert(id, bank.question(id)["source_number"].toString().toInt());
            return numbers.value(id);
        };
        bool isChanged = false;
        for (const auto &item : wanted[title]) {
            int at = -1, before = int(sections.size());
            bool isThere = false;
            for (int i = 0; i < sections.size(); ++i) {
                const auto items = sections.at(i)["items"].toArray();
                for (const QJsonValue x : items) isThere |= x["question_id"].toInteger() == item.question;
                if (sections.at(i)["title"] == item.section) at = i;
                if (!items.isEmpty() && item.number && before == sections.size() && numberOf(items.first()) > item.number) before = i;
            }
            if (isThere) continue;
            if (at < 0) sections.insert(at = before, QJsonObject{{"title", item.section}, {"items", QJsonArray()}});
            auto section = sections[at].toObject();
            auto items = section["items"].toArray();
            int place = int(items.size());
            while (place > 0 && item.number && numberOf(items[place - 1]) > item.number) --place;
            items.insert(place, QJsonObject{{"question_id", item.question}, {"score", QJsonObject()}});
            section["items"] = items;
            sections[at] = section;
            isChanged = true;
        }
        paper["sections"] = sections;
        const auto id = isChanged ? bank.savePaper(paper)["id"].toInteger() : paper["id"].toInteger();
        if (wholeJob) Query(bank.db, "UPDATE reading_jobs SET collected_paper = ? WHERE id = ?").bind(id).bind(wholeJob).run();
        out << id;
    }
    return out;
}
void Imports::mark(const Ids &ids, const QString &status) {
    auto db = bank.db;
    Transaction step(db, true);
    bool changed = false;
    for (auto id : ids) {
        const auto d = findDraft(db, id);
        if (d.status == status) continue;
        if (status == "skipped") reviewable(d);
        Query(db, "UPDATE reading_drafts SET status = ?, fixed = 1 WHERE id = ?").bind(status).bind(id).run();
        Query(db, "UPDATE draft_help SET status = 'waiting' WHERE draft_id = ? AND status = 'working'").bind(id).run();
        changed = true;
    }
    step.commit();
    if (changed) bank.touch();
}
void Imports::skip(const Ids &ids) { mark(ids, "skipped"); }
void Imports::reopen(const Ids &ids) { mark(ids, "waiting"); }

void Imports::joinPrevious(qint64 id) {
    auto db = bank.db;
    Transaction step(db, true);
    const auto d = findDraft(db, id);
    reviewable(d);
    Query q(db, QString(draftColumns) + " WHERE job_id = ? AND (page, idx, seq, id) < (?, ?, ?, ?) ORDER BY page DESC, idx DESC, seq DESC, id DESC LIMIT 1");
    if (!q.bind(d.job).bind(d.page).bind(d.idx).bind(d.seq).bind(d.id).next()) ::fail("这道草稿前面没有题");
    auto first = row(q);
    q.next();
    reviewable(first);
    if (first.saved && d.saved && first.saved != d.saved) ::fail("两道草稿已分别入库，不能合并");
    merge(bank, first, d);
    resetHelps(db, first.id);
    writeDraft(db, first, true);
    if (!first.saved && d.saved) Query(db, "UPDATE reading_drafts SET question_id = ? WHERE id = ?").bind(d.saved).bind(first.id).run();
    Query(db, "DELETE FROM reading_drafts WHERE id = ?").bind(id).run();
    step.commit();
    bank.touch();
}

namespace {
struct Vertical {
    int page;
    double top, bottom;
};
std::optional<Vertical> vertical(const QJsonObject &frame) {
    const auto rect = frame["rect"].toArray();
    const auto page = frame["page"].toInt();
    if (page < 1 || rect.size() != 4 || !rect[1].isDouble() || !rect[3].isDouble()) return {};
    const auto top = rect[1].toDouble(), bottom = rect[3].toDouble();
    if (top < 0 || top >= bottom || bottom > 1) return {};
    return Vertical{page, top, bottom};
}
QJsonObject crop(QJsonObject region, int edge, double y) {
    auto rect = region["rect"].toArray();
    rect[edge] = y;
    region["rect"] = rect;
    return region;
}
using Cut = std::pair<int, double>;
std::optional<Cut> splitLine(const QJsonObject &layout, const QJsonObject &body, int part, double fraction) {
    if (part >= 0) {
        std::optional<Cut> first;
        for (const QJsonValue v : layout["figures"].toArray()) {
            const auto frame = v.toObject();
            const auto path = figurePath(frame, body);
            if (path[0] != "parts" || path[1].toInteger() < part) continue;
            if (const auto box = vertical(frame)) {
                const Cut y{box->page, box->top};
                if (!first || y < *first) first = y;
            }
        }
        return first;
    }
    QList<Vertical> regions;
    double height = 0;
    for (const QJsonValue v : layout["regions"].toArray()) {
        if (const auto box = vertical(v.toObject())) { regions << *box; height += box->bottom - box->top; }
    }
    std::sort(regions.begin(), regions.end(), [](const auto &a, const auto &b) { return Cut(a.page, a.top) < Cut(b.page, b.top); });
    auto remaining = height * fraction;
    for (const auto &box : std::as_const(regions)) {
        if (remaining <= box.bottom - box.top) return Cut{box.page, box.top + remaining};
        remaining -= box.bottom - box.top;
    }
    return {};
}
void redistributeFigures(QJsonObject (&bodies)[2], QJsonObject (&layouts)[2], const QJsonObject &body,
                         const QJsonObject &layout, const std::optional<Cut> &line, int part, qsizetype paragraph) {
    const auto figures = body["figures"].toArray();
    QList<bool> move(figures.size(), false);
    const auto frames = layout["figures"].toArray();
    if (line) {
        QList<bool> keep(figures.size(), false);
        for (const QJsonValue v : frames) {
            const auto f = v.toObject();
            const auto path = figurePath(f, body);
            if (path[0] != "figures") continue;
            const auto i = path[1].toInteger();
            const auto box = vertical(f);
            if (box && Cut(box->page, box->top) >= *line) move[i] = true;
            else keep[i] = true;
        }
        for (qsizetype i = 0; i < move.size(); ++i) if (keep[i]) move[i] = false;
    }
    QList<qsizetype> positions;
    QJsonArray images[2], boxes[2], regions[2];
    for (qsizetype i = 0; i < figures.size(); ++i) {
        auto f = figures[i].toObject();
        const int side = move[i];
        positions << images[side].size();
        const auto at = f["at"].toInteger(-1);
        if (at >= 0 && side) f["at"] = std::max<qint64>(0, at - paragraph);
        images[side] << f;
    }
    for (const QJsonValue v : frames) {
        auto frame = v.toObject();
        auto path = figurePath(frame, body);
        const auto i = path[1].toInteger();
        int side = 0;
        if (path[0] == "figures") {
            side = move[i];
            path[1] = positions[i];
        } else if (path[0] == "parts") {
            side = part < 0 || i >= part;
            if (side && part >= 0) path[1] = i - part;
        } else side = part < 0 && !bodies[1]["options"].toArray().isEmpty();
        frame["path"] = path;
        boxes[side] << frame;
    }
    for (const QJsonValue v : layout["regions"].toArray()) {
        const auto r = v.toObject();
        const auto box = vertical(r);
        if (!line || !box || Cut(box->page, box->bottom) <= *line) regions[0] << r;
        else if (Cut(box->page, box->top) >= *line) regions[1] << r;
        else {
            regions[0] << crop(r, 3, line->second);
            regions[1] << crop(r, 1, line->second);
        }
    }
    for (int i = 0; i < 2; ++i) {
        if (body.contains("figures")) bodies[i]["figures"] = images[i];
        if (layout.contains("figures")) layouts[i]["figures"] = boxes[i];
        if (layout.contains("regions")) layouts[i]["regions"] = regions[i];
    }
}
QJsonArray slice(const QJsonArray &a, qsizetype first, qsizetype end) {
    QJsonArray out;
    for (auto i = first; i < end; ++i) out << a[i];
    return out;
}
}

qint64 Imports::split(qint64 id, int part, int at) {
    auto db = bank.db;
    Transaction step(db, true);
    auto first = findDraft(db, id);
    reviewable(first);
    resetHelps(db, id);
    auto last = first;
    last.saved = 0;
    ++last.seq;
    last.layout.remove("goesOn");
    const auto body = first.question["body"].toObject();
    validateBody(bank, first.question);
    const auto kind = body["kind"].toString();
    const auto stem = body["stem"].toString();
    QJsonObject bodies[]{body, body};
    QJsonObject layouts[]{first.layout, last.layout};
    qsizetype pos = 0;
    double fraction = 0;
    if (part >= 0) {
        const auto parts = body["parts"].toArray();
        if (kind != "solution" || part >= parts.size() || (part == 0 && stem.trimmed().isEmpty()))
            ::fail("这个小问位置不能拆成两道题");
        bodies[0]["parts"] = slice(parts, 0, part);
        bodies[1]["parts"] = slice(parts, part, parts.size());
        bodies[1]["stem"] = "";
        for (auto key : {"conditions", "condition_answers", "answer", "solution", "brief"}) bodies[1].remove(key);
    } else {
        const auto characters = stem.toUcs4();
        if (part != -1 || at <= 0 || at >= characters.size()) ::fail("拆题位置要在题干中间");
        for (int i = 0; i < at; ++i) pos += characters[i] > 0xffff ? 2 : 1;
        const auto head = stem.left(pos);
        for (const auto &m : blankMark.globalMatch(stem))
            if (m.capturedStart() < pos && pos < m.capturedEnd()) ::fail("不能从填空标记中间拆题");
        const auto tail = stem.mid(pos).trimmed();
        if (head.trimmed().isEmpty() || tail.isEmpty()) ::fail("拆开后两道题都要有题干");
        bodies[0]["stem"] = head.trimmed();
        bodies[1]["stem"] = tail;
        fraction = double(at) / characters.size();
        if (kind == "fill" || kind == "cloze" || kind == "shared_choice") {
            const auto left = head.count(blankMark), right = tail.count(blankMark);
            const QString key = kind == "fill" ? "blanks" : kind == "cloze" ? "items" : "answers";
            const auto items = body[key].toArray();
            if (body.contains(key) && !body[key].isNull()) {
                bodies[0][key] = slice(items, 0, std::min(left, items.size()));
                bodies[1][key] = slice(items, std::min(left, items.size()), items.size());
            }
            for (int i = 0; i < 2; ++i) bodies[i]["stem"] = numbered(bodies[i]["stem"].toString());
            for (int i = 0; i < 2; ++i) if (!(i ? right : left)) {
                bodies[i]["kind"] = "solution";
                bodies[i].remove(key);
                bodies[i].remove("options");
                (i ? last : first).question["type_id"] = "solution";
            }
        } else {
            for (auto key : {"options", "answer", "statements", "children", "audio", "parts", "conditions",
                             "condition_answers", "sample", "answer_area"}) bodies[0].remove(key);
            bodies[0]["kind"] = "solution";
            if (kind != "solution") first.question["type_id"] = "solution";
        }
        bodies[0].remove("solution");
        bodies[0].remove("brief");
    }
    const auto line = splitLine(first.layout, body, part, fraction);
    redistributeFigures(bodies, layouts, body, first.layout, line, part, stem.left(pos).count("\n\n"));
    first.question["body"] = bodies[0];
    last.question["body"] = bodies[1];
    first.layout = layouts[0];
    last.layout = layouts[1];
    for (const auto &d : {first, last}) {
        validateBody(bank, d.question);
        const auto content = d.question["body"].toObject();
        for (const QJsonValue v : d.layout["figures"].toArray()) figurePath(v.toObject(), content);
    }
    Query(db, "UPDATE reading_drafts SET seq = seq + 1 WHERE job_id = ? AND page = ? AND idx = ? AND seq >= ?")
        .bind(first.job).bind(first.page).bind(first.idx).bind(last.seq).run();
    writeDraft(db, first, true);
    const auto other = insertDraft(db, last, true);
    step.commit();
    bank.touch();
    return other;
}

QList<Imports::Help> Imports::helps(int limit, bool withPictures) const {
    if (limit <= 0) return {};
    Query q(bank.db, QString(R"(
SELECT d.id, k.kind, j.id, coalesce(h.requested, 0), h.result FROM reading_drafts d
JOIN reading_jobs j ON j.id = d.job_id
CROSS JOIN (SELECT 'solve' AS kind UNION ALL SELECT 'redraw') k
LEFT JOIN draft_help h ON h.draft_id = d.id AND h.kind = k.kind
WHERE coalesce(nullif(h.status, ''), 'waiting') = 'waiting' AND )") + helpReady + " AND " + helpAllowed +
        " ORDER BY coalesce(h.requested, 0) DESC, j.id, d.page, d.idx, d.seq, d.id, k.kind DESC");
    QList<Help> out;
    while (q.next()) {
        const Help next{q.number(0), q.text(1), q.number(2)};
        if (next.kind == "redraw") {
            const auto figures = redrawOriginals(findDraft(bank.db, next.draft), read(q, 4).object());
            if (figures.isEmpty() ? q.number(3) != 1 : !withPictures) continue;
        } else {
            const auto d = findDraft(bank.db, next.draft);
            if (q.number(3) != 1 && isSolved(d)) continue;
            if (!withPictures && !originals(d).isEmpty()) continue;
        }
        out << next;
        if (out.size() == limit) break;
    }
    return out;
}
void Imports::want(const Ids &ids, const QString &kind) {
    checkHelpKind(kind);
    auto db = bank.db;
    Transaction step(db, true);
    for (auto id : ids) {
        reviewable(findDraft(db, id));
        Query(db, "INSERT INTO draft_help(draft_id, kind, status, requested) VALUES (?, ?, 'waiting', 1) "
                  "ON CONFLICT(draft_id, kind) DO UPDATE SET status = 'waiting', requested = 1, error = ''")
            .bind(id).bind(kind).run();
    }
    step.commit();
    if (!ids.isEmpty()) bank.touch();
}
void Imports::setHelping(Help &help) {
    checkHelpKind(help.kind);
    auto db = bank.db;
    Transaction step(db, true);
    Query ready(db, QString(R"(
SELECT j.id FROM reading_drafts d JOIN reading_jobs j ON j.id = d.job_id
CROSS JOIN (SELECT ? AS kind) k
LEFT JOIN draft_help h ON h.draft_id = d.id AND h.kind = k.kind
WHERE d.id = ? AND coalesce(nullif(h.status, ''), 'waiting') = 'waiting' AND )") + helpReady + " AND " + helpAllowed);
    if (!ready.bind(help.kind).bind(help.draft).next()) ::fail("这件事不在草稿帮手的待办里");
    const auto job = ready.number(0);
    ready.next();
    Query q(db, "INSERT INTO draft_help(draft_id, kind, status, ticket) VALUES (?, ?, 'working', 1) "
                "ON CONFLICT(draft_id, kind) DO UPDATE SET status = 'working', ticket = ticket + 1, error = '' RETURNING ticket");
    q.bind(help.draft).bind(help.kind).next();
    const auto ticket = q.number(0);
    q.next();
    step.commit();
    help.job = job;
    help.ticket = ticket;
    bank.touch();
}
bool Imports::isHelping(const Help &help) const {
    Query q(bank.db, QString(R"(
SELECT 1 FROM draft_help h JOIN reading_drafts d ON d.id = h.draft_id
JOIN reading_jobs j ON j.id = d.job_id CROSS JOIN (SELECT ? AS kind) k
WHERE h.draft_id = ? AND h.kind = k.kind AND h.ticket = ? AND h.status = 'working' AND )") +
        helpReady + " AND " + helpAllowed);
    return q.bind(help.kind).bind(help.draft).bind(help.ticket).next();
}
void Imports::releaseHelp(const Help &help) {
    if (Query(bank.db, "UPDATE draft_help SET status = 'waiting' WHERE draft_id = ? AND kind = ? AND ticket = ? AND status = 'working'")
            .bind(help.draft).bind(help.kind).bind(help.ticket).run()) bank.touch();
}
void Imports::helped(const Help &help, const QJsonObject &result) {
    auto db = bank.db;
    Transaction step(db, true);
    if (!isHelping(help)) return;
    const auto d = findDraft(db, help.draft);
    QJsonObject saved;
    if (help.kind == "solve") {
        QJsonArray edits;
        saved = helpResults(db, help.draft)["solve"].toObject();
        solveEdits(edits, d.question["body"].toObject(), result, saved["locked"].toArray());
        saved["edits"] = edits;
        saved["differs"] = result["differs"].toBool();
        saved["note"] = result["note"].toString();
    } else {
        saved = helpResults(db, help.draft)["redraw"].toObject();
        QJsonArray entries;
        for (const QJsonValue original : redrawOriginals(d, saved)) {
            for (const QJsonValue entry : result["figures"].toArray()) {
                if (entry["path"] == original["path"] && entry["original"] == original["original"]) {
                    entries << entry;
                    break;
                }
            }
        }
        saved["figures"] = entries;
    }
    auto question = combined(d, {{help.kind, saved}});
    validateBody(bank, question);
    Query(db, "UPDATE draft_help SET status = 'done', result = ? WHERE draft_id = ? AND kind = ?")
        .bind(json(QJsonDocument(saved))).bind(help.draft).bind(help.kind).run();
    step.commit();
    bank.touch();
}
void Imports::helpFailed(const Help &help, const QString &why) {
    auto db = bank.db;
    Transaction step(db, true);
    if (!isHelping(help)) return;
    Query(db, "UPDATE draft_help SET status = 'failed', error = ? WHERE draft_id = ? AND kind = ?")
        .bind(why).bind(help.draft).bind(help.kind).run();
    step.commit();
    bank.touch();
}
void Imports::undoHelp(qint64 id, const QString &kind) {
    checkHelpKind(kind);
    reviewable(findDraft(bank.db, id));
    Query(bank.db, "INSERT INTO draft_help(draft_id, kind, status, requested) VALUES (?, ?, '', -1) "
                   "ON CONFLICT(draft_id, kind) DO UPDATE SET status = '', requested = -1, error = '', "
                   "result = json_remove(result, '$.edits', '$.differs', '$.note', '$.figures')")
        .bind(id).bind(kind).run();
    bank.touch();
}
QJsonObject Imports::helpDraft(const Help &help) const {
    const auto d = findDraft(bank.db, help.draft);
    auto out = d.describe();
    out["figures"] = help.kind == "redraw" ? redrawOriginals(d, helpResults(bank.db, d.id)["redraw"].toObject()) : originals(d);
    return out;
}
