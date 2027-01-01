#include "TopicSorter.h"
#include "QueueRetry.h"
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QPointer>
#include <QRegularExpression>

namespace {
/// 同时问几份卷子，一次问几道
constexpr int together = 3, atOnce = 15;
QString text(const QString &path) { QFile f(path); return f.open(QFile::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString(); }

void plainLines(QStringList &out, const QJsonObject &body) {
    if (const auto s = body["stem"].toString().trimmed(); !s.isEmpty()) out << s;
    QStringList options;
    for (const QJsonValue o : body["options"].toArray()) if (const auto t = o["text"].toString().trimmed(); !t.isEmpty()) options << o["label"].toString() + ". " + t;
    if (!options.isEmpty()) out << options.join("　");
    for (auto key : {"statements", "conditions"}) for (const QJsonValue s : body[key].toArray()) if (s.isString()) out << s.toString(); else if (!s["text"].toString().isEmpty()) out << s["text"].toString();
    for (auto key : {"parts", "children", "items"}) for (const QJsonValue p : body[key].toArray()) plainLines(out, p.toObject());
}
QString plainText(const QJsonObject &question) {
    static const QRegularExpression picture(R"(!\[[^\]]*\]\([^)]*\))"), blank(R"(\{\{blank:\s*\d+\s*\}\})");
    const auto body = question["body"].toObject();
    QStringList out;
    plainLines(out, body);
    auto all = out.join("\n").replace(picture, "（图）").replace(blank, "____").left(1500);
    // 用什么方法做的，解析里才看得出来
    if (const auto solution = body["solution"].toString().trimmed(); !solution.isEmpty()) all += "\n解析：" + QString(solution).replace(picture, "（图）").left(300);
    return all;
}
void outline(QStringList &out, const QHash<qint64, QList<QJsonObject>> &order, qint64 parent, int depth) {
    for (const auto &t : order.value(parent)) {
        const auto id = t["id"].toInteger();
        out << QString(depth * 2, ' ') + QString::number(id) + " " + t["name"].toString();
        outline(out, order, id, depth + 1);
    }
}
void names(QStringList &out, const QJsonArray &topics, int depth) {
    for (const QJsonValue t : topics) {
        out << QString(depth * 2, ' ') + (t.isString() ? t.toString() : t["name"].toString());
        names(out, t["topics"].toArray(), depth + 1);
    }
}
}

TopicSorter::TopicSorter(Bank &bank, Imports &imports, QObject *parent) : QObject(parent), bank(bank), imports(imports) {
    cooldown.setSingleShot(true);
    connect(&cooldown, &QTimer::timeout, this, &TopicSorter::schedule);
}
TopicSorter::~TopicSorter() { release([](const auto &) { return true; }); }

void TopicSorter::release(const std::function<bool(const Imports::Sorting &)> &select) {
    for (auto it = active.begin(); it != active.end();) {
        if (!select(it->second.sorting)) { ++it; continue; }
        const auto sorting = it->second.sorting;
        it = active.erase(it);
        try { imports.releaseSorting(sorting); } catch (const BankError &e) { trouble = e.text; }
    }
}
void TopicSorter::stop(qint64 job) { release([job](const auto &s) { return s.job == job; }); }
void TopicSorter::setSettings(const Ai::Settings &next) {
    release([](const auto &) { return true; });
    cooldown.stop();
    settings = next;
    wake();
}
void TopicSorter::wake() { trouble.clear(); schedule(); }
void TopicSorter::schedule() {
    if (scheduled) return;
    scheduled = true;
    QTimer::singleShot(0, this, [this] {
        scheduled = false;
        if (!trouble.isEmpty() || cooldown.isActive()) return;
        try { fill(); } catch (const BankError &e) { halt(e.text); }
    });
}
void TopicSorter::halt(const QString &error) {
    release([](const auto &) { return true; });
    trouble = error;
    emit changed(0, false);
}
void TopicSorter::fill() {
    // 暂停了、拿掉了的不再等
    release([this](const auto &s) { return !imports.isSorting(s); });
    for (const auto &next : imports.takeSortings(together - running(), atOnce)) {
        active[next.ticket].sorting = next;
        emit changed(next.job, false);
    }
    if (active.empty()) return;
    if (!askHook) if (const auto error = QueueRetry::settingsProblem(settings, false); !error.isEmpty()) return halt(error);
    QList<qint64> ready;
    for (const auto &[ticket, work] : active) if (!work.isAsking) ready << ticket;
    for (auto ticket : ready) if (active.contains(ticket)) ask(ticket);
}

QString TopicSorter::message(const Imports::Sorting &s) const {
    QHash<qint64, QList<QJsonObject>> order;
    for (const QJsonValue t : bank.topics(s.subject)) order[t["parent_id"].toInteger()] << t.toObject();
    QStringList known, reference, questions;
    outline(known, order, 0, 0);
    if (s.adds) {
        for (const auto &path : imports.plannedTopics(s.job)) known << "（前面的题要新建）" + path.join(" › ");
        // 课本的目录给它照着起名字，免得和以后装上的目录对不上
        for (const auto &name : QDir(":/bank/outlines").entryList()) {
            const auto o = QJsonDocument::fromJson(text(":/bank/outlines/" + name).toUtf8()).object();
            if (o["subject"] == s.subject) { names(reference, o["topics"].toArray(), 0); break; }
        }
    }
    const auto given = imports.sortingQuestions(s);
    for (qsizetype i = 0; i < given.size(); ++i) questions << QString("【%1】%2").arg(i + 1).arg(plainText(given[i].toObject()));
    const QString rules = s.adds
        ? "5. 先在已有的章节里找，有合适的就写编号。没有合适的才新建：topics 里写从上到下的名字，例如 [\"函数\", \"函数的概念与性质\", \"函数的单调性与最值\"]。上级已经有的照抄它的名字，不要另建一个意思一样的；前面的题要新建的也照抄。\n"
          "6. 新建的名字照课本的章节、小节起，最多四层。不要拿题型、方法、难度、试卷名当章节，不要一道题建一个。"
        : "5. 只能写已有章节的编号，不能自己编。哪个都不合适，topics 写空的 []。";
    auto out = text(":/sorting.txt");
    // 题目放最后换，免得题目里的字被当成记号
    return out.replace("{SUBJECT}", s.subject).replace("{RULES}", rules).replace("{TOPICS}", known.isEmpty() ? "（还没有）" : known.join("\n"))
        .replace("{REFERENCE}", reference.isEmpty() ? "" : "\n课本的目录，新建时照它的名字和上下级（不是编号，也不用全建）：\n" + reference.join("\n") + "\n")
        .replace("{EXAMPLE}", s.adds ? "[\"上级的名字\", \"要新建的名字\"]" : "7, 31").replace("{QUESTIONS}", questions.join("\n\n"));
}

bool TopicSorter::read(const QString &answer, qsizetype count, QList<QJsonArray> &out) {
    out = QList<QJsonArray>(count);
    if (answer.size() > 200000) return false;
    const auto from = answer.indexOf('{'), to = answer.lastIndexOf('}');
    const auto list = QJsonDocument::fromJson(answer.mid(from, to - from + 1).toUtf8()).object()["questions"].toArray();
    QSet<qint64> seen;
    for (const QJsonValue q : list) {
        const auto n = q["n"].isString() ? q["n"].toString().toLongLong() : q["n"].toInteger();
        if (n < 1 || n > count || seen.contains(n) || !q["topics"].isArray()) continue;
        seen << n;
        auto topics = q["topics"].toArray();
        // 一条路径没有再套一层的，也认
        if (topics.size() > 1 && std::all_of(topics.begin(), topics.end(), [](const QJsonValue &v) { return v.isString() && v.toString().toLongLong() == 0; })) topics = {QJsonValue(topics)};
        for (qsizetype i = 0; i < topics.size(); ++i) if (topics.at(i).isString()) {
            const auto s = topics.at(i).toString();
            bool isNumber = false;
            const auto id = s.toLongLong(&isNumber);
            if (isNumber) topics[i] = id;
            else topics[i] = QJsonArray::fromStringList(s.split(QRegularExpression("\\s*[›>/]\\s*"), Qt::SkipEmptyParts));
        }
        out[n - 1] = topics;
    }
    return seen.size() == count;
}

void TopicSorter::ask(qint64 ticket) {
    auto &work = active[ticket];
    work.isAsking = true;
    const auto prompt = message(work.sorting);
    QPointer<TopicSorter> self(this);
    const Done done = [self, ticket, prompt](const Ai::Answer &answer) {
        if (watch) watch(prompt, answer.error + answer.text);
        if (self) QMetaObject::invokeMethod(self, [self, ticket, answer] { if (self) self->received(ticket, answer); }, Qt::QueuedConnection);
    };
    if (askHook) work.fake = askHook(prompt, done);
    else work.real = Ai::ask(settings, prompt, {}, true, this, done);
}
void TopicSorter::received(qint64 ticket, const Ai::Answer &answer) {
    const auto it = active.find(ticket);
    if (it == active.end() || !it->second.isAsking) return;
    auto &work = it->second;
    work.isAsking = false;
    work.fake.reset();
    work.real.reset();
    try {
        if (!answer.error.isEmpty() && answer.isService) {
            if (!QueueRetry::wait(cooldown, work.retries, answer.canRetry, answer.seconds)) halt(answer.error);
            return;
        }
        const auto sorting = work.sorting;
        QList<QJsonArray> topics;
        if (!answer.error.isEmpty() || !read(answer.text, sorting.drafts.size(), topics)) {
            if (work.badReplies++ == 0) return schedule();
            active.erase(it);
            imports.sortingFailed(sorting, answer.error.isEmpty() ? "回答看不懂" : answer.error);
            emit changed(sorting.job, false);
            return schedule();
        }
        active.erase(it);
        const bool savedToo = imports.sorted(sorting, topics);
        emit changed(sorting.job, savedToo);
        schedule();
    } catch (const BankError &e) { halt(e.text); }
}
