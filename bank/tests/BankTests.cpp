// 题库的测试，全部在临时文件夹里
#include "Bank.h"
#include "Schema.h"
#include "Text.h"
#include <QJsonDocument>
#include <QtTest>
#include <sqlite3.h>

#define FAILS(what, words) do { QString got; try { what; } catch (const BankError &e) { got = e.text; } QVERIFY2(got.contains(words), qPrintable("应该提示“" + QString(words) + "”，实际“" + got + "”")); } while (0)

static QJsonObject parse(const char *text) { QJsonParseError e; const auto o = QJsonDocument::fromJson(text, &e).object(); if (e.error) qFatal("%s：%s", qPrintable(e.errorString()), text); return o; }
static QJsonObject sample(const QString &stem) {
    return {{"subject", "数学"}, {"grade", "高一"}, {"type_id", "single_choice"}, {"difficulty", 2}, {"tags", QJsonArray{"真题", " 真题 ", ""}},
            {"source_year", 2024}, {"source_region", "全国"}, {"source_exam", "自造的考试"}, {"source_number", "3"},
            {"body", QJsonObject{{"kind", "choice"}, {"stem", stem}, {"answer", QJsonArray{"A"}}, {"solution", "略"}, {"options", QJsonArray{QJsonObject{{"label", "A"}, {"text", "$1$"}}, QJsonObject{{"label", "B"}, {"text", "$2$"}}}}}}};
}
static QJsonObject with(QJsonObject o, const QString &key, const QJsonValue &v) { o[key] = v; return o; }
static QJsonObject bodyWith(QJsonObject q, const QString &key, const QJsonValue &v) { q["body"] = with(q["body"].toObject(), key, v); return q; }

class BankTests : public QObject {
    Q_OBJECT
    std::unique_ptr<QTemporaryDir> dir;
    std::unique_ptr<Bank> bank;
    qint64 add(const QString &stem) { return bank->save(sample(stem))["id"].toInteger(); }
    qsizetype count(const QJsonObject &filter) { return bank->list(filter).size(); }
    qsizetype found(const QString &query) { return count({{"query", query}}); }

private slots:
    void init() { dir = std::make_unique<QTemporaryDir>(); bank = std::make_unique<Bank>(dir->path() + "/题库"); }
    void cleanup() { bank.reset(); dir.reset(); }

    void folder() {
        QVERIFY(QFile::exists(bank->folder() + "/library.sqlite"));
        QCOMPARE(bank->subjects().first(), "数学");
        const auto path = bank->folder();
        add("x");
        bank.reset();
        bank = std::make_unique<Bank>(path);
        QCOMPARE(count({}), 1);
        QCOMPARE(bank->subjects().size(), 9);
        // 同一个程序可以再开一份，后台导入要用
        Bank second(path);
        QCOMPARE(second.list().size(), 1);
        QVERIFY(!bank->backUp().isEmpty());
        QVERIFY(bank->backUp().isEmpty());
    }
    void newerIsRefused() {
        const auto path = bank->folder();
        bank.reset();
        sqlite3 *db;
        sqlite3_open((path + "/library.sqlite").toUtf8(), &db);
        execute(db, "PRAGMA user_version = 999");
        sqlite3_close(db);
        FAILS(Bank{path}, "更新版本");
    }

    void saveAndRemove() {
        auto q = bank->save(sample("已知函数 $f(x)=\\sin 2x$"));
        const auto id = q["id"].toInteger();
        QCOMPARE(q["tags"].toArray(), QJsonArray{"真题"});
        QCOMPARE(q["revision"].toInt(), 1);
        QCOMPARE(q["uuid"].toString().size(), 36);
        QCOMPARE(bank->question(id), q);
        q = bodyWith(q, "stem", "已知数列 $\\{a_n\\}$");
        q["tags"] = QJsonArray{"易错"};
        q["source_region"] = "  ";
        q = bank->save(q);
        QCOMPARE(q["id"].toInteger(), id);
        QCOMPARE(q["revision"].toInt(), 2);
        QVERIFY(q["source_region"].isNull());
        QCOMPARE(bank->tags(), QStringList{"易错"});
        QCOMPARE(found("函数"), 0);
        QCOMPARE(found("数列"), 1);
        // 先进回收站，能放回来；彻底删掉才没有
        bank->remove({id});
        QCOMPARE(count({}), 0);
        QCOMPARE(count({{"deleted", true}}), 1);
        bank->restore({id});
        QCOMPARE(found("数列"), 1);
        QVERIFY(bank->purge({id}).isEmpty());
        FAILS(bank->question(id), "找不到");
        QCOMPARE(found("数列"), 0);
        // 同一个 uuid 不能有两道，出错时什么都不留
        const auto uuid = "00000000-0000-4000-8000-000000000001";
        bank->save(with(sample("y"), "uuid", uuid));
        FAILS(bank->save(with(sample("y"), "uuid", uuid)), "出错");
        QCOMPARE(count({}), 1);
    }

    void refuses() {
        FAILS(bank->save(with(sample("x"), "type_id", "nope")), "没有“nope”");
        FAILS(bank->save(with(sample("x"), "difficulty", 6)), "1 到 5");
        FAILS(bank->save(with(sample("x"), "subject", " ")), "学科");
        FAILS(bank->save(bodyWith(sample("x"), "answer", QJsonArray{"Z"})), "“Z”");
        FAILS(bank->save(bodyWith(sample("x"), "answer", QJsonArray{"A", "B"})), "只能有一个");
        FAILS(bank->save(with(sample("x"), "id", 12345)), "12345");
        FAILS(bank->save(with(sample("x"), "knowledge_points", QJsonArray{99})), "章节");
        FAILS(bank->save(bodyWith(sample("x"), "stem", "![](asset:abc.png)")), "配图");
        QCOMPARE(count({}), 0);
    }

    /// 每种结构写对的能存，写错的说得清错在哪
    void structures() {
        auto save = [&](const char *type, const char *body) { return bank->save({{"subject", "数学"}, {"type_id", type}, {"body", parse(body)}}); };
        save("multi_choice", R"({"kind":"choice","stem":"","options":[{"label":"A","text":"1"},{"label":"B","text":"2"}],"answer":["A","B"]})");
        FAILS(save("multi_choice", R"({"kind":"choice","options":[{"label":"A"},{"label":"B"}],"answer":["A"]})"), "至少要 2 个");
        FAILS(save("single_choice", R"({"kind":"choice","options":[{"label":"A"},{"label":"A"}]})"), "重复");
        FAILS(save("fill", R"({"kind":"choice"})"), "fill");
        save("judge", R"({"kind":"judge","stem":"对吗","answer":true})");
        FAILS(save("judge", R"({"kind":"judge","answer":"对"})"), "判断题");
        save("fill", R"({"kind":"fill","stem":"{{blank:1}}和{{blank:2}}","blanks":[{"answer":"1"},{"answer":"2"}]})");
        FAILS(save("fill", R"({"kind":"fill","stem":"{{blank:1}}和{{blank:2}}","blanks":[{"answer":"1"}]})"), "2 个空，答案有 1 个");
        FAILS(save("fill", R"({"kind":"fill","stem":"没有空"})"), "标出空");
        save("solution", R"({"kind":"solution","stem":"x","parts":[{"stem":"甲","parts":[{"stem":"i"}]}]})");
        FAILS(save("solution", R"({"kind":"solution","parts":[{"stem":"a"},{"stem":3}]})"), "stem");
        FAILS(save("solution", R"({"kind":"solution","conditions":["a","b"],"condition_answers":["c"]})"), "2 个可选条件");
        save("reading", R"({"kind":"group","stem":"文章","children":[{"kind":"choice","options":[{"label":"A"},{"label":"B"}],"answer":["A"]}]})");
        FAILS(save("reading", R"({"kind":"group","children":[{"kind":"cloze"}]})"), "第 1 小题");
        FAILS(save("cloze", R"({"kind":"cloze","stem":"{{blank:1}}","items":[]})"), "小题有 0 道");
        FAILS(save("seven_five", R"({"kind":"shared_choice","stem":"{{blank:1}}{{blank:2}}","options":[{"label":"A"},{"label":"B"}],"answers":["A","A"]})"), "用了两次");
        save("essay", R"({"kind":"essay","stem":"写","answer_area":{"kind":"grid","count":800}})");
        FAILS(save("essay", R"({"kind":"essay","answer_area":{"kind":"box"}})"), "答题区");
    }

    void searching() {
        bank->save(sample("已知函数 $f(x)=\\sin 2x$，则最小正周期为"));
        bank->save(sample("已知集合 $A=\\{1,2\\}$"));
        bank->save({{"subject", "数学"}, {"grade", "高一"}, {"type_id", "fill"}, {"difficulty", 4}, {"tags", QJsonArray{"易错"}}, {"body", parse(R"json({"kind":"fill","stem":"函数 $y=\\log_2 x$ 的定义域是{{blank:1}}","blanks":[{"answer":"$(0,+\\infty)$"}]})json")}});
        for (auto [word, n] : {std::pair{"已知", 2}, {"函数", 2}, {"函数 周期", 1}, {"sin", 1}, {"log", 1}, {"定义域", 1}, {"知函", 1}, {"frac", 0}, {"\"(", 3}}) QVERIFY2(found(word) == n, word);
        QCOMPARE(count({{"type_id", "fill"}}), 1);
        QCOMPARE(count({{"difficulty", 2}}), 2);
        QCOMPARE(count({{"tag", "易错"}}), 1);
        QCOMPARE(count({{"subject", "物理"}}), 0);
        QCOMPARE(count({{"query", "函数"}, {"type_id", "single_choice"}}), 1);
        QCOMPARE(searchQuery("函数 sin"), "\"函 数\" AND \"sin\" *");
        QCOMPARE(searchQuery("f(x)"), "\"f x\" *");
        QVERIFY(searchQuery("\"\" ()").isEmpty());
        QCOMPARE(searchText(parse(R"({"kind":"cloze","stem":"短文","items":[{"options":[{"label":"A","text":"甲"}],"answer":"A"}],"answers":["B"]})")), "甲 短 文");
    }

    void topicTree() {
        const auto trig = bank->topicAt("数学", {"函数", "三角函数"}), sequence = bank->topicAt("数学", {"数列"}), function = bank->topicAt("数学", {"函数"});
        QCOMPARE(bank->topicAt("数学", {"函数", "三角函数"}), trig);
        const auto a = bank->save(with(sample("三角"), "knowledge_points", QJsonArray{trig, trig}))["id"].toInteger();
        const auto b = add("没归类");
        QCOMPARE(count({{"knowledge_point", function}}), 1);
        QCOMPARE(count({{"unclassified", true}}), 1);
        bank->setTopic({a, b}, sequence, true);
        QCOMPARE(count({{"knowledge_point", sequence}}), 2);
        bank->setTopic({a}, sequence, false);
        QCOMPARE(count({{"knowledge_point", sequence}}), 1);
        FAILS(bank->addTopic("数学", 0, "函数"), "已经有");
        FAILS(bank->renameTopic(sequence, "函数"), "已经有");
        FAILS(bank->moveTopic(function, trig, 0), "下级");
        FAILS(bank->addTopic("物理", function, "力"), "别的学科");
        bank->moveTopic(sequence, 0, 0);
        QCOMPARE(bank->topics("数学").at(0)["name"].toString(), "数列");
        QCOMPARE(bank->topicUsage(function), (QJsonObject{{"topics", 1}, {"questions", 1}}));
        bank->removeTopic(function);
        QCOMPARE(bank->topics("数学").size(), 1);
        QCOMPARE(count({{"unclassified", true}}), 1);
    }
    /// 自带的章节；题目的年级跟着章节，自己填了的以自己为准
    void outlineAndGrades() {
        QDir folder(":/bank/outlines");
        QVERIFY(!folder.entryList().isEmpty());
        for (const auto &name : folder.entryList()) { QFile f(folder.filePath(name)); QVERIFY(f.open(QFile::ReadOnly)); bank->addOutline(QJsonDocument::fromJson(f.readAll()).object()); }
        const auto n = bank->topics().size();
        QVERIFY(n > 80);
        const auto topic = bank->topicAt("数学", {"必修第一册", "函数的概念与性质", "函数的奇偶性"});
        QCOMPARE(bank->topics().size(), n);
        auto q = sample("x");
        q["knowledge_points"] = QJsonArray{topic};
        q.remove("grade");
        q = bank->save(q);
        QVERIFY(q["grade"].isNull());
        QCOMPARE(q["effective_grade"].toString(), "高一上");
        bank->save(sample("自己填了高一"));
        QCOMPARE(count({{"grade", "高一上"}}), 1);
        QCOMPARE(count({{"grade", "高一"}}), 1);
        bank->save(with(sample("都没有"), "grade", ""));
        QCOMPARE(count({{"ungraded", true}}), 1);
        const auto grades = bank->grades();
        QCOMPARE(grades.size(), 3);
        QCOMPARE(grades.at(0)["grade"].toString(), "高一");
        QVERIFY(grades.at(2)["grade"].isNull());
    }

    void exams() {
        const auto a = add("甲"), b = add("乙"), c = add("丙");
        auto item = [](qint64 id, const char *score) { return QJsonObject{{"question_id", id}, {"score", parse(score)}}; };
        QJsonObject p{{"title", " 期中 "}, {"kind", "collected"}, {"grade", "高一上"}, {"held_on", "2026-11"}, {"overrides", QJsonObject{{"学校", "一中"}}},
                      {"sections", QJsonArray{QJsonObject{{"title", "单选题"}, {"items", QJsonArray{item(b, R"({"total":5})"), item(a, R"({"total":5})")}}}, QJsonObject{{"title", "解答题"}, {"note", " "}, {"items", QJsonArray{item(c, R"({"parts":[4,6]})")}}}}}};
        p = bank->savePaper(p);
        const auto id = p["id"].toInteger();
        QCOMPARE(p["title"].toString(), "期中");
        QCOMPARE(bank->list({{"paper", id}}), (Bank::Ids{b, a, c}));
        QCOMPARE(bank->papers().at(0)["total_score"].toDouble(), 20.0);
        QCOMPARE(bank->papersWith(c).at(0)["number"].toInt(), 3);
        // 整份再存一次，内容不变
        const auto again = bank->savePaper(p);
        QCOMPARE(again["sections"].toArray().size(), 2);
        QCOMPARE(bank->list({{"paper", id}}), (Bank::Ids{b, a, c}));
        FAILS(bank->savePaper(with(p, "title", "")), "标题");
        auto twice = p["sections"].toArray();
        twice[1] = QJsonObject{{"title", "又来"}, {"items", QJsonArray{item(a, "{}")}}};
        FAILS(bank->savePaper(with(p, "sections", twice)), "第 3 题和前面的题重复");
        QCOMPARE(bank->list({{"paper", id}}).size(), 3);
        // 在卷里的题彻底删不掉
        bank->remove({a, b});
        QCOMPARE(bank->purge({a}), Bank::Ids{a});
        QCOMPARE(bank->list({{"paper", id}}).size(), 3);
        bank->restore({a, b});
        // 变式换掉卷里的原题，题库里两道都在
        const auto made = bank->saveVariant(a, bodyWith(bank->question(a), "stem", "甲的变式"), id);
        QCOMPARE(bank->list({{"paper", id}}), (Bank::Ids{b, made["id"].toInteger(), c}));
        QCOMPARE(bank->variants(a), Bank::Ids{made["id"].toInteger()});
        QCOMPARE(bank->variants(made["id"].toInteger()), Bank::Ids{a});
        const auto third = bank->saveVariant(made["id"].toInteger(), bank->question(made["id"].toInteger()));
        QCOMPARE(bank->variants(a).size(), 2);
        QCOMPARE(bank->variants(third["id"].toInteger()).first(), a);
        bank->removePaper(id);
        QCOMPARE(bank->papers().size(), 0);
        QCOMPARE(count({}), 5);
    }

    void repeats() {
        const auto topic = bank->topicAt("数学", {"二次函数"});
        const QString stem = "已知函数 $f(x)=x^{2}-4x+3$，求它在区间 $[0,3]$ 上的最大值和最小值";
        auto first = with(sample(stem), "knowledge_points", QJsonArray{topic});
        const auto a = bank->save(first)["id"].toInteger();
        auto level = [&](const QString &text, bool isTagged = false) { auto q = sample(text); if (isTagged) q["knowledge_points"] = QJsonArray{topic}; const auto r = bank->similar(q); return r.isEmpty() ? QString() : r.at(0)["level"].toString(); };
        QCOMPARE(level("已知函数$f(x) = x^{2} - 4x + 3$，求它在区间$[0, 3]$上的最大值和最小值"), "same");
        QCOMPARE(level("已知函数 $f(x)=x^{2}-6x+5$，求它在区间 $[1,7]$ 上的最大值和最小值"), "numbers");
        QCOMPARE(level("在三角形 $ABC$ 中，已知 $a=3$，$b=4$，求 $\\cos C$ 的值"), "");
        // 换了问法：只有出过卷、章节题型都一样才猜
        const QString other = "设 $f(x)=x^{2}-4x+3$，当 $x\\in[0,3]$ 时，求 $f(x)$ 的值域";
        QCOMPARE(level(other, true), "");
        bank->savePaper({{"title", "月考"}, {"sections", QJsonArray{QJsonObject{{"title", "选择"}, {"items", QJsonArray{QJsonObject{{"question_id", a}}}}}}}});
        QCOMPARE(level(other, true), "maybe");
        QCOMPARE(level(other), "");
        // 自己不算和自己重复
        QVERIFY(bank->similar(bank->question(a)).isEmpty());
        // 选项换了次序还是同一道
        auto swapped = sample(stem);
        swapped = bodyWith(swapped, "options", QJsonArray{QJsonObject{{"label", "A"}, {"text", "$2$"}}, QJsonObject{{"label", "B"}, {"text", "$1$"}}});
        QCOMPARE(bank->similar(swapped).at(0)["level"].toString(), "same");
    }

    /// 改题：没动的项原样留着，动过的写回去，答案按结构读
    void editing() {
        const auto type = bank->type("single_choice");
        auto body = sample("原来 $e^x$")["body"].toObject();
        auto change = [](const QJsonArray &path, const QJsonValue &text) { return QJsonObject{{"path", path}, {text.isArray() ? "options" : "text", text}}; };
        const QJsonObject before{{"changes", QJsonArray{change({"stem"}, "原来 $e^{x}$"), change({"options"}, QJsonArray{"$1$", "$2$"}), change({"answer"}, "A"), change({"solution"}, "略")}}};
        QCOMPARE(bank->edited(type, body, before, before), body);
        auto after = QJsonObject{{"changes", QJsonArray{change({"stem"}, "原来 $e^{x}$"), change({"options"}, QJsonArray{"$1$", "$2$", "丙![](asset:图1)", "![](asset:图1)"}), change({"answer"}, "c"), change({"solution"}, "详解")}},
                                 {"pictures", QJsonObject{{"图1", QString::fromLatin1(QByteArray("<svg viewBox='0 0 9 9'/>").toBase64())}}}};
        body = bank->edited(type, body, before, after);
        QCOMPARE(body["stem"].toString(), "原来 $e^x$");
        QCOMPARE(body["answer"].toArray(), QJsonArray{"C"});
        QCOMPARE(body["options"].toArray().size(), 4);
        QCOMPARE(pictureKeys(body).size(), 2);
        QVERIFY(body["options"].toArray().at(3)["figure"].toString().endsWith(".svg"));
        bank->save(with(sample("x"), "body", body));
        FAILS(bank->edited(type, body, before, {{"changes", QJsonArray{change({"answer"}, "Z")}}}), "不是已有的选项");
        // 填空：多一个空就多一格答案
        const auto fill = bank->type("fill");
        body = bank->edited(fill, bodyFor(fill), {}, {{"changes", QJsonArray{change({"stem"}, "{{blank:1}}和{{blank:2}}"), change({"answer"}, "$1$；$2$")}}});
        QCOMPARE(body["blanks"].toArray(), (QJsonArray{QJsonObject{{"answer", "$1$"}}, QJsonObject{{"answer", "$2$"}}}));
        body = bank->edited(fill, body, {}, {{"changes", QJsonArray{change({"answer"}, "$(1,2)$，3")}}});
        QCOMPARE(body["blanks"].toArray(), (QJsonArray{QJsonObject{{"answer", "$(1,2)$"}}, QJsonObject{{"answer", "3"}}}));
        // 公式、括号里的分号和逗号是答案的一部分
        body = bank->edited(fill, body, {}, {{"changes", QJsonArray{change({"answer"}, "$a；b$；(1，2)")}}});
        QCOMPARE(body["blanks"].toArray(), (QJsonArray{QJsonObject{{"answer", "$a；b$"}}, QJsonObject{{"answer", "(1，2)"}}}));
        // 删掉一个空，两个答案都还在
        const auto fewer = bank->edited(fill, body, {}, {{"changes", QJsonArray{change({"stem"}, "和{{blank:1}}")}}});
        QCOMPARE(fewer["blanks"].toArray(), (QJsonArray{QJsonObject{{"answer", "$a；b$；(1，2)"}}}));
        // 分不成两份就不猜
        body = bank->edited(fill, body, {}, {{"changes", QJsonArray{change({"answer"}, "1，2，3")}}});
        QCOMPARE(body["blanks"].toArray()[0].toObject()["answer"].toString(), QString("1，2，3"));
        // 每种内置题型的空题目，补上题干都能存
        for (const QJsonValue t : bank->types()) { auto b = bodyFor(t.toObject()); if (!b["stem"].toString().contains("blank")) b["stem"] = "题"; checkBody(t.toObject(), b); }
    }
    void composing() {
        const auto topic = bank->topicAt("数学", {"函数"});
        QList<QJsonObject> all;
        for (auto text : {"一次函数 $y=2x+1$ 的图象与坐标轴围成的面积", "一次函数 $y=3x+5$ 的图象与坐标轴围成的面积", "完全不同的一道题，讲的是数列求和"}) all << with(sample(text), "knowledge_points", QJsonArray{topic});
        const auto ids = bank->saveAll(all);
        const auto fill = bank->save({{"subject", "数学"}, {"type_id", "fill"}, {"body", parse(R"({"kind":"fill","stem":"{{blank:1}}","blanks":[{"answer":"1"}]})")}})["id"].toInteger();
        auto id = [](const QJsonObject &p) { return p["id"].toInteger(); };
        const auto old = id(bank->savePaper({{"title", "以前的"}})), now = id(bank->savePaper({{"title", "这次的"}}));
        bank->addToPaper(old, {ids[0]});
        auto p = bank->addToPaper(now, {fill, ids[1]});
        // 单选在填空前面；再加一次不重复
        QCOMPARE(p["sections"].toArray().at(0)["title"].toString(), "单选题");
        p = bank->addToPaper(now, {ids[1], ids[2]});
        QCOMPARE(bank->list({{"paper", now}}), (Bank::Ids{ids[1], ids[2], fill}));
        QCOMPARE(bank->substitutes(ids[1], {ids[1], ids[2], fill}), Bank::Ids{ids[0]});
        // 没出过的在前
        bank->removePaper(now);
        QCOMPARE(bank->substitutes(ids[1], {}), (Bank::Ids{ids[2], ids[0]}));
        p = bank->savePaper({{"title", "分值"}, {"sections", QJsonArray{QJsonObject{{"title", "选择"}, {"items", QJsonArray{QJsonObject{{"question_id", ids[0]}, {"score", QJsonObject{{"total", 5}}}}}}}, QJsonObject{{"title", "填空"}, {"items", QJsonArray{QJsonObject{{"question_id", fill}}}}}}}});
        const auto sheet = bank->sheet(p, {{"place", "none"}}, false);
        QCOMPARE(sheet["sections"].toArray().size(), 2);
        QCOMPARE(sheet["sections"][0]["questions"][0]["score"].toDouble(), 5.0);
        QVERIFY(!sheet.contains("subtitle"));
        // 放进文档的题记着来源：改章节、难度不算改过，改内容才算；放进回收站就找不到了
        const auto from = sheet["sections"][0]["questions"][0]["source"].toString();
        bool isChanged = true;
        QCOMPARE(bank->find(from, &isChanged), ids[0]);
        QVERIFY(!isChanged);
        bank->save(with(bank->question(ids[0]), "difficulty", 5));
        QVERIFY(bank->find(from, &isChanged) == ids[0] && !isChanged);
        const auto was = bank->question(ids[0]);
        bank->save(with(was, "body", bodyWith(was["body"].toObject(), "stem", "改过的题干")));
        QVERIFY(bank->find(from, &isChanged) == ids[0] && isChanged);
        bank->remove({ids[0]});
        QCOMPARE(bank->find(from), 0);
        bank->restore({ids[0]});
        QCOMPARE(bank->find(""), 0);
        QCOMPARE(bank->find("别的库的题 123"), 0);
        // 按入库时间找
        QCOMPARE(bank->list({{"since", "2000-01-01T00:00:00Z"}}).size(), bank->list().size());
        QVERIFY(bank->list({{"since", "2999-01-01T00:00:00Z"}}).isEmpty());
    }

    void questionTypes() {
        QCOMPARE(bank->types().size(), 13);
        QCOMPARE(bank->type("multi_choice")["scoring"].toObject()["full"].toInt(), 6);
        auto mine = bank->saveType({{"name", "双选题"}, {"base", "choice"}, {"multiple", true}, {"min_answers", 2}, {"label_style", "circled"}});
        QCOMPARE(bank->types().size(), 14);
        FAILS(bank->saveType({{"name", "双选题"}, {"base", "judge"}}), "已经有");
        FAILS(bank->saveType({{"name", "x"}, {"base", "nope"}}), "基本结构");
        bank->save(with(bodyWith(sample("x"), "answer", QJsonArray{"A", "B"}), "type_id", mine["id"]));
        FAILS(bank->removeType(mine["id"].toString()), "1 道题");
        auto single = bank->type("single_choice");
        single["name"] = "单项选择";
        QVERIFY(bank->saveType(single)["modified"].toBool());
        bank->removeType("single_choice");
        QCOMPARE(bank->type("single_choice")["name"].toString(), "单选题");
        QCOMPARE(optionLabels("circled", "", 3), (QStringList{"①", "②", "③"}));
        QCOMPARE(optionLabels("custom", "甲，乙 丙", 4), (QStringList{"甲", "乙", "丙", "4"}));
    }

    void pictures() {
        const auto png = QByteArray::fromHex("89504e470d0a1a0a0000000d4948445200000001000000020806000000000000");
        const auto a = bank->addPicture(png);
        QCOMPARE(a["height"].toDouble(), 2.0);
        QCOMPARE(bank->addPicture(png), a);
        const auto svg = bank->addPicture("<svg viewBox='0 0 120 80'><circle r='3'/></svg>");
        QCOMPARE(svg["width"].toDouble(), 120.0);
        FAILS(bank->addPicture("hello"), "格式");
        QVERIFY(!bank->pictureFile(a["key"].toString()).isEmpty());
        QVERIFY(bank->pictureFile("../library.sqlite").isEmpty());
        const auto q = bank->save(bodyWith(sample("看图"), "figures", QJsonArray{QJsonObject{{"asset", svg["key"]}}}));
        const auto f = q["body"]["figures"][0];
        QCOMPARE(f["aspect"].toDouble(), 0.67);
        QCOMPARE(f["width"].toDouble(), 0.5);
        QCOMPARE(f["wrap"].toString(), "right");
        QCOMPARE(bank->sweepPictures(), 1);
        QVERIFY(bank->pictureFile(a["key"].toString()).isEmpty());
        QVERIFY(!bank->pictureFile(svg["key"].toString()).isEmpty());
    }
    void formatted() {
        const auto id = add("x");
        bank->setRich(id, "[1]");
        QCOMPARE(bank->rich(id), "[1]");
        bank->save(bodyWith(bank->question(id), "stem", "y"));
        QVERIFY(bank->rich(id).isEmpty());
    }

    /// 旧版的题库打不开，一个字节也不动
    void oldFolder() {
        const auto from = dir->path() + "/旧题库";
        QDir().mkpath(from + "/assets");
        sqlite3 *db;
        sqlite3_open((from + "/library.sqlite").toUtf8(), &db);
        for (int i = 0; i < 5; ++i) execute(db, migrations()[i]);
        execute(db, R"(PRAGMA user_version = 5; INSERT INTO questions (subject, type_id, body, uuid) VALUES ('数学', 'judge', '{"kind":"judge","stem":"旧题"}', 'u'); INSERT INTO questions_fts (rowid, text) VALUES (1, '旧 题'))");
        sqlite3_close(db);
        QFile before(from + "/library.sqlite");
        QVERIFY(before.open(QFile::ReadOnly));
        const auto bytes = before.readAll();
        FAILS(Bank{from}, "旧版");
        before.seek(0);
        QCOMPARE(before.readAll(), bytes);
    }

    /// 一万道题：存、搜、列、查重都要快
    void large() {
        QElapsedTimer t;
        t.start();
        {
            // 导入时一批一起存
            const auto topic = bank->topicAt("数学", {"函数"});
            QList<QJsonObject> all;
            for (int i = 0; i < 10000; ++i) all << with(sample(QString("已知函数 $f(x)=x^{%1}-%2x$，求 $f(%3)$ 的值，第 %4 组").arg(i % 7 + 2).arg(i % 97).arg(i % 13).arg(QChar(0x4E00 + i))), "knowledge_points", QJsonArray{topic});
            bank->saveAll(all);
        }
        const auto saved = t.restart();
        QCOMPARE(found("函数 求"), 10000);
        const auto searched = t.restart();
        const auto ids = bank->list({{"knowledge_point", bank->topicAt("数学", {"函数"})}});
        const auto listed = t.restart();
        for (int i = 0; i < 50; ++i) bank->question(ids[i]);
        const auto read = t.restart();
        bank->similar(sample("已知函数 $f(x)=x^{3}-5x$，求 $f(2)$ 的值"));
        const auto compared = t.elapsed();
        qInfo("一万道：存 %lld 毫秒，搜 %lld，列一章 %lld，读 50 道 %lld，查重 %lld", saved, searched, listed, read, compared);
        QVERIFY(saved < 15000 && searched < 300 && listed < 300 && read < 100 && compared < 300);
    }
};

QTEST_GUILESS_MAIN(BankTests)
#include "BankTests.moc"
