#include "Share.h"
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QtTest>
#include <sqlite3.h>
#ifdef Q_OS_UNIX
#include <sys/resource.h>
#endif

namespace {
const QJsonArray choices{QJsonObject{{"label", "A"}, {"text", "甲"}}, QJsonObject{{"label", "B"}, {"text", "乙"}}};
const QJsonObject part{{"stem", "说理由"}, {"answer", "小问答案"}, {"solution", "小问解析"},
                       {"parts", QJsonArray{QJsonObject{{"stem", "再说一步"}, {"answer", "下级小问答案"}}}}};
const QJsonObject blank{{"answer", "填空答案"}, {"hint", "填写一个数"}};
const QByteArray svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 24'><circle r='3'/></svg>";
const QByteArray figure = R"({"papersmith":"figure","figure":{"width":30,"height":20,"shapes":[{"kind":"line","points":[[0,0],[1,1]]}],"labels":[]},"pictures":{}})";

QJsonObject question(const QString &type, const QString &name) {
    const auto base = builtInType(type)["base"].toString();
    QJsonObject body{{"kind", base}, {"stem", "这是" + name}, {"solution", "完整解析"}, {"brief", "简要解析"}};
    if (base == "choice") {
        body["options"] = choices;
        body["answer"] = type == "multi_choice" ? QJsonArray{"A", "B"} : QJsonArray{"A"};
        if (type == "combo_choice") body["statements"] = QJsonArray{"第一条命题", "第二条命题"};
    } else if (base == "judge") body["answer"] = false;
    else if (base == "fill") {
        body["stem"] = name + "{{blank:1}}";
        body["blanks"] = QJsonArray{blank};
    } else if (base == "solution") {
        body["answer"] = "解答答案";
        body["parts"] = QJsonArray{part};
        body["conditions"] = QJsonArray{"任取一个条件"};
        body["condition_answers"] = QJsonArray{"条件答案"};
    } else if (base == "group") {
        body["children"] = QJsonArray{question("solution", name + "第一题")["body"], question("fill", name + "第二题")["body"]};
    } else if (base == "cloze") {
        body["stem"] = name + "{{blank:1}}";
        body["items"] = QJsonArray{QJsonObject{{"options", choices}, {"answer", "A"}, {"brief", "空的解析"}}};
    } else if (base == "shared_choice") {
        body["stem"] = name + "{{blank:1}}";
        body["options"] = choices;
        body["answers"] = QJsonArray{"B"};
    } else if (base == "essay") {
        body["sample"] = "作文范文";
        body["answer_area"] = QJsonObject{{"kind", "grid"}, {"count", 200}};
    }
    return {{"subject", "数学"}, {"type_id", type}, {"body", body}, {"grade", "高一"},
            {"source_year", 2026}, {"source_region", "浙江"}, {"source_exam", "自造期末考试"}, {"source_number", "12"},
            {"difficulty", 3}, {"tags", QJsonArray{"练习用"}}};
}

bool hasAnswers(const QJsonValue &v) {
    if (v.isArray()) {
        for (const QJsonValue item : v.toArray()) if (hasAnswers(item)) return true;
    } else if (v.isObject()) {
        const auto o = v.toObject();
        for (auto it = o.begin(); it != o.end(); ++it) {
            if (QStringList{"answer", "answers", "solution", "brief", "condition_answers", "sample"}.contains(it.key()) || hasAnswers(it.value())) return true;
        }
    }
    return false;
}

QByteArray contents(const QString &path) {
    QFile f(path);
    return f.open(QFile::ReadOnly) ? f.readAll() : QByteArray();
}
QJsonObject packAt(const QString &path) { return QJsonDocument::fromJson(contents(path)).object(); }
bool put(const QString &path, const QByteArray &bytes) {
    QFile f(path);
    return f.open(QFile::WriteOnly) && f.write(bytes) == bytes.size();
}
bool put(const QString &path, const QJsonObject &o) { return put(path, QJsonDocument(o).toJson()); }

QString errorFrom(const std::function<void()> &work) {
    try { work(); }
    catch (const BankError &error) { return error.text; }
    return {};
}
QStringList assets(const Bank &bank) { return QDir(bank.folder() + "/assets").entryList(QDir::Files); }
QStringList typeFiles(const Bank &bank) { return QDir(bank.folder() + "/types").entryList(QDir::Files); }

#ifdef Q_OS_UNIX
double peakMiB() {
    rusage use{};
    if (getrusage(RUSAGE_SELF, &use)) return -1;
#ifdef Q_OS_MACOS
    return double(use.ru_maxrss) / (1024 * 1024);
#else
    return double(use.ru_maxrss) / 1024;
#endif
}
#endif
}

class ShareTests : public QObject {
    Q_OBJECT
private slots:
    void roundTrip() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Bank from(dir.filePath("原库")), to(dir.filePath("新库"));
        const auto root = from.addTopic("数学", 0, "函数"), leaf = from.addTopic("数学", root, "图象");
        const auto other = from.addTopic("数学", root, "定义域");
        const auto existing = to.addTopic("数学", 0, "函数");
        const auto raster = QByteArray::fromBase64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2sAAAAASUVORK5CYII=");
        const auto bitmap = from.addPicture(raster)["key"].toString(), drawing = from.addPicture(figure)["key"].toString();
        const auto link = from.addPicture(svg)["key"].toString();
        Bank::Ids ids;
        QCOMPARE(from.types().size(), 13);
        for (const QJsonValue type : from.types()) {
            const auto id = type["id"].toString();
            auto q = question(id, id);
            q["knowledge_points"] = QJsonArray{leaf, other};
            auto body = q["body"].toObject();
            body["figures"] = QJsonArray{QJsonObject{{"asset", bitmap}}, QJsonObject{{"asset", drawing}}};
            if (id == "solution") body["condition_answers"] = QJsonArray{"![](asset:" + link + ")"};
            q["body"] = body;
            ids << from.save(q)["id"].toInteger();
        }
        const auto custom = from.saveType({{"name", "同事自定题型"}, {"base", "solution"}, {"layout", QJsonObject{{"answer_lines", 11}}}});
        auto q = question("solution", "自己建的变式");
        q["type_id"] = custom["id"];
        ids << from.saveVariant(ids.first(), q)["id"].toInteger();
        auto conflicting = to.saveType({{"name", "同事自定题型"}, {"base", "judge"}});
        from.addToPaper(from.savePaper({{"title", "不打包的卷"}, {"sections", QJsonArray()}})["id"].toInteger(), ids);
        const auto path = dir.filePath("分享.psq");
        const auto unrelated = to.save(question("judge", "目标题库已有的另一道"));
        Q_UNUSED(unrelated);
        Share::write(from, ids + Bank::Ids{ids.first()}, path, {});
        const auto packed = packAt(path);
        QCOMPARE(packed["pictures"].toObject().size(), 3);
        QVERIFY(!contents(path).contains(from.folder().toUtf8()));
        QVERIFY(!contents(path).contains(from.question(ids.first())["uuid"].toString().toUtf8()));
        QVERIFY(!contents(path).contains(QString("不打包的卷").toUtf8()));
        QVERIFY(!contents(path).contains(custom["id"].toString().toUtf8()));
        QCOMPARE(Share::estimate(from, ids, {}), QFileInfo(path).size());
        const auto before = Share::look(path, &to);
        QCOMPARE(before.count, 14);
        QCOMPARE(before.same, 0);
        QCOMPARE(before.types.size(), 14);
        QCOMPARE(before.chapters["数学 › 函数 › 图象"], 13);
        QCOMPARE(before.newChapters, QStringList({"数学 › 函数 › 图象", "数学 › 函数 › 定义域"}));
        const auto result = Share::read(to, path, {true, true, "本次导入"});
        QCOMPARE(result.added.size(), 14);
        QCOMPARE(result.skipped, 0);
        QCOMPARE(to.topics().size(), 3);
        for (const QJsonValue topic : to.topics()) if (topic["name"] != "函数") QCOMPARE(topic["parent_id"].toInteger(), existing);
        for (qsizetype i = 0; i < ids.size(); ++i) {
            const auto a = from.question(ids[i]), b = to.question(result.added[i]);
            for (auto k : {"body", "subject", "grade", "difficulty", "source_year", "source_region", "source_exam", "source_number"}) QCOMPARE(b.value(k), a.value(k));
            QVERIFY(b["tags"].toArray().contains("本次导入"));
            QVERIFY(b["tags"].toArray().contains("练习用"));
            QCOMPARE(b["knowledge_points"].toArray().size(), a["knowledge_points"].toArray().size());
        }
        QCOMPARE(to.variants(result.added.first()), Bank::Ids{result.added.last()});
        QCOMPARE(to.variants(result.added.last()), Bank::Ids{result.added.first()});
        QCOMPARE(contents(to.pictureFile(bitmap)), raster);
        QCOMPARE(contents(to.pictureFile(drawing)), figure);
        QCOMPARE(contents(to.pictureFile(link)), svg);
        QCOMPARE(to.papers().size(), 0);
        QCOMPARE(to.type(conflicting["id"].toString())["base"].toString(), "judge");
        const auto imported = to.type(to.question(result.added.last())["type_id"].toString());
        QCOMPARE(imported["layout"]["answer_lines"].toInt(), 11);
        QCOMPARE(imported["name"].toString(), "同事自定题型（2）");
        QCOMPARE(Share::look(path, &to).same, 14);
        const auto skipped = Share::read(to, path, {});
        QCOMPARE(skipped.skipped, 14);
        QVERIFY(skipped.added.isEmpty());
        const auto copies = Share::read(to, path, {true, false, {}});
        QCOMPARE(copies.added.size(), 14);
        QCOMPARE(to.variants(copies.added.first()), Bank::Ids{copies.added.last()});
        QCOMPARE(typeFiles(to).size(), 2);
    }

    void omitAnswersAndSources() {
        QTemporaryDir dir;
        Bank from(dir.filePath("原库")), to(dir.filePath("新库"));
        const auto chapter = from.addTopic("数学", 0, "数列");
        const auto key = from.addPicture(svg)["key"].toString();
        Bank::Ids ids;
        for (const QJsonValue type : from.types()) {
            const auto id = type["id"].toString();
            auto q = question(id, id);
            q["knowledge_points"] = QJsonArray{chapter};
            auto body = q["body"].toObject();
            body["solution"] = "答案专用图 ![](asset:" + key + ")";
            q["body"] = body;
            ids << from.save(q)["id"].toInteger();
            QVERIFY2(hasAnswers(q["body"]), qPrintable(id));
        }
        const auto path = dir.filePath("不含答案.psq");
        Share::write(from, ids, path, {false, false});
        const auto packed = packAt(path);
        QVERIFY(packed["pictures"].toObject().isEmpty());
        const auto result = Share::read(to, path, {false, true, "不带答案"});
        QCOMPARE(result.added.size(), 13);
        QCOMPARE(to.list({{"unclassified", true}}).size(), 13);
        QVERIFY(to.topics().isEmpty());
        for (const auto id : result.added) {
            const auto q = to.question(id);
            QVERIFY2(!hasAnswers(q["body"]), qPrintable(q["type_id"].toString()));
            for (auto k : {"source_year", "source_region", "source_exam", "source_number"}) QVERIFY(q[k].isNull());
            QVERIFY(q["tags"].toArray().contains("不带答案"));
        }
        const auto answers = dir.filePath("只不带来源.psq"), sources = dir.filePath("只不带答案.psq");
        Share::write(from, ids, answers, {true, false});
        Share::write(from, ids, sources, {false, true});
        QVERIFY(hasAnswers(packAt(answers)["questions"][0]["body"]));
        QCOMPARE(packAt(sources)["questions"][0]["source_year"].toInt(), 2026);
    }

    void damagedPackages() {
        QTemporaryDir dir;
        Bank from(dir.filePath("原库")), to(dir.filePath("新库"));
        const auto key = from.addPicture(svg)["key"].toString();
        auto q = question("judge", "只有一道题");
        auto body = q["body"].toObject();
        body["figures"] = QJsonArray{QJsonObject{{"asset", key}}};
        q["body"] = body;
        q["knowledge_points"] = QJsonArray{from.addTopic("数学", 0, "章节")};
        const auto path = dir.filePath("好包.psq"), bad = dir.filePath("坏包.psq");
        Share::write(from, {from.save(q)["id"].toInteger()}, path, {});
        const auto good = packAt(path);
        const auto check = [&](const QString &part) {
            const auto before = errorFrom([&] { Share::look(bad, &to); });
            QVERIFY2(before.contains(part), qPrintable(before));
            const auto after = errorFrom([&] { Share::read(to, bad, {}); });
            QVERIFY2(after.contains(part), qPrintable(after));
            QVERIFY(to.list().isEmpty());
            QVERIFY(to.topics().isEmpty());
            QVERIFY(assets(to).isEmpty());
        };
        QVERIFY(put(bad, contents(path).chopped(10))); check("JSON");
        QVERIFY(put(bad, QByteArray("这不是 JSON"))); check("JSON");
        auto changed = good;
        changed["version"] = 123;
        QVERIFY(put(bad, changed)); check("版本太新");
        changed = good;
        changed["pictures"] = QJsonObject();
        QVERIFY(put(bad, changed)); check("缺少");
        changed["pictures"] = QJsonObject{{key, QString::fromLatin1((svg + " ").toBase64())}};
        QVERIFY(put(bad, changed)); check("被改过");
        changed["pictures"] = QJsonObject{{key, "坏的编码?"}};
        QVERIFY(put(bad, changed)); check("base64");
        changed["pictures"] = QJsonObject{{"../" + key, QString::fromLatin1(svg.toBase64())}};
        QVERIFY(put(bad, changed)); check("配图名称");
        auto row = good["questions"][0].toObject();
        auto mutate = [&](const QJsonObject &r, const QString &part) {
            auto o = good;
            o["questions"] = QJsonArray{r};
            QVERIFY(put(bad, o)); check(part);
        };
        row["tags"] = 3;
        mutate(row, "字段类型");
        row = good["questions"][0].toObject();
        row["chapters"] = QJsonArray{QJsonObject{{"subject", "数学"}, {"path", QJsonArray{"../章节"}}}};
        mutate(row, "路径符号");
        row = good["questions"][0].toObject();
        auto invalid = row["body"].toObject();
        invalid["answer"] = "对";
        row["body"] = invalid;
        mutate(row, "判断题的答案");
        changed = good;
        auto type = good["types"][0].toObject();
        type["name"] = "../外面的文件";
        changed["types"] = QJsonArray{type};
        QVERIFY(put(bad, changed)); check("路径符号");
        changed["types"] = good["types"];
        changed["pictures"] = QJsonObject{{key, QString(28 * 1024 * 1024, 'A')}};
        QVERIFY(put(bad, changed)); check("单张配图太大");
        QFile huge(bad);
        QVERIFY(huge.open(QFile::WriteOnly));
        QVERIFY(huge.resize(385ll * 1024 * 1024));
        huge.close();
        check("题目包太大");
    }

    void transaction() {
        QTemporaryDir dir;
        Bank from(dir.filePath("原库")), to(dir.filePath("新库"));
        const auto type = from.saveType({{"name", "测试题型"}, {"base", "judge"}});
        const auto key = from.addPicture(svg)["key"].toString();
        auto first = question("judge", "先存这道");
        first["type_id"] = type["id"];
        auto body = first["body"].toObject();
        body["figures"] = QJsonArray{QJsonObject{{"asset", key}}};
        first["body"] = body;
        first["knowledge_points"] = QJsonArray{from.addTopic("数学", 0, "临时章节")};
        auto second = question("judge", "第二道让数据库拒绝");
        second["tags"] = QJsonArray{"触发失败"};
        const auto path = dir.filePath("事务.psq");
        Share::write(from, from.saveAll({first, second}), path, {});
        sqlite3 *db = nullptr;
        const auto file = (to.folder() + "/library.sqlite").toUtf8();
        QCOMPARE(sqlite3_open(file.constData(), &db), SQLITE_OK);
        const int trigger = sqlite3_exec(db, "CREATE TRIGGER reject_share BEFORE INSERT ON tags WHEN new.name='触发失败' BEGIN SELECT RAISE(ABORT, '测试中断'); END", nullptr, nullptr, nullptr);
        sqlite3_close(db);
        QCOMPARE(trigger, SQLITE_OK);
        const auto revision = to.revision();
        qsizetype reached = 0;
        const auto error = errorFrom([&] { Share::read(to, path, {}, [&](qsizetype n, qsizetype total) { reached = n; QCOMPARE(total, 2); }); });
        QVERIFY2(error.contains("第 2 道题") && error.contains("测试中断"), qPrintable(error));
        QCOMPARE(reached, 1);
        QCOMPARE(to.revision(), revision);
        QVERIFY(to.list().isEmpty());
        QVERIFY(to.topics().isEmpty());
        QVERIFY(to.tags().isEmpty());
        QVERIFY(to.picture(key).isEmpty());
        QVERIFY(assets(to).isEmpty());
        QVERIFY(typeFiles(to).isEmpty());
        QCOMPARE(to.types().size(), 13);
    }

    void drawingPrivacyAndCoordinates() {
        QTemporaryDir dir;
        Bank from(dir.filePath("原库")), to(dir.filePath("新库"));
        auto packed = QJsonDocument::fromJson(figure).object(), drawing = packed["figure"].toObject();
        drawing["media"] = QJsonObject{{"file", "/自造的私有目录/不分享.mp4"}, {"isVideo", true}};
        packed["figure"] = drawing;
        const auto original = from.addPicture(QJsonDocument(packed).toJson(QJsonDocument::Compact))["key"].toString();
        auto q = question("judge", "题里有一张带媒体的图");
        auto body = q["body"].toObject();
        body["figures"] = QJsonArray{QJsonObject{{"asset", original}}};
        body["stem"] = "文字里的图 ![](asset: " + original + " )";
        q["body"] = body;
        const auto path = dir.filePath("图形.psq");
        Share::write(from, {from.save(q)["id"].toInteger()}, path, {});
        const auto package = packAt(path), pictures = package["pictures"].toObject();
        QCOMPARE(pictures.size(), 1);
        const auto name = pictures.keys().first();
        QVERIFY(name != original);
        const auto data = QByteArray::fromBase64(pictures[name].toString().toLatin1());
        QCOMPARE(QJsonDocument::fromJson(data), QJsonDocument::fromJson(figure));
        const auto imported = Share::read(to, path, {});
        QCOMPARE(imported.added.size(), 1);
        const auto got = to.question(imported.added.first())["body"].toObject();
        QVERIFY(got["stem"].toString().contains("(asset:" + name + ")"));
        QCOMPARE(got["figures"][0]["asset"].toString(), name);

        drawing.remove("media");
        drawing["labels"] = QJsonArray{QJsonObject{{"text", "坐标坏了"}, {"anchor", QJsonArray{1}}, {"offset", QJsonArray{0, 0}}}};
        packed["figure"] = drawing;
        const auto bytes = QJsonDocument(packed).toJson(QJsonDocument::Compact);
        const auto broken = from.addPicture(bytes)["key"].toString();
        QVERIFY(put(path, QJsonDocument(package).toJson().replace(name.toUtf8(), broken.toUtf8()).replace(data.toBase64(), bytes.toBase64())));
        const auto error = errorFrom([&] { Share::look(path, &to); });
        QVERIFY2(error.contains("坐标不完整"), qPrintable(error));
    }

    void recoverFiles() {
        QTemporaryDir dir;
        const auto target = dir.filePath("题库");
        const auto orphanAsset = QString(64, 'a') + ".svg";
        const QString orphanType = "t-00000000-0000-0000-0000-000000000001.json";
        QString kept;
        {
            Bank bank(target);
            kept = bank.addPicture(svg)["key"].toString();
            QVERIFY(put(target + "/assets/" + orphanAsset, svg));
            QVERIFY(put(target + "/types/" + orphanType, QByteArray("{}")));
            const auto entries = QString("assets/%1\ntypes/%2\nassets/%3\nassets/未写完").arg(orphanAsset, orphanType, kept);
            QVERIFY(put(target + "/.题目包导入-测试", entries.toUtf8()));
        }
        Bank reopened(target);
        QCOMPARE(assets(reopened), QStringList{kept});
        QVERIFY(typeFiles(reopened).isEmpty());
        QVERIFY(!QFileInfo::exists(target + "/.题目包导入-测试"));
    }

    void large() {
        QTemporaryDir dir;
        Bank from(dir.filePath("原库")), to(dir.filePath("新库"));
        QStringList images;
        for (int i = 0; i < 240; ++i) {
            const auto bytes = "<svg viewBox='0 0 32 24'><!--" + QByteArray(64 * 1024, 'x') + QByteArray::number(i) + "--></svg>";
            images << from.addPicture(bytes)["key"].toString();
        }
        QList<QJsonObject> questions;
        for (int i = 0; i < 5000; ++i) {
            auto q = question("judge", QString("测试题 %1").arg(i));
            auto body = q["body"].toObject();
            body["figures"] = QJsonArray{QJsonObject{{"asset", images[i % images.size()]}}};
            q["body"] = body;
            questions << q;
        }
        const auto ids = from.saveAll(questions);
        questions.clear();
        const auto path = dir.filePath("五千道.psq");
        QElapsedTimer timer;
        timer.start();
#ifdef Q_OS_UNIX
        const auto startPeak = peakMiB();
#endif
        Share::write(from, ids, path, {});
        const auto writeMs = timer.restart();
        QCOMPARE(Share::look(path, &to).count, 5000);
        const auto lookMs = timer.restart();
        QCOMPARE(Share::read(to, path, {}).added.size(), 5000);
        const auto readMs = timer.elapsed();
        QCOMPARE(assets(to).size(), 240);
        qInfo().noquote() << QString("5000 道题、240 张图，题目包 %1 MiB，导出 %2 毫秒，预览 %3 毫秒，导入 %4 毫秒")
            .arg(QFileInfo(path).size() / (1024.0 * 1024), 0, 'f', 2).arg(writeMs).arg(lookMs).arg(readMs);
#ifdef Q_OS_UNIX
        qInfo().noquote() << QString("进程峰值常驻内存：准备完成时 %1 MiB，整个测试结束时 %2 MiB").arg(startPeak, 0, 'f', 2).arg(peakMiB(), 0, 'f', 2);
#endif
    }
};

QTEST_GUILESS_MAIN(ShareTests)
#include "ShareTests.moc"
