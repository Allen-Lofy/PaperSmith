#include "QuestionSolver.h"
#include "Bank.h"
#include "Core.h"
#include "DraftHelper.h"
#include "QueueRetry.h"
#include "Reply.h"
#include "Solving.h"
#include <QJsonDocument>
#include <QPointer>
#include <QRegularExpression>
#include <algorithm>

/// 同时问几道
static constexpr int together = 3;
static QString text(const QJsonObject &o) { return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact)); }

struct QuestionSolver::Job {
    quint64 ticket = 0;
    std::weak_ptr<Core> core;
    /// 这道题在文档里的编号；name 是“第 3 题”
    QString id, name;
    /// 开始时的题目，写好以后看题目有没有改过
    QJsonObject asked;
    Ai::Settings settings;
    Solving solving;
    QList<QImage> pictures;
    QJsonObject result;
    bool isAsking = false, isReady = false;
    int badReplies = 0, retries = 0;
    QTimer wait;
    std::unique_ptr<Web::Request> request;
};

/// 题干和选项，不算答案和解析
static QJsonObject stemOf(const QJsonObject &q) { return {{"stem", q["stem"]}, {"options", q["options"]}}; }

QuestionSolver::QuestionSolver(QObject *parent) : QObject(parent) {}
QuestionSolver::~QuestionSolver() = default;
QuestionSolver::Job *QuestionSolver::find(quint64 ticket) const {
    const auto it = std::find_if(jobs.begin(), jobs.end(), [&](const auto &j) { return j->ticket == ticket; });
    return it == jobs.end() ? nullptr : it->get();
}
QString QuestionSolver::progress() const {
    if (jobs.empty()) return {};
    return jobs.size() == 1 ? "AI 正在写" + jobs.front()->name + "的解析" : QString("AI 正在写解析，还有 %1 道").arg(jobs.size());
}
void QuestionSolver::stop() {
    if (jobs.empty()) return;
    jobs.clear();
    emit changed();
}

int QuestionSolver::start(const std::shared_ptr<Core> &core, const Ai::Settings &settings, QString *why) {
    auto because = [&](const QString &text) { if (why) *why = text; };
    const auto found = QJsonDocument::fromJson(core->query("question.asked")).object();
    const auto ids = found["ids"].toArray();
    const auto harvest = found["harvest"].toObject();
    const auto questions = harvest["questions"].toArray();
    if (ids.isEmpty() || ids.size() != questions.size()) return because("先把光标放在一道题里"), 0;
    int count = 0;
    for (qsizetype i = 0; i < ids.size(); ++i) {
        const auto id = ids[i].toString();
        const auto q = questions[i].toObject();
        if (std::any_of(jobs.begin(), jobs.end(), [&](const auto &j) { return j->id == id; })) { because("这道题正在写"); continue; }
        const auto one = questionFrom(q, builtInType);
        auto body = one["body"].toObject();
        static const QRegularExpression nothing("[\\s　（）()]|（多选）|\\{\\{blank:\\d+\\}\\}|[。.]");
        if (body["stem"].toString().remove(nothing).isEmpty()) { because("题干还空着，先把题目写好"); continue; }
        if (!q["answer"].toString().trimmed().isEmpty() && !q["solution"].toString().trimmed().isEmpty()) { because("这道题已经有答案和解析了。想重写就先删掉"); continue; }
        // 选项里的图放回文字里，和题干的图一起编号
        auto options = body["options"].toArray();
        for (qsizetype k = 0; k < options.size(); ++k) {
            auto o = options[k].toObject();
            if (o.contains("figure")) o["text"] = "![](asset:" + o["figure"].toString() + ")" + o["text"].toString();
            options[k] = o;
        }
        if (!options.isEmpty()) body["options"] = options;

        auto job = std::make_unique<Job>();
        job->ticket = ++sequence;
        job->core = core;
        job->id = id;
        job->name = QString("第 %1 题").arg(q["number"].toInt());
        job->asked = stemOf(q);
        job->settings = settings;
        job->solving.body = body;
        job->solving.type = builtInType(one["type_id"].toString());
        auto shown = text(DraftAnswers::question(body, {}));
        static const QRegularExpression picture(R"(!\[[^\]]*\]\(asset:([^)]+)\))");
        bool isWhole = true;
        for (auto m = picture.match(shown); m.hasMatch(); m = picture.match(shown)) {
            const auto bytes = QByteArray::fromBase64(harvest["pictures"][m.captured(1)].toString().toLatin1());
            const auto image = bytes.startsWith('{') ? DraftHelper::picture(bytes) : QImage::fromData(bytes);
            if (image.isNull()) isWhole = false;
            job->pictures << image;
            shown.replace(m.capturedStart(), m.capturedLength(), QString("（图 %1）").arg(job->pictures.size()));
        }
        if (!isWhole) { because(job->name + "的图打不开"); continue; }
        if (!askHook) if (const auto problem = QueueRetry::settingsProblem(settings, !job->pictures.isEmpty()); !problem.isEmpty()) { because(problem); continue; }
        job->solving.question = shown;
        job->wait.setSingleShot(true);
        connect(&job->wait, &QTimer::timeout, this, [this, ticket = job->ticket] { if (const auto j = find(ticket); j && j->isReady) put(ticket); else next(); });
        jobs.push_back(std::move(job));
        ++count;
    }
    if (count) { emit changed(); next(); }
    return count;
}

void QuestionSolver::next() {
    QList<quint64> ready;
    int busy = 0;
    for (const auto &j : jobs) if (j->isAsking) ++busy;
    for (const auto &j : jobs) if (!j->isAsking && !j->isReady && !j->wait.isActive() && busy < together) { ready << j->ticket; ++busy; }
    for (const auto ticket : ready) if (const auto j = find(ticket)) ask(*j);
}
void QuestionSolver::ask(Job &job) {
    job.isAsking = true;
    const auto ticket = job.ticket;
    QPointer<QuestionSolver> self(this);
    const auto done = [self, ticket](const Ai::Answer &answer) {
        if (self) QMetaObject::invokeMethod(self, [self, ticket, answer] { if (self) self->received(ticket, answer); }, Qt::QueuedConnection);
    };
    try {
        const auto message = job.solving.message(), effort = job.solving.effort(job.settings.effort);
        const auto pictures = job.solving.needsPictures() ? job.pictures : QList<QImage>();
        if (askHook) return askHook(message, pictures, effort, done);
        auto options = job.settings;
        options.effort = effort;
        job.request = Ai::ask(options, message, pictures, true, this, done);
    } catch (const BankError &e) { finish(ticket, e.text); }
}
void QuestionSolver::received(quint64 ticket, const Ai::Answer &answer) {
    const auto job = find(ticket);
    if (!job) return;
    job->isAsking = false;
    job->request.reset();
    const auto again = [&](const QString &error) { if (job->badReplies++ == 0) next(); else finish(ticket, job->name + "没写成：" + error); };
    if (!answer.error.isEmpty()) {
        if (!answer.isService) return again(answer.error);
        if (QueueRetry::wait(job->wait, job->retries, answer.canRetry, answer.seconds)) return next();
        // 密钥不对、余额不足这些，别的题再问也一样
        const auto name = job->name;
        if (!answer.canRetry) { const auto core = job->core.lock(); jobs.clear(); emit changed(); emit finished(core.get(), "没写成：" + answer.error, false); return; }
        return finish(ticket, name + "没写成：" + answer.error);
    }
    job->retries = 0;
    const auto reply = answer.text.size() > 65536 ? QJsonObject() : Reply::object(answer.text);
    if (reply.isEmpty()) return again("回答应该是一个 JSON 对象");
    const auto step = job->solving.take(reply);
    if (!step.error.isEmpty()) return again(step.error);
    job->badReplies = 0;
    if (!step.isDone) return next();
    job->result = step.result;
    job->isReady = true;
    put(ticket);
}

/// 放回文档。题目在这期间改过、删掉了就不放
void QuestionSolver::put(quint64 ticket) {
    const auto job = find(ticket);
    const auto core = job->core.lock();
    if (!core) return finish(ticket, {});
    if (!core->query("busy").isEmpty()) return job->wait.start(pause);
    const auto now = QJsonDocument::fromJson(core->query("question.asked " + job->id.toUtf8())).object().value("harvest")["questions"][0].toObject();
    if (now.isEmpty()) return finish(ticket, job->name + "已经删掉了，解析没有放进去");
    if (stemOf(now) != job->asked) return finish(ticket, job->name + "在写解析的时候改过，没有放进去。再点一次“AI 写解析”");
    auto body = job->solving.body;
    for (auto it = job->result.begin(); it != job->result.end(); ++it) if (it.key() != "differs" && it.key() != "note") body[it.key()] = it.value();
    // 只用答案和解析，题干留一个括号，好知道括号里填什么
    for (auto key : {"options", "figures"}) body.remove(key);
    body["stem"] = body["kind"] == "choice" ? "（　　）" : "";
    const QJsonObject sheet{{"sections", QJsonArray{QJsonObject{{"questions", QJsonArray{QJsonObject{{"number", 1}, {"body", body}}}}}}}, {"answers", QJsonObject{{"place", "each"}, {"detail", "full"}}}};
    if (!core->set("question.fill", job->id + "\n" + text(sheet))) return finish(ticket, job->name + "已经有答案和解析了，没有改动");
    auto said = job->name + "的解析写好了";
    if (job->result["differs"].toBool()) said += now["answer"].toString().trimmed().isEmpty() ? "，但几次算的答案不一样，请仔细核对" : "，但答案和你写的对不上，请仔细核对";
    else said += "，请核对一遍";
    if (const auto note = job->result["note"].toString(); !note.isEmpty()) said += "。" + note;
    finish(ticket, said, true);
}
void QuestionSolver::finish(quint64 ticket, const QString &said, bool isDone) {
    const auto it = std::find_if(jobs.begin(), jobs.end(), [&](const auto &j) { return j->ticket == ticket; });
    if (it == jobs.end()) return;
    const auto core = (*it)->core.lock();
    // 可能正在它自己的计时器里，晚一点再放掉
    std::shared_ptr<Job> old(std::move(*it));
    jobs.erase(it);
    QTimer::singleShot(0, this, [old] {});
    emit changed();
    if (!said.isEmpty()) emit finished(core.get(), said, isDone);
    next();
}
