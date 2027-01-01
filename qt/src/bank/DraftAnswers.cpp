#include "DraftAnswers.h"
#include <QRegularExpression>
#include <QSet>
#include <QStringList>
#include <algorithm>
#include <numeric>
#include <limits>

namespace {
const QRegularExpression blankMark(R"(\{\{blank:\s*\d+\s*\}\})");

QString punctuation(QString text) {
    for (auto &c : text) {
        const auto u = c.unicode();
        if (u >= 0xff01 && u <= 0xff5e) c = QChar(u - 0xfee0);
        else if (c == QChar(0x3001)) c = ',';
        else if (c == QChar(0x3002)) c = '.';
        else if (c == QChar(0x2212)) c = '-';
    }
    static const QRegularExpression space(R"(\s+)", QRegularExpression::UseUnicodePropertiesOption);
    return text.remove(space);
}
QString unwrapped(QString s) {
    while (s.size() >= 2 && s.startsWith('$') && s.endsWith('$')) s = s.mid(1, s.size() - 2);
    return s;
}
QString ratio(qint64 n, qint64 d) {
    const auto g = std::gcd(n, d);
    if (d < 0) { n = -n; d = -d; }
    return d / g == 1 ? QString::number(n / g) : QString("%1/%2").arg(n / g).arg(d / g);
}
QString numeric(QString text) {
    static const QRegularExpression fraction(R"(\\frac\{([+-]?\d{1,15})\}\{([+-]?\d{1,15})\})");
    text.replace(fraction, "\\1/\\2");
    static const QRegularExpression number(R"((?<![\d./])[+-]?(?:\d{1,15}/[+-]?\d{1,15}|\d{0,15}\.\d{1,15}|\d{1,15})(?![\d./]))");
    QString out;
    qsizetype end = 0;
    for (const auto &m : number.globalMatch(text)) {
        auto word = m.captured();
        const bool plus = word.startsWith('+');
        const auto slash = word.indexOf('/'), dot = word.indexOf('.');
        if (slash >= 0) {
            const auto d = word.mid(slash + 1).toLongLong();
            if (d) word = ratio(word.left(slash).toLongLong(), d);
        } else if (dot >= 0) {
            qint64 d = 1;
            for (auto i = dot + 1; i < word.size(); ++i) d *= 10;
            auto digits = word;
            bool ok;
            const auto n = digits.remove('.').toLongLong(&ok);
            if (ok && n != std::numeric_limits<qint64>::min()) word = ratio(n, d);
        } else word = QString::number(word.toLongLong());
        if (plus && m.capturedStart() > 0 && !word.startsWith('+') && !word.startsWith('-')) word.prepend('+');
        out += text.mid(end, m.capturedStart() - end) + word;
        end = m.capturedEnd();
    }
    return out + text.mid(end);
}
QStringList splitLevel(const QString &text, QChar separator) {
    QStringList out;
    int depth = 0;
    qsizetype start = 0;
    for (qsizetype i = 0; i < text.size(); ++i) {
        const auto c = text[i];
        if (c == '(' || c == '[' || c == '{') ++depth;
        else if (c == ')' || c == ']' || c == '}') --depth;
        else if (c == separator && !depth) { out << text.mid(start, i - start); start = i + 1; }
    }
    return out << text.mid(start);
}
QString ordered(QString text, int depth = 0) {
    if (depth >= 32) return text;
    auto unionParts = splitLevel(text, QChar(0x222a));
    if (unionParts.size() > 1) {
        for (auto &part : unionParts) part = ordered(part, depth + 1);
        std::sort(unionParts.begin(), unionParts.end());
        return unionParts.join(QChar(0x222a));
    }
    if (text.startsWith('{') && text.endsWith('}')) {
        auto elements = splitLevel(text.mid(1, text.size() - 2), ',');
        for (auto &element : elements) element = ordered(element, depth + 1);
        std::sort(elements.begin(), elements.end());
        return '{' + elements.join(',') + '}';
    }
    return text;
}
QJsonArray pathTo(QJsonArray path, const QJsonValue &key, qsizetype index) {
    path << key << index;
    return path;
}
QStringList labels(const QJsonArray &options, QString answer, QString *error) {
    answer = unwrapped(punctuation(answer)).toUpper();
    static const QRegularExpression separators("[,;/|]");
    auto words = answer.split(separators, Qt::SkipEmptyParts);
    QSet<QString> allowed, used;
    for (const QJsonValue option : options) allowed.insert(option["label"].toString());
    if (words.size() == 1 && !allowed.contains(words.first()))
        words = words.first().split("", Qt::SkipEmptyParts);
    for (const auto &word : words) {
        if (!allowed.contains(word) || used.contains(word)) {
            *error = "答案里有不存在或重复的选项";
            return {};
        }
        used.insert(word);
    }
    if (words.isEmpty()) *error = "选择题没有给出答案";
    std::sort(words.begin(), words.end());
    return words;
}
QString printedText(const QJsonValue &value) {
    if (value.isArray()) {
        QStringList words;
        for (const QJsonValue x : value.toArray()) words << x.toString();
        std::sort(words.begin(), words.end());
        return words.join(',');
    }
    if (value.isBool()) return value.toBool() ? "对" : "错";
    return DraftAnswers::normalize(value.toString());
}
bool words(const QJsonObject &reply, const char *key, QString &out, QString &error) {
    const auto value = reply.value(key);
    if (value.isUndefined()) { out.clear(); return true; }
    if (!value.isString() || value.toString().size() > 16000) {
        error = "回答里的文字格式不对或太长";
        return false;
    }
    out = value.toString().trimmed();
    return true;
}
void record(DraftAnswers::Reply &read, const QString &answer, const QJsonValue &printed) {
    read.answers << answer;
    const auto before = printedText(printed);
    if (!before.isEmpty() && !answer.isEmpty() && before != answer) read.differs = true;
}
QJsonObject fields(const QJsonObject &reply, const QJsonObject &body, const QJsonObject &type,
                   DraftAnswers::Reply &out, int depth) {
    if (depth > 24) { out.error = "小问嵌套太深"; return {}; }
    QJsonObject result;
    QString answer, solution;
    if (!words(reply, "answer", answer, out.error) || !words(reply, "solution", solution, out.error)) return {};
    if (!solution.isEmpty()) result["solution"] = solution;
    const auto kind = body["kind"].toString("solution");
    const auto options = body["options"].toArray();
    if (kind == "choice") {
        const auto picked = labels(options, answer, &out.error);
        if (!out.error.isEmpty()) return {};
        const bool multiple = type["multiple"].toBool(body["multiple"].toBool());
        if ((!multiple && picked.size() != 1) || (multiple && picked.size() < type["min_answers"].toInt(1))) {
            out.error = "答案的选项个数不符合题型";
            return {};
        }
        result["answer"] = QJsonArray::fromStringList(picked);
        record(out, picked.join(','), body["answer"]);
    } else if (kind == "judge") {
        const auto a = DraftAnswers::normalize(answer).toLower();
        if (QStringList{"对", "正确", "√", "true"}.contains(a)) result["answer"] = true;
        else if (QStringList{"错", "错误", "×", "false"}.contains(a)) result["answer"] = false;
        else { out.error = "判断题的答案应该是“对”或“错”"; return {}; }
        record(out, printedText(result.value("answer")), body["answer"]);
    } else if (kind == "solution") {
        if (!answer.isEmpty()) result["answer"] = answer;
        record(out, DraftAnswers::normalize(answer), body["answer"]);
    }
    const auto blankCount = kind == "fill" || kind == "shared_choice" || kind == "cloze"
        ? body["stem"].toString().count(blankMark) : 0;
    const auto blanks = reply.value("blanks");
    const auto parts = reply.value("parts");
    const auto partKey = kind == "group" ? "children" : "parts";
    const auto sourceParts = body[partKey].toArray();
    // 小问写在题干里的，回答却一问一项：并回答案和解析
    if (kind == "solution" && sourceParts.isEmpty() && parts.isArray() && !parts.toArray().isEmpty()) {
        QStringList answers, solutions;
        int n = 0;
        for (const QJsonValue part : parts.toArray()) {
            const auto mark = QString("（%1）").arg(++n);
            if (const auto a = part["answer"].toString().trimmed(); !a.isEmpty()) answers << mark + a;
            if (const auto s = part["solution"].toString().trimmed(); !s.isEmpty()) solutions << mark + s;
        }
        auto whole = reply;
        whole.remove("parts");
        if (answer.isEmpty()) whole["answer"] = answers.join("；");
        if (solution.isEmpty()) whole["solution"] = solutions.join("\n\n");
        // 上面可能已经记过空的答案
        if (!out.answers.isEmpty()) out.answers.removeLast();
        return fields(whole, body, type, out, depth + 1);
    }
    if ((!blanks.isUndefined() && !blanks.isArray()) || blanks.toArray().size() != blankCount) {
        out.error = "回答的空数和题目对不上";
        return {};
    }
    if ((!parts.isUndefined() && !parts.isArray()) || parts.toArray().size() != sourceParts.size()) {
        out.error = "回答的小问个数和题目对不上";
        return {};
    }
    QJsonArray filled, answered;
    QSet<QString> used;
    for (qsizetype i = 0; i < blankCount; ++i) {
        const auto item = blanks[i];
        if (!item.isString() || item.toString().trimmed().isEmpty() || item.toString().size() > 16000) {
            out.error = "空里的答案应该是文字";
            return {};
        }
        QString a = item.toString().trimmed();
        const auto slot = body[kind == "cloze" ? "items" : "blanks"][i];
        if (kind != "fill") {
            const auto picked = labels(kind == "cloze" ? slot["options"].toArray() : options, a, &out.error);
            if (picked.size() != 1 || (kind == "shared_choice" && used.contains(picked.first()))) {
                out.error = "空里的选项不合题意";
                return {};
            }
            a = picked.first();
            used.insert(a);
        }
        record(out, DraftAnswers::normalize(a), kind == "shared_choice" ? body["answers"][i] : slot["answer"]);
        filled << (kind == "shared_choice" ? QJsonValue(a) : QJsonValue(QJsonObject{{"answer", a}}));
    }
    for (qsizetype i = 0; i < sourceParts.size(); ++i) {
        const auto part = parts[i];
        if (!part.isObject()) { out.error = "小问的回答应该是对象"; return {}; }
        answered << fields(part.toObject(), sourceParts.at(i).toObject(), {}, out, depth + 1);
        if (!out.error.isEmpty()) return {};
    }
    if (!filled.isEmpty()) result[kind == "cloze" ? "items" : kind == "shared_choice" ? "answers" : "blanks"] = filled;
    if (!answered.isEmpty()) result[partKey] = answered;
    return result;
}
}

QJsonObject DraftAnswers::question(const QJsonObject &body, const QJsonArray &pictures, const QJsonArray &path) {
    QJsonObject out;
    for (auto key : {"kind", "stem", "label", "text", "conditions", "statements", "multiple"})
        if (body.contains(key)) out[key] = body[key];
    if (const auto n = body["stem"].toString().count(blankMark)) out["blanks"] = n;
    QJsonArray images;
    for (qsizetype i = 0; i < pictures.size(); ++i) {
        auto p = pictures.at(i)["path"].toArray();
        if (p.isEmpty()) continue;
        if (p.last() == "figure") p.removeLast();
        else if (p.size() >= 2) { p.removeLast(); p.removeLast(); }
        else continue;
        if (p == path) images << i + 1;
    }
    if (!images.isEmpty()) out["pictures"] = images;
    for (auto key : {"options", "parts", "items", "children"}) {
        const auto list = body[key].toArray();
        if (list.isEmpty()) continue;
        QJsonArray items;
        for (qsizetype i = 0; i < list.size(); ++i) items << question(list.at(i).toObject(), pictures, pathTo(path, key, i));
        out[key] = items;
    }
    return out;
}
QString DraftAnswers::normalize(QString text) {
    static const QRegularExpression sides(R"(\\(?:left|right)(?![a-z]))");
    static const QRegularExpression comparison(R"(\\(?:leqslant|leq|le)(?![a-z]))");
    static const QRegularExpression fraction(R"(\\(?:dfrac|tfrac)(?![a-z]))");
    static const QRegularExpression membership(R"(\\in(?![a-z]))"), unionMark(R"(\\cup(?![a-z]))");
    static const QRegularExpression prefix(R"(^[a-zA-Z](?:=|∈))");
    text.remove(sides).replace(comparison, "≤").replace(fraction, "\\frac").replace(membership, "∈").replace(unionMark, "∪")
        .replace("\\{", "{").replace("\\}", "}");
    text = unwrapped(punctuation(std::move(text))).remove(prefix);
    return ordered(numeric(unwrapped(text)));
}
DraftAnswers::Reply DraftAnswers::read(const QJsonObject &reply, const QJsonObject &body, const QJsonObject &type) {
    Reply out;
    if (!reply.contains("answer") && !reply.contains("blanks") && !reply.contains("parts") && !reply.contains("solution")) {
        out.error = "回答里没有答案或解析";
        return out;
    }
    out.fields = fields(reply, body, type, out, 0);
    out.unsure = reply["unsure"].toString().trimmed().left(200);
    if (std::all_of(out.answers.cbegin(), out.answers.cend(), [](const auto &a) { return a.isEmpty(); })) out.answers.clear();
    return out;
}
QJsonObject DraftAnswers::answersOnly(const QJsonObject &fields) {
    QJsonObject out;
    for (auto key : {"answer", "blanks", "answers"}) if (fields.contains(key)) out[key] = fields[key];
    for (auto key : {"parts", "children", "items"}) {
        QJsonArray parts;
        for (const QJsonValue part : fields[key].toArray()) parts << answersOnly(part.toObject());
        if (!parts.isEmpty()) out[key] = parts;
    }
    return out;
}
