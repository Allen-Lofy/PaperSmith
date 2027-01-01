#include "Bank.h"
#include <QRegularExpression>
#include <functional>

// 改题：给新题搭架子、换题型、把编辑区里改过的各项写回题目内容

static QJsonArray blankOptions(const QJsonObject &type, const QJsonArray &old = {}) {
    const int n = std::max(type["option_count"].toInt(4), 2);
    const auto labels = optionLabels(type["label_style"].toString(), type["custom_labels"].toString(), std::max<int>(n, old.size()));
    QJsonArray out;
    for (qsizetype i = 0; i < labels.size(); ++i) { auto o = old.at(i).toObject(); o["label"] = labels[i]; o["text"] = o["text"].toString(); out << o; }
    return out;
}
static int blankCount(const QString &stem) { static const QRegularExpression mark("\\{\\{blank:"); return int(stem.count(mark)); }
/// 几个空的答案写在一行里，拆到各个空。写法和核心的 Document.gapAnswer 一致：用分号隔开；没用分号时，逗号、顿号正好分成那么多份也认。
/// 公式里和括号里的不算。两个分号连写是明确的分隔，一个空的答案里可以有分号
static QStringList gapAnswers(const QString &text, int count) {
    if (text.contains("；；")) return text.split("；；");
    if (count < 2) return {text};
    auto split = [&](const QString &marks) {
        QStringList out{""};
        bool isMath = false;
        int depth = 0;
        for (const QChar c : text) {
            if (c == '$') isMath = !isMath;
            else if (!isMath && QString("([{（【").contains(c)) ++depth;
            else if (!isMath && QString(")]}）】").contains(c)) depth = qMax(0, depth - 1);
            if (!isMath && !depth && marks.contains(c)) out << ""; else out.last() += c;
        }
        return out;
    };
    const auto parts = split("；;"), loose = split("，,、");
    return parts.size() == 1 && loose.size() == count ? loose : parts;
}

QJsonObject bodyFor(const QJsonObject &type, const QJsonObject &old) {
    const auto base = type["base"].toString();
    if (old["kind"] == base && base != "choice") return old;
    QJsonObject out{{"kind", base}, {"stem", old["stem"].toString()}, {"solution", old["solution"].toString()}};
    for (auto key : {"brief", "figures", "figure_layout", "figure_columns"}) if (old.contains(key)) out[key] = old[key];
    if (base == "choice") {
        out["options"] = old["options"].isArray() ? old["options"] : QJsonValue(blankOptions(type));
        out["multiple"] = type["multiple"];
        auto answer = old["kind"] == base ? old["answer"].toArray() : QJsonArray();
        if (!type["multiple"].toBool()) while (answer.size() > 1) answer.removeLast();
        out["answer"] = answer;
        if (type["statements"].toBool()) out["statements"] = old["statements"].isArray() ? old["statements"] : QJsonValue(QJsonArray{"", ""});
        else if (old.contains("statements")) out["statements"] = old["statements"];
    } else if (base == "fill") {
        if (!blankCount(out["stem"].toString())) out["stem"] = out["stem"].toString() + "{{blank:1}}";
        QJsonArray blanks;
        for (int i = 0; i < blankCount(out["stem"].toString()); ++i) blanks << QJsonObject{{"answer", ""}};
        out["blanks"] = blanks;
    } else if (base == "solution") { out["answer"] = old["answer"].toString(); out["parts"] = old["parts"].toArray(); }
    else if (base == "group") out["children"] = QJsonArray{QJsonObject{{"kind", "choice"}, {"stem", ""}, {"options", blankOptions({{"option_count", 4}})}, {"answer", QJsonArray()}}};
    else if (base == "cloze") { out["stem"] = out["stem"].toString() + "{{blank:1}}"; out["items"] = QJsonArray{QJsonObject{{"options", blankOptions({{"option_count", 4}})}}}; }
    else if (base == "shared_choice") { out["stem"] = out["stem"].toString() + "{{blank:1}}"; out["options"] = blankOptions(type); out["answers"] = QJsonArray{QJsonValue()}; }
    else if (base == "essay") { out["sample"] = ""; out["answer_area"] = QJsonObject{{"kind", "lines"}, {"count", type["layout"]["answer_lines"].toInt(15)}}; }
    return out;
}

/// 编辑区里“答案”那一行怎么读，看题目是哪种结构
static void readAnswer(QJsonObject &o, const QString &text) {
    const auto kind = o["kind"].toString(), t = text.simplified();
    auto numbered = [&](int n) {
        // “1．A　2．B”
        static const QRegularExpression each("(\\d+)\\s*[．.、]\\s*([A-Za-z]?)");
        QJsonArray list;
        for (int i = 0; i < n; ++i) list << QJsonValue();
        for (const auto &m : each.globalMatch(t)) if (const int i = m.captured(1).toInt() - 1; i >= 0 && i < n && !m.captured(2).isEmpty()) list[i] = m.captured(2).toUpper();
        return list;
    };
    if (kind == "choice") {
        QJsonArray found;
        QString rest = t;
        for (const QJsonValue v : o["options"].toArray()) if (const auto l = v["label"].toString(); !l.isEmpty() && rest.contains(l, Qt::CaseInsensitive)) { found << l; rest.remove(l, Qt::CaseInsensitive); }
        rest.remove(QRegularExpression("[\\s,，、;；]"));
        if (!rest.isEmpty()) fail("答案“" + rest + "”不是已有的选项");
        o["answer"] = found;
    } else if (kind == "judge") {
        if (t.isEmpty()) o.remove("answer");
        else if (QStringList{"对", "√", "正确", "T", "是"}.contains(t)) o["answer"] = true;
        else if (QStringList{"错", "×", "错误", "F", "否"}.contains(t)) o["answer"] = false;
        else fail("判断题的答案写“对”或“错”");
    } else if (kind == "fill") {
        const int count = blankCount(o["stem"].toString());
        const auto given = gapAnswers(text, count);
        auto old = o["blanks"].toArray();
        QJsonArray blanks;
        for (int i = 0; i < blankCount(o["stem"].toString()); ++i) { auto b = old.at(i).toObject(); b["answer"] = i < given.size() ? given[i].trimmed() : QString(); blanks << b; }
        // 多写的接在最后一个空后面，不丢
        if (!blanks.isEmpty() && given.size() > blanks.size()) { auto b = blanks.last().toObject(); b["answer"] = b["answer"].toString() + "；" + given.mid(blanks.size()).join("；"); blanks[blanks.size() - 1] = b; }
        o["blanks"] = blanks;
    } else if (kind == "shared_choice") o["answers"] = numbered(blankCount(o["stem"].toString()));
    else if (kind == "cloze") {
        auto items = o["items"].toArray();
        const auto list = numbered(int(items.size()));
        for (qsizetype i = 0; i < items.size(); ++i) { auto x = items[i].toObject(); x["answer"] = list[i]; items[i] = x; }
        o["items"] = items;
    } else o["answer"] = text;
}

static QJsonValue put(QJsonValue at, const QStringList &path, qsizetype n, const std::function<QJsonValue(const QJsonValue &)> &change) {
    if (n == path.size()) return change(at);
    if (at.isArray()) { auto a = at.toArray(); const int i = path[n].toInt(); if (i < a.size()) a[i] = put(a[i], path, n + 1, change); return a; }
    auto o = at.toObject();
    o[path[n]] = put(o[path[n]], path, n + 1, change);
    return o;
}

QJsonObject Bank::edited(const QJsonObject &type, QJsonObject body, const QJsonObject &before, const QJsonObject &after) {
    // 新插进来的图先存好，正文里换成题库的名字
    QHash<QString, QString> names;
    const auto pictures = after["pictures"].toObject();
    for (auto it = pictures.begin(); it != pictures.end(); ++it) names["asset:" + it.key() + ")"] = "asset:" + addPicture(QByteArray::fromBase64(it->toString().toLatin1()))["key"].toString() + ")";
    auto renamed = [&](QString t) { for (auto it = names.begin(); it != names.end(); ++it) t.replace(it.key(), it.value()); return t; };

    QHash<QString, QJsonValue> was;
    auto key = [](const QJsonValue &c) { QStringList p; for (const QJsonValue x : c["path"].toArray()) p << x.toString(); return p; };
    for (const QJsonValue c : before["changes"].toArray()) was[key(c).join("/")] = c;
    QList<std::pair<QStringList, QString>> answers;
    for (const QJsonValue c : after["changes"].toArray()) {
        const auto path = key(c);
        // 没动过的不写，免得公式换了一种写法
        if (c == was.value(path.join("/"))) {
            // 只改了图的，文字没变，也要换成新的那张
            QString all = c["text"].toString();
            for (const QJsonValue t : c["options"].toArray()) all += t.toString();
            if (renamed(all) == all) continue;
        }
        if (path.last() == "answer") { answers << std::pair{path, renamed(c["text"].toString())}; continue; }
        if (path.last() == "options") {
            body = put(body, path, 0, [&](const QJsonValue &old) {
                const auto texts = c["options"].toArray();
                auto list = blankOptions({{"option_count", 2}}, old.toArray());
                const auto labels = optionLabels(type["label_style"].toString("upper"), type["custom_labels"].toString(), int(texts.size()));
                static const QRegularExpression only("^!\\[\\]\\(asset:([^)]*)\\)");
                QJsonArray out;
                for (qsizetype i = 0; i < texts.size(); ++i) {
                    auto o = i < old.toArray().size() ? list[i].toObject() : QJsonObject();
                    auto text = renamed(texts[i].toString());
                    o.remove("figure");
                    if (const auto m = only.match(text); m.hasMatch()) { o["figure"] = m.captured(1); text = text.mid(m.capturedLength()).trimmed(); }
                    o["label"] = labels[i];
                    o["text"] = text;
                    out << o;
                }
                return QJsonValue(out);
            }).toObject();
            continue;
        }
        body = put(body, path, 0, [&](const QJsonValue &) { return QJsonValue(renamed(c["text"].toString())); }).toObject();
    }
    // 答案要等题干、选项都换好了再读
    for (const auto &[path, text] : answers) body = put(body, path.mid(0, path.size() - 1), 0, [&](const QJsonValue &old) { auto o = old.toObject(); readAnswer(o, text); return QJsonValue(o); }).toObject();

    // 空的个数跟着题干走
    std::function<QJsonObject(QJsonObject)> settle = [&](QJsonObject o) {
        const int n = blankCount(o["stem"].toString());
        const auto kind = o["kind"].toString();
        auto sized = [&](const char *name, const QJsonValue &blank) { auto a = o[name].toArray(); while (a.size() > n) a.removeLast(); while (a.size() < n) a << blank; o[name] = a; };
        if (kind == "fill") {
            // 删掉了空，多出来的答案接在最后一个空后面，不丢
            auto a = o["blanks"].toArray();
            while (n > 0 && a.size() > n) {
                const auto extra = a.last()["answer"].toString();
                a.removeLast();
                auto last = a.last().toObject();
                if (!extra.isEmpty()) last["answer"] = last["answer"].toString() + "；" + extra;
                a[a.size() - 1] = last;
            }
            o["blanks"] = a;
            sized("blanks", QJsonObject{{"answer", ""}});
        }
        if (kind == "shared_choice") sized("answers", QJsonValue());
        if (kind == "cloze") sized("items", QJsonObject{{"options", blankOptions({{"option_count", 4}})}});
        // 在编辑区里删掉的配图也从题目里去掉
        const auto kept = after["figures"].toArray();
        QJsonArray figures;
        for (const QJsonValue f : o["figures"].toArray()) if (kept.contains(f["asset"]) || !before["figures"].toArray().contains(f["asset"])) figures << f;
        if (figures.isEmpty()) o.remove("figures"); else o["figures"] = figures;
        for (auto list : {"parts", "children"}) if (o.value(list).isArray()) { auto a = o.value(list).toArray(); for (qsizetype i = 0; i < a.size(); ++i) a[i] = settle(a[i].toObject()); o[list] = a; }
        return o;
    };
    return settle(body);
}

// ---- 收题：编辑器里标好的试题变成题目 ----

/// 去掉“【答案】”“解析：”这样的开头
static QString bare(QString text) {
    static const QRegularExpression label("^\\s*(\\\\textbf\\{)?(【[^】]{1,6}】|(参考)?答案\\s*[:：]|(解析|详解|分析)\\s*[:：])(\\})?\\s*");
    for (QRegularExpressionMatch m; (m = label.match(text)).hasMatch() && m.capturedLength();) text = text.mid(m.capturedLength());
    return text.trimmed();
}

QJsonObject questionFrom(const QJsonObject &q, const std::function<QJsonObject(const QString &)> &typeOf) {
    static const QRegularExpression mark("\\{\\{blank:\\d+\\}\\}"), points("^\\s*[（(]\\s*(?:本题|本小题|满分|共|\\s)*(\\d+(?:\\.\\d+)?)\\s*分\\s*[)）]\\s*"), letters("^[A-Ha-h](?:[\\s,，、;；]*[A-Ha-h])*[.。]?$");
    static const QRegularExpression onlyPicture("^!\\[\\]\\(asset:([^)]*)\\)"), truth("^(对|错|√|×|正确|错误)$"), many("多选|多项|不定项");
    auto stem = q["stem"].toString(), answer = bare(q["answer"].toString()), solution = bare(q["solution"].toString());
    QJsonObject one{{"number", q["number"]}, {"section", q["section"]}};
    if (const auto m = points.match(stem); m.hasMatch()) { one["score"] = m.captured(1).toDouble(); stem = stem.mid(m.capturedLength()); }
    const auto options = q["options"].toArray();
    const auto section = q["section"].toString();
    const int blanks = blankCount(stem);
    const bool isLetters = letters.match(answer).hasMatch();
    // 有选项就是选择题；标成填空或有空的是填空题；其余都算解答题
    QString type = "solution";
    if (options.size() >= 2) type = many.match(section + stem.left(12)).hasMatch() || (isLetters && answer.count(QRegularExpression("[A-Ha-h]")) > 1) ? "multi_choice" : "single_choice";
    else if (section.contains("判断") && truth.match(answer).hasMatch()) type = "judge";
    else if (blanks && q["category"].toInt() != 3) type = "fill";
    const auto kind = typeOf(type);
    if (type != "fill") stem.replace(mark, "______");
    auto body = bodyFor(kind, {{"stem", stem}});
    if (options.size() >= 2) {
        const auto labels = optionLabels(kind["label_style"].toString(), kind["custom_labels"].toString(), int(options.size()));
        QJsonArray list;
        for (qsizetype i = 0; i < options.size(); ++i) {
            QString t = options[i].toString();
            QJsonObject o{{"label", labels[i]}};
            if (const auto m = onlyPicture.match(t); m.hasMatch()) { o["figure"] = m.captured(1); t = t.mid(m.capturedLength()).trimmed(); }
            o["text"] = t;
            list << o;
        }
        body["options"] = list;
    } else if (options.size() == 1) stem += "\n\n" + options[0].toString(), body["stem"] = stem;
    body["solution"] = solution;
    // 答案读不懂时放进解析，不丢
    try { if (!answer.isEmpty()) readAnswer(body, isLetters ? answer.remove(QRegularExpression("[.。]$")) : answer); }
    catch (const BankError &) { body["solution"] = answer + (solution.isEmpty() ? "" : "\n\n" + solution); one["concern"] = "答案没认出来，放在解析里了"; }
    if (type != "solution" && answer.isEmpty()) one["concern"] = "没有答案";
    one["type_id"] = type;
    one["body"] = body;
    return one;
}

QJsonArray Bank::collected(const QJsonObject &harvest) {
    QHash<QString, QString> names;
    const auto pictures = harvest["pictures"].toObject();
    for (auto it = pictures.begin(); it != pictures.end(); ++it) names["asset:" + it.key() + ")"] = "asset:" + addPicture(QByteArray::fromBase64(it->toString().toLatin1()))["key"].toString() + ")";
    auto renamed = [&](QString t) { for (auto it = names.begin(); it != names.end(); ++it) t.replace(it.key(), it.value()); return t; };
    QJsonArray out;
    for (const QJsonValue v : harvest["questions"].toArray()) {
        auto q = v.toObject();
        for (auto key : {"stem", "answer", "solution"}) q[key] = renamed(q[key].toString());
        QJsonArray options;
        for (const QJsonValue o : q["options"].toArray()) options << renamed(o.toString());
        q["options"] = options;
        auto one = questionFrom(q, [this](const QString &id) { return type(id); });
        for (const QJsonValue s : similar({{"type_id", one["type_id"]}, {"body", one["body"]}}, 1)) { one["like"] = s["id"]; one["level"] = s["level"]; }
        out << one;
    }
    return out;
}
