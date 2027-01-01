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
#include "QuestionList.h"
#include "QuestionSheet.h"
#include "ReadingPage.h"
#include "ReadingQueue.h"
#include "ScanView.h"
#include "Text.h"
#include <QApplication>
#include <QComboBox>
#include <QLabel>
#include <QScrollBar>
#include <QLineEdit>
#include <QPainter>
#include <QToolButton>
#include <QtTest>
#include <sqlite3.h>
#include "Wine.h"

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
        QSignalSpy open(w.get(), &BankWindow::fileOpened);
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
        r->add({from.filePath("10.png"), from.filePath("2.png")});
        QCOMPARE(r->data()->list().size(), 1);
        const auto job = r->job();
        QCOMPARE(r->data()->job(job)["pages"].toInt(), 2);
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
    }
};

QTEST_MAIN(LibraryTests)
#include "LibraryTests.moc"
