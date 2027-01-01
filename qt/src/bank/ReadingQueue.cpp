#include "ReadingQueue.h"
#include "DocIntake.h"
#include "PdfPages.h"
#include <QDateTime>
#include <QFileInfo>
#include <QImageReader>
#include <QRegularExpression>
#include <QThreadPool>
#include <algorithm>
#include <mutex>

namespace {
bool isPdf(const QString &path) {
    return QFileInfo(path).suffix().compare("pdf", Qt::CaseInsensitive) == 0;
}

QImage readImage(const QString &path, int longest, QString *error = nullptr) {
    QImageReader reader(path);
    reader.setAutoTransform(true);
    auto image = reader.read();
    if (image.isNull() && error) *error = "打不开图片：" + reader.errorString();
    if (std::max(image.width(), image.height()) > longest)
        image = image.scaled(longest, longest, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    return image;
}

QString cleanTitle(QString title) {
    static const QRegularExpression chineseSpace(R"((?<=\p{Han}) (?=\p{Han}|[（《【])|(?<=[）》】]) (?=\p{Han})|(?<=[（《【]) | (?=[）》】]))");
    static const QRegularExpression numberSpace(R"((\bNo\.) (?=\d))", QRegularExpression::CaseInsensitiveOption);
    return title.simplified().remove(chineseSpace).replace(numberSpace, "\\1");
}
}

struct ReadingQueue::Renderer {
    explicit Renderer(ReadingQueue *queue) : queue(queue) {}
    std::mutex receiver;
    ReadingQueue *queue;
    QString path;
    QDateTime modified;
    qint64 size = -1;
    std::unique_ptr<PdfPages> pdf;

    // 同一时间只提交一次渲染，按文件复用已打开的 PDF
    QImage read(const QString &file, int page, QString &error) {
        if (!isPdf(file)) return readImage(file, 4300, &error);
        const QFileInfo info(file);
        if (!pdf || path != file || modified != info.lastModified() || size != info.size()) {
            path = file;
            modified = info.lastModified();
            size = info.size();
            pdf = std::make_unique<PdfPages>(file);
        }
        if (!pdf->count()) {
            error = pdf->error();
            pdf.reset();
            return {};
        }
        return pdf->page(page - 1, 4300);
    }
};

ReadingQueue::ReadingQueue(Bank &bank, Files &files, Imports &imports, QObject *parent)
    : QObject(parent), bank(bank), files(files), imports(imports), renderer(std::make_shared<Renderer>(this)) {
    cooldown.setSingleShot(true);
    cooldown.setTimerType(Qt::PreciseTimer);
    connect(&cooldown, &QTimer::timeout, this, &ReadingQueue::schedule);
    schedule();
}

ReadingQueue::~ReadingQueue() {
    {
        const std::lock_guard lock(renderer->receiver);
        renderer->queue = nullptr;
    }
    cancel([](Page) { return true; });
}

int ReadingQueue::count(const QString &path, QString *error) {
    if (error) error->clear();
    if (DocIntake::handles(path)) { const auto doc = DocIntake::open(path, error); return doc ? doc->pages() : 0; }
    if (isPdf(path)) {
        const PdfPages pdf(path);
        if (error) *error = pdf.error();
        return pdf.count();
    }
    QImageReader reader(path);
    if (reader.canRead()) return 1;
    if (error) *error = "打不开图片：" + reader.errorString();
    return 0;
}

QImage ReadingQueue::picture(const QString &path, int page, int longest) {
    if (page < 1 || longest <= 0) return {};
    if (DocIntake::handles(path)) { const auto doc = DocIntake::open(path); return doc ? doc->picture(page, longest) : QImage(); }
    if (isPdf(path)) return PdfPages(path).page(page - 1, longest);
    return page == 1 ? readImage(path, longest) : QImage();
}

Reader::Options ReadingQueue::options(const QJsonObject &reading, int page) {
    Reader::Options out;
    out.isMarked = reading["isMarked"].toBool(true);
    out.hidesName = reading["hidesName"].toBool(true);
    for (const QJsonValue v : reading["masks"].toObject()[QString::number(page)].toArray()) {
        const auto r = v.toArray();
        if (r.size() != 4 || !r[0].isDouble() || !r[1].isDouble() || !r[2].isDouble() || !r[3].isDouble()) continue;
        const QRectF mask(QPointF(r[0].toDouble(), r[1].toDouble()), QPointF(r[2].toDouble(), r[3].toDouble()));
        if (const auto clipped = mask.intersected(QRectF(0, 0, 1, 1)); !clipped.isEmpty()) out.masks << clipped;
    }
    return out;
}

int ReadingQueue::running() const { return int(active.size()); }

void ReadingQueue::wake() {
    enabled = true;
    const bool hadProblem = !trouble.isEmpty();
    trouble.clear();
    schedule();
    if (hadProblem) emit stateChanged();
}

void ReadingQueue::setSettings(const Ai::Settings &value) {
    const auto next = value;
    stopAll();
    settings = next;
    wake();
}

void ReadingQueue::setLimit(int pages) {
    limit = std::max(1, pages);
    schedule();
}

QList<ReadingQueue::Page> ReadingQueue::cancel(const std::function<bool(Page)> &select) {
    QList<Page> stopped;
    for (auto it = active.begin(); it != active.end();) {
        const auto [job, page] = it->first;
        if (!select(it->first)) { ++it; continue; }
        stopped << it->first;
        it = active.erase(it);
        try { imports.release({job, page}); }
        catch (const BankError &e) { if (trouble.isEmpty()) trouble = e.text; }
    }
    if (active.empty()) cooldown.stop();
    return stopped;
}

void ReadingQueue::notify(const QList<Page> &pages) {
    for (const auto &[job, page] : pages) emit changed(job, page);
    if (!pages.isEmpty()) emit stateChanged();
}

void ReadingQueue::stop(qint64 job) {
    notify(cancel([job](Page page) { return page.first == job; }));
}

void ReadingQueue::stopAll() {
    enabled = false;
    notify(cancel([](Page) { return true; }));
}

void ReadingQueue::halt(const QString &error) {
    trouble = error;
    const auto stopped = cancel([](Page) { return true; });
    notify(stopped);
    if (stopped.isEmpty()) emit stateChanged();
}

void ReadingQueue::schedule() {
    if (!enabled || scheduled) return;
    scheduled = true;
    QTimer::singleShot(0, this, [this] {
        scheduled = false;
        if (!enabled) return;
        try { fill(); }
        catch (const BankError &e) { halt(e.text); }
    });
}

void ReadingQueue::fill() {
    notify(cancel([this](Page page) { return !imports.isReading({page.first, page.second}); }));
    if (!enabled) return;
    // 先把提示画出来，再在界面线程里认一份 Word。
    if (!openingDocument) {
        const auto next = imports.nextDocument();
        if (!next.isEmpty()) {
            openingDocument = true;
            const auto path = files.place(next["path"].toString());
            const auto id = next["id"].toInteger();
            emit documentStarted(QFileInfo(path).fileName());
            QTimer::singleShot(12, this, [this, id, path] {
                openingDocument = false;
                try {
                    const auto next = imports.nextDocument();
                    if (enabled && next["id"].toInteger() == id) readDocument(id, path);
                } catch (const BankError &e) { halt(e.text); }
                emit documentStarted({});
                schedule();
            });
        }
    }
    // 打不开的扫描件也要有自己的结果，即使还没填 AI 服务。
    if (const auto scans = imports.needsOpening(1); !scans.isEmpty()) {
        openScan(scans.first());
        schedule();
    }
    if (cooldown.isActive() || !trouble.isEmpty()) return;
    const auto waiting = imports.waiting(limit - running(), true);
    if (!waiting.isEmpty() && !startHook)
        if (const auto error = QueueRetry::settingsProblem(settings, true); !error.isEmpty()) return halt(error);

    QList<Page> started;
    for (const auto &p : waiting) {
        const auto job = imports.job(p.job);
        const auto reading = imports.defaults(p.job)["reading"].toObject();
        Work work;
        work.path = files.place(job["path"].toString());
        work.options = options(reading, p.page);
        work.careful = reading["isCareful"].toBool(true);
        const Page page{p.job, p.page};
        imports.setReading(p);
        active.emplace(page, std::move(work));
        started << page;
    }
    notify(started);
    renderNext();
}

void ReadingQueue::readDocument(qint64 job, const QString &path) {
    try {
        QString error;
        const auto doc = DocIntake::handles(path) ? DocIntake::open(path, &error) : nullptr;
        if (!doc || !doc->pages()) {
            if (error.isEmpty()) error = "打不开这份卷子";
            fail(error);
        }
        const auto drafts = doc->drafts(bank);
        if (drafts.isEmpty()) fail("没有认出试题，请检查卷子里的题号");
        imports.opened(job, doc->pages());
        imports.storeDocument(job, drafts);
    } catch (const BankError &e) {
        for (const QJsonValue p : imports.pages(job))
            if (p["status"] == "waiting") imports.fail({job, p["page"].toInt()}, e.text);
    }
    emit changed(job, 1);
    emit stateChanged();
}

void ReadingQueue::openScan(qint64 job) {
    QString error;
    const int pages = count(files.place(imports.job(job)["path"].toString()), &error);
    if (pages > 0) imports.opened(job, pages);
    else imports.fail({job, 1}, error.isEmpty() ? "打不开这份卷子" : error);
    emit changed(job, 1);
}

void ReadingQueue::renderNext() {
    if (!enabled || !trouble.isEmpty() || isRendering || cooldown.isActive()) return;
    const auto it = std::find_if(active.begin(), active.end(), [](const auto &entry) { return entry.second.pending; });
    if (it == active.end()) return;
    auto &[page, work] = *it;
    work.pending = false;
    work.ticket = ++sequence;
    isRendering = true;
    QThreadPool::globalInstance()->start([worker = renderer, page, ticket = work.ticket, path = work.path] {
        {
            const std::lock_guard lock(worker->receiver);
            if (!worker->queue) return;
        }
        QString error;
        const auto image = worker->read(path, page.second, error);
        const std::lock_guard lock(worker->receiver);
        if (auto queue = worker->queue) QMetaObject::invokeMethod(queue, [queue, page, ticket, image, error] {
            queue->rendered(page, ticket, image, error);
        }, Qt::QueuedConnection);
    });
}

void ReadingQueue::rendered(Page page, quint64 ticket, const QImage &image, const QString &error) {
    isRendering = false;
    const auto it = active.find(page);
    if (it == active.end() || it->second.ticket != ticket) return schedule();
    try {
        if (!imports.isReading({page.first, page.second})) return schedule();
        if (image.isNull()) {
            Reading::Result result;
            result.error = error.isEmpty() ? QString("画不出第 %1 页").arg(page.second) : error;
            return finished(page, ticket, result);
        }
        if (cooldown.isActive()) {
            it->second.pending = true;
            return;
        }
        auto keep = [this, page, ticket](const QByteArray &bytes) -> QString {
            const auto it = active.find(page);
            if (bytes.isEmpty() || it == active.end() || it->second.ticket != ticket || !it->second.pictureError.isEmpty()) return {};
            try {
                if (imports.isReading({page.first, page.second})) return bank.addPicture(bytes)["key"].toString();
            } catch (const BankError &e) { it->second.pictureError = e.text; }
            return {};
        };
        const auto options = it->second.options;
        const auto careful = it->second.careful;
        std::unique_ptr<QObject> reader;
        if (startHook) {
            reader = startHook(image, options, [weak = std::weak_ptr<Renderer>(renderer), page, ticket](const Reading::Result &result) {
                const auto worker = weak.lock();
                if (!worker) return;
                const std::lock_guard lock(worker->receiver);
                if (auto queue = worker->queue) QMetaObject::invokeMethod(queue, [queue, page, ticket, result] {
                    queue->finished(page, ticket, result);
                }, Qt::QueuedConnection);
            });
        } else {
            reader = std::make_unique<Reading>(settings, image, options, careful, std::move(keep),
                [this, page, ticket](const Reading::Result &result) { finished(page, ticket, result); });
        }
        const auto current = active.find(page);
        if (current != active.end() && current->second.ticket == ticket) current->second.reader = std::move(reader);
        renderNext();
    } catch (const BankError &e) { halt(e.text); }
}

void ReadingQueue::finished(Page page, quint64 ticket, const Reading::Result &result) {
    const auto it = active.find(page);
    if (it == active.end() || it->second.ticket != ticket) return;
    const auto [job, number] = page;
    try {
        if (!imports.isReading({job, number})) return schedule();
        auto &work = it->second;
        work.reader.reset();
        work.ticket = 0;
        usedInput += result.input;
        usedOutput += result.output;
        const auto error = result.error.isEmpty() ? work.pictureError : result.error;
        if (!error.isEmpty()) {
            if (result.isService) {
                if (!QueueRetry::wait(cooldown, work.serviceRetries, result.canRetry, result.seconds)) return halt(error);
                work.pending = true;
                return;
            }
            if (work.pageRetries++ == 0) {
                work.pictureError.clear();
                work.pending = true;
                return schedule();
            }
            imports.fail({job, number}, error);
        } else {
            const auto title = cleanTitle(result.title);
            auto drafts = result.isEmpty ? QJsonArray() : result.drafts;
            if (!title.isEmpty()) {
                for (qsizetype i = 0; i < drafts.size(); ++i) {
                    auto draft = drafts.at(i).toObject();
                    if (draft["layout"].toObject()["goesOn"].toBool()) continue;
                    auto question = draft["question"].toObject();
                    question["source_exam"] = title;
                    draft["question"] = question;
                    drafts[i] = draft;
                }
            }
            imports.store({job, number}, drafts);
            if (!title.isEmpty() && imports.defaults(job)["source_exam"].toString().trimmed().isEmpty())
                imports.setDefaults(job, {{"source_exam", title}});
        }
        active.erase(it);
        notify({page});
        schedule();
    } catch (const BankError &e) { halt(e.text); }
}
