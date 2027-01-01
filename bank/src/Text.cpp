#include "Text.h"
#include <QCryptographicHash>
#include <QJsonArray>
#include <QRegularExpression>
#include <QSet>
#include <algorithm>
#include <array>
#include <cstring>
#include <limits>
#include <vector>

/// 去掉公式命令名时留下的函数名，搜 sin、log 还能找到
static const QSet<QString> keptCommands{"sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "lg", "lim", "max", "min", "exp", "det", "gcd"};

static bool isHan(char32_t c) {
    return (c >= 0x3400 && c <= 0x4DBF) || (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0x20000 && c <= 0x2FA1F) || (c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF);
}
static bool isLatin(char32_t c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }

/// \frac{1}{2} → “ 1  2 ”
static QString withoutLatex(const QString &text) {
    const auto all = text.toUcs4();
    QString out;
    out.reserve(text.size());
    for (qsizetype i = 0; i < all.size(); ++i) {
        const char32_t c = all[i];
        if (c == '\\') {
            qsizetype end = i + 1;
            QString name;
            while (end < all.size() && isLatin(all[end])) name += QChar(all[end++]);
            if (name.isEmpty()) ++i;    // \{ \, \\ 之类，连后面一个字符一起去掉
            else { if (keptCommands.contains(name)) out += " " + name; i = end - 1; }
            out += ' ';
        } else if (QStringLiteral("{}$^_&~").contains(QChar(c < 0x80 ? c : 0))) out += ' ';
        else out += QString::fromUcs4(&c, 1);
    }
    return out;
}
static QString split(const QString &text) {
    QString out;
    out.reserve(text.size() * 2);
    for (const char32_t c : text.toUcs4()) {
        if (isHan(c)) out += ' ';
        out += QString::fromUcs4(&c, 1);
        if (isHan(c)) out += ' ';
    }
    return out.simplified();
}
/// 正文里的图只是文件名；ℝ 和 \\mathbb{R} 是同一个字
static const QRegularExpression inlinePicture("!\\[[^\\]]*\\]\\(asset:([^)]*)\\)");
static QString words(QString text) {
    text.remove(inlinePicture);
    for (auto [from, to] : {std::pair{u'ℝ', u'R'}, {u'ℕ', u'N'}, {u'ℤ', u'Z'}, {u'ℚ', u'Q'}, {u'ℂ', u'C'}}) text.replace(QChar(from), QChar(to));
    return text;
}
static void collect(const QJsonValue &v, QString &out) {
    if (v.isString()) { out += words(v.toString()) + ' '; return; }
    if (v.isArray()) { for (const QJsonValue x : v.toArray()) collect(x, out); return; }
    // 结构、摆法、文件名不是题目文字
    static const QSet<QString> skipped{"kind", "label", "partial", "layout", "figure", "audio", "asset", "figure_layout", "answers"};
    const auto o = v.toObject();
    for (auto it = o.begin(); it != o.end(); ++it) {
        // 选择题的答案是选项标签，不算
        if (skipped.contains(it.key()) || (it.key() == "answer" && (it->isArray() || o.contains("options")))) continue;
        collect(it.value(), out);
    }
}
QString searchText(const QJsonValue &body) { QString raw; collect(body, raw); return split(withoutLatex(raw)); }

QString searchQuery(const QString &input) {
    QStringList phrases;
    for (const auto &word : input.simplified().split(' ', Qt::SkipEmptyParts)) {
        QString plain;
        // 标点和分词器一样当作分隔：f(x) → f x
        for (const char32_t c : withoutLatex(word).toUcs4()) plain += QChar::isLetterOrNumber(c) ? QString::fromUcs4(&c, 1) : QString(" ");
        const auto tokens = split(plain);
        if (tokens.isEmpty()) continue;
        const auto last = tokens.back();
        phrases << "\"" + tokens + "\"" + (last.unicode() < 0x80 && last.isLetterOrNumber() ? " *" : "");
    }
    return phrases.join(" AND ");
}

// ---- 指纹 ----

static QString squeezed(QString text) {
    // \\ln x、\\mathrm{ln}x、直接打的 lnx 是一回事。要在去空格前换，不然 \\ln x 会连成一个命令名
    if (text.contains('\\')) {
        static const QRegularExpression upright("\\\\(?:mathrm|operatorname|text)\\{([^{}]*)\\}"), name("\\\\(" + QStringList(keptCommands.begin(), keptCommands.end()).join("|") + ")(?![A-Za-z])");
        text.replace(upright, "\\1").replace(name, "\\1");
    }
    static const QRegularExpression single("([\\^_])\\{(.)\\}");
    QString out;
    // 全角半角、上下标数字这类只是写法不同的先统一
    for (const QChar c : text.normalized(QString::NormalizationForm_KC)) if (!c.isSpace() && c != '$') out += c.toLower();
    return out.remove("\\left").remove("\\right").replace("\\dfrac", "\\frac").replace("\\tfrac", "\\frac").replace(single, "\\1\\2").remove("()").replace("。", ".").replace("、", ",");
}
/// 文字里的图去掉，文件名记在 pictures 里
static QString asked(const QJsonObject &body, QStringList &pictures) {
    auto squeezed = [&](const QString &text) { for (const auto &m : inlinePicture.globalMatch(text)) pictures << m.captured(1); return ::squeezed(QString(text).remove(inlinePicture)); };
    QString out = squeezed(body["stem"].toString());
    for (auto key : {"statements", "conditions"}) for (const QJsonValue x : body[key].toArray()) out += "|" + squeezed(x.toString());
    // 选项只是换了次序的也算同一道
    QStringList options;
    for (const QJsonValue x : body["options"].toArray()) options << squeezed(x["text"].toString()) + x["figure"].toString();
    options.sort();
    if (!options.isEmpty()) out += "|" + options.join("|");
    // 小问写成“（1）…”接在题干后面的，和分开录的算一样
    int n = 0;
    for (const QJsonValue x : body["parts"].toArray()) out += "(" + QString::number(++n) + ")" + asked(x.toObject(), pictures);
    for (auto key : {"children", "items"}) for (const QJsonValue x : body[key].toArray()) out += "|" + asked(x.toObject(), pictures);
    for (const QJsonValue x : body["figures"].toArray()) pictures << x["asset"].toString();
    return out;
}
static QString hashed(const QString &text) { return QString::fromLatin1(QCryptographicHash::hash(text.toUtf8(), QCryptographicHash::Sha1).toHex()); }

static constexpr int lanes = 64, span = 6;
Print fingerprint(const QJsonObject &body) {
    QStringList pictures;
    const auto text = asked(body, pictures);
    QString shape;
    // 图不同的题文字可能一样，所以文件名留在 exact 里，不进 shape
    for (const QChar c : text) { if (!c.isDigit()) shape += c; else if (!shape.endsWith('#')) shape += '#'; }
    std::array<quint32, lanes> least;
    least.fill(std::numeric_limits<quint32>::max());
    for (qsizetype i = 0; i + span <= std::max<qsizetype>(shape.size(), span); ++i) {
        quint64 h = 14695981039346656037ull;
        for (const QChar c : QStringView(shape).mid(i, span)) h = (h ^ c.unicode()) * 1099511628211ull;
        for (int k = 0; k < lanes; ++k) {
            quint64 y = h * (2 * k + 0x9E3779B97F4A7C15ull) + k * 0xD1B54A32D192ED03ull;
            y ^= y >> 31;
            least[k] = std::min(least[k], quint32(y * 0xBF58476D1CE4E5B9ull >> 32));
        }
    }
    return {hashed(pictures.isEmpty() ? text : text + "|" + pictures.join("|")), hashed(shape), QByteArray(reinterpret_cast<const char *>(least.data()), sizeof least)};
}
double likeness(const QByteArray &a, const QByteArray &b) {
    if (a.size() != lanes * 4 || b.size() != lanes * 4) return 0;
    int same = 0;
    for (int k = 0; k < lanes; ++k) same += !std::memcmp(a.constData() + k * 4, b.constData() + k * 4, 4);
    return double(same) / lanes;
}
