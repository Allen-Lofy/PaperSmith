#include "Reply.h"

#include <QJsonDocument>
#include <QRegularExpression>
#include <QSet>
#include <algorithm>

namespace {

bool isAsciiAlpha(QChar c) {
    const ushort u = c.unicode();
    return (u >= 'a' && u <= 'z') || (u >= 'A' && u <= 'Z');
}

bool isAsciiDigit(QChar c) {
    const ushort u = c.unicode();
    return u >= '0' && u <= '9';
}

bool isAsciiHex(QChar c) {
    const ushort u = c.unicode();
    return isAsciiDigit(c) || (u >= 'a' && u <= 'f') || (u >= 'A' && u <= 'F');
}

// 常见以 n/r/t 开头的 LaTeX 命令，用于区分少写反斜杠的命令与 JSON 真换行/回车/制表
bool isKnownNrtLatexCommand(const QString &cmd) {
    static const QSet<QString> cmds = {
        // n
        QStringLiteral("nabla"), QStringLiteral("natural"), QStringLiteral("ne"),
        QStringLiteral("nearrow"), QStringLiteral("neg"), QStringLiteral("neq"),
        QStringLiteral("newline"), QStringLiteral("nexists"), QStringLiteral("ngeq"),
        QStringLiteral("ngtr"), QStringLiteral("ni"), QStringLiteral("nleq"),
        QStringLiteral("nless"), QStringLiteral("nmid"), QStringLiteral("noindent"),
        QStringLiteral("nolimits"), QStringLiteral("nonumber"), QStringLiteral("normalsize"),
        QStringLiteral("not"), QStringLiteral("notin"), QStringLiteral("nparallel"),
        QStringLiteral("nprec"), QStringLiteral("nsim"), QStringLiteral("nsubseteq"),
        QStringLiteral("nsucc"), QStringLiteral("nsupseteq"), QStringLiteral("ntriangleleft"),
        QStringLiteral("ntriangleright"), QStringLiteral("nu"), QStringLiteral("nvdash"),
        QStringLiteral("nwarrow"),
        // r
        QStringLiteral("rangle"), QStringLiteral("rbrace"), QStringLiteral("rbrack"),
        QStringLiteral("rceil"), QStringLiteral("Re"), QStringLiteral("rfloor"),
        QStringLiteral("rho"), QStringLiteral("right"), QStringLiteral("rightarrow"),
        QStringLiteral("Rightarrow"), QStringLiteral("rightharpoondown"), QStringLiteral("rightharpoonup"),
        QStringLiteral("rightleftarrows"), QStringLiteral("rightleftharpoons"), QStringLiteral("rightrightarrows"),
        QStringLiteral("rightsquigarrow"), QStringLiteral("rm"), QStringLiteral("root"),
        QStringLiteral("rule"), QStringLiteral("rVert"), QStringLiteral("rvert"),
        // t
        QStringLiteral("tan"), QStringLiteral("tanh"), QStringLiteral("tau"),
        QStringLiteral("text"), QStringLiteral("textbf"), QStringLiteral("textit"),
        QStringLiteral("textrm"), QStringLiteral("textsf"), QStringLiteral("textstyle"),
        QStringLiteral("texttt"), QStringLiteral("tfrac"), QStringLiteral("therefore"),
        QStringLiteral("theta"), QStringLiteral("Theta"), QStringLiteral("thickapprox"),
        QStringLiteral("thicksim"), QStringLiteral("tilde"), QStringLiteral("times"),
        QStringLiteral("tiny"), QStringLiteral("to"), QStringLiteral("top"),
        QStringLiteral("triangle"), QStringLiteral("triangledown"), QStringLiteral("triangleleft"),
        QStringLiteral("triangleq"), QStringLiteral("triangleright"), QStringLiteral("tt"),
        QStringLiteral("twoheadleftarrow"), QStringLiteral("twoheadrightarrow"),
    };
    return cmds.contains(cmd);
}

QString unicodeMathToLatex(QChar ch) {
    switch (ch.unicode()) {
    case 0x2264: return QStringLiteral("\\le");
    case 0x2265: return QStringLiteral("\\ge");
    case 0x2260: return QStringLiteral("\\neq");
    case 0x2248: return QStringLiteral("\\approx");
    case 0x2261: return QStringLiteral("\\equiv");
    case 0x00B1: return QStringLiteral("\\pm");
    case 0x2213: return QStringLiteral("\\mp");
    case 0x00D7: return QStringLiteral("\\times");
    case 0x00F7: return QStringLiteral("\\div");
    case 0x221E: return QStringLiteral("\\infty");
    case 0x00B0: return QStringLiteral("^\\circ");
    case 0x2220: return QStringLiteral("\\angle");
    case 0x25B3: return QStringLiteral("\\triangle");
    case 0x22A5: return QStringLiteral("\\perp");
    case 0x2225: return QStringLiteral("\\parallel");
    case 0x223D:
    case 0x223C: return QStringLiteral("\\sim");
    case 0x224C:
    case 0x2245: return QStringLiteral("\\cong");
    case 0x2208: return QStringLiteral("\\in");
    case 0x2209: return QStringLiteral("\\notin");
    case 0x2282: return QStringLiteral("\\subset");
    case 0x2283: return QStringLiteral("\\supset");
    case 0x2286: return QStringLiteral("\\subseteq");
    case 0x2287: return QStringLiteral("\\supseteq");
    case 0x222A: return QStringLiteral("\\cup");
    case 0x2229: return QStringLiteral("\\cap");
    case 0x2205: return QStringLiteral("\\varnothing");
    case 0x2200: return QStringLiteral("\\forall");
    case 0x2203: return QStringLiteral("\\exists");
    case 0x2235: return QStringLiteral("\\because");
    case 0x2234: return QStringLiteral("\\therefore");
    case 0x21D2: return QStringLiteral("\\Rightarrow");
    case 0x21D4: return QStringLiteral("\\Leftrightarrow");
    case 0x2192: return QStringLiteral("\\to");
    case 0x2190: return QStringLiteral("\\leftarrow");
    case 0x03B1: return QStringLiteral("\\alpha");
    case 0x03B2: return QStringLiteral("\\beta");
    case 0x03B3: return QStringLiteral("\\gamma");
    case 0x03B4: return QStringLiteral("\\delta");
    case 0x03B5:
    case 0x03F5: return QStringLiteral("\\varepsilon");
    case 0x03B8: return QStringLiteral("\\theta");
    case 0x03BB: return QStringLiteral("\\lambda");
    case 0x03BC: return QStringLiteral("\\mu");
    case 0x03C0: return QStringLiteral("\\pi");
    case 0x03C1: return QStringLiteral("\\rho");
    case 0x03C3: return QStringLiteral("\\sigma");
    case 0x03C6:
    case 0x03D5: return QStringLiteral("\\varphi");
    case 0x03C9: return QStringLiteral("\\omega");
    case 0x0394: return QStringLiteral("\\Delta");
    case 0x03A9: return QStringLiteral("\\Omega");
    case 0x03A3: return QStringLiteral("\\Sigma");
    case 0x03A0: return QStringLiteral("\\Pi");
    case 0x03A6: return QStringLiteral("\\Phi");
    case 0x0398: return QStringLiteral("\\Theta");
    case 0x211D: return QStringLiteral("\\mathbf{R}");
    case 0x2115: return QStringLiteral("\\mathbf{N}");
    case 0x2124: return QStringLiteral("\\mathbf{Z}");
    case 0x211A: return QStringLiteral("\\mathbf{Q}");
    case 0x2102: return QStringLiteral("\\mathbf{C}");
    case 0x00B2: return QStringLiteral("^2");
    case 0x00B3: return QStringLiteral("^3");
    default: return {};
    }
}

bool isChinesePunct(QChar c) {
    switch (c.unicode()) {
    case 0xFF0C: // ，
    case 0x3002: // 。
    case 0xFF1B: // ；
    case 0xFF1A: // ：
    case 0xFF1F: // ？
    case 0xFF01: // ！
    case 0x3001: // 、
    case 0xFF08: // （
    case 0xFF09: // ）
    case 0x3010: // 【
    case 0x3011: // 】
    case 0x300A: // 《
    case 0x300B: // 》
    case 0x201C: // “
    case 0x201D: // ”
        return true;
    default:
        return false;
    }
}

QChar mapInnerChinesePunct(QChar c) {
    switch (c.unicode()) {
    case 0xFF0C: return QLatin1Char(',');
    case 0xFF1B: return QLatin1Char(';');
    case 0xFF1A: return QLatin1Char(':');
    case 0xFF08: return QLatin1Char('(');
    case 0xFF09: return QLatin1Char(')');
    case 0x3010: return QLatin1Char('[');
    case 0x3011: return QLatin1Char(']');
    case 0x3002: return QLatin1Char('.');
    case 0x3001: return QLatin1Char(',');
    case 0xFF1F: return QLatin1Char('?');
    case 0xFF01: return QLatin1Char('!');
    case 0xFF0B: return QLatin1Char('+');
    case 0xFF0D: return QLatin1Char('-');
    case 0xFF1D: return QLatin1Char('=');
    case 0xFF1C: return QLatin1Char('<');
    case 0xFF1E: return QLatin1Char('>');
    default: return {};
    }
}

// 读取 \left 或 \right 后面的定界符长度（跳过紧随空格）
struct DelimSpan {
    qsizetype delimStart = -1;
    qsizetype end = -1;
    QString delim;
};

DelimSpan readDelim(const QString &s, qsizetype pos) {
    qsizetype i = pos;
    while (i < s.size() && s[i] == QLatin1Char(' ')) ++i;
    if (i >= s.size()) return {};
    if (s[i] == QLatin1Char('\\')) {
        if (i + 1 >= s.size()) return {};
        const QChar c = s[i + 1];
        if (!isAsciiAlpha(c)) {
            return {i, i + 2, s.mid(i, 2)};
        }
        qsizetype j = i + 1;
        while (j < s.size() && isAsciiAlpha(s[j])) ++j;
        return {i, j, s.mid(i, j - i)};
    }
    return {i, i + 1, s.mid(i, 1)};
}

bool containsTallMath(const QString &s) {
    static const QStringList tall = {
        QStringLiteral("\\frac"), QStringLiteral("\\dfrac"), QStringLiteral("\\tfrac"),
        QStringLiteral("\\sum"), QStringLiteral("\\int"), QStringLiteral("\\prod"),
        QStringLiteral("\\lim"), QStringLiteral("\\begin"), QStringLiteral("\\binom"),
        QStringLiteral("\\over"), QStringLiteral("\\\\"),
    };
    for (const QString &k : tall) {
        if (s.contains(k)) return true;
    }
    return false;
}

// 仅去掉不含高大结构、且非空定界符 '.' 的成对 \left ... \right
QString simplifyLeftRight(const QString &input) {
    struct Entry {
        qsizetype cmdStart;
        qsizetype delimStart;
        qsizetype end;
        QString delim;
    };
    QString s = input;
    for (;;) {
        QList<Entry> stack;
        bool changed = false;
        for (qsizetype i = 0; i < s.size(); ++i) {
            if (s[i] != QLatin1Char('\\')) continue;
            qsizetype j = i + 1;
            while (j < s.size() && isAsciiAlpha(s[j])) ++j;
            const QString cmd = s.mid(i + 1, j - i - 1);
            if (cmd == QStringLiteral("left")) {
                const DelimSpan d = readDelim(s, j);
                if (d.end > 0) {
                    stack.append({i, d.delimStart, d.end, d.delim});
                    i = d.end - 1;
                }
            } else if (cmd == QStringLiteral("right") && !stack.isEmpty()) {
                const DelimSpan d = readDelim(s, j);
                if (d.end > 0) {
                    const Entry open = stack.takeLast();
                    const QString inside = s.mid(open.end, i - open.end);
                    if (open.delim != QStringLiteral(".") && d.delim != QStringLiteral(".") && !containsTallMath(inside)) {
                        const QString trimmedInside = inside.trimmed();
                        const QString replacement = open.delim + trimmedInside + d.delim;
                        s.replace(open.cmdStart, d.end - open.cmdStart, replacement);
                        changed = true;
                        break;
                    }
                    i = d.end - 1;
                }
            }
        }
        if (!changed) break;
    }
    return s;
}

QString cleanMathInner(const QString &given) {
    // 补集的记号常被认成字母 C：下标是全集、后面没有上标的才是（组合数有上标）
    static const QRegularExpression complement(QStringLiteral("(?<![A-Za-z\\\\])C_(\\{?(?:U|I|R|\\\\math(?:bf|bb|rm)\\{R\\})\\}?)(?!\\s*\\^)(?=\\s*(?:[A-Z(]|\\\\left|\\\\big))"));
    const QString inner = QString(given).replace(complement, QStringLiteral("\\complement_\\1 "));
    QString out;
    out.reserve(inner.size() + 8);
    qsizetype i = 0;
    const qsizetype n = inner.size();
    while (i < n) {
        const QChar c = inner[i];
        if (c == QLatin1Char('\\')) {
            qsizetype j = i + 1;
            while (j < n && isAsciiAlpha(inner[j])) ++j;
            const QString cmd = inner.mid(i + 1, j - i - 1);
            // 保护 \text{...} / \mbox{...} 内部文字不动标点
            if ((cmd == QStringLiteral("text") || cmd == QStringLiteral("textrm")
                 || cmd == QStringLiteral("textbf") || cmd == QStringLiteral("mbox"))
                && j < n && inner[j] == QLatin1Char('{')) {
                int depth = 0;
                qsizetype k = j;
                while (k < n) {
                    if (inner[k] == QLatin1Char('\\') && k + 1 < n) {
                        k += 2;
                        continue;
                    }
                    if (inner[k] == QLatin1Char('{')) ++depth;
                    else if (inner[k] == QLatin1Char('}')) {
                        --depth;
                        if (depth == 0) {
                            ++k;
                            break;
                        }
                    }
                    ++k;
                }
                out += inner.mid(i, k - i);
                i = k;
                continue;
            }
            if (cmd == QStringLiteral("dfrac") || cmd == QStringLiteral("tfrac")) {
                out += QStringLiteral("\\frac");
                i = j;
                continue;
            }
            if (j > i + 1) {
                out += inner.mid(i, j - i);
                i = j;
                continue;
            }
            out += c;
            if (i + 1 < n) {
                out += inner[i + 1];
                i += 2;
            } else {
                ++i;
            }
            continue;
        }

        const QChar punct = mapInnerChinesePunct(c);
        if (!punct.isNull()) {
            out += punct;
            ++i;
            continue;
        }

        const QString uLatex = unicodeMathToLatex(c);
        if (!uLatex.isEmpty()) {
            out += uLatex;
            if (uLatex.startsWith(QLatin1Char('\\')) && !uLatex.endsWith(QLatin1Char('}'))
                && i + 1 < n && (isAsciiAlpha(inner[i + 1]) || isAsciiDigit(inner[i + 1]))) {
                out += QLatin1Char(' ');
            }
            ++i;
            continue;
        }

        if (c == QChar(0x221A)) { // √
            if (i + 1 < n && (isAsciiDigit(inner[i + 1]) || isAsciiAlpha(inner[i + 1]))) {
                qsizetype j = i + 1;
                if (isAsciiDigit(inner[j])) {
                    while (j < n && isAsciiDigit(inner[j])) ++j;
                } else {
                    ++j;
                }
                out += QStringLiteral("\\sqrt{") + inner.mid(i + 1, j - i - 1) + QLatin1Char('}');
                i = j;
                continue;
            }
            out += QStringLiteral("\\sqrt");
            ++i;
            continue;
        }

        out += c;
        ++i;
    }
    return simplifyLeftRight(out);
}

// 替换公式外的 Unicode 数学符号，并把紧邻生成的行内公式合并
QString cleanOutsideMath(const QString &seg) {
    struct Piece {
        bool isMath;
        QString text;
    };
    QList<Piece> pieces;
    auto pushText = [&](const QString &t) {
        if (t.isEmpty()) return;
        if (!pieces.isEmpty() && !pieces.last().isMath) {
            pieces.last().text += t;
        } else {
            pieces.append({false, t});
        }
    };
    auto pushMath = [&](const QString &m) {
        if (m.isEmpty()) return;
        if (!pieces.isEmpty() && pieces.last().isMath) {
            QString &prev = pieces.last().text;
            if (!prev.endsWith(QLatin1Char(' ')) && !m.startsWith(QLatin1Char('^'))) {
                prev += QLatin1Char(' ');
            }
            prev += m;
        } else {
            pieces.append({true, m});
        }
    };

    const qsizetype n = seg.size();
    qsizetype i = 0;
    while (i < n) {
        const QChar c = seg[i];

        // 数字后紧跟 °（如 30°、45.5°）
        if (isAsciiDigit(c)) {
            qsizetype j = i;
            while (j < n && (isAsciiDigit(seg[j]) || seg[j] == QLatin1Char('.'))) ++j;
            if (j < n && seg[j] == QChar(0x00B0)) {
                pushMath(seg.mid(i, j - i) + QStringLiteral("^\\circ"));
                i = j + 1;
                continue;
            }
        }

        // 变量/数字后紧跟 ² / ³（如 x²、2³）
        if (isAsciiAlpha(c) || isAsciiDigit(c)) {
            if (i + 1 < n && (seg[i + 1] == QChar(0x00B2) || seg[i + 1] == QChar(0x00B3))) {
                const bool prevIsIdent = (i > 0 && (isAsciiAlpha(seg[i - 1]) || isAsciiDigit(seg[i - 1])));
                if (!prevIsIdent) {
                    pushMath(QString(c) + (seg[i + 1] == QChar(0x00B2) ? QStringLiteral("^2") : QStringLiteral("^3")));
                    i += 2;
                    continue;
                }
            }
        }

        // ∠A / ∠ABC / ∠1
        if (c == QChar(0x2220)) {
            qsizetype j = i + 1;
            while (j < n && j - (i + 1) < 3 && (seg[j].isUpper() || isAsciiDigit(seg[j]))) ++j;
            if (j > i + 1) {
                pushMath(QStringLiteral("\\angle ") + seg.mid(i + 1, j - i - 1));
                i = j;
            } else {
                pushMath(QStringLiteral("\\angle"));
                ++i;
            }
            continue;
        }

        // △ABC
        if (c == QChar(0x25B3)) {
            qsizetype j = i + 1;
            while (j < n && j - (i + 1) < 3 && seg[j].isUpper()) ++j;
            if (j > i + 1) {
                pushMath(QStringLiteral("\\triangle ") + seg.mid(i + 1, j - i - 1));
                i = j;
            } else {
                pushMath(QStringLiteral("\\triangle"));
                ++i;
            }
            continue;
        }

        // √2 / √x
        if (c == QChar(0x221A)) {
            if (i + 1 < n && (isAsciiDigit(seg[i + 1]) || isAsciiAlpha(seg[i + 1]))) {
                qsizetype j = i + 1;
                if (isAsciiDigit(seg[j])) {
                    while (j < n && isAsciiDigit(seg[j])) ++j;
                } else {
                    ++j;
                }
                pushMath(QStringLiteral("\\sqrt{") + seg.mid(i + 1, j - i - 1) + QLatin1Char('}'));
                i = j;
                continue;
            }
        }

        const QString uLatex = unicodeMathToLatex(c);
        if (!uLatex.isEmpty()) {
            pushMath(uLatex);
            ++i;
            continue;
        }

        pushText(QString(c));
        ++i;
    }

    QString out;
    for (const Piece &p : pieces) {
        if (p.isMath) {
            out += QLatin1Char('$') + p.text.trimmed() + QLatin1Char('$');
        } else {
            out += p.text;
        }
    }
    return out;
}

// 统一 \( \) \[ \] 为 $ $$，不破坏双反斜杠换行 \\(
QString normalizeDelimiters(const QString &text) {
    QString out;
    out.reserve(text.size());
    const qsizetype n = text.size();
    for (qsizetype i = 0; i < n; ++i) {
        if (text[i] == QLatin1Char('\\') && i + 1 < n) {
            const QChar next = text[i + 1];
            if (next == QLatin1Char('\\')) {
                out += QStringLiteral("\\\\");
                ++i;
                continue;
            }
            if (next == QLatin1Char('(') || next == QLatin1Char(')')) {
                out += QLatin1Char('$');
                ++i;
                continue;
            }
            if (next == QLatin1Char('[') || next == QLatin1Char(']')) {
                out += QStringLiteral("$$");
                ++i;
                continue;
            }
        }
        out += text[i];
    }
    return out;
}

bool isEscapedAt(const QString &s, qsizetype idx) {
    int slashes = 0;
    for (qsizetype k = idx - 1; k >= 0 && s[k] == QLatin1Char('\\'); --k) ++slashes;
    return (slashes % 2) == 1;
}

QString sVal(const QJsonObject &o, const QString &k) {
    const QJsonValue v = o.value(k);
    if (v.isString()) return v.toString().trimmed();
    return {};
}

QString numberVal(const QJsonObject &o) {
    const QJsonValue v = o.value(QStringLiteral("number"));
    if (v.isString()) return v.toString().trimmed();
    if (v.isDouble()) return QString::number(qRound64(v.toDouble()));
    return {};
}

// 去掉题干开头与 number 一致的题号（“3.”“（3）”），防误伤 “2.5 倍”“3 个”“1. 若…”
QString stripLeadingNumber(const QString &stem, const QString &number) {
    QString t = stem.trimmed();
    if (number.isEmpty() || t.isEmpty()) return t;

    // 括号包裹：(3) / （3）
    for (const auto &[open, close] : std::initializer_list<std::pair<QString, QString>>{
             {QStringLiteral("（"), QStringLiteral("）")},
             {QStringLiteral("("), QStringLiteral(")")},
         }) {
        const QString prefix = open + number + close;
        if (t.startsWith(prefix)) {
            return t.mid(prefix.size()).trimmed();
        }
    }

    // 题号 + 标点：3. / 3． / 3、 / 3) / 3）
    if (t.startsWith(number) && t.size() > number.size()) {
        const QChar sep = t[number.size()];
        const bool isSep = (sep == QLatin1Char('.') || sep == QChar(0xFF0E) || sep == QChar(0x3001)
                            || sep == QLatin1Char(')') || sep == QChar(0xFF09));
        if (isSep) {
            // 防止 “2.5 倍” 被当成第 2 题题号
            if (sep == QLatin1Char('.') && number.size() + 1 < t.size() && isAsciiDigit(t[number.size() + 1])) {
                return t;
            }
            return t.mid(number.size() + 1).trimmed();
        }
    }
    return t;
}

// 照 old/mod.rs clean_stem：去开头分值“（12 分）”，合并被换行拆开的空括号
QString cleanStem(const QString &stem) {
    QString t = stem.trimmed();
    for (const auto &[open, close] : std::initializer_list<std::pair<QString, QString>>{
             {QStringLiteral("（"), QStringLiteral("）")},
             {QStringLiteral("("), QStringLiteral(")")},
         }) {
        if (t.startsWith(open)) {
            const qsizetype end = t.indexOf(close, open.size());
            if (end > open.size()) {
                const QString inner = t.mid(open.size(), end - open.size()).trimmed();
                if (inner.endsWith(QStringLiteral("分"))) {
                    const QString score = inner.left(inner.size() - 1).trimmed();
                    bool allNum = !score.isEmpty();
                    for (QChar c : score) {
                        if (!isAsciiDigit(c) && c != QLatin1Char('.')) {
                            allNum = false;
                            break;
                        }
                    }
                    if (allNum) {
                        t = t.mid(end + close.size()).trimmed();
                    }
                }
            }
        }
    }

    QString out;
    out.reserve(t.size());
    const qsizetype n = t.size();
    for (qsizetype i = 0; i < n; ++i) {
        const QChar c = t[i];
        if (c == QChar(0xFF08) || c == QLatin1Char('(')) {
            qsizetype j = i + 1;
            bool hasNewline = false;
            while (j < n && (t[j].isSpace() || t[j] == QChar(0x3000))) {
                if (t[j] == QLatin1Char('\n')) hasNewline = true;
                ++j;
            }
            if (hasNewline && j < n && (t[j] == QChar(0xFF09) || t[j] == QLatin1Char(')'))) {
                out += QStringLiteral("（　　）");
                i = j;
                continue;
            }
        }
        out += c;
    }
    return out;
}

// 照 old/mod.rs strip_part_label：去小问开头 “(1)”“（2）”“①”
QString stripPartLabel(const QString &stem) {
    QString t = stem.trimmed();
    for (const auto &[open, close] : std::initializer_list<std::pair<QString, QString>>{
             {QStringLiteral("("), QStringLiteral(")")},
             {QStringLiteral("（"), QStringLiteral("）")},
         }) {
        if (t.startsWith(open)) {
            const qsizetype end = t.indexOf(close, open.size());
            if (end > open.size()) {
                const QString inner = t.mid(open.size(), end - open.size());
                bool ok = true;
                for (QChar c : inner) {
                    if (!isAsciiDigit(c) && c != QLatin1Char('i') && c != QLatin1Char('v') && c != QLatin1Char('x')) {
                        ok = false;
                        break;
                    }
                }
                if (ok) return t.mid(end + close.size()).trimmed();
            }
        }
    }
    if (!t.isEmpty() && t[0].unicode() >= 0x2460 && t[0].unicode() <= 0x2473) {
        return t.mid(1).trimmed();
    }
    return t;
}

// 选择题题干末尾括号统一为 “（　　）”，清掉括号内手写答案字母（A–D）
QString normalizeChoiceEnding(const QString &stem) {
    QString t = stem.trimmed();
    QString trailingPunct;
    if (t.endsWith(QStringLiteral("。"))) {
        trailingPunct = QStringLiteral("。");
        t.chop(1);
        t = t.trimmed();
    }
    if (t.isEmpty()) return stem.trimmed();
    const QChar last = t[t.size() - 1];
    if (last != QChar(0xFF09) && last != QLatin1Char(')')) return stem.trimmed();

    qsizetype openIdx = -1;
    for (qsizetype i = t.size() - 2; i >= 0; --i) {
        const QChar ch = t[i];
        if (ch == QChar(0xFF08) || ch == QLatin1Char('(')) {
            openIdx = i;
            break;
        }
        if (ch == QChar(0xFF09) || ch == QLatin1Char(')') || ch == QLatin1Char('$') || ch == QLatin1Char('\n')) {
            break;
        }
    }
    if (openIdx < 0) return stem.trimmed();

    const QString inside = t.mid(openIdx + 1, t.size() - openIdx - 2);
    // 允许全空白，或仅含 A–D（可带空白、逗号、顿号）
    bool valid = true;
    int letters = 0;
    for (QChar ch : inside) {
        if (ch.isSpace() || ch == QChar(0x3000) || ch == QLatin1Char(',') || ch == QChar(0x3001) || ch == QChar(0xFF0C)) {
            continue;
        }
        const ushort u = ch.unicode();
        if ((u >= 'A' && u <= 'D') || (u >= 'a' && u <= 'd')) {
            ++letters;
            continue;
        }
        valid = false;
        break;
    }
    if (!valid || letters > 4) return stem.trimmed();
    return t.left(openIdx) + QStringLiteral("（　　）") + trailingPunct;
}

// 清理选项标签（“A.”“(A)” -> “A”）
QString cleanOptionLabel(const QString &label) {
    QString t = label.trimmed();
    static const QRegularExpression re(QStringLiteral(R"(^[（(]?\s*([A-Ha-h])\s*[）).．、:：]?$)"));
    const QRegularExpressionMatch m = re.match(t);
    return m.hasMatch() ? m.captured(1).toUpper() : t;
}

// 去掉选项正文开头抄进来的 “A.”“（A）”“B、” 等（与当前 label 一致，避免误伤 “A、B 两点”）
QString stripOptionPrefix(const QString &text, const QString &expectedLabel) {
    const QString t = text.trimmed();
    const QString pat = expectedLabel.isEmpty() ? QStringLiteral("[A-H]") : QRegularExpression::escape(expectedLabel);
    const QRegularExpression reBracket(QStringLiteral(R"(^[（(]\s*(%1)\s*[）)]\s*)").arg(pat));
    if (const QRegularExpressionMatch m = reBracket.match(t); m.hasMatch()) {
        return t.mid(m.capturedLength()).trimmed();
    }
    const QRegularExpression rePunct(QStringLiteral(R"(^(%1)\s*([.．、)）:：])\s*)").arg(pat));
    if (const QRegularExpressionMatch m = rePunct.match(t); m.hasMatch()) {
        // “A、B 两点” 不是选项前缀
        const qsizetype afterSep = m.capturedEnd(2);
        if (m.captured(2) == QStringLiteral("、") && afterSep < t.size() && t[afterSep].isUpper()) {
            return t;
        }
        return t.mid(m.capturedLength()).trimmed();
    }
    return t;
}

// 填空题规范化：重编号 {{blank:n}}；无 {{blank}} 时把下划线、\underline{\quad}、\_\_\_、（　　）换成 {{blank:n}}
int countBlanks(const QString &stem) {
    static const QRegularExpression re(QStringLiteral(R"(\{\{blank:\d+\}\})"));
    int count = 0;
    auto it = re.globalMatch(stem);
    while (it.hasNext()) {
        it.next();
        ++count;
    }
    return count;
}

bool isBlankUnderlineArg(const QString &arg) {
    QString s = arg;
    static const QRegularExpression reHspace(QStringLiteral(R"(\\hspace\*?\{[^}]*\})"));
    s.remove(reHspace);
    static const QRegularExpression reCmd(QStringLiteral(R"(\\(?:qquad|quad|enspace|thinspace|space|,|;|!|\s))"));
    s.remove(reCmd);
    s.remove(QLatin1Char('~'));
    s.remove(QLatin1Char('_'));
    return s.trimmed().isEmpty();
}

QString normalizeFillBlanks(const QString &stem) {
    static const QRegularExpression reExisting(QStringLiteral(R"(\{\{\s*blank\s*:\s*\d+\s*\}\})"));
    if (reExisting.match(stem).hasMatch()) {
        QString out;
        int n = 0;
        qsizetype last = 0;
        auto it = reExisting.globalMatch(stem);
        while (it.hasNext()) {
            const auto m = it.next();
            out += stem.mid(last, m.capturedStart() - last);
            out += QStringLiteral("{{blank:%1}}").arg(++n);
            last = m.capturedEnd();
        }
        out += stem.mid(last);
        return out;
    }

    QString out;
    out.reserve(stem.size() + 16);
    int n = 0;
    bool inMath = false;
    const qsizetype len = stem.size();
    qsizetype i = 0;
    while (i < len) {
        // 识别整块被 $...$ 包着的占位符：$\underline{\quad}$、$\_\_\_$、$____$
        if (!inMath && stem[i] == QLatin1Char('$') && !isEscapedAt(stem, i)
            && !(i + 1 < len && stem[i + 1] == QLatin1Char('$'))) {
            qsizetype close = i + 1;
            while (close < len) {
                if (stem[close] == QLatin1Char('$') && !isEscapedAt(stem, close)) break;
                ++close;
            }
            if (close < len) {
                const QString inner = stem.mid(i + 1, close - i - 1).trimmed();
                static const QRegularExpression reUnder(QStringLiteral(R"(^\\underline\{([^{}]*(?:\{[^{}]*\}[^{}]*)*)\}$)"));
                static const QRegularExpression reEscBar(QStringLiteral(R"(^(?:\\_){3,}$)"));
                static const QRegularExpression reRawBar(QStringLiteral(R"(^_{3,}$)"));
                bool wholeBlank = false;
                if (const auto m = reUnder.match(inner); m.hasMatch() && isBlankUnderlineArg(m.captured(1))) {
                    wholeBlank = true;
                } else if (reEscBar.match(inner).hasMatch() || reRawBar.match(inner).hasMatch()) {
                    wholeBlank = true;
                }
                if (wholeBlank) {
                    out += QStringLiteral("{{blank:%1}}").arg(++n);
                    i = close + 1;
                    continue;
                }
            }
        }

        if (stem[i] == QLatin1Char('$') && !isEscapedAt(stem, i)) {
            if (i + 1 < len && stem[i + 1] == QLatin1Char('$')) {
                out += QStringLiteral("$$");
                i += 2;
                continue;
            }
            inMath = !inMath;
            out += QLatin1Char('$');
            ++i;
            continue;
        }

        // \underline{...}
        if (stem.mid(i).startsWith(QStringLiteral("\\underline{"))) {
            qsizetype j = i + 11;
            int depth = 1;
            while (j < len && depth > 0) {
                if (stem[j] == QLatin1Char('{')) ++depth;
                else if (stem[j] == QLatin1Char('}')) --depth;
                ++j;
            }
            if (depth == 0) {
                const QString arg = stem.mid(i + 11, j - (i + 11) - 1);
                if (isBlankUnderlineArg(arg)) {
                    out += QStringLiteral("{{blank:%1}}").arg(++n);
                    i = j;
                    continue;
                }
            }
        }

        // \_\_\_（至少 3 个转义下划线）
        if (stem.mid(i, 2) == QStringLiteral("\\_")) {
            qsizetype j = i;
            int cnt = 0;
            while (j + 1 < len && stem[j] == QLatin1Char('\\') && stem[j + 1] == QLatin1Char('_')) {
                j += 2;
                ++cnt;
            }
            if (cnt >= 3) {
                out += QStringLiteral("{{blank:%1}}").arg(++n);
                i = j;
                continue;
            }
        }

        // ___（至少 3 个下划线）
        if (stem[i] == QLatin1Char('_')) {
            qsizetype j = i;
            while (j < len && stem[j] == QLatin1Char('_')) ++j;
            if (j - i >= 3) {
                out += QStringLiteral("{{blank:%1}}").arg(++n);
                i = j;
                continue;
            }
        }

        // 公式外的空括号：（　　）、（  ）、（）、(   )
        if (!inMath && (stem[i] == QChar(0xFF08) || stem[i] == QLatin1Char('('))) {
            const bool fullWidth = (stem[i] == QChar(0xFF08));
            qsizetype j = i + 1;
            int wsCount = 0;
            bool hasIdeographic = false;
            while (j < len && (stem[j].isSpace() || stem[j] == QChar(0x3000))) {
                if (stem[j] == QChar(0x3000)) hasIdeographic = true;
                ++wsCount;
                ++j;
            }
            if (j < len && (stem[j] == QChar(0xFF09) || stem[j] == QLatin1Char(')'))) {
                const bool prevIsIdent = (i > 0 && (isAsciiAlpha(stem[i - 1]) || isAsciiDigit(stem[i - 1])));
                const bool isBlankParen = fullWidth || hasIdeographic || wsCount >= 2 || !prevIsIdent;
                if (isBlankParen) {
                    out += QStringLiteral("{{blank:%1}}").arg(++n);
                    i = j + 1;
                    continue;
                }
            }
        }

        out += stem[i];
        ++i;
    }
    return out;
}

QRectF parseBox(const QJsonValue &val) {
    if (!val.isArray()) return {};
    const QJsonArray arr = val.toArray();
    QList<double> nums;
    for (const QJsonValue &v : arr) {
        if (v.isDouble()) nums.append(v.toDouble());
    }
    if (nums.size() != 4) return {};
    const double x0 = std::min(nums[0], nums[2]);
    const double y0 = std::min(nums[1], nums[3]);
    const double x1 = std::max(nums[0], nums[2]);
    const double y1 = std::max(nums[1], nums[3]);
    if (x1 <= x0 || y1 <= y0) return {};
    return QRectF(QPointF(x0, y0), QPointF(x1, y1));
}

/// 编号写成 3、"3"、"F3" 都认
int parseMark(const QJsonValue &v) {
    if (v.isDouble()) return v.toInt();
    static const QRegularExpression digits(QStringLiteral("^[Ff]?(\\d+)$"));
    return digits.match(v.toString().trimmed()).captured(1).toInt();
}

QString normalizeSide(const QString &side) {
    const QString s = side.trimmed().toLower();
    if (s == QStringLiteral("right") || s == QStringLiteral("left")
        || s == QStringLiteral("above") || s == QStringLiteral("below")) {
        return s;
    }
    return {};
}

void collectFigures(const QJsonArray &rawFigs, const QJsonArray &basePath, QList<Reply::Figure> &out) {
    for (int i = 0; i < rawFigs.size(); ++i) {
        if (!rawFigs[i].isObject()) continue;
        const QJsonObject f = rawFigs[i].toObject();
        Reply::Figure fig;
        fig.path = basePath;
        fig.path.append(i);
        fig.mark = parseMark(f.value(QStringLiteral("mark")));
        fig.image = f.value(QStringLiteral("image")).toInt();
        fig.box = parseBox(f.value(QStringLiteral("bbox")));
        fig.caption = Reply::fixMath(sVal(f, QStringLiteral("caption")));
        fig.side = normalizeSide(sVal(f, QStringLiteral("position")));
        if (fig.side.isEmpty()) fig.side = normalizeSide(sVal(f, QStringLiteral("side")));
        out.append(fig);
    }
}

QJsonArray parseParts(const QJsonArray &rawParts, const QJsonArray &basePath, QList<Reply::Figure> &figsOut) {
    QJsonArray out;
    for (int i = 0; i < rawParts.size(); ++i) {
        const QJsonValue &p = rawParts[i];
        if (p.isString()) {
            const QString stem = Reply::fixMath(stripPartLabel(cleanStem(p.toString())));
            out.append(QJsonObject{{QStringLiteral("stem"), stem}});
            continue;
        }
        if (!p.isObject()) continue;
        const QJsonObject po = p.toObject();
        QJsonArray partPath = basePath;
        partPath.append(i);

        QJsonArray figPath = partPath;
        figPath.append(QStringLiteral("figures"));
        collectFigures(po.value(QStringLiteral("figures")).toArray(), figPath, figsOut);

        QJsonArray subPartsPath = partPath;
        subPartsPath.append(QStringLiteral("parts"));
        const QJsonArray subParts = parseParts(po.value(QStringLiteral("parts")).toArray(), subPartsPath, figsOut);

        out.append(QJsonObject{
            {QStringLiteral("stem"), Reply::fixMath(stripPartLabel(cleanStem(sVal(po, QStringLiteral("stem")))))},
            {QStringLiteral("answer"), Reply::fixMath(sVal(po, QStringLiteral("answer")))},
            {QStringLiteral("solution"), Reply::fixMath(sVal(po, QStringLiteral("solution")))},
            {QStringLiteral("parts"), subParts},
        });
    }
    return out;
}

bool looksTruncatedJson(const QString &s) {
    bool inStr = false;
    bool escaped = false;
    int braceDepth = 0;
    int bracketDepth = 0;
    bool sawOpen = false;
    for (QChar ch : s) {
        if (inStr) {
            if (escaped) {
                escaped = false;
            } else if (ch == QLatin1Char('\\')) {
                escaped = true;
            } else if (ch == QLatin1Char('"')) {
                inStr = false;
            }
            continue;
        }
        if (ch == QLatin1Char('"')) {
            inStr = true;
        } else if (ch == QLatin1Char('{')) {
            ++braceDepth;
            sawOpen = true;
        } else if (ch == QLatin1Char('}')) {
            --braceDepth;
        } else if (ch == QLatin1Char('[')) {
            ++bracketDepth;
            sawOpen = true;
        } else if (ch == QLatin1Char(']')) {
            --bracketDepth;
        }
    }
    return sawOpen && (inStr || braceDepth > 0 || bracketDepth > 0);
}

QString extractJsonSlice(const QString &text) {
    QString t = text.trimmed();
    // 优先去掉 ```json ... ``` 围栏
    const qsizetype fence = t.indexOf(QStringLiteral("```"));
    if (fence >= 0) {
        qsizetype start = fence + 3;
        while (start < t.size() && t[start] != QLatin1Char('\n') && t[start] != QLatin1Char('{')) ++start;
        if (start < t.size() && t[start] == QLatin1Char('\n')) ++start;
        const qsizetype closeFence = t.lastIndexOf(QStringLiteral("```"));
        if (closeFence > start) {
            t = t.mid(start, closeFence - start).trimmed();
        } else {
            t = t.mid(start).trimmed();
        }
    }
    const qsizetype first = t.indexOf(QLatin1Char('{'));
    if (first < 0) return {};
    const qsizetype last = t.lastIndexOf(QLatin1Char('}'));
    if (last > first) return t.mid(first, last - first + 1);
    return t.mid(first);
}

} // namespace

namespace Reply {

QString fixEscapes(const QString &json) {
    QString out;
    out.reserve(json.size() + 16);
    bool inStr = false;
    const qsizetype n = json.size();
    qsizetype i = 0;
    while (i < n) {
        const QChar ch = json[i];
        if (!inStr) {
            if (ch == QLatin1Char('"')) inStr = true;
            out += ch;
            ++i;
            continue;
        }
        if (ch == QLatin1Char('"')) {
            inStr = false;
            out += ch;
            ++i;
            continue;
        }
        if (ch == QLatin1Char('\\')) {
            if (i + 1 >= n) {
                out += QStringLiteral("\\\\");
                ++i;
                continue;
            }
            const QChar next = json[i + 1];
            bool valid = false;
            if (next == QLatin1Char('"') || next == QLatin1Char('\\') || next == QLatin1Char('/')) {
                valid = true;
            } else if (next == QLatin1Char('u')) {
                valid = (i + 5 < n
                         && isAsciiHex(json[i + 2]) && isAsciiHex(json[i + 3])
                         && isAsciiHex(json[i + 4]) && isAsciiHex(json[i + 5]));
                if (valid) {
                    out += json.mid(i, 6);
                    i += 6;
                    continue;
                }
            } else if (next == QLatin1Char('f') || next == QLatin1Char('b')) {
                // \frac、\bar 等后跟字母的一律按 LaTeX 补反斜杠
                valid = !(i + 2 < n && isAsciiAlpha(json[i + 2]));
            } else if (next == QLatin1Char('n') || next == QLatin1Char('r') || next == QLatin1Char('t')) {
                if (i + 2 < n && isAsciiAlpha(json[i + 2])) {
                    qsizetype j = i + 1;
                    while (j < n && isAsciiAlpha(json[j])) ++j;
                    const QString cmd = json.mid(i + 1, j - i - 1);
                    valid = !isKnownNrtLatexCommand(cmd);
                } else {
                    valid = true;
                }
            }
            if (valid) {
                out += ch;
                out += next;
                i += 2;
            } else {
                out += QStringLiteral("\\\\");
                ++i;
            }
            continue;
        }
        out += ch;
        ++i;
    }
    return out;
}

QString fixMath(const QString &text) {
    if (text.isEmpty()) return text;
    const QString s = normalizeDelimiters(text);

    struct Token {
        enum Kind { Text, Inline, Block } kind;
        QString content;
    };
    QList<Token> tokens;
    auto pushText = [&](const QString &t) {
        if (t.isEmpty()) return;
        if (!tokens.isEmpty() && tokens.last().kind == Token::Text) {
            tokens.last().content += t;
        } else {
            tokens.append({Token::Text, t});
        }
    };

    const qsizetype n = s.size();
    qsizetype i = 0;
    while (i < n) {
        if (s[i] == QLatin1Char('$') && !isEscapedAt(s, i)) {
            if (i + 1 < n && s[i + 1] == QLatin1Char('$')) {
                // 寻找配对 $$
                qsizetype close = -1;
                for (qsizetype j = i + 2; j + 1 < n; ++j) {
                    if (s[j] == QLatin1Char('$') && s[j + 1] == QLatin1Char('$') && !isEscapedAt(s, j)) {
                        close = j;
                        break;
                    }
                }
                if (close >= i + 2) {
                    const QString cleaned = cleanMathInner(s.mid(i + 2, close - (i + 2))).trimmed();
                    tokens.append({Token::Block, cleaned});
                    i = close + 2;
                    continue;
                }
                // 不成对的 $$ 当普通文字保留
                pushText(QStringLiteral("$$"));
                i += 2;
                continue;
            }

            // 寻找配对单个 $（不跨空行 \n\n，不把 $$ 当闭合符）
            qsizetype close = -1;
            for (qsizetype j = i + 1; j < n; ++j) {
                if (s[j] == QLatin1Char('\n') && j + 1 < n && s[j + 1] == QLatin1Char('\n')) break;
                if (s[j] == QLatin1Char('$') && !isEscapedAt(s, j)) {
                    if (j + 1 < n && s[j + 1] == QLatin1Char('$')) {
                        ++j;
                        continue;
                    }
                    close = j;
                    break;
                }
            }
            if (close > i + 1) {
                const QString cleaned = cleanMathInner(s.mid(i + 1, close - (i + 1))).trimmed();
                tokens.append({Token::Inline, cleaned});
                i = close + 1;
                continue;
            }
            // 不成对的 $ 当普通文字保留，不破坏整段
            pushText(QStringLiteral("$"));
            ++i;
            continue;
        }
        pushText(QString(s[i]));
        ++i;
    }

    // 处理公式外文本的 Unicode 数学符号，并规范 $...$ 前后多余空格
    for (qsizetype k = 0; k < tokens.size(); ++k) {
        if (tokens[k].kind == Token::Text) {
            tokens[k].content = cleanOutsideMath(tokens[k].content);
        }
    }

    QString out;
    out.reserve(s.size() + 16);
    for (qsizetype k = 0; k < tokens.size(); ++k) {
        const Token &tk = tokens[k];
        if (tk.kind == Token::Block) {
            out += QStringLiteral("$$") + tk.content + QStringLiteral("$$");
        } else if (tk.kind == Token::Inline) {
            // 若紧挨前一个行内公式（避免拼出 $$），合并中间加空格
            if (out.endsWith(QLatin1Char('$')) && !out.endsWith(QStringLiteral("$$"))) {
                out.chop(1);
                out += QLatin1Char(' ') + tk.content + QLatin1Char('$');
            } else {
                out += QLatin1Char('$') + tk.content + QLatin1Char('$');
            }
        } else {
            QString seg = tk.content;
            const bool prevInline = (k > 0 && tokens[k - 1].kind == Token::Inline);
            const bool nextInline = (k + 1 < tokens.size() && tokens[k + 1].kind == Token::Inline);
            // 去掉行内公式与中文标点之间多余的空格，以及紧挨公式的多个连续空格
            if (prevInline) {
                qsizetype sp = 0;
                while (sp < seg.size() && seg[sp] == QLatin1Char(' ')) ++sp;
                if (sp > 0 && sp < seg.size() && isChinesePunct(seg[sp])) {
                    seg.remove(0, sp);
                } else if (sp > 1) {
                    seg.remove(0, sp - 1);
                }
            }
            if (nextInline) {
                qsizetype end = seg.size();
                while (end > 0 && seg[end - 1] == QLatin1Char(' ')) --end;
                const qsizetype sp = seg.size() - end;
                if (sp > 0 && end > 0 && isChinesePunct(seg[end - 1])) {
                    seg.chop(sp);
                } else if (sp > 1) {
                    seg.chop(sp - 1);
                }
            }
            out += seg;
        }
    }
    return out;
}

QJsonObject object(const QString &text, QString *error) {
    auto fail = [&](const QString &why) { if (error) *error = why; return QJsonObject(); };
    if (text.trimmed().isEmpty()) return fail(QStringLiteral("AI 返回了空内容"));
    const QString slice = extractJsonSlice(text);
    if (slice.isEmpty()) return fail(QStringLiteral("AI 返回的内容里没有找到 JSON"));
    // 先修复单反斜杠（防止 \\frac/\\neq 等被当成合法控制字符悄悄吃掉）
    QJsonParseError err;
    QJsonDocument doc = QJsonDocument::fromJson(fixEscapes(slice).toUtf8(), &err);
    if (err.error != QJsonParseError::NoError) doc = QJsonDocument::fromJson(slice.toUtf8(), &err);
    if (err.error != QJsonParseError::NoError) return fail(looksTruncatedJson(slice) ? QStringLiteral("AI 返回的 JSON 被截断了，不完整") : QStringLiteral("AI 返回的 JSON 格式不对，无法解析"));
    if (!doc.isObject()) return fail(QStringLiteral("AI 返回的内容不是有效的 JSON 对象"));
    return doc.object();
}

Sheet read(const QString &text) {
    Sheet sheet;
    const QJsonObject root = object(text, &sheet.error);
    if (!sheet.error.isEmpty()) return sheet;
    sheet.kind = sVal(root, QStringLiteral("kind"));
    sheet.title = sVal(root, QStringLiteral("title"));
    const bool hasQuestions = root.value(QStringLiteral("questions")).isArray();
    if (sheet.kind.isEmpty()) {
        if (!hasQuestions) {
            sheet.error = QStringLiteral("AI 返回的内容里缺少题目数据");
            return sheet;
        }
        sheet.kind = QStringLiteral("paper");
    }

    if (sheet.kind == QStringLiteral("sheet") || sheet.kind == QStringLiteral("other")) {
        return sheet;
    }

    const QJsonArray items = root.value(QStringLiteral("questions")).toArray();
    if (items.isEmpty()) {
        sheet.error = QStringLiteral("没有认出题目");
        return sheet;
    }

    static const char *kOptionLabels[] = {"A", "B", "C", "D", "E", "F", "G", "H"};

    for (const QJsonValue &qv : items) {
        if (!qv.isObject()) continue;
        const QJsonObject q = qv.toObject();

        Question out;
        out.number = numberVal(q);
        out.section = sVal(q, QStringLiteral("section"));
        out.unsure = sVal(q, QStringLiteral("unsure"));
        out.goesOn = q.value(QStringLiteral("goes_on")).toBool(false);

        const QJsonArray lines = q.value(QStringLiteral("lines")).toArray();
        QList<int> lineNums;
        for (const QJsonValue &lv : lines) {
            if (lv.isDouble()) lineNums.append(qRound(lv.toDouble()));
        }
        if (lineNums.size() >= 2) {
            out.first = std::min(lineNums[0], lineNums[1]);
            out.last = std::max(lineNums[0], lineNums[1]);
        } else if (lineNums.size() == 1) {
            out.first = lineNums[0];
            out.last = lineNums[0];
        }

        const QString kind = sVal(q, QStringLiteral("kind"));
        QString stem = stripLeadingNumber(sVal(q, QStringLiteral("stem")), out.number);
        stem = cleanStem(stem);
        stem = fixMath(stem);

        const QString rawAnswer = sVal(q, QStringLiteral("answer"));
        const QString answer = (kind == QStringLiteral("judge")) ? rawAnswer : fixMath(rawAnswer);
        const QString solution = fixMath(sVal(q, QStringLiteral("solution")));

        // 题干配图
        collectFigures(q.value(QStringLiteral("figures")).toArray(), QJsonArray{QStringLiteral("figures")}, out.figures);

        // 选项（不把 figure 放进 body）
        QJsonArray options;
        const QJsonArray rawOpts = q.value(QStringLiteral("options")).toArray();
        for (int oi = 0; oi < rawOpts.size(); ++oi) {
            QString label;
            QString optText;
            if (rawOpts[oi].isString()) {
                optText = rawOpts[oi].toString();
            } else if (rawOpts[oi].isObject()) {
                const QJsonObject oo = rawOpts[oi].toObject();
                label = cleanOptionLabel(sVal(oo, QStringLiteral("label")));
                optText = sVal(oo, QStringLiteral("text"));
                const QJsonValue figVal = oo.value(QStringLiteral("figure"));
                if (const int mark = parseMark(figVal)) {
                    Figure fig;
                    fig.path = QJsonArray{QStringLiteral("options"), oi, QStringLiteral("figure")};
                    fig.mark = mark;
                    out.figures.append(fig);
                } else if (figVal.isArray()) {
                    const QRectF box = parseBox(figVal);
                    if (!box.isNull()) {
                        Figure fig;
                        fig.path = QJsonArray{QStringLiteral("options"), oi, QStringLiteral("figure")};
                        fig.box = box;
                        out.figures.append(fig);
                    }
                } else if (figVal.isObject()) {
                    const QJsonObject fo = figVal.toObject();
                    Figure fig;
                    fig.path = QJsonArray{QStringLiteral("options"), oi, QStringLiteral("figure")};
                    fig.mark = parseMark(fo.value(QStringLiteral("mark")));
                    fig.image = fo.value(QStringLiteral("image")).toInt();
                    fig.box = parseBox(fo.value(QStringLiteral("bbox")));
                    fig.caption = fixMath(sVal(fo, QStringLiteral("caption")));
                    fig.side = normalizeSide(sVal(fo, QStringLiteral("position")));
                    out.figures.append(fig);
                }
            } else {
                continue;
            }
            if (label.isEmpty()) {
                label = (oi < 8) ? QString::fromLatin1(kOptionLabels[oi]) : QStringLiteral("?");
            }
            optText = fixMath(stripOptionPrefix(optText, label));
            options.append(QJsonObject{
                {QStringLiteral("label"), label},
                {QStringLiteral("text"), optText},
            });
        }

        // 小问（配图放到 out.figures，不放进 body）
        const QJsonArray parts = parseParts(q.value(QStringLiteral("parts")).toArray(),
                                            QJsonArray{QStringLiteral("parts")}, out.figures);

        QJsonArray statements;
        for (const QJsonValue &sv : q.value(QStringLiteral("statements")).toArray()) {
            // 序号由题型排，这里只留内容
            static const QRegularExpression order(QStringLiteral("^\\s*(?:[\u2460-\u2473]|[(（]\\d+[)）]|\\d+[.．、])\\s*"));
            const QString text = sv.toString().remove(order).trimmed();
            if (!text.isEmpty()) statements.append(fixMath(text));
        }
        const bool multiple = kind == QStringLiteral("choice") && (q.value(QStringLiteral("multiple")).toBool(false) || rawAnswer.count(QRegularExpression(QStringLiteral("[A-H]"))) > 1);
        // 只有单选的组合选择题单独存命题，别的题写回题干里，不能丢
        if (kind != QStringLiteral("choice") || multiple || options.isEmpty()) {
            for (qsizetype n = 0; n < statements.size(); ++n) {
                stem += QStringLiteral("\n\n") + QChar(ushort(0x2460 + n)) + statements[n].toString();
            }
            statements = {};
        }
        // 这种题型放不下的选项、小问也写回题干，配图跟着归到题干
        auto toStem = [&](const QString &from) {
            qsizetype count = 0;
            for (const auto &f : out.figures) if (f.path.at(0).toString() == QLatin1String("figures")) ++count;
            for (auto &f : out.figures) if (f.path.at(0).toString() == from) f.path = QJsonArray{QStringLiteral("figures"), count++};
        };
        if (kind != QStringLiteral("choice") && !options.isEmpty()) {
            static const QRegularExpression digits(QStringLiteral("^[(（]?(\\d+)[)）.．、]?$"));
            for (const QJsonValue &o : std::as_const(options)) {
                const QString label = o[QStringLiteral("label")].toString();
                const auto m = digits.match(label);
                stem += QStringLiteral("\n\n") + (m.hasMatch() ? QStringLiteral("（%1）").arg(m.captured(1)) : label + QStringLiteral(". ")) + o[QStringLiteral("text")].toString();
            }
            toStem(QStringLiteral("options"));
        }
        if ((kind == QStringLiteral("choice") && !options.isEmpty()) || kind == QStringLiteral("judge") || kind == QStringLiteral("fill")) {
            for (qsizetype n = 0; n < parts.size(); ++n) stem += QStringLiteral("\n\n（%1）").arg(n + 1) + parts[n][QStringLiteral("stem")].toString();
            if (!parts.isEmpty()) toStem(QStringLiteral("parts"));
        }

        if (kind == QStringLiteral("choice") && !options.isEmpty()) {
            stem = normalizeChoiceEnding(stem);
            QJsonArray letters;
            for (QChar c : rawAnswer) {
                if (c.unicode() >= 'A' && c.unicode() <= 'Z') {
                    letters.append(QString(c));
                }
            }
            if (!statements.isEmpty() && !multiple) {
                out.type = QStringLiteral("combo_choice");
            } else if (multiple) {
                out.type = QStringLiteral("multi_choice");
            } else {
                out.type = QStringLiteral("single_choice");
            }
            QJsonObject body{
                {QStringLiteral("kind"), QStringLiteral("choice")},
                {QStringLiteral("stem"), stem},
                {QStringLiteral("options"), options},
                {QStringLiteral("answer"), letters},
                {QStringLiteral("solution"), solution},
            };
            if (!statements.isEmpty()) body.insert(QStringLiteral("statements"), statements);
            out.body = body;
        } else if (kind == QStringLiteral("judge")) {
            QJsonObject body{
                {QStringLiteral("kind"), QStringLiteral("judge")},
                {QStringLiteral("stem"), stem},
                {QStringLiteral("solution"), solution},
            };
            const QString aLow = rawAnswer.toLower();
            if (rawAnswer == QStringLiteral("对") || rawAnswer == QStringLiteral("正确")
                || rawAnswer == QStringLiteral("√") || aLow == QStringLiteral("t") || aLow == QStringLiteral("true")) {
                body.insert(QStringLiteral("answer"), true);
            } else if (rawAnswer == QStringLiteral("错") || rawAnswer == QStringLiteral("错误")
                       || rawAnswer == QStringLiteral("×") || aLow == QStringLiteral("f") || aLow == QStringLiteral("false")) {
                body.insert(QStringLiteral("answer"), false);
            }
            out.type = QStringLiteral("judge");
            out.body = body;
        } else if (kind == QStringLiteral("fill")) {
            stem = normalizeFillBlanks(stem);
            const int blankCount = countBlanks(stem);
            if (blankCount == 0) {
                out.notes.append(QStringLiteral("题干里没认出空，先当解答题，请校对"));
                out.type = QStringLiteral("solution");
                out.body = QJsonObject{
                    {QStringLiteral("kind"), QStringLiteral("solution")},
                    {QStringLiteral("stem"), stem},
                    {QStringLiteral("parts"), QJsonArray()}, // 小问已经写进题干
                    {QStringLiteral("answer"), answer},
                    {QStringLiteral("solution"), solution},
                };
            } else {
                QStringList given;
                for (const QJsonValue &bv : q.value(QStringLiteral("blank_answers")).toArray()) {
                    if (bv.isString()) given.append(fixMath(bv.toString().trimmed()));
                }
                if (given.isEmpty() && blankCount == 1 && !answer.isEmpty()) {
                    given.append(answer);
                }
                QJsonArray blanks;
                for (int bi = 0; bi < blankCount; ++bi) {
                    blanks.append(QJsonObject{
                        {QStringLiteral("answer"), bi < given.size() ? given[bi] : QString()},
                    });
                }
                out.type = QStringLiteral("fill");
                out.body = QJsonObject{
                    {QStringLiteral("kind"), QStringLiteral("fill")},
                    {QStringLiteral("stem"), stem},
                    {QStringLiteral("blanks"), blanks},
                    {QStringLiteral("solution"), solution},
                };
            }
        } else {
            if (kind == QStringLiteral("choice") && options.isEmpty()) {
                out.notes.append(QStringLiteral("选择题没有选项，先当解答题，请校对"));
            }
            out.type = QStringLiteral("solution");
            out.body = QJsonObject{
                {QStringLiteral("kind"), QStringLiteral("solution")},
                {QStringLiteral("stem"), stem},
                {QStringLiteral("parts"), parts},
                {QStringLiteral("answer"), answer},
                {QStringLiteral("solution"), solution},
            };
        }

        sheet.questions.append(out);
    }

    if (sheet.questions.isEmpty()) {
        sheet.error = QStringLiteral("没有认出题目");
    }
    return sheet;
}

} // namespace Reply
