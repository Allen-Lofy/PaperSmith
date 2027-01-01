#include "QueueRetry.h"
#include "TopicSorter.h"
#include "AiSheet.h"
#include <QComboBox>
#include <QToolButton>
#include <QFile>
#include <QTemporaryDir>
#include <QtTest>

namespace {
QJsonObject draft(const QString &stem) {
    return {{"question", QJsonObject{{"subject", "数学"}, {"type_id", "solution"}, {"body", QJsonObject{{"kind", "solution"}, {"stem", stem}}}}}, {"layout", QJsonObject()}};
}
struct Library {
    QTemporaryDir dir;
    Bank bank{dir.path()};
    Files files{bank};
    Imports imports{bank, files};
    qint64 start(const QString &name, const QStringList &stems, const QString &sorts) {
        QFile f(files.place(name));
        if (!f.open(QFile::WriteOnly) || f.write(name.toUtf8()) < 1) fail("写不了测试卷");
        f.close();
        const auto job = imports.start(files.scan()["added"].toArray().first().toInteger(), 1);
        imports.setDefaults(job, {{"subject", "数学"}, {"reading", QJsonObject{{"sorts", sorts}}}});
        QJsonArray all;
        for (const auto &s : stems) all << draft(s);
        imports.store({job, 1}, all);
        return job;
    }
    QJsonObject at(qint64 job, int i = 0) const { return imports.drafts(job).at(i).toObject(); }
    QJsonArray topics(qint64 job, int i = 0) const { return at(job, i).value("question")["knowledge_points"].toArray(); }
    QString status(qint64 job, int i = 0) const { return at(job, i).value("help")["sort"]["status"].toString(); }
};
QJsonArray path(const QStringList &names) { return QJsonArray::fromStringList(names); }
/// 照次序给每次提问一个回答
struct Service {
    QStringList asked;
    QList<Ai::Answer> answers;
    explicit Service(TopicSorter &sorter) {
        sorter.askHook = [this](const QString &prompt, TopicSorter::Done done) {
            asked << prompt;
            const auto answer = answers.isEmpty() ? Ai::Answer{} : answers.takeFirst();
            auto task = std::make_unique<QObject>();
            QTimer::singleShot(0, task.get(), [done, answer] { done(answer); });
            return task;
        };
    }
    void say(const QString &text) { Ai::Answer a; a.text = text; answers << a; }
    void breakDown(const QString &why, bool canRetry) { Ai::Answer a; a.error = why; a.canRetry = canRetry; a.isService = true; answers << a; }
};
}

class SorterTests : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { QueueRetry::delays = {5, 5, 5}; }

    void offByDefault() {
        Library lib;
        lib.bank.addTopic("数学", 0, "集合");
        const auto job = lib.start("甲.png", {"求交集"}, "");
        QVERIFY(lib.imports.takeSortings(3, 15).isEmpty());
        QVERIFY(lib.at(job).value("help")["sort"].isUndefined());
        lib.imports.wantTopics({lib.at(job)["id"].toInteger()});
        QCOMPARE(lib.status(job), "waiting");
        QCOMPARE(lib.imports.takeSortings(3, 15).size(), 1);
    }

    void known() {
        Library lib;
        const auto sets = lib.bank.topicAt("数学", {"必修一", "集合"}), meet = lib.bank.topicAt("数学", {"必修一", "集合", "集合的运算"});
        const auto physics = lib.bank.addTopic("物理", 0, "力学");
        const auto before = lib.bank.topics().size();
        const auto job = lib.start("甲.png", {"求交集", "写出子集", "一道别的题"}, "known");
        TopicSorter sorter(lib.bank, lib.imports);
        Service service(sorter);
        // 编号写成文字、上级和下级都写、别的学科、不存在的、不许新建时写了名字
        service.say(QString(R"(好的：{"questions": [{"n": 1, "topics": ["%1", %2]}, {"n": "2", "topics": [%2, 9999, %3]}, {"n": 3, "topics": [["向量", "数量积"]]}]})").arg(meet).arg(sets).arg(physics));
        sorter.wake();
        QTRY_COMPARE(lib.status(job, 2), "done");
        QCOMPARE(lib.topics(job, 0), QJsonArray{meet});
        QCOMPARE(lib.topics(job, 1), QJsonArray{sets});
        QVERIFY(lib.topics(job, 2).isEmpty());
        QCOMPARE(service.asked.size(), 1);
        QVERIFY(service.asked[0].contains(QString("    %1 集合的运算").arg(meet)) && service.asked[0].contains("【2】写出子集") && !service.asked[0].contains("力学") && !service.asked[0].contains('{' + QString("TOPICS")));
        const auto ids = lib.imports.accept({lib.at(job)["id"].toInteger(), lib.at(job, 2)["id"].toInteger()});
        QCOMPARE(lib.bank.question(ids[0])["knowledge_points"].toArray(), QJsonArray{meet});
        QVERIFY(lib.bank.question(ids[1])["knowledge_points"].toArray().isEmpty());
        QCOMPARE(lib.bank.topics().size(), before);
    }

    void noTopics() {
        Library lib;
        const auto job = lib.start("甲.png", {"求交集"}, "known");
        QVERIFY(lib.imports.wantsTopics(job));
        QVERIFY(lib.imports.takeSortings(3, 15).isEmpty());
        lib.bank.addTopic("数学", 0, "集合");
        QVERIFY(!lib.imports.wantsTopics(job));
        QCOMPARE(lib.imports.takeSortings(3, 15).size(), 1);
    }

    void grow() {
        Library lib;
        const auto functions = lib.bank.topicAt("数学", {"函数"});
        const auto same = lib.bank.topicAt("数学", {"集合", "集合的概念与表示"});
        QStringList stems;
        for (int i = 1; i <= 17; ++i) stems << QString("第 %1 道各不相同的题").arg(i);
        const auto job = lib.start("甲.png", stems, "new");
        TopicSorter sorter(lib.bank, lib.imports);
        Service service(sorter);
        QStringList first;
        for (int i = 1; i <= 15; ++i) first << QString(R"({"n": %1, "topics": [%2]})").arg(i).arg(i == 1 ? R"(["函数", "单调性与最值"])" : i == 2 ? R"("集合 › 集合概念和表示")" : i == 3 ? R"(["一","二","三","四","五"])" : "[\"函数\"]");
        service.say("{\"questions\": [" + first.join(",") + "]}");
        // 后一批写得稍微不一样，也用前面打算建的那个
        service.say(R"({"questions": [{"n": 1, "topics": ["函数", "单调性和最值"]}, {"n": 2, "topics": [["数列"]]}]})");
        sorter.wake();
        QTRY_COMPARE(lib.status(job, 16), "done");
        QCOMPARE(service.asked.size(), 2);
        QVERIFY(service.asked[0].contains("课本的目录") && service.asked[0].contains("函数的单调性与最值"));
        QVERIFY(service.asked[1].contains("（前面的题要新建）函数 › 单调性与最值"));
        const QJsonArray planned{QJsonValue(path({"函数", "单调性与最值"}))};
        QCOMPARE(lib.topics(job, 0), planned);
        QCOMPARE(lib.topics(job, 1), QJsonArray{same});
        QVERIFY(lib.topics(job, 2).isEmpty());
        QCOMPARE(lib.topics(job, 3), QJsonArray{functions});
        QCOMPARE(lib.topics(job, 15), planned);
        // 还没入库，一个也不建；跳过的题不留下空章节
        QCOMPARE(lib.bank.topics().size(), 3);
        lib.imports.skip({lib.at(job, 16)["id"].toInteger()});
        const auto ids = lib.imports.accept({lib.at(job, 0)["id"].toInteger(), lib.at(job, 15)["id"].toInteger()});
        QCOMPARE(lib.bank.topics().size(), 4);
        const auto made = lib.bank.question(ids[0])["knowledge_points"].toArray();
        QCOMPARE(made.size(), 1);
        QCOMPARE(lib.bank.question(ids[1])["knowledge_points"].toArray(), made);
    }

    void textbook() {
        Library lib;
        const auto job = lib.start("甲.png", {"求单调区间", "求奇偶性", "另一道"}, "new");
        // 漏写了第几册的，照课本补上
        auto taken = lib.imports.takeSortings(1, 15);
        lib.imports.sorted(taken[0], {QJsonArray{QJsonValue(path({"函数的概念与性质", "函数的单调性与最值"}))}, QJsonArray{QJsonValue(path({"函数的奇偶性"}))}, QJsonArray{QJsonValue(path({"竞赛", "函数方程"}))}});
        const auto want = path({"必修第一册", "函数的概念与性质", "函数的单调性与最值"});
        QCOMPARE(lib.topics(job, 0).at(0).toArray(), want);
        QCOMPARE(lib.topics(job, 1).at(0).toArray(), path({"必修第一册", "函数的概念与性质", "函数的奇偶性"}));
        QCOMPARE(lib.topics(job, 2).at(0).toArray(), path({"竞赛", "函数方程"}));
        lib.imports.accept({lib.at(job, 0)["id"].toInteger()});
        QCOMPARE(lib.bank.topics().size(), 3);
        // 老师把这一章挂在别处的，跟着老师的
        Library own;
        own.bank.topicAt("数学", {"高一", "函数的概念与性质"});
        const auto other = own.start("甲.png", {"求单调区间"}, "new");
        taken = own.imports.takeSortings(1, 15);
        own.imports.sorted(taken[0], {QJsonArray{QJsonValue(want)}});
        QCOMPARE(own.topics(other).at(0).toArray(), path({"高一", "函数的概念与性质", "函数的单调性与最值"}));
    }

    void savedMeanwhile() {
        Library lib;
        const auto sets = lib.bank.addTopic("数学", 0, "集合"), other = lib.bank.addTopic("数学", 0, "数列");
        const auto job = lib.start("甲.png", {"求交集", "求通项", "求并集"}, "known");
        TopicSorter sorter(lib.bank, lib.imports);
        QSignalSpy spy(&sorter, &TopicSorter::changed);
        Service service(sorter);
        service.say(QString(R"({"questions": [{"n": 1, "topics": [%1]}, {"n": 2, "topics": [%1]}, {"n": 3, "topics": [%1]}]})").arg(sets));
        sorter.wake();
        QTRY_COMPARE(service.asked.size(), 1);
        const auto ids = lib.imports.accept({lib.at(job, 0)["id"].toInteger(), lib.at(job, 1)["id"].toInteger()});
        lib.bank.setTopic({ids[1]}, other, true);
        QTRY_COMPARE(lib.status(job, 2), "done");
        QCOMPARE(lib.bank.question(ids[0])["knowledge_points"].toArray(), QJsonArray{sets});
        QCOMPARE(lib.bank.question(ids[1])["knowledge_points"].toArray(), QJsonArray{other});
        QVERIFY(spy.last()[1].toBool());
    }

    void byHand() {
        Library lib;
        const auto sets = lib.bank.addTopic("数学", 0, "集合"), other = lib.bank.addTopic("数学", 0, "数列");
        const auto job = lib.start("甲.png", {"求交集", "求通项"}, "known");
        const auto one = lib.imports.takeSortings(1, 15);
        QCOMPARE(one.size(), 1);
        // 一份卷子同时只领一批
        QVERIFY(lib.imports.takeSortings(3, 15).isEmpty());
        QVERIFY(!lib.imports.sorted(one[0], {QJsonArray{sets}, QJsonArray{sets}}));
        const auto id = lib.at(job)["id"].toInteger();
        // 改别的地方，章节还算 AI 归的；去掉以后不再归
        auto q = lib.at(job)["question"].toObject();
        q["grade"] = "高一";
        lib.imports.change(id, q, {});
        QCOMPARE(lib.at(job).value("help")["sort"]["topics"].toArray(), QJsonArray{sets});
        lib.imports.dropTopics(id);
        QVERIFY(lib.topics(job).isEmpty());
        QVERIFY(lib.imports.takeSortings(3, 15).isEmpty());
        lib.imports.wantTopics({id});
        const auto again = lib.imports.takeSortings(3, 15);
        QCOMPARE(again.size(), 1);
        QCOMPARE(again[0].drafts, Bank::Ids{id});
        // 正在归的时候自己填了：用自己填的
        q["knowledge_points"] = QJsonArray{other};
        lib.imports.change(id, q, {});
        lib.imports.sorted(again[0], {QJsonArray{sets}});
        QCOMPARE(lib.topics(job), QJsonArray{other});
        // 在改题窗口里清空
        const auto second = lib.at(job, 1);
        auto cleared = second["question"].toObject();
        cleared["knowledge_points"] = QJsonArray();
        lib.imports.change(second["id"].toInteger(), cleared, {});
        QVERIFY(lib.topics(job, 1).isEmpty());
        QVERIFY(lib.imports.takeSortings(3, 15).isEmpty());
        // 归好以后章节被删了
        QCOMPARE(lib.bank.question(lib.imports.accept({id})[0])["knowledge_points"].toArray(), QJsonArray{other});
    }

    void troubles() {
        Library lib;
        const auto sets = lib.bank.addTopic("数学", 0, "集合");
        const auto good = QString(R"({"questions": [{"n": 1, "topics": [%1]}]})").arg(sets);
        const auto first = lib.start("甲.png", {"求交集"}, "known");
        TopicSorter sorter(lib.bank, lib.imports);
        Service service(sorter);
        service.say("看不懂的回答");
        service.breakDown("太忙了", true);
        service.say(good);
        sorter.wake();
        QTRY_COMPARE(lib.status(first), "done");
        QCOMPARE(service.asked.size(), 3);
        service.say("{}");
        service.say(R"({"questions": [{"n": 2, "topics": []}]})");
        const auto second = lib.start("乙.png", {"求并集"}, "known");
        sorter.wake();
        QTRY_COMPARE(lib.status(second), "failed");
        service.breakDown("密钥不对", false);
        lib.imports.wantTopics({lib.at(second)["id"].toInteger()});
        sorter.wake();
        QTRY_COMPARE(sorter.problem(), "密钥不对");
        QCOMPARE(lib.status(second), "waiting");
        service.say(good);
        sorter.wake();
        QTRY_COMPARE(lib.status(second), "done");
        QVERIFY(sorter.problem().isEmpty());
        // 没填密钥
        const auto third = lib.start("丙.png", {"求补集"}, "known");
        sorter.askHook = {};
        sorter.wake();
        QTRY_VERIFY(sorter.problem().contains("密钥"));
        QCOMPARE(lib.status(third), "waiting");
    }

    void setting() {
        QTemporaryDir dir;
        const auto file = dir.filePath("AI.json");
        auto s = Ai::Settings::load(file);
        QVERIFY(s.sorts.isEmpty());
        s.sorts = "known";
        QVERIFY(s.save(file));
        AiSheet sheet(nullptr, file);
        auto sorts = sheet.findChild<QComboBox *>("sorts");
        QVERIFY(sorts);
        QCOMPARE(sorts->currentData().toString(), "known");
        sorts->setCurrentIndex(sorts->findData("new"));
        for (auto b : sheet.findChildren<QToolButton *>()) if (b->text() == "保存") b->click();
        QCOMPARE(Ai::Settings::load(file).sorts, "new");
    }

    void reopened() {
        QTemporaryDir dir;
        qint64 job;
        {
            Library lib;
            lib.bank.addTopic("数学", 0, "集合");
            job = lib.start("甲.png", {"求交集"}, "known");
            const auto taken = lib.imports.takeSortings(1, 15);
            lib.imports.setPaused(job, true);
            QVERIFY(!lib.imports.isSorting(taken[0]));
            lib.imports.sorted(taken[0], {QJsonArray{1}});
            QCOMPARE(lib.status(job), "working");
            lib.imports.releaseSorting(taken[0]);
            QVERIFY(lib.imports.takeSortings(1, 15).isEmpty());
            lib.imports.setPaused(job, false);
            QCOMPARE(lib.imports.takeSortings(1, 15).size(), 1);
        }
    }
};
QTEST_MAIN(SorterTests)
#include "SorterTests.moc"
