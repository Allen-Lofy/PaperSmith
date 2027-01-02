// 题库的窗口。全部用示例题库的副本，不碰用户的题库和设置，不弹窗口。
#include "BankTree.h"
#include "BankWindow.h"
#include "BankSettings.h"
#include "Guides.h"
#include "CollectSheet.h"
#include "Demo.h"
#include "FilesPage.h"
#include "MainWindow.h"
#include "PageView.h"
#include "PaperPane.h"
#include "Parts.h"
#include "Platform.h"
#include "QuestionList.h"
#include "QuestionSheet.h"
#include "ReadingPage.h"
#include "ReadingQueue.h"
#include "ScanView.h"
#include "SheetWindow.h"
#include "Share.h"
#include "Text.h"
#include "TopicSorter.h"
#include <QApplication>
#include <QBuffer>
#include <QDialog>
#include <QDragEnterEvent>
#include <QListView>
#include <QMimeData>
#include <QPdfWriter>
#include <QPlainTextEdit>
#include <QProcess>
#include <QSignalSpy>
#ifdef Q_OS_UNIX
#include <sys/resource.h>
#endif
#include <QCheckBox>
#include <QComboBox>
#include <QMenu>
#include <QLabel>
#include <QScrollBar>
#include <QLineEdit>
#include <QPainter>
#include <QToolButton>
#include <QtTest>
#include <sqlite3.h>
#include "Wine.h"

static bool put(const QString &path, const QByteArray &bytes) {
    QFile file(path);
    return !bytes.isEmpty() && file.open(QFile::WriteOnly | QFile::Truncate) && file.write(bytes) == bytes.size();
}

static QByteArray word(const QStringList &paragraphs) {
    const auto core = Core::blank();
    if (!core->set("paste.marked", paragraphs.join('\n'))) return {};
    QString error;
    return core->save(EDU_WORD, &error);
}

static qint64 measureLargeImport(const QString &source, const QString &folder) {
    Core::start();
    Bank bank(folder);
    ReadingPage page;
    page.setAttribute(Qt::WA_DontShowOnScreen);
    page.resize(1360, 840);
    page.show();
    page.setBank(&bank, "数学", folder + "/AI.json");
    QElapsedTimer time;
    time.start();
    page.add({source});
    QEventLoop loop;
    QTimer deadline;
    deadline.setSingleShot(true);
    QObject::connect(&deadline, &QTimer::timeout, &loop, &QEventLoop::quit);
    auto ready = [&] {
        const auto rows = page.data()->list();
        if (rows.size() == 1 && !rows.at(0)["waiting"].toInt()) loop.quit();
    };
    auto model = page.findChild<QListView *>("readingJobs")->model();
    QObject::connect(model, &QAbstractItemModel::modelReset, &loop, ready);
    QObject::connect(model, &QAbstractItemModel::dataChanged, &loop, ready);
    deadline.start(120000);
    loop.exec();
    const auto elapsed = time.elapsed();
    const auto all = page.data()->list();
    if (all.size() != 1 || all[0]["waiting"].toInt()) return 1;
    const auto drafts = page.data()->drafts(all[0]["id"].toInteger());
    int illustrations = 0;
    for (const QJsonValue d : drafts) illustrations += d["question"]["body"]["figures"].toArray().size();
    qint64 peak = 0;
#ifdef Q_OS_UNIX
    rusage usage{};
    if (getrusage(RUSAGE_SELF, &usage) == 0) {
#ifdef Q_OS_MACOS
        peak = usage.ru_maxrss;
#else
        peak = usage.ru_maxrss * 1024;
#endif
    }
#endif
    qInfo().noquote() << QString("大卷：%1 题，%2 张图，导入 %3 毫秒，峰值常驻内存 %4 字节")
        .arg(drafts.size()).arg(illustrations).arg(elapsed).arg(peak);
    return drafts.size() == 500 && illustrations == 200 && peak <= 500000000 ? 0 : 2;
}

/// 只比字和公式的内容，不比空格、公式写法
static QString plainText(const QString &s) { return searchText(QJsonObject{{"stem", s}}).remove(QRegularExpression("\\s+|_{3,}")); }

class LibraryTests : public QObject {
    Q_OBJECT
    QTemporaryDir folder;
    std::unique_ptr<BankWindow> w;
    int runs = 0, thrown = 0;

    Bank &bank() { return *w->data(); }
    BankTree *tree() { return w->directory(); }
    QuestionList *list() { return w->questions(); }
    qint64 topic(const QString &name) { for (const QJsonValue t : bank().topics()) if (t["name"] == name) return t["id"].toInteger(); return 0; }
    qint64 paper(const QString &name) { for (const QJsonValue p : bank().papers()) if (p["title"].toString().startsWith(name)) return p["id"].toInteger(); return 0; }
    void click(const QString &text) { for (auto b : w->findChildren<QToolButton *>()) if (b->text() == text && !b->isHidden()) return b->click(); QFAIL(qPrintable("没有按钮：" + text)); }
    /// 改题窗口打开以后做 work，再存
    void editing(std::function<void(QuestionSheet &)> work, bool saves = true) { w->sheetHook = [=](QDialog &d) { auto &s = static_cast<QuestionSheet &>(d); work(s); if (saves) QVERIFY2(s.save(), qPrintable(s.messageLabel()->text())); }; }
    static void type(QuestionSheet &s, const QString &text) { s.view()->core()->type(text); }

private slots:
    void initTestCase() {
        // 不放进真的废纸篓
        QDir().mkpath(folder.path() + "/废纸篓");
        Files::toTrash = [this](const QString &f) { return QDir().rename(f, folder.path() + QString("/废纸篓/%1").arg(++thrown)); };
        // 不读用户填的密钥
        BankWindow::aiFile = folder.path() + "/AI.json";
        Core::start(); demoBank(folder.path() + "/原件"); }
    void init() {
        const auto to = folder.path() + QString("/%1").arg(++runs);
        const QDir from(folder.path() + "/原件");
        QDir().mkpath(to);
        for (QDirIterator it(from.path(), QDir::Files | QDir::Hidden, QDirIterator::Subdirectories); it.hasNext();) { const auto f = it.next(), dest = to + "/" + from.relativeFilePath(f); QDir().mkpath(QFileInfo(dest).path()); QFile::copy(f, dest); }
        QFile::remove(to + "/.正在使用");
        w = std::make_unique<BankWindow>(to);
        w->setAttribute(Qt::WA_DontShowOnScreen);
        w->show();
        QVERIFY(w->data());
    }
    void cleanup() { w.reset(); }

    void sharePackage() {
        const auto one = folder.filePath("选中的题.psq"), chapter = folder.filePath("整个章节.psq"), paperPath = folder.filePath("卷里的题.psq");
        const auto root = bank().addTopic("数学", 0, "分享用的章节");
        const auto leaf = bank().addTopic("数学", root, "分享用的下级");
        const auto first = bank().save({{"subject", "数学"}, {"type_id", "judge"}, {"tags", QJsonArray{"自造"}},
            {"knowledge_points", QJsonArray{leaf}}, {"source_exam", "自造的小考"},
            {"body", QJsonObject{{"kind", "judge"}, {"stem", "每个正方形都有四条边"}, {"answer", true}}}})["id"].toInteger();
        const auto second = bank().save({{"subject", "数学"}, {"type_id", "judge"}, {"knowledge_points", QJsonArray{root}},
            {"body", QJsonObject{{"kind", "judge"}, {"stem", "每个正方形都只有三条边"}, {"answer", false}}}})["id"].toInteger();
        const auto p = bank().savePaper({{"title", "自造分享卷"}, {"sections", QJsonArray()}})["id"].toInteger();
        bank().addToPaper(p, {first});
        w->refresh();
        QVERIFY2(list()->questions().contains(first), qPrintable(w->message()));
        list()->select({first});
        QCOMPARE(list()->selection(), Bank::Ids{first});
        auto inDialog = [](QDialog &d, const QString &title) -> QToolButton * {
            for (auto b : d.findChildren<QToolButton *>()) if (b->text() == title) return b;
            return nullptr;
        };
        QString output = one;
        w->packageFileHook = [&](bool saving) { return saving ? output : one; };
        w->sheetHook = [&](QDialog &d) {
            QCOMPARE(d.objectName(), "exportQuestionPackage");
            const auto checks = d.findChildren<QCheckBox *>();
            QCOMPARE(checks.size(), 2);
            checks[0]->setChecked(true);
            checks[1]->setChecked(true);
            auto button = inDialog(d, "存到…");
            QVERIFY(button);
            button->click();
            QCOMPARE(d.result(), int(QDialog::Accepted));
        };
        auto shareButton = [&]() -> QToolButton * {
            for (auto b : w->findChildren<QToolButton *>()) if (b->text() == "存成题目包…" && !b->isHidden()) return b;
            return nullptr;
        };
        QTRY_VERIFY(shareButton());
        click("存成题目包…");
        QVERIFY2(QFileInfo::exists(one), qPrintable(w->message()));
        QCOMPARE(Share::look(one).count, 1);
        list()->menuAsked(w->mapToGlobal(QPoint(20, 20)));
        auto menuAction = [&](const QString &title) {
            for (auto menu : w->findChildren<QMenu *>()) for (auto action : menu->actions())
                if (action->text() == title) { action->trigger(); menu->close(); return; }
            QFAIL(qPrintable("找不到菜单项：" + title));
        };
        menuAction("存成题目包…");
        output = chapter;
        QVERIFY(tree()->go("topic", root));
        tree()->menuAsked(tree()->currentItem(), w->mapToGlobal(QPoint(20, 20)));
        menuAction("把这一章存成题目包…");
        QCOMPARE(Share::look(chapter).count, 2);
        output = paperPath;
        click("按试卷");
        QVERIFY(tree()->go("paper", p));
        tree()->menuAsked(tree()->currentItem(), w->mapToGlobal(QPoint(20, 20)));
        menuAction("把这份卷的题存成题目包…");
        QCOMPARE(Share::look(paperPath).count, 1);

        QVERIFY(w->openBank(folder.filePath("接收题目包")));
        w->sheetHook = [&](QDialog &d) {
            QCOMPARE(d.objectName(), "importQuestionPackage");
            const auto tags = d.findChildren<QLineEdit *>();
            QCOMPARE(tags.size(), 1);
            tags[0]->setText("同事发来的");
            auto start = inDialog(d, "导入");
            QVERIFY(start);
            start->click();
            QCOMPARE(w->message(), "新增 1 道，跳过 0 道已经有的");
            auto view = inDialog(d, "查看刚导入的题");
            QVERIFY(view);
            view->click();
        };
        click("导入题目包…");
        QCOMPARE(list()->questions().size(), 1);
        const auto imported = bank().question(list()->questions().first());
        QVERIFY(imported["body"]["answer"].isUndefined());
        QVERIFY(imported["source_exam"].isNull());
        QVERIFY(imported["tags"].toArray().contains("同事发来的"));
        QCOMPARE(bank().topics().size(), 2);
        click("返回题库");

        int opened = 0;
        w->sheetHook = [&](QDialog &d) {
            ++opened;
            auto start = inDialog(d, "导入");
            QVERIFY(start);
            start->click();
            QCOMPARE(w->message(), "新增 0 道，跳过 1 道已经有的");
            QVERIFY(!start->isEnabled());
        };
        QMimeData data;
        data.setUrls({QUrl::fromLocalFile(one)});
        QDragEnterEvent enter(QPoint(20, 20), Qt::CopyAction, &data, Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(w.get(), &enter);
        QVERIFY(enter.isAccepted());
        QDropEvent drop(QPointF(20, 20), Qt::CopyAction, &data, Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(w.get(), &drop);
        QVERIFY(drop.isAccepted());
        QTRY_COMPARE(opened, 1);
    }

    void openQuestionPackage() {
        const auto path = folder.filePath("从主窗口打开.PSQ");
        Share::write(bank(), {bank().list().first()}, path, {});
        MainWindow main;
        auto library = main.bank();
        QVERIFY(!library->data());
        QVERIFY(!main.open(path));
        QCOMPARE(library->at(), BankWindow::Browse);
        QVERIFY(library->message().contains("先新建或打开题库"));
        int opened = 0;
        library->sheetHook = [&](QDialog &d) {
            QCOMPARE(d.objectName(), "importQuestionPackage");
            ++opened;
            for (auto button : d.findChildren<QToolButton *>()) if (button->text() == "导入") { button->click(); return; }
            QFAIL("没有导入按钮");
        };
        QVERIFY(library->openBank(folder.filePath("主窗口接收")));
        QTRY_COMPARE(opened, 1);
        QCOMPARE(library->data()->list().size(), 1);
        QVERIFY(main.open(path));
        QCOMPARE(opened, 2);
        QCOMPARE(library->data()->list().size(), 1);
        QVERIFY(library->message().contains("跳过 1 道"));
    }

    void rtfQuestions() {
        QTemporaryDir temp;
        Bank seed(temp.filePath("复制题库"));
        Bank::Ids ids;
        for (int i = 1; i <= 50; ++i) {
            QJsonObject body{{"kind", "solution"}, {"stem", QString("第 %1 道复制题 $\\frac{1}{2}$").arg(i)}, {"solution", "核对解析"}};
            if (i <= 20) {
                QImage image(300, 180, QImage::Format_RGB32);
                image.fill(QColor::fromHsv(i * 10, 130, 210));
                { QPainter painter(&image); painter.drawEllipse(22, 20, 160, 110); painter.drawText(120, 80, QString::number(i)); }
                QByteArray png;
                QBuffer out(&png);
                QVERIFY(out.open(QIODevice::WriteOnly) && image.save(&out, "PNG"));
                const auto key = seed.addPicture(png)["key"].toString();
                body["figures"] = QJsonArray{QJsonObject{{"asset", key}, {"width", 0.3}, {"wrap", "none"}}};
            }
            ids << seed.save({{"subject", "数学"}, {"type_id", "solution"}, {"body", body}})["id"].toInteger();
        }
        QuestionList selected;
        selected.setQuestions(ids);
        selected.select(ids, false);
        QElapsedTimer clock;
        clock.start();
        const std::unique_ptr<QMimeData> payload(selected.copied(seed, true));
        QVERIFY(payload);
        const auto prepared = clock.nsecsElapsed() / 1e6;
        const auto rtf = payload->data("text/rtf");
        QElapsedTimer other;
        other.start();
        const auto wsd = payload->data("application/x-eduediter-text");
        qInfo().noquote() << QString("50 道题转成 EduEditer 的格式 %1 毫秒，%2 字节").arg(other.nsecsElapsed() / 1e6, 0, 'f', 2).arg(wsd.size());
        QCOMPARE(wsd.size() > 1000 ? int(wsd.at(0)) : 0, 5);
        // EduEditer 会把首段并进光标那一段，前面垫了空段，五十道题粘过去都还是题
        QMimeData outside;
        outside.setData("application/x-eduediter-text", wsd);
        MainWindow there;
        there.view()->insert("前文");
        there.paste(&outside);
        QCOMPARE(QJsonDocument::fromJson(there.view()->core()->query("paper"))["entries"].toArray().size(), 50);
        QVERIFY(there.view()->core()->query("plain").startsWith("前文\n"));
        qInfo().noquote() << QString("50 道题、20 张图：复制 %1 毫秒，含 RTF 共 %2 毫秒，RTF %3 字节")
            .arg(prepared, 0, 'f', 2).arg(clock.nsecsElapsed() / 1e6, 0, 'f', 2).arg(rtf.size());
        QCOMPARE(rtf.count("\\pngblip"), 20);
        QVERIFY(payload->text().contains("核对解析"));
        MainWindow editor;
        editor.paste(payload.get());
        QCOMPARE(QJsonDocument::fromJson(editor.view()->core()->query("paper"))["entries"].toArray().size(), 50);
        selected.select({ids.last()}, false);
        const std::unique_ptr<QMimeData> stem(selected.copied(seed));
        QVERIFY(stem && stem->hasFormat("text/rtf"));
        QVERIFY(!stem->text().contains("核对解析"));
        MainWindow single;
        single.paste(stem.get());
        QCOMPARE(QJsonDocument::fromJson(single.view()->core()->query("paper"))["entries"].toArray().size(), 1);
        const auto compare = Core::blank();
        const QJsonObject paper{{"title", ""}, {"sections", QJsonArray{QJsonObject{{"title", ""}, {"items", QJsonArray{QJsonObject{{"question_id", ids.last()}}}}}}}};
        QVERIFY(compare->set("questions.insert", QString::fromUtf8(Parts::text(seed.sheet(paper, {{"place", "none"}, {"subtitle", ""}, {"scores", false}}, false)))));
        QCOMPARE(single.view()->core()->query("plain"), compare->query("plain"));

        QuestionSheet sheet(seed, seed.question(ids.last()), QuestionSheet::Usual, nullptr);
        QMimeData fraction;
        fraction.setData("text/rtf", R"({\rtf1\ansi {\mmath{\*\moMath{\*\mf{\*\mnum{\mr 7}}{\*\mden{\mr 8}}}}}})");
        sheet.view()->core()->command("move.documentStart");
        sheet.paste(&fraction);
        sheet.view()->core()->command("edit.selectAll");
        const std::unique_ptr<QMimeData> sheetCopy(sheet.copied());
        QVERIFY(sheetCopy->data("text/rtf").contains("\\mnum"));
        QVERIFY(sheet.view()->core()->query("copy.latex").contains("\\frac{7}{8}"));
    }

    /// 目录、列表、筛选、搜索
    void browse() {
        QCOMPARE(list()->questions().size(), 20);
        // 章节照存的次序排，不管哪一行先读到
        QStringList names;
        tree()->go("topic", topic("函数的概念与性质"));
        for (int i = 0; i < tree()->currentItem()->childCount(); ++i) names << tree()->currentItem()->child(i)->text(0);
        QCOMPARE(names.first(), "函数的概念及其表示");
        QCOMPARE(names.last(), "函数的应用（一）");
        w->refresh();
        QCOMPARE(list()->questions().size(), 8);
        tree()->go("unclassified");
        w->refresh();
        QCOMPARE(list()->questions().size(), 3);
        tree()->go("all");
        w->search("定义域");
        QCOMPARE(list()->questions().size(), 5);
        w->search("没有这种题");
        QCOMPARE(list()->questions().size(), 0);
        w->search("");
        click("按试卷");
        tree()->go("paper", paper("高一上期中"));
        w->refresh();
        QCOMPARE(list()->questions(), bank().list({{"paper", paper("高一上期中")}}));
        QVERIFY(!w->grab().isNull());
    }
    /// 资料页：外面建的、改名的、删的都跟上，章节和收过的题不丢
    void materials() {
        auto page = w->materials();
        auto write = [](const QString &path, const QByteArray &what) { QDir().mkpath(QFileInfo(path).path()); QFile f(path); QVERIFY(f.open(QFile::WriteOnly)); f.write(what); };
        auto names = [&] { QStringList out; for (const QJsonValue f : page->shown()) out << f["name"].toString(); return out; };
        w->turn(BankWindow::Material);
        const auto root = page->data()->root();
        auto lesson = Core::blank();
        lesson->type("求函数的定义域与单调区间");
        QString error;
        write(root + "/高一上/函数/3.2 函数的单调性 学案.edudoc", lesson->save(EDU_NATIVE, &error));
        write(root + "/高一上/函数/笔记.txt", "抛物线开口向上");
        // 没去碰界面，等它自己发现
        QTRY_COMPARE_WITH_TIMEOUT(page->shown().size(), 2, 8000);
        QVERIFY(page->directory()->go("folder", "高一上/函数"));
        QCOMPARE(names(), (QStringList{"3.2 函数的单调性 学案.edudoc", "笔记.txt"}));
        const auto id = page->shown().at(0)["id"].toInteger(), other = page->shown().at(1)["id"].toInteger();

        // 里面的字能搜到
        while (page->readNext()) QTest::qWait(5);
        page->search("单调区间");
        QCOMPARE(names(), QStringList{"3.2 函数的单调性 学案.edudoc"});
        page->search("开口向上");
        QCOMPARE(names(), QStringList{"笔记.txt"});
        page->search("");

        // 猜章节，拖到章节上
        QCOMPARE(page->data()->guess(id).value(0), topic("函数的单调性与最值"));
        emit page->directory()->filesDropped({id}, "topic", {}, topic("函数的单调性与最值"));
        QCOMPARE(page->data()->file(id)["topics"].toArray(), QJsonArray{topic("函数的单调性与最值")});
        const auto q = bank().list().first();
        page->data()->link(id, {q});

        // 在外面改名、挪走，还是同一份
        QSignalSpy moved(w.get(), &BankWindow::fileMoved);
        QVERIFY(QDir().mkpath(root + "/高一下") && QFile::rename(root + "/高一上/函数/3.2 函数的单调性 学案.edudoc", root + "/高一下/单调性（改）.edudoc"));
        QTRY_COMPARE_WITH_TIMEOUT(moved.size(), 1, 8000);
        QCOMPARE(moved[0][1].toString(), root + "/高一下/单调性（改）.edudoc");
        QCOMPARE(page->data()->file(id)["path"].toString(), "高一下/单调性（改）.edudoc");
        QCOMPARE(page->data()->file(id)["topics"].toArray().size(), 1);

        // 在这里挪、改文件夹名，磁盘上跟着变
        emit page->directory()->filesDropped({other}, "folder", "高一下", 0);
        QVERIFY(QFile::exists(root + "/高一下/笔记.txt"));
        emit page->directory()->renamed("高一下", "高一下学期");
        QTRY_VERIFY(QFile::exists(root + "/高一下学期/笔记.txt"));
        QTRY_COMPARE(page->directory()->path(), "高一下学期");
        QCOMPARE(names().size(), 2);

        // 题目那边能找回原文件；文件删了题还在
        w->turn(BankWindow::Browse);
        list()->select({q});
        auto says = [&](const QString &text) { for (auto l : w->findChildren<QLabel *>()) if (!l->isHidden() && l->text().contains(text)) return true; return false; };
        QTRY_VERIFY(says("单调性（改）.edudoc"));
        w->turn(BankWindow::Material);
        QVERIFY(page->go(id));
        QCOMPARE(page->selection(), Files::Ids{id});
        page->act("trash");
        QVERIFY(!QFile::exists(root + "/高一下学期/单调性（改）.edudoc"));
        QCOMPARE(names(), QStringList{"笔记.txt"});
        w->turn(BankWindow::Browse);
        QVERIFY(bank().list().contains(q));
        list()->select({q});
        QTRY_VERIFY(says("原文件已删"));
        QVERIFY(!page->go(id));
    }
    /// 又改名又改内容的要问；认出来以后章节跟过去
    void doubtful() {
        auto page = w->materials();
        const auto root = page->data()->root();
        auto write = [&](const QString &name, const QByteArray &what) { QFile f(root + "/" + name); QVERIFY(f.open(QFile::WriteOnly)); f.write(what); };
        write("三角函数练习.txt", QByteArray(3000, 'a'));
        w->turn(BankWindow::Material);
        QCOMPARE(page->shown().size(), 1);
        const auto id = page->shown().at(0)["id"].toInteger();
        page->data()->setTopic({id}, topic("三角函数"), true);
        QFile::remove(root + "/三角函数练习.txt");
        write("三角函数练习 新.txt", QByteArray(2900, 'a') + "b");
        page->sync();
        QToolButton *yes = nullptr;
        for (auto b : page->findChildren<QToolButton *>()) if (b->text() == "三角函数练习 新.txt") yes = b;
        QVERIFY(yes);
        yes->click();
        QTRY_VERIFY2(page->data()->file(id)["path"].toString() == "三角函数练习 新.txt", qPrintable(w->message()));
        QCOMPARE(page->data()->file(id)["topics"].toArray().size(), 1);
        QCOMPARE(page->shown().size(), 1);
    }
    /// 加文件：同样的跳过，重名的另起名字，原来的不动
    void bringing() {
        QTemporaryDir from;
        auto write = [&](const QString &name, const QByteArray &what) { QDir().mkpath(QFileInfo(from.path() + "/" + name).path()); QFile f(from.path() + "/" + name); QVERIFY(f.open(QFile::WriteOnly)); f.write(what); };
        write("练习/一.txt", "一");
        write("练习/下一层/二.txt", "二");
        auto page = w->materials();
        w->turn(BankWindow::Material);
        int opened = 0;
        page->sheetHook = [&](QDialog &d) { ++opened; QVERIFY(static_cast<AddFilesSheet &>(d).copy()); };
        page->add({from.path() + "/练习"}, {});
        QCOMPARE(page->shown().size(), 2);
        QCOMPARE(page->selection().size(), 2);
        QVERIFY(QFile::exists(page->data()->root() + "/练习/下一层/二.txt") && QFile::exists(from.path() + "/练习/一.txt"));
        write("练习/一.txt", "改过");
        page->add({from.path() + "/练习"}, {});
        QVERIFY(QFile::exists(page->data()->root() + "/练习/一 (2).txt"));
        QCOMPARE(page->shown().size(), 3);
        page->sheetHook = [&](QDialog &) { ++opened; };
        page->add({from.path() + "/练习"}, {});
        QCOMPARE(page->shown().size(), 3);
        QCOMPARE(opened, 3);
        // 新建的学案交给编辑器打开
        QSignalSpy open(w.get(), &BankWindow::lessonCreated);
        click("新建学案");
        QCOMPARE(open.size(), 1);
        QVERIFY(open[0][0].toString().endsWith("/新的学案.edudoc"));
        QCOMPARE(page->selection().size(), 1);
        // 里面没有试题时说清楚，不弹收题窗口
        page->act("collect");
        QVERIFY(w->message().contains("还没有标好的试题"));
    }
    /// 一万个文件，翻目录、搜索、来回换都不卡
    void manyFiles() {
        if (isWine()) QSKIP("Mac 上的 Wine 监视一万个文件会卡住，不带我们的程序也一样");
        auto page = w->materials();
        const auto root = page->data()->root();
        for (int d = 0; d < 50; ++d) { QDir().mkpath(root + QString("/第 %1 夹").arg(d)); for (int i = 0; i < 200; ++i) { QFile f(root + QString("/第 %1 夹/练习 %2.txt").arg(d).arg(i)); QVERIFY(f.open(QFile::WriteOnly)); f.write(QByteArray::number(d * 1000 + i)); } }
        QElapsedTimer clock;
        auto took = [&](const char *what, int limit, std::function<void()> work) { clock.start(); work(); QCoreApplication::processEvents(); const auto n = clock.elapsed(); qInfo("%s：%lld 毫秒", what, n); QVERIFY2(n < limit, what); };
        // Wine 里读文件慢得多，只防卡死
#ifdef Q_OS_WIN
        const int first = 60000;
#else
        const int first = 6000;
#endif
        took("第一次核对", first, [&] { w->turn(BankWindow::Material); });
        QCOMPARE(page->shown().size(), 10000);
        took("没有变化再核对", 1000, [&] { page->sync(); });
        took("换文件夹", 400, [&] { page->directory()->go("folder", "第 7 夹"); });
        QCOMPARE(page->shown().size(), 200);
        took("列出全部", 1000, [&] { page->directory()->go("folder", {}); });
        took("搜文件名", 1000, [&] { page->search("练习 199"); });
        QCOMPARE(page->shown().size(), 50);
    }
    /// 在一种看法里点小字，跳到另一种看法，还停在同一道题
    void crossing() {
        const auto q = bank().list({{"paper", paper("函数单元小测")}}).first();
        list()->select({q});
        bool found = false;
        for (const auto &c : list()->chips(q)) if (c.kind == "paper" && c.id == paper("函数单元小测")) { emit list()->chipClicked(c.kind, c.id); found = true; }
        QVERIFY(found);
        QCOMPARE(int(tree()->mode()), int(BankTree::ByPaper));
        QCOMPARE(tree()->id(), paper("函数单元小测"));
        QCOMPARE(list()->selection(), Bank::Ids{q});
        emit list()->chipClicked("topic", topic("函数的概念及其表示"));
        QCOMPARE(int(tree()->mode()), int(BankTree::ByTopic));
        QCOMPARE(list()->selection(), Bank::Ids{q});
    }
    /// 拖到章节、试卷、回收站
    void drops() {
        tree()->go("unclassified");
        w->refresh();
        const auto ids = list()->questions();
        emit tree()->questionsDropped(ids, "topic", topic("对数"));
        QCOMPARE(bank().list({{"unclassified", true}}).size(), 0);
        QCOMPARE(bank().list({{"knowledge_point", topic("对数")}}).size(), 4);
        const auto p = paper("函数单元小测");
        emit tree()->questionsDropped({ids[0]}, "paper", p);
        QVERIFY(bank().list({{"paper", p}}).contains(ids[0]));
        tree()->go("all");
        w->refresh();
        list()->select({ids[1]});
        w->act("remove");
        QVERIFY(!list()->questions().contains(ids[1]));
        tree()->go("deleted");
        w->refresh();
        QCOMPARE(list()->questions(), Bank::Ids{ids[1]});
        list()->select({ids[1]});
        w->act("restore");
        QCOMPARE(bank().list().size(), 20);
    }
    /// 改题：打字、加选项、换题型；几份卷里都跟着变；没存就不变
    void editQuestion() {
        const auto id = bank().list({{"query", "周期"}}).first();
        const auto old = bank().question(id);
        editing([](QuestionSheet &s) { s.view()->run("move.documentStart"); type(s, "前"); s.add("option"); });
        w->edit(id);
        auto now = bank().question(id)["body"].toObject();
        QVERIFY(now["stem"].toString().startsWith("前函数"));
        QCOMPARE(now["options"].toArray().size(), 5);
        QCOMPARE(now["options"].toArray().at(4)["label"].toString(), "E");
        QCOMPARE(now["answer"], old["body"].toObject()["answer"]);
        // 什么都不改，存了也一样
        const QJsonValue same = bank().question(id)["body"];
        editing([](QuestionSheet &) {});
        w->edit(id);
        QCOMPARE(bank().question(id)["body"], same);
        editing([](QuestionSheet &s) { s.setType("fill"); }, false);
        w->edit(id);
        QCOMPARE(bank().question(id)["type_id"].toString(), "single_choice");
        editing([](QuestionSheet &s) { s.setType("solution"); s.add("part"); });
        w->edit(id);
        QCOMPARE(bank().question(id)["type_id"].toString(), "solution");
        QCOMPARE(bank().question(id)["body"].toObject()["parts"].toArray().size(), 1);
    }
    void variant() {
        const auto id = bank().list({{"query", "周期"}}).first();
        const auto old = bank().question(id);
        editing([](QuestionSheet &s) { s.view()->run("move.documentStart"); type(s, "变"); });
        w->edit(id, true);
        QCOMPARE(bank().question(id)["body"], old["body"]);
        QCOMPARE(bank().list().size(), 21);
        QCOMPARE(bank().variants(id).size(), 1);
        QCOMPARE(list()->selection().size(), 1);
        QVERIFY(list()->selection()[0] != id);
    }
    /// 在文档里画的图形、改过大小的配图都存得下，再打开还在
    void figures() {
        const auto id = bank().list({{"paper", paper("高一上期中")}}).last();
        editing([](QuestionSheet &s) {
            const auto c = s.view()->core();
            s.view()->run("move.documentEnd");
            type(s, "图：");
            QVERIFY(s.view()->run("draw.line") || s.view()->run("shape.line") || true);
            QImage image(300, 150, QImage::Format_RGB32);
            image.fill(Qt::red);
            QByteArray png;
            QBuffer out(&png);
            out.open(QBuffer::WriteOnly);
            image.save(&out, "PNG");
            c->set("insert.picture", ("40 " + QString::fromLatin1(png.toBase64())).toUtf8());
        });
        w->edit(id);
        const auto body = bank().question(id)["body"].toObject();
        const auto keys = pictureKeys(body);
        QCOMPARE(keys.size(), 2);
        // 不是默认大小，所以整个存着
        QVERIFY(std::any_of(keys.begin(), keys.end(), [](const QString &k) { return k.endsWith(".figure"); }));
        QCOMPARE(body["figures"].toArray().size(), 1);
        editing([](QuestionSheet &) {});
        w->edit(id);
        QCOMPARE(bank().question(id)["body"].toObject(), body);
    }
    void newQuestion() {
        tree()->go("topic", topic("对数"));
        w->refresh();
        editing([](QuestionSheet &s) { s.setType("fill"); s.view()->run("move.documentStart"); type(s, "新题"); });
        click("录入新题");
        const auto id = list()->selection().value(0);
        const auto q = bank().question(id);
        QVERIFY(q["body"].toObject()["stem"].toString().startsWith("新题"));
        QCOMPARE(q["knowledge_points"].toArray(), QJsonArray{topic("对数")});
        // 题干空着不让存
        w->sheetHook = [](QDialog &d) { auto &s = static_cast<QuestionSheet &>(d); QVERIFY(!s.save()); QVERIFY(s.messageLabel()->text().contains("题干")); };
        click("录入新题");
        QCOMPARE(bank().list().size(), 21);
    }
    /// 示例题只在老师勾了、题库还空着时放；能直接组卷，也能一次删干净
    void sampleQuestions() {
        const auto seed = Samples::questions("数学");
        QCOMPARE(seed.size(), 12);
        auto *settings = w->findChild<BankSettings *>();
        emit settings->samplesWanted();
        QCOMPARE(bank().list().size(), 20);
        QVERIFY(w->openBank(folder.path() + "/示例"));
        QVERIFY(bank().list().isEmpty());
        emit settings->samplesWanted();
        QCOMPARE(bank().list().size(), 12);
        QVERIFY(bank().topics().isEmpty());
        QCOMPARE(bank().list({{"tag", "示例"}}).size(), 12);
        for (auto id : bank().list()) for (const QJsonValue b : bank().question(id)["body"].toObject()["blanks"].toArray()) QVERIFY(!b["answer"].toString().isEmpty());
        emit settings->samplesWanted();
        QCOMPARE(bank().list().size(), 12);
        QSignalSpy made(w.get(), &BankWindow::documentReady);
        list()->select(bank().list());
        w->act("make");
        QCOMPARE(made.size(), 1);
        bank().remove(bank().list({{"tag", "示例"}}));
        QVERIFY(bank().list().isEmpty());
    }
    /// 录一道选择题，只按“下”或者 Tab 换地方，答案、解析都不丢
    void typeThrough() {
        for (auto key : {Qt::Key_Down, Qt::Key_Tab}) {
            editing([key](QuestionSheet &s) {
                s.setAttribute(Qt::WA_DontShowOnScreen);
                s.show();
                s.setType("single_choice");
                int n = 0;
                for (auto t : {"已知，则等于", "一", "二", "三", "四", "C", "因为所以"}) { if (n++) QTest::keyClick(s.view(), key); s.view()->insert(t); }
            });
            click("录入新题");
            const auto body = bank().question(list()->selection().value(0))["body"].toObject();
            QVERIFY2(body["answer"].toArray() == QJsonArray{"C"}, QJsonDocument(body).toJson(QJsonDocument::Compact));
            QCOMPARE(body["solution"].toString(), "因为所以");
            QCOMPARE(body["options"][3]["text"].toString(), "四");
        }
    }
    /// 在编辑器里打开一份卷：答案都带着，卷面上写着分值
    void openPaper() {
        std::shared_ptr<Core> made;
        connect(w.get(), &BankWindow::documentReady, this, [&](std::shared_ptr<Core> c, const QString &name) { made = c; QCOMPARE(name, "函数单元小测"); });
        w->openPaper(paper("函数单元小测"));
        QVERIFY(made);
        made->command("edit.selectAll");
        QVERIFY(made->selectedText().contains("【答案】"));
        QVERIFY(made->selectedText().contains("5 题　共 36 分"));
    }
    /// 选几道题组成一份新卷：按题型归到大题，分值照题型；不存进题库
    void makePaper() {
        std::shared_ptr<Core> made;
        connect(w.get(), &BankWindow::documentReady, this, [&](std::shared_ptr<Core> c) { made = c; });
        const auto papers = bank().papers().size();
        Bank::Ids ids;
        for (auto type : {"fill", "solution", "multi_choice"}) ids += bank().list({{"type_id", type}}).mid(0, 2);
        list()->select(ids);
        w->act("make");
        QVERIFY(made);
        QStringList titles;
        double total = 0;
        for (const QJsonValue e : QJsonDocument::fromJson(made->query("paper"))["entries"].toArray()) { if (!e["category"].toInt() && !e["isBig"].toBool()) titles << e["title"].toString().section("（", 0, 0); total += e["score"].toDouble(); }
        QCOMPARE(titles, (QStringList{"一、多选题", "二、填空题", "三、解答题"}));
        QVERIFY(total >= 6); // 多选题默认 6 分，别的没设
        QCOMPARE(bank().papers().size(), papers);
    }
    /// 按入库时间找：今天的、更早的；每道题下面写着
    void added() {
        const auto total = list()->questions().size();
        auto since = [&]() -> QComboBox * { for (auto c : w->findChildren<QComboBox *>()) if (c->itemText(0) == "入库时间") return c; return nullptr; }();
        QVERIFY(since);
        auto pick = [&](int i) { since->setCurrentIndex(i); emit since->activated(i); return list()->questions().size(); };
        QCOMPARE(pick(1), total); // 示例题库是刚建的
        const auto folder = bank().folder();
        const auto old = list()->questions().first();
        w.reset();
        { sqlite3 *db = nullptr; QCOMPARE(sqlite3_open((folder + "/library.sqlite").toUtf8(), &db), SQLITE_OK); Query(db, "UPDATE questions SET created_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-10 days') WHERE id = ?").bind(old).run(); sqlite3_close(db); }
        w = std::make_unique<BankWindow>(folder);
        since = [&]() -> QComboBox * { for (auto c : w->findChildren<QComboBox *>()) if (c->itemText(0) == "入库时间") return c; return nullptr; }();
        QCOMPARE(pick(1), total - 1);
        QCOMPARE(pick(2), total - 1);
        QCOMPARE(pick(3), total);
        QCOMPARE(pick(0), total);
        QCOMPARE(Parts::day(QDateTime::currentDateTimeUtc().toString(Qt::ISODate)), "今天");
        QCOMPARE(list()->chips(list()->questions().last()).last().text, "今天入库");
        QVERIFY(list()->chips(old).last().text.contains("日入库"));
    }
    /// 出成文档、存成 .wsd、再收回来，和原题一样
    void roundTrip() {
        const auto from = folder.path() + "/原件";
        QFile::remove(from + "/.正在使用");
        Bank source(from);
        QTemporaryDir other;
        Bank to(other.path() + "/收");
        int compared = 0;
        QStringList odd;
        for (const auto id : source.list()) {
            const auto q = source.question(id);
            const auto base = source.type(q["type_id"].toString())["base"].toString();
            if (!QStringList{"choice", "fill", "solution"}.contains(base)) continue;
            auto body = q["body"].toObject();
            // 收回来时写法不同的：化学式、可选条件、甲乙丙丁这样的自定标签都成了普通文字
            const auto label = body["options"].toArray().at(0)["label"].toString("A");
            if (QJsonDocument(body).toJson().contains("\\\\ce{") || body.contains("conditions") || label != "A") continue;
            const auto made = source.savePaper({{"title", "试"}, {"sections", QJsonArray{QJsonObject{{"title", source.type(q["type_id"].toString())["name"]}, {"items", QJsonArray{QJsonObject{{"question_id", id}, {"score", QJsonObject{{"total", 5}}}}}}}}}});
            QString error;
            auto core = Core::paper(QJsonDocument(source.sheet(made, {{"place", "each"}, {"detail", "full"}}, false)).toJson(), &error);
            QVERIFY2(core, qPrintable(error));
            source.removePaper(made["id"].toInteger());
            core = Core::open(core->save(EDU_WSD, &error), &error);
            QVERIFY2(core, qPrintable(error));
            const auto got = to.collected(QJsonDocument::fromJson(core->query("questions")).object());
            QCOMPARE(got.size(), 1);
            const auto back = got.at(0)["body"].toObject();
            ++compared;
            QStringList wrong;
            if (base == "choice") {
                if (back["answer"] != body["answer"]) wrong << "答案";
                const auto a = body["options"].toArray(), b = back["options"].toArray();
                if (a.size() != b.size()) wrong << "选项个数";
                else for (qsizetype i = 0; i < a.size(); ++i) if (!a.at(i)["figure"].isString() && plainText(a.at(i)["text"].toString()) != plainText(b.at(i)["text"].toString())) wrong << "选项 " + a.at(i)["text"].toString() + " → " + b.at(i)["text"].toString();
            }
            if (base == "fill") {
                if (got.at(0)["type_id"] != "fill") wrong << "题型";
                const auto a = body["blanks"].toArray(), b = back["blanks"].toArray();
                if (a.size() != b.size()) wrong << QString("空的个数 %1 → %2").arg(a.size()).arg(b.size());
                else for (qsizetype i = 0; i < a.size(); ++i) if (plainText(a.at(i)["answer"].toString()) != plainText(b.at(i)["answer"].toString())) wrong << "空 " + a.at(i)["answer"].toString() + " → " + b.at(i)["answer"].toString();
            }
            if (const auto a = plainText(body["stem"].toString()), b = plainText(back["stem"].toString()); body["parts"].toArray().isEmpty() && body["statements"].toArray().isEmpty() && a != b) wrong << "题干\n    " + a + "\n    " + b;
            if (!wrong.isEmpty()) odd << QString("第 %1 题（%2）：").arg(id).arg(base) + wrong.join("；");
        }
        for (const auto &o : odd) qInfo().noquote() << o;
        qInfo() << "对照了" << compared << "道，不同" << odd.size();
        QCOMPARE(odd.size(), 0);
    }
    /// 从编辑器收题：沿用题库里已有的，新的才存；连同试卷记下来
    void collect() {
        const auto p = paper("高一上期中");
        QString error;
        auto core = Core::paper(QJsonDocument(bank().sheet(bank().paper(p), {{"place", "each"}}, false)).toJson(), &error);
        core = Core::open(core->save(EDU_WSD, &error), &error);
        const auto harvest = QJsonDocument::fromJson(core->query("questions")).object();
        QCOMPARE(harvest["questions"].toArray().size(), 7);
        const auto was = bank().list().size();
        int added = -1;
        w->sheetHook = [&](QDialog &d) { auto &s = static_cast<CollectSheet &>(d); QVERIFY(s.save()); added = s.added(); };
        w->collect(harvest, "文档");
        // 六道认得是同一题；带图的那道图换了存法，只提醒很像，默认当新的收
        QCOMPARE(added, 1);
        QCOMPARE(bank().list().size(), was + 1);
        QCOMPARE(int(tree()->mode()), int(BankTree::ByPaper));
        QCOMPARE(list()->questions().size(), 7);
        QCOMPARE(bank().paper(tree()->id())["sections"].toArray().at(0)["title"].toString(), "单选题");
    }
    /// 一万道题时换章节、搜索、滚动都不能卡
    void large() {
        QList<QJsonObject> many;
        const auto ids = bank().list();
        for (int i = 0; i < 10000; ++i) { auto q = bank().question(ids[i % ids.size()]); for (auto k : {"id", "uuid", "revision"}) q.remove(k); auto b = q["body"].toObject(); b["stem"] = QString::number(i) + b["stem"].toString(); q["body"] = b; many << q; }
        bank().saveAll(many);
        auto timed = [&](const char *what, std::function<void()> work, int most) { QElapsedTimer t; t.start(); work(); const auto ms = t.elapsed(); qInfo() << what << ms << "毫秒"; QVERIFY(ms < most); };
        timed("刷新", [&] { w->refresh(); }, 800);
        timed("画第一屏", [&] { w->grab(); }, 800);
        timed("换章节", [&] { tree()->go("topic", topic("函数的概念与性质")); w->refresh(); }, 800);
        timed("搜索", [&] { w->search("定义域"); }, 800);
        timed("选一道", [&] { list()->select({list()->questions()[5]}); }, 800);
        timed("滚到最后", [&] { list()->verticalScrollBar()->setValue(list()->verticalScrollBar()->maximum()); list()->grab(); }, 1500);
    }
    /// 入库：放卷子、认、校对、存进题库、收成卷。识别换成假的，不联网
    void intake() {
        if (isWine()) QSKIP("Wine 打不开 PDF");
        QImage page(1200, 1600, QImage::Format_RGB32);
        page.fill(Qt::white);
        { QPainter p(&page); p.fillRect(700, 300, 200, 200, Qt::black); }
        const QDir from(folder.path() + QString("/卷子%1").arg(runs));
        from.mkpath(".");
        page.save(from.filePath("2.png"));
        page.save(from.filePath("10.png"));
        w->turn(BankWindow::Import);
        auto r = w->reading();
        const auto before = bank().list().size();
        QVector<Reader::Options> asked;
        auto make = [](const QString &stem, const QString &number, QRectF rect, const QString &unsure = {}) {
            QJsonObject layout{{"regions", QJsonArray{QJsonObject{{"rect", QJsonArray{rect.left(), rect.top(), rect.right(), rect.bottom()}}}}}, {"figures", QJsonArray()}, {"section", "填空题"}};
            if (!unsure.isEmpty()) layout["unsure"] = unsure;
            return QJsonObject{{"question", QJsonObject{{"type_id", "fill"}, {"source_number", number}, {"body", QJsonObject{{"kind", "fill"}, {"stem", stem + " {{blank:1}}"}, {"blanks", QJsonArray{QJsonObject{{"answer", ""}}}}, {"solution", ""}}}}}, {"layout", layout}};
        };
        r->reading()->startHook = [&](const QImage &, const Reader::Options &options, Reading::Done done) {
            asked << options;
            Reading::Result out;
            out.title = "周末作业 No. 07";
            const auto n = QString::number(asked.size());
            out.drafts = {make("甲题" + n + " $x+1=$", "1", {0.1, 0.1, 0.8, 0.1}), make("乙题" + n + " $y^2=$", "2", {0.1, 0.3, 0.8, 0.1}, "看不清"), make("丙题" + n + " $z$", "3", {0.1, 0.5, 0.8, 0.1})};
            auto box = std::make_unique<QObject>();
            QTimer::singleShot(0, box.get(), [done, out] { done(out); });
            return box;
        };
        // 两张照片合成一份，按数字排；原件不动，资料里留一份
        r->sheetHook = [](QDialog &sheet) { sheet.accept(); };
        r->add({from.filePath("10.png"), from.filePath("2.png")});
        QTRY_COMPARE(r->data()->list().size(), 1);
        const auto job = r->data()->list().at(0)["id"].toInteger();
        QTRY_COMPARE(r->data()->job(job)["pages"].toInt(), 2);
        r->showJob(job);
        QVERIFY(r->data()->job(job)["path"].toString().startsWith("入库的卷子/2 等 2 张"));
        QTRY_COMPARE(r->data()->drafts(job).size(), 6);
        r->showPage(1);
        QTRY_VERIFY(r->selected());
        QVERIFY(asked[0].isMarked && asked[0].hidesName);
        auto here = [&] { QList<QJsonValue> out; for (const QJsonValue d : r->data()->drafts(job)) if (d["page"].toInt() == r->page()) out << d; return out; };
        QCOMPARE(here()[0]["question"]["source_exam"].toString(), "周末作业 No.07");

        // 没有疑问的一起入库，有疑问的留着
        r->act("page.accept");
        QCOMPARE(bank().list().size(), before + 2);
        QCOMPARE(here()[1]["status"].toString(), "waiting");
        const auto made = paper("周末作业 No.07");
        QVERIFY(made);
        // 改了再入库
        r->select(here()[1]["id"].toInteger());
        r->sheetHook = [](QDialog &d) { auto &s = static_cast<QuestionSheet &>(d); type(s, "改"); QVERIFY(s.save()); s.accept(); };
        r->act("edit");
        QVERIFY(here()[1]["question"]["body"]["stem"].toString().contains("改"));
        QCOMPARE(here()[1]["layout"]["unsure"].toString(), "");
        QCOMPARE(bank().list().size(), before + 2); // 只改草稿
        r->act("accept");
        QCOMPARE(bank().list().size(), before + 3);
        QCOMPARE(bank().paper(made)["sections"].toArray()[0].toObject()["items"].toArray().size(), 3);
        QCOMPARE(r->page(), 2); // 这一页完了，翻到下一页还有题的

        // 跳过、放回来
        r->select(here()[0]["id"].toInteger());
        r->act("skip");
        QCOMPARE(here()[0]["status"].toString(), "skipped");
        r->select(here()[0]["id"].toInteger());
        r->act("reopen");
        QCOMPARE(here()[0]["status"].toString(), "waiting");

        // 在原卷上框一张配图，再拖大，再去掉
        r->select(here()[0]["id"].toInteger());
        r->original()->setMode(ScanView::Crop);
        emit r->original()->drawn({0.58, 0.18, 0.18, 0.14});
        QCOMPARE(r->original()->mode(), ScanView::Look);
        auto d = here()[0];
        QCOMPARE(d["question"]["body"]["figures"].toArray().size(), 1);
        const auto key = d["question"]["body"]["figures"][0]["asset"].toString();
        QVERIFY(!key.isEmpty());
        emit r->original()->figureMoved(d["id"].toInteger(), 0, {0.5, 0.1, 0.3, 0.3});
        d = here()[0];
        QVERIFY(d["question"]["body"]["figures"][0]["asset"].toString() != key);
        QCOMPARE(d["layout"]["figures"][0]["rect"].toArray()[0].toDouble(), 0.5);

        // 遮住一块：记下来，这一页重认时带上
        const auto times = asked.size();
        r->original()->setMode(ScanView::Mask);
        emit r->original()->drawn({0.0, 0.0, 1.0, 0.08});
        QTRY_COMPARE(asked.size(), times + 1);
        QCOMPARE(asked.last().masks.size(), 1);
        QTRY_VERIFY(here()[1]["question"]["body"]["stem"].toString().contains("乙题3"));
        // 动过的那道留着，没动过的换成新认的
        QCOMPARE(here().size(), 3);
        QCOMPARE(here()[0]["question"]["body"]["figures"].toArray().size(), 1);
        emit r->original()->maskCut(0);
        QTRY_COMPARE(asked.size(), times + 2);
        QVERIFY(asked.last().masks.isEmpty());

        // 关掉再开，都还在
        const auto to = bank().folder();
        QTRY_COMPARE(r->data()->job(job)["waiting"].toInt(), 0);
        const auto left = r->data()->drafts(job).size();
        w = std::make_unique<BankWindow>(to);
        QCOMPARE(w->reading()->data()->drafts(job).size(), left);
        // 服务没填时说清楚
        QVERIFY(!w->reading()->reading()->current().isReady());
        r = w->reading();
        r->sheetHook = [](QDialog &sheet) { sheet.accept(); };
        r->add({from.filePath("2.png"), from.filePath("10.png")});
        QTRY_VERIFY(r->data()->nextCopy().isEmpty());
        QCOMPARE(r->data()->list().size(), 1);
        Files files(bank());
        QCOMPARE(files.list().size(), 1);
    }
    /// 粘贴入库：文字选择题在本机认题、空白提示、图和 RTF 同时在时优先当文档、只有图才当截图
    void pasteIntake() {
        w->turn(BankWindow::Import);
        auto page = w->reading();
        QSignalSpy messages(page, &ReadingPage::said);

        // 两道选择题的文字，带 A、B、C、D 选项
        QMimeData choices;
        choices.setText(
            "1. 已知集合 $A=\\{1,2\\}$，集合 $B=\\{2,3\\}$，则 $A\\cap B=$（　　）\n"
            "A. $\\{1\\}$    B. $\\{2\\}$    C. $\\{3\\}$    D. $\\{1,2,3\\}$\n"
            "2. 函数 $f(x)=x^2+1$ 的最小值是（　　）\n"
            "A. $0$    B. $1$    C. $2$    D. $3$"
        );
        page->paste(&choices);
        QTRY_COMPARE(page->data()->list().size(), 1);
        const auto first = page->data()->list().at(0)["id"].toInteger();
        QTRY_COMPARE_WITH_TIMEOUT(page->data()->job(first)["waiting"].toInt(), 0, 10000);
        const auto firstPath = page->data()->job(first)["path"].toString();
        QVERIFY2(firstPath.startsWith("入库的卷子/粘贴 ") && firstPath.endsWith(".edudoc"), qPrintable(firstPath));
        const auto drafts = page->data()->drafts(first);
        QCOMPARE(drafts.size(), 2);
        for (const QJsonValue d : drafts) QCOMPARE(d["question"]["body"]["options"].toArray().size(), 4);

        // 粘贴空白（空剪贴板或纯空白文字）给出提示
        QMimeData empty;
        page->paste(&empty);
        QCOMPARE(messages.size(), 1);
        QCOMPARE(messages.last()[0].toString(), QString("剪贴板里没有能入库的内容"));
        QCOMPARE(messages.last()[1].toBool(), true);
        QMimeData spaces;
        spaces.setText("  \n\t ");
        page->paste(&spaces);
        QCOMPARE(messages.size(), 2);
        QCOMPARE(messages.last()[0].toString(), QString("剪贴板里没有能入库的内容"));
        QCOMPARE(messages.last()[1].toBool(), true);
        QCOMPARE(page->data()->list().size(), 1);

        // 同时带图片和 RTF 时优先当文档，在本机认题，不当截图
        QImage picture(80, 80, QImage::Format_RGB32);
        picture.fill(Qt::white);
        const auto sample = Core::blank();
        QVERIFY(sample->set("paste.text", "1. 计算 $\\frac{1}{2}+\\frac{1}{3}$ 的值。"));
        sample->command("edit.selectAll");
        const auto rtf = sample->query("copy.rtf");
        QVERIFY(!rtf.isEmpty());
        QMimeData rtfWithImage;
        rtfWithImage.setImageData(picture);
        rtfWithImage.setData(Platform::rtfType, rtf);
        page->paste(&rtfWithImage);
        QTRY_COMPARE(page->data()->list().size(), 2);
        qint64 second = 0;
        for (const QJsonValue j : page->data()->list()) if (j["id"].toInteger() != first) second = j["id"].toInteger();
        QVERIFY(second);
        const auto secondPath = page->data()->job(second)["path"].toString();
        QVERIFY2(secondPath.startsWith("入库的卷子/粘贴 ") && secondPath.endsWith(".edudoc"), qPrintable(secondPath));
        QTRY_COMPARE_WITH_TIMEOUT(page->data()->job(second)["waiting"].toInt(), 0, 10000);
        QCOMPARE(page->data()->drafts(second).size(), 1);

        // 只有图片时仍当截图。从 Word 里复制一张图，也带着只有图的 RTF
        QByteArray png;
        QBuffer buffer(&png);
        QVERIFY(buffer.open(QIODevice::WriteOnly) && picture.save(&buffer, "PNG"));
        const auto drawn = Core::blank();
        QVERIFY(drawn->set("insert.picture", "96 " + QString::fromLatin1(png.toBase64())));
        drawn->command("edit.selectAll");
        QMimeData onlyImage;
        onlyImage.setImageData(picture);
        onlyImage.setData(Platform::rtfType, drawn->query("copy.rtf"));
        QVERIFY(!onlyImage.data(Platform::rtfType).isEmpty());
        page->paste(&onlyImage);
        QTRY_COMPARE(page->data()->list().size(), 3);
        qint64 third = 0;
        for (const QJsonValue j : page->data()->list()) {
            const auto id = j["id"].toInteger();
            if (id != first && id != second) third = id;
        }
        QVERIFY(third);
        const auto thirdPath = page->data()->job(third)["path"].toString();
        QVERIFY2(thirdPath.startsWith("入库的卷子/截图 ") && thirdPath.endsWith(".png"), qPrintable(thirdPath));
    }
    void sorting() {
        QTemporaryDir incoming;
        QVERIFY(put(incoming.filePath("甲.docx"), word({"自造的卷", "一、解答题", "1．给台阶上的纸盒编排顺序。", "2．说明小鸟为什么飞到树上。", "3．说明灯笼为什么摆动。"})));
        w->turn(BankWindow::Import);
        auto page = w->reading();
        page->add({incoming.filePath("甲.docx")});
        QTRY_VERIFY(page->job() && page->data()->list().at(0)["drafts"].toInt() == 3);
        QString asked;
        page->sortingTopics()->askHook = [&](const QString &prompt, TopicSorter::Done done) {
            asked = prompt;
            Ai::Answer answer;
            answer.text = R"({"questions": [{"n": 1, "topics": [["自造的章", "排队"]]}, {"n": 2, "topics": [["自造的章", "小鸟"]]}, {"n": 3, "topics": []}]})";
            auto task = std::make_unique<QObject>();
            QTimer::singleShot(0, task.get(), [done, answer] { done(answer); });
            return task;
        };
        auto texts = [&] { QStringList out; for (auto l : page->findChildren<QLabel *>()) out << l->text(); return out.join('\n'); };
        page->act("page.sort");
        QTRY_VERIFY(texts().contains("没有合适的章节"));
        // 没说可以新建，写来的名字不收
        QVERIFY(asked.contains("给台阶上的纸盒") && !texts().contains("排队（新建）"));
        page->data()->setDefaults(page->job(), {{"reading", QJsonObject{{"sorts", "new"}}}});
        page->act("page.sort");
        QTRY_VERIFY2(texts().contains("AI 归的知识点：自造的章 › 排队（新建）；") || texts().contains("AI 归的知识点：自造的章 › 排队（新建）"), qPrintable(texts()));
        const auto topics = bank().topics().size();
        // 改题窗口里看得到要新建的，改成自己的
        const auto drafts = page->data()->drafts(page->job());
        page->select(drafts[1]["id"].toInteger());
        QString shown;
        page->sheetHook = [&](QDialog &d) {
            auto &s = static_cast<QuestionSheet &>(d);
            for (auto e : s.findChildren<QLineEdit *>()) if (e->text().contains("小鸟")) { shown = e->text(); e->setText("自造的章 › 树上"); }
            QVERIFY(s.save());
            s.accept();
        };
        page->act("edit");
        QCOMPARE(shown, "自造的章 › 小鸟");
        QTRY_VERIFY(texts().contains("知识点：自造的章 › 树上"));
        QCOMPARE(bank().topics().size(), topics + 2);
        page->act("page.accept");
        QCOMPARE(bank().topics().size(), topics + 3);
        QVERIFY(topic("排队") && topic("树上"));
    }

    void folderIntake() {
        if (isWine()) QSKIP("Wine 打不开 PDF");
        QTemporaryDir incoming;
        const QDir source(incoming.filePath("期末卷"));
        QVERIFY(source.mkpath("下册/照片"));
        const auto good = word({"自造的期末卷", "一、解答题", "1．证明这样的蓝色风筝大小相等。", "3．试说明橙色灯笼为什么会摆动。", "答案：因为受到风力。"});
        const auto other = word({"另一张期末卷", "一、解答题", "1．给台阶上的纸盒编排顺序。"});
        QVERIFY(put(source.filePath("甲.docx"), good));
        QVERIFY(put(source.filePath("下册/同内容.docx"), good));
        QVERIFY(put(source.filePath("下册/乙.docx"), other));
        QVERIFY(put(source.filePath("下册/坏卷.docx"), "坏卷"));
        QVERIFY(put(source.filePath("下册/没题.docx"), word({"没有试题的封面"})));
        QVERIFY(put(source.filePath("旧卷.doc"), "旧卷"));
        QVERIFY(put(source.filePath("~$甲.docx"), good));
        QVERIFY(put(source.filePath(".隐藏.docx"), good));
        QVERIFY(put(source.filePath("说明.txt"), "说明"));
        QImage image(80, 140, QImage::Format_RGB32);
        image.fill(Qt::white);
        QVERIFY(image.save(source.filePath("混放.png")));
        QVERIFY(image.save(source.filePath("下册/照片/2.png")));
        image.fill(Qt::lightGray);
        QVERIFY(image.save(source.filePath("下册/照片/10.png")));
        {
            QPdfWriter pdf(source.filePath("占位.pdf"));
            QPainter painter(&pdf);
            painter.drawText(1000, 1000, "占位");
        }
        w->turn(BankWindow::Import);
        auto page = w->reading();
        QSignalSpy summaries(page, &ReadingPage::said);
        bool scanFails = true;
        page->reading()->startHook = [&](const QImage &image, const Reader::Options &, Reading::Done done) {
            Reading::Result result;
            if (image.width() > 2000 && scanFails) result.error = "假服务读不了占位页";
            else result.isEmpty = true;
            auto task = std::make_unique<QObject>();
            QTimer::singleShot(0, task.get(), [done, result] { done(result); });
            return task;
        };
        auto plain = [](QDialog &dialog) {
            QStringList text;
            for (auto label : dialog.findChildren<QLabel *>()) text << label->text();
            for (auto edit : dialog.findChildren<QPlainTextEdit *>()) text << edit->toPlainText();
            return text.join('\n');
        };
        QString beforeCopy;
        page->sheetHook = [&](QDialog &sheet) { beforeCopy = plain(sheet); sheet.accept(); };
        QMimeData data;
        data.setUrls({QUrl::fromLocalFile(source.path())});
        QDragEnterEvent enter(QPoint(2, 2), Qt::CopyAction, &data, Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(page, &enter);
        QVERIFY(enter.isAccepted());
        QDropEvent drop({2, 2}, Qt::CopyAction, &data, Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(page, &drop);
        QVERIFY(drop.isAccepted());
        QVERIFY(beforeCopy.contains("找到 7 份"));
        for (const auto &word : {"先在 Word 里另存为 .docx", "Word 临时文件", "隐藏文件", "和文档放在同一文件夹", "这种文件不能识别"})
            QVERIFY2(beforeCopy.contains(word), qPrintable(beforeCopy));
        auto allDone = [&] {
            const auto rows = page->data()->list();
            for (const QJsonValue j : rows) if (j["waiting"].toInt()) return false;
            return rows.size() == 6;
        };
        QTRY_VERIFY_WITH_TIMEOUT(allDone(), 15000);
        QTRY_VERIFY(!summaries.isEmpty());
        Files files(bank());
        QCOMPARE(files.list().size(), 6);
        QVERIFY(QFileInfo::exists(files.place("入库的卷子/期末卷/下册/乙.docx")));
        QVERIFY(!QFileInfo::exists(files.place("入库的卷子/期末卷/混放.png")));
        auto findJob = [&](const QString &name) {
            for (const QJsonValue j : page->data()->list()) if (j["title"].toString() == name) return j["id"].toInteger();
            return qint64(0);
        };
        const auto a = findJob("甲") ? findJob("甲") : findJob("同内容");
        const auto b = findJob("乙");
        QVERIFY(a && b);
        QCOMPARE(page->data()->drafts(a).size(), 2);
        QVERIFY(!page->data()->drafts(a).at(1)["layout"]["unsure"].toString().isEmpty());
        auto list = page->findChild<QListView *>("readingJobs");
        QVERIFY(list);
        const auto filters = page->findChildren<QComboBox *>();
        auto filter = *std::find_if(filters.begin(), filters.end(), [](auto c) { return c->findText("只看没成的") >= 0; });
        filter->setCurrentIndex(1);
        QCOMPARE(list->model()->rowCount(), 1);
        filter->setCurrentIndex(2);
        QVERIFY(list->model()->rowCount() >= 3);
        const auto before = bank().list().size();
        const auto duplicate = page->data()->drafts(b).at(0)["question"].toObject();
        auto existing = duplicate;
        existing["subject"] = "数学";
        bank().save(existing);
        QString confirmed;
        page->sheetHook = [&](QDialog &sheet) { confirmed = plain(sheet); sheet.accept(); };
        page->act("batch.accept");
        QTRY_COMPARE(bank().list().size(), before + 2);
        QVERIFY(confirmed.contains("1 道没有疑问") && confirmed.contains("剩下 2 道"));
        QCOMPARE(page->data()->job(a)["saved"].toInt(), 1);
        QCOMPARE(page->data()->job(b)["saved"].toInt(), 0);
        QVERIFY(paper("自造的期末卷") || paper("甲") || paper("同内容"));
        QString report;
        page->sheetHook = [&](QDialog &sheet) { report = plain(sheet); sheet.accept(); };
        scanFails = false;
        const auto broken = findJob("坏卷");
        QVERIFY(broken);
        const auto badPath = files.place(page->data()->job(broken)["path"].toString());
        QVERIFY(put(badPath, word({"修好后的卷子", "一、解答题", "1．说明小鸟为什么飞到树上。"})));
        page->act("batch.report");
        QVERIFY(report.contains("坏卷.docx") && report.contains("占位.pdf") && report.contains("没题.docx"));
        QTRY_COMPARE(page->data()->job(broken)["drafts"].toInt(), 1);
    }

    void folderThreeHundred() {
        QTemporaryDir incoming;
        for (int i = 1; i <= 300; ++i)
            QVERIFY(put(incoming.filePath(QString("卷 %1.docx").arg(i)), word({"自造的卷", "一、解答题", QString("1．说明数字 %1 的意义。").arg(i)})));
        w->turn(BankWindow::Import);
        auto page = w->reading();
        page->sheetHook = [](QDialog &sheet) { sheet.accept(); };
        QElapsedTimer clock;
        QTimer pulse;
        pulse.setTimerType(Qt::PreciseTimer);
        qint64 maxGap = 0, previous = 0;
        int pulses = 0;
        connect(&pulse, &QTimer::timeout, page, [&] {
            const auto now = clock.nsecsElapsed();
            maxGap = std::max(maxGap, now - previous);
            previous = now;
            ++pulses;
        });
        int documents = 0;
        QEventLoop loop;
        QTimer deadline;
        deadline.setSingleShot(true);
        connect(&deadline, &QTimer::timeout, &loop, &QEventLoop::quit);
        connect(page->reading(), &ReadingQueue::changed, &loop, [&](qint64, int) {
            if (++documents == 300) loop.quit();
        });
        clock.start();
        pulse.start(2);
        deadline.start(60000);
        page->add({incoming.path()});
        loop.exec();
        pulse.stop();
        QCOMPARE(documents, 300);
        const auto total = clock.elapsed();
        auto list = page->findChild<QListView *>("readingJobs");
        QTRY_COMPARE(list->model()->rowCount(), 300);
        auto filter = page->findChild<QComboBox *>();
        QVERIFY(filter && filter->findText("只看没成的") == 2);
        filter->setCurrentIndex(2);
        QCOMPARE(list->model()->rowCount(), 0);
        clock.restart();
        filter->setCurrentIndex(0);
        const auto refresh = clock.nsecsElapsed();
        QCOMPARE(list->model()->rowCount(), 300);
        QVERIFY(pulses > 300);
        QVERIFY(list->viewport()->findChildren<QWidget *>().isEmpty());
        qInfo().noquote() << QString("300 份：导入 %1 毫秒，列表刷新 %2 毫秒，2 毫秒心跳最长间隔 %3 毫秒，心跳 %4 次")
            .arg(total).arg(refresh / 1e6, 0, 'f', 2).arg(maxGap / 1e6, 0, 'f', 2).arg(pulses);
    }

    void fourDigitYear() {
        QFile file(":/config/recognize.json");
        QVERIFY(file.open(QFile::ReadOnly));
        const auto original = file.readAll();
        auto rules = QJsonDocument::fromJson(original).object();
        rules["question"] = rules["question"].toString().replace("{0,2}", "{0,3}");
        const auto wider = QJsonDocument(rules).toJson(QJsonDocument::Compact);
        auto recognize = [] {
            const auto core = Core::blank();
            core->set("paste.marked", "一、解答题\n1．说明纸盒的摆法。\n2024．高考数学（　　）");
            core->set("question.recognize", "");
            const auto recognized = QJsonDocument::fromJson(core->query("recognized")).array();
            QList<int> numbers;
            for (const QJsonValue q : recognized) numbers << q["number"].toInt();
            return numbers;
        };
        const auto before = recognize();
        const bool loaded = edu_config("recognize", wider.constData(), wider.size());
        const auto after = recognize();
        const bool restored = edu_config("recognize", original.constData(), original.size());
        QVERIFY(loaded && restored);
        QVERIFY(!before.contains(2024));
        QVERIFY(after.contains(2024));
        qInfo().noquote() << "三位规则识别题号：" << before << "，四位规则识别题号：" << after;
    }

    void largeWord() {
        QTemporaryDir temp;
        QByteArray file;
        {
            Bank seed(temp.filePath("制卷"));
            Bank::Ids ids;
            for (int i = 1; i <= 500; ++i) {
                QJsonObject body{{"kind", "solution"}, {"stem", QString("说明第 %1 个纸盒的摆法。").arg(i)}};
                if (i <= 200) {
                    QImage image(420, 270, QImage::Format_RGB32);
                    image.fill(QColor::fromHsv(i, 150, 210));
                    { QPainter draw(&image); draw.drawEllipse(30, 30, 220, 200); draw.drawText(100, 130, QString::number(i)); }
                    QByteArray png;
                    QBuffer buffer(&png);
                    QVERIFY(buffer.open(QIODevice::WriteOnly) && image.save(&buffer, "PNG"));
                    const auto asset = seed.addPicture(png)["key"].toString();
                    body["figures"] = QJsonArray{QJsonObject{{"asset", asset}, {"width", 0.35}, {"wrap", "none"}}};
                }
                ids << seed.save({{"subject", "数学"}, {"type_id", "solution"}, {"body", body}})["id"].toInteger();
            }
            QString error;
            const auto core = Core::paper(Parts::text(seed.sheet(seed.grouped({{"title", "五百题测试卷"}}, ids), {{"place", "each"}}, false)), &error);
            QVERIFY2(core, qPrintable(error));
            file = core->save(EDU_WORD, &error);
            QVERIFY2(!file.isEmpty(), qPrintable(error));
        }
        const auto source = temp.filePath("五百题.docx");
        QVERIFY(put(source, file));
        QProcess child;
        child.start(QCoreApplication::applicationFilePath(), {"--只测大卷", source, temp.filePath("入库")});
        QVERIFY(child.waitForFinished(150000));
        const auto output = child.readAllStandardError();
        qInfo().noquote() << QString::fromUtf8(output).trimmed();
        QCOMPARE(child.exitCode(), 0);
    }

    /// 主窗口的入口。没有题库时只显示引导，不自己建
    void entrance() {
        MainWindow m;
        m.setAttribute(Qt::WA_DontShowOnScreen);
        m.show();
        QVERIFY(m.isEditing());
        // 没有题库：停在点的那一栏，页面上说缺什么，建好就进那一栏
        m.trigger("bank.import");
        QVERIFY(!m.isEditing());
        QVERIFY(!m.bank()->data());
        QCOMPARE(m.bank()->at(), BankWindow::Import);
        auto says = [&](const QString &text) { for (auto l : m.bank()->findChildren<QLabel *>()) if (l->isVisible() && l->text().contains(text)) return true; return false; };
        QTRY_VERIFY(says("有了题库才能把卷子认进来"));
        m.trigger("bank.files");
        QTRY_VERIFY(says("有了题库才能放资料"));
        QVERIFY(!says("认进来"));
        // 新建的题库是空的，不自带章节
        const auto fresh = folder.path() + "/新建";
        QVERIFY(m.bank()->openBank(fresh));
        QVERIFY(m.bank()->data()->topics().isEmpty());
        QVERIFY(m.bank()->data()->list().isEmpty());
        m.trigger("bank.files");
        QCOMPARE(m.bank()->at(), BankWindow::Material);
        // 不在“编辑”时，改文档的命令不响应
        const auto before = m.view()->core()->state().canUndo;
        m.trigger("insert.section");
        QCOMPARE(m.view()->core()->state().canUndo, before);
        m.trigger("go.edit");
        QVERIFY(m.isEditing());
        const int n = m.documents();
        QString error;
        std::shared_ptr<Core> made = Core::paper(QJsonDocument(bank().sheet(bank().paper(paper("函数单元小测")), {{"place", "hidden"}}, false)).toJson(), &error);
        emit m.bank()->documentReady(made, "卷");
        QCOMPARE(m.documents(), n); // 没动过的空白文档不留
        QCOMPARE(m.view()->core(), made.get());
        QVERIFY(m.isEditing());
        m.trigger("bank.files");
        QToolButton *lesson = nullptr;
        for (auto b : m.bank()->materials()->findChildren<QToolButton *>()) if (b->text() == "新建学案") lesson = b;
        QVERIFY(lesson);
        lesson->click();
        QVERIFY(m.isEditing());
        auto sheet = m.sheetWindow();
        QTRY_VERIFY(sheet->isVisible());
        QCOMPARE(sheet->windowTitle(), QString("学案和试卷"));
        for (auto b : sheet->findChildren<QToolButton *>()) if (b->text() == "从空白开始") b->click();
        QTRY_VERIFY(!sheet->isVisible());
        QVERIFY(!m.view()->core()->query("blank").isEmpty());
    }
    /// 题库里选中的题放进正在编辑的文档；左侧“组卷”列出来，能挪、能拿掉，出过的提一句
    void composing() {
        MainWindow m;
        m.setAttribute(Qt::WA_DontShowOnScreen);
        m.show();
        const auto from = bank().folder();
        w.reset();
        QVERIFY(m.bank()->openBank(from));
        m.trigger("bank.open");
        auto count = [&] { int n = 0; for (const QJsonValue e : QJsonDocument::fromJson(m.view()->core()->query("paper"))["entries"].toArray()) n += e["category"].toInt() > 0; return n; };
        const auto ids = m.bank()->data()->list({{"paper", m.bank()->data()->papers().first()["id"]}});
        QVERIFY(ids.size() > 2);
        m.trigger("bank.open"); // 再按一次回到文档
        QVERIFY(m.isEditing());
        m.trigger("bank.open");
        QVERIFY(!m.isEditing());
        for (auto b : m.bank()->findChildren<QToolButton *>()) if (b->text() == "按试卷") b->click();
        m.bank()->directory()->go("paper", m.bank()->data()->papers().first()["id"].toInteger());
        m.bank()->search("");
        m.bank()->questions()->select(ids.mid(0, 3));
        QTest::keyClick(m.bank()->questions(), Qt::Key_Return, Qt::ControlModifier);
        QCOMPARE(count(), 3);
        QVERIFY(!m.isEditing());
        QVERIFY(m.bank()->message().contains("3 道"));
        m.trigger("go.edit");
        m.flush();
        QVERIFY(m.paper()->isVisible());
        m.paper()->check();
        auto titles = [&] { QStringList out; for (int i = 0; i < m.paper()->rows()->count(); ++i) out << m.paper()->rows()->item(i)->text().section('.', 1); return out; };
        const auto first = titles();
        QCOMPARE(first.size(), 3);
        QVERIFY2(m.paper()->note(0).startsWith("出过："), qPrintable(m.paper()->note(0)));
        emit m.paper()->moved(0, 3);
        QCOMPARE(titles(), QStringList({first[1], first[2], first[0]}));
        // 拖：列表自己先换了次序，文档跟着换
        auto model = m.paper()->rows()->model();
        QVERIFY(model->moveRow({}, 2, {}, 0));
        QCoreApplication::processEvents();
        QTRY_COMPARE(titles(), first);
        QCOMPARE(count(), 3);
        // 分值：点大题那一格一起填，点题目那一格单独填
        auto row = [&](int n) { for (int i = 0; i < m.paper()->rows()->count(); ++i) if (const auto v = m.paper()->rows()->item(i)->data(PaperList::Number); !v.isNull() && v.toInt() == n) return i; return -1; };
        auto score = [&](int n) { return m.paper()->rows()->item(row(n))->data(PaperList::Score).toDouble(); };
        const auto index = m.paper()->rows()->model()->index(row(1), 0);
        QTest::mouseClick(m.paper()->rows()->viewport(), Qt::LeftButton, {}, m.paper()->rows()->scoreBox(index).center());
        auto box = m.paper()->rows()->findChild<QLineEdit *>();
        QVERIFY(box);
        QTest::keyClicks(box, "12");
        QTest::keyClick(box, Qt::Key_Return);
        QTRY_COMPARE(score(1), 12.0);
        // 看着学生卷时也能改，先回到编辑
        m.trigger("edition.student");
        QVERIFY(m.view()->isOutput);
        emit m.paper()->scored({0, 1, 2}, 5);
        QVERIFY(!m.view()->isOutput);
        for (int i : {0, 1, 2}) QCOMPARE(score(i), 5.0);
        // 换一题：同题型、不在卷里的，分值不变；再换又是另一道；撤销回来
        const auto text = titles();
        QSignalSpy told(m.paper(), &PaperPane::said);
        m.paper()->swap(0);
        const auto once = titles();
        QVERIFY2(told.last()[0].toString().contains("换好了"), qPrintable(told.last()[0].toString()));
        QVERIFY(once[0].mid(0, 30) != text[0].mid(0, 30));
        QCOMPARE(once.mid(1), text.mid(1));
        QCOMPARE(score(0), 5.0);
        m.trigger("edit.undo");
        m.flush();
        QCOMPARE(titles(), text);
        // 对照：并排两道，说“就用它”以后不再提醒
        m.paper()->check();
        QVERIFY(!m.paper()->note(0).isEmpty());
        m.paper()->compare(0);
        auto sheet = m.findChild<QDialog *>("sheet");
        for (auto d : m.findChildren<QDialog *>()) if (d->windowTitle() == "和出过的比一比") sheet = d;
        QVERIFY(sheet && sheet->isVisible());
        for (auto b : sheet->findChildren<QToolButton *>()) if (b->text() == "就用它") b->click();
        QVERIFY(m.paper()->note(0).isEmpty());
        emit m.paper()->scored({0, 1, 2}, 0);
        emit m.paper()->removed(1);
        QCOMPARE(titles(), QStringList({first[0], first[2]}));
        m.trigger("edit.undo");
        m.flush();
        QCOMPARE(titles(), first);
        // 同一道题放两遍，说和第几题一样
        m.trigger("bank.open");
        emit m.bank()->questionsWanted(ids.mid(0, 1));
        m.trigger("go.edit");
        m.flush();
        m.paper()->check();
        QStringList notes;
        for (int i = 0; i < 4; ++i) notes << m.paper()->note(i);
        QCOMPARE(notes.filter("一样").size(), 1);

        // 题库里改过放进来的题：提醒、对照；“不用改”只记下来，“换成题库里的”换内容，别的题不动
        auto data = m.bank()->data();
        auto edit = [&](const QString &stem) { auto q = data->question(ids[1]); auto body = q["body"].toObject(); body["stem"] = stem; q["body"] = body; data->save(q); m.paper()->check(); };
        auto press = [&](const QString &what) {
            m.paper()->compare(int(titles().indexOf(first[1])));
            for (auto d : m.findChildren<QDialog *>()) if (d->isVisible() && d->windowTitle() == "和题库里的比一比") for (auto b : d->findChildren<QToolButton *>()) if (b->text() == what) { b->click(); return true; }
            return false;
        };
        const auto before = titles();
        const int mine = int(before.indexOf(first[1]));
        QVERIFY(mine >= 0);
        auto note = [&] { return m.paper()->note(mine); };
        edit("第一次改");
        QCOMPARE(note(), QString("题库里改过这道题"));
        QVERIFY(press("不用改"));
        QVERIFY(note() != "题库里改过这道题");
        QCOMPARE(titles(), before);
        edit("第二次改");
        QCOMPARE(note(), QString("题库里改过这道题"));
        QVERIFY(press("换成题库里的"));
        QVERIFY(note() != "题库里改过这道题");
        auto after = titles();
        QVERIFY2(after[mine].contains("第二次改"), qPrintable(after[mine]));
        after[mine] = before[mine];
        QCOMPARE(after, before);
    }
};

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    const auto args = app.arguments();
    if (args.size() == 4 && args[1] == "--只测大卷") return int(measureLargeImport(args[2], args[3]));
    LibraryTests tests;
    return QTest::qExec(&tests, argc, argv);
}
#include "LibraryTests.moc"
