// 按键、输入法、鼠标事件测试。窗口不上屏幕；不碰系统剪贴板和用户文件
#include "MainWindow.h"
#include "PageView.h"
#include "Pdf.h"
#include "Ribbon.h"
#include "WordList.h"
#include <QWheelEvent>
#include <QInputMethodEvent>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QScrollBar>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QToolButton>
#include <QtTest>

class InputTests : public QObject {
    Q_OBJECT
    std::unique_ptr<Core> core;
    std::unique_ptr<PageView> view;

    /// 全文。取完把光标放回末尾
    QString text() {
        core->command("edit.selectAll");
        const auto all = core->selectedText();
        core->command("move.documentEnd");
        return all;
    }
    void compose(const QString &preedit, const QString &commit = {}) {
        QInputMethodEvent e(preedit, {{QInputMethodEvent::Cursor, int(preedit.size()), 1, {}}});
        e.setCommitString(commit);
        QApplication::sendEvent(view.get(), &e);
    }
    void tap(Qt::Key key, Qt::KeyboardModifiers m = {}) { QTest::keyClick(view.get(), key, m); }
    void keys(const char *text) { QTest::keyClicks(view.get(), text); }

private slots:
    void initTestCase() { Core::start(); }
    void init() {
        core = Core::blank();
        view = std::make_unique<PageView>();
        view->setAttribute(Qt::WA_DontShowOnScreen);
        view->resize(900, 700);
        view->setCore(core.get());
        view->show();
    }
    void cleanup() { view.reset(); core.reset(); }

    void typing() {
        keys("abc");
        tap(Qt::Key_Left);
        tap(Qt::Key_Backspace);
        QCOMPARE(text(), "ac");
        tap(Qt::Key_Return);
        keys("d");
        QCOMPARE(text(), "ac\nd");
    }

    /// 打字快时，空格还没放开就按下一个键，两次输入都不能丢
    void rollingOverSpace() {
        QTest::keyPress(view.get(), Qt::Key_Space);
        QTest::keyPress(view.get(), Qt::Key_B);
        QTest::keyRelease(view.get(), Qt::Key_Space);
        QTest::keyRelease(view.get(), Qt::Key_B);
        QCOMPARE(text(), " b");
    }

    /// PDF 书签：大标题下面挂标题1，标题1 下面挂标题2（EE-05-14）
    void bookmarks() {
        keys("Big\rOne\rTwo\rThree");
        core->command("move.documentStart");
        for (auto kind : {"para.bigTitle", "para.heading1", "para.heading2", "para.heading1"}) { QVERIFY2(core->command(kind), kind); core->command("move.down"); }
        const auto marks = QJsonDocument::fromJson(core->query("bookmarks")).array();
        QList<int> depths;
        for (const auto &m : marks) depths.append(m.toObject()["depth"].toInt());
        QCOMPARE(depths, (QList<int>{0, 1, 2, 1}));
        const auto pdf = makePdf(*core, "书签");
        QCOMPARE(pdf.count("/Title <FEFF"), 4);
        QVERIFY(pdf.contains("/Type /Outlines"));
        if (const auto out = qEnvironmentVariable("EDU_PDF"); !out.isEmpty()) { QFile f(out); QVERIFY(f.open(QFile::WriteOnly) && f.write(pdf) > 0); }
    }

    /// 目录：按住 ⌘（Windows 是 Ctrl）单击一条，跳到那个标题
    void followContents() {
        keys("One\rbody\rTwo\r");
        core->command("move.documentStart");
        core->command("para.heading1"); core->command("move.down"); core->command("move.down"); core->command("para.heading1");
        core->command("move.documentEnd");
        QVERIFY(core->command("insert.toc"));
        core->query("form.sheet");
        QVERIFY(core->set("form.sheet.底部/插入", ""));
        const auto lines = text().split('\n');
        QCOMPARE(lines.size(), 5);
        QVERIFY2(lines[4].contains("Two"), qPrintable(text()));
        core->command("move.documentEnd"); core->command("move.lineStart"); core->command("move.right");
        view->reveal();
        const auto spot = view->inputMethodQuery(Qt::ImCursorRectangle).toRectF().center().toPoint();
        QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::ControlModifier, spot);
        QCOMPARE(core->state().hasSelection, 0);
        keys("X");
        QVERIFY2(text().split('\n')[2].startsWith("X"), qPrintable(text()));
    }

    /// 插入整页，换主题颜色；母版页、页面背景的窗口都打得开
    void pages() {
        keys("abc");
        for (const char *kind : {"insert.textPage", "insert.tablePage", "insert.drawPage"}) {
            QVERIFY2(core->command(kind), kind);
            core->query("form.sheet");
            QVERIFY(core->set("form.sheet.底部/插入", ""));
            core->command("draw.close");
        }
        QCOMPARE(core->state().pages, 4);
        for (const char *sheet : {"page.background", "page.master", "page.colors"}) {
            QVERIFY2(core->command(sheet), sheet);
            const auto form = QJsonDocument::fromJson(core->query("form.sheet")).object();
            QVERIFY2(form["groups"].toArray().size() > 1, sheet);
            QVERIFY(core->set("form.sheet.底部/完成", ""));
        }
    }

    /// 助记符：打 sqrt 弹出候选，空格换成根号，只换一次，不跳出空位（EE-04-01、03）
    void mnemonics() {
        core->command("mode.math");
        keys("sqrt");
        QVERIFY(view->wordList()->isVisible());
        QCOMPARE(view->wordList()->count(), 2);
        QTest::keyPress(view.get(), Qt::Key_Space);
        QTest::keyRelease(view.get(), Qt::Key_Space);
        QVERIFY(!view->wordList()->isVisible());
        QCOMPARE(core->state().isMath, 1);
        keys("2");
        tap(Qt::Key_Space);
        QCOMPARE(core->state().isMath, 1);
        // 没打全时空格照旧退出，Esc 收起，方向键挑第二个
        keys("sqr");
        QVERIFY(view->wordList()->isVisible());
        tap(Qt::Key_Escape);
        QVERIFY(!view->wordList()->isVisible());
        tap(Qt::Key_Backspace);
        QVERIFY(view->wordList()->isVisible());
        keys("r");
        tap(Qt::Key_Down);
        tap(Qt::Key_Return);
        QVERIFY(!view->wordList()->isVisible());
        QCOMPARE(text().count('\n'), 0);
    }
    /// 公式提示：反斜杠就弹，左右键换同类，鼠标点完光标停在第一个空位，滚轮往下翻；回车、Tab 直接用
    void formulaHints() {
        auto *list = view->wordList();
        core->command("mode.math");
        keys("\\");
        QVERIFY(list->isVisible());
        QCOMPARE(list->count(), 7);
        QVERIFY(list->total() > 7);
        keys("int");
        QCOMPARE(list->familyCount(), 4);
        tap(Qt::Key_Right);
        QVERIFY(list->isVisible());
        QTest::mouseClick(list, Qt::LeftButton, {}, list->familyRect(0).center());
        QVERIFY(!list->isVisible());
        keys("0");
        tap(Qt::Key_Tab);
        keys("1");
        QVERIFY2(core->query("plain").contains("∫₁⁰"), core->query("plain"));
        core->command("move.documentEnd");
        core->command("mode.math");
        keys("\\");
        QWheelEvent down({10, 10}, list->mapToGlobal(QPointF(10, 10)), {}, {0, -120}, Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
        QCoreApplication::sendEvent(list, &down);
        QVERIFY(list->isVisible());
        QTest::mouseClick(list, Qt::LeftButton, {}, list->rowRect(0).center());
        QVERIFY(!list->isVisible());
        keys("\\alp");
        tap(Qt::Key_Tab);
        QVERIFY(!list->isVisible());
        QVERIFY(core->query("plain").contains("α"));
        // 常规里打英文不弹
        core->command("mode.normal");
        keys("point sin int ");
        QVERIFY(!list->isVisible());
    }
    /// 设了延迟，到点才弹；中间删掉就不弹。失去焦点时收起（EE-04-10）
    void mnemonicDelay() {
        const auto old = core->query("words");
        QVERIFY(old.isEmpty());
        core->command("dict.manager");
        QVERIFY(core->set("form.sheet.延迟和选择/等多久弹出", "1"));
        QVERIFY(core->set("form.sheet.底部/确定", ""));
        core->command("mode.math");
        keys("sqrt");
        QVERIFY(!view->wordList()->isVisible());
        QTest::qWait(300);
        QVERIFY(view->wordList()->isVisible());
        for (int i = 0; i < 4; ++i) tap(Qt::Key_Backspace);
        QVERIFY(!view->wordList()->isVisible());
        keys("sq");
        for (int i = 0; i < 2; ++i) tap(Qt::Key_Backspace);
        QTest::qWait(300);
        QVERIFY(!view->wordList()->isVisible());
        core->command("dict.manager");
        QVERIFY(core->set("form.sheet.延迟和选择/等多久弹出", "0"));
        QVERIFY(core->set("form.sheet.底部/确定", ""));
    }
    /// 按住空格连按两次 B 是两次组合键，放开时不再打空格（EE-03-13）
    void spaceCombos() {
        QSignalSpy spy(view.get(), &PageView::spaceKey);
        core->command("mode.math");
        keys("ac");
        QTest::keyPress(view.get(), Qt::Key_Space);
        QTest::qWait(300);
        tap(Qt::Key_B);
        tap(Qt::Key_B);
        QTest::keyRelease(view.get(), Qt::Key_Space);
        QCOMPARE(spy.count(), 2);
        QCOMPARE(core->state().isMath, 1);
        QCOMPARE(text(), "ac");
        tap(Qt::Key_B);
        QCOMPARE(text(), "acb");
    }

    /// 短按空格打空格，长按进数学；数学里短按退出，不留空格
    void spaceBar() {
        tap(Qt::Key_Space);
        QCOMPARE(core->state().isMath, 0);
        QTest::keyPress(view.get(), Qt::Key_Space);
        QTest::qWait(850);
        QTest::keyRelease(view.get(), Qt::Key_Space);
        QCOMPARE(core->state().isMath, 1);
        QCOMPARE(view->inputMethodQuery(Qt::ImEnabled).toBool(), false);
        keys("x");
        tap(Qt::Key_Space);
        QCOMPARE(core->state().isMath, 0);
        QCOMPARE(view->inputMethodQuery(Qt::ImEnabled).toBool(), true);
        QCOMPARE(text(), " x");
    }

    /// 单独按放左 Alt 换常规和数学；和别的键一起按、按得太久、中间点了鼠标都不算
    void altTap() {
        auto press = [&] { QTest::keyPress(view.get(), Qt::Key_Alt); };
        auto release = [&] { QTest::keyRelease(view.get(), Qt::Key_Alt); };
        press(); release();
        QCOMPARE(core->state().isMath, 1);
        press(); release();
        QCOMPARE(core->state().isMath, 0);
        press(); QTest::keyClick(view.get(), Qt::Key_X, Qt::AltModifier); release();
        QCOMPARE(core->state().isMath, 0);
        press(); QTest::mouseClick(view->viewport(), Qt::LeftButton, {}, QPoint(300, 200)); release();
        QCOMPARE(core->state().isMath, 0);
        press(); QTest::qWait(550); release();
        QCOMPARE(core->state().isMath, 0);
        // 正在组字时不换
        compose("ni"); press(); release();
        compose("", "你");
        QCOMPARE(core->state().isMath, 0);
    }

    /// 数学里直接打 x^2+1
    void scripts() {
        view->run("mode.math");
        keys("x^2+1");
        core->command("edit.selectAll");
        QCOMPARE(core->selectedText(), "x²+1");
        core->command("move.documentEnd");
        // 上标是一个整体，往左走三步就到它前面
        for (int i = 0; i < 3; ++i) core->command("move.left");
        QCOMPARE(view->inputMethodQuery(Qt::ImCursorPosition).toInt(), 1);
    }

    /// 公式菜单从旧版的功能区数据生成，快捷键和旧版一样
    void templates() {
        MainWindow window;
        window.setAttribute(Qt::WA_DontShowOnScreen);
        window.show();
        window.trigger("template.分数");
        QCOMPARE(window.view()->core()->state().isMath, 1);
        QStringList used;
        for (const auto a : window.findChildren<QAction *>()) if (!a->shortcut().isEmpty()) used << a->shortcut().toString();
        QCOMPARE(QSet<QString>(used.begin(), used.end()).size(), used.size());
        QVERIFY(used.contains("Alt+U"));
    }

    /// 组字只显示，不进文档；候选窗跟着光标；确认后写入，一次撤销退回整串
    void inputMethod() {
        const auto before = view->inputMethodQuery(Qt::ImCursorRectangle).toRectF();
        QVERIFY(before.height() > 5);
        compose("shu");
        QCOMPARE(core->state().isComposing, 1);
        QCOMPARE(core->state().isModified, 0);
        QVERIFY(view->inputMethodQuery(Qt::ImCursorRectangle).toRectF().x() > before.x() + 5);
        compose({}, "数");
        compose("xue");
        compose({}, "学");
        QCOMPARE(core->state().isComposing, 0);
        QCOMPARE(view->inputMethodQuery(Qt::ImSurroundingText).toString(), "数学");
        QCOMPARE(view->inputMethodQuery(Qt::ImCursorPosition).toInt(), 2);
        QCOMPARE(text(), "数学");
        view->run("edit.undo");
        QCOMPARE(text(), "");
        view->run("edit.redo");
        QCOMPARE(text(), "数学");
    }

    /// 取消组字不留东西
    void cancelComposition() {
        keys("a");
        compose("ni");
        compose("");
        QCOMPARE(core->state().isComposing, 0);
        QCOMPARE(text(), "a");
    }

    void selecting() {
        keys("one two");
        tap(Qt::Key_Left, Qt::ShiftModifier);
        QCOMPARE(core->selectedText(), "o");
        const auto caret = view->inputMethodQuery(Qt::ImCursorRectangle).toRectF().center().toPoint();
        QTest::mouseClick(view->viewport(), Qt::LeftButton, {}, caret);
        QCOMPARE(core->state().hasSelection, 0);
        QTest::mouseDClick(view->viewport(), Qt::LeftButton, {}, caret);
        QCOMPARE(core->selectedText().trimmed(), "two");
        QTest::mouseClick(view->viewport(), Qt::LeftButton, {}, caret);
        QCOMPARE(core->selectedText(), "one two");
    }

    /// 看输出效果时不能改
    void outputIsReadOnly() {
        keys("a");
        view->isOutput = true;
        QSignalSpy refused(view.get(), &PageView::refused);
        keys("b");
        compose({}, "中");
        tap(Qt::Key_Backspace);
        QCOMPARE(text(), "a");
        QVERIFY(refused.count() >= 3);
    }

    /// 打到下一页时跟着光标滚动；缩放后光标下面的位置不动
    void scrolling() {
        for (int i = 0; i < 90; ++i) tap(Qt::Key_Return);
        QVERIFY(core->state().pages > 1);
        QVERIFY(view->currentPage() > 0);
        QVERIFY(view->viewport()->rect().contains(view->inputMethodQuery(Qt::ImCursorRectangle).toRectF().center().toPoint()));
        const auto at = view->inputMethodQuery(Qt::ImCursorRectangle).toRectF().center();
        view->setZoom(2, at);
        QVERIFY(std::abs(view->inputMethodQuery(Qt::ImCursorRectangle).toRectF().center().y() - at.y()) < 2);
        view->showPage(0);
        QCOMPARE(view->currentPage(), 0);
    }

    /// 存成 .wsd 再打开，内容一样；导出的 PDF 不带提示
    void saveAndOpen() {
        compose({}, "题目");
        keys(" 12");
        QString error;
        const auto bytes = core->save(EDU_WSD, &error);
        QVERIFY2(!bytes.isEmpty(), qPrintable(error));
        core->markSaved();
        QCOMPARE(core->state().isModified, 0);
        auto again = Core::open(bytes, &error);
        QVERIFY2(bool(again), qPrintable(error));
        again->command("edit.selectAll");
        QCOMPARE(again->selectedText(), "题目 12");
        QVERIFY(makePdf(*core, "题目").startsWith("%PDF"));
        QVERIFY(!Core::open("不是文档", &error));
        QVERIFY(!error.isEmpty());
    }

    /// 每个菜单项、工具栏按钮都有对应的命令，快捷键不重复
    void commandsAreComplete() {
        QFile f(":/commands.json");
        QVERIFY(f.open(QFile::ReadOnly));
        const auto all = QJsonDocument::fromJson(f.readAll()).object();
        const auto known = all["commands"].toObject();
        for (const auto &m : all["menus"].toArray()) for (const auto &id : m.toObject()["items"].toArray()) QVERIFY2(id == "-" || known.contains(id.toString()) || core->commandState(id.toString().toUtf8()), qPrintable(id.toString()));
        QStringList used;
        for (const auto &c : known) if (c.toObject().contains("key")) used << c.toObject()["key"].toString();
        QCOMPARE(QSet<QString>(used.begin(), used.end()).size(), used.size());
    }

    /// 功能区用到的图标都有
    void iconsAreComplete() {
        QFile f(":/config/ribbon.json");
        QVERIFY(f.open(QFile::ReadOnly));
        for (const auto &t : QJsonDocument::fromJson(f.readAll())["tabs"].toArray()) {
            // 这三页还没做
            if (QStringList{"draw", "parts", "animation"}.contains(t.toObject()["id"].toString())) continue;
            const auto page = QJsonDocument(t.toObject()).toJson();
            auto found = QRegularExpression("\"icon\": \"([^\"]+)\"").globalMatch(page);
            while (found.hasNext()) { const auto name = found.next().captured(1); QVERIFY2(QFile::exists(":/icons/ribbon/" + name + ".svg"), qPrintable(name)); }
        }
    }

    /// 点功能区的按钮：改字、插公式、建表格，按钮的亮灭跟着光标
    void ribbon() {
        MainWindow window;
        window.setAttribute(Qt::WA_DontShowOnScreen);
        window.show();
        auto c = window.view()->core();
        auto tools = window.tools();
        auto button = [&](const QString &title) -> QToolButton * {
            for (auto b : tools->findChildren<QToolButton *>()) if (b->accessibleName() == title && b->isVisible()) return b;
            return nullptr;
        };
        // 打开时停在“常用”页
        QVERIFY(button("从题库选题") && !button("加粗"));
        tools->show("text");
        window.view()->insert("abc");
        window.trigger("edit.selectAll");
        QVERIFY(button("加粗") && !button("加粗")->isChecked());
        button("加粗")->click();
        QVERIFY(button("加粗")->isChecked());
        QVERIFY(c->commandState("text.bold") & EDU_ON);
        emit tools->picked("text.size", "12");
        QCOMPARE(QJsonDocument::fromJson(c->query("look"))["size"].toDouble(), 12);
        window.trigger("move.documentEnd");
        tools->show("formula");
        QVERIFY(!button("加粗"));
        QVERIFY(button("竖式"));
        // 还没做的不显示
        tools->show("insert");
        QVERIFY(button("音频"));
        tools->show("formula");
        QVERIFY(button("分数"));
        button("分数")->click();
        QCOMPARE(c->state().isMath, 1);

        // 还没有内容的页先不显示
        auto tab = [&](const QString &title) { const auto all = window.findChildren<QToolButton *>(); return std::any_of(all.begin(), all.end(), [&](auto b) { return b->text() == title; }); };
        QVERIFY(tab("动画"));
        QVERIFY(tab("部件"));

        window.trigger("mode.normal");
        tools->show("table");
        QVERIFY(!button("合并")->isEnabled());
        QVERIFY(!button("上方插入行")->isEnabled());
        emit tools->picked("table.insert", "2 3");
        QVERIFY(button("上方插入行")->isEnabled());
        QVERIFY(!QJsonDocument::fromJson(c->query("look"))["cell"].toString().isEmpty());
        button("删除表格")->click();
        QVERIFY(!button("上方插入行")->isEnabled());
    }

    /// 点“学生卷”看那一版的输出效果，再点一次回到编辑；看的时候不能改内容
    void editions() {
        MainWindow window;
        window.setAttribute(Qt::WA_DontShowOnScreen);
        window.show();
        window.view()->insert("一");
        QVERIFY(!(window.stateOf("edition.student") & EDU_ON));
        window.trigger("edition.student");
        QVERIFY(window.view()->isOutput);
        QVERIFY(window.stateOf("edition.student") & EDU_ON);
        QVERIFY(!(window.stateOf("text.bold") & EDU_ENABLED));
        window.trigger("edition.student");
        QVERIFY(!window.view()->isOutput);
        QVERIFY(window.stateOf("text.bold") & EDU_ENABLED);
        // 学生卷把答案和解析都隐藏了，只恢复答案还是停在输出效果
        window.trigger("show.answers");
        QVERIFY(window.view()->isOutput);
        window.trigger("show.all");
        QVERIFY(!window.view()->isOutput);
    }

    /// 三种屏幕提示各开各的
    void hints() {
        MainWindow window;
        window.trigger("view.marks");
        QCOMPARE(window.view()->hints, int(EDU_AID | EDU_GUIDES));
        window.trigger("view.aid");
        QCOMPARE(window.view()->hints, int(EDU_GUIDES));
        window.trigger("view.marks");
        QCOMPARE(window.view()->hints, int(EDU_MARKS | EDU_GUIDES));
    }

    /// 阴影取公共部分、挖掉一块：两个半径 2 的圆，圆心隔 2
    void combinedShade() {
        auto area = [](const QString &op) {
            const auto got = Core::script("O = point(0,0)\nP = point(2,0)\nc = circleRadius(O,\"2\")\nd = circleRadius(P,\"2\")\nS = " + op + "(c, d) [fill=0.3]", 60);
            QRectF box;
            static const QRegularExpression number("-?[\\d.]+");
            for (const QJsonValue e : got["figure"]["figure"]["shapes"].toArray()) {
                if (e["kind"] != "path" || e["fill"].toString().isEmpty()) continue;
                QVector<double> v;
                for (auto m = number.globalMatch(e["path"].toString()); m.hasNext();) v << m.next().captured().toDouble();
                QPolygonF p;
                for (int k = 0; k + 1 < v.size(); k += 2) p << QPointF(v[k], v[k + 1]);
                box = p.boundingRect();
            }
            return box.width() / std::max(box.height(), 1.0);
        };
        // 公共部分宽 2、高 2√3；挖掉以后宽 3、高 4；没取成时是整个圆，宽高一样。曲线的控制点会多出去一点
        const double common = area("fillIntersection"), rest = area("fillDifference");
        QVERIFY2(common > 0.5 && common < 0.7, qPrintable(QString::number(common)));
        QVERIFY2(rest > 0.7 && rest < 0.9, qPrintable(QString::number(rest)));
    }

    /// 经 Core::script 和 Core::scriptGuide 走一遍构造脚本转题库图形
    void scriptFigure() {
        const auto guide = Core::scriptGuide();
        QVERIFY(guide.contains("point(") && guide.contains("题目 → 写法") && guide.contains("照着图片重画"));

        const auto ok = Core::script("A = point(0, 0)\nB = point(4, 0)\nC = point(1, 3)\ntriangle(A, B, C)\nH = foot(C, AB)\nCH = segment(C, H) [dash=dashed]\nr = angleMark(C, H, B)");
        QVERIFY2(!ok.contains("errors"), qPrintable(QJsonDocument(ok).toJson(QJsonDocument::Compact)));
        QCOMPARE(ok["figure"].toObject()["papersmith"].toString(), "figure");
        QVERIFY(ok["width"].toDouble() >= 25 && ok["width"].toDouble() <= 70);
        QVERIFY(!ok["figure"].toObject()["figure"].toObject()["links"].toArray().isEmpty());

        const auto bad = Core::script("A = noSuch(1, 2)");
        QVERIFY(!bad["errors"].toArray().isEmpty());
    }
};

QTEST_MAIN(InputTests)
#include "InputTests.moc"
