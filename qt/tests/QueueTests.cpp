#include "AiSheet.h"
#include "Core.h"
#include "DocIntake.h"
#include "ReadingQueue.h"
#include <QBuffer>
#include <QComboBox>
#include <QElapsedTimer>
#include <QFile>
#include <QImageReader>
#include <QLabel>
#include <QLineEdit>
#include <QPainter>
#include <QPdfWriter>
#include <QScopedValueRollback>
#include <QTemporaryDir>
#include <QToolButton>
#include <QtTest>
#include "Wine.h"

namespace {
struct Library {
    QTemporaryDir dir;
    Bank bank{dir.path()};
    Files files{bank};
    Imports imports{bank, files};

    qint64 job(const QString &name, int pages) {
        files.scan();
        for (const QJsonValue file : files.list())
            if (file["path"] == name) return imports.start(file["id"].toInteger(), pages);
        throw BankError{"测试资料没有入库"};
    }

    void pdf(const QString &name, int pages) {
        QPdfWriter writer(files.place(name));
        writer.setResolution(72);
        QPainter p(&writer);
        QVERIFY(p.isActive());
        for (int i = 1; i <= pages; ++i) {
            if (i > 1) QVERIFY(writer.newPage());
            p.drawText(30, 30, QString("第 %1 页").arg(i));
        }
    }

    void image(const QString &name) {
        QImage image(100, 50, QImage::Format_RGB32);
        image.fill(Qt::white);
        QVERIFY(image.save(files.place(name)));
    }

    QString status(qint64 job, int page = 1) {
        return imports.pages(job).at(page - 1)["status"].toString();
    }
};

struct Starts {
    struct Call {
        QSize size;
        Reader::Options options;
        Reading::Done done;
    };
    QList<Call> calls;
    void watch(ReadingQueue &queue) {
        queue.startHook = [this](const QImage &image, const Reader::Options &options, Reading::Done done) {
            calls << Call{image.size(), options, std::move(done)};
            return std::make_unique<QObject>();
        };
    }
};

QJsonObject draft(const QString &number, const QString &stem, bool goesOn = false) {
    return {{"question", QJsonObject{{"type_id", "solution"}, {"source_number", number},
                {"body", QJsonObject{{"kind", "solution"}, {"stem", stem}}}}},
            {"layout", QJsonObject{{"goesOn", goesOn}}}};
}

Reading::Result success(const QString &stem = "求函数的值") {
    Reading::Result result;
    result.drafts << draft("1", stem);
    return result;
}

QToolButton *button(AiSheet &sheet, const QString &text) {
    for (auto b : sheet.findChildren<QToolButton *>()) if (b->text() == text) return b;
    return nullptr;
}
}

class QueueTests : public QObject {
    Q_OBJECT
    QTemporaryDir settings;
private slots:
    void initTestCase() {
        QVERIFY(settings.isValid());
        qputenv("PAPERSMITH_AI_CONFIG", QFile::encodeName(settings.filePath("AI.json")));
    }

    /// Word、学案在本机认：不用密钥，也不等前面的扫描件；题框、页码、答案都对得上，能重认
    void documents() {
        Core::start();
        const auto core = Core::blank();
        QStringList lines{"一、单项选择题", "1．已知 $x^2=1$，则 $x=$（　　）", "A．$1$　B．$-1$　C．$\\pm 1$　D．$0$", "二、填空题", "3．$2+3=$ ____，$2\\times 3=$ ____．", "三、解答题"};
        for (int i = 0; i < 60; ++i) lines << (i ? "补充的一行" : "4．证明下面的结论．");
        lines << "5．（12 分）求函数的值域．" << "参考答案" << "1．C　3．$5$；$6$" << "4．略" << "5．解：值域为 $[0,1]$．";
        QVERIFY(core->set("paste.marked", lines.join("\n")));
        QString error;
        Library lib;
        auto put = [&](const QString &name, const QByteArray &bytes) { QFile f(lib.files.place(name)); QVERIFY(f.open(QFile::WriteOnly)); f.write(bytes); };
        put("练习.docx", core->save(EDU_WORD, &error));
        QCOMPARE(error, QString());
        put("练习.edudoc", core->save(EDU_NATIVE, &error));
        put("坏的.docx", "不是 Word");
        lib.image("甲.png");
        const auto scan = lib.job("甲.png", 1);

        QVERIFY(!ReadingQueue::count(lib.files.place("坏的.docx"), &error));
        QVERIFY(error.contains("坏的.docx"));
        QVERIFY(ReadingQueue::picture(lib.files.place("坏的.docx"), 1, 1000).isNull());
        QVERIFY(!DocIntake::handles("a.doc") && DocIntake::handles("A.DOCX"));

        for (const QString name : {"练习.docx", "练习.edudoc"}) {
            const int pages = ReadingQueue::count(lib.files.place(name), &error);
            QVERIFY2(pages >= 2, qPrintable(name + error));
            const auto shown = ReadingQueue::picture(lib.files.place(name), pages, 1000);
            QCOMPARE(shown.height(), 1000);
            QVERIFY(ReadingQueue::picture(lib.files.place(name), pages + 1, 1000).isNull());
            const auto job = lib.job(name, pages);
            ReadingQueue queue(lib.bank, lib.files, lib.imports);
            queue.setSettings({}); // 没有密钥
            QTRY_COMPARE(lib.imports.job(job)["waiting"].toInt(), 0);
            QCOMPARE(lib.status(scan), "waiting");
            QCOMPARE(lib.imports.drafts(job).size(), 4);
            auto at = [&](int i) { return QJsonValue(lib.imports.drafts(job)[i]); };
            QStringList numbers;
            for (int i = 0; i < 4; ++i) numbers << at(i)["question"]["source_number"].toString();
            QCOMPARE(numbers, QStringList({"1", "3", "4", "5"}));
            QCOMPARE(at(0)["question"]["type_id"].toString(), "single_choice");
            QCOMPARE(at(0)["question"]["body"]["answer"].toArray(), QJsonArray{"C"});
            QCOMPARE(at(0)["question"]["source_exam"].toString(), "练习");
            QCOMPARE(at(1)["question"]["body"]["blanks"][0]["answer"].toString(), "$5$");
            QCOMPARE(at(1)["question"]["body"]["blanks"][1]["answer"].toString(), "$6$");
            QVERIFY(at(1)["layout"]["unsure"].toString().contains("从 1 跳到 3"));
            QCOMPARE(at(3)["question"]["body"]["solution"].toString(), "解：值域为 $[0,1]$．");
            QCOMPARE(at(3)["page"].toInt(), pages);
            // 第 4 题跨页，每页一块，都在纸里
            const auto blocks = at(2)["layout"]["regions"].toArray();
            QCOMPARE(blocks.size(), pages);
            for (int i = 0; i < blocks.size(); ++i) {
                QCOMPARE(blocks[i]["page"].toInt(), i + 1);
                QVERIFY(blocks[i]["rect"][1].toDouble() >= 0 && blocks[i]["rect"][1].toDouble() < blocks[i]["rect"][3].toDouble() && blocks[i]["rect"][3].toDouble() <= 1);
            }
            lib.imports.retry({job, 1});
            queue.wake();
            QTRY_COMPARE(lib.imports.job(job)["waiting"].toInt(), 0);
            QCOMPARE(lib.imports.drafts(job).size(), 4);
        }
    }

    void pagesAndOptions() {
        if (isWine()) QSKIP("Wine 打不开 PDF");
        Library lib;
        lib.pdf("卷子.pdf", 3);
        QFile bad(lib.files.place("坏图.png"));
        QVERIFY(bad.open(QIODevice::WriteOnly));
        QCOMPARE(bad.write("坏图"), 6);
        bad.close();

        QString error;
        QCOMPARE(ReadingQueue::count(lib.files.place("卷子.pdf"), &error), 3);
        QVERIFY(error.isEmpty());
        QCOMPARE(ReadingQueue::count(bad.fileName(), &error), 0);
        QVERIFY(!error.isEmpty());
        const auto job = lib.job("卷子.pdf", 3), broken = lib.job("坏图.png", 1);
        lib.imports.setDefaults(job, {{"reading", QJsonObject{
            {"isMarked", false}, {"hidesName", false}, {"isCareful", false},
            {"masks", QJsonObject{{"1", QJsonArray{QJsonValue(QJsonArray{0.125, 0.25, 0.5, 0.75})}}}}
        }}});
        Starts starts;
        ReadingQueue queue(lib.bank, lib.files, lib.imports);
        starts.watch(queue);
        queue.setLimit(2);
        int peak = 0;
        connect(&queue, &ReadingQueue::stateChanged, &queue, [&] { peak = qMax(peak, queue.running()); });
        QTRY_COMPARE(starts.calls.size(), 2);
        QCOMPARE(queue.running(), 2);
        QCOMPARE(lib.status(job, 3), "waiting");
        QCOMPARE(starts.calls.at(0).size.height(), 4300);
        const auto first = starts.calls.at(0).options;
        QVERIFY(!first.isMarked);
        QVERIFY(!first.hidesName);
        QCOMPARE(first.masks, QList<QRectF>{QRectF(0.125, 0.25, 0.375, 0.5)});
        QVERIFY(starts.calls.at(1).options.masks.isEmpty());

        auto result = success();
        result.title = "  高一数学（上） 周末作业   No. 01  ";
        result.input = 4;
        result.output = 3;
        starts.calls.at(0).done(result);
        QTRY_COMPARE(starts.calls.size(), 3);
        result = success("证明等式");
        result.title = "另一份卷子";
        result.drafts << draft("2", "接着前页的另一道题", true);
        starts.calls.at(2).done(result);
        Reading::Result empty;
        empty.isEmpty = true;
        starts.calls.at(1).done(empty);
        QTRY_COMPARE(lib.status(broken), "failed");
        QTRY_COMPARE(queue.running(), 0);
        QCOMPARE(peak, 2);
        QCOMPARE(queue.input(), 4);
        QCOMPARE(queue.output(), 3);
        QCOMPARE(lib.status(job), "done");
        QCOMPARE(lib.status(job, 2), "empty");
        QCOMPARE(lib.status(job, 3), "done");
        QVERIFY(!lib.imports.pages(broken).at(0)["error"].toString().isEmpty());
        QVERIFY(queue.problem().isEmpty());
        const auto title = QString("高一数学（上）周末作业 No.01");
        QCOMPARE(lib.imports.defaults(job)["source_exam"].toString(), title);
        const auto drafts = lib.imports.drafts(job);
        QCOMPARE(drafts.size(), 3);
        QCOMPARE(drafts.at(0)["question"]["source_exam"].toString(), title);
        QCOMPARE(drafts.at(1)["question"]["source_exam"].toString(), "另一份卷子");
        QVERIFY(!drafts.at(2)["question"].toObject().contains("source_exam"));
    }

    void pageErrorAndServiceStop() {
        if (isWine()) QSKIP("Wine 打不开 PDF");
        Library lib;
        lib.pdf("卷子.pdf", 3);
        const auto job = lib.job("卷子.pdf", 3);
        Starts starts;
        ReadingQueue queue(lib.bank, lib.files, lib.imports);
        queue.setLimit(2);
        starts.watch(queue);
        QTRY_COMPARE(starts.calls.size(), 2);
        QVERIFY(starts.calls.at(0).options.isMarked);
        QVERIFY(starts.calls.at(0).options.hidesName);

        Reading::Result page;
        page.error = "回答读不懂";
        starts.calls.at(0).done(page);
        QTRY_COMPARE(starts.calls.size(), 3);
        QCOMPARE(lib.status(job), "reading");
        starts.calls.at(2).done(page);
        QTRY_COMPARE(starts.calls.size(), 4);
        QCOMPARE(lib.status(job), "failed");

        Reading::Result service;
        service.error = "密钥已失效";
        service.isService = true;
        starts.calls.at(1).done(service);
        QTRY_COMPARE(queue.problem(), service.error);
        QCOMPARE(queue.running(), 0);
        QCOMPARE(lib.status(job, 2), "waiting");
        QCOMPARE(lib.status(job, 3), "waiting");
        QCOMPARE(lib.imports.waiting(3).size(), 2);
        starts.calls.at(3).done(success());

        queue.wake();
        QTRY_COMPARE(starts.calls.size(), 6);
        QVERIFY(queue.problem().isEmpty());
        QCOMPARE(lib.status(job, 3), "reading");
        lib.imports.setDefaults(job, {{"source_exam", "手填的卷名"}});
        auto found = success();
        found.title = "识别出来的卷名";
        starts.calls.at(4).done(found);
        starts.calls.at(5).done(success());
        QTRY_COMPARE(queue.running(), 0);
        QCOMPARE(lib.status(job, 2), "done");
        QCOMPARE(lib.status(job, 3), "done");
        QCOMPARE(lib.imports.defaults(job)["source_exam"].toString(), "手填的卷名");
        QCOMPARE(lib.imports.drafts(job).at(0)["question"]["source_exam"].toString(), found.title);
    }

    void missingKey() {
        Library lib;
        lib.image("原卷.png");
        const auto job = lib.job("原卷.png", 1);
        ReadingQueue queue(lib.bank, lib.files, lib.imports);
        QTRY_VERIFY(queue.problem().contains("密钥"));
        QCOMPARE(queue.running(), 0);
        QCOMPARE(lib.status(job), "waiting");
    }

    void backoff() {
        const QScopedValueRollback delays(ReadingQueue::retryDelaysMs, std::array<int, 3>{30, 55, 80});
        Library lib;
        lib.image("原卷.png");
        const auto job = lib.job("原卷.png", 1);
        Starts starts;
        ReadingQueue queue(lib.bank, lib.files, lib.imports);
        starts.watch(queue);
        QTRY_COMPARE(starts.calls.size(), 1);
        Reading::Result error;
        error.error = "请求太频繁";
        error.isService = error.canRetry = true;
        for (int i = 0; i < 3; ++i) {
            QElapsedTimer elapsed;
            elapsed.start();
            starts.calls.at(i).done(error);
            QTRY_COMPARE(starts.calls.size(), i + 2);
            QVERIFY(elapsed.elapsed() >= ReadingQueue::retryDelaysMs[i]);
            QCOMPARE(lib.status(job), "reading");
            QVERIFY(queue.problem().isEmpty());
        }
        starts.calls.at(3).done(error);
        QTRY_COMPARE(queue.problem(), error.error);
        QCOMPARE(lib.status(job), "waiting");
        QCOMPARE(queue.running(), 0);

        queue.wake();
        QTRY_COMPARE(starts.calls.size(), 5);
        QElapsedTimer elapsed;
        elapsed.start();
        error.seconds = 1;
        starts.calls.at(4).done(error);
        QTRY_COMPARE(starts.calls.size(), 6);
        QVERIFY(elapsed.elapsed() >= 1000);
        starts.calls.at(5).done(success());
        QTRY_COMPARE(lib.status(job), "done");
    }

    void stale_data() {
        QTest::addColumn<QString>("action");
        QTest::newRow("暂停") << QString("暂停");
        QTest::newRow("拿掉") << QString("拿掉");
        QTest::newRow("重认") << QString("重认");
        QTest::newRow("跳过") << QString("跳过");
        QTest::newRow("停下") << QString("停下");
        QTest::newRow("全部停下") << QString("全部停下");
    }

    void stale() {
        QFETCH(QString, action);
        Library lib;
        lib.image("原卷.png");
        const auto job = lib.job("原卷.png", 1);
        Starts starts;
        ReadingQueue queue(lib.bank, lib.files, lib.imports);
        starts.watch(queue);
        QTRY_COMPARE(starts.calls.size(), 1);
        if (action == "暂停") {
            lib.imports.setPaused(job, true);
            QCOMPARE(lib.status(job), "waiting");
            QVERIFY(lib.imports.waiting(1).isEmpty());
            lib.imports.setPaused(job, false);
        } else if (action == "拿掉") lib.imports.remove(job);
        else if (action == "重认") lib.imports.retry({job, 1});
        else if (action == "跳过") lib.imports.skipPage({job, 1});
        else {
            if (action == "停下") queue.stop(job);
            else queue.stopAll();
            QCOMPARE(queue.running(), 0);
            QCOMPARE(lib.imports.waiting(1).size(), 1);
        }
        const bool retry = action != "拿掉" && action != "跳过";
        queue.wake();
        if (retry) QTRY_COMPARE(starts.calls.size(), 2);

        auto late = success("过期的题干");
        late.title = "过期的卷头";
        starts.calls.at(0).done(late);
        QCoreApplication::processEvents();
        if (action == "拿掉") {
            QVERIFY(lib.imports.list().isEmpty());
            QCOMPARE(queue.running(), 0);
        } else {
            QCOMPARE(lib.status(job), retry ? "reading" : "empty");
            QVERIFY(lib.imports.drafts(job).isEmpty());
            QVERIFY(lib.imports.defaults(job)["source_exam"].toString().isEmpty());
        }
        if (retry) {
            starts.calls.at(1).done(success("新的题干"));
            QTRY_COMPARE(lib.status(job), "done");
            QCOMPARE(lib.imports.drafts(job).at(0)["question"]["body"]["stem"].toString(), "新的题干");
        }
    }

    void reopen() {
        QTemporaryDir temp;
        qint64 job = 0;
        Starts previous;
        {
            Bank bank(temp.path());
            Files files(bank);
            Imports imports(bank, files);
            QImage image(20, 20, QImage::Format_RGB32);
            image.fill(Qt::white);
            QVERIFY(image.save(files.place("原卷.png")));
            files.scan();
            job = imports.start(files.list().first()["id"].toInteger(), 1);
            ReadingQueue queue(bank, files, imports);
            previous.watch(queue);
            QTRY_COMPARE(previous.calls.size(), 1);
        }
        previous.calls.at(0).done(success("迟到"));
        {
            Bank bank(temp.path());
            Files files(bank);
            Imports imports(bank, files);
            Starts starts;
            ReadingQueue queue(bank, files, imports);
            starts.watch(queue);
            QTRY_COMPARE(starts.calls.size(), 1);
            starts.calls.at(0).done(success());
            QTRY_COMPARE(imports.job(job)["done"].toInt(), 1);
            QCOMPARE(imports.drafts(job).size(), 1);
        }
    }

    void pictureDirectionAndSize() {
        QTemporaryDir temp;
        QImage source(120, 60, QImage::Format_RGB32);
        source.fill(Qt::red);
        QPainter p(&source);
        p.fillRect(60, 0, 60, 60, Qt::blue);
        p.end();
        QByteArray bytes;
        QBuffer output(&bytes);
        QVERIFY(output.open(QIODevice::WriteOnly));
        QVERIFY(source.save(&output, "JPEG", 95));
        // EXIF 方向 6，顺时针旋转 90 度
        bytes.insert(2, QByteArray::fromHex("ffe1002245786966000049492a0008000000010012010300010000000600000000000000"));
        const auto file = temp.filePath("拍照.jpg");
        QFile f(file);
        QVERIFY(f.open(QIODevice::WriteOnly));
        QCOMPARE(f.write(bytes), bytes.size());
        f.close();
        QCOMPARE(ReadingQueue::count(file), 1);
        const auto full = ReadingQueue::picture(file, 1, 200);
        QCOMPARE(full.size(), QSize(60, 120));
        QVERIFY(full.pixelColor(30, 20).red() > 200);
        QVERIFY(full.pixelColor(30, 100).blue() > 200);
        QCOMPARE(ReadingQueue::picture(file, 1, 40).size(), QSize(20, 40));
        QVERIFY(ReadingQueue::picture(file, 2, 200).isNull());
    }

    void closeUpMask() {
        QImage page(100, 30, QImage::Format_RGB32);
        page.fill(Qt::black);
        Reader::Options options;
        options.isMarked = false;
        options.masks << QRectF(0.1, 0, 0.2, 1);
        Reader::Prepared prepared;
        prepared.hidden << QRectF(0.7, 0, 0.2, 1);
        Reader::Panel panel;
        panel.place = page.rect();
        panel.layout.right = 100;
        panel.rows << Layout::Row{QRectF(page.rect())};
        prepared.panels << panel;
        Reply::Question question;
        question.first = question.last = 1;
        const auto image = Reader::closeUp(prepared, page, options, question);
        QCOMPARE(image.size(), page.size());
        QCOMPARE(image.pixelColor(20, 15), QColor(Qt::white));
        QCOMPARE(image.pixelColor(80, 15), QColor(Qt::white));
        QCOMPARE(image.pixelColor(50, 15), QColor(Qt::black));
    }

    void sheet() {
        QTemporaryDir temp;
        const auto file = temp.filePath("AI.json");
        const QString firstKey = "测试密钥-abcdef1234";
        const QString customKey = "另一条测试密钥-abcdef5678";
        const Ai::Settings original{"deepseek", Ai::services().first().url, "deepseek-flash", {}, firstKey};
        QVERIFY(original.save(file));
        QVERIFY((Ai::Settings{"custom", "https://example.invalid/v1", "原模型", "high", customKey}).save(file));
        QVERIFY(original.save(file));
        AiSheet sheet(nullptr, file);
        auto service = sheet.findChild<QComboBox *>("service");
        auto model = sheet.findChild<QComboBox *>("model");
        auto effort = sheet.findChild<QComboBox *>("effort");
        auto address = sheet.findChild<QLineEdit *>("address");
        auto key = sheet.findChild<QLineEdit *>("key");
        auto save = button(sheet, "保存");
        QVERIFY(service && model && effort && address && key && save);
        QVERIFY(address->isHidden());
        QVERIFY(button(sheet, "用 GeoSketch 里填过的")->isHidden());
        QCOMPARE(key->echoMode(), QLineEdit::Password);
        QCOMPARE(key->text(), QString());
        QCOMPARE(key->placeholderText(), "已填好，末四位 1234");
        QCOMPARE(effort->currentData().toString(), "low");

        model->setCurrentIndex(model->findData("deepseek-v4-pro"));
        QVERIFY(model->currentText().contains("不能看图"));
        QVERIFY(!save->isEnabled());
        service->setCurrentIndex(service->findData("kimi"));
        QVERIFY(address->isHidden());
        QVERIFY(model->isEditable());
        QVERIFY(model->currentText().isEmpty());

        service->setCurrentIndex(service->findData("custom"));
        QVERIFY(!address->isHidden());
        QVERIFY(button(sheet, "去哪儿拿密钥")->isHidden());
        QCOMPARE(key->placeholderText(), "已填好，末四位 5678");
        QCOMPARE(key->text(), QString());
        for (const auto label : sheet.findChildren<QLabel *>()) {
            QVERIFY(!label->text().contains(firstKey));
            QVERIFY(!label->text().contains(customKey));
        }

        address->setText("https://example.invalid/新地址");
        model->setEditText("新模型");
        effort->setCurrentIndex(effort->findData("max"));
        save->click();
        const auto saved = Ai::Settings::load(file);
        QCOMPARE(saved.service, "custom");
        QCOMPARE(saved.model, "新模型");
        QCOMPARE(saved.url, "https://example.invalid/新地址");
        QCOMPARE(saved.effort, "max");
        QCOMPARE(saved.key, customKey);
        QCOMPARE(sheet.chosen().key, customKey);
        QCOMPARE(Ai::Settings::load(file, "deepseek").key, firstKey);
    }
};

QTEST_MAIN(QueueTests)
#include "QueueTests.moc"
