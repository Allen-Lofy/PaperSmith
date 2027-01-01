// 给识别出来的题归章节：谁来归（AI）在界面那边，这里管哪些题要归、收到的结果怎么用
#include "Imports.h"
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QRegularExpression>

namespace {
constexpr int mostTopics = 3, deepest = 4;
QString json(const QJsonArray &a) { return QString::fromUtf8(QJsonDocument(a).toJson(QJsonDocument::Compact)); }
QJsonObject object(const Query &q, int col) { return QJsonDocument::fromJson(q.bytes(col)).object(); }
QJsonArray array(const Query &q, int col) { return QJsonDocument::fromJson(q.bytes(col)).array(); }

// 待校对的，和已经入库、还没有章节的。暂停的卷子、还没认完的卷子先不归
constexpr auto sortable = R"(
 j.paused = 0 AND NOT EXISTS (SELECT 1 FROM reading_pages p WHERE p.job_id = j.id AND p.status IN ('waiting', 'reading'))
 AND (d.status = 'waiting' OR (d.status = 'saved' AND EXISTS (SELECT 1 FROM questions q WHERE q.id = d.question_id AND q.deleted_at IS NULL)
      AND NOT EXISTS (SELECT 1 FROM question_knowledge_points k WHERE k.question_id = d.question_id)))
 AND (t.requested = 1 OR (coalesce(t.requested, 0) = 0 AND coalesce(json_extract(j.defaults, '$.reading.sorts'), '') IN ('known', 'new')
      AND coalesce(json_array_length(d.question, '$.knowledge_points'), 0) = 0))
)";

/// 比名字时不管空格、标点和“的”“与”“和”，免得同一个意思建出两个
QString plainName(const QString &name) {
    static const QRegularExpression noise(R"([\s\p{P}的与和及、]+)");
    return name.normalized(QString::NormalizationForm_KC).remove(noise).toCaseFolded();
}
/// 课本目录里的每一节，从上到下的名字。名字重复的不要
QHash<QString, QStringList> textbook(const QString &subject) {
    QHash<QString, QStringList> out;
    QSet<QString> twice;
    const std::function<void(const QJsonArray &, const QStringList &)> add = [&](const QJsonArray &list, const QStringList &above) {
        for (const QJsonValue t : list) {
            const auto path = above + QStringList(t.isString() ? t.toString() : t["name"].toString());
            const auto key = plainName(path.last());
            if (out.contains(key)) twice << key; else out.insert(key, path);
            add(t["topics"].toArray(), path);
        }
    };
    for (const auto &name : QDir(":/bank/outlines").entryList()) {
        QFile f(":/bank/outlines/" + name);
        if (!f.open(QFile::ReadOnly)) continue;
        const auto outline = QJsonDocument::fromJson(f.readAll()).object();
        if (outline["subject"] == subject) add(outline["topics"].toArray(), {});
    }
    for (const auto &key : std::as_const(twice)) out.remove(key);
    return out;
}
/// 一个学科的章节，一次读进来
struct Topics {
    struct Topic { qint64 parent; QString name; };
    QHash<qint64, Topic> all;
    QHash<QString, QList<qint64>> named;
    Topics(const Bank &bank, const QString &subject) {
        for (const QJsonValue t : bank.topics(subject)) {
            const auto id = t["id"].toInteger();
            all.insert(id, {t["parent_id"].toInteger(), t["name"].toString()});
            named[plainName(t["name"].toString())] << id;
        }
    }
    QList<qint64> line(qint64 id) const {
        QList<qint64> out;
        for (; id && all.contains(id) && !out.contains(id); id = all[id].parent) out.prepend(id);
        return out;
    }
    QStringList names(qint64 id) const {
        QStringList out;
        for (auto i : line(id)) out << all[i].name;
        return out;
    }
};
}

QList<Imports::Sorting> Imports::takeSortings(int count, int size) {
    QList<Sorting> out;
    if (count <= 0 || size <= 0) return out;
    auto db = bank.db;
    Transaction step(db, true);
    // 一份卷子同时只归一批，后一批才看得见前一批打算新建的
    Query jobs(db, QString("SELECT DISTINCT j.id FROM reading_drafts d JOIN reading_jobs j ON j.id = d.job_id LEFT JOIN draft_topics t ON t.draft_id = d.id "
                           "WHERE coalesce(nullif(t.status, ''), 'waiting') = 'waiting' AND ") + sortable +
                   " AND NOT EXISTS (SELECT 1 FROM draft_topics w JOIN reading_drafts o ON o.id = w.draft_id WHERE o.job_id = j.id AND w.status = 'working') ORDER BY j.id");
    Ids found;
    while (jobs.next()) found << jobs.number(0);
    for (auto job : std::as_const(found)) {
        if (out.size() == count) break;
        const auto fields = defaults(job);
        Sorting next{job, fields["subject"].toString(), fields["reading"]["sorts"] == "new"};
        // 没有章节可以归，又不许新建：等装上章节再说
        if (next.subject.isEmpty() || (!next.adds && bank.topics(next.subject).isEmpty())) continue;
        Query q(db, QString("SELECT d.id FROM reading_drafts d JOIN reading_jobs j ON j.id = d.job_id LEFT JOIN draft_topics t ON t.draft_id = d.id "
                            "WHERE j.id = ? AND coalesce(nullif(t.status, ''), 'waiting') = 'waiting' AND ") + sortable + " ORDER BY d.page, d.idx, d.seq, d.id LIMIT ?");
        q.bind(job).bind(size);
        while (q.next()) next.drafts << q.number(0);
        Query ticket(db, "SELECT coalesce(max(ticket), 0) + 1 FROM draft_topics");
        ticket.next();
        next.ticket = ticket.number(0);
        for (auto id : std::as_const(next.drafts))
            Query(db, "INSERT INTO draft_topics(draft_id, status, ticket) VALUES (?, 'working', ?) "
                      "ON CONFLICT(draft_id) DO UPDATE SET status = 'working', error = '', ticket = excluded.ticket").bind(id).bind(next.ticket).run();
        out << next;
    }
    step.commit();
    if (!out.isEmpty()) bank.touch();
    return out;
}
bool Imports::isSorting(const Sorting &s) const {
    Query q(bank.db, "SELECT 1 FROM draft_topics t JOIN reading_drafts d ON d.id = t.draft_id JOIN reading_jobs j ON j.id = d.job_id "
                     "WHERE d.job_id = ? AND t.ticket = ? AND t.status = 'working' AND j.paused = 0");
    return q.bind(s.job).bind(s.ticket).next();
}
bool Imports::wantsTopics(qint64 job) const {
    const auto fields = defaults(job);
    return fields["reading"]["sorts"] == "known" && bank.topics(fields["subject"].toString()).isEmpty();
}
QJsonArray Imports::sortingQuestions(const Sorting &s) const {
    QJsonArray out;
    for (auto id : s.drafts) {
        Query q(bank.db, "SELECT question FROM reading_drafts WHERE id = ?");
        if (q.bind(id).next()) out << object(q, 0);
        else out << QJsonObject();
    }
    return out;
}
QList<QStringList> Imports::plannedTopics(qint64 job) const {
    QList<QStringList> out;
    Query q(bank.db, "SELECT t.result FROM draft_topics t JOIN reading_drafts d ON d.id = t.draft_id WHERE d.job_id = ? AND t.status = 'done' AND d.status != 'skipped' ORDER BY d.page, d.idx, d.seq");
    q.bind(job);
    while (q.next()) for (const QJsonValue t : array(q, 0)) {
        QStringList path;
        for (const QJsonValue name : t.toArray()) path << name.toString();
        if (!path.isEmpty() && !out.contains(path)) out << path;
    }
    return out;
}

/// 课本里有的，照课本补全上级，以后装上目录就对得上；上级在题库里挂在别处的，跟着题库的。
/// 收拾别人给的归类：不存在的编号去掉；新写的路径，已经有的换成编号，名字只差标点的也算已有；上级下级都写了的只留下级
QJsonArray Imports::tidiedTopics(const QJsonArray &given, const QString &subject, bool adds, const QList<QStringList> &planned) const {
    const Topics topics(bank, subject);
    const auto book = adds ? textbook(subject) : QHash<QString, QStringList>();
    Bank::Ids known;
    QList<QStringList> fresh;
    for (const QJsonValue v : given) {
        if (!v.isArray()) { if (const auto id = v.toInteger(); topics.all.contains(id) && !known.contains(id)) known << id; continue; }
        QStringList path;
        for (const QJsonValue n : v.toArray()) if (const auto name = n.toString().simplified(); !name.isEmpty()) path << name;
        if (path.isEmpty() || path.size() > deepest || std::any_of(path.begin(), path.end(), [](const auto &n) { return n.size() > 30; })) continue;
        // 顺着已有的往下走，走到哪算哪
        qint64 at = 0;
        qsizetype deep = 0;
        for (; deep < path.size(); ++deep) {
            const auto same = topics.named.value(plainName(path[deep]));
            const auto next = std::find_if(same.begin(), same.end(), [&](auto id) { return topics.all[id].parent == at; });
            if (next == same.end()) break;
            at = *next;
        }
        const auto last = topics.named.value(plainName(path.last()));
        if (deep < path.size() && last.size() == 1) at = last.first(), deep = path.size();
        if (deep == path.size()) { if (!known.contains(at)) known << at; continue; }
        if (!adds) continue;
        path = topics.names(at) + path.mid(deep);
        if (const auto full = book.value(plainName(path.last())); !full.isEmpty()) path = full;
        for (auto k = path.size() - 2; k >= 0; --k)
            if (const auto same = topics.named.value(plainName(path[k])); same.size() == 1) { path = topics.names(same.first()) + path.mid(k + 1); break; }
        for (const auto &p : planned) if (plainName(p.last()) == plainName(path.last())) { path = p; break; }
        if (!fresh.contains(path)) fresh << path;
    }
    QJsonArray out;
    for (auto id : std::as_const(known)) {
        const bool isAbove = std::any_of(known.begin(), known.end(), [&](auto other) { return other != id && topics.line(other).contains(id); }) ||
            std::any_of(fresh.begin(), fresh.end(), [&](const auto &p) { const auto mine = topics.names(id); return p.mid(0, mine.size()) == mine; });
        if (!isAbove && out.size() < mostTopics) out << id;
    }
    for (const auto &p : std::as_const(fresh)) {
        const bool isAbove = std::any_of(fresh.begin(), fresh.end(), [&](const auto &o) { return o.size() > p.size() && o.mid(0, p.size()) == p; });
        if (!isAbove && out.size() < mostTopics) out << QJsonValue(QJsonArray::fromStringList(p));
    }
    return out;
}
/// 入库时才真的新建。中间被删掉的章节跳过
Bank::Ids Imports::madeTopics(const QJsonArray &topics, const QString &subject) {
    Ids out;
    for (const QJsonValue v : topics) {
        qint64 id = v.toInteger();
        if (v.isArray()) {
            QStringList path;
            for (const QJsonValue n : v.toArray()) path << n.toString();
            id = bank.topicAt(subject, path);
        } else {
            Query q(bank.db, "SELECT 1 FROM knowledge_points WHERE id = ?");
            if (!q.bind(id).next()) continue;
        }
        if (!out.contains(id)) out << id;
    }
    return out;
}

bool Imports::sorted(const Sorting &s, const QList<QJsonArray> &answers) {
    auto db = bank.db;
    Transaction step(db, true);
    if (!isSorting(s)) return false;
    auto planned = plannedTopics(s.job);
    bool isSaved = false;
    for (qsizetype i = 0; i < s.drafts.size(); ++i) {
        const auto id = s.drafts[i];
        Query q(db, "SELECT d.status, d.question_id FROM draft_topics t JOIN reading_drafts d ON d.id = t.draft_id WHERE t.draft_id = ? AND t.ticket = ? AND t.status = 'working'");
        if (!q.bind(id).bind(s.ticket).next()) continue;
        const auto result = tidiedTopics(answers.value(i), s.subject, s.adds, planned);
        for (const QJsonValue t : result) if (t.isArray()) {
            QStringList path;
            for (const QJsonValue n : t.toArray()) path << n.toString();
            if (!planned.contains(path)) planned << path;
        }
        // 等的时候已经入库了：直接补到题上，老师自己归过的不动
        if (const auto question = q.number(1); q.text(0) == "saved" && question) {
            Query own(db, "SELECT 1 FROM question_knowledge_points WHERE question_id = ?");
            if (!own.bind(question).next()) for (auto topic : madeTopics(result, s.subject)) { bank.setTopic({question}, topic, true); isSaved = true; }
        }
        Query(db, "UPDATE draft_topics SET status = 'done', requested = 0, result = ? WHERE draft_id = ?").bind(json(result)).bind(id).run();
    }
    step.commit();
    bank.touch();
    return isSaved;
}
void Imports::sortingFailed(const Sorting &s, const QString &why) {
    Query(bank.db, "UPDATE draft_topics SET status = 'failed', requested = 0, error = ? WHERE ticket = ? AND status = 'working'").bind(why).bind(s.ticket).run();
    bank.touch();
}
void Imports::releaseSorting(const Sorting &s) {
    Query(bank.db, "UPDATE draft_topics SET status = 'waiting' WHERE ticket = ? AND status = 'working'").bind(s.ticket).run();
    bank.touch();
}
void Imports::wantTopics(const Ids &ids) {
    Transaction step(bank.db, true);
    for (auto id : ids)
        Query(bank.db, "INSERT INTO draft_topics(draft_id, status, requested) VALUES (?, 'waiting', 1) "
                       "ON CONFLICT(draft_id) DO UPDATE SET status = 'waiting', requested = 1, error = '', result = '[]'").bind(id).run();
    step.commit();
    if (!ids.isEmpty()) bank.touch();
}
void Imports::dropTopics(qint64 id) {
    Query(bank.db, "INSERT INTO draft_topics(draft_id, status, requested) VALUES (?, '', -1) "
                   "ON CONFLICT(draft_id) DO UPDATE SET status = '', requested = -1, error = '', result = '[]'").bind(id).run();
    bank.touch();
}
QJsonObject Imports::topicsOf(qint64 id) const {
    Query q(bank.db, QString("SELECT coalesce(t.status, ''), coalesce(t.error, ''), coalesce(t.result, '[]'), coalesce(t.requested, 0), (") + sortable +
                     ") FROM reading_drafts d JOIN reading_jobs j ON j.id = d.job_id LEFT JOIN draft_topics t ON t.draft_id = d.id WHERE d.id = ?");
    if (!q.bind(id).next()) return {};
    auto status = q.text(0);
    if (status.isEmpty() && q.number(4)) status = "waiting";
    if (status.isEmpty()) return {};
    return {{"status", status}, {"error", q.text(1)}, {"topics", array(q, 2)}};
}
