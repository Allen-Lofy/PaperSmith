#include "Core.h"
#include "DraftAnswers.h"
#include "DraftHelper.h"
#include "QueueRetry.h"
#include <QBuffer>
#include <QElapsedTimer>
#include <QFile>
#include <QJsonDocument>
#include <QPainter>
#include <QScopedValueRollback>
#include <QTemporaryDir>
#include <QtTest>

namespace {
QImage image(QColor color = Qt::white) {
    QImage out(80, 40, QImage::Format_RGB32);
    out.fill(color);
    return out;
}
QJsonObject response(const QString &answer, const QString &solution = {}) {
    return {{"answer", answer}, {"solution", solution}, {"blanks", QJsonArray()}, {"parts", QJsonArray()}};
}
QJsonObject draft(QJsonObject body, QJsonObject layout = {}, const QString &type = "solution") {
    if (!body.contains("kind")) body["kind"] = "solution";
    return {{"question", QJsonObject{{"subject", "数学"}, {"type_id", type}, {"body", body}}}, {"layout", layout}};
}
QJsonObject plain(const QString &stem = "求值") { return draft({{"stem", stem}}); }
QJsonObject compiled() {
    const QJsonObject line{{"kind", "line"}, {"points", QJsonArray{QJsonArray{2, 2}, QJsonArray{38, 78}}}, {"width", 2}};
    return {{"figure", QJsonObject{{"papersmith", "figure"}, {"figure", QJsonObject{{"width", 40}, {"height", 80}, {"shapes", QJsonArray{line}}, {"labels", QJsonArray()}}}, {"pictures", QJsonObject()}}},
        {"width", 14.11}, {"height", 28.22}};
}
QJsonObject together(qsizetype count) {
    QJsonArray figures;
    for (qsizetype i = 0; i < count; ++i) figures << compiled();
    return {{"figures", figures}};
}
const QJsonObject same{{"same", true}, {"differences", QJsonArray()}, {"script", ""}};
QJsonObject different(const QString &script) { return {{"same", false}, {"differences", QJsonArray{"少了一条线"}}, {"script", script}}; }
const QJsonObject drawn{{"script", "初稿"}};

struct Library {
    QTemporaryDir dir;
    Bank bank{dir.path()};
    Files files{bank};
    Imports imports{bank, files};
    qint64 job = 0;
    QString original;
    explicit Library(int pages = 1, const QString &name = "原卷.png") { job = start(name, pages); }
    qint64 start(const QString &name, int pages) {
        QFile f(files.place(name));
        if (!f.open(QFile::WriteOnly) || f.write(name.toUtf8()) != name.toUtf8().size()) fail("写不了测试卷");
        f.close();
        return imports.start(files.scan()["added"].toArray().first().toInteger(), pages);
    }
    void options(bool solve, bool redraw = false) {
        imports.setDefaults(job, {{"reading", QJsonObject{{"solves", solve}, {"redraws", redraw}}}});
    }
    void store(const QJsonArray &drafts, int page = 1) { imports.store({job, page}, drafts); }
    qint64 id(int i = 0) const { return imports.drafts(job).at(i)["id"].toInteger(); }
    QJsonObject get(qint64 id) const { return imports.draft(id); }
    QJsonObject body(qint64 id) const { return get(id).value("question")["body"].toObject(); }
    QString status(qint64 id, const QString &kind = "solve") const { return get(id).value("help")[kind]["status"].toString(); }
    QString picture(QColor color = Qt::red) {
        QByteArray png;
        QBuffer buffer(&png);
        if (!buffer.open(QIODevice::WriteOnly) || !image(color).save(&buffer, "PNG")) fail("写不了测试配图");
        return bank.addPicture(png)["key"].toString();
    }
    QJsonObject withPicture(const QString &stem = "求图中的长度", const QString &key = {}) {
        if (original.isEmpty()) original = picture();
        return draft({{"stem", stem},
            {"figures", QJsonArray{QJsonObject{{"asset", key.isEmpty() ? original : key}, {"width", 0.4}, {"aspect", 0.5}, {"at", 0}}}}},
            {{"figures", QJsonArray{QJsonObject{{"path", QJsonArray{"figures", 0}}, {"page", 1}, {"rect", QJsonArray{0, 0, 1, 1}}}}}});
    }
};

struct Calls {
    struct Call { QString prompt, effort; QList<QImage> pictures; DraftHelper::Done done; };
    QList<Call> list;
    void watch(DraftHelper &helper) {
        helper.askHook = [this](const QString &prompt, const QList<QImage> &pictures, const QString &effort, DraftHelper::Done done) {
            list << Call{prompt, effort, pictures, std::move(done)};
            return std::make_unique<QObject>();
        };
    }
    void send(int i, const Ai::Answer &answer) const {
        const auto done = list.at(i).done;
        done(answer);
    }
    void send(int i, const QString &raw) const {
        Ai::Answer answer;
        answer.text = raw;
        answer.input = 3;
        answer.output = 2;
        send(i, answer);
    }
    void send(int i, const QJsonObject &reply) const {
        send(i, QString::fromUtf8(QJsonDocument(reply).toJson(QJsonDocument::Compact)));
    }
};
}

class HelperTests : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { Core::start(); }

    void disabledAndExplicit() {
        Library lib(2);
        QCOMPARE(lib.imports.defaults(lib.job).value("reading")["solves"], QJsonValue(false));
        QCOMPARE(lib.imports.defaults(lib.job).value("reading")["redraws"], QJsonValue(false));
        auto uncertain = plain();
        uncertain["layout"] = QJsonObject{{"unsure", "题干有污点"}};
        lib.store({uncertain});
        auto id = lib.id();
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QCoreApplication::processEvents();
        QCOMPARE(calls.list.size(), 0);
        lib.imports.want({id}, "solve");
        helper.wake();
        QCoreApplication::processEvents();
        QCOMPARE(calls.list.size(), 0);
        lib.store({}, 2);
        helper.wake();
        QTRY_COMPARE(calls.list.size(), 1);
        calls.send(0, response("3", "第一次写"));
        QTRY_COMPARE(calls.list.size(), 2);
        calls.send(1, response("3"));
        QTRY_COMPARE(lib.status(id), "done");
        lib.imports.want({id}, "solve");
        helper.wake();
        QTRY_COMPARE(calls.list.size(), 3);
        calls.send(2, response("3", "重写"));
        QTRY_COMPARE(calls.list.size(), 4);
        calls.send(3, response("3"));
        QTRY_COMPARE(lib.body(id)["solution"].toString(), "重写");
    }

    void agreement_data() {
        QTest::addColumn<QString>("second");
        QTest::addColumn<bool>("agrees");
        QTest::addColumn<QString>("third");
        QTest::addColumn<QString>("answer");
        QTest::addColumn<bool>("differs");
        QTest::newRow("两次相同") << QString("1/2") << false << QString() << QString("0.5") << false;
        QTest::newRow("写法不同，问了是一回事") << QString("二分之一") << true << QString() << QString("0.5") << false;
        QTest::newRow("第三次同第一次") << QString("2") << false << QString("1/2") << QString("0.5") << true;
        QTest::newRow("第三次同第二次") << QString("2") << false << QString("2.0") << QString("2.0") << true;
        QTest::newRow("三次各异") << QString("2") << false << QString("3") << QString("3") << true;
    }
    void agreement() {
        QFETCH(QString, second);
        QFETCH(QString, third);
        QFETCH(bool, agrees);
        QFETCH(QString, answer);
        QFETCH(bool, differs);
        Library lib;
        lib.options(true);
        lib.store({plain()});
        const auto id = lib.id();
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        helper.setSettings({"custom", {}, "测试", "low", {}});
        QTRY_COMPARE(calls.list.size(), 1);
        QVERIFY(calls.list.at(0).prompt.contains("求值"));
        auto first = response("0.5", "解析里藏着第一次的答案");
        first["unsure"] = "阴影很淡";
        calls.send(0, first);
        QTRY_COMPARE(calls.list.size(), 2);
        QVERIFY(!calls.list.at(1).prompt.contains("解析里藏着第一次的答案"));
        QCOMPARE(calls.list.at(0).effort, "high");
        QCOMPARE(calls.list.at(1).effort, "low");
        calls.send(1, response(second));
        if (agrees || !third.isEmpty()) {
            QTRY_COMPARE(calls.list.size(), 3);
            QVERIFY(calls.list.at(2).prompt.contains(second) && !calls.list.at(2).prompt.contains("解析里藏着第一次的答案"));
            calls.send(2, QJsonObject{{"same", agrees}});
        }
        if (!third.isEmpty()) {
            QTRY_COMPARE(calls.list.size(), 4);
            QCOMPARE(calls.list.at(2).effort, "low");
            QCOMPARE(calls.list.at(3).prompt, calls.list.at(0).prompt);
            QCOMPARE(calls.list.at(3).effort, "max");
            calls.send(3, response(third, "第三次的解析"));
        }
        QTRY_COMPARE(lib.status(id), "done");
        QCOMPARE(lib.body(id)["answer"].toString(), answer);
        // 答案换了，解析也跟着换
        QCOMPARE(lib.body(id)["solution"].toString(), answer == "0.5" ? "解析里藏着第一次的答案" : "第三次的解析");
        QCOMPARE(lib.get(id).value("help")["solve"]["differs"].toBool(), differs);
        QCOMPARE(lib.get(id).value("help")["solve"]["note"].toString(), "阴影很淡");
        QCOMPARE(helper.input(), qint64(3 * calls.list.size()));
        QCOMPARE(helper.output(), qint64(2 * calls.list.size()));
    }

    void normalize_data() {
        QTest::addColumn<QString>("a");
        QTest::addColumn<QString>("b");
        QTest::newRow("空格与外层美元号") << QString(" $$ a + b $$ ") << QString("a+b");
        QTest::newRow("定界符") << QString(R"($\left(1,2\right]$)") << QString("（1，2]");
        QTest::newRow("不等号") << QString(R"(x\leqslant 3)") << QString(R"(x\le 3)");
        QTest::newRow("两种分式命令") << QString(R"(\dfrac{2}{4})") << QString(R"(\tfrac{1}{2})");
        QTest::newRow("前缀与小数") << QString("x＝０．５") << QString("1/2");
        QTest::newRow("集合、负数和元素次序") << QString(R"(x\in\left\{1, -0.5, 3\right\})") << QString("x∈｛3，1，-1/2｝");
        QTest::newRow("并集和区间端点") << QString(R"((0,0.5]\cup[3,4))") << QString("[3,4)∪(0,1/2]");
        QTest::newRow("无穷大命令") << QString(R"(x\in(0,+\infty))") << QString(R"((0,+\infty))");
    }
    void normalize() {
        QFETCH(QString, a);
        QFETCH(QString, b);
        QCOMPARE(DraftAnswers::normalize(a), DraftAnswers::normalize(b));
    }

    void choiceOrderAndBadLabels() {
        Library lib;
        lib.options(true);
        QJsonArray choices;
        for (auto label : {"A", "B", "C"}) choices << QJsonObject{{"label", label}, {"text", "选项"}};
        lib.store({draft({{"kind", "choice"}, {"stem", "选出两项"}, {"options", choices}}, {}, "multi_choice")});
        const auto id = lib.id();
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QTRY_COMPARE(calls.list.size(), 1);
        calls.send(0, response("AD", "无效"));
        QTRY_COMPARE(calls.list.size(), 2);
        QCOMPARE(calls.list.at(0).prompt, calls.list.at(1).prompt);
        calls.send(1, response("Ｃ，Ａ", "选项解析"));
        QTRY_COMPARE(calls.list.size(), 3);
        calls.send(2, response("AC"));
        QTRY_COMPARE(lib.status(id), "done");
        QCOMPARE(lib.body(id)["answer"].toArray(), (QJsonArray{"A", "C"}));
        QVERIFY(!lib.get(id).value("help")["solve"]["differs"].toBool());
    }

    void printedAndProof() {
        Library lib;
        lib.options(true);
        lib.store({draft({{"stem", "求值"}, {"answer", "1"}, {"solution", "印刷解析"}}), plain("证明等式")});
        const auto printed = lib.id(), proof = lib.id(1);
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        helper.setLimit(1);
        // 印着解析的不自动写，点名才写
        QCOMPARE(lib.imports.helps(9).size(), 1);
        QCOMPARE(lib.imports.helps(9)[0].draft, proof);
        QVERIFY(lib.get(printed).value("help")["solve"].isUndefined());
        lib.imports.want({printed}, "solve");
        helper.wake();
        QTRY_COMPARE(calls.list.size(), 1);
        calls.send(0, response("2", "另一个解析"));
        QTRY_COMPARE(calls.list.size(), 2);
        calls.send(1, response("2"));
        QTRY_COMPARE(calls.list.size(), 3);
        QVERIFY(calls.list.at(2).prompt.contains(R"("answers":[{"answer":"2"},{"answer":"2"},{"answer":"1"}])"));
        calls.send(2, QJsonObject{{"same", false}});
        QTRY_COMPARE(lib.status(printed), "done");
        QCOMPARE(lib.body(printed)["answer"].toString(), "1");
        QCOMPARE(lib.body(printed)["solution"].toString(), "印刷解析");
        QVERIFY(lib.get(printed).value("help")["solve"]["differs"].toBool());
        QTRY_COMPARE(calls.list.size(), 4);
        calls.send(3, response("", "等式成立的证明"));
        QTRY_COMPARE(calls.list.size(), 5);
        calls.send(4, response(""));
        QTRY_COMPARE(lib.status(proof), "done");
        QVERIFY(!lib.get(proof).value("help")["solve"]["differs"].toBool());
        QCOMPARE(lib.body(proof)["solution"].toString(), "等式成立的证明");
        const auto saved = lib.imports.accept({printed, proof});
        QVERIFY(!lib.bank.question(saved.at(0))["tags"].toArray().contains("AI 解析"));
        QVERIFY(lib.bank.question(saved.at(1))["tags"].toArray().contains("AI 解析"));
        QVERIFY(lib.bank.tags().contains("AI 解析"));
    }

    /// Word 里夹在文字里的图、图形文件也跟着发，接着配图编号
    void inlinePictures() {
        Library lib;
        lib.options(true);
        lib.original = lib.picture();
        const auto figure = lib.bank.addPicture(QJsonDocument(compiled()["figure"].toObject()).toJson())["key"].toString();
        lib.store({draft({{"stem", "如图 ![](asset:" + figure + ")，求值 ![](asset:" + lib.original + ")"}})});
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QTRY_COMPARE(calls.list.size(), 1);
        QCOMPARE(calls.list.at(0).pictures.size(), 2);
        QVERIFY(calls.list.at(0).pictures[0].width() > 100);
        QCOMPARE(calls.list.at(0).pictures[1].pixelColor(0, 0), QColor(Qt::red));
        QVERIFY(calls.list.at(0).prompt.contains("如图 （图 1），求值 （图 2）"));
        QVERIFY(!calls.list.at(0).prompt.contains("asset:"));
    }

    /// 小问写在题干里的，一问一项的回答并成一份
    void partsInStem() {
        const QJsonObject body{{"kind", "solution"}, {"stem", "（1）甲；（2）乙"}, {"parts", QJsonArray()}};
        const QJsonArray parts{QJsonObject{{"answer", "1"}, {"solution", "第一问"}}, QJsonObject{{"answer", "2"}, {"solution", "第二问"}}};
        const auto a = DraftAnswers::read({{"answer", ""}, {"parts", parts}}, body, {});
        QCOMPARE(a.error, QString());
        QCOMPARE(a.fields["answer"].toString(), "（1）1；（2）2");
        QCOMPARE(a.fields["solution"].toString(), "（1）第一问\n\n（2）第二问");
        QCOMPARE(a.answers.size(), 1);
        const auto b = DraftAnswers::read({{"answer", "合起来"}, {"solution", "整段"}, {"parts", parts}}, body, {});
        QCOMPARE(b.fields["answer"].toString(), "合起来");
        QCOMPARE(b.fields["solution"].toString(), "整段");
    }

    void malformed_data() {
        QTest::addColumn<QString>("raw");
        QTest::newRow("数组") << QString("[\"1\"]");
        QTest::newRow("数字") << QString("2");
        QTest::newRow("空串") << QString();
        QTest::newRow("答案是数字") << QString("{\"answer\":1}");
        QTest::newRow("过长文字") << (QString("{\"solution\":\"") + QString(40000, QChar(0x95ee)) + "\"}");
    }
    void malformed() {
        QFETCH(QString, raw);
        Library lib;
        lib.options(true);
        lib.store({plain()});
        const auto id = lib.id();
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QTRY_COMPARE(calls.list.size(), 1);
        calls.send(0, raw);
        QTRY_COMPARE(calls.list.size(), 2);
        calls.send(1, raw);
        QTRY_COMPARE(lib.status(id), "failed");
        QVERIFY(!lib.get(id).value("help")["solve"]["error"].toString().isEmpty());
        QCOMPARE(helper.running(), 0);
    }

    void countsAndParts() {
        Library lib;
        lib.options(true);
        lib.store({draft({{"kind", "fill"}, {"stem", "填写 {{blank:1}} 和 {{blank:2}}"}, {"blanks", QJsonArray{QJsonObject{{"answer", "印的"}}, QJsonObject()}}}, {}, "fill"),
            draft({{"stem", "计算"}, {"parts", QJsonArray{QJsonObject{{"stem", "第一问"}}}}})});
        const auto blank = lib.id(), part = lib.id(1);
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        helper.setLimit(1);
        QTRY_COMPARE(calls.list.size(), 1);
        QVERIFY(calls.list.at(0).prompt.contains("\"blanks\":2"));
        auto reply = response("", "填空解析");
        reply["blanks"] = QJsonArray{"不够"};
        calls.send(0, reply);
        QTRY_COMPARE(calls.list.size(), 2);
        reply["blanks"] = QJsonArray{"印的", "0.5"};
        calls.send(1, reply);
        QTRY_COMPARE(calls.list.size(), 3);
        reply["blanks"] = QJsonArray{"印的", "1/2"};
        calls.send(2, reply);
        QTRY_COMPARE(lib.status(blank), "done");
        QCOMPARE(lib.body(blank)["blanks"][0]["answer"].toString(), "印的");
        QCOMPARE(lib.body(blank)["blanks"][1]["answer"].toString(), "0.5");
        QTRY_COMPARE(calls.list.size(), 4);
        calls.send(3, response("", "没有小问"));
        QTRY_COMPARE(calls.list.size(), 5);
        reply = response("", "总解析");
        reply["parts"] = QJsonArray{QJsonObject{{"answer", "6"}, {"solution", "小问解析"}}};
        calls.send(4, reply);
        QTRY_COMPARE(calls.list.size(), 6);
        calls.send(5, reply);
        QTRY_COMPARE(lib.status(part), "done");
        QCOMPARE(lib.body(part)["parts"][0]["solution"].toString(), "小问解析");
    }

    void redraw_data() {
        QTest::addColumn<QString>("mode");
        QTest::newRow("成功并走实际绘图") << QString("成功");
        QTest::newRow("修复脚本") << QString("修复");
        QTest::newRow("比对不通过") << QString("比对");
        QTest::newRow("照片跳过") << QString("照片");
        QTest::newRow("始终编译失败") << QString("脚本失败");
    }
    void redraw() {
        QFETCH(QString, mode);
        Library lib;
        lib.options(false, true);
        lib.store({lib.withPicture()});
        const auto id = lib.id();
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QStringList scripts;
        helper.scriptHook = [&](const QStringList &given, double) {
            scripts << given;
            if (mode == "脚本失败" || (mode == "修复" && scripts.size() == 1))
                return QJsonObject{{"errors", QJsonArray{"第 3 行：少一个点"}}};
            return together(1);
        };
        if (mode != "成功") helper.drawHook = [](const QByteArray &) { return image(Qt::blue); };
        QTRY_COMPARE(calls.list.size(), 1);
        QCOMPARE(calls.list.at(0).pictures.size(), 1);
        QCOMPARE(calls.list.at(0).pictures.first().pixelColor(0, 0), QColor(Qt::red));
        if (mode == "照片") calls.send(0, QJsonObject{{"skip", "实物照片"}});
        else {
            calls.send(0, drawn);
            QTRY_COMPARE(calls.list.size(), 2);
            int next = 1;
            if (mode == "修复" || mode == "脚本失败") {
                QVERIFY(calls.list.at(1).prompt.contains("第 3 行：少一个点"));
                calls.send(next++, QJsonObject{{"script", "补了一个点"}});
                QTRY_COMPARE(calls.list.size(), 3);
                if (mode == "脚本失败") calls.send(next++, QJsonObject{{"script", "再次改错"}});
            }
            if (mode != "脚本失败") {
                QCOMPARE(calls.list.at(next).pictures.size(), 2);
                QCOMPARE(calls.list.at(next).pictures.first().pixelColor(0, 0), QColor(Qt::red));
                if (mode == "比对") {
                    calls.send(next++, different("改过的图"));
                    QTRY_COMPARE(calls.list.size(), 3);
                    // 没给脚本的，带着差异重画；四次比不过就留原图
                    calls.send(next++, different(""));
                    QTRY_COMPARE(calls.list.size(), 4);
                    QVERIFY(calls.list.at(next).prompt.contains("少了一条线"));
                    calls.send(next++, drawn);
                    QTRY_COMPARE(calls.list.size(), 5);
                    calls.send(next++, different("还有差异"));
                    QTRY_COMPARE(calls.list.size(), 6);
                    calls.send(next, different("还是不行"));
                } else calls.send(next, same);
            }
        }
        QTRY_COMPARE(lib.status(id, "redraw"), "done");
        const auto entry = lib.get(id).value("help")["redraw"]["figures"][0];
        QCOMPARE(entry["original"].toString(), lib.original);
        const auto figure = lib.body(id)["figures"][0];
        if (mode == "成功" || mode == "修复") {
            const auto asset = entry["asset"].toString();
            QVERIFY(asset.endsWith(".figure"));
            QCOMPARE(figure["asset"].toString(), asset);
            QCOMPARE(figure["aspect"].toDouble(), 2.0);
            QCOMPARE(figure["width"].toDouble(), 0.4);
            QCOMPARE(figure["at"].toInt(), 0);
            QCOMPARE(lib.bank.sweepPictures(), 0);
            lib.imports.undoHelp(id, "redraw");
            QCOMPARE(lib.body(id)["figures"][0]["asset"].toString(), lib.original);
            QCOMPARE(lib.body(id)["figures"][0]["aspect"].toDouble(), 0.5);
            helper.wake();
            QCoreApplication::processEvents();
            QCOMPARE(helper.running(), 0);
        } else {
            QCOMPARE(figure["asset"].toString(), lib.original);
            if (mode == "照片") QCOMPARE(entry["note"].toString(), "实物照片");
            else QVERIFY(entry["note"].toString().startsWith("没画准，留着原图："));
        }
    }

    void multiplePicturesAndManualCrop() {
        Library lib;
        lib.options(false, true);
        const auto red = lib.picture(), green = lib.picture(Qt::green), blue = lib.picture(Qt::blue);
        const QJsonArray options{QJsonObject{{"label", "A"}, {"figure", red}}, QJsonObject{{"label", "B"}, {"figure", green}}};
        const QJsonArray frames{QJsonObject{{"path", QJsonArray{"options", 0, "figure"}}},
                                QJsonObject{{"path", QJsonArray{"options", 1, "figure"}}}};
        lib.store({draft({{"kind", "choice"}, {"stem", "配图选项"}, {"options", options}}, {{"figures", frames}}, "single_choice")});
        const auto id = lib.id();
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QList<double> widths;
        helper.scriptHook = [&](const QStringList &scripts, double width) { widths << width; return together(scripts.size()); };
        helper.drawHook = [](const QByteArray &) { return image(Qt::black); };
        // 选项的图一起画：一次发全，一次回全
        QTRY_COMPARE(calls.list.size(), 1);
        QCOMPARE(calls.list.at(0).pictures.size(), 2);
        QCOMPARE(calls.list.at(0).pictures.at(0).pixelColor(0, 0), QColor(Qt::red));
        QCOMPARE(calls.list.at(0).pictures.at(1).pixelColor(0, 0), QColor(Qt::green));
        QVERIFY(calls.list.at(0).prompt.contains("依次是选项 A、B"));
        QVERIFY(calls.list.at(0).prompt.contains("配图选项"));
        // 个数不对要重答
        calls.send(0, drawn);
        QTRY_COMPARE(calls.list.size(), 2);
        calls.send(1, QJsonObject{{"scripts", QJsonArray{"甲", "乙"}}});
        QTRY_COMPARE(calls.list.size(), 3);
        QCOMPARE(widths, QList<double>{32});
        // 比的时候各贴成一张
        QCOMPARE(calls.list.at(2).pictures.size(), 2);
        QCOMPARE(calls.list.at(2).pictures.at(0).size(), calls.list.at(2).pictures.at(1).size());
        QVERIFY(calls.list.at(2).pictures.at(0).width() > 160);
        calls.send(2, QJsonObject{{"same", false}, {"differences", QJsonArray{"乙不对"}}, {"scripts", QJsonArray{"甲", "乙改"}}});
        QTRY_COMPARE(calls.list.size(), 4);
        QVERIFY(calls.list.at(3).prompt.contains("乙改"));
        calls.send(3, same);
        QTRY_COMPARE(lib.status(id, "redraw"), "done");
        QVERIFY(lib.body(id)["options"][0]["figure"].toString().endsWith(".figure"));
        QVERIFY(lib.body(id)["options"][1]["figure"].toString().endsWith(".figure"));
        lib.imports.undoHelp(id, "redraw");

        // 画到一半被人换过的那张不动，只画剩下的
        lib.imports.want({id}, "redraw");
        helper.wake();
        QTRY_COMPARE(calls.list.size(), 5);
        auto q = lib.get(id)["question"].toObject();
        auto body = q["body"].toObject();
        auto changed = options;
        changed[0] = QJsonObject{{"label", "A"}, {"figure", blue}};
        body["options"] = changed;
        q["body"] = body;
        lib.imports.change(id, q, {{"figures", frames}});
        calls.send(4, QJsonObject{{"scripts", QJsonArray{"甲", "乙"}}});
        QTRY_COMPARE(calls.list.size(), 6);
        QCOMPARE(calls.list.at(5).pictures.size(), 1);
        QCOMPARE(calls.list.at(5).pictures.first().pixelColor(0, 0), QColor(Qt::green));
        calls.send(5, drawn);
        QTRY_COMPARE(calls.list.size(), 7);
        calls.send(6, same);
        QTRY_COMPARE(lib.status(id, "redraw"), "done");
        QCOMPARE(lib.body(id)["options"][0]["figure"].toString(), blue);
        QVERIFY(lib.body(id)["options"][1]["figure"].toString().endsWith(".figure"));
        lib.imports.undoHelp(id, "redraw");
        QCOMPARE(lib.body(id)["options"][0]["figure"].toString(), blue);
        QCOMPARE(lib.body(id)["options"][1]["figure"].toString(), green);
    }

    /// 有配图的题把原卷上整道题也发过去：只裁这道题，红笔去掉，遮住的地方是白的。没有图的题不发
    void wholeQuestion() {
        Library lib;
        QImage page(1000, 1400, QImage::Format_RGB32);
        page.fill(Qt::white);
        {
            QPainter p(&page);
            p.fillRect(100, 300, 400, 200, Qt::black);
            p.fillRect(150, 320, 60, 60, Qt::white);
            p.fillRect(600, 320, 100, 20, QColor(230, 30, 40));
            p.fillRect(600, 400, 100, 60, Qt::black);
            p.fillRect(100, 900, 400, 200, Qt::black);
        }
        QVERIFY(page.save(lib.files.place("原卷.png")));
        lib.imports.setDefaults(lib.job, {{"reading", QJsonObject{{"solves", true}, {"redraws", true}, {"hidesName", false},
            {"masks", QJsonObject{{"1", QJsonArray() << QJsonArray{0.58, 0.27, 0.72, 0.34}}}}}}});
        auto q = lib.withPicture();
        auto layout = q["layout"].toObject();
        layout["regions"] = QJsonArray{QJsonObject{{"rect", QJsonArray{0.05, 0.2, 0.95, 0.4}}}};
        q["layout"] = layout;
        lib.store({q, plain("没有图的题")});
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QTRY_COMPARE(calls.list.size(), 3);
        int seen = 0;
        for (const auto &call : calls.list) {
            if (call.prompt.contains("没有图的题")) { QCOMPARE(call.pictures.size(), 0); continue; }
            ++seen;
            QCOMPARE(call.pictures.size(), 2);
            QVERIFY(call.prompt.contains("第 2 张图是原卷上整道题的截图"));
            const auto &paper = call.pictures.at(1);
            QCOMPARE(paper.size(), QSize(900, 280));
            QVERIFY(paper.pixelColor(300, 150).lightness() < 40);
            QVERIFY2(paper.pixelColor(600, 50).lightness() > 220, "红笔要去掉");
            QVERIFY2(paper.pixelColor(600, 150).lightness() > 250, "遮住的地方不能发");
        }
        QCOMPARE(seen, 2);
    }

    void manualEditAndUndo() {
        Library lib;
        lib.options(true);
        lib.store({plain(), plain("另一题")});
        const auto id = lib.id(), other = lib.id(1);
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        helper.setLimit(1);
        QTRY_COMPARE(calls.list.size(), 1);
        auto write = [&](const QString &solution) {
            auto q = lib.get(id)["question"].toObject();
            auto b = q["body"].toObject();
            b["solution"] = solution;
            q["body"] = b;
            lib.imports.change(id, q, {});
        };
        write("老师先写的解析");
        // 有了解析就不自动写了，这里点名要它把答案补上
        lib.imports.want({id}, "solve");
        helper.wake();
        calls.send(0, response("迟到", "盖不掉的解析"));
        QTRY_COMPARE(calls.list.size(), 2);
        calls.send(1, response("6", "帮手写的解析"));
        QTRY_COMPARE(calls.list.size(), 3);
        calls.send(2, response("6"));
        QTRY_COMPARE(lib.status(id), "done");
        QCOMPARE(lib.body(id)["solution"].toString(), "老师先写的解析");
        QCOMPARE(lib.body(id)["answer"].toString(), "6");
        lib.imports.undoHelp(id, "solve");
        QVERIFY(lib.body(id).value("answer").isUndefined());
        QCOMPARE(lib.body(id)["solution"].toString(), "老师先写的解析");
        QTRY_COMPARE(calls.list.size(), 4);
        calls.send(3, response("2", "待改的解析"));
        QTRY_COMPARE(calls.list.size(), 5);
        calls.send(4, response("2"));
        QTRY_COMPARE(lib.status(other), "done");
        auto q = lib.get(other)["question"].toObject();
        auto b = q["body"].toObject();
        b["solution"] = "老师另写的解析";
        q["body"] = b;
        lib.imports.change(other, q, {});
        const auto saved = lib.imports.accept({id, other});
        for (const auto question : saved) QVERIFY(!lib.bank.question(question)["tags"].toArray().contains("AI 解析"));
        QCOMPARE(lib.bank.question(saved.last()).value("body")["solution"].toString(), "老师另写的解析");
    }

    void reread() {
        Library lib(2);
        lib.options(true, true);
        lib.store({lib.withPicture()});
        const auto id = lib.id();
        lib.store({}, 2);
        auto pending = lib.imports.helps(4);
        QCOMPARE(pending.size(), 2);
        for (auto &help : pending) {
            lib.imports.setHelping(help);
            if (help.kind == "solve") lib.imports.helped(help, response("1", "解析"));
            else {
                const auto packed = QJsonDocument(compiled()["figure"].toObject()).toJson();
                const auto asset = lib.bank.addPicture(packed).value("key");
                lib.imports.helped(help, {{"figures", QJsonArray{QJsonObject{{"path", QJsonArray{"figures", 0}},
                    {"original", lib.original}, {"asset", asset}, {"aspect", 2}, {"note", ""}}}}});
            }
        }
        const auto asset = lib.body(id)["figures"][0]["asset"];
        lib.imports.retry({lib.job, 2});
        lib.store({plain("另一页")}, 2);
        QCOMPARE(lib.body(id)["solution"].toString(), "解析");
        QCOMPARE(lib.body(id)["figures"][0]["asset"], asset);
        lib.imports.retry({lib.job, 1});
        lib.store({plain("新看到的题"), lib.withPicture("求图中的长度", lib.picture(Qt::green))});
        QCOMPARE(lib.id(1), id);
        QCOMPARE(lib.body(id)["solution"].toString(), "解析");
        QCOMPARE(lib.body(id)["figures"][0]["asset"], asset);
        lib.imports.retry({lib.job, 1});
        lib.store({plain("新看到的题"), lib.withPicture("求图中的面积")});
        QCOMPARE(lib.id(1), id);
        QVERIFY(lib.body(id).value("solution").isUndefined());
        QCOMPARE(lib.body(id)["figures"][0]["asset"].toString(), lib.original);
        QCOMPARE(lib.status(id), "waiting");
        QCOMPARE(lib.status(id, "redraw"), "waiting");
    }

    void pauseLimitAndStale() {
        Library lib;
        lib.options(true);
        lib.store({plain("甲"), plain("乙"), plain("丙"), plain("丁"), plain("戊")});
        const auto id = lib.id();
        lib.imports.setPaused(lib.job, true);
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QCoreApplication::processEvents();
        QCOMPARE(helper.running(), 0);
        lib.imports.setPaused(lib.job, false);
        helper.wake();
        QTRY_COMPARE(calls.list.size(), 4);
        QCOMPARE(helper.running(), 4);
        helper.stop(lib.job);
        QCOMPARE(helper.running(), 0);
        lib.imports.setPaused(lib.job, true);
        helper.wake();
        calls.send(0, response("迟到", "迟到"));
        QCoreApplication::processEvents();
        QCOMPARE(calls.list.size(), 4);
        QCOMPARE(lib.status(id), "waiting");
        lib.imports.setPaused(lib.job, false);
        helper.setLimit(1);
        helper.wake();
        QTRY_COMPARE(calls.list.size(), 5);
        QCOMPARE(helper.running(), 1);
        helper.stopAll();
        calls.send(4, response("迟到", "迟到"));
        QCoreApplication::processEvents();
        QCOMPARE(calls.list.size(), 5);
        QCOMPARE(helper.running(), 0);
        QCOMPARE(lib.status(id), "waiting");
    }

    void serviceRetry() {
        const QScopedValueRollback delays(QueueRetry::delays, std::array<int, 3>{40, 40, 40});
        Library lib;
        lib.options(true);
        lib.store({plain("甲"), plain("乙")});
        Calls calls;
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        calls.watch(helper);
        QTRY_COMPARE(calls.list.size(), 2);
        Ai::Answer error;
        error.error = "断网";
        error.isService = error.canRetry = true;
        for (int i = 0; i < 3; ++i) {
            QElapsedTimer time;
            time.start();
            calls.send(i == 0 ? 0 : i + 1, error);
            QTRY_COMPARE(calls.list.size(), i + 3);
            QVERIFY(time.elapsed() >= 40);
        }
        calls.send(4, error);
        QTRY_COMPARE(helper.problem(), "断网");
        QCOMPARE(helper.running(), 0);
        QCOMPARE(lib.imports.helps(4).size(), 2);
        calls.send(1, response("过期", "过期"));
        helper.wake();
        QTRY_COMPARE(calls.list.size(), 7);
        QVERIFY(helper.problem().isEmpty());
    }

    void settings() {
        Library lib;
        lib.options(true);
        lib.store({lib.withPicture()});
        DraftHelper helper(lib.bank, lib.files, lib.imports);
        QTRY_VERIFY(helper.problem().contains("密钥"));
        helper.setSettings({"deepseek", "http://127.0.0.1:1", "deepseek-v4-pro", {}, "测试"});
        QTRY_VERIFY(helper.problem().contains("不能看图"));
        QCOMPARE(helper.running(), 0);
        QCOMPARE(lib.status(lib.id()), "waiting");
    }
};

QTEST_MAIN(HelperTests)
#include "HelperTests.moc"
