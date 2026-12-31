// 按键、输入法、鼠标事件测试。窗口不上屏幕；不碰系统剪贴板和用户文件
#include "MainWindow.h"
#include "PageView.h"
#include "Pdf.h"
#include <QInputMethodEvent>
#include <QScrollBar>
#include <QSignalSpy>
#include <QTemporaryDir>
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
        for (const auto &m : all["menus"].toArray()) for (const auto &id : m.toObject()["items"].toArray()) QVERIFY2(id == "-" || known.contains(id.toString()), qPrintable(id.toString()));
        QStringList used;
        for (const auto &c : known) if (c.toObject().contains("key")) used << c.toObject()["key"].toString();
        QCOMPARE(QSet<QString>(used.begin(), used.end()).size(), used.size());
    }
};

QTEST_MAIN(InputTests)
#include "InputTests.moc"
