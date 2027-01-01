#include "Reading.h"
#include <QCoreApplication>
#include <QThreadPool>

Reading::Reading(const Ai::Settings &s, const QImage &p, const Reader::Options &o, bool careful, Reader::Keep k, Done d, QObject *parent)
    : QObject(parent), settings(s), page(p), options(o), isCareful(careful), keep(std::move(k)), done(std::move(d)) {
    // 找行、找图要零点几秒，放在后台做
    std::weak_ptr<bool> still = alive;
    QThreadPool::globalInstance()->start([this, still, page = page, options = options] {
        auto found = std::make_shared<Reader::Prepared>(Reader::prepare(page, options));
        QMetaObject::invokeMethod(qApp, [this, still, found] {
            if (still.expired()) return;
            prepared = *found;
            read();
        });
    });
}
Reading::~Reading() = default;

void Reading::ask(const QString &step, const QString &prompt, const QList<QImage> &images, std::function<void(const Ai::Answer &, const Reply::Sheet &)> then) {
    request = Ai::ask(settings, prompt, images, true, this, [this, then, step, images = watch ? images : QList<QImage>()](const Ai::Answer &a) {
        if (watch) watch(objectName() + step, images, a.text);
        result.input += a.input;
        result.output += a.output;
        then(a, a.error.isEmpty() ? Reply::read(a.text) : Reply::Sheet{});
    });
}

void Reading::read() {
    if (prepared.isSheet) { result.isEmpty = true; return finish(); }
    ask("整页", Reader::prompt(options), prepared.images, [this](const Ai::Answer &a, const Reply::Sheet &got) {
        if (!a.error.isEmpty()) return finish(a);
        // 话没说完、写得不成样子，再来一次多半就好
        if (!got.error.isEmpty()) return finish(got.error, true);
        sheet = got;
        if (sheet.kind != "paper") { result.isEmpty = true; return finish(); }
        if (isCareful) check(); else finish();
    });
}

void Reading::check() {
    QList<QImage> images;
    for (const auto &q : sheet.questions) images.append(Reader::closeUp(prepared, page, options, q));
    ask("逐题", Reader::closeUpPrompt(options, sheet), images, [this](const Ai::Answer &a, const Reply::Sheet &got) {
        if (a.isService) return finish(a);
        if (!a.error.isEmpty() || got.questions.isEmpty()) {
            for (auto &q : sheet.questions) q.notes.append("这道题只认成了一遍，没有核对");
            return finish();
        }
        const auto disputes = Reader::merge(sheet, got);
        if (disputes.isEmpty()) return magnify();
        QList<QImage> images;
        QStringList texts;
        for (const auto &d : disputes) {
            const auto &q = sheet.questions[d.index];
            images.append(Reader::closeUp(prepared, page, options, q, 1.5));
            const auto a = Reader::plain(q), b = Reader::plain(d.other);
            texts.append(QString("第 %1 张图，第 %2 题\n甲：%3\n乙：%4\n不一样的地方：%5").arg(images.size()).arg(q.number, a, b, a == b ? "没有，但是有两个选项抄得一样，很可能漏了横线、负号之类" : Reader::difference(a, b)));
        }
        // 只有几道，让它多想一会儿
        const auto usual = settings.effort;
        settings.effort = Ai::better(settings.effort);
        ask("定夺", Reader::judgePrompt(options, texts), images, [this, disputes, usual](const Ai::Answer &a, const Reply::Sheet &judged) {
            if (a.isService) return finish(a);
            Reader::judge(sheet, disputes, judged);
            settings.effort = usual;
            magnify();
        });
    });
}

void Reading::magnify() {
    const auto smalls = Reader::smalls(prepared, page, options, sheet);
    if (smalls.isEmpty()) return finish();
    QList<QImage> images;
    for (const auto &s : smalls) images.append(s.image);
    ask("小字", Reader::smallPrompt(int(images.size())), images, [this, smalls](const Ai::Answer &a, const Reply::Sheet &) {
        if (a.isService) return finish(a);
        QStringList answers;
        for (const QJsonValue v : Reply::object(a.text)["items"].toArray()) answers.append(v.toString());
        Reader::mend(sheet, smalls, answers);
        finish();
    });
}

void Reading::finish(const Ai::Answer &answer) {
    result.isService = answer.isService;
    result.seconds = answer.seconds;
    finish(answer.error, answer.canRetry);
}

void Reading::finish(const QString &error, bool canRetry) {
    result.error = error;
    result.canRetry = canRetry;
    if (error.isEmpty() && !result.isEmpty) {
        result.title = sheet.title;
        result.drafts = Reader::drafts(prepared, page, sheet, keep);
    }
    // 收到结果的人可能当场把这个对象删掉
    const auto give = done;
    const auto r = result;
    give(r);
}
