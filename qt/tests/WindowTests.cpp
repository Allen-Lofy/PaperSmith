// 整个窗口的测试：面板、窗口、查找、几份文档、复制粘贴、备份恢复。不上屏幕，不碰系统剪贴板；用户文件夹换成临时的
#include "StartPanel.h"
#include "MathGuide.h"
#include "Help.h"
#include "Guides.h"
#include "Platform.h"
#include <QTextBrowser>
#include "Media.h"
#include "Player.h"
#include "Playing.h"
#include <QDataStream>
#include "Finder.h"
#include "Fonts.h"
#include "FormView.h"
#include "MainWindow.h"
#include "BankWindow.h"
#include "QuestionSolver.h"
#include "PageView.h"
#include "Ribbon.h"
#include "Pdf.h"
#include "Ruler.h"
#include "SearchBar.h"
#include "SheetWindow.h"
#include "Side.h"
#include "Storage.h"
#include <QMessageBox>
#include <QPushButton>
#include <QTimer>
#include <QCheckBox>
#include <QDoubleSpinBox>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QPlainTextEdit>
#include <QListWidget>
#include <QMenu>
#include <QMimeData>
#include <QRegularExpression>
#include <QScrollBar>
#include <QSignalSpy>
#include <QTabBar>
#include <QWheelEvent>
#include <QToolButton>
#include <QFontDatabase>
#include <QRawFont>
#include <QtTest>

class WindowTests : public QObject {
    Q_OBJECT
    QTemporaryDir folder;
    std::unique_ptr<MainWindow> window;

    PageView *view() const { return window->view(); }
    Core *core() const { return view()->core(); }
    QJsonObject ask(const char *what) const { return QJsonDocument::fromJson(core()->query(what)).object(); }
    QString text() {
        core()->command("edit.selectAll");
        const auto all = core()->selectedText();
        core()->command("move.documentEnd");
        return all;
    }
    template <class T = QToolButton> T *named(QWidget *in, const QString &text) const {
        for (auto w : in->findChildren<T *>()) if (w->isVisibleTo(in) && (w->property("text").toString() == text || w->accessibleName() == text)) return w;
        return nullptr;
    }
    void press(QWidget *in, const QString &text) { auto b = named(in, text); QVERIFY2(b, qPrintable("没有按钮 " + text)); QVERIFY2(b->isEnabled(), qPrintable(text)); b->click(); window->flush(); }
    /// 点窗口的关闭按钮。直接发消息：没有屏幕的 Windows 上建不出真窗口，close() 不起作用
    void closeSheet() { QCloseEvent e; QApplication::sendEvent(window->sheetWindow(), &e); }
    /// 在纸上点，坐标是页面坐标
    QPoint on(double x, double y) const { return (view()->pageRect(0).topLeft() + QPointF(x, y) * view()->zoom()).toPoint(); }

    struct Asked { QString prompt, effort; QList<QImage> pictures; QuestionSolver::Done done; };
    QList<Asked> asks;
    void listen() { asks.clear(); window->solving()->pause = 5; window->solving()->askHook = [this](const QString &p, const QList<QImage> &i, const QString &e, QuestionSolver::Done d) { asks << Asked{p, e, i, d}; }; }
    static Ai::Answer replied(const QByteArray &json) { Ai::Answer a; a.text = QString::fromUtf8(json); return a; }
    QString plain() { return QString::fromUtf8(view()->core()->query("plain")); }
    void answerNext(const QByteArray &json) { QVERIFY(!asks.isEmpty()); const auto a = asks.takeFirst(); a.done(replied(json)); QTest::qWait(5); }


private slots:
    void initTestCase() { Storage::use(folder.path()); Core::start(); Storage::load(); }
    void init() {
        window = std::make_unique<MainWindow>();
        window->setAttribute(Qt::WA_DontShowOnScreen);
        window->show();
    }
    void cleanup() { window.reset(); QFile::remove(Storage::path("界面.json")); }

    /// 窗口还没显示就过了刷新的时间（文件大、开得慢），显示以后左右两栏也有内容
    void panesAfterShow() {
        window = std::make_unique<MainWindow>();
        window->setAttribute(Qt::WA_DontShowOnScreen);
        window->trigger("view.rightPanel");
        QTest::qWait(150);
        QVERIFY(!named<QToolButton>(window.get(), "选择装饰…"));
        window->show();
        QTRY_VERIFY(named<QToolButton>(window.get(), "选择装饰…"));
    }

    // ---- 出题 ----

    /// 触控板左右推和上下推走得一样远
    void sideways() {
        window->resize(900, 600);
        view()->setZoom(3);
        auto push = [&](QPoint angle, QScrollBar *bar) {
            bar->setValue(bar->maximum() / 2);
            const int from = bar->value();
            QWheelEvent e({100, 100}, view()->viewport()->mapToGlobal(QPointF(100, 100)), {}, angle, Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
            QApplication::sendEvent(view()->viewport(), &e);
            return std::abs(bar->value() - from);
        };
        QVERIFY(view()->horizontalScrollBar()->maximum() > 300);
        const int down = push({0, -120}, view()->verticalScrollBar()), aside = push({-120, 0}, view()->horizontalScrollBar());
        QVERIFY(down >= 40);
        QCOMPARE(aside, down);
    }

    /// 点一下出一道选择题，再点“AI 写解析”：先写、再核对，放回这道题，一步撤销
    void solveOne() {
        listen();
        QSignalSpy told(window->solving(), &QuestionSolver::finished);
        window->trigger("question.new.choice");
        window->trigger("question.solve");
        QVERIFY2(asks.isEmpty(), "题还空着不问");
        view()->insert("集合有几个子集");
        window->trigger("question.solve");
        QCOMPARE(asks.size(), 1);
        QVERIFY(asks[0].prompt.contains("集合有几个子集"));
        QVERIFY(asks[0].prompt.contains("options"));
        window->trigger("question.solve");
        QCOMPARE(asks.size(), 1); // 正在写的不重复问
        answerNext(R"({"answer": "D", "solution": "共 $2^3=8$ 个。\n\n选 D"})");
        QCOMPARE(asks.size(), 1);
        QVERIFY(!plain().contains("选 D"));
        answerNext(R"({"answer": "D"})");
        QCOMPARE(told.size(), 1);
        QVERIFY(told[0][2].toBool());
        QVERIFY2(plain().contains("【答案】D\n【解析】共"), qPrintable(plain()));
        QVERIFY(plain().contains("( D )") || plain().contains("(D)"));
        QCOMPARE(window->solving()->running(), 0);
        // 写完了再点，不重写
        window->trigger("question.solve");
        QVERIFY(asks.isEmpty());
        window->trigger("edit.undo");
        QVERIFY(!plain().contains("选 D"));
        QVERIFY(plain().contains("集合有几个子集"));
    }
    /// 两次算的不一样要第三次，并且提醒；自己写过答案的不动
    void solveDoubtful() {
        listen();
        QSignalSpy told(window->solving(), &QuestionSolver::finished);
        window->trigger("question.new.choice");
        view()->insert("第一题");
        window->trigger("question.solve");
        answerNext(R"({"answer": "A", "solution": "甲"})");
        answerNext(R"({"answer": "B"})");
        answerNext(R"({"answer": "B", "solution": "乙"})");
        QVERIFY(told[0][1].toString().contains("仔细核对"));
        QVERIFY(plain().contains("【答案】B\n【解析】乙"));
        window->trigger("question.forward");
        view()->insert("第二题");
        for (int i = 0; i < 5; ++i) QTest::keyClick(view(), Qt::Key_Tab);
        view()->insert("C");
        window->trigger("question.solve");
        answerNext(R"({"answer": "A", "solution": "丙"})");
        answerNext(R"({"answer": "A"})");
        QVERIFY(told[1][1].toString().contains("你写的"));
        QVERIFY(plain().contains("【答案】C\n【解析】丙"));
    }
    /// 等的时候题改了、删了、停下了、关掉文档，都不乱放；回答坏了再问一次；密钥不对就说原因
    void solveInterrupted() {
        listen();
        QSignalSpy told(window->solving(), &QuestionSolver::finished);
        const QByteArray good = R"({"answer": "A", "solution": "甲"})";
        auto fresh = [&](const QString &stem) { window->trigger("file.new"); window->trigger("question.new.choice"); view()->insert(stem); window->trigger("question.solve"); };
        fresh("改");
        answerNext(good);
        view()->insert("了");
        answerNext(good);
        QVERIFY(told.last()[1].toString().contains("改过"));
        QVERIFY(!plain().contains("甲"));
        fresh("删");
        answerNext(good);
        window->trigger("question.remove");
        answerNext(good);
        QVERIFY(told.last()[1].toString().contains("删掉"));
        fresh("停");
        window->solving()->stop();
        const auto before = told.size();
        answerNext(good);
        QCOMPARE(told.size(), before);
        QVERIFY(asks.isEmpty());
        fresh("坏");
        answerNext("乱写");
        answerNext(R"({"answer": "Z"})");
        QVERIFY(told.last()[1].toString().contains("没写成"));
        QVERIFY(asks.isEmpty());
        fresh("钥");
        Ai::Answer wrong;
        wrong.error = "密钥不对";
        wrong.isService = true;
        asks.takeFirst().done(wrong);
        QTest::qWait(5);
        QVERIFY(told.last()[1].toString().contains("密钥不对"));
        QCOMPARE(window->solving()->running(), 0);
        // 正在组字时等组完再放
        fresh("组");
        answerNext(good);
        view()->core()->compose("zi", 2);
        answerNext(good);
        QVERIFY(!plain().contains("甲"));
        view()->core()->compose("", 0);
        QTRY_VERIFY(plain().contains("甲"));
        // 换到别的文档去了，仍放回原来那份
        fresh("别");
        const auto own = view()->core();
        answerNext(good);
        window->trigger("file.new");
        answerNext(good);
        QVERIFY(!plain().contains("甲"));
        QVERIFY(QString::fromUtf8(own->query("plain")).contains("甲"));
    }
    /// 全选时几道一起写；没填密钥先开设置
    void solveSeveral() {
        listen();
        window->trigger("question.new.fill");
        view()->insert("一加一等于");
        window->trigger("question.forward");
        view()->insert("二加二等于");
        window->trigger("edit.selectAll");
        window->trigger("question.solve");
        QCOMPARE(asks.size(), 2);
        for (int i = 0; i < 2; ++i) answerNext(R"({"blanks": ["2"], "solution": "算"})");
        for (int i = 0; i < 2; ++i) answerNext(R"({"blanks": ["2"]})");
        QCOMPARE(plain().count("【答案】2\n【解析】算"), 2);
        window->solving()->askHook = {};
        int opened = 0;
        window->askService = [&] { ++opened; };
        BankWindow::aiFile = folder.path() + "/没有.json";
        window->trigger("question.forward");
        window->trigger("question.solve");
        QCOMPARE(opened, 1);
        QCOMPARE(window->solving()->running(), 0);
        window->trigger("file.new");
        window->trigger("question.solve"); // 不在题里，只提示
        QCOMPARE(opened, 1);
    }

    // ---- 画布 ----

    /// 图里的一点在窗口的哪里
    QPoint inFigure(double x, double y) const {
        const auto f = view()->board()["frame"].toArray();
        return (view()->pageRect(f[0].toInt()).topLeft() + QPointF(f[1].toDouble() + x, f[2].toDouble() + y) * view()->zoom()).toPoint();
    }
    void drag(QPoint a, QPoint b, Qt::KeyboardModifiers keys = {}) {
        auto send = [&](QEvent::Type type, QPoint p, Qt::MouseButton button, Qt::MouseButtons held) { QMouseEvent e(type, p, view()->viewport()->mapToGlobal(p), button, held, keys); QApplication::sendEvent(view()->viewport(), &e); };
        send(QEvent::MouseButtonPress, a, Qt::LeftButton, Qt::LeftButton);
        send(QEvent::MouseMove, (a + b) / 2, Qt::NoButton, Qt::LeftButton);
        send(QEvent::MouseMove, b, Qt::NoButton, Qt::LeftButton);
        send(QEvent::MouseButtonRelease, b, Qt::LeftButton, Qt::NoButton);
    }
    void drawRect() { window->run("draw.rect"); drag(inFigure(30, 20), inFigure(90, 70)); }

    /// 点功能区、拖鼠标画图；选中、拖动、快捷键、离开；画着的时候纸上看得见
    void drawing() {
        view()->insert("正文");
        const auto plain = view()->grab().toImage();
        window->run("insert.canvas");
        QVERIFY(view()->isDrawing());
        QVERIFY(view()->grab().toImage() != plain);
        drawRect();
        QCOMPARE(view()->board()["selected"].toInt(), 1);
        QVERIFY(!view()->board().contains("tool"));
        // 单键只在画布里用
        QTest::keyClick(view(), Qt::Key_F);
        QVERIFY(window->stateOf("draw.transform") & EDU_ON);
        QTest::keyClick(view(), Qt::Key_Escape);
        QVERIFY(!(window->stateOf("draw.transform") & EDU_ON));
        window->run("draw.line");
        drag(inFigure(120, 20), inFigure(180, 60));
        window->run("edit.selectAll");
        QCOMPARE(view()->board()["selected"].toInt(), 2);
        QTest::keyClick(view(), Qt::Key_G);
        QVERIFY(window->stateOf("draw.ungroup") & EDU_ENABLED);
        QTest::keyClick(view(), Qt::Key_G, Qt::ShiftModifier);
        QVERIFY(!(window->stateOf("draw.ungroup") & EDU_ENABLED));
        QTest::keyClick(view(), Qt::Key_Backspace);
        QCOMPARE(view()->board()["selected"].toInt(), 0);
        window->run("edit.undo");
        // 颜色从功能区改，按钮跟着变
        window->tools()->show("draw");
        window->run("edit.selectAll");
        emit window->tools()->picked("brush.color", "#C8372D");
        QCOMPARE(view()->board()["pen"]["color"].toString(), "#C8372D");
        // 点到纸的空白处离开，接着打字，f、g 都是字
        QTest::mouseClick(view()->viewport(), Qt::LeftButton, {}, on(400, 700));
        QVERIFY(!view()->isDrawing());
        window->run("move.documentStart");
        QTest::keyClicks(view(), "fgw");
        QVERIFY(text().contains("fgw"));
        QVERIFY(text().contains("正文"));
    }

    /// Ctrl+Shift 拖出浮动画布；拖着的一半切走窗口也不会乱
    void floatingCanvas() {
        view()->insert("一段文字");
        drag(on(300, 200), on(420, 280), Qt::ControlModifier | Qt::ShiftModifier);
        QVERIFY(view()->isDrawing());
        QVERIFY(std::abs(view()->board()["frame"][1].toDouble() - 300) < 2);
        window->run("edit.undo");
        QVERIFY(!view()->isDrawing());
        // 只是点一下，当成扩选
        window->run("move.documentStart");
        QTest::mouseClick(view()->viewport(), Qt::LeftButton, Qt::ControlModifier | Qt::ShiftModifier, on(400, 100));
        QVERIFY(!view()->isDrawing());
    }

    /// 公式框：弹出输入框，按钮把写法插进去，回车写完，双击再改，Esc 不改
    void figureText() {
        window->run("insert.canvas");
        window->run("draw.formula");
        drag(inFigure(60, 60), inFigure(100, 40));
        QVERIFY(view()->fieldEditor());
        view()->fieldEditor()->setText("x+");
        view()->insertTemplate("$\\frac{\\slot}{\\slot}$");
        QCOMPARE(view()->fieldEditor()->text(), "x+\\frac{}{}");
        QCOMPARE(view()->fieldEditor()->cursorPosition(), 8);
        view()->fieldEditor()->insert("1");
        QTest::keyClick(view()->fieldEditor(), Qt::Key_Return);
        QVERIFY(!view()->fieldEditor());
        QCOMPARE(view()->board()["selected"].toInt(), 1);
        QTest::keyClick(view(), Qt::Key_Space);
        QVERIFY(view()->fieldEditor());
        QVERIFY(view()->fieldEditor()->text().startsWith("x+\\frac{1}"));
        view()->fieldEditor()->setText("不要");
        QTest::keyClick(view()->fieldEditor(), Qt::Key_Escape);
        QVERIFY(!view()->fieldEditor());
        QTest::keyClick(view(), Qt::Key_Space);
        QVERIFY(view()->fieldEditor()->text().startsWith("x+"));
        // 写着的时候切到别的文档，算写完
        view()->fieldEditor()->setText("y");
        window->run("file.new");
        QVERIFY(!view()->fieldEditor());
        QVERIFY(!view()->isDrawing());
    }

    /// 图形的复制粘贴，带着 GeoSketch 认得的一份；.geosketch 文件也能放进来
    void shapesClipboard() {
        window->run("insert.canvas");
        drawRect();
        std::unique_ptr<QMimeData> data(window->copied());
        QVERIFY(data->hasFormat("application/x-geosketch"));
        window->paste(data.get());
        QCOMPARE(view()->board()["selected"].toInt(), 1);
        window->run("edit.selectAll");
        QCOMPARE(view()->board()["selected"].toInt(), 2);
        // 只有 GeoSketch 那一份时
        QMimeData other;
        other.setData("application/x-geosketch", data->data("application/x-geosketch"));
        window->run("file.new");
        window->paste(&other);
        QVERIFY(core()->state().isModified);
        QTest::mouseClick(view()->viewport(), Qt::LeftButton, {}, on(110, 80));
        QVERIFY(view()->isDrawing());
        window->run("edit.selectAll");
        QVERIFY(view()->board()["isSketch"].toBool());
    }

    /// 交给 GeoSketch，那边存盘以后这里跟着变；关掉文档就不再看
    void geoSketch() {
        window->run("insert.canvas");
        drawRect();
        QString file;
        window->openSketch = [&](const QString &f) { file = f; return true; };
        window->run("draw.geosketch");
        QVERIFY(QFile::exists(file));
        QVERIFY(view()->board()["isSketch"].toBool());
        const auto before = core()->state().revision;
        window->readSketches();
        QCOMPARE(core()->state().revision, before);
        // 那边把线改成红的
        QFile f(file);
        QVERIFY(f.open(QFile::ReadOnly));
        auto text = QString::fromUtf8(f.readAll());
        f.close();
        const auto changed = QString(text).replace(QRegularExpression("\"color\":\\{[^}]*\\}"), "\"color\":{\"a\":1,\"b\":0,\"g\":0,\"r\":1}");
        QVERIFY(changed != text);
        QVERIFY(f.open(QFile::WriteOnly));
        f.write("{\"objects\":[");
        f.close();
        window->readSketches();
        QCOMPARE(core()->state().revision, before);
        QVERIFY(f.open(QFile::WriteOnly));
        f.write(changed.toUtf8());
        f.close();
        window->readSketches();
        QVERIFY(core()->state().revision > before);
        QCOMPARE(view()->board()["pen"]["color"].toString(), "#FF0000");
        // 内容没变就还用那个文件；这边改过的另写一份，GeoSketch 不会对着旧内容
        const auto first = file;
        window->run("draw.geosketch");
        QCOMPARE(file, first);
        emit window->tools()->picked("brush.color", "#2F73D9");
        window->run("draw.geosketch");
        QVERIFY(file != first);
        QFile::remove(first);
        f.setFileName(file);
        // 正在看别的文档时也收得到
        const auto own = core();
        const auto seen = own->state().revision;
        window->run("file.new");
        QVERIFY(f.open(QFile::WriteOnly));
        f.write(text.toUtf8());
        f.close();
        window->readSketches();
        QVERIFY(own->state().revision > seen);
        QFile::remove(file);
        // 没有装 GeoSketch
        window->run("insert.canvas");
        drawRect();
        window->openSketch = [&](const QString &f) { file = f; return false; };
        window->run("draw.geosketch");
        QFile::remove(file);
        QStringList said;
        for (auto l : window->findChildren<QLabel *>()) said << l->text();
        QVERIFY(said.join(' ').contains("没有找到 GeoSketch"));
    }

    /// 函数窗口：填式子，确定以后图里就有；输出效果里没有画布的框
    void functionSheet() {
        window->run("draw.function");
        QVERIFY(window->sheetWindow()->isVisible());
        window->change("form.sheet.曲线 1/y =", "sin(x)");
        window->change("form.sheet.底部/确定", "");
        QVERIFY(!window->sheetWindow()->isVisible());
        QVERIFY(view()->board()["isSketch"].toBool());
        const auto with = view()->grab().toImage();
        window->trigger("view.output");
        QVERIFY(view()->grab().toImage() != with);
        const auto shown = view()->grab().toImage();
        core()->command("draw.close");
        window->trigger("view.output"); window->trigger("view.output");
        QCOMPARE(view()->grab().toImage(), shown);
    }

    /// 每条绘图命令在画布里点一遍，不会出事
    void everyDrawCommand() {
        window->openSketch = [](const QString &f) { QFile::remove(f); return true; };
        QFile f(":/config/ribbon.json");
        QVERIFY(f.open(QFile::ReadOnly));
        const QRegularExpression id("\"((?:draw|grid)\\.[A-Za-z0-9.]+)\"");
        QSet<QString> ids;
        for (auto it = id.globalMatch(QString::fromUtf8(f.readAll())); it.hasNext();) ids << it.next().captured(1);
        ids.remove("draw.saveSketch"); // 要选文件
        QVERIFY(ids.size() > 50);
        for (const auto &one : ids) {
            window->run("insert.canvas");
            drawRect();
            QVERIFY2(one == "draw.place" || one == "draw.align" || window->stateOf(one) & EDU_KNOWN, qPrintable(one));
            window->run(one);
            if (window->sheetWindow()->isVisible()) closeSheet();
            view()->grab();
        }
    }

    /// 右键菜单的“题号标签”：有编号的段落才能用，打开选择窗口
    void ornamentCommand() {
        window->run("para.body");
        QVERIFY(!(window->stateOf("style.ornament") & EDU_ENABLED));
        window->run("para.heading1");
        window->run("para.number");
        if (!(window->stateOf("style.ornament") & EDU_ENABLED)) window->run("question.toggle");
        QVERIFY(window->stateOf("style.ornament") & EDU_ENABLED);
        window->run("style.ornament");
        QVERIFY(window->sheetWindow()->isVisible());
        closeSheet();
        // 双击标签也能打开，移上去有提示
        view()->insert("标题");
        window->run("style.ornament");
        for (auto title : window->sheetWindow()->findChildren<QLabel *>("cardTitle")) if (title->text() == "方块题号") { QTest::mouseClick(title->parentWidget(), Qt::LeftButton); break; }
        window->flush();
        closeSheet();
        const auto caret = view()->caretRect();
        QPointF on;
        for (double x = caret.x(); x > 0 && on.isNull(); x -= 2) {
            QMouseEvent move(QEvent::MouseMove, QPointF(x, caret.center().y()), view()->viewport()->mapToGlobal(QPointF(x, caret.center().y())), Qt::NoButton, Qt::NoButton, Qt::NoModifier);
            QApplication::sendEvent(view()->viewport(), &move);
            if (!view()->viewport()->toolTip().isEmpty()) on = move.position();
        }
        QVERIFY(!on.isNull());
        QTest::mouseDClick(view()->viewport(), Qt::LeftButton, {}, on.toPoint());
        QVERIFY(window->sheetWindow()->isVisible());
        closeSheet();
    }

    /// 右侧栏改一项，文档马上变；别处改了，面板也跟着变
    void sidePane() {
        window->trigger("view.rightPanel");
        view()->insert("一段");
        window->flush();
        auto size = named<QDoubleSpinBox>(window->settings(), "字号");
        QVERIFY(size);
        size->setValue(20);
        QCOMPARE(ask("look")["size"].toDouble(), 20.0);
        window->trigger("text.larger");
        window->flush();
        QCOMPARE(named<QDoubleSpinBox>(window->settings(), "字号")->value(), 21.0);
        // 行没有增减时还是原来那个控件，正在输入不会被打断
        QCOMPARE(named<QDoubleSpinBox>(window->settings(), "字号"), size);
        window->trigger("page.setup");
        window->flush();
        QCOMPARE(window->settings()->current(), int(SidePane::Document));
        auto top = named<QDoubleSpinBox>(window->settings(), "上");
        QVERIFY(top);
        const auto before = core()->state().revision;
        top->setValue(top->value() + 5);
        QVERIFY(core()->state().revision > before);
        window->trigger("edit.undo");
        window->flush();
        QCOMPARE(named<QDoubleSpinBox>(window->settings(), "上")->value(), top->value());
    }

    /// 每个窗口都能打开、画出来、关掉，内容放得下
    void everySheet() {
        view()->insert("1. 题目（　　）\nA. 一\tB. 二\n答案：A");
        for (auto id : {"style.manager", "layout.tabs", "question.boxes", "insert.answers", "show.hidden", "file.print", "question.batch", "search.organize", "file.pdf", "file.word"}) {
            window->run(id);
            QVERIFY2(window->sheetWindow()->isVisible(), id);
            QVERIFY2(!window->sheetWindow()->grab().isNull(), id);
            for (auto b : window->sheetWindow()->findChildren<QToolButton *>()) if (b->isVisible()) QVERIFY2(b->height() >= b->fontMetrics().height(), qPrintable(QString(id) + b->text()));
            closeSheet();
            QVERIFY2(!window->sheetWindow()->isVisible(), id);
            QVERIFY2(core()->query("form.sheet").isEmpty(), id);
        }
    }

    /// 一个字一个字地打，写到一半会多出、少掉提示行，输入框和光标都要还在
    void typingKeepsFocus() {
        window->run("draw.function");
        auto sheet = window->sheetWindow();
        QPointer<QLineEdit> field = named<QLineEdit>(sheet, "y =");
        QVERIFY(field);
        field->setFocus();
        field->clear();
        bool hadNotice = false;
        QString typed;
        for (const QChar c : QString("x^2-x-(x+1)/2")) {
            QTest::keyClick(field.data(), c.toLatin1());
            window->flush();
            QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
            typed += c;
            QVERIFY2(field, qPrintable("打完 " + typed + " 输入框没了"));
            QCOMPARE(sheet->focusWidget(), field.data());
            QCOMPARE(field->text(), typed);
            for (auto l : sheet->findChildren<QLabel *>("notice")) hadNotice |= l->isVisibleTo(sheet);
        }
        QVERIFY(hadNotice);
        // 光标停在中间改，位置也不动
        field->setCursorPosition(3);
        QTest::keyClick(field.data(), '+');
        window->flush();
        QCOMPARE(field->cursorPosition(), 4);
        closeSheet();
        // 别的窗口，凡是能打字的都试一遍
        view()->insert("1. 题目（　　）\nA. 一\tB. 二\n答案：A");
        int tried = 0;
        for (auto id : {"draw.function", "style.manager", "layout.tabs", "question.boxes", "insert.answers", "file.print", "question.batch", "search.organize", "page.background", "page.insert", "table.formula", "draw.coordinate"}) {
            window->run(id);
            if (!sheet->isVisible()) continue;
            QList<QPointer<QWidget>> fields;
            for (auto f : sheet->findChildren<QLineEdit *>()) if (f->isVisibleTo(sheet) && f->isEnabled() && !f->isReadOnly()) fields << f;
            for (auto f : sheet->findChildren<QPlainTextEdit *>()) if (f->isVisibleTo(sheet) && f->isEnabled()) fields << f;
            for (const auto &f : fields) {
                if (!f || !f->isVisibleTo(sheet)) continue;
                f->setFocus();
                auto had = sheet->focusWidget();
                for (const char c : {'1', '-', '(', '2'}) {
                    QTest::keyClick(f.data(), c);
                    window->flush();
                    QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
                    QVERIFY2(f && sheet->focusWidget() == had, qPrintable(QString(id) + " " + (f ? f->accessibleName() : "输入框没了")));
                }
                ++tried;
            }
            if (sheet->isVisible()) closeSheet();
        }
        QVERIFY2(tried > 15, qPrintable(QString::number(tried)));
    }

    void recognizeAndAnswers() {
        view()->insert("1. 题目（　　）\nA. 一\tB. 二\n答案：A\n2. 解方程\n答案：3");
        window->run("question.batch");
        press(window->sheetWindow(), "转成试题");
        QVERIFY(!window->sheetWindow()->isVisible());
        QVERIFY(text().contains("题目"));
        window->run("insert.answers");
        press(window->sheetWindow(), "插入");
        QVERIFY(text().contains("参考答案"));
        window->run("file.new");
        // 样式管理器里点“编辑”是叠在上面的窗口，关掉后回到下面的
        window->run("style.manager");
        press(window->sheetWindow(), "编辑");
        QCOMPARE(window->sheetWindow()->windowTitle(), "编辑样式");
        closeSheet();
        QCOMPARE(window->sheetWindow()->windowTitle(), "段落样式管理器");
        closeSheet();
        QVERIFY(!window->sheetWindow()->isVisible());
    }

    void tabStops() {
        window->run("layout.tabs");
        const int height = window->sheetWindow()->height();
        press(window->sheetWindow(), "添加");
        QCOMPARE(ask("ruler")["stops"].toArray().size(), 1);
        QVERIFY2(window->sheetWindow()->height() > height, qPrintable(QString("内容多了，窗口要变高 %1 → %2").arg(height).arg(window->sheetWindow()->height())));
        closeSheet();
        // 在标尺上点一下放一个，拖出去删掉
        auto rulers = window->findChildren<Ruler *>();
        auto across = rulers[0]->height() == Ruler::thickness ? rulers[0] : rulers[1];
        const auto data = ask("ruler");
        const double left = view()->pageRect(0).x() + data["column"].toDouble() * view()->zoom();
        const QPoint at(int(left + 200), 10);
        QTest::mousePress(across, Qt::LeftButton, {}, at);
        QCOMPARE(ask("ruler")["stops"].toArray().size(), 2);
        QTest::mouseMove(across, at + QPoint(40, 0));
        QTest::mouseRelease(across, Qt::LeftButton, {}, at + QPoint(40, 0));
        QCOMPARE(ask("ruler")["stops"].toArray().size(), 2);
        const double x = ask("ruler")["stops"][1]["x"].toDouble() * view()->zoom();
        QTest::mousePress(across, Qt::LeftButton, {}, QPoint(int(left + x), 10));
        QMouseEvent out(QEvent::MouseMove, QPointF(left + x, 90), across->mapToGlobal(QPointF(left + x, 90)), Qt::NoButton, Qt::LeftButton, {});
        QApplication::sendEvent(across, &out);
        QTest::mouseRelease(across, Qt::LeftButton, {}, QPoint(int(left + x), 90));
        QCOMPARE(ask("ruler")["stops"].toArray().size(), 1);
    }

    void search() {
        view()->insert("集合与集合");
        window->run("edit.replace");
        auto bar = window->findChild<SearchBar *>();
        QVERIFY(bar->isVisible());
        QTest::keyClicks(named<QLineEdit>(bar, "查找"), "x");
        QCOMPARE(ask("search")["count"].toInt(), 0);
        auto field = named<QLineEdit>(bar, "查找");
        field->clear();
        emit field->textEdited("集合");
        QCOMPARE(ask("search")["count"].toInt(), 2);
        emit named<QLineEdit>(bar, "替换为")->textEdited("数列");
        press(bar, "列出全部");
        QCOMPARE(bar->findChild<QListWidget *>()->count(), 2);
        QTest::keyClick(field, Qt::Key_Return);
        QCOMPARE(core()->selectedText(), "集合");
        QCOMPARE(text().count("集合"), 2);
        press(bar, "全部");
        QCOMPARE(text(), "数列与数列");
        QTest::keyClick(field, Qt::Key_Escape);
        QVERIFY(!bar->isVisible());
    }

    void painter() {
        view()->insert("甲乙");
        core()->command("move.left"); core()->command("move.left", true);
        view()->set("text.color", "#FF0000");
        window->run("edit.formatPainter");
        QVERIFY(window->stateOf("edit.formatPainter") & EDU_ON);
        QTest::keyClick(view(), Qt::Key_Escape);
        QVERIFY(!(window->stateOf("edit.formatPainter") & EDU_ON));
    }

    void copyAndPaste() {
        view()->insertTemplate("$\\frac{1}{2}$");
        core()->command("edit.selectAll");
        const std::unique_ptr<QMimeData> data(window->copied());
        window->run("file.new");
        window->paste(data.get());
        QCOMPARE(QString::fromUtf8((core()->command("edit.selectAll"), core()->query("copy.latex"))), "$\\frac{1}{2}$");
        // 只要文字时不带公式结构
        window->run("file.new");
        QMimeData plain;
        plain.setText("一\t二\r\n三");
        window->paste(&plain, MainWindow::TextOnly);
        QCOMPARE(core()->state().pages, 1);
        QVERIFY(text().contains("三"));
        // 截图之类的图片
        QMimeData picture;
        QImage image(60, 40, QImage::Format_RGB32);
        image.fill(Qt::red);
        picture.setImageData(image);
        const auto before = core()->state().revision;
        window->paste(&picture);
        QVERIFY(core()->state().revision > before);
    }

    void rtfClipboard() {
        view()->insertTemplate("图文 $\\frac{3}{5}$");
        QImage image(80, 40, QImage::Format_RGB32);
        image.fill(QColor("#304a70"));
        QMimeData picture;
        picture.setImageData(image);
        window->paste(&picture);
        QVERIFY(core()->command("edit.selectAll"));
        QElapsedTimer clock;
        clock.start();
        const std::unique_ptr<QMimeData> copied(window->copied());
        const auto rtf = copied->data("text/rtf");
        const auto time = clock.nsecsElapsed() / 1e6;
        qInfo().noquote() << QString("短选区完整复制 %1 毫秒，RTF %2 字节").arg(time, 0, 'f', 2).arg(rtf.size());
        QCOMPARE(copied->formats().size(), 4);
        QVERIFY(copied->hasText());
        QVERIFY(copied->hasFormat("application/x-papersmith"));
        QVERIFY(rtf.startsWith("{\\rtf1"));
        QVERIFY(rtf.contains("\\pngblip"));
        QMimeData onlyRtf;
        onlyRtf.setData("text/rtf", rtf);
        onlyRtf.setText("备用文字");
        onlyRtf.setImageData(image);
        window->run("file.new");
        view()->isOutput = true;
        const auto before = core()->state().revision;
        window->paste(&onlyRtf);
        QCOMPARE(core()->state().revision, before);
        view()->isOutput = false;
        window->paste(&onlyRtf);
        QVERIFY(core()->command("edit.selectAll"));
        QVERIFY(core()->query("copy.latex").contains("\\frac{3}{5}"));
        const auto fragment = QJsonDocument::fromJson(core()->query("copy.fragment")).object();
        QCOMPARE(fragment["pictures"].toObject().size(), 1);
        QVERIFY(QJsonDocument::fromJson(core()->query("paper"))["entries"].toArray().isEmpty());
        QVERIFY(core()->command("edit.undo"));
        QCOMPARE(text(), "");
        window->paste(&onlyRtf, MainWindow::TextOnly);
        QCOMPARE(text(), "备用文字");
        QMimeData damaged;
        damaged.setData("text/rtf", "{\\rtf1");
        damaged.setText("坏格式回退");
        damaged.setImageData(image);
        window->run("file.new");
        window->paste(&damaged);
        QCOMPARE(text(), "坏格式回退");

        // 网页、备忘录里的文字也带 RTF：照文字粘贴，LaTeX 还转成公式，不带来别处的颜色字号
        QMimeData note;
        note.setData("text/rtf", R"({\rtf1\ansi{\fonttbl{\f0 Helvetica;}}{\colortbl;\red255\green0\blue0;}\f0\fs48 Solve {\cf1 $x^2=4$}\par})");
        note.setText("Solve $x^2=4$");
        window->run("file.new");
        window->paste(&note);
        QVERIFY(core()->command("edit.selectAll"));
        QVERIFY2(!core()->query("copy.fragment").contains("FF0000"), core()->query("copy.fragment").constData());
        QVERIFY(core()->query("copy.fragment").contains("script"));
        // 有加粗的留着加粗，选“保留原样”时颜色字号也留着
        QMimeData bold;
        bold.setData("text/rtf", R"({\rtf1\ansi{\colortbl;\red255\green0\blue0;}\cf1 a {\b key} word\par})");
        bold.setText("a key word");
        window->run("file.new");
        window->paste(&bold);
        QVERIFY(core()->command("edit.selectAll"));
        QVERIFY(core()->query("copy.fragment").contains("bold"));
        window->run("file.new");
        window->paste(&note, MainWindow::Original);
        QVERIFY(core()->command("edit.selectAll"));
        QVERIFY2(core()->query("copy.fragment").contains("FF0000"), core()->query("copy.fragment").left(600).constData());
    }

    /// 和 EduEditer 互相复制：只有它的格式时也能粘，公式还是公式；读不出来就粘文字
    void wsdClipboard() {
        const QString type = "application/x-eduediter-text";
        view()->insertTemplate("求 $\\frac{3}{5}$ 的值");
        QVERIFY(core()->command("edit.selectAll"));
        QElapsedTimer clock;
        clock.start();
        const auto wsd = core()->query("copy.wsd");
        qInfo().noquote() << QString("转成 EduEditer 的格式 %1 毫秒，%2 字节").arg(clock.nsecsElapsed() / 1e6, 0, 'f', 2).arg(wsd.size());
        QCOMPARE(int(wsd.at(0)), 5);
        QCOMPARE(std::unique_ptr<QMimeData>(window->copied())->data(type), wsd);
        QMimeData outside;
        outside.setData(type, wsd + QByteArray(7, '\0'));
        outside.setText("备用文字");
        window->run("file.new");
        for (const auto how : {MainWindow::Usual, MainWindow::Original}) {
            window->paste(&outside, how);
            QVERIFY(core()->command("edit.selectAll"));
            QVERIFY2(core()->query("copy.latex").contains("求 $\\frac{3}{5}$ 的值"), core()->query("copy.latex").constData());
            QVERIFY(core()->command("edit.undo"));
            QCOMPARE(text(), "");
        }
        window->paste(&outside, MainWindow::TextOnly);
        QCOMPARE(text(), "备用文字");
        QMimeData damaged;
        damaged.setData(type, wsd.left(wsd.size() / 2));
        damaged.setText("坏格式回退");
        window->run("file.new");
        window->paste(&damaged);
        QCOMPARE(text(), "坏格式回退");
    }

    /// AI 回复里的 Markdown 表格，普通粘贴就成表格，带着 RTF 也一样；“只粘贴文字”照原样
    void markdownTable() {
        const QString source = "结果如下：\n\n| 函数 | 值 |\n|:--|--:|\n| $x^2$ | **4** |\n\n完";
        QMimeData data;
        data.setText(source);
        data.setData("text/rtf", R"({\rtf1\ansi | {\b a} | b |\par |--|--|\par})");
        window->paste(&data);
        QVERIFY(core()->command("edit.selectAll"));
        QVERIFY2(core()->query("copy.fragment").contains("\"table\""), core()->query("copy.fragment").left(500).constData());
        QVERIFY(!text().contains("|"));
        QVERIFY(text().contains("结果如下") && text().contains("完"));
        window->run("file.new");
        window->paste(&data, MainWindow::TextOnly);
        QVERIFY2(text().contains("|:--|--:|"), qPrintable(text()));
    }

    /// 网页表格只在普通粘贴时转换，办公软件的剪贴板仍用 RTF。
    void htmlTable() {
        QMimeData data;
        data.setText("备用文字");
        const QString table = "<table><tr><th>函数</th><th>值</th></tr><tr><td>x</td><td>4</td></tr></table>";
        data.setHtml("<p>片段之外</p><!--StartFragment --><p>结果如下</p>" + table + "<p>完</p><!--EndFragment--><p>片段之外</p>");
        data.setData("text/rtf", R"({\rtf1\ansi {\b Office} RTF\par})");
        window->paste(&data);
        QVERIFY(core()->command("edit.selectAll"));
        QVERIFY(core()->query("copy.fragment").contains("\"table\""));
        const auto pasted = text();
        QVERIFY(pasted.contains("结果如下") && pasted.contains("完"));
        QVERIFY(!pasted.contains("片段之外"));
        QVERIFY(core()->command("edit.undo"));
        QCOMPARE(text(), "");

        window->paste(&data, MainWindow::TextOnly);
        QCOMPARE(text(), "备用文字");
        window->run("file.new");
        window->paste(&data, MainWindow::Original);
        QCOMPARE(text(), "Office RTF");

        const QStringList markers{
            "<html xmlns:o='urn:schemas-microsoft-com:office:office'>",
            "<div class='MsoNormal'>",
            "<meta name='ProgId' content='Word.Document'>",
            "<meta name='ProgId' content='Excel.Sheet'>",
            "<meta name='Generator' content='WPS Office'>",
            "<style>td{mso-number-format:General}</style>",
        };
        for (const auto &marker : markers) {
            window->run("file.new");
            data.setHtml(marker + "<!--StartFragment-->" + table + "<!--EndFragment-->");
            window->paste(&data);
            QCOMPARE(text(), "Office RTF");
        }
    }

    /// 几份文档各有各的内容和撤销；同一个文件不重复打开
    void documents() {
        view()->insert("第一份");
        window->run("file.new");
        QCOMPARE(window->documents(), 2);
        view()->insert("第二份");
        auto tabs = window->findChild<QTabBar *>("documents");
        QVERIFY(tabs->isVisible());
        tabs->setCurrentIndex(0);
        QCOMPARE(text(), "第一份");
        tabs->setCurrentIndex(1);
        QCOMPARE(text(), "第二份");
        QString error;
        QFile f(folder.filePath("题.edudoc"));
        QVERIFY(f.open(QFile::WriteOnly) && f.write(core()->save(EDU_NATIVE, &error)) > 0);
        f.close();
        QVERIFY(window->open(f.fileName()) && window->open(f.fileName()));
        QCOMPARE(window->documents(), 3);
        // 资料里改了文件夹名，打开着的存回新位置，不在旧位置另生一份
        QVERIFY(QDir().mkpath(folder.filePath("甲")) && QFile::rename(f.fileName(), folder.filePath("甲/题.edudoc")) && window->open(folder.filePath("甲/题.edudoc")));
        const auto from = QFileInfo(folder.filePath("甲")).canonicalFilePath(), to = QFileInfo(from).path() + "/乙";
        QVERIFY(QDir().rename(from, to));
        window->follow(from, to);
        view()->insert("改");
        window->run("file.save");
        QVERIFY(!QFileInfo::exists(from) && !core()->state().isModified);
        window->run("file.close");
        QCOMPARE(window->documents(), 3);
        // 没改过的直接关，不问
        window->run("file.close");
        QCOMPARE(window->documents(), 2);
    }

    /// 默认存成自己的格式，看得懂内容；导出 .wsd 不改变正在编辑的文件
    void formats() {
        // 弹了警告就记下来并关掉，免得一直等人点
        QStringList warnings;
        QTimer closer;
        connect(&closer, &QTimer::timeout, this, [&] { for (auto w : QApplication::topLevelWidgets()) if (auto box = qobject_cast<QMessageBox *>(w); box && !box->isHidden()) { warnings += box->text(); box->done(0); } });
        closer.start(100);
        QString offered;
        const auto answer = [&](const QString &name) { window->pickTarget = [&, name](const QString &, const QString &path, const QString &) { offered = path; return folder.filePath(name); }; };
        const auto bytes = [&](const QString &name) { QFile f(folder.filePath(name)); return f.open(QFile::ReadOnly) ? f.readAll() : QByteArray(); };
        view()->insert("可以直接读");
        answer("自己的");
        window->run("file.save");
        QCOMPARE(warnings, QStringList());
        QVERIFY(offered.endsWith(".edudoc"));
        QVERIFY(!core()->state().isModified);
        const auto own = bytes("自己的.edudoc");
        QVERIFY(own.startsWith(QByteArray("EduPaper 文档 格式2")));
        QVERIFY(own.contains("可以直接读"));
        view()->insert("，又改了");
        answer("交给别人.wsd");
        window->run("file.wsd");
        QVERIFY(offered.endsWith(".wsd"));
        QVERIFY(!bytes("交给别人.wsd").isEmpty());
        QVERIFY(core()->state().isModified);
        QCOMPARE(bytes("自己的.edudoc"), own);
        // 再存仍回到自己的文件，不再问
        window->run("file.save");
        QVERIFY(bytes("自己的.edudoc").contains("又改了"));
        // 从 .wsd 打开的，存回 .wsd
        QVERIFY(window->open(folder.filePath("交给别人.wsd")));
        const auto old = bytes("交给别人.wsd");
        view()->insert("甲");
        window->run("file.save");
        QCOMPARE(warnings, QStringList());
        QVERIFY(bytes("交给别人.wsd") != old && !bytes("交给别人.wsd").startsWith("EduPaper"));
    }

    /// 从菜单开始放：答案单击才出现，填空点中才出现；停在哪页，回来看哪页
    void playing() {
        const auto ink = [](Player *p) {
            // 不算左下角的工具条，它动一下鼠标就出来
            const auto image = p->grab(QRect(0, 0, p->width(), p->height() - 60)).toImage().convertToFormat(QImage::Format_RGB32);
            int dark = 0;
            for (int y = 0; y < image.height(); ++y) for (int x = 0; x < image.width(); ++x) dark += qGray(image.pixel(x, y)) < 128;
            return dark;
        };
        window->beginPlay = [](Player *p) { p->resize(1200, 900); p->show(); };
        QFile f(folder.filePath("放.edudoc"));
        QVERIFY(f.open(QFile::WriteOnly));
        QString text = "PaperSmith 文档 格式2\n\n【正文】\n〔题目 题1 一类〕\n  内容 [\"题目\", {\"fill\": {\"_0\": 4, \"_1\": [{\"text\": {\"_0\": \"甲乙丙丁\", \"_1\": \"normal\"}}]}}]\n〔答案 题1 一类〕答案答案答案答案\n";
        for (int i = 0; i < 40; ++i) text += "〔正文〕后面的正文\n";
        f.write((text + "〔答案 题1 一类〕最后的答案\n").toUtf8());
        f.close();
        QVERIFY(window->open(f.fileName()));
        const auto page = QJsonDocument::fromJson(core()->query("play 0")).object();
        QCOMPARE(page["steps"].toArray().size(), 3);
        window->run("play.start");
        QPointer<Player> player = window->play(0);
        QVERIFY(player);
        const int before = ink(player);
        QTest::keyClick(player, Qt::Key_Space);
        QTest::keyClick(player, Qt::Key_Space); // 正在放，马上放完
        const int answered = ink(player);
        QVERIFY2(answered > before + 50, qPrintable(QString("%1 %2").arg(before).arg(answered)));
        const auto hit = page["steps"].toArray().last()["hits"][0]; // 点中才出现的排在最后
        // 竖版页放大到屏宽
        const double scale = player->width() / page["size"][0].toDouble();
        QTest::mouseClick(player, Qt::LeftButton, {}, QPoint(int((hit[0].toDouble() + hit[2].toDouble() / 2) * scale), int((hit[1].toDouble() + hit[3].toDouble() / 2) * scale)));
        QTRY_VERIFY_WITH_TIMEOUT(ink(player) > answered + 20, 3000);
        QTest::keyClick(player, Qt::Key_Backspace);
        QTRY_COMPARE_WITH_TIMEOUT(ink(player), answered, 3000);
        // 最后的答案在屏幕外面：先滚下去，再出现；切到整页时三步都在
        const auto bottom = [&] { return player->grab(QRect(0, player->height() / 2, player->width(), player->height() / 2 - 60)).toImage(); };
        const auto old = bottom();
        QTest::keyClick(player, Qt::Key_Space);
        QTRY_VERIFY_WITH_TIMEOUT(bottom() != old, 3000);
        QTest::keyClick(player, Qt::Key_Space);
        QTest::qWait(700);
        QCOMPARE(player->page(), 0);
        QTest::keyClick(player, Qt::Key_Z);
        const int whole = ink(player);
        QTest::keyClick(player, Qt::Key_Z);
        QVERIFY(ink(player) != whole);
        QTest::keyClick(player, Qt::Key_Escape);
        QTRY_VERIFY_WITH_TIMEOUT(!player, 3000);
        window->beginPlay = nullptr;
    }

    /// 插入声音，放的时候在原位有控件；文件挪了地方，到文档的文件夹里找
    void media() {
        const auto wav = [&](const QString &path) {
            QByteArray data(8000, '\0'), head;
            QDataStream s(&head, QIODevice::WriteOnly);
            s.setByteOrder(QDataStream::LittleEndian);
            s.writeRawData("RIFF", 4); s << quint32(36 + data.size()); s.writeRawData("WAVEfmt ", 8);
            s << quint32(16) << quint16(1) << quint16(1) << quint32(8000) << quint32(8000) << quint16(1) << quint16(8);
            s.writeRawData("data", 4); s << quint32(data.size());
            data.fill('\x80');
            QFile f(path);
            QVERIFY(f.open(QFile::WriteOnly));
            f.write(head + data);
        };
        wav(folder.filePath("声音 1.wav"));
        if (!window->insertMedia(folder.filePath("声音 1.wav"), false)) QSKIP("这个环境没有系统的媒体组件");
        QVERIFY(!window->insertMedia(folder.filePath("声音 1.wav"), true));
        QVERIFY(!window->insertMedia(folder.filePath("没有.wav"), false));
        DocumentSource there(std::shared_ptr<Core>(std::shared_ptr<Core>(), core()), folder.path());
        QCOMPARE(there.page(0).media.size(), 1);
        QCOMPARE(there.page(0).media[0].file, folder.filePath("声音 1.wav"));
        QDir().mkpath(folder.filePath("别处"));
        QVERIFY(QFile::rename(folder.filePath("声音 1.wav"), folder.filePath("别处/声音 1.wav")));
        QCOMPARE(DocumentSource(std::shared_ptr<Core>(std::shared_ptr<Core>(), core()), folder.filePath("别处")).page(0).media[0].file, folder.filePath("别处/声音 1.wav"));
        window->beginPlay = [](Player *p) { p->resize(800, 600); p->show(); };
        auto player = window->play(0);
        QTRY_COMPARE_WITH_TIMEOUT(player->findChildren<MediaView *>().size(), 1, 2000);
        player->close();
        window->beginPlay = nullptr;
    }

    /// 没保存就退出，下次启动时找回来；保存以后不再有
    void recovery() {
        view()->insert("还没保存");
        QTRY_COMPARE_WITH_TIMEOUT(Storage::drafts().size(), 1, 5000);
        window.reset();
        init();
        window->recover();
        QCOMPARE(window->documents(), 1);
        QCOMPARE(text(), "还没保存");
        QVERIFY(core()->state().isModified);
        for (const auto &d : Storage::drafts()) Storage::drop(d.id);
        QVERIFY(Storage::drafts().isEmpty());
    }

    /// 存模板：写进用户文件夹，重新读得出来，删除时文件也没了
    void templates() {
        window->trigger("style.template");
        window->flush();
        auto name = named<QLineEdit>(window->settings(), "名称");
        QVERIFY(name);
        name->setText("周练");
        emit name->textEdited("周练");
        window->flush();
        press(window->settings(), "保存");
        QVERIFY(QFile::exists(folder.filePath("模板/周练.json")));
        QVERIFY(named<QLabel>(window->settings(), "周练"));
    }

    /// 点答题括号出菜单；左侧空白处单击选一行；右击出菜单
    void mouse() {
        view()->insert("一二三四");
        const auto caret = core()->state().caret;
        QTest::mouseClick(view()->viewport(), Qt::LeftButton, {}, on(20, caret.y + 5));
        QCOMPARE(core()->selectedText(), "一二三四");
        int asked = 0;
        connect(view(), &PageView::menuAsked, this, [&] { ++asked; });
        QContextMenuEvent e(QContextMenuEvent::Mouse, on(caret.x - 5, caret.y + 5), {});
        QApplication::sendEvent(view()->viewport(), &e);
        QCOMPARE(asked, 1);
        QMenu *menu = nullptr;
        for (auto m : window->findChildren<QMenu *>()) if (m->isVisible()) menu = m;
        QVERIFY(menu && menu->actions().size() > 8);
        menu->close();
    }

    /// 键位表里的每一个键都有对应的命令；画布里的单键见 drawing
    void keymap() {
        QFile f(":/config/keymap.json");
        QVERIFY(f.open(QFile::ReadOnly));
        const auto keys = QJsonDocument::fromJson(f.readAll()).object();
        QSet<QString> bound;
        for (auto a : window->findChildren<QAction *>()) for (const auto &k : a->shortcuts()) {
            QVERIFY2(!bound.contains(k.toString()), qPrintable("两个命令用同一个键 " + k.toString() + "：" + a->text()));
            bound << k.toString();
        }
        QStringList missing;
        for (auto it = keys.begin(); it != keys.end(); ++it) {
            const auto key = it->toString();
            if (it.key().startsWith("draw.") || it.key() == "insert.canvas" || key.startsWith("space+")) continue;
            if (!bound.contains(QKeySequence(QString(key).replace("cmd", "Ctrl").replace("opt", "Alt")).toString())) missing << it.key() + " " + key;
        }
        QVERIFY2(missing.isEmpty(), qPrintable(missing.join("，")));
    }

    /// 命令搜索，字不挨着也找得到
    void finder() {
        window->run("app.search");
        auto f = window->findChild<Finder *>();
        QVERIFY(f->isVisible());
        auto field = f->findChild<QLineEdit *>();
        emit field->textEdited("页脚");
        auto list = f->findChild<QListWidget *>();
        QVERIFY(list->item(0)->text().startsWith("页眉页脚"));
        QTest::keyClick(field, Qt::Key_Return);
        window->flush();
        QCOMPARE(window->settings()->current(), int(SidePane::Document));
    }

    /// 白纸上的开头：点一张卡片就开始，有了内容就收起，撤销到白纸又出来
    void startCards() {
        auto start = window->findChild<StartPanel *>();
        QVERIFY(start->isVisible());
        press(start, "解答题");
        QVERIFY(!start->isVisible());
        QCOMPARE(plain(), QString("\n（1）\n（2）\n【答案】\n【解析】"));
        window->run("edit.undo");
        QVERIFY(start->isVisible());
        view()->insert("字");
        QVERIFY(!start->isVisible());
        window->run("edit.undo");
        QVERIFY(start->isVisible());
        // 卡片不抢焦点，挡不住打字、组字
        QInputMethodEvent e("ni", {});
        QApplication::sendEvent(view(), &e);
        QVERIFY(!start->isVisible());
        QInputMethodEvent done;
        QApplication::sendEvent(view(), &done);
        QVERIFY(start->isVisible());
        window->trigger("view.output");
        QVERIFY(!start->isVisible());
        window->trigger("view.output");
        // 卡片、“常用”页上写的命令都有
        QFile f(":/commands.json");
        QVERIFY(f.open(QFile::ReadOnly));
        const auto all = QJsonDocument::fromJson(f.readAll()).object();
        std::function<void(const QJsonValue &)> walk = [&](const QJsonValue &v) {
            for (const auto &c : v.toArray()) walk(c);
            const auto o = v.toObject();
            if (o.isEmpty()) return;
            if (o.contains("id") && o["id"] != "home") QVERIFY2(window->stateOf(o["id"].toString()) & EDU_KNOWN, qPrintable(o["id"].toString()));
            if (o.contains("icon")) QVERIFY2(QFile::exists(":/icons/ribbon/" + o["icon"].toString() + ".svg"), qPrintable(o["icon"].toString()));
            for (auto part : {"groups", "items", "stack", "menu", "cards"}) walk(o[part]);
        };
        walk(all["home"]);
        walk(all["start"]);
    }
    /// 看学生卷：纸上面写着在看什么，点“回到编辑”或按 Esc 就回来
    void backToEditing() {
        auto bar = window->findChild<QWidget *>("showing");
        QVERIFY(!bar->isVisible());
        view()->insert("一段");
        for (bool isKey : {false, true}) {
            window->trigger("edition.student");
            QVERIFY(bar->isVisible() && view()->isOutput);
            QVERIFY(bar->findChild<QLabel *>()->text().contains("学生卷"));
            if (isKey) QTest::keyClick(view(), Qt::Key_Escape); else press(bar, "回到编辑");
            QVERIFY(!bar->isVisible() && !view()->isOutput);
        }
    }
    /// 点不了的按钮都说得出原因；说明写的都是真有的命令；状态栏的话每种都写了
    void helpIsComplete() {
        QFile f(":/help.json");
        QVERIFY(f.open(QFile::ReadOnly));
        QJsonParseError error;
        const auto all = QJsonDocument::fromJson(f.readAll(), &error).object();
        QVERIFY2(!all.isEmpty(), qPrintable(error.errorString()));
        const auto about = all["commands"].toObject();
        QStringList wrong;
        QFile r(":/config/ribbon.json");
        QVERIFY(r.open(QFile::ReadOnly));
        const auto ribbon = QString::fromUtf8(r.readAll());
        for (auto it = about.begin(); it != about.end(); ++it) {
            const auto id = it.key();
            if (!(window->stateOf(id) & EDU_KNOWN) && !id.startsWith("template.") && !id.startsWith("symbol.") && !ribbon.contains("\"" + id + "\"")) wrong << "没有这个命令 " + id;
            if (it->toObject()["say"].toString().size() > 32) wrong << "太长 " + id;
        }
        for (const auto &text : {ribbon, QString(R"("edit.undo" "edit.redo" "question.solve")")}) {
            auto found = QRegularExpression("\"([a-z]+\\.[A-Za-z0-9.]+)\"").globalMatch(text);
            while (found.hasNext()) {
                const auto id = found.next().captured(1);
                const int s = window->stateOf(id);
                if (s & EDU_KNOWN && !(s & EDU_ENABLED) && window->why(id).isEmpty()) wrong << "没写原因 " + id;
            }
        }
        QVERIFY2(wrong.isEmpty(), qPrintable(wrong.join("\n")));
        for (auto at : {"drawing", "selected", "cell", "numerator", "slot", "slotEnd", "math", "blank", "question", "body"}) QVERIFY2(!all["tips"][at].toString().isEmpty(), at);
        for (auto next : {"stem", "stemChoice", "stemFill", "part", "option", "answer", "analysis"}) QVERIFY2(!all["nexts"][next].toString().isEmpty(), next);
    }
    /// 状态栏跟着光标说；有别的话要说时让开，说完再回来；能关掉
    void guideFollowsCaret() {
        auto guide = window->findChild<QLabel *>("guide");
        QCOMPARE(guide->text(), QString());
        window->trigger("question.new.choice");
        QCOMPARE(guide->text(), QString("按 Tab 写选项 A"));
        window->trigger("template.分数");
        QCOMPARE(guide->text(), QString("按空格到分母"));
        window->say("别的话", 30);
        QCOMPARE(guide->text(), QString());
        QTRY_COMPARE(guide->text(), QString("按空格到分母"));
        window->trigger("view.tips");
        QCOMPARE(guide->text(), QString());
        window->trigger("view.tips");
        // 快捷键按了不起作用时说原因
        window->trigger("edit.undo");
        window->trigger("edit.undo");
        window->run("question.forward");
        QCOMPARE(window->findChild<QLabel *>("tip")->text(), QString("先把光标放在一道题里"));
    }
    /// 用大白话也搜得到；点不了的排在后面，写着原因
    void plainWords() {
        auto f = window->findChild<Finder *>();
        auto field = f->findChild<QLineEdit *>();
        auto list = f->findChild<QListWidget *>();
        window->run("app.search");
        // 还没打字时只列“常用”页的
        QStringList first;
        for (int i = 0; i < list->count(); ++i) first << list->item(i)->data(Qt::UserRole).toString();
        QVERIFY(first.contains("question.new.choice") && first.contains("file.pdf") && !first.contains("symbol.because") && first.size() < 30);
        for (const auto &[words, id] : {std::pair<QString, QString>{"去掉答案", "edition.student"}, {"怎么打分数", "template.分数"}, {"根号", "template.二次方根"}, {"因为", "symbol.because"}, {"识别卷子", "bank.import"}, {"打印预览", "view.output"}, {"不要这道题", "question.remove"}, {"导出", "file.pdf"}}) {
            emit field->textEdited(words);
            QStringList found;
            for (int i = 0; i < std::min(list->count(), 4); ++i) found << list->item(i)->data(Qt::UserRole).toString();
            QVERIFY2(found.contains(id), qPrintable(words + "：" + found.join("，")));
        }
        emit field->textEdited("合并");
        QVERIFY(list->item(0)->text().contains("现在点不了：先在表格里拖着选中几格"));
        QTest::keyClick(field, Qt::Key_Return);
        QCOMPARE(window->findChild<QLabel *>("tip")->text(), QString("先在表格里拖着选中几格"));
    }
    /// “常用”页、开头、右侧栏的开关记到下次
    void mathGuideShows() {
        auto card = window->findChild<MathGuide *>();
        QVERIFY(card && !card->isVisible());
        window->run("mode.math");
        QVERIFY(card->isVisible());
        // 不挡光标，不抢焦点
        QVERIFY(!card->geometry().intersects(view()->caretRect().toAlignedRect()));
        const auto rows = card->findChildren<QPushButton *>("mathRow");
        QVERIFY(rows.size() >= 6);
        for (auto row : rows) {
            QVERIFY(!core()->state().canUndo);
            row->click();
            QVERIFY2(core()->state().canUndo, qPrintable(row->accessibleName()));
            window->run("edit.undo");
            window->run("mode.math");
        }
        window->run("mode.normal");
        QVERIFY(!card->isVisible());
        window->run("mode.math");
        window->trigger("view.output");
        QVERIFY(!card->isVisible());
        window->trigger("view.output");
        for (auto b : card->findChildren<QPushButton *>()) if (b->text() == "不再显示") b->click();
        QVERIFY(!card->isVisible());
        init();
        window->run("mode.math");
        QVERIFY(!window->findChild<MathGuide *>()->isVisible());
    }
    /// 灰字提示的每一种空，底部提示里也有说法，不会只剩半句
    void tipsAreWhole() {
        auto json = [](const char *name) { QFile f(name); return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject(); };
        auto names = json(":/config/questions.json")["prompts"].toObject().keys();
        QVERIFY(names.size() >= 8);
        names << "gap";
        for (const auto &name : names) {
            const auto text = Help::tip({{"at", "blank"}, {"next", name}, {"letter", "2"}});
            QVERIFY2(text.size() > QString("按 Tab 写").size() && !text.contains('{'), qPrintable(name + "：" + text));
        }
        for (auto at : {"drawing", "selected", "cell", "numerator", "slot", "slotEnd", "math", "gap", "formula", "question", "body"}) {
            const auto text = Help::tip({{"at", at}, {"letter", "2"}});
            QVERIFY2(!text.isEmpty() && !text.contains('{'), at);
        }
    }
    void lessonTemplates() {
        auto start = window->findChild<StartPanel *>();
        QTRY_VERIFY(start && start->isVisible());
        press(start, "套用模板");
        auto sheet = window->sheetWindow();
        QTRY_VERIFY(sheet->isVisible());
        QCOMPARE(sheet->windowTitle(), QString("学案和试卷"));
        QCOMPARE(sheet->pageCount(), 1);
        press(sheet, "从空白开始");
        QVERIFY(!sheet->isVisible());
        QVERIFY(!core()->query("blank").isEmpty());

        press(start, "套用模板");
        press(sheet, "用这个");
        QCOMPARE(ask("questions")["questions"].toArray().size(), 15);
        // 大标题、11 处正文、15 道题里的空，一处不漏
        const int spaces = 91;
        for (int i = 0; i < spaces; ++i) {
            view()->insert(QString("填写%1处").arg(i));
            if (i < spaces - 1) QTest::keyClick(view(), Qt::Key_Tab);
        }
        const auto filled = plain();
        qsizetype place = -1;
        for (int i = 0; i < spaces; ++i) {
            const auto at = filled.indexOf(QString("填写%1处").arg(i));
            QVERIFY2(at > place, qPrintable(filled));
            place = at;
        }
        QVERIFY(filled.startsWith("填写0处"));
        QVERIFY(filled.endsWith(QString("【解析】填写%1处").arg(spaces - 1)));

        window->run("file.lesson.save");
        QTRY_COMPARE(sheet->windowTitle(), QString("存成学案模板"));
        window->change("form.sheet./名称", "窗口测试学案");
        press(sheet, "保存");
        const auto saved = Storage::path("学案和试卷/窗口测试学案.json");
        QVERIFY(QFile::exists(saved));
        Storage::load();
        window->run("file.new");
        window->run("file.lesson");
        QTRY_COMPARE(sheet->windowTitle(), QString("学案和试卷"));
        QLabel *card = nullptr;
        for (auto label : sheet->findChildren<QLabel *>("cardTitle")) if (label->text() == "窗口测试学案") card = label;
        QVERIFY(card);
        QTest::mouseClick(card->parentWidget(), Qt::LeftButton);
        press(sheet, "用这个");
        QCOMPARE(plain(), filled);

        window->run("file.lesson");
        const auto trash = folder.filePath("废纸篓中的学案.json");
        const auto move = Storage::toTrash;
        Storage::toTrash = [&](const QString &path) { return QFile::rename(path, trash); };
        auto remove = named(sheet, "删除");
        if (remove) remove->click();
        Storage::toTrash = move;
        QVERIFY(remove);
        QVERIFY(QFile::exists(trash));
        QVERIFY(!QFile::exists(saved));
        QVERIFY(!named(sheet, "删除"));
    }
    void samplePaper() {
        window->trigger("file.sample");
        const auto text = plain();
        QVERIFY2(text.startsWith("高一数学示例卷"), qPrintable(text.left(40)));
        for (auto bad : {"\\frac", "{{blank", "$", "asset:"}) QVERIFY2(!text.contains(bad), bad);
        QCOMPARE(ask("questions")["questions"].toArray().size(), 12);
        QCOMPARE(text.count("【答案】"), 14);
    }
    void guidePages() {
        QFile f(":/commands.json");
        QVERIFY(f.open(QFile::ReadOnly));
        const auto all = QJsonDocument::fromJson(f.readAll()).object()["commands"].toObject();
        int count = 0;
        for (auto it = all.begin(); it != all.end(); ++it) {
            if (!it.key().startsWith("guide.")) continue;
            ++count;
            window->trigger(it.key());
            auto page = window->findChild<QTextBrowser *>("guidePage");
            QVERIFY(page);
            const auto shown = page->toPlainText();
            QVERIFY2(shown.size() > 200, qPrintable(it.key()));
            for (auto raw : {"##", "**", "`", "| --", "&lt;", "</"}) QVERIFY2(!shown.contains(raw), qPrintable(it.key() + raw));
            if (Platform::name != "mac") QVERIFY(!shown.contains("⇧"));
        }
        QCOMPARE(count, 3);
        // 换着看用的是同一个窗口
        QCOMPARE(window->findChildren<QTextBrowser *>("guidePage").size(), 1);
        window->findChild<QDialog *>("guides")->close();
        QCOMPARE(Guides::html("## 甲\n\n- 一 **二**\n- 三\n\n1. 四"), QString("<h2>甲</h2><ul><li>一 <b>二</b></li><li>三</li></ul><ol><li>四</li></ol>"));
    }
    void keptSwitches() {
        QVERIFY(named(window.get(), "从题库选题"));
        QVERIFY(!window->settings()->isVisible());
        window->trigger("view.rightPanel");
        window->trigger("view.home");
        press(window->findChild<StartPanel *>(), "不再显示");
        QVERIFY(!named(window.get(), "常用"));
        QVERIFY(named(window.get(), "综合修正"));
        init();
        QVERIFY(window->settings()->isVisible());
        QVERIFY(!named(window.get(), "常用"));
        QVERIFY(named(window.get(), "综合修正"));
        QVERIFY(!window->findChild<StartPanel *>()->isVisible());
        QVERIFY(QFile::remove(Storage::path("界面.json")));
        init();
        QVERIFY(named(window.get(), "从题库选题"));
    }

    void sheetPdf() {
        window->run("file.print");
        const auto pdf = makePdf(*core(), "拼版", EDU_SHEET, window->sheetWindow()->pageCount(), window->sheetWindow()->pageSize());
        QVERIFY(pdf.startsWith("%PDF") && pdf.contains("1190.5"));
    }

    /// 一段字由几种字体拼出来时，后面几种字体的字不能误报；哪种字体都没有的要报出来
    void missingGlyphs() {
        const QString name = "PaperSmithMath", text = QStringLiteral("+\u2701\u2703\u0378");
        EduFont font{};
        font.name = name.utf16(); font.nameCount = int(name.size()); font.size = 12; font.squeeze = 1;
        QString got;
        makeHost().missing(&font, text.utf16(), int(text.size()), &got, [](void *sink, const void *bytes, int64_t count) { *static_cast<QString *>(sink) = QString(static_cast<const QChar *>(bytes), count / 2); });
        QCOMPARE(got, QStringLiteral("\u0378"));
    }

    void exportCheck() {
        QString target;
        window->pickTarget = [&](const QString &, const QString &, const QString &) { return target; };

        // 1. 没问题时不出窗口，直接导出
        view()->insert("正常正文内容，可以顺利导出。");
        target = folder.path() + "/clean.pdf";
        window->run("file.pdf");
        press(window->sheetWindow(), "选择位置…");
        QVERIFY(!window->exportCheckWindow());
        QVERIFY(!window->exportNoticeButton()->isVisible());
        {
            QFile f(target);
            QVERIFY(f.open(QFile::ReadOnly));
            QVERIFY(f.readAll().startsWith("%PDF"));
        }

        // 2. 只有提醒时照常导出，底部状态栏可点开提醒列表
        window->trigger("file.new");
        window->trigger("question.new.choice");
        target = folder.path() + "/notice.pdf";
        window->run("file.pdf");
        press(window->sheetWindow(), "选择位置…");
        QVERIFY2(!window->exportCheckWindow(), core()->query("exportCheck").constData());
        QVERIFY(QFile::exists(target));
        QVERIFY(window->exportNoticeButton()->isVisible());
        QVERIFY2(window->exportNoticeButton()->text().contains("已导出 notice.pdf；"), qPrintable(window->exportNoticeButton()->text()));
        window->exportNoticeButton()->click();
        QVERIFY(window->exportCheckWindow() && window->exportCheckWindow()->isVisible());
        press(window->exportCheckWindow(), "关闭");
        QTRY_VERIFY(!window->exportCheckWindow());

        // Word 里做不到的，导出后也列出来，没有位置可跳
        window->trigger("file.new");
        view()->insert("圆角框里的字");
        core()->command("edit.selectAll");
        auto fragment = QJsonDocument::fromJson(core()->query("copy.fragment")).object();
        auto paragraphs = fragment["paragraphs"].toArray();
        auto first = paragraphs[0].toObject();
        auto style = first["style"].toObject();
        style["frame"] = QJsonObject{{"color", "#304A70"}, {"width", 1}, {"radius", 6}, {"dashed", false}};
        first["style"] = style;
        paragraphs = {first, first};
        fragment["paragraphs"] = paragraphs;
        QVERIFY(core()->set("paste.original", QString::fromUtf8(QJsonDocument(fragment).toJson())));
        target = folder.path() + "/note.docx";
        window->run("file.word");
        press(window->sheetWindow(), "选择位置…");
        QVERIFY(QFile::exists(target));
        QVERIFY2(window->exportNoticeButton()->isVisible() && window->exportNoticeButton()->text().contains("圆角框在 Word 里是直角"), qPrintable(window->exportNoticeButton()->text()));
        window->exportNoticeButton()->click();
        QVERIFY(window->exportCheckWindow());
        for (auto b : window->exportCheckWindow()->findChildren<QToolButton *>()) QVERIFY(b->text() != "定位");
        press(window->exportCheckWindow(), "关闭");
        QTRY_VERIFY(!window->exportCheckWindow());

        // 3. 有严重问题时弹检查窗口：点“去看看”跳过去并关窗，点“照样导出”能真正导出
        window->trigger("file.new");
        view()->insert("第一段正常文字");
        QTest::keyClick(view(), Qt::Key_Return);
        view()->insert(QStringLiteral("第二段缺字") + QChar(0x0378));
        core()->command("move.documentStart");
        target = folder.path() + "/severe.pdf";
        window->run("file.pdf");
        press(window->sheetWindow(), "选择位置…");
        QStringList having;
        if (!window->exportCheckWindow()) for (const auto &name : QFontDatabase::families()) if (QRawFont::fromFont(QFont(name)).supportsCharacter(uint(0x0378))) having << name;
        QVERIFY2(window->exportCheckWindow() && window->exportCheckWindow()->isVisible(), qPrintable("有这个字的字体：" + having.join("、") + " " + QString::fromUtf8(core()->query("exportCheck"))));
        QVERIFY(!QFile::exists(target));
        press(window->exportCheckWindow(), "去看看");
        QTRY_VERIFY(!window->exportCheckWindow());
        QVERIFY(!window->sheetWindow()->isVisible());
        QVERIFY2(ask("status")["place"].toString().contains("第 2 段"), qPrintable(ask("status")["place"].toString()));

        // 再导出一次，点“照样导出”真正写出 PDF
        window->run("file.pdf");
        press(window->sheetWindow(), "选择位置…");
        QVERIFY(window->exportCheckWindow() && window->exportCheckWindow()->isVisible());
        press(window->exportCheckWindow(), "照样导出");
        QTRY_VERIFY(!window->exportCheckWindow());
        {
            QFile f(target);
            QVERIFY(f.open(QFile::ReadOnly));
            QVERIFY(f.readAll().startsWith("%PDF"));
        }
    }
};

QTEST_MAIN(WindowTests)
#include "WindowTests.moc"
