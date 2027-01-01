#include "DraftHelper.h"
#include "Core.h"
#include "Solving.h"
#include "Drawing.h"
#include "QueueRetry.h"
#include "DocIntake.h"
#include "Files.h"
#include "ReadingQueue.h"
#include "Reply.h"
#include <QFile>
#include <QImageReader>
#include <QJsonDocument>
#include <QPainter>
#include <QPointer>
#include <QThreadPool>
#include <cmath>
#include <mutex>

namespace {
QString json(const QJsonObject &object) { return QString::fromUtf8(QJsonDocument(object).toJson(QJsonDocument::Compact)); }

QImage drawPicture(const QByteArray &packed, double longest = 1200, bool isTrimmed = true) {
    const auto figure = QJsonDocument::fromJson(packed).object()["figure"].toObject();
    const double w = figure["width"].toDouble(), h = figure["height"].toDouble();
    if (w <= 0 || h <= 0) return {};
    const double aspect = h / w;
    const QString key = "图.figure";
    const QJsonObject body{{"kind", "solution"}, {"stem", ""},
        {"figures", QJsonArray{QJsonObject{{"asset", key}, {"width", 1}, {"aspect", aspect}, {"wrap", "none"}}}}};
    const QJsonObject section{{"questions", QJsonArray{QJsonObject{{"body", body}, {"number", 0}}}}};
    const auto width = std::clamp(170.0 / std::max(1.0, aspect), 30.0, 180.0);
    const QJsonObject sheet{{"width", width}, {"sections", QJsonArray{section}},
        {"pictures", QJsonObject{{key, QString::fromLatin1(packed.toBase64())}}}};
    QSizeF size;
    const auto drawing = Core::question(json(sheet).toUtf8(), &size);
    if (!drawing || size.isEmpty() || !std::isfinite(size.width()) || !std::isfinite(size.height())) return {};
    const auto scale = longest / std::max(size.width(), size.height());
    QImage image((size * scale).toSize().expandedTo({1, 1}), QImage::Format_RGB32);
    image.fill(Qt::white);
    {
        QPainter p(&image);
        p.setRenderHint(QPainter::Antialiasing);
        p.scale(scale, scale);
        play(drawing, p);
    }
    if (!isTrimmed) return image;
    QRect ink;
    for (int y = 0; y < image.height(); ++y) {
        const auto pixels = reinterpret_cast<const QRgb *>(image.constScanLine(y));
        for (int x = 0; x < image.width(); ++x)
            if (pixels[x] != qRgb(255, 255, 255)) ink |= QRect(x, y, 1, 1);
    }
    return ink.isEmpty() ? QImage() : image.copy(ink.adjusted(-4, -4, 4, 4).intersected(image.rect()));
}

/// 题里的一张图。Word 里来的可能是图形文件，先画出来
QImage storedPicture(const Bank &bank, const QString &key) {
    const auto path = bank.pictureFile(key);
    if (path.isEmpty()) return {};
    if (key.endsWith(".figure")) { QFile f(path); return f.open(QFile::ReadOnly) ? drawPicture(f.readAll()) : QImage(); }
    QImageReader reader(path);
    const auto size = reader.size();
    if (std::max(size.width(), size.height()) > 2000) reader.setScaledSize(size.scaled(2000, 2000, Qt::KeepAspectRatio));
    return reader.read();
}

/// 几张图并排贴成一张，标上字母，比的时候一眼看全。大小照原来的比例，不各自放大
QImage sideBySide(const QList<QImage> &images, const QStringList &names) {
    if (images.size() == 1) return images[0];
    const int gap = 24, title = 44;
    int width = gap, height = 0;
    for (const auto &i : images) width += i.width() + gap, height = std::max(height, i.height());
    QImage out(width, height + title + gap, QImage::Format_RGB32);
    out.fill(Qt::white);
    QPainter p(&out);
    auto font = p.font();
    font.setPixelSize(30);
    p.setFont(font);
    int x = gap;
    for (qsizetype k = 0; k < images.size(); ++k) {
        p.setPen(Qt::black);
        p.drawText(QRect(x, 0, images[k].width(), title), Qt::AlignCenter, names.value(k));
        p.drawImage(x, title, images[k]);
        p.setPen(QColor(190, 190, 190));
        p.drawRect(x, title, images[k].width() - 1, images[k].height() - 1);
        x += images[k].width() + gap;
    }
    p.end();
    return std::max(width, height) > 2400 ? out.scaled(2400, 2400, Qt::KeepAspectRatio, Qt::SmoothTransformation) : out;
}

/// 发给模型看的题目文字：夹在文字里的图只留个记号
QString plainQuestion(const QJsonObject &body) {
    static const QRegularExpression inline_(R"(!\[[^\]]*\]\(asset:[^)]+\))");
    return json(DraftAnswers::question(body, {})).replace(inline_, "（图）");
}

QStringList lines(const QJsonValue &value) {
    QStringList out;
    for (const QJsonValue line : value.toArray()) if (line.isString()) out << line.toString().left(200);
    return out.mid(0, 10);
}
}

struct DraftHelper::Work {
    Imports::Help help;
    enum Stage { Redraw, Repair, Compare } stage = Redraw;
    /// 写解析用
    Solving solving;
    QJsonObject body;
    QString question;
    QJsonArray figures, results;
    QList<QImage> pictures;
    /// 一起画的图：选择题几个选项的图是一组，别的一张一组
    QList<QList<qsizetype>> groups;
    qsizetype group = 0;
    QStringList names;
    QStringList scripts;
    QString feedback;
    QList<QByteArray> packed;
    QList<QImage> drawn;
    QList<double> aspects;
    /// 原卷上整道题的截图，Word 之类的没有。isOpening 是正在后台打开原卷
    QImage paper;
    bool isOpening = false;
    int repairs = 0, comparisons = 0, badReplies = 0, serviceRetries = 0;
    quint64 request = 0;
    std::unique_ptr<QObject> fake;
    std::unique_ptr<Web::Request> real;
};

QImage DraftHelper::picture(const QByteArray &packed) { return drawPicture(packed); }
struct DraftHelper::Pages {
    std::mutex lock;
    QString key;
    QImage image;
};
DraftHelper::DraftHelper(Bank &bank, Files &files, Imports &imports, QObject *parent)
    : QObject(parent), bank(bank), files(files), imports(imports), pages(std::make_shared<Pages>()) {
    cooldown.setSingleShot(true);
    cooldown.setTimerType(Qt::PreciseTimer);
    connect(&cooldown, &QTimer::timeout, this, &DraftHelper::schedule);
    schedule();
}
DraftHelper::~DraftHelper() { cancel([](const auto &) { return true; }, false); }

void DraftHelper::wake() {
    enabled = true;
    const bool hadProblem = !trouble.isEmpty();
    trouble.clear();
    schedule();
    if (hadProblem) emit stateChanged();
}
void DraftHelper::setSettings(const Ai::Settings &value) {
    const auto next = value;
    stopAll();
    settings = next;
    wake();
}
void DraftHelper::setLimit(int value) {
    limit = std::max(1, value);
    schedule();
}
void DraftHelper::stop(qint64 job) { cancel([job](const auto &h) { return h.job == job; }); }
void DraftHelper::stopAll() {
    enabled = false;
    cancel([](const auto &) { return true; });
}
void DraftHelper::halt(const QString &error) {
    trouble = error;
    const bool wasRunning = running() != 0;
    stopAll();
    if (!wasRunning) emit stateChanged();
}
void DraftHelper::cancel(const std::function<bool(const Imports::Help &)> &select, bool notify) {
    QList<Imports::Help> stopped;
    for (auto it = active.begin(); it != active.end();) {
        const auto help = it->second->help;
        if (!select(help)) { ++it; continue; }
        it = active.erase(it);
        try { imports.releaseHelp(help); }
        catch (const BankError &e) { if (trouble.isEmpty()) trouble = e.text; }
        stopped << help;
    }
    if (active.empty()) cooldown.stop();
    if (!notify || stopped.isEmpty()) return;
    for (const auto &help : stopped) emit changed(help.job, help.draft);
    emit stateChanged();
}
void DraftHelper::schedule() {
    if (!enabled || scheduled) return;
    scheduled = true;
    QTimer::singleShot(0, this, [this] {
        scheduled = false;
        if (!enabled || !trouble.isEmpty()) return;
        try { fill(); }
        catch (const BankError &e) { halt(e.text); }
    });
}
void DraftHelper::fill() {
    cancel([this](const auto &h) { return !imports.isHelping(h); });
    if (!enabled || cooldown.isActive() || !trouble.isEmpty()) return;

    const bool seesPictures = askHook || Ai::supportsImages(settings);
    for (auto help : imports.helps(limit - running(), seesPictures)) {
        if (!enabled || running() >= limit || !trouble.isEmpty()) break;
        const auto key = Key{help.draft, help.kind};
        if (active.contains(key)) continue;
        const auto original = imports.helpDraft(help);
        auto work = std::make_unique<Work>();
        work->body = original["question"]["body"].toObject();
        work->figures = original["figures"].toArray();
        if (!askHook && (help.kind == "solve" || !work->figures.isEmpty())) {
            const auto error = QueueRetry::settingsProblem(settings, !work->figures.isEmpty());
            if (!error.isEmpty()) return halt(error);
        }
        imports.setHelping(help);
        work->help = help;
        if (help.kind == "solve") {
            work->solving.type = bank.type(original["question"]["type_id"].toString());
            work->solving.body = work->body;
            work->question = json(DraftAnswers::question(work->body, work->figures));
        } else {
            work->question = plainQuestion(work->body);
            QList<qsizetype> options;
            for (qsizetype i = 0; i < work->figures.size(); ++i) {
                const auto path = work->figures.at(i)["path"].toArray();
                if (path.size() == 3 && path[0] == "options") options << i;
                else work->groups << QList{i};
            }
            if (!options.isEmpty()) work->groups << options;
        }
        for (const QJsonValue fig : work->figures) work->pictures << storedPicture(bank, fig["original"].toString());
        if (help.kind == "solve") {
            // 夹在文字里的图接着编号
            static const QRegularExpression inline_(R"(!\[[^\]]*\]\(asset:([^)]+)\))");
            for (auto m = inline_.match(work->question); m.hasMatch(); m = inline_.match(work->question)) {
                work->pictures << storedPicture(bank, m.captured(1));
                work->question.replace(m.capturedStart(), m.capturedLength(), QString("（图 %1）").arg(work->pictures.size()));
            }
            work->solving.question = work->question;
            if (!askHook && !work->pictures.isEmpty() && !seesPictures) return halt(QueueRetry::settingsProblem(settings, true));
        }
        // 没有图的题文字已经核对过两遍，不用再看原卷，免得被学生写的答案带偏
        if (!work->figures.isEmpty()) paper(*work, original);
        active.emplace(key, std::move(work));
        emit changed(help.job, help.draft);
        emit stateChanged();
    }

    if (!running() && enabled && !seesPictures && !imports.helps(1).isEmpty())
        return halt(QueueRetry::settingsProblem(settings, true));

    QList<Key> ready;
    for (const auto &[key, work] : active) if (!work->request && !work->isOpening) ready << key;
    for (const auto &key : ready) {
        if (!enabled || cooldown.isActive() || !trouble.isEmpty()) break;
        if (const auto it = active.find(key); it != active.end()) start(*it->second);
    }
}

/// 从原卷上裁下整道题。打开原卷要零点几秒，放在后台；打不开就不带，照样做
void DraftHelper::paper(Work &work, const QJsonObject &draft) {
    const auto help = work.help;
    QMap<int, QList<QRectF>> regions;
    for (const QJsonValue v : draft["layout"]["regions"].toArray()) {
        const auto r = v["rect"].toArray();
        if (r.size() == 4) regions[v["page"].toInt(draft["page"].toInt())] << QRectF(QPointF(r[0].toDouble(), r[1].toDouble()), QPointF(r[2].toDouble(), r[3].toDouble()));
    }
    const auto path = files.place(imports.job(help.job)["path"].toString());
    if (regions.isEmpty() || DocIntake::handles(path)) return;
    const auto reading = imports.defaults(help.job)["reading"].toObject();
    work.isOpening = true;
    QPointer<DraftHelper> self(this);
    QThreadPool::globalInstance()->start([self, store = pages, help, path, reading, regions] {
        QList<QImage> parts;
        {
            const std::lock_guard lock(store->lock);
            for (auto it = regions.begin(); it != regions.end(); ++it) {
                const auto options = ReadingQueue::options(reading, it.key());
                const auto key = QString("%1|%2|%3").arg(path).arg(it.key()).arg(json(reading));
                if (store->key != key) {
                    const auto image = ReadingQueue::picture(path, it.key(), 4300);
                    store->image = image.isNull() ? image : Reader::cleaned(image, options);
                    store->key = key;
                }
                const QSizeF size = store->image.size();
                for (const auto &r : it.value()) {
                    const QRectF box(r.x() * size.width(), r.y() * size.height(), r.width() * size.width(), r.height() * size.height());
                    if (const auto part = store->image.copy(box.toAlignedRect().intersected(store->image.rect())); !part.isNull()) parts << part;
                }
            }
        }
        // 分在两栏、两页上的几块接起来
        int width = 0, height = 0;
        for (const auto &p : parts) width = std::max(width, p.width()), height += p.height();
        QImage out;
        if (width && height) {
            out = QImage(width, height, QImage::Format_RGB32);
            out.fill(Qt::white);
            QPainter painter(&out);
            int y = 0;
            for (const auto &p : parts) painter.drawImage(0, y, p), y += p.height();
            painter.end();
            if (std::max(width, height) > 2000) out = out.scaled(2000, 2000, Qt::KeepAspectRatio, Qt::SmoothTransformation);
        }
        QMetaObject::invokeMethod(qApp, [self, help, out] {
            if (!self) return;
            const auto it = self->active.find({help.draft, help.kind});
            if (it == self->active.end() || it->second->help.ticket != help.ticket) return;
            it->second->paper = out;
            it->second->isOpening = false;
            self->schedule();
        }, Qt::QueuedConnection);
    });
}

void DraftHelper::start(Work &work) {
    const auto help = work.help;
    if (!imports.isHelping(help)) return schedule();
    QString message, effort = settings.effort;
    QList<QImage> pictures;
    if (help.kind == "solve") {
        for (const auto &image : work.pictures)
            if (image.isNull()) return finish(help, {}, "原卷的配图打不开");
        message = work.solving.message();
        effort = work.solving.effort(effort);
        pictures = work.pictures;
        if (!work.paper.isNull() && work.solving.needsPictures()) {
            pictures << work.paper;
            message += QString("\n第 %1 张图是原卷上整道题的截图，前面裁下来的图看不清、缺了边时以它为准。上面手写的字是学生写的，常常是错的，不要参考。").arg(pictures.size());
        }
    } else {
        if (work.group >= work.groups.size()) return finish(help, {{"figures", work.results}});
        const auto members = work.groups.at(work.group);
        const auto count = members.size();
        work.names.clear();
        for (const auto m : members) {
            if (work.pictures.at(m).isNull()) return nextGroup(work, "原卷的配图打不开");
            const auto path = work.figures.at(m)["path"].toArray();
            work.names << (path[0] == "options" ? work.body["options"][path[1].toInt()]["label"].toString() : QString());
        }
        QStringList notes;
        if (work.stage == Work::Compare) {
            QList<QImage> originals;
            for (const auto m : members) originals << work.pictures.at(m);
            pictures << sideBySide(originals, work.names) << sideBySide(work.drawn, work.names);
            if (count > 1) notes << QString("每张图里从左到右是选项 %1，共 %2 个。重画的几张坐标轴范围、大小是统一的，和原图不完全一样不算。不一样时 scripts 里按次序写全 %2 个脚本，没问题的照抄。").arg(work.names.join("、")).arg(count);
            if (!work.paper.isNull()) notes << "第三张是原卷上整道题的截图，裁下来的原图缺了边、看不清时看它。";
            message = Solving::prompt("comparing", json({{"question", QJsonDocument::fromJson(work.question.toUtf8()).object()}, {"scripts", QJsonArray::fromStringList(work.scripts)}}));
        } else {
            for (const auto m : members) pictures << work.pictures.at(m);
            if (count > 1) notes << QString("这次要画 %1 张图，依次是选项 %2。scripts 里按这个次序写 %1 个脚本。它们要并排比较：用同一套坐标和同样的长度单位，坐标轴写法一样，曲线画到差不多远。").arg(count).arg(work.names.join("、"));
            if (!work.paper.isNull()) notes << QString("第 %1 张图是原卷上整道题的截图，只用来看懂题意、看清裁图里缺的边和阴影，不用画它。").arg(count + 1);
            message = Solving::prompt("redrawing", work.question, Core::scriptGuide());
            if (work.stage == Work::Repair) notes << "按下面的错误修正脚本，仍只输出一个 JSON 对象，脚本写全。\n" + json({{"scripts", QJsonArray::fromStringList(work.scripts)}, {"errors", work.feedback}});
        }
        if (!work.paper.isNull()) pictures << work.paper;
        if (!notes.isEmpty()) message += "\n" + notes.join("\n");
    }
    const auto key = Key{help.draft, help.kind};
    const auto ticket = work.request = ++sequence;
    QPointer<DraftHelper> self(this);
    const auto done = [self, key, ticket](const Ai::Answer &answer) {
        if (self) QMetaObject::invokeMethod(self, [self, key, ticket, answer] {
            if (self) self->received(key, ticket, answer);
        }, Qt::QueuedConnection);
    };
    if (askHook) {
        auto request = askHook(message, pictures, effort, done);
        if (const auto it = active.find(key); it != active.end() && it->second->request == ticket)
            it->second->fake = std::move(request);
    } else {
        auto options = settings;
        options.effort = effort;
        if (!watch) work.real = Ai::ask(options, message, pictures, true, this, done);
        else work.real = Ai::ask(options, message, pictures, true, this, [done, message, pictures](const Ai::Answer &a) { watch(message, pictures, a.error + a.text); done(a); });
    }
}

void DraftHelper::received(const Key &key, quint64 ticket, const Ai::Answer &answer) {
    const auto it = active.find(key);
    if (it == active.end() || it->second->request != ticket) return;
    try {
        auto &work = *it->second;
        if (!imports.isHelping(work.help)) return schedule();
        work.request = 0;
        work.real.reset();
        work.fake.reset();
        usedInput += answer.input;
        usedOutput += answer.output;
        if (!answer.error.isEmpty()) {
            if (!answer.isService) return invalid(work, answer.error);
            if (!QueueRetry::wait(cooldown, work.serviceRetries, answer.canRetry, answer.seconds)) halt(answer.error);
            return;
        }
        work.serviceRetries = 0;
        const auto reply = answer.text.size() > 65536 ? QJsonObject() : Reply::object(answer.text);
        if (reply.isEmpty()) return invalid(work, "回答应该是一个 JSON 对象");
        if (work.help.kind == "solve") solved(work, reply);
        else redrawn(work, reply);
    } catch (const BankError &e) { halt(e.text); }
}

void DraftHelper::invalid(Work &work, const QString &error) {
    if (work.badReplies++ == 0) return schedule();
    if (work.help.kind == "redraw") return nextGroup(work, "没画准，留着原图：" + error);
    finish(work.help, {}, error);
}

void DraftHelper::solved(Work &work, const QJsonObject &reply) {
    const auto step = work.solving.take(reply);
    if (!step.error.isEmpty()) return invalid(work, step.error);
    work.badReplies = 0;
    if (step.isDone) finish(work.help, step.result); else schedule();
}

void DraftHelper::redrawn(Work &work, const QJsonObject &reply) {
    const auto count = work.groups.at(work.group).size();
    // 一张图写在 script 里，几张写在 scripts 里；写混了也认
    QStringList scripts;
    if (reply["scripts"].isArray()) for (const QJsonValue s : reply["scripts"].toArray()) scripts << s.toString().trimmed();
    else if (const auto s = reply["script"].toString().trimmed(); !s.isEmpty()) scripts << s;
    const bool isWhole = scripts.size() == count && std::all_of(scripts.cbegin(), scripts.cend(), [](const auto &s) { return !s.isEmpty() && s.size() <= 32000; });
    if (work.stage == Work::Redraw || work.stage == Work::Repair) {
        const auto skip = reply["skip"].toString().trimmed();
        if (!skip.isEmpty()) return nextGroup(work, skip.left(300));
        if (!isWhole) return invalid(work, count > 1 ? "重绘的回答里脚本的个数不对" : "重绘的回答缺少脚本或脚本太长");
        work.badReplies = 0;
        return render(work, scripts);
    }
    if (!reply["same"].isBool() || (!reply["differences"].isUndefined() && !reply["differences"].isArray()) ||
        (!reply["script"].isUndefined() && !reply["script"].isString()))
        return invalid(work, "比对的回答缺少是否一致或格式不对");
    work.badReplies = 0;
    if (reply["same"].toBool()) {
        if (!imports.isHelping(work.help)) return schedule();
        QStringList assets;
        for (const auto &p : work.packed) assets << bank.addPicture(p)["key"].toString();
        return nextGroup(work, {}, assets);
    }
    const auto differences = lines(reply["differences"]).join("；");
    if (work.comparisons < 4 && isWhole) return render(work, scripts);
    if (work.comparisons < 4 && work.repairs < 2) {
        // 没给改好的脚本，带着不同的地方重画
        ++work.repairs;
        work.feedback = "和原图比，" + (differences.isEmpty() ? QString("画得不像") : differences);
        work.stage = Work::Repair;
        return schedule();
    }
    nextGroup(work, "没画准，留着原图：" + (differences.isEmpty() ? QString("比对后仍有不同") : differences));
}
void DraftHelper::render(Work &work, const QStringList &scripts) {
    work.scripts = scripts;
    // 照原来占的宽度画，字母印出来才是正常大小。版心约 160 毫米；选项里的图约 32 毫米
    double width = 32;
    if (const auto path = work.figures.at(work.groups.at(work.group).first())["path"].toArray(); path.size() == 2) width = std::clamp(work.body["figures"][path[1].toInt()]["width"].toDouble(0.25) * 160, 18.0, 120.0);
    const auto result = scriptHook ? scriptHook(scripts, width) : Core::scripts(scripts, width);
    auto errors = lines(result["errors"]).join("；");
    if (errors.isEmpty() && result["errors"].isArray() && !result["errors"].toArray().isEmpty()) errors = "脚本有错";
    if (errors.isEmpty()) {
        work.packed.clear();
        work.drawn.clear();
        work.aspects.clear();
        for (const QJsonValue one : result["figures"].toArray()) {
            const auto figure = one["figure"].toObject();
            const double w = one["width"].toDouble(), h = one["height"].toDouble(), aspect = h / w;
            if (figure.isEmpty() || w <= 0 || h <= 0 || !std::isfinite(aspect) || aspect <= 0) break;
            work.packed << json(figure).toUtf8();
            work.aspects << aspect;
            // 一组图留着画框比，大小才看得出
            const auto image = drawHook ? drawHook(work.packed.last()) : drawPicture(work.packed.last(), scripts.size() > 1 ? 560 : 1200, scripts.size() == 1);
            if (image.isNull()) break;
            work.drawn << image;
        }
        if (work.drawn.size() == scripts.size()) {
            work.stage = Work::Compare;
            ++work.comparisons;
            return schedule();
        }
        errors = "图形画不出来";
    }
    if (work.repairs++ >= 2) return nextGroup(work, "没画准，留着原图：" + errors);
    work.feedback = errors;
    work.stage = Work::Repair;
    schedule();
}
void DraftHelper::nextGroup(Work &work, const QString &note, const QStringList &assets) {
    const auto members = work.groups.at(work.group++);
    for (qsizetype k = 0; k < members.size(); ++k) {
        auto entry = work.figures.at(members[k]).toObject();
        entry["asset"] = assets.value(k);
        entry["note"] = note;
        if (!assets.isEmpty()) entry["aspect"] = work.aspects.at(k);
        work.results << entry;
    }
    work.repairs = work.comparisons = work.badReplies = work.serviceRetries = 0;
    work.scripts.clear();
    work.feedback.clear();
    work.drawn.clear();
    work.packed.clear();
    work.aspects.clear();
    work.stage = Work::Redraw;
    schedule();
}
void DraftHelper::finish(const Imports::Help &identity, const QJsonObject &result, const QString &error) {
    const auto help = identity;
    if (!imports.isHelping(help)) return schedule();
    if (!error.isEmpty()) imports.helpFailed(help, error);
    else {
        try { imports.helped(help, result); }
        catch (const BankError &e) { imports.helpFailed(help, e.text); }
    }
    active.erase({help.draft, help.kind});
    emit changed(help.job, help.draft);
    emit stateChanged();
    schedule();
}
