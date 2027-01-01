#include "Imports.h"
#include "Schema.h"
#include <QDir>
#include <QFile>
#include <QProcess>
#include <QRandomGenerator>
#include <QTemporaryDir>
#include <QtTest>
#include <cstdlib>
#include <sqlite3.h>

#define FAILS(what, words) do { QString got; try { what; } catch (const BankError &e) { got = e.text; } \
    QVERIFY2(got.contains(words), qPrintable("应该提示“" + QString(words) + "”，实际“" + got + "”")); } while (0)

namespace {
QJsonObject question(const QString &stem, const QString &type = "solution", QJsonObject body = {}) {
    body["kind"] = type == "single_choice" ? "choice" : type;
    body["stem"] = stem;
    return {{"subject", "数学"}, {"type_id", type}, {"body", body}};
}
QJsonObject recognized(const QJsonObject &question, const QJsonObject &layout = {}) {
    return {{"question", question}, {"layout", layout}};
}
QJsonObject text(const QString &stem, bool goesOn = false) {
    return recognized(question(stem), {{"goesOn", goesOn}});
}
QJsonObject content(const QJsonObject &draft) { return draft["question"]["body"].toObject(); }
QJsonObject layout(const QJsonObject &draft) { return draft["layout"].toObject(); }
QString stem(const QJsonValue &draft) { return draft["question"]["body"]["stem"].toString(); }
QJsonObject region(int page, double top, double bottom) {
    return {{"page", page}, {"rect", QJsonArray{0.1, top, 0.9, bottom}}};
}
QJsonObject frame(const QJsonArray &path, int page, double top, double bottom) {
    auto box = region(page, top, bottom);
    box["path"] = path;
    return box;
}
QJsonObject figure(const QString &asset) { return {{"asset", asset}}; }
void sql(const QString &path, const std::function<void(sqlite3 *)> &run) {
    sqlite3 *db = nullptr;
    const auto code = sqlite3_open(path.toUtf8().constData(), &db);
    std::unique_ptr<sqlite3, decltype(&sqlite3_close)> close(db, sqlite3_close);
    if (code != SQLITE_OK) fail("打不开测试数据库");
    run(db);
}
}

class ImportsTests : public QObject {
    Q_OBJECT
    std::unique_ptr<QTemporaryDir> dir;
    std::unique_ptr<Bank> bank;
    std::unique_ptr<Files> files;
    std::unique_ptr<Imports> imports;
    QString folder() const { return dir->path() + "/题库"; }
    void open() {
        bank = std::make_unique<Bank>(folder());
        files = std::make_unique<Files>(*bank);
        imports = std::make_unique<Imports>(*bank, *files);
    }
    void close() {
        imports.reset();
        files.reset();
        bank.reset();
    }
    qint64 material(const QString &name = "试卷.pdf") {
        QFile file(files->place(name));
        const auto bytes = name.toUtf8();
        if (!file.open(QFile::WriteOnly) || file.write(bytes) != bytes.size()) fail("写不了测试试卷");
        file.close();
        return files->scan()["added"].toArray().at(0).toInteger();
    }
    qint64 at(qint64 job, int i) const { return imports->drafts(job).at(i)["id"].toInteger(); }
    QJsonObject page(qint64 job, int i) const { return imports->pages(job).at(i - 1).toObject(); }
private slots:
    void init() {
        dir = std::make_unique<QTemporaryDir>();
        QVERIFY(dir->isValid());
        open();
    }
    void cleanup() { close(); dir.reset(); }

    void migrate() {
        for (const int version : {6, 7}) {
            const auto old = dir->path() + QString("/第%1版").arg(version);
            QVERIFY(QDir().mkdir(old));
            sql(old + "/library.sqlite", [&](auto db) {
                for (int i = 0; i < version; ++i) execute(db, migrations()[i]);
                execute(db, QString("PRAGMA user_version = %1").arg(version).toLatin1());
                execute(db, R"(INSERT INTO documents (id, file, hash, size, kind) VALUES (2, '原卷.pdf', '原版', 0, 'pdf');
                    INSERT INTO import_pages (document_id, page, status) VALUES (2, 1, 'done');
                    INSERT INTO import_drafts (document_id, page, idx, question) VALUES (2, 1, 0, '{"旧草稿":true}');
                    INSERT INTO questions (id, subject, type_id, body) VALUES (12, '数学', 'judge', '{"kind":"judge","stem":"旧题"}');)");
                if (version == 7) execute(db, "INSERT INTO material_files(id, path, size, modified, hash, kind) VALUES (9, '原卷.pdf', 1, 0, X'01', 'pdf')");
            });
            QCOMPARE(Bank::version(old), version);
            {
                Bank upgraded(old);
                Files materials(upgraded);
                Imports reading(upgraded, materials);
                QCOMPARE(reading.list().size(), 0);
                QCOMPARE(upgraded.similar(question("旧题", "judge")).at(0)["id"].toInteger(), 12);
                if (version == 7) QCOMPARE(reading.job(reading.start(9, 1))["file"].toInteger(), 9);
            }
            QCOMPARE(Bank::version(old), int(migrations().size()));
            sql(old + "/library.sqlite", [](auto db) {
                Query q(db, "SELECT f.hash, p.status, d.question FROM documents f JOIN import_pages p ON p.document_id = f.id "
                            "JOIN import_drafts d ON d.document_id = f.id");
                QVERIFY(q.next());
                QCOMPARE(q.text(0), "原版");
                QCOMPARE(q.text(1), "done");
                QCOMPARE(q.text(2), "{\"旧草稿\":true}");
                QVERIFY(!q.next());
            });
        }
    }

    void migrateHelp() {
        const auto old = dir->path() + "/第八版";
        QVERIFY(QDir().mkdir(old));
        sql(old + "/library.sqlite", [](auto db) {
            for (int i = 0; i < 8; ++i) execute(db, migrations()[i]);
            execute(db, R"(PRAGMA user_version = 8;
                INSERT INTO material_files(id, path, size, modified, hash, kind) VALUES (9, '原卷.pdf', 1, 0, X'01', 'pdf');
                INSERT INTO reading_jobs(id, file_id, defaults) VALUES (1, 9, '{"reading":{"isCareful":false}}');
                INSERT INTO reading_pages(job_id, page, status) VALUES (1, 1, 'done');
                INSERT INTO reading_drafts(id, job_id, page, idx, question, layout, members)
                    VALUES (1, 1, 1, 0, '{"type_id":"solution","body":{"kind":"solution","stem":"旧草稿"}}', '{}', '[]');)");
        });
        QCOMPARE(Bank::version(old), 8);
        {
            Bank upgraded(old);
            Files materials(upgraded);
            Imports reading(upgraded, materials);
            QCOMPARE(stem(reading.draft(1)), "旧草稿");
            QVERIFY(!reading.defaults(1).value("reading")["isCareful"].toBool(true));
            QCOMPARE(reading.defaults(1).value("reading")["solves"], QJsonValue(false));
            QCOMPARE(reading.defaults(1).value("reading")["redraws"], QJsonValue(false));
            QVERIFY(reading.helps(4).isEmpty());
        }
        QCOMPARE(Bank::version(old), int(migrations().size()));
    }

    void abruptHelpExit() {
        const auto job = imports->start(material(), 1);
        imports->store({job, 1}, {text("已经写完"), text("写到一半")});
        imports->setDefaults(job, {{"reading", QJsonObject{{"solves", true}}}});
        auto first = imports->helps(1).first();
        imports->setHelping(first);
        imports->helped(first, {{"solution", "完整解析"}});
        const auto second = at(job, 1);
        close();
        QProcess child;
        child.setWorkingDirectory(dir->path());
        child.start(QCoreApplication::applicationFilePath(), {"--帮手中途退出", folder()});
        QVERIFY(child.waitForFinished());
        QCOMPARE(child.exitStatus(), QProcess::NormalExit);
        QCOMPARE(child.exitCode(), 0);
        open();
        QCOMPARE(content(imports->draft(first.draft))["solution"].toString(), "完整解析");
        QCOMPARE(imports->draft(first.draft).value("help")["solve"]["status"].toString(), "done");
        QCOMPARE(imports->draft(second).value("help")["solve"]["status"].toString(), "waiting");
        auto next = imports->helps(1).first();
        QCOMPARE(next.draft, second);
        imports->setHelping(next);
        imports->helped(next, {{"solution", "接着写完"}});
        QCOMPARE(content(imports->draft(second))["solution"].toString(), "接着写完");
    }

    void progressAndRecovery() {
        const auto file = material();
        auto rev = bank->revision();
        const auto job = imports->start(file, 4);
        QCOMPARE(bank->revision(), ++rev);
        QCOMPARE(imports->start(file, 12), job);
        QCOMPARE(bank->revision(), rev);
        const auto empty = imports->start(material("空卷.pdf"), 0);
        rev = bank->revision();
        QCOMPARE(imports->pages(empty).size(), 0);
        QCOMPARE(imports->drafts(empty).size(), 0);
        QCOMPARE(imports->list().at(0)["id"].toInteger(), empty);
        QCOMPARE(imports->waiting(2).at(0).job, job);
        QCOMPARE(imports->waiting(2).at(1).page, 2);
        QVERIFY(imports->waiting(0).isEmpty());
        FAILS(imports->start(file, -1), "页数");
        FAILS(imports->start(999, 1), "资料");
        FAILS(imports->job(999), "卷子");
        FAILS(imports->pages(999), "卷子");
        FAILS(imports->setReading({999, 1}), "卷子");
        FAILS(imports->store({job, 0}, {}), "页码");
        FAILS(imports->retry({job, 5}), "页码");
        imports->setPaused(job, true);
        QCOMPARE(bank->revision(), ++rev);
        QVERIFY(imports->waiting(4).isEmpty());
        FAILS(imports->setReading({job, 1}), "暂停");
        imports->setPaused(job, false);
        QCOMPARE(bank->revision(), ++rev);
        imports->setReading({job, 1});
        QCOMPARE(bank->revision(), ++rev);
        QCOMPARE(page(job, 1)["status"].toString(), "reading");
        {
            Bank parallel(folder());
            Files materials(parallel);
            Imports reading(parallel, materials);
            QCOMPARE(reading.pages(job).at(0)["status"].toString(), "reading");
        }
        imports->fail({job, 2}, "识别不清");
        QCOMPARE(bank->revision(), ++rev);
        QCOMPARE(page(job, 2)["error"].toString(), "识别不清");
        imports->skipPage({job, 3});
        QCOMPARE(bank->revision(), ++rev);
        QCOMPARE(page(job, 3)["status"].toString(), "empty");
        FAILS(imports->store({job, 3}, {text("迟到的结果")}), "已跳过");
        imports->store({job, 4}, {text("末页")});
        QCOMPARE(bank->revision(), ++rev);
        imports->retry({job, 2});
        QCOMPARE(bank->revision(), ++rev);
        QCOMPARE(page(job, 2)["error"].toString(), "");
        imports->setPaused(job, true);
        const auto last = at(job, 0);
        close();
        open();
        QCOMPARE(page(job, 1)["status"].toString(), "waiting");
        QCOMPARE(page(job, 4)["status"].toString(), "done");
        QCOMPARE(at(job, 0), last);
        QVERIFY(imports->job(job)["isPaused"].toBool());
        imports->setPaused(job, false);
        QCOMPARE(imports->waiting(20).size(), 2);
        QCOMPARE(imports->waiting(20).first().page, 1);
        rev = bank->revision();
        imports->remove(job);
        QCOMPARE(bank->revision(), rev + 1);
        FAILS(imports->draft(last), "草稿");
        FAILS(imports->remove(job), "卷子");
        const auto again = imports->start(file, 1);
        QVERIFY(again != job);
        QVERIFY(imports->drafts(again).isEmpty());
        QCOMPARE(imports->waiting(2).first().job, again);
    }

    void abruptExit() {
        const auto job = imports->start(material(), 2);
        imports->store({job, 1}, {text("已完整存下")});
        const auto first = at(job, 0);
        close();
        QProcess child;
        child.setWorkingDirectory(dir->path());
        child.start(QCoreApplication::applicationFilePath(), {"--中途退出", folder(), QString::number(job)});
        QVERIFY(child.waitForFinished());
        QCOMPARE(child.exitStatus(), QProcess::NormalExit);
        QCOMPARE(child.exitCode(), 0);
        open();
        QCOMPARE(page(job, 1)["status"].toString(), "done");
        QCOMPARE(page(job, 2)["status"].toString(), "waiting");
        QCOMPARE(stem(imports->draft(first)), "已完整存下");
    }

    void materialIdentity() {
        const auto file = material();
        const auto job = imports->start(file, 2);
        imports->store({job, 1}, {text("原题")});
        const auto draft = at(job, 0);
        const auto name = files->rename(file, "已改名.pdf");
        const auto folder = files->makeFolder({}, "归档");
        files->move({file}, folder);
        QCOMPARE(imports->job(job)["path"].toString(), folder + "/" + name);
        QCOMPARE(imports->start(file, 2), job);
        const auto away = dir->path() + "/暂存.pdf";
        const auto live = files->place(folder + "/" + name);
        QVERIFY(QFile::rename(live, away));
        files->scan();
        QVERIFY(imports->job(job)["isMissing"].toBool());
        QVERIFY(imports->waiting(5).isEmpty());
        FAILS(imports->setReading({job, 2}), "找不到");
        FAILS(imports->store({job, 2}, {}), "找不到");
        QCOMPARE(stem(imports->draft(draft)), "原题");
        QVERIFY(QFile::rename(away, files->place("新位置.pdf")));
        files->scan();
        QCOMPARE(imports->job(job)["path"].toString(), "新位置.pdf");
        QCOMPARE(imports->waiting(5).first().page, 2);
        QCOMPARE(at(job, 0), draft);
    }

    void continuation() {
        const auto job = imports->start(material(), 6);
        imports->store({job, 5}, {text("第三段", true), text("下一题")});
        imports->store({job, 3}, {text("第二段", true)});
        imports->skipPage({job, 4});
        QCOMPARE(stem(imports->drafts(job).at(0)), "第二段\n\n第三段");
        imports->store({job, 1}, {text("前面一题"), text("第一段")});
        QCOMPARE(imports->drafts(job).size(), 4);
        imports->store({job, 2}, {});
        auto drafts = imports->drafts(job);
        QCOMPARE(drafts.size(), 3);
        QCOMPARE(stem(drafts.at(1)), "第一段\n\n第二段\n\n第三段");
        const auto second = at(job, 1), other = at(job, 2);
        imports->retry({job, 1});
        imports->store({job, 1}, {text("重读前面一题"), text("重读第一段")});
        QCOMPARE(at(job, 1), second);
        QCOMPARE(stem(imports->draft(second)), "重读第一段\n\n第二段\n\n第三段");
        imports->change(second, question("老师改过"), {});
        imports->skip({other});
        imports->store({job, 1}, {text("再重读前面一题"), text("不能冲掉老师的修改")});
        imports->store({job, 5}, {text("已合并片段的新结果", true), text("不能冲掉已跳过")});
        imports->store({job, 6}, {text("等待校对的续页", true)});
        QCOMPARE(stem(imports->draft(second)), "老师改过");
        QCOMPARE(stem(imports->draft(other)), "下一题");
        QCOMPARE(stem(imports->drafts(job).last()), "等待校对的续页");
        QCOMPARE(imports->drafts(job).size(), 4);
        const auto accepted = imports->accept({second}).first();
        imports->store({job, 1}, {});
        QCOMPARE(imports->draft(second)["saved"].toInteger(), accepted);
    }

    void reviewedNumberMoves() {
        const auto job = imports->start(material(), 1);
        auto numbered = [](const QString &stem, int number) {
            auto q = question(stem);
            q["source_number"] = number;
            return recognized(q);
        };
        imports->store({job, 1}, {numbered("第二题", 2), numbered("第四题", 4)});
        const auto first = at(job, 0);
        imports->change(first, question("已改第二题"), {});
        imports->store({job, 1}, {numbered("新见第一题", 1), numbered("重读第二题", 2), numbered("重读第四题", 4)});
        QCOMPARE(at(job, 1), first);
        QCOMPARE(stem(imports->drafts(job).at(0)), "新见第一题");
        QCOMPARE(stem(imports->drafts(job).at(1)), "已改第二题");
        QCOMPARE(stem(imports->drafts(job).at(2)), "重读第四题");
        const auto another = at(job, 0);
        imports->skip({another});
        imports->store({job, 1}, {numbered("重读第二题", 2), numbered("重读第一题", 1), numbered("重读第四题", 4)});
        QCOMPARE(at(job, 0), first);
        QCOMPARE(at(job, 1), another);
        QCOMPARE(imports->drafts(job).size(), 3);
    }

    void mergeAndSplit() {
        const auto job = imports->start(material(), 1);
        const QJsonArray opts{QJsonObject{{"label", "A"}, {"text", "第一个"}, {"figure", "选项图"}},
                              QJsonObject{{"label", "B"}, {"text", "第二个"}}};
        auto a = question("题干上半段", "solution", {{"figures", QJsonArray{figure("上图")}}});
        auto b = question("题干下半段", "single_choice", {{"options", opts}, {"answer", QJsonArray{"A"}},
                          {"figures", QJsonArray{figure("下图"), figure("位置不明的图")}}});
        imports->store({job, 1}, {
            recognized(a, {{"regions", QJsonArray{region(1, 0.1, 0.4)}}, {"figures", QJsonArray{frame({"figures", 0}, 1, 0.2, 0.3)}}}),
            recognized(b, {{"regions", QJsonArray{region(1, 0.6, 0.9)}},
                {"figures", QJsonArray{frame({"figures", 0}, 1, 0.7, 0.8), frame({"options", 0, "figure"}, 1, 0.8, 0.9)}}})});
        const auto id = at(job, 0);
        auto rev = bank->revision();
        imports->joinPrevious(at(job, 1));
        QCOMPARE(bank->revision(), ++rev);
        const auto joined = imports->draft(id);
        QCOMPARE(stem(joined), "题干上半段\n\n题干下半段");
        QCOMPARE(joined["question"]["type_id"].toString(), "single_choice");
        QCOMPARE(joined["question"]["body"]["options"].toArray(), opts);
        QCOMPARE(joined["layout"]["figures"].toArray().at(1)["path"].toArray(), (QJsonArray{"figures", 1}));
        const auto child = imports->split(id, -1, 6);
        QCOMPARE(bank->revision(), ++rev);
        QCOMPARE(stem(imports->draft(child)), "题干下半段");
        QCOMPARE(content(imports->draft(id))["figures"].toArray().size(), 2);
        QCOMPARE(layout(imports->draft(child))["figures"].toArray().at(0)["path"].toArray(), (QJsonArray{"figures", 0}));
        QCOMPARE(layout(imports->draft(child))["figures"].toArray().at(1)["path"].toArray(), (QJsonArray{"options", 0, "figure"}));
        imports->joinPrevious(child);
        QCOMPARE(stem(imports->draft(id)), stem(joined));
        const auto other = imports->split(id, -1, 6);
        QCOMPARE(stem(imports->draft(other)), "题干下半段");
        FAILS(imports->split(id, -1, 0), "题干中间");
        FAILS(imports->joinPrevious(id), "前面没有题");
    }

    void partsAndBlanks() {
        const auto job = imports->start(material(), 3);
        const auto p = [](const QString &stem) { return QJsonObject{{"stem", stem}, {"figures", QJsonArray{figure(stem)}}}; };
        imports->store({job, 1}, {
            recognized(question("题干", "solution", {{"parts", QJsonArray{p("第一问")}}}),
                       {{"figures", QJsonArray{frame({"parts", 0, "figures", 0}, 1, 0.2, 0.3)}}}),
            recognized(question("", "solution", {{"parts", QJsonArray{p("第二问")}}}),
                       {{"figures", QJsonArray{frame({"parts", 0, "figures", 0}, 1, 0.7, 0.8)}}})});
        const auto first = at(job, 0);
        imports->joinPrevious(at(job, 1));
        QCOMPARE(layout(imports->draft(first))["figures"].toArray().at(1)["path"].toArray(), (QJsonArray{"parts", 1, "figures", 0}));
        const auto other = imports->split(first, 1, -1);
        QCOMPARE(layout(imports->draft(other))["figures"].toArray().at(0)["path"].toArray(), (QJsonArray{"parts", 0, "figures", 0}));
        QCOMPARE(content(imports->draft(other))["parts"].toArray().at(0)["stem"].toString(), "第二问");

        const QJsonObject one{{"answer", "甲"}}, two{{"answer", "乙"}};
        imports->store({job, 3}, {recognized(question("下{{blank:1}}", "fill", {{"blanks", QJsonArray{two}}}), {{"goesOn", true}})});
        imports->store({job, 2}, {recognized(question("上{{blank:1}}", "fill", {{"blanks", QJsonArray{one}}}))});
        const auto blank = at(job, 2);
        QCOMPARE(stem(imports->draft(blank)), "上{{blank:1}}\n\n下{{blank:2}}");
        QCOMPARE(content(imports->draft(blank))["blanks"].toArray(), (QJsonArray{one, two}));
        const auto rev = bank->revision();
        FAILS(imports->split(blank, -1, 4), "填空标记");
        QCOMPARE(bank->revision(), rev);
        const auto tail = imports->split(blank, -1, 12);
        QCOMPARE(stem(imports->draft(tail)), "下{{blank:1}}");
        QCOMPARE(content(imports->draft(tail))["blanks"].toArray(), QJsonArray{two});
        imports->joinPrevious(tail);
        QCOMPARE(stem(imports->draft(blank)), "上{{blank:1}}\n\n下{{blank:2}}");
    }

    void acceptanceAndRollback() {
        const auto file = material(), job = imports->start(file, 2);
        const auto topic = bank->addTopic("数学", 0, "知识点");
        auto q = question("待入库");
        q.remove("subject");
        q["source_number"] = "12（2）";
        const auto rev = bank->revision();
        imports->setDefaults(job, {{"subject", "数学"}, {"grade", "高一"}, {"topics", QJsonArray{topic}}, {"tags", QJsonArray{"原卷"}}});
        QCOMPARE(bank->revision(), rev + 1);
        imports->setDefaults(job, {{"source_year", 2024}, {"source_exam", "月考"}});
        QCOMPARE(imports->defaults(job)["grade"].toString(), "高一");
        imports->store({job, 1}, {recognized(q), recognized(question("选项缺失", "single_choice"))});
        const auto first = at(job, 0), bad = at(job, 1);
        const auto draftRev = bank->revision();
        FAILS(imports->accept({first, bad}), "选项");
        QCOMPARE(bank->revision(), draftRev);
        QVERIFY(bank->list().isEmpty());
        QVERIFY(files->questionsFrom(file).isEmpty());
        QCOMPARE(imports->draft(first)["status"].toString(), "waiting");
        FAILS(imports->joinPrevious(bad), "选项");
        const auto before = imports->drafts(job);
        FAILS(imports->store({job, 2}, {recognized(question("空缺", "fill"), {{"goesOn", true}})}), "结构");
        QCOMPARE(imports->drafts(job), before);
        QCOMPARE(page(job, 2)["status"].toString(), "waiting");
        QCOMPARE(bank->revision(), draftRev);
        const auto ids = imports->accept({first, first});
        QCOMPARE(ids, (Imports::Ids{ids.first(), ids.first()}));
        QCOMPARE(bank->revision(), draftRev + 1);
        const auto accepted = bank->question(ids.first());
        QCOMPARE(accepted["source_number"].toString(), "12（2）");
        QCOMPARE(accepted["source_year"].toInt(), 2024);
        QCOMPARE(accepted["knowledge_points"].toArray(), QJsonArray{topic});
        QCOMPARE(accepted["origin"].toString(), "recognized");
        QCOMPARE(files->questionsFrom(file), Imports::Ids{ids.first()});
        QCOMPARE(imports->accept({first}), Imports::Ids{ids.first()});
        QCOMPARE(bank->revision(), draftRev + 1);
        imports->reopen({first});
        QCOMPARE(bank->question(ids.first()), accepted);
        imports->change(first, question("改完再入库"), {});
        QCOMPARE(imports->accept({first}), Imports::Ids{ids.first()});
        QCOMPARE(bank->list().size(), 1);
        QCOMPARE(bank->question(ids.first())["source_number"].toString(), "12（2）");
        imports->skip({bad});
        imports->reopen({bad});
        QCOMPARE(imports->draft(bad)["status"].toString(), "waiting");
        imports->remove(job);
        QCOMPARE(bank->list().size(), 1);
        QCOMPARE(files->questionsFrom(file), Imports::Ids{ids.first()});
    }

    /// 一个 PDF 里订着几份作业：按卷头分开收成卷，大题、题号照原卷排，分几次入库也一样
    void gathering() {
        const auto job = imports->start(material(), 2);
        auto one = [&](const QString &stem, const char *exam, int number, const QString &section) { auto q = question(stem); q["source_exam"] = exam; q["source_number"] = QString::number(number); return recognized(q, {{"section", section}}); };
        imports->store({job, 1}, {one("甲", "作业 No.01", 1, "一、填空题（每题 4 分）"), one("乙", "作业 No.01", 2, "填空题"), one("丙", "作业 No.01", 13, "二、选择题"), one("丁", "作业 No.01", 17, "")});
        imports->store({job, 2}, {one("戊", "作业 No.02", 1, "填空题")});
        const Imports::Ids all{at(job, 0), at(job, 1), at(job, 2), at(job, 3), at(job, 4)};
        QVERIFY(imports->gather(all).isEmpty()); // 还没入库的不算
        imports->accept({all[1], all[3]});
        const auto first = imports->gather({all[1], all[3]});
        QCOMPARE(first.size(), 1);
        imports->accept({all[0], all[2], all[4]});
        const auto both = imports->gather(all);
        QCOMPARE(both.size(), 2);
        QCOMPARE(both[0], first[0]);
        const auto paper = bank->paper(both[0]);
        QCOMPARE(paper["title"].toString(), "作业 No.01");
        QCOMPARE(paper["kind"].toString(), "collected");
        QStringList shape;
        for (const QJsonValue s : paper["sections"].toArray()) { QStringList items; for (const QJsonValue i : s["items"].toArray()) items << bank->question(i["question_id"].toInteger())["source_number"].toString(); shape << s["title"].toString() + "：" + items.join(" "); }
        QCOMPARE(shape.size(), 3);
        QCOMPARE(shape[0], "填空题：1 2");
        QCOMPARE(shape[1], "选择题：13");
        QVERIFY(shape[2].endsWith("：17"));
        const auto rev = bank->paper(both[0]);
        imports->gather(all);
        QCOMPARE(bank->paper(both[0]), rev); // 再收一遍不重复
    }

    /// 题库里已经有的那道，不再存第二份
    void reusing() {
        const auto known = bank->save(question("求 35 个盒子里的苹果总数"))["id"].toInteger();
        const auto file = material(), job = imports->start(file, 1);
        imports->store({job, 1}, {text("求 35 个盒子里的苹果总数")});
        imports->reuse(at(job, 0), known);
        QCOMPARE(bank->list().size(), 1);
        QCOMPARE(imports->draft(at(job, 0))["saved"].toInteger(), known);
        QCOMPARE(files->questionsFrom(file), Imports::Ids{known});
        FAILS(imports->reuse(at(job, 0), 999999), "");
    }

    void batchAfterExit() {
        const auto source = dir->filePath("上册.docx"), second = dir->filePath("下册.docx");
        for (const auto &path : {source, second}) {
            QFile f(path);
            QVERIFY(f.open(QFile::WriteOnly));
            QCOMPARE(f.write(path.toUtf8()), path.toUtf8().size());
        }
        const QJsonArray items{
            QJsonObject{{"sources", QJsonArray{source}}, {"target", "入库的卷子/教材/上册.docx"}},
            QJsonObject{{"sources", QJsonArray{second}}, {"target", "入库的卷子/教材/下册.docx"}}
        };
        const auto batch = imports->startBatch("教材", {{"subject", "数学"}}, items, {});
        close();
        QProcess child;
        child.start(QCoreApplication::applicationFilePath(), {"--复制后退出", folder()});
        QVERIFY(child.waitForFinished());
        QCOMPARE(child.exitCode(), 0);
        QVERIFY(QFile::remove(source));
        open();
        const auto item = imports->nextCopy();
        const auto id = item["id"].toInteger();
        QVERIFY(!item["prepared"].toString().isEmpty());
        const auto file = files->copyForReading({}, item["target"].toString(), id, item["prepared"].toString(),
            QByteArray::fromHex(item["hash"].toString().toLatin1()), {});
        imports->finishCopy(id, file, item["defaults"].toObject());
        const auto job = imports->nextDocument()["id"].toInteger();
        QVERIFY(job);
        QCOMPARE(imports->defaults(job)["subject"].toString(), "数学");
        QVERIFY(imports->job(job)["needsOpen"].toBool());
        imports->cancelCopies();
        QVERIFY(imports->nextCopy().isEmpty());
        QCOMPARE(imports->batchItems(batch).at(1)["error"].toString(), "已停止复制");
        close();
        open();
        QCOMPARE(imports->nextDocument()["id"].toInteger(), job);
        QCOMPARE(imports->batchItems(batch).at(0)["job"].toInteger(), job);
        QVERIFY(imports->nextCopy().isEmpty());
        imports->retryCopy(imports->batchItems(batch).at(1)["id"].toInteger());
        QCOMPARE(imports->nextCopy()["sources"][0].toString(), second);
    }

    void batchAcceptAtomic() {
        const auto job = imports->start(material(), 1);
        auto bad = question("未填类型");
        bad.remove("type_id");
        imports->store({job, 1}, {text("一道正常的题"), recognized(bad)});
        FAILS(imports->accept({at(job, 0), at(job, 1)}, true), "草稿");
        QCOMPARE(bank->list().size(), 0);
        QVERIFY(bank->papers().isEmpty());
        QCOMPARE(imports->job(job)["drafts"].toInt(), 2);
        imports->accept({at(job, 0)}, true);
        QCOMPARE(bank->list().size(), 1);
        QCOMPARE(bank->papers().size(), 1);
    }

    void duplicates() {
        const auto known = bank->save(question("求 35 个盒子里的苹果总数"))["id"].toInteger();
        const auto job = imports->start(material(), 1);
        imports->store({job, 1}, {text("求 35 个盒子里的苹果总数"), text("求 71 个盒子里的苹果总数"),
                                 text("统计图一共有多少类"), text("统 计 图一共有多少类")});
        auto drafts = imports->drafts(job);
        QCOMPARE(drafts.at(0)["like"].toInteger(), known);
        QCOMPARE(drafts.at(0)["level"].toString(), "same");
        QCOMPARE(drafts.at(1)["level"].toString(), "numbers");
        QCOMPARE(drafts.at(2)["level"].toString(), "twin");
        QVERIFY(drafts.at(2)["like"].isNull());
        QCOMPARE(drafts.at(2)["twin"].toInteger(), drafts.at(3)["id"].toInteger());
        bank->remove({known});
        QVERIFY(imports->drafts(job).at(0)["like"].isNull());
        imports->change(at(job, 3), question("另一张图"), {});
        QCOMPARE(imports->drafts(job).at(2)["level"].toString(), "");
    }

    void duplicateTiming() {
        QRandomGenerator random(37);
        auto sentence = [&] {
            QString out;
            for (int j = 0; j < 55; ++j) out += QChar(ushort(0x4e00 + random.bounded(700)));
            return out;
        };
        QList<QJsonObject> many;
        for (int i = 0; i < 5000; ++i) many << question(QString("计算在每箱水果重量相同的情况下，%1 箱水果的总重量").arg(i));
        for (int i = 5000; i < 10000; ++i) many << question(sentence());
        bank->saveAll(many);
        const auto job = imports->start(material(), 1);
        QJsonArray input;
        for (int i = 0; i < 30; ++i) input << text(many[i]["body"].toObject()["stem"].toString());
        for (int i = 0; i < 150; ++i) input << text(QString("计算在每箱水果重量相同的情况下，%1 箱水果的总重量").arg(i + 10000));
        for (int i = 0; i < 120; ++i) input << text(sentence());
        imports->store({job, 1}, input);
        QElapsedTimer timer;
        timer.start();
        const auto first = imports->drafts(job);
        const auto cold = timer.nsecsElapsed() / 1000000.0;
        timer.restart();
        const auto cached = imports->drafts(job);
        const auto warm = timer.nsecsElapsed() / 1000000.0;
        qInfo().noquote() << QString("一万道题、三百道草稿：首次 %1 毫秒，缓存 %2 毫秒").arg(cold, 0, 'f', 2).arg(warm, 0, 'f', 2);
        QCOMPARE(first.size(), 300);
        QCOMPARE(first.at(29)["level"].toString(), "same");
        QCOMPARE(first.at(30)["level"].toString(), "numbers");
        const auto expected = bank->similar(input.at(30)["question"].toObject(), 1).at(0);
        QCOMPARE(first.at(30)["like"], expected["id"]);
        QCOMPARE(first, cached);
        QVERIFY(cold < 300);
        QVERIFY(warm < 300);
    }
};

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    const auto args = app.arguments();
    if (args.size() == 3 && args[1] == "--帮手中途退出") {
        Bank bank(args[2]);
        Files files(bank);
        Imports imports(bank, files);
        auto help = imports.helps(1).first();
        imports.setHelping(help);
        if (!imports.isHelping(help)) std::_Exit(1);
        std::_Exit(0);
    }
    if (args.size() == 4 && args[1] == "--中途退出") {
        Bank bank(args[2]);
        Files files(bank);
        Imports imports(bank, files);
        imports.setReading({args[3].toLongLong(), 2});
        sql(args[2] + "/library.sqlite", [](auto db) {
            Transaction unfinished(db);
            Query(db, "UPDATE reading_drafts SET question = '{}'").run();
            Query(db, "UPDATE reading_pages SET status = 'done' WHERE page = 2").run();
            std::_Exit(0);
        });
    }
    if (args.size() == 3 && args[1] == "--复制后退出") {
        Bank bank(args[2]);
        Files files(bank);
        Imports imports(bank, files);
        const auto item = imports.nextCopy();
        const auto id = item["id"].toInteger();
        const auto copied = files.copyForReading(item["sources"][0].toString(), item["target"].toString(), id, {}, {},
            [&](const QString &path, const QByteArray &hash) { imports.preparedCopy(id, path, hash); });
        std::_Exit(copied ? 0 : 1);
    }
    ImportsTests tests;
    return QTest::qExec(&tests, argc, argv);
}
#include "ImportsTests.moc"
