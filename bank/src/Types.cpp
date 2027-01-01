#include "Bank.h"
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QSaveFile>
#include <algorithm>

// 题型 = 名称 + 基本结构 + 一组默认设置。基本结构的规则写在这里；内置题型在 types.json，
// 老师改过的内置题型和自己建的存在题库的 types/<id>.json，删掉文件就恢复原样。

static QString baseName(const QString &base) {
    static const QHash<QString, QString> names{{"choice", "选择"}, {"judge", "判断"}, {"fill", "填空"}, {"solution", "解答"}, {"group", "题组"}, {"cloze", "完形填空"}, {"shared_choice", "共用选项"}, {"essay", "作文"}};
    return names.value(base);
}
/// 没写的项用默认值补齐
static QJsonObject filled(const QJsonObject &given) {
    QJsonObject t{{"base", "choice"}, {"multiple", false}, {"min_answers", 1}, {"option_count", 4}, {"label_style", "upper"}, {"custom_labels", ""}, {"shuffle", true}, {"statements", false}};
    QJsonObject scoring{{"full", 0}, {"partial", "none"}, {"partial_score", 0}, {"per_blank", 0}}, layout{{"option_columns", 0}, {"answer_lines", 0}, {"section_title", ""}};
    for (auto it = given.begin(); it != given.end(); ++it) t[it.key()] = it.value();
    for (auto [key, base] : {std::pair{"scoring", &scoring}, {"layout", &layout}}) { const auto o = given[key].toObject(); for (auto it = o.begin(); it != o.end(); ++it) (*base)[it.key()] = it.value(); t[key] = *base; }
    return t;
}
static const QJsonArray &builtIn() {
    static const QJsonArray all = [] {
        QFile f(":/bank/types.json");
        QJsonArray out;
        if (f.open(QFile::ReadOnly)) for (const QJsonValue t : QJsonDocument::fromJson(f.readAll()).object()["types"].toArray()) { auto o = filled(t.toObject()); o["builtin"] = true; o["modified"] = false; out << o; }
        return out;
    }();
    return all;
}
QJsonObject builtInType(const QString &id) {
    for (const QJsonValue t : builtIn()) if (t["id"] == id) return t.toObject();
    return {};
}
static QJsonObject readType(const QString &folder, const QString &id) {
    QFile f(folder + "/types/" + id + ".json");
    if (!f.open(QFile::ReadOnly)) return {};
    // 读不懂的文件先当没有，不让整个题库打不开
    const auto given = QJsonDocument::fromJson(f.readAll()).object();
    if (given.isEmpty()) return {};
    auto o = filled(given);
    o["id"] = id;
    return o;
}

QJsonArray Bank::types() const {
    if (kindsRead.isValid() && kindsRead.elapsed() < 2000) return kinds;
    QJsonArray out;
    QStringList known;
    for (const QJsonValue v : builtIn()) {
        const auto b = v.toObject();
        known << b["id"].toString();
        auto mine = readType(root, known.back());
        if (mine.isEmpty()) { out << b; continue; }
        mine["base"] = b["base"];
        mine["builtin"] = mine["modified"] = true;
        out << mine;
    }
    QList<QJsonObject> own;
    for (const auto &f : QDir(root + "/types").entryList({"*.json"}, QDir::Files)) {
        const auto id = f.chopped(5);
        if (known.contains(id)) continue;
        if (auto o = readType(root, id); !baseName(o["base"].toString()).isEmpty()) { o["builtin"] = o["modified"] = false; own << o; }
    }
    std::sort(own.begin(), own.end(), [](const auto &a, const auto &b) { return a["name"].toString() < b["name"].toString(); });
    for (const auto &o : own) out << o;
    kindsRead.start();
    return kinds = out;
}
QJsonObject Bank::type(const QString &id) const {
    for (const QJsonValue t : types()) if (t["id"] == id) return t.toObject();
    fail("没有“" + id + "”这个题型");
}

static QStringList customLabels(const QString &text) { static const QRegularExpression gap("[ ,，、]+"); return text.split(gap, Qt::SkipEmptyParts); }
QStringList optionLabels(const QString &style, const QString &custom, int n) {
    static const QHash<QString, QStringList> sets{{"lower", QString("a b c d e f g h i j").split(' ')}, {"circled", QString("① ② ③ ④ ⑤ ⑥ ⑦ ⑧ ⑨ ⑩").split(' ')}, {"tiangan", QString("甲 乙 丙 丁 戊 己 庚 辛 壬 癸").split(' ')}};
    const auto set = style == "custom" ? customLabels(custom) : sets.value(style, QString("A B C D E F G H I J").split(' '));
    QStringList out;
    for (int i = 0; i < n; ++i) out << (i < set.size() ? set[i] : QString::number(i + 1));
    return out;
}

QJsonObject Bank::checkedType(QJsonObject t) {
    t = filled(t);
    const auto name = t["name"].toString().trimmed(), base = t["base"].toString();
    t["name"] = name;
    if (name.isEmpty()) fail("题型要有名称");
    if (baseName(base).isEmpty()) fail("不认识的基本结构“" + base + "”");
    if (!QStringList{"upper", "lower", "circled", "tiangan", "custom"}.contains(t["label_style"].toString())) fail("不认识的标签样式“" + t["label_style"].toString() + "”");
    if (const int n = t["option_count"].toInt(); QStringList{"choice", "cloze", "shared_choice"}.contains(base) && (n < 2 || n > 10)) fail("选项个数应该在 2 到 10 之间");
    if (t["label_style"] == "custom" && customLabels(t["custom_labels"].toString()).isEmpty()) fail("自定义标签要填几个，用空格分开");
    t["min_answers"] = t["multiple"].toBool() ? std::max(t["min_answers"].toInt(), 1) : 1;
    if (!QList<int>{0, 1, 2, 4}.contains(t["layout"].toObject()["option_columns"].toInt(-1))) fail("选项列数只能是自动、1、2、4");
    if (!QStringList{"none", "per_correct", "fixed"}.contains(t["scoring"].toObject()["partial"].toString())) fail("不认识的部分得分规则");
    return t;
}

QJsonObject Bank::saveType(QJsonObject t) {
    t = checkedType(std::move(t));
    const auto name = t["name"].toString();
    const bool isNew = t["id"].toString().isEmpty();
    if (isNew) t["id"] = "t-" + newUuid().left(8);
    const auto id = t["id"].toString();
    if (!isNew) if (const auto old = type(id); old["builtin"].toBool() && old["base"] != t["base"]) fail("内置题型不能换基本结构，可以复制一个再改");
    for (const QJsonValue x : types()) if (x["id"] != id && x["name"] == name) fail("已经有叫“" + name + "”的题型了");
    writeType(t);
    touch();
    return type(id);
}

void Bank::writeType(QJsonObject t) {
    // 这两项是推算出来的，不写进文件
    t.remove("builtin");
    t.remove("modified");
    QSaveFile f(root + "/types/" + t["id"].toString() + ".json");
    const auto bytes = QJsonDocument(t).toJson();
    if (!f.open(QFile::WriteOnly) || f.write(bytes) != bytes.size() || !f.commit()) fail("题型存不下来：" + f.errorString());
    kindsRead.invalidate();
}
void Bank::removeType(const QString &id) {
    const auto t = type(id);
    if (!t["builtin"].toBool()) {
        Query q(db, "SELECT count(*) FROM questions WHERE type_id = ?");
        q.bind(id).next();
        if (q.number(0)) fail(QString("有 %1 道题是“%2”，先把它们改成别的题型再删").arg(q.number(0)).arg(t["name"].toString()));
    }
    QFile::remove(root + "/types/" + id + ".json");
    kindsRead.invalidate();
    touch();
}

// ---- 题目内容合不合结构 ----
// 答案可以先空着，录题时常常还没有；写了就要对得上。

static QString words(const QJsonObject &o, const char *key) {
    const auto v = o[key];
    if (!v.isUndefined() && !v.isNull() && !v.isString()) fail(QString("“%1”应该是文字").arg(key));
    return v.toString();
}
static QJsonArray listed(const QJsonObject &o, const char *key, const QString &what) {
    const auto v = o[key];
    if (!v.isUndefined() && !v.isNull() && !v.isArray()) fail(what + "应该是列表");
    return v.toArray();
}
static QStringList wordList(const QJsonObject &o, const char *key, const QString &what) {
    QStringList out;
    for (const QJsonValue x : listed(o, key, what)) { if (!x.isString()) fail(what + "应该是文字"); out << x.toString(); }
    return out;
}
static bool isMissing(const QJsonValue &v) { return v.isUndefined() || v.isNull(); }
static int blanks(const QJsonObject &body, const QString &what) {
    static const QRegularExpression mark("\\{\\{blank:\\s*\\d+\\s*\\}\\}");
    const int n = int(words(body, "stem").count(mark));
    if (!n) fail(what + "的题干里要用 {{blank:1}} 标出空");
    return n;
}
static QStringList checkOptions(const QJsonValue &v, const QString &owner) {
    if (!v.isArray()) fail(owner + "要有选项");
    const auto options = v.toArray();
    if (options.size() < 2) fail(owner + "至少要有两个选项");
    QStringList labels;
    for (qsizetype i = 0; i < options.size(); ++i) {
        const auto o = options[i].toObject();
        const auto label = o["label"].toString();
        if (label.trimmed().isEmpty()) fail(QString("%1第 %2 个选项没有标签").arg(owner).arg(i + 1));
        if (labels.contains(label)) fail(QString("%1的选项标签“%2”重复了").arg(owner, label));
        labels << label;
        words(o, "text");
        words(o, "figure");
    }
    return labels;
}
static void checkFigures(const QJsonObject &body) {
    if (const auto l = body["figure_layout"]; !isMissing(l) && !QStringList{"below", "row", "right"}.contains(l.toString())) fail("配图摆法只能是题干下方（below）、并排（row）、右侧（right）");
    if (const auto c = body["figure_columns"]; !isMissing(c)) {
        if (!c.isObject()) fail("“figure_columns”应该是对象");
        const auto o = c.toObject();
        for (auto it = o.begin(); it != o.end(); ++it) { bool ok; it.key().toUInt(&ok); if (!ok || it->toInt() < 1 || it->toInt() > 6) fail("每行几张图应该是 1 到 6"); }
    }
    int n = 0;
    for (const QJsonValue v : listed(body, "figures", "配图“figures”")) {
        const auto f = v.toObject();
        const auto who = QString("第 %1 张图").arg(++n);
        if (f["asset"].toString().isEmpty()) fail(who + "没有指定图片");
        if (const auto w = f["width"]; !isMissing(w)) { if (!w.isDouble()) fail(who + "的宽度应该是数字"); if (w.toDouble() < 0.05 || w.toDouble() > 1) fail(who + "的宽度应该在 5% 到 100% 之间"); }
        words(f, "caption");
        if (const auto at = f["at"]; !isMissing(at) && at.toInteger(-1) < 0) fail(who + "的位置应该是段落序号（0、1、2…）");
        if (f.contains("wrap") && !QStringList{"none", "left", "right"}.contains(f["wrap"].toString())) fail(who + "的环绕方式只能是 none、left、right");
        if (f.contains("align") && !QStringList{"left", "center", "right"}.contains(f["align"].toString())) fail(who + "的对齐只能是 left、center、right");
    }
}
static void checkParts(const QJsonObject &body, const QString &owner) {
    words(body, "answer");
    int n = 0;
    for (const QJsonValue v : listed(body, "parts", "小问“parts”")) {
        const auto name = QString("第 (%1) 问").arg(++n);
        if (!v.isObject()) fail(owner + "的" + name + "格式不对");
        const auto part = v.toObject();
        words(part, "stem");
        words(part, "solution");
        try { checkFigures(part); } catch (const BankError &e) { fail(name + "：" + e.text); }
        checkParts(part, name);
    }
}
static void checkChoice(const QJsonObject &type, const QJsonObject &body) {
    wordList(body, "statements", "命题");
    const auto labels = checkOptions(body["options"], "选择题");
    const auto answer = body["answer"];
    if (isMissing(answer)) return;
    if (!answer.isArray()) fail("选择题的答案应该是选项标签的列表");
    for (const QJsonValue a : answer.toArray()) if (!labels.contains(a.toString())) fail("答案“" + a.toString() + "”不是已有的选项");
    const auto n = answer.toArray().size();
    const auto name = type["name"].toString();
    if (!type["multiple"].toBool() && n > 1) fail(name + "只能有一个答案");
    if (type["multiple"].toBool() && n && n < type["min_answers"].toInt(1)) fail(QString("%1的答案至少要 %2 个").arg(name).arg(type["min_answers"].toInt()));
}

void checkBody(const QJsonObject &type, const QJsonObject &body) {
    const auto base = type["base"].toString(), kind = body["kind"].toString();
    if (kind != base) fail(QString("题型“%1”的内容应该是 %2 结构，现在是“%3”").arg(type["name"].toString(), base, kind));
    words(body, "stem");
    words(body, "solution");
    words(body, "brief");
    checkFigures(body);
    if (base == "choice") checkChoice(type, body);
    else if (base == "judge") { if (const auto a = body["answer"]; !isMissing(a) && !a.isBool()) fail("判断题的答案应该是“对”或“错”"); }
    else if (base == "fill") {
        const int n = blanks(body, "填空题");
        const auto given = listed(body, "blanks", "填空题的“blanks”");
        for (const QJsonValue b : given) { words(b.toObject(), "answer"); words(b.toObject(), "hint"); }
        if (given.size() != n) fail(QString("题干里有 %1 个空，答案有 %2 个").arg(n).arg(given.size()));
    } else if (base == "solution") {
        const auto conditions = wordList(body, "conditions", "条件"), answers = wordList(body, "condition_answers", "按条件给的答案");
        if (!answers.isEmpty() && answers.size() != conditions.size()) fail(QString("有 %1 个可选条件，按条件给的答案有 %2 个").arg(conditions.size()).arg(answers.size()));
        checkParts(body, "题");
    } else if (base == "group") {
        words(body, "audio");
        int n = 0;
        for (const QJsonValue v : listed(body, "children", "题组的小题")) {
            const auto child = v.toObject();
            const auto k = child["kind"].toString();
            const auto who = QString("题组的第 %1 小题").arg(++n);
            if (!QStringList{"choice", "judge", "fill", "solution", "essay"}.contains(k)) fail(who + "结构不对（“" + k + "”）");
            try { checkBody({{"name", baseName(k)}, {"base", k}, {"multiple", child["multiple"].toBool()}, {"min_answers", 1}}, child); } catch (const BankError &e) { fail(who + "：" + e.text); }
        }
    } else if (base == "cloze") {
        const int n = blanks(body, "完形填空");
        if (!body["items"].isArray()) fail("完形填空要有每个空的选项（items）");
        const auto items = body["items"].toArray();
        if (items.size() != n) fail(QString("短文里有 %1 个空，小题有 %2 道").arg(n).arg(items.size()));
        for (int i = 0; i < n; ++i) {
            const auto who = QString("第 %1 空").arg(i + 1);
            const auto labels = checkOptions(items[i]["options"], who);
            if (const auto a = items[i]["answer"]; !isMissing(a) && !labels.contains(a.toString())) fail(who + "的答案不是已有的选项");
        }
    } else if (base == "shared_choice") {
        const int n = blanks(body, "这道题");
        const auto labels = checkOptions(body["options"], "共用选项");
        if (labels.size() < n) fail(QString("有 %1 个空，选项只有 %2 个").arg(n).arg(labels.size()));
        const auto answers = listed(body, "answers", "答案");
        if (isMissing(body["answers"])) return;
        if (answers.size() != n) fail(QString("有 %1 个空，答案有 %2 个").arg(n).arg(answers.size()));
        QStringList used;
        for (int i = 0; i < n; ++i) {
            if (answers[i].isNull()) continue;
            const auto a = answers[i].toString();
            if (!labels.contains(a)) fail(QString("第 %1 空的答案不是已有的选项").arg(i + 1));
            if (used.contains(a)) fail("选项“" + a + "”用了两次");
            used << a;
        }
    } else if (base == "essay") {
        words(body, "sample");
        if (const auto area = body["answer_area"]; !isMissing(area)) {
            if (!QStringList{"lines", "grid"}.contains(area["kind"].toString())) fail("答题区只能是横线（lines）或方格（grid）");
            if (area["count"].toInt() > 3000) fail("答题区太大了");
        }
    } else fail("不认识的基本结构“" + base + "”");
}
