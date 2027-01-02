#include "ReadingPage.h"
#include "Clipboard.h"
#include "Core.h"
#include "DocIntake.h"
#include "FileDisk.h"
#include "Parts.h"
#include "ReadingQueue.h"
#include "Text.h"
#include <QApplication>
#include <QClipboard>
#include <QComboBox>
#include <QCryptographicHash>
#include <QDateTime>
#include <QDialog>
#include <QDir>
#include <QDragEnterEvent>
#include <QFile>
#include <QFileDialog>
#include <QLocale>
#include <QMimeData>
#include <QPainter>
#include <QPdfWriter>
#include <QPlainTextEdit>
#include <QStorageInfo>
#include <QTemporaryDir>
#include <QThread>
#include <atomic>
#include <utility>

namespace {
const QString kinds = "pdf docx wsd edudoc jpg jpeg png heic webp bmp tif tiff";
const QString destination = "入库的卷子";
bool document(const QFileInfo &f) { return DocIntake::handles(f.filePath()) || f.suffix().compare("pdf", Qt::CaseInsensitive) == 0; }
bool supported(const QFileInfo &f) { return kinds.split(' ').contains(f.suffix().toLower()); }

QString skipReason(const QFileInfo &f) {
    if (f.fileName().startsWith("~$")) return "Word 临时文件";
    if (f.isHidden() || f.fileName().startsWith('.')) return "隐藏文件";
    if (FileDisk::linked(f)) return "链接或快捷方式";
    if (f.isDir()) return f.isReadable() ? QString() : QString("打不开文件夹");
    if (!f.isFile()) return "找不到文件";
    if (f.suffix().compare("doc", Qt::CaseInsensitive) == 0) return "先在 Word 里另存为 .docx";
    if (!supported(f)) return "这种文件不能识别";
    if (!f.isReadable()) return "打不开文件";
    return {};
}

QStringList sortedPictures(QStringList pictures) {
    std::sort(pictures.begin(), pictures.end(), [](const auto &a, const auto &b) {
        return FileDisk::nameLess(QFileInfo(a).fileName(), QFileInfo(b).fileName());
    });
    return pictures;
}

QString pictureName(const QStringList &pictures) {
    const QFileInfo first(pictures.first());
    return pictures.size() == 1 ? first.fileName() : first.completeBaseName() + QString(" 等 %1 张.pdf").arg(pictures.size());
}

QString mergePictures(const QStringList &pictures, const QTemporaryDir &temp, const std::function<bool()> &running = {}) {
    if (pictures.size() == 1) return pictures.first();
    if (!temp.isValid()) fail("建不了合成照片用的临时文件夹");
    const auto path = temp.filePath(pictureName(pictures));
    QPdfWriter pdf(path);
    pdf.setResolution(300);
    pdf.setPageMargins({});
    QPainter painter;
    for (const auto &p : pictures) {
        if (running && !running()) return {};
        const auto image = ReadingQueue::picture(p, 1, 4300);
        if (image.isNull()) fail("打不开“" + QFileInfo(p).fileName() + "”");
        pdf.setPageSize(QPageSize(QSizeF(image.size()) * 72 / 300, QPageSize::Point));
        if (!(painter.isActive() ? pdf.newPage() : painter.begin(&pdf))) fail("合成照片时写不了 PDF");
        painter.drawImage(QRect(0, 0, pdf.width(), pdf.height()), image);
    }
    painter.end();
    return path;
}

void lines(QPlainTextEdit *view, const QStringList &rows, int limit = 200) {
    const auto first = rows.mid(0, limit);
    auto text = first.join('\n');
    if (first.size() < rows.size()) text += QString("\n还有 %1 项。").arg(rows.size() - first.size());
    view->setPlainText(text);
}

QPlainTextEdit *details(QVBoxLayout *into, const QStringList &rows) {
    auto view = new QPlainTextEdit;
    view->setReadOnly(true);
    lines(view, rows);
    into->addWidget(view);
    return view;
}

struct Plan {
    QJsonArray items, skipped;
    qint64 bytes = 0;
    void skip(const QString &path, const QString &why) { skipped << QJsonObject{{"path", path}, {"why", why}}; }
    void add(const QStringList &sources, const QString &path) {
        items << QJsonObject{{"sources", QJsonArray::fromStringList(sources)}, {"target", path}};
        for (const auto &source : sources) bytes += QFileInfo(source).size();
    }
    void folder(const QFileInfo &root) {
        const QDir base(root.absoluteFilePath());
        const auto name = root.fileName().isEmpty() ? QString("整个磁盘") : root.fileName();
        QStringList pending{root.absoluteFilePath()};
        while (!pending.isEmpty()) {
            const QDir here(pending.takeLast());
            const auto relative = base.relativeFilePath(here.path());
            const auto prefix = destination + "/" + name + (relative == "." ? QString() : "/" + relative);
            QStringList pictures;
            bool hasDocuments = false, onlyPictures = true;
            auto entries = here.entryInfoList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden | QDir::System);
            std::sort(entries.begin(), entries.end(), [](const auto &a, const auto &b) { return FileDisk::nameLess(a.fileName(), b.fileName()); });
            QStringList inner;
            for (const auto &f : entries) {
                const auto why = skipReason(f);
                if (why == "Word 临时文件" || why == "隐藏文件") {
                    skip(name + "/" + base.relativeFilePath(f.absoluteFilePath()), why);
                    continue;
                }
                if (f.isDir() && why.isEmpty()) { inner.prepend(f.absoluteFilePath()); continue; }
                if (document(f) || f.suffix().compare("doc", Qt::CaseInsensitive) == 0) hasDocuments = true;
                if (!why.isEmpty()) {
                    onlyPictures = false;
                    skip(name + "/" + base.relativeFilePath(f.absoluteFilePath()), why);
                } else if (document(f)) {
                    add({f.absoluteFilePath()}, prefix + "/" + f.fileName());
                } else {
                    pictures << f.absoluteFilePath();
                }
            }
            pending << inner;
            if (pictures.isEmpty()) continue;
            if (!hasDocuments && onlyPictures) {
                pictures = sortedPictures(pictures);
                add(pictures, prefix + "/" + pictureName(pictures));
            } else {
                for (const auto &p : pictures) skip(name + "/" + base.relativeFilePath(p),
                    hasDocuments ? "和文档放在同一文件夹" : "这个文件夹里还有其他文件");
            }
        }
    }
};

QStringList skippedLines(const QJsonArray &skipped) {
    QStringList out;
    for (const QJsonValue row : skipped) out << row["path"].toString() + "　" + row["why"].toString();
    return out;
}
}

struct ReadingPage::Copier {
    std::atomic<bool> suspended = false, cancelled = false;
    std::atomic<qsizetype> completed = 0;
    QString error;
};

void ReadingPage::choose() {
    add(QFileDialog::getOpenFileNames(this, "选卷子", {}, "卷子 (*." + QString(kinds).replace(" ", " *.") + " *.doc)"));
}
void ReadingPage::chooseFolder() {
    const auto folder = QFileDialog::getExistingDirectory(this, "选装有卷子的文件夹");
    if (!folder.isEmpty()) add({folder});
}
void ReadingPage::dragEnterEvent(QDragEnterEvent *e) {
    for (const auto &u : e->mimeData()->urls()) if (u.isLocalFile()) {
        const QFileInfo f(u.toLocalFile());
        if (f.isDir() || supported(f) || f.suffix().compare("doc", Qt::CaseInsensitive) == 0) return e->acceptProposedAction();
    }
}
void ReadingPage::dropEvent(QDropEvent *e) {
    QStringList paths;
    for (const auto &u : e->mimeData()->urls()) if (u.isLocalFile()) paths << u.toLocalFile();
    if (!paths.isEmpty()) { e->acceptProposedAction(); add(paths); }
}
void ReadingPage::paste(const QMimeData *data) {
    if (!imports) return emit said("先准备一个题库", true);
    if (!data) return emit said("剪贴板里没有能入库的内容", true);
    QStringList paths;
    for (const auto &u : data->urls()) if (u.isLocalFile() && supported(QFileInfo(u.toLocalFile()))) paths << u.toLocalFile();
    if (!paths.isEmpty()) return add(paths);

    // Word 复制的题文字和图两样都带，当文档；里面没有字的才当截图
    const auto image = qvariant_cast<QImage>(data->imageData());
    const bool hasText = data->hasText() && !data->text().trimmed().isEmpty();
    const bool hasDoc = data->hasFormat(Clipboard::fragment) || data->hasFormat(Platform::wsdType)
        || data->hasFormat(Platform::rtfType) || hasText;
    if (hasDoc) {
        const auto core = Core::blank();
        bool pasted = data->hasFormat(Clipboard::fragment) && core->set("paste.fragment", QString::fromUtf8(data->data(Clipboard::fragment)));
        if (!pasted) pasted = Clipboard::pasteRich(*core, *data);
        if (!pasted && hasText) pasted = core->set("paste.text", data->text());
        // 只有纯文字 RTF、没有另放普通文字时，用保留原样收下
        if (!pasted && data->hasFormat(Platform::rtfType)) pasted = Clipboard::pasteRich(*core, *data, true);
        if (pasted && core->query("blank").isEmpty() && (image.isNull() || !QString::fromUtf8(core->query("plain")).trimmed().isEmpty())) {
            QString error;
            const auto bytes = core->save(EDU_NATIVE, &error);
            if (bytes.isEmpty()) return emit said(error.isEmpty() ? "存不了粘贴的内容" : error, true);
            QTemporaryDir folder;
            const auto path = folder.filePath("粘贴 " + QDateTime::currentDateTime().toString("yyyy-MM-dd HH.mm.ss") + ".edudoc");
            QFile file(path);
            if (!file.open(QFile::WriteOnly | QFile::Truncate) || file.write(bytes) != bytes.size())
                return emit said("写不了粘贴的临时文件", true);
            file.close();
            tried([&] {
                begin(files->copyForReading(path, destination + "/" + QFileInfo(path).fileName(), 0, {}, {}, {}));
            });
            return;
        }
    }
    if (image.isNull()) return emit said("剪贴板里没有能入库的内容", true);
    QTemporaryDir folder;
    const auto path = folder.filePath("截图 " + QDateTime::currentDateTime().toString("yyyy-MM-dd HH.mm.ss") + ".png");
    if (image.save(path)) tried([&] {
        begin(files->copyForReading(path, destination + "/" + QFileInfo(path).fileName(), 0, {}, {}, {}));
    });
}

QJsonObject ReadingPage::intakeDefaults() const {
    const auto &s = queue->current();
    return {{"subject", subject}, {"reading", QJsonObject{{"solves", s.solves}, {"redraws", s.redraws}, {"sorts", s.sorts}}}};
}
void ReadingPage::begin(qint64 id) {
    tried([&] {
        current = imports->startPending(id, intakeDefaults());
        imports->setDefaults(current, {{"subject", subject}});
        at = 1;
        on = 0;
        queue->wake();
    });
    refresh();
}

void ReadingPage::add(const QStringList &given) {
    if (given.isEmpty()) return;
    if (!imports) return emit said("先准备一个题库", true);
    Plan plan;
    QStringList pictures;
    bool folders = false;
    for (const auto &path : given) {
        const QFileInfo f(path);
        folders |= f.isDir();
        const auto why = skipReason(f);
        if (!why.isEmpty()) plan.skip(f.fileName(), why);
        else if (f.isDir()) plan.folder(f);
        else if (document(f)) plan.add({f.absoluteFilePath()}, destination + "/" + f.fileName());
        else pictures << f.absoluteFilePath();
    }
    if (!pictures.isEmpty()) {
        pictures = sortedPictures(pictures);
        plan.add(pictures, destination + "/" + pictureName(pictures));
    }
    if (!folders && plan.items.isEmpty()) return emit said(skippedLines(plan.skipped).join("\n"), true);
    if (copier && copier->cancelled) return emit said("正在停止复制，稍后可以再放卷子", true);
    if (folders || given.size() > 1) {
        QDialog sheet(this);
        sheet.setWindowTitle("确认导入卷子");
        sheet.resize(520, 340);
        auto layout = Parts::column(&sheet, 16, 8);
        const auto disk = QStorageInfo(files->root());
        const bool low = disk.bytesAvailable() >= 0 && plan.bytes > disk.bytesAvailable();
        auto text = QString("找到 %1 份卷子，共 %2。").arg(plan.items.size()).arg(QLocale::c().formattedDataSize(plan.bytes, 1, QLocale::DataSizeTraditionalFormat));
        if (low) text += "\n磁盘剩余空间可能不够。请先腾出空间，或少选一些卷子。内容相同的资料会复用。";
        layout->addWidget(Parts::label(text));
        layout->addWidget(Parts::label(QString("没收的文件（%1 项）").arg(plan.skipped.size()), "caption"));
        details(layout, skippedLines(plan.skipped));
        auto buttons = Parts::row();
        buttons->addStretch();
        auto cancel = Parts::button("返回"), start = Parts::button("开始", true);
        start->setEnabled(!plan.items.isEmpty());
        buttons->addWidget(cancel);
        buttons->addWidget(start);
        layout->addLayout(buttons);
        connect(cancel, &QToolButton::clicked, &sheet, &QDialog::reject);
        connect(start, &QToolButton::clicked, &sheet, &QDialog::accept);
        open(sheet);
        if (sheet.result() != QDialog::Accepted || plan.items.isEmpty()) return;
    }
    tried([&] {
        const auto title = given.size() == 1 ? QFileInfo(given.first()).fileName() : "所选的卷子";
        imports->startBatch(title, intakeDefaults(), plan.items, plan.skipped);
        copyPending();
        refreshSoon();
    });
}

void ReadingPage::copyPending() {
    if (copier || !imports || imports->nextCopy().isEmpty()) return;
    auto state = copier = std::make_shared<Copier>();
    lastCopied = 0;
    copyThread = QThread::create([root = bank->folder(), state] {
        auto keepGoing = [&] { return !state->suspended && !state->cancelled; };
        try {
            Bank bank(root);
            Files files(bank);
            Imports imports(bank, files);
            // 同一批只对一次磁盘，已有的资料也能按内容复用。
            try { files.scan([&](qint64, qint64) { return keepGoing(); }); }
            catch (const BankError &) {}
            while (!state->suspended || state->cancelled) {
                const auto item = imports.nextCopy();
                if (item.isEmpty()) break;
                const auto id = item["id"].toInteger();
                const auto prepared = item["prepared"].toString();
                auto copy = [&](const QString &source) {
                    return files.copyForReading(source, item["target"].toString(), id, prepared,
                        QByteArray::fromHex(item["hash"].toString().toLatin1()),
                        [&](const QString &path, const QByteArray &hash) { imports.preparedCopy(id, path, hash); },
                        [&](qint64, qint64) { return keepGoing(); });
                };
                QString error;
                qint64 file = 0;
                try {
                    if (!prepared.isEmpty() || state->cancelled) {
                        try { file = copy({}); } catch (const BankError &) {}
                    }
                    if (!file && keepGoing()) {
                        QStringList sources;
                        for (const QJsonValue p : item["sources"].toArray()) sources << p.toString();
                        QList<QFileInfo> photos;
                        if (sources.size() > 1) {
                            QCryptographicHash hash(QCryptographicHash::Sha256);
                            for (const auto &path : sources) {
                                const QFileInfo info(path);
                                const auto part = FileDisk::digest(info, keepGoing);
                                if (part.isEmpty()) break;
                                photos << info;
                                hash.addData(part);
                            }
                            if (keepGoing()) file = imports.assembledPhotos(id, hash.result());
                        }
                        if (!file && keepGoing()) {
                            QTemporaryDir temp;
                            const auto source = mergePictures(sources, temp, keepGoing);
                            if (!source.isEmpty()) {
                                for (const auto &photo : photos) {
                                    const QFileInfo now(photo.filePath());
                                    if (now.size() != photo.size() || FileDisk::modified(now) != FileDisk::modified(photo))
                                        fail("合成时照片发生了变化：" + photo.fileName());
                                }
                                file = copy(source);
                            }
                        }
                    }
                } catch (const BankError &e) { error = e.text; }
                if (!file && !keepGoing()) break;
                if (!file && !imports.nextCopy()["prepared"].toString().isEmpty())
                    fail(error.isEmpty() ? "有一份已复制的卷子还没有登记" : error);
                imports.finishCopy(id, file, item["defaults"].toObject(), error);
                ++state->completed;
            }
            if (state->cancelled) imports.cancelCopies();
        } catch (const BankError &e) { state->error = e.text; }
    });
    connect(copyThread, &QThread::finished, this, [this, state] {
        if (state != copier) return;
        copyThread->wait();
        const auto error = state->error;
        updateCopyProgress();
        finishCopying();
        queue->wake();
        refreshSoon();
        if (!error.isEmpty()) emit said("复制中断：" + error + "。重新打开题库可接着复制。", true);
        else copyPending();
    });
    copyProgress->setText("正在复制卷子…");
    copyProgress->show();
    stopCopy->setEnabled(true);
    stopCopy->show();
    copyUpdates.start();
    copyThread->start();
}
void ReadingPage::updateCopyProgress() {
    if (!copier) return;
    const auto done = copier->completed.load();
    if (lastCopied == done) return;
    lastCopied = done;
    queue->wake();
    if (!copier->cancelled) copyProgress->setText(QString("已处理 %1 份，正在复制…").arg(done));
    refreshSoon();
}
void ReadingPage::stopCopying() {
    if (!copier) return;
    copier->cancelled = true;
    stopCopy->setEnabled(false);
    copyProgress->setText("正在停止复制…");
}
void ReadingPage::finishCopying() {
    copyUpdates.stop();
    if (!copyThread) return;
    copier->suspended = true;
    copyThread->wait();
    delete std::exchange(copyThread, nullptr);
    copier.reset();
    copyProgress->hide();
    stopCopy->hide();
}

void ReadingPage::retryJob(qint64 id) {
    tried([&] {
        const auto job = imports->job(id);
        if (job["isMissing"].toBool()) fail("原文件找不到了。请把卷子放回资料后再试。");
        const auto pages = imports->pages(id);
        const bool empty = !job["done"].toInt();
        for (const QJsonValue p : pages)
            if (p["status"] == "failed" || (empty && p["status"] == "empty")) imports->retry({id, p["page"].toInt()});
        imports->setPaused(id, false);
        pictured.clear();
        shown.clear();
        queue->wake();
        refreshSoon();
    });
}

void ReadingPage::report(qint64 batch) {
    if (!imports) return;
    const auto batches = imports->batches();
    if (batches.isEmpty()) return;
    QDialog sheet(this);
    sheet.setWindowTitle("导入汇总");
    sheet.resize(600, 440);
    auto layout = Parts::column(&sheet, 16, 8);
    auto history = new QComboBox;
    for (const QJsonValue b : batches) {
        history->addItem(b["title"].toString(), b["id"].toInteger());
        if (b["id"].toInteger() == batch) history->setCurrentIndex(history->count() - 1);
    }
    layout->addWidget(history);
    auto intro = Parts::label("");
    layout->addWidget(intro);
    auto view = details(layout, {});
    auto buttons = Parts::row();
    buttons->addStretch();
    auto retry = Parts::button("再试一次", true), close = Parts::button("关闭");
    buttons->addWidget(retry);
    buttons->addWidget(close);
    layout->addLayout(buttons);
    Bank::Ids failedCopies, failedJobs;
    bool waiting = false;
    auto update = [&] {
        failedCopies.clear();
        failedJobs.clear();
        waiting = false;
        const auto id = history->currentData().toLongLong();
        QStringList errors;
        int good = 0, count = 0, pending = 0, reused = 0;
        QSet<qint64> visited;
        for (const QJsonValue row : imports->batchItems(id)) {
            if (row["pending"].toBool()) { ++pending; continue; }
            const auto jobId = row["job"].toInteger();
            if (!jobId) {
                failedCopies << row["id"].toInteger();
                errors << row["name"].toString() + "　" + row["error"].toString("已从入库列表拿掉");
                continue;
            }
            if (visited.contains(jobId)) { ++reused; continue; }
            visited.insert(jobId);
            const auto j = imports->job(jobId);
            QStringList reasons;
            if (j["isMissing"].toBool()) reasons << "原文件找不到了";
            else if (j["waiting"].toInt()) {
                ++pending;
                if (!queue->problem().isEmpty() && !DocIntake::handles(j["path"].toString())) {
                    waiting = true;
                    errors << row["name"].toString() + "　等 AI 服务：" + queue->problem();
                }
            }
            if (j["done"].toInt()) {
                good += !j["waiting"].toInt() && !j["failed"].toInt() && !j["isMissing"].toBool();
                count += j["drafts"].toInt() + j["saved"].toInt() + j["skipped"].toInt();
            } else if (!j["waiting"].toInt() && !j["failed"].toInt() && !j["isMissing"].toBool()) reasons << "没有认出试题";
            if (j["failed"].toInt()) for (const QJsonValue p : imports->pages(jobId))
                if (p["status"] == "failed" && !reasons.contains(p["error"].toString())) reasons << p["error"].toString();
            if (!reasons.isEmpty()) {
                failedJobs << jobId;
                errors << row["name"].toString() + "　" + reasons.join("；");
            }
        }
        intro->setText(QString("认成 %1 份，已认出 %2 道。%3 份有失败，%4 份在等。")
            .arg(good).arg(count).arg(failedCopies.size() + failedJobs.size()).arg(pending)
            + (reused ? QString("另有 %1 份内容相同，已经复用。").arg(reused) : QString()));
        const auto skipped = batches[history->currentIndex()]["skipped"].toArray();
        lines(view, errors, errors.size());
        if (!skipped.isEmpty()) {
            view->appendPlainText(QString("\n放卷子时没收的 %1 项").arg(skipped.size()));
            const auto names = skippedLines(skipped);
            view->appendPlainText(names.mid(0, 200).join('\n'));
            if (names.size() > 200) view->appendPlainText(QString("还有 %1 项。").arg(names.size() - 200));
        }
        retry->setEnabled(waiting || !failedJobs.isEmpty() || (!failedCopies.isEmpty() && !(copier && copier->cancelled)));
    };
    update();
    connect(history, &QComboBox::currentIndexChanged, &sheet, update);
    connect(close, &QToolButton::clicked, &sheet, &QDialog::reject);
    connect(retry, &QToolButton::clicked, &sheet, &QDialog::accept);
    open(sheet);
    if (sheet.result() != QDialog::Accepted) return;
    tried([&] {
        if (!(copier && copier->cancelled)) for (auto id : failedCopies) imports->retryCopy(id);
        for (auto id : failedJobs) retryJob(id);
        announced.remove(history->currentData().toLongLong());
        queue->wake();
        copyPending();
        refreshSoon();
    });
}

void ReadingPage::acceptBatch() {
    if (!imports || !toSave.isEmpty()) return;
    for (const QJsonValue j : imports->list()) if (j["drafts"].toInt()) toSave << j["id"].toInteger();
    if (toSave.isEmpty()) return;
    checking = true;
    savingAt = savedPapers = savedQuestions = readyQuestions = remainingQuestions = 0;
    plannedQuestions.clear();
    readyToSave.clear();
    saveErrors.clear();
    saveAll->setEnabled(false);
    saveAll->setText("正在数待校对的题…");
    stopSave->show();
    saving.start();
}
void ReadingPage::acceptNext() {
    if (savingAt == toSave.size()) {
        if (!checking) return saveFinished(false);
        checking = false;
        plannedQuestions.clear();
        if (!readyQuestions) {
            saveFinished(false);
            return emit said("没有可以直接入库的题，请先看一眼有疑问的题", false);
        }
        QDialog sheet(this);
        sheet.setWindowTitle("一起存进题库");
        auto layout = Parts::column(&sheet, 16, 10);
        layout->addWidget(Parts::label(QString("%1 份里 %2 道没有疑问，全部存进题库？剩下 %3 道要看一眼。")
            .arg(toSave.size()).arg(readyQuestions).arg(remainingQuestions)));
        auto buttons = Parts::row();
        buttons->addStretch();
        auto cancel = Parts::button("返回"), save = Parts::button("全部存进题库", true);
        buttons->addWidget(cancel);
        buttons->addWidget(save);
        layout->addLayout(buttons);
        connect(cancel, &QToolButton::clicked, &sheet, &QDialog::reject);
        connect(save, &QToolButton::clicked, &sheet, &QDialog::accept);
        open(sheet);
        if (sheet.result() != QDialog::Accepted) return saveFinished(true);
        savingAt = 0;
        saving.start();
        return;
    }
    const auto job = toSave[savingAt++];
    try {
        Bank::Ids ids;
        const auto allowed = readyToSave.value(job);
        if (checking || !allowed.isEmpty()) {
            const QSet<qint64> chosen(allowed.begin(), allowed.end());
            for (const QJsonValue row : imports->drafts(job)) {
                if (row["status"] != "waiting") continue;
                const auto id = row["id"].toInteger();
                if (checking) {
                    if (isReady(row.toObject())) {
                        const auto exact = fingerprint(row["question"]["body"].toObject()).exact;
                        if (!plannedQuestions.contains(exact)) { plannedQuestions.insert(exact); ids << id; continue; }
                    }
                    ++remainingQuestions;
                } else if (chosen.contains(id) && isReady(row.toObject())) ids << id;
            }
        }
        if (checking && !ids.isEmpty()) {
            readyQuestions += ids.size();
            readyToSave.insert(job, ids);
        } else if (!checking && !ids.isEmpty()) {
            savedQuestions += imports->accept(ids, true).size();
            ++savedPapers;
        }
    } catch (const BankError &e) {
        QString title = QString("卷子 %1").arg(job);
        try { title = imports->job(job)["title"].toString(); } catch (const BankError &) {}
        saveErrors << title + "　" + e.text;
    }
    if (!checking) {
        saveAll->setText(QString("入库进度 %1/%2 份").arg(savingAt).arg(toSave.size()));
        refreshSoon();
    }
    saving.start();
}
void ReadingPage::saveFinished(bool stopped) {
    saving.stop();
    toSave.clear();
    readyToSave.clear();
    plannedQuestions.clear();
    stopSave->hide();
    saveAll->setText("把没有疑问的全部入库");
    if (savedQuestions) emit bankChanged();
    if (savedQuestions || !saveErrors.isEmpty() || stopped) {
        const auto result = QString("%1%2 份共 %3 道已存进题库。")
            .arg(stopped ? "已停止。": "").arg(savedPapers).arg(savedQuestions);
        emit said(result + (saveErrors.isEmpty() ? QString() : "\n" + saveErrors.join('\n')), !saveErrors.isEmpty());
    }
    refresh();
}
