#include "Files.h"
#include "Schema.h"
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileSystemWatcher>
#include <QSignalBlocker>
#include <QStorageInfo>
#include <QTemporaryDir>
#include <QtTest>
#include <sqlite3.h>
#ifdef Q_OS_WIN
#include <windows.h>
#endif

#define FAILS(what, words) do { QString got; try { what; } catch (const BankError &e) { got = e.text; } QVERIFY2(got.contains(words), qPrintable("应该提示“" + QString(words) + "”，实际“" + got + "”")); } while (0)

class FilesTests : public QObject {
    Q_OBJECT
    std::unique_ptr<QTemporaryDir> dir;
    std::unique_ptr<Bank> bank;
    std::unique_ptr<Files> files;

    QString path(const QString &rel) const { return files->root() + "/" + rel; }
    static void write(const QString &path, const QByteArray &contents = "资料") {
        QFile f(path);
        if (!f.open(QFile::WriteOnly | QFile::Truncate) || f.write(contents) != contents.size()) fail("写不了测试文件：" + path);
    }
    qint64 idAt(const QString &path) const {
        for (const QJsonValue row : files->list()) if (row["path"].toString() == path) return row["id"].toInteger();
        fail("找不到测试资料：" + path);
    }
    qint64 question(const QString &stem, qint64 topic = 0) {
        return bank->save({{"subject", "数学"}, {"type_id", "judge"}, {"body", QJsonObject{{"kind", "judge"}, {"stem", stem}}},
            {"knowledge_points", topic ? QJsonArray{topic} : QJsonArray()}})["id"].toInteger();
    }
    void sql(const QString &path, const std::function<void(sqlite3 *)> &run) {
        sqlite3 *db = nullptr;
        const int code = sqlite3_open(path.toUtf8().constData(), &db);
        std::unique_ptr<sqlite3, decltype(&sqlite3_close)> close(db, sqlite3_close);
        if (code != SQLITE_OK) fail("打不开测试数据库");
        run(db);
    }
    void librarySql(const char *statement) {
        sql(bank->folder() + "/library.sqlite", [&](auto db) { execute(db, statement); });
    }

private slots:
    void init() {
        dir = std::make_unique<QTemporaryDir>();
        QVERIFY(dir->isValid());
        try {
            bank = std::make_unique<Bank>(dir->path() + "/题库");
            files = std::make_unique<Files>(*bank);
        } catch (const BankError &e) { QFAIL(qPrintable(e.text)); }
    }
    void cleanup() {
        Files::toTrash = [](const QString &) { return false; };
        files.reset();
        bank.reset();
        dir.reset();
    }
    void initTestCase() { Files::toTrash = [](const QString &) { return false; }; }

    void migrateSix() {
        const auto old = dir->path() + "/第六版";
        QVERIFY(QDir().mkdir(old));
        sql(old + "/library.sqlite", [](auto db) {
            for (int i = 0; i < 6; ++i) execute(db, migrations()[i]);
            execute(db, R"(PRAGMA user_version = 6;
                INSERT INTO questions (id, subject, type_id, body, uuid) VALUES
                    (5, '数学', 'judge', '{"kind":"judge","stem":"原题甲"}', '甲'),
                    (6, '数学', 'judge', '{"kind":"judge","stem":"原题乙"}', '乙'),
                    (7, '数学', 'judge', '{"kind":"judge","stem":"已删原题"}', '丙');
                UPDATE questions SET deleted_at = '2026-01-01' WHERE id = 7;
                INSERT INTO questions_fts (rowid, text) VALUES (5, '原 题 甲'), (6, '原 题 乙'), (7, '已 删 原 题');
                INSERT INTO documents (mode, file, hash, size, kind) VALUES ('copy', '原卷.pdf', '旧', 0, 'pdf');)");
        });
        QCOMPARE(Bank::version(old), 6);
        {
            Bank upgraded(old);
            QCOMPARE(upgraded.list({{"query", "原题"}}).size(), 2);
            QCOMPARE(upgraded.list({{"deleted", true}}), Bank::Ids{7});
            QCOMPARE(upgraded.question(5)["uuid"].toString(), "甲");
            QCOMPARE(upgraded.question(6)["body"].toObject()["stem"].toString(), "原题乙");
            Files materials(upgraded);
            write(materials.place("学案.wsd"));
            QCOMPARE(materials.scan()["added"].toArray().size(), 1);
        }
        QCOMPARE(Bank::version(old), int(migrations().size()));
        sql(old + "/library.sqlite", [](auto db) {
            Query q(db, "SELECT file, hash FROM documents");
            QVERIFY(q.next());
            QCOMPARE(q.text(0), "原卷.pdf");
            QCOMPARE(q.text(1), "旧");
        });
    }

    void readingCopies() {
        const auto source = dir->filePath("甲.docx"), another = dir->filePath("乙.docx");
        write(source, QByteArray(800000, 'a'));
        write(another, QByteArray(800000, 'b'));
        auto copy = [&](const QString &from, const QString &to, qint64 item, const Files::Progress &progress = {}) {
            return files->copyForReading(from, to, item, {}, {}, [](const auto &, const auto &) {}, progress);
        };
        const auto id = copy(source, "入库的卷子/期末/上/甲.docx", 1);
        QCOMPARE(files->file(id)["path"].toString(), "入库的卷子/期末/上/甲.docx");
        QCOMPARE(copy(source, "入库的卷子/另一个文件夹/重命名.docx", 2), id);
        QCOMPARE(files->list().size(), 1);
        bool began = false;
        QCOMPARE(copy(another, "入库的卷子/期末/上/乙.docx", 3, [&](qint64 done, qint64) {
            began |= done > 0;
            return !began;
        }), 0);
        QVERIFY(began);
        QCOMPARE(QDir(path("入库的卷子/期末/上")).entryList(QDir::Files | QDir::Hidden), QStringList{"甲.docx"});
        const auto renamed = copy(another, "入库的卷子/期末/上/甲.docx", 4);
        QCOMPARE(files->file(renamed)["path"].toString(), "入库的卷子/期末/上/甲 (2).docx");
        QCOMPARE(files->list().size(), 2);
    }

    void catalogue() {
        files->makeFolder({}, "10册");
        files->makeFolder({}, "2册");
        files->makeFolder("2册", "空");
        files->makeFolder("2册", "上");
        write(path("2册/函数😀.PDF"), "原卷");
        write(path("2册/上/三角函数.wsd"), "");
        write(path("10册/讲义.docx"), "Word 讲义");
        write(path("无后缀"), "无后缀");
        QCOMPARE(files->scan()["added"].toArray().size(), 4);
        const auto dirs = files->folders();
        QCOMPARE(dirs.size(), 5);
        QCOMPARE(dirs[0]["depth"].toInt(), 0);
        QCOMPARE(dirs[0]["files"].toInt(), 1);
        QCOMPARE(dirs[0]["total"].toInt(), 4);
        QCOMPARE(dirs[1]["path"].toString(), "2册");
        QCOMPARE(dirs[1]["files"].toInt(), 1);
        QCOMPARE(dirs[1]["total"].toInt(), 2);
        QCOMPARE(dirs[4]["path"].toString(), "10册");
        QCOMPARE(files->list({{"folder", "2册"}}).size(), 2);
        QCOMPARE(files->list({{"folder", "2册"}, {"deep", false}}).size(), 1);
        QCOMPARE(files->list({{"folder", ""}, {"deep", false}}).size(), 1);
        const auto t = bank->topicAt("数学", {"函数", "三角函数"}), parent = bank->topicAt("数学", {"函数"});
        const auto a = idAt("2册/函数😀.PDF"), b = idAt("2册/上/三角函数.wsd"), q = question("原来的题", t);
        QCOMPARE(files->file(b)["size"].toInteger(), 0);
        QCOMPARE(files->file(a)["kind"].toString(), "pdf");
        QCOMPARE(files->file(b)["kind"].toString(), "lesson");
        QCOMPARE(files->list({{"kind", "word"}}).size(), 1);
        QCOMPARE(files->guess(b).first(), t);
        const auto rev = bank->revision();
        files->setTopic({a, b}, t, true);
        QCOMPARE(bank->revision(), rev + 1);
        files->setTopic({b}, parent, true);
        files->setTag({a, b}, "  课堂  ", true);
        files->link(a, {q, q});
        files->link(b, {q});
        QCOMPARE(files->guess(a).first(), t);
        QCOMPARE(files->questionsFrom(a), Bank::Ids{q});
        QCOMPARE(files->sourcesOf(q).size(), 2);
        QCOMPARE(files->topicCounts()[QString::number(parent)].toInt(), 2);
        QCOMPARE(files->list({{"unclassified", true}}).size(), 2);
        QCOMPARE(files->list({{"topic", parent}, {"tag", "课堂"}, {"kind", "pdf"}}).size(), 1);
        QCOMPARE(files->list({{"query", "函数"}}).size(), 2);
        QVERIFY(files->needText().contains(a));
        QCOMPARE(files->needText(1).size(), 1);
        files->setText(a, "函数的定义域与 Bézier");
        files->setText(b, "");
        QVERIFY(!files->needText().contains(a));
        QVERIFY(files->file(b)["hasText"].toBool());
        QCOMPARE(files->list({{"query", "定义域 bez"}}).size(), 1);
        QCOMPARE(files->list({{"query", "函数 pdf"}}).size(), 1);
        QCOMPARE(files->list({{"sort", "size"}}).last()["id"].toInteger(), b);
        QCOMPARE(files->list({{"sort", "kind"}}).first()["id"].toInteger(), b);
        files->setTag({a, b}, "课堂", false);
        QVERIFY(files->list({{"tag", "课堂"}}).isEmpty());
        sql(bank->folder() + "/library.sqlite", [](auto db) {
            Query q(db, "SELECT 1 FROM material_tags WHERE tag = '课堂'");
            QVERIFY(!q.next());
        });
        bank->removeTopic(parent);
        QCOMPARE(files->list({{"unclassified", true}}).size(), 4);
        bank->remove({q});
        QVERIFY(bank->purge({q}).isEmpty());
        QVERIFY(files->questionsFrom(a).isEmpty());
        QVERIFY(files->sourcesOf(q).isEmpty());
    }

    void outsideChanges() {
        const auto topic = bank->topicAt("数学", {"函数"});
        const auto q = question("原题");
        QVERIFY(QDir().mkdir(path("下级")));
        write(path("甲.pdf"), "相同");
        write(path("乙.pdf"), "相同");
        write(path("丙.pdf"), "丙原来的内容");
        write(path("定期检查.txt"), "较短");
        files->scan();
        const auto a = idAt("甲.pdf"), b = idAt("乙.pdf"), c = idAt("丙.pdf"), d = idAt("定期检查.txt");
        files->setTopic({a}, topic, true);
        files->setTag({a}, "甲标签", true);
        files->setTag({b}, "乙标签", true);
        files->link(a, {q});
        files->link(c, {q});
        files->setText(a, "仍可搜到");
        files->setText(c, "要作废");
        files->setText(d, "按大小和时间判断");
        const auto oldTime = QFileInfo(path("定期检查.txt")).lastModified();
        write(path("定期检查.txt"), "更短");
        {
            QFile f(path("定期检查.txt"));
            QVERIFY(f.open(QFile::ReadWrite));
            QVERIFY(f.setFileTime(oldTime, QFileDevice::FileModificationTime));
        }
        const auto rev = bank->revision();
        QVERIFY(files->scan()["isSame"].toBool());
        QCOMPARE(bank->revision(), rev);
        QVERIFY(files->file(d)["hasText"].toBool());
        QVERIFY(QFile::rename(path("甲.pdf"), path("下级/甲改名.pdf")));
        QVERIFY(QFile::remove(path("丙.pdf")));
        write(path("丁.pdf"), "丁的新内容");
        write(path("定期检查.txt"), "明显改变了大小");
        const auto report = files->scan();
        QCOMPARE(report["moved"].toArray(), (QJsonArray{QJsonObject{{"id", a}, {"from", "甲.pdf"}, {"to", "下级/甲改名.pdf"}}}));
        QVERIFY(report["changed"].toArray().contains(d));
        QVERIFY(!files->file(d)["hasText"].toBool());
        QCOMPARE(files->file(a)["topics"].toArray(), QJsonArray{topic});
        QCOMPARE(files->file(b)["tags"].toArray(), QJsonArray{"乙标签"});
        QCOMPARE(files->file(a)["tags"].toArray(), QJsonArray{"甲标签"});
        QCOMPARE(files->list({{"query", "仍可搜"}}).size(), 1);
        QCOMPARE(files->questionsFrom(a), Bank::Ids{q});
        QCOMPARE(report["unsure"].toArray(), (QJsonArray{QJsonObject{{"id", c}, {"path", "丙.pdf"}, {"maybe", QJsonArray{"丁.pdf"}}}}));
        QCOMPARE(files->scan()["unsure"].toArray(), report["unsure"].toArray());
        QVERIFY(files->file(c)["isMissing"].toBool());
        QCOMPARE(files->list({{"query", "要作废"}}).size(), 0);
        files->setTag({idAt("丁.pdf")}, "新加的标签", true);
        files->settle(c, "丁.pdf");
        QCOMPARE(idAt("丁.pdf"), c);
        QCOMPARE(files->file(c)["tags"].toArray(), QJsonArray{"新加的标签"});
        QVERIFY(!files->file(c)["hasText"].toBool());
        QCOMPARE(files->questionsFrom(c), Bank::Ids{q});
        QVERIFY(files->scan()["unsure"].toArray().isEmpty());

        const auto saved = dir->path() + "/暂存目录";
        QVERIFY(QDir().rename(files->root(), saved));
        QCOMPARE(files->scan()["removed"].toArray().size(), 4);
        QVERIFY(QFileInfo(files->root()).isDir());
        QVERIFY(files->list().isEmpty());
        for (const QJsonValue source : files->sourcesOf(q)) QVERIFY(source["isMissing"].toBool());
        QVERIFY(QFile::copy(saved + "/乙.pdf", path("乙.pdf")));
        QVERIFY(QFile::copy(saved + "/下级/甲改名.pdf", path("甲重新下载.pdf")));
        files->scan();
        QCOMPARE(idAt("甲重新下载.pdf"), a);
        QCOMPARE(files->file(a)["tags"].toArray(), QJsonArray{"甲标签"});
    }

    void unsureAndCancel() {
        write(path("旧甲.txt"), "一模一样");
        write(path("旧乙.txt"), "一模一样");
        files->scan();
        const auto a = idAt("旧甲.txt"), b = idAt("旧乙.txt");
        files->setTag({a}, "甲", true);
        QVERIFY(QFile::rename(path("旧甲.txt"), path("新甲.txt")));
        QVERIFY(QFile::rename(path("旧乙.txt"), path("新乙.txt")));
        const auto rev = bank->revision();
        FAILS(files->scan([](qint64 done, qint64) { return done < 1; }), "已取消");
        QCOMPARE(bank->revision(), rev);
        QCOMPARE(files->list().size(), 2);
        const auto report = files->scan();
        QCOMPARE(report["removed"].toArray().size(), 2);
        QCOMPARE(report["added"].toArray().size(), 2);
        QVERIFY(report["moved"].toArray().isEmpty());
        QCOMPARE(report["unsure"].toArray().size(), 2);
        files->settle(a, {});
        QCOMPARE(files->scan()["unsure"].toArray().size(), 1);
        files->settle(b, "新乙.txt");
        QCOMPARE(idAt("新乙.txt"), b);
        QVERIFY(files->file(a)["isMissing"].toBool());
        QVERIFY(QFile::rename(path("新甲.txt"), path("旧甲.txt")));
        files->scan();
        QCOMPARE(idAt("旧甲.txt"), a);
        QCOMPARE(files->file(a)["tags"].toArray(), QJsonArray{"甲"});

        write(path("分两次.docx"), "原内容");
        files->scan();
        const auto later = idAt("分两次.docx");
        QVERIFY(QFile::remove(path("分两次.docx")));
        QVERIFY(files->scan()["unsure"].toArray().isEmpty());
        write(path("另一个名字.docx"), "新内容");
        QCOMPARE(files->scan()["unsure"].toArray(),
                 (QJsonArray{QJsonObject{{"id", later}, {"path", "分两次.docx"}, {"maybe", QJsonArray{"另一个名字.docx"}}}}));
        files->settle(later, "另一个名字.docx");
        QCOMPARE(idAt("另一个名字.docx"), later);
    }

    void namesAndLinks() {
        for (const auto &name : QStringList{"", " ", "a/b", "a\\b", "a:b", "a*b", "a?b", "a\"b", "<a", "a>", "a|b", "a.", "a ", "CON.txt", "nul", "COM¹", "LPT9.log", QString(256, 'x')})
            FAILS(files->makeFolder({}, name), "名称");
        FAILS(files->place(".."), "不能");
        FAILS(files->place("甲/../乙"), "不能");
        FAILS(files->place(path("乙")), "相对");
        FAILS(files->place("C:/乙"), "资料路径");
        FAILS(files->place("甲//乙"), "路径");
        const auto raw = QString("汉字Café😀").normalized(QString::NormalizationForm_D);
        QVERIFY(QDir().mkdir(path(raw)));
        write(path(raw + "/读我.TXT"));
        write(path("AbC.txt"));
        for (const auto &name : QStringList{".隐藏.txt", "~$表格.xls", "Thumbs.db", "desktop.INI", ".DS_Store", ".卷.pdf.icloud",
                                           "下载.part", "下载.crdownload", "下载.tmp", "快捷方式.lnk", "网站.url", "网站.webloc"}) write(path(name));
        QVERIFY(QDir().mkdir(path(".隐藏目录")));
        write(path(".隐藏目录/里面.txt"));
        const auto target = dir->path() + "/外面";
        QVERIFY(QDir().mkdir(target));
        write(target + "/原件.txt");
#ifndef Q_OS_WIN
        QVERIFY(QFile::link(target, path("跳到外面")));
        QVERIFY(QFile::link(files->root(), path("指回自己")));
        QVERIFY(QFile::link(target + "/原件.txt", path("文件链接.txt")));
        QVERIFY(QFile::link(target + "/不存在", path("坏链接.txt")));
        FAILS(files->place("跳到外面/原件.txt"), "链接");
        FAILS(files->place("坏链接.txt"), "链接");
#endif
        QCOMPARE(files->scan()["added"].toArray().size(), 2);
        QVERIFY(QFile::exists(files->place("汉字Café😀/读我.TXT")));
        const auto a = idAt("AbC.txt"), b = idAt("汉字Café😀/读我.TXT");
        QCOMPARE(files->rename(a, "ABC.txt"), "ABC.txt");
        QCOMPARE(files->file(a)["path"].toString(), "ABC.txt");
        QVERIFY(QDir(files->root()).entryList(QDir::Files).contains("ABC.txt"));
        QCOMPARE(files->renameFolder("汉字Café😀", "改名😀"), "改名😀");
        QCOMPARE(files->file(b)["path"].toString(), "改名😀/读我.TXT");
        FAILS(files->makeFolder({}, "abc.txt"), "同名");
        FAILS(files->makeFolder({}, ".临时"), "隐藏");
        FAILS(files->moveFolder("改名😀", "改名😀"), "自己");
        QVERIFY(QFile::exists(target + "/原件.txt"));
#ifndef Q_OS_WIN
        const auto backup = dir->path() + "/原资料";
        QVERIFY(QDir().rename(files->root(), backup));
        QVERIFY(QFile::link(target, files->root()));
        FAILS(files->scan(), "链接");
        FAILS(files->makeFolder({}, "不能建"), "链接");
        QVERIFY(!QFile::exists(target + "/不能建"));
#endif
    }

    void deepTree() {
        QString parent;
        for (int i = 0; i < 90; ++i) parent = files->makeFolder(parent, "层");
        write(files->place(parent + "/底.txt"), "");
        QCOMPARE(files->scan()["added"].toArray().size(), 1);
        QCOMPARE(files->folders().last()["depth"].toInt(), 90);
        QCOMPARE(files->folders().first()["total"].toInt(), 1);
        const auto id = idAt(parent + "/底.txt");
        files->makeFolder({}, "目标");
        QCOMPARE(files->moveFolder("层", "目标"), "目标/层");
        QCOMPARE(files->file(id)["path"].toString(), "目标/" + parent + "/底.txt");
        QString longPath;
        const int n =
#ifdef Q_OS_WIN
            132;
#else
            20;
#endif
        for (int i = 0; i < n; ++i) longPath += (i ? "/" : "") + QString(255, 'x');
        FAILS(files->place(longPath), "路径太长");
    }

    void copying() {
        const auto source = dir->path() + "/来源";
        QVERIFY(QDir().mkpath(source + "/一/空"));
        write(source + "/一/练习.txt", "新版本");
        write(source + "/一/都一样.txt", "一样");
        write(source + "/一/零😀.txt", "");
        write(source + "/一/半份.part");
        QVERIFY(QFile::setPermissions(source + "/一/练习.txt", QFile::ReadOwner));
        const auto oldTime = QFileInfo(source + "/一/练习.txt").lastModified();
        const auto into = files->makeFolder({}, "接收");
        files->makeFolder(into, "一");
        write(path(into + "/一/练习.txt"), "旧版本");
        write(path(into + "/一/都一样.txt"), "一样");
        const auto plan = files->measure({source + "/一"}, into);
        QCOMPARE(plan["files"].toInteger(), 2);
        QCOMPARE(plan["bytes"].toInteger(), QByteArray("新版本").size());
        QCOMPARE(plan["same"].toInteger(), 1);
        QCOMPARE(plan["renamed"].toInteger(), 1);
        QVERIFY(plan["free"].toInteger() > 0);
        QCOMPARE(plan["skipped"].toArray().size(), 2);
        const auto copied = files->copyIn({source + "/一"}, into);
        QCOMPARE(copied["added"].toArray().size(), 2);
        QVERIFY(!copied["isStopped"].toBool());
        QVERIFY(QFileInfo(path(into + "/一/空")).isDir());
        QCOMPARE(QFileInfo(path(into + "/一/练习 (2).txt")).lastModified(), oldTime);
        QVERIFY(QFileInfo(path(into + "/一/练习 (2).txt")).isWritable());
        QVERIFY(QFile::exists(source + "/一/练习.txt"));
        QCOMPARE(QFileInfo(path(into + "/一/零😀.txt")).size(), 0);
        FAILS(files->copyIn({path(into)}, {}), "请用移动");
        FAILS(files->measure({path(into + "/一/练习.txt")}, {}), "请用移动");
        FAILS(files->copyIn({bank->folder()}, into), "来源文件夹里面");

        write(source + "/先完成.txt", "已经写好了");
        const QByteArray big(1024 * 1024, '*');
        write(source + "/应取消.txt", big);
        const auto rev = bank->revision();
        const auto stopped = files->copyIn({source + "/先完成.txt", source + "/应取消.txt"}, {}, [&](qint64 done, qint64 total) {
            return done < total / 2;
        });
        QVERIFY(stopped["isStopped"].toBool());
        QCOMPARE(stopped["added"].toArray().size(), 1);
        QVERIFY(QFile::exists(path("先完成.txt")));
        QVERIFY(!QFile::exists(path("应取消.txt")));
        QVERIFY(QDir(files->root()).entryList({"*.tmp"}, QDir::Files | QDir::Hidden).isEmpty());
        QCOMPARE(bank->revision(), rev + 1);
        QVERIFY(QFile::exists(source + "/应取消.txt"));
    }

    void insufficientSpace() {
#ifdef Q_OS_WIN
        QSKIP("此处不在 Windows 上为测试分配大文件");
#else
        const auto spare = QStorageInfo(files->root()).bytesAvailable();
        QFile source(dir->path() + "/稀疏文件");
        QVERIFY(source.open(QFile::WriteOnly));
        if (!source.resize(spare + 64 * 1024 * 1024)) QSKIP("临时盘不支持这个大小的稀疏文件");
        source.close();
        const auto result = files->measure({source.fileName()}, {});
        QVERIFY(result["bytes"].toInteger() > result["free"].toInteger());
        FAILS(files->copyIn({source.fileName()}, {}), "空间不够");
        QVERIFY(files->list().isEmpty());
        QVERIFY(QDir(files->root()).entryList(QDir::Files | QDir::Hidden).isEmpty());
#endif
    }

    void noPermission() {
        const auto source = dir->path() + "/无权限.txt";
        write(source);
        if (!QFile::setPermissions(source, {})) QSKIP("临时盘不支持移除读权限");
        QFile readable(source);
        if (readable.open(QFile::ReadOnly)) QSKIP("当前账号还能读无权限文件");
        QCOMPARE(files->copyIn({source}, {})["skipped"].toArray().size(), 1);
        QVERIFY(QDir().rename(source, path("无权限.txt")));
        const auto rev = bank->revision();
        QCOMPARE(files->scan()["busy"].toArray(), QJsonArray{"无权限.txt"});
        QCOMPARE(bank->revision(), rev);
        write(path("别的.txt"));
        QCOMPARE(files->scan()["added"].toArray().size(), 1);
        QVERIFY(QFile::setPermissions(path("无权限.txt"), QFile::ReadOwner | QFile::WriteOwner));
        QCOMPARE(files->scan()["added"].toArray().size(), 1);
    }

    void diskThenDatabase() {
        write(path("旧.txt"), "保留关联");
        files->scan();
        const auto id = idAt("旧.txt");
        files->setTag({id}, "跟着走", true);
        librarySql("CREATE TRIGGER 测试写失败 BEFORE UPDATE ON material_files BEGIN SELECT RAISE(ABORT, '模拟数据库写失败'); END;");
        FAILS(files->rename(id, "新.txt"), "模拟数据库写失败");
        QVERIFY(QFile::exists(path("新.txt")));
        QCOMPARE(files->file(id)["path"].toString(), "旧.txt");
        librarySql("DROP TRIGGER 测试写失败");
        QCOMPARE(files->scan()["moved"].toArray().size(), 1);
        QCOMPARE(idAt("新.txt"), id);
        QCOMPARE(files->file(id)["tags"].toArray(), QJsonArray{"跟着走"});

        const auto src = dir->path() + "/外面.txt";
        write(src);
        librarySql("CREATE TRIGGER 测试插入失败 BEFORE INSERT ON material_files BEGIN SELECT RAISE(ABORT, '模拟插入失败'); END;");
        FAILS(files->copyIn({src}, {}), "模拟插入失败");
        QVERIFY(QFile::exists(path("外面.txt")));
        librarySql("DROP TRIGGER 测试插入失败");
        QCOMPARE(files->scan()["added"].toArray().size(), 1);
    }

    void movesAndTrash() {
        const auto dest = files->makeFolder({}, "放这");
        write(path("甲.pdf"), "相同");
        write(path("乙.pdf"), "相同");
        write(path(dest + "/甲.pdf"), "挡住移动");
        files->scan();
        const auto a = idAt("甲.pdf"), b = idAt("乙.pdf"), q = question("收进来的题");
        files->link(a, {q});
        files->setTag({b}, "别带走", true);
        FAILS(files->move({a}, dest), "同名");
        QCOMPARE(files->rename(a, "已改名.pdf"), "已改名.pdf");
        files->move({a, a}, dest);
        QCOMPARE(files->file(a)["path"].toString(), "放这/已改名.pdf");
        QCOMPARE(files->file(b)["tags"].toArray(), QJsonArray{"别带走"});
        FAILS(files->trash({a}), "废纸篓");
        QVERIFY(QFile::exists(path("放这/已改名.pdf")));
        FAILS(files->trashFolder({}), "整个");

        const auto trash = dir->path() + "/临时废纸篓";
        QVERIFY(QDir().mkdir(trash));
        Files::toTrash = [trash](const auto &from) { return QDir().rename(from, trash + "/" + QFileInfo(from).fileName()); };
        files->trash({a});
        QVERIFY(files->sourcesOf(q).at(0)["isMissing"].toBool());
        QCOMPARE(bank->question(q)["id"].toInteger(), q);
        QVERIFY(QFile::rename(trash + "/已改名.pdf", path("放这/已改名.pdf")));
        QCOMPARE(files->scan()["added"].toArray().size(), 1);
        QCOMPARE(idAt("放这/已改名.pdf"), a);
        files->trashFolder(dest);
        QVERIFY(!QFileInfo(path(dest)).exists());
        QCOMPARE(files->list().size(), 1);
        QVERIFY(files->sourcesOf(q).at(0)["isMissing"].toBool());
    }

    void watcher() {
#ifdef Q_OS_WIN
        if (GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version")) QSKIP("Mac 上的 Wine 没给线程编号，Qt 监视文件用的后台线程会认错");
#endif
#ifdef Q_OS_WIN
        constexpr bool isWhole = true;   // 整个资料文件夹一起管，不逐个登记
#else
        constexpr bool isWhole = false;
#endif
        FileWatch watch(files->root());
        QSignalSpy spy(&watch, &FileWatch::changed);
        const auto watcher = watch.findChild<QFileSystemWatcher *>();
        QVERIFY(watcher);
        QSignalSpy native(watcher, &QFileSystemWatcher::directoryChanged);
        write(path("甲.txt"));
        QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 1, 6500);
        qInfo("本机实际目录改动收到 %lld 个 Qt 原生通知", qint64(native.size()));

        write(path("乙.txt"));
        QVERIFY(QDir().mkdir(path("新目录")));
        for (int i = 0; i < 3; ++i)
            QVERIFY(QMetaObject::invokeMethod(watcher, "directoryChanged", Q_ARG(QString, files->root())));
        QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 2, 8000);
        QTest::qWait(400);
        QCOMPARE(spy.size(), 2);
        QVERIFY(isWhole || watcher->directories().contains(path("新目录")));
        write(path("新目录/里面.txt"));
        QVERIFY(QMetaObject::invokeMethod(watcher, "directoryChanged", Q_ARG(QString, path("新目录"))));
        QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 3, 8000);
        write(path("新目录/里面.txt"), "写在同一个文件里");
        QVERIFY(QMetaObject::invokeMethod(watcher, "fileChanged", Q_ARG(QString, path("新目录/里面.txt"))));
        QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 4, 8000);

        {
            const QSignalBlocker silent(watcher);
            write(path("新目录/靠定时器发现.txt"));
            QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 5, 6500);
        }
        QVERIFY(isWhole || watcher->directories().contains(path("新目录")));

        QVERIFY(QDir().rename(files->root(), dir->path() + "/暂放"));
        const auto above = QFileInfo(files->root()).absolutePath();
        QVERIFY(QMetaObject::invokeMethod(watcher, "directoryChanged", Q_ARG(QString, above)));
        QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 6, 8000);
        files->scan();
        QVERIFY(QMetaObject::invokeMethod(watcher, "directoryChanged", Q_ARG(QString, above)));
        QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 7, 8000);
        write(path("重建后.txt"));
        QVERIFY(QMetaObject::invokeMethod(watcher, "directoryChanged", Q_ARG(QString, files->root())));
        QTRY_COMPARE_WITH_TIMEOUT(spy.size(), 8, 8000);
    }

    /// 数据库丢了，文件一个不少
    void libraryLost() {
        const auto folder = bank->folder();
        for (int i = 0; i < 3; ++i) QVERIFY(QDir().mkpath(path(QString("甲/乙%1").arg(i))));
        for (int i = 0; i < 30; ++i) write(path(QString("甲/乙%1/学案 %2.txt").arg(i % 3).arg(i)), QByteArray::number(i));
        QCOMPARE(files->scan()["added"].toArray().size(), 30);
        files.reset();
        bank.reset();
        for (auto name : {"library.sqlite", "library.sqlite-wal", "library.sqlite-shm"}) QFile::remove(folder + "/" + name);
        bank = std::make_unique<Bank>(folder);
        files = std::make_unique<Files>(*bank);
        QCOMPARE(files->scan()["added"].toArray().size(), 30);
        QCOMPARE(files->list().size(), 30);
    }

    void large() {
        for (int i = 0; i < 10000; ++i) write(path(QString("练习%1.txt").arg(i)), QByteArray::number(i));
        QElapsedTimer timer;
        timer.start();
        const auto first = files->scan();
        const auto initial = timer.restart();
        const auto again = files->scan();
        const auto unchanged = timer.elapsed();
        qInfo("一万个资料文件：首次扫描 %lld 毫秒，无变更扫描 %lld 毫秒", initial, unchanged);
        QCOMPARE(first["added"].toArray().size(), 10000);
        QVERIFY(again["isSame"].toBool());
        // Wine 里读文件慢得多，只防卡死
#ifdef Q_OS_WIN
        QVERIFY(initial < 60000 && unchanged < 10000);
#else
        QVERIFY(initial < 10000 && unchanged < 1000);
#endif
    }
};

QTEST_GUILESS_MAIN(FilesTests)
#include "FilesTests.moc"
