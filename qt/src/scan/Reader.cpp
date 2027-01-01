#include "Reader.h"
#include <QBuffer>
#include <QFile>
#include <QPainter>
#include <QRegularExpression>
#include <QSet>
#include <algorithm>

namespace Reader {
/// 发出去的图最长边
static constexpr int longest = 2400;

static QRectF scaled(const QRectF &r, double x, double y) { return {r.x() * x, r.y() * y, r.width() * x, r.height() * y}; }

/// 印刷的字和手写连成一片时，几行会并成一行，或者整行认不出，行号就对不上题。
/// 题目都从左边界写起，手写很少压到那里：只看左边一窄条，有字没有行的补一行，一行里有好几处字的拆开
static void mendRows(Panel &p, const QImage &image) {
    const double em = p.layout.text;
    QMap<int, QVector<Layout::Row>> columns;
    for (const auto &r : p.rows) columns[r.column].append(r);
    const auto gray = image.convertToFormat(QImage::Format_Grayscale8);
    p.rows.clear();
    for (auto it = columns.begin(); it != columns.end(); ++it) {
        const auto &rows = it.value();
        QVector<double> lefts;
        double right = 0, top = 1e9, bottom = 0;
        for (const auto &r : rows) { lefts.append(r.rect.left()); right = std::max(right, r.rect.right()); top = std::min(top, r.rect.top()); bottom = std::max(bottom, r.rect.bottom()); }
        if (rows.size() < 5) { p.rows += rows; continue; }
        std::sort(lefts.begin(), lefts.end());
        const double left = lefts[lefts.size() / 4];
        const int from = std::max(0, int(left - em * 0.3)), to = std::min(gray.width(), int(left + em * 4));
        // 左边一窄条里，一行一行的字
        QVector<std::pair<double, double>> marks;
        int start = -1, last = -1;
        auto close = [&] { if (start >= 0 && last - start + 1 > em * 0.55) marks.append({start, last + 1}); start = -1; };
        for (int y = std::max(0, int(top)); y < std::min(gray.height(), int(bottom) + 1); ++y) {
            const auto *line = gray.constScanLine(y);
            int dark = 0;
            for (int x = from; x < to; ++x) dark += line[x] < 140;
            if (dark >= 3) { if (start < 0) start = y; last = y; } else if (start >= 0 && y - last > em * 0.18) close();
        }
        close();
        QVector<Layout::Row> mended;
        QVector<bool> used(marks.size());
        for (const auto &r : rows) {
            QVector<double> inside;
            for (qsizetype i = 0; i < marks.size(); ++i) {
                const double middle = (marks[i].first + marks[i].second) / 2;
                if (middle < r.rect.top() - em * 0.2 || middle > r.rect.bottom() + em * 0.2) continue;
                used[i] = true;
                if (inside.isEmpty() || middle - inside.last() > em * 1.4) inside.append(middle);
            }
            // 分式、大括号也会高一些，到这么高还有好几处字才拆
            if (r.rect.height() < em * 3.2 || inside.size() < 2) { mended.append(r); continue; }
            double y = r.rect.top();
            for (qsizetype i = 0; i < inside.size(); ++i) {
                const double end = i + 1 < inside.size() ? (inside[i] + inside[i + 1]) / 2 : r.rect.bottom();
                auto part = r;
                part.rect.setTop(y);
                part.rect.setBottom(end);
                mended.append(part);
                y = end;
            }
        }
        for (qsizetype i = 0; i < marks.size(); ++i) {
            if (used[i] || marks[i].second - marks[i].first > em * 3) continue;
            mended.append({QRectF(left, marks[i].first, right - left, marks[i].second - marks[i].first), it.key()});
        }
        std::stable_sort(mended.begin(), mended.end(), [](auto &a, auto &b) { return a.rect.center().y() < b.rect.center().y(); });
        p.rows += mended;
    }
}

/// 在两行之间、不穿过图的地方把一版切成几块
static QVector<QRect> slices(const Panel &p, const QSize &size, int count) {
    QVector<int> cuts{0};
    for (int n = 1; n < count; ++n) {
        const double want = double(size.height()) * n / count;
        double best = -1, far = 1e9;
        for (const auto &r : p.rows) {
            const double y = r.rect.top() - p.layout.text * 0.3;
            auto crosses = [&](const QRectF &b) { return b.top() < y && b.bottom() > y; };
            const bool isBlocked = std::any_of(p.rows.begin(), p.rows.end(), [&](const Layout::Row &o) { return crosses(o.rect); }) || std::any_of(p.marks.begin(), p.marks.end(), crosses);
            if (!isBlocked && std::abs(y - want) < far) { far = std::abs(y - want); best = y; }
        }
        if (best > cuts.last() + size.height() * 0.1 && far < size.height() * 0.2) cuts.append(int(best));
    }
    cuts.append(size.height());
    QVector<QRect> out;
    for (qsizetype i = 0; i + 1 < cuts.size(); ++i) out.append(QRect(0, cuts[i], size.width(), cuts[i + 1] - cuts[i]));
    return out;
}

/// 一版的图：擦掉彩色笔迹，盖上用户遮的地方
static QImage cut(const QImage &page, const QRect &place, const Options &options) {
    auto image = page.copy(place).convertToFormat(QImage::Format_RGB32);
    if (options.isMarked) Clean::dropInk(image);
    QPainter painter(&image);
    for (const auto &m : options.masks) {
        const auto r = scaled(m, page.width(), page.height()).translated(-place.topLeft()).intersected(QRectF(image.rect()));
        if (!r.isEmpty()) painter.fillRect(r, Qt::white);
    }
    return image;
}

QRectF nameBar(const QImage &page, const Options &options) {
    const auto place = Clean::panels(page).value(0);
    if (!options.hidesName || place.isEmpty()) return {};
    const auto bar = Clean::nameBar(Layout::analyze(cut(page, place, options)));
    return bar.isEmpty() ? QRectF() : scaled(bar.translated(place.topLeft()), 1.0 / page.width(), 1.0 / page.height());
}

Prepared prepare(const QImage &page, const Options &options) {
    Prepared out;
    out.size = page.size();
    const double w = page.width(), h = page.height();
    int row = 1, mark = 1;
    for (const auto &place : Clean::panels(page)) {
        Panel p;
        p.place = place;
        auto image = cut(page, place, options);
        auto cover = [&](const QRectF &r) { QPainter painter(&image); painter.fillRect(r, Qt::white); out.hidden.append(scaled(r.translated(place.topLeft()), 1 / w, 1 / h)); };
        p.layout = Layout::analyze(image);
        if (Clean::isAnswerSheet(p.layout)) out.isSheet = true;
        p.rows = Layout::rows(p.layout);
        mendRows(p, image);
        if (options.hidesName && out.panels.isEmpty()) {
            if (const auto bar = Clean::nameBar(p.layout); !bar.isEmpty()) {
                cover(bar);
                p.rows.removeIf([&](const Layout::Row &r) { return r.rect.center().y() < bar.bottom(); });
                p.layout.figures.removeIf([&](const QRectF &f) { return f.center().y() < bar.bottom(); });
                p.layout.captioned = QVector<bool>(p.layout.figures.size());
            }
        }
        p.firstRow = row;
        p.firstMark = mark;
        row += int(p.rows.size());
        const double em = p.layout.text, scale = std::min(1.0, double(longest) / std::max(image.width(), image.height()));
        for (const auto &f : p.layout.figures) if (f.width() > em * 2.5 && f.height() > em * 2.5) p.marks.append(f);
        // 从上到下、从左到右编
        std::sort(p.marks.begin(), p.marks.end(), [&](auto &a, auto &b) { return std::abs(a.center().y() - b.center().y()) > em * 3 ? a.center().y() < b.center().y() : a.left() < b.left(); });
        mark += int(p.marks.size());
        for (const auto &place : slices(p, image.size(), options.slices)) out.slices.append({int(out.panels.size()), place});
        auto sent = scale < 1 ? image.scaled(image.size() * scale, Qt::IgnoreAspectRatio, Qt::SmoothTransformation) : image;
        sent = sent.convertToFormat(QImage::Format_Grayscale8).convertToFormat(QImage::Format_RGB32);
        Layout::number(sent, p.rows, em, scale, p.firstRow);
        QPainter painter(&sent);
        painter.setRenderHint(QPainter::Antialiasing);
        QFont font("Arial");
        font.setPixelSize(std::max(14, int(em * scale * 0.7)));
        font.setBold(true);
        painter.setFont(font);
        for (qsizetype i = 0; i < p.marks.size(); ++i) {
            const auto r = scaled(p.marks[i], scale, scale).adjusted(-3, -3, 3, 3);
            painter.setPen(QPen(QColor(40, 90, 255), 1));
            painter.drawRect(r);
            painter.drawText(QPointF(r.right() + 3, r.top() + font.pixelSize()), "F" + QString::number(p.firstMark + i));
        }
        painter.end();
        for (const auto &s : out.slices) if (s.panel == out.panels.size()) out.images.append(sent.copy(scaled(s.place, scale, scale).toAlignedRect()));
        out.panels.append(p);
    }
    return out;
}

static QString resource(const QString &name) {
    QFile file(":/" + name);
    return file.open(QFile::ReadOnly) ? QString::fromUtf8(file.readAll()) : QString();
}
QString prompt(const Options &options) {
    return resource("reading.txt").replace("{MARKED}", options.isMarked ? "卷子上有学生手写的演算、答案、圈画，还可能有老师的批改。手写的一概不要：不抄进题目，也不当作答案，横线上、括号里写的字也不要。" : "");
}
QString judgePrompt(const Options &options, const QStringList &texts) { return resource("judging.txt").replace("{TEXTS}", texts.join("\n\n")) + prompt(options); }

QString plain(const Reply::Question &q) {
    QStringList out{q.body["stem"].toString()};
    for (const auto &v : q.body["statements"].toArray()) out.append(v.toString());
    for (const auto &v : q.body["options"].toArray()) out.append(v.toObject()["label"].toString() + ". " + v.toObject()["text"].toString());
    std::function<void(const QJsonArray &)> parts = [&](const QJsonArray &list) {
        int n = 0;
        for (const auto &v : list) { out.append(QString("(%1) ").arg(++n) + v.toObject()["stem"].toString()); parts(v.toObject()["parts"].toArray()); }
    };
    parts(q.body["parts"].toArray());
    return out.join("\n");
}

QString difference(const QString &a, const QString &b) {
    const int n = int(a.size()), m = int(b.size());
    // 一道题几百个字，直接算最长公共子序列
    QVector<QVector<int>> same(n + 1, QVector<int>(m + 1));
    for (int i = n - 1; i >= 0; --i) for (int j = m - 1; j >= 0; --j) same[i][j] = a[i] == b[j] ? same[i + 1][j + 1] + 1 : std::max(same[i + 1][j], same[i][j + 1]);
    QStringList out;
    int i = 0, j = 0, shownTo = 0;
    while (i < n || j < m) {
        if (i < n && j < m && a[i] == b[j]) { ++i; ++j; continue; }
        const int fromA = i, fromB = j;
        // 中间只隔一两个字的并成一处
        for (int together = 0; i < n || j < m;) {
            if (i < n && j < m && a[i] == b[j]) { int run = 0; while (i + run < n && j + run < m && a[i + run] == b[j + run]) ++run; if (run > 2 || i + run == n || j + run == m) break; i += run; j += run; ++together; continue; }
            if (j >= m || i < n && same[i + 1][j] >= same[i][j + 1]) ++i; else ++j;
        }
        const int before = std::max(shownTo, fromA - 8);
        out.append("…" + a.mid(before, fromA - before) + "【" + a.mid(fromA, i - fromA) + "｜" + b.mid(fromB, j - fromB) + "】" + a.mid(i, 8) + "…");
        shownTo = i;
    }
    return out.join("  ").replace('\n', ' ');
}

QString essence(const Reply::Question &q) {
    static const QList<std::pair<QRegularExpression, QString>> rules = [] {
        QList<std::pair<QRegularExpression, QString>> out;
        for (const auto &[from, to] : std::initializer_list<std::pair<const char *, const char *>>{
                 {R"(\\(leqslant|leq|le)(?![a-zA-Z]))", "≤"}, {R"(\\(geqslant|geq|ge)(?![a-zA-Z]))", "≥"}, {R"(\\(neq|ne)(?![a-zA-Z]))", "≠"},
                 {R"(\\(varnothing|emptyset)(?![a-zA-Z]))", "∅"}, {R"(\\(dfrac|tfrac)(?![a-zA-Z]))", "frac"}, {R"(\\(mid|vert|lvert|rvert)(?![a-zA-Z]))", "|"},
                 {R"(\\(ldots|cdots|dots)(?![a-zA-Z]))", "…"}, {R"(\\(Rightarrow|implies)(?![a-zA-Z]))", "⇒"}, {R"(\\(Leftrightarrow|iff)(?![a-zA-Z]))", "⇔"},
                 {R"(\\math(bf|bb|rm|it)|\\operatorname)", ""}, {R"(\\(begin|end)\{(cases|array|aligned)\}(\{[lcr|]+\})?)", ""},
                 {R"(\\(quad|qquad|displaystyle|limits|left|right|middle|bigl|bigr|Bigl|Bigr|big|Big|text|,|;|!|:)(?![a-zA-Z]))", ""},
                 // 大括号留着：x^{2}、{1,2} 都去掉后仍可比，次序不变就行
                 {R"([\s$\\{}&“”"'．.。，,；;：:、（）()\[\]　])", ""}})
            out.append({QRegularExpression(from), to});
        return out;
    }();
    auto text = plain(q);
    // 区间的开闭去掉括号就看不出了，先换成字
    for (const auto &[from, to] : std::initializer_list<std::pair<QString, QString>>{{"\\left[", "〔"}, {"\\left(", "("}, {"\\right]", "〕"}, {"\\right)", ")"}, {"[", "〔"}, {"]", "〕"}}) text.replace(from, to);
    for (const auto &[from, to] : rules) text.replace(from, to);
    return q.type + text;
}

QString closeUpPrompt(const Options &options, const Reply::Sheet &sheet) {
    QStringList numbers;
    for (const auto &q : sheet.questions) numbers.append(q.number.isEmpty() ? "没有题号，是上一页没写完的那道" : q.number);
    return resource("closeup.txt").replace("{COUNT}", QString::number(numbers.size())).replace("{NUMBERS}", numbers.join("、")) + prompt(options);
}

/// 一模一样的两个选项，如“A、D”
static QString twins(const Reply::Question &q) {
    QMap<QString, QString> seen;
    for (const auto &v : q.body.value("options").toArray()) {
        const auto text = v.toObject()["text"].toString().simplified(), label = v.toObject()["label"].toString();
        if (!text.isEmpty() && seen.contains(text)) return seen[text] + "、" + label;
        seen.insert(text, label);
    }
    return {};
}

/// 分数指数和分母带指数的分式，印出来很像，模型两遍都可能看错：x 的二分之一次方认成 1/x²。少见，都让老师看一眼
static const QString alike = "分数指数和分式印出来很像，请对照原图看一眼";
static bool looksAlike(const Reply::Question &q) {
    static const QRegularExpression risky(R"(\\[dt]?frac\{-?\d\}\{[a-zA-Z]\^\{?\d\}?\})");
    return QString::fromUtf8(QJsonDocument(q.body).toJson()).contains(risky);
}

QList<Dispute> merge(Reply::Sheet &first, const Reply::Sheet &second) {
    QList<Dispute> out;
    const bool isWhole = first.questions.size() == second.questions.size();
    for (int i = 0; i < first.questions.size(); ++i) {
        auto &q = first.questions[i];
        const Reply::Question *other = nullptr;
        if (isWhole) other = &second.questions[i];
        else for (const auto &o : second.questions) if (!q.number.isEmpty() && o.number == q.number) { other = &o; break; }
        if (!other) { q.notes.append("这道题只认成了一遍，没有核对"); continue; }
        if (!twins(q).isEmpty() || essence(q) != essence(*other)) out.append({i, *other});
        if (!q.figures.isEmpty() && other->figures.isEmpty()) q.notes.append("配图可能是手写的，请看一眼");
        // 两遍都觉得看不清的才值得打扰人
        if (other->unsure.isEmpty()) q.unsure.clear();
        if (looksAlike(q) || looksAlike(*other)) q.notes.append(alike);
    }
    return out;
}

void judge(Reply::Sheet &sheet, const QList<Dispute> &disputes, const Reply::Sheet &judged) {
    for (qsizetype n = 0; n < disputes.size(); ++n) {
        auto &q = sheet.questions[disputes[n].index];
        const auto &other = disputes[n].other;
        const auto was = plain(q);
        // 定夺也会看错，所以凡是有分歧的都留一句，让老师看一眼。一般二十道里才有一道
        if (essence(q) != essence(other)) q.notes.append("两遍认得不一样，请对照原图：" + difference(was, plain(other)));
        const Reply::Question *third = nullptr;
        if (judged.questions.size() == disputes.size()) third = &judged.questions[n];
        else for (const auto &j : judged.questions) if (!q.number.isEmpty() && j.number == q.number) third = &j;
        if (!third || third->body.value("stem").toString().isEmpty()) continue;
        const auto result = essence(*third);
        if (result == essence(q)) continue;
        const auto &from = result == essence(other) ? other : *third;
        // 选项个数对不上时图会放错地方
        if (!q.figures.isEmpty() && from.body.value("options").toArray().size() != q.body.value("options").toArray().size()) continue;
        q.type = from.type;
        q.body = from.body;
    }
    for (auto &q : sheet.questions) if (const auto t = twins(q); !t.isEmpty()) q.notes.append("选项 " + t + " 认出来一样，多半漏了横线或负号，请对照原图");
}

QImage cleaned(const QImage &page, const Options &options) {
    auto out = page.convertToFormat(QImage::Format_RGB32);
    if (options.isMarked) Clean::dropInk(out);
    auto masks = options.masks;
    if (const auto bar = nameBar(page, options); !bar.isEmpty()) masks << bar;
    QPainter painter(&out);
    for (const auto &mask : masks) painter.fillRect(scaled(mask, page.width(), page.height()).toAlignedRect(), Qt::white);
    return out;
}

QImage closeUp(const Prepared &prepared, const QImage &page, const Options &options, const Reply::Question &q, double zoom) {
    QList<QImage> parts;
    int width = 0, height = 0;
    for (const auto &p : prepared.panels) {
        const int count = int(p.rows.size()), from = std::max(q.first, p.firstRow) - p.firstRow, to = std::min(q.last, p.firstRow + count - 1) - p.firstRow;
        if (q.first < 1 || from > to || !count) continue;
        // 行号可能差一两行，上下多带一点
        const double em = p.layout.text, top = p.rows[std::max(0, from - 1)].rect.top() - em * 0.5, bottom = p.rows[std::min(count - 1, to + 1)].rect.bottom() + em * 0.5;
        // 正文的右边界是按多数行估的，个别行会更长
        double right = p.layout.right;
        for (const auto &row : p.rows) right = std::max(right, row.rect.right());
        const QRect r = QRectF(p.layout.left - em * 2, top, right - p.layout.left + em * 4, bottom - top).toAlignedRect().intersected(QRect(QPoint(), p.place.size()));
        if (r.isEmpty()) continue;
        const auto box = r.translated(p.place.topLeft());
        auto image = page.copy(box).convertToFormat(QImage::Format_RGB32);
        if (options.isMarked) Clean::dropInk(image);
        if (!options.masks.isEmpty() || !prepared.hidden.isEmpty()) {
            QPainter painter(&image);
            auto cover = [&](const QList<QRectF> &masks) {
                for (const auto &mask : masks)
                    painter.fillRect(scaled(mask, page.width(), page.height()).translated(-box.topLeft()).toAlignedRect(), Qt::white);
            };
            cover(options.masks);
            cover(prepared.hidden);
        }
        parts.append(image);
        width = std::max(width, image.width());
        height += image.height();
    }
    // 没报行号，只好把第一块给它看
    if (parts.isEmpty()) return prepared.images.value(0);
    QImage out(width, height, QImage::Format_RGB32);
    out.fill(Qt::white);
    QPainter painter(&out);
    int y = 0;
    for (const auto &i : parts) { painter.drawImage(0, y, i); y += i.height(); }
    painter.end();
    return zoom > 1 ? out.scaledToWidth(std::min(longest, int(width * zoom)), Qt::SmoothTransformation) : out;
}

QList<Small> smalls(const Prepared &prepared, const QImage &page, const Options &options, const Reply::Sheet &sheet) {
    QList<Small> out;
    for (const auto &p : prepared.panels) {
        const double em = p.layout.text;
        const int count = int(p.rows.size());
        const auto image = cut(page, p.place, options);
        const auto gray = image.convertToFormat(QImage::Format_Grayscale8);
        QVector<QRectF> used;
        for (int n = 0; n < sheet.questions.size(); ++n) {
            const auto &q = sheet.questions[n];
            const int from = std::max(q.first, p.firstRow) - p.firstRow, to = std::min(q.last, p.firstRow + count - 1) - p.firstRow;
            if (q.first < 1 || from > to || !count) continue;
            // 行号可能差一行，下面多带一行；题里没写分数指数也没写分式的块，认出来了也对不上，不会乱改
            const QRect area = QRectF(p.layout.left - em, p.rows[from].rect.top() - em * 0.5, p.layout.right - p.layout.left + em * 4, p.rows[std::min(count - 1, to + 1)].rect.bottom() - p.rows[from].rect.top() + em).toAlignedRect().intersected(gray.rect());
            const int w = area.width(), h = area.height();
            if (w < em || h < em) continue;
            QVector<uchar> seen(qsizetype(w) * h);
            auto dark = [&](int x, int y) { return gray.constScanLine(area.y() + y)[area.x() + x] < 160; };
            QVector<QRectF> blobs;
            QVector<QPoint> stack;
            for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) {
                if (seen[qsizetype(y) * w + x] || !dark(x, y)) continue;
                int a = x, b = y, c = x, d = y;
                seen[qsizetype(y) * w + x] = 1;
                stack = {{x, y}};
                while (!stack.isEmpty()) {
                    const auto at = stack.takeLast();
                    a = std::min(a, at.x()), b = std::min(b, at.y()), c = std::max(c, at.x()), d = std::max(d, at.y());
                    for (int j = std::max(0, at.y() - 1); j <= std::min(h - 1, at.y() + 1); ++j) for (int i = std::max(0, at.x() - 1); i <= std::min(w - 1, at.x() + 1); ++i)
                        if (!seen[qsizetype(j) * w + i] && dark(i, j)) { seen[qsizetype(j) * w + i] = 1; stack.append({i, j}); }
                }
                if (c - a + d - b > em * 0.15) blobs.append(QRectF(a, b, c - a + 1, d - b + 1));
            }
            QVector<QRectF> found;
            for (const auto &bar : std::as_const(blobs)) {
                if (bar.width() < em * 0.2 || bar.width() > em * 1.3 || bar.height() > em * 0.14 || bar.width() < bar.height() * 3) continue;
                // 分数线：上下各有一个小字，比正文的数字矮
                auto small = [&](bool isAbove) {
                    return std::any_of(blobs.begin(), blobs.end(), [&](const QRectF &t) {
                        const double gap = isAbove ? bar.top() - t.bottom() : t.top() - bar.bottom();
                        return gap > -em * 0.05 && gap < em * 0.3 && t.height() > em * 0.18 && t.height() < em * 0.56 && t.center().x() > bar.left() - em * 0.1 && t.center().x() < bar.right() + em * 0.1;
                    });
                };
                if (small(true) && small(false)) found.append(bar);
            }
            std::sort(found.begin(), found.end(), [&](auto &a, auto &b) { return std::abs(a.center().y() - b.center().y()) > em ? a.center().y() < b.center().y() : a.left() < b.left(); });
            for (const auto &bar : std::as_const(found)) {
                const auto at = bar.translated(area.topLeft());
                if (std::any_of(used.begin(), used.end(), [&](auto &u) { return u.intersects(at); })) continue;
                used.append(at);
                const auto r = QRectF(at.left() - em * 1.5, at.top() - em * 0.8, at.width() + em * 2.1, em * 2.2).toAlignedRect().intersected(image.rect());
                out.append({n, image.copy(r).scaledToHeight(420, Qt::SmoothTransformation)});
            }
        }
    }
    return out;
}

QString smallPrompt(int count) { return resource("small.txt").replace("{COUNT}", QString::number(count)).trimmed(); }

void mend(Reply::Sheet &sheet, const QList<Small> &smalls, const QStringList &answers) {
    if (answers.size() != smalls.size()) return;
    static const QRegularExpression power(R"(([a-zA-Z0-9)\]])\s*\^\s*\{?\s*(-?)\s*\\[dt]?frac\s*\{\s*(\w+)\s*\}\s*\{\s*(\w+)\s*\}\s*\}?)");
    struct Form { QString base, sign, top, bottom; auto operator<=>(const Form &) const = default; };
    auto formOf = [](const QRegularExpressionMatch &m) { return Form{m.captured(1), m.captured(2), m.captured(3), m.captured(4)}; };
    QVector<std::pair<int, Form>> seen;
    for (qsizetype i = 0; i < smalls.size(); ++i) if (const auto m = power.match(answers[i]); m.hasMatch()) seen.append({smalls[i].index, formOf(m)});
    // JSON 里反斜杠是两个
    auto textOf = [&](int n) { return QString::fromUtf8(QJsonDocument(sheet.questions[n].body).toJson(QJsonDocument::Compact)); };
    const QString frac = R"(\\\\[dt]?frac\s*\{\s*%1\s*\}\s*\{\s*%2\s*\})";
    auto right = [&](const Form &f) { return QRegularExpression(QRegularExpression::escape(f.base) + R"(\s*\^\s*\{\s*)" + (f.sign.isEmpty() ? "" : R"(-\s*)") + frac.arg(f.top, f.bottom) + R"(\s*\})"); };
    auto has = [&](int n, const Form &f) { return std::any_of(seen.begin(), seen.end(), [&](auto &s) { return std::abs(s.first - n) <= 1 && s.second == f; }); };
    for (qsizetype i = 0; i < seen.size(); ++i) {
        const auto [index, f] = seen[i];
        if (seen.indexOf(seen[i]) < i) continue;
        // 行号可能差一行，归到了旁边那道
        QVector<int> near;
        for (int n : {index, index + 1, index - 1}) if (n >= 0 && n < sheet.questions.size()) near.append(n);
        if (std::any_of(near.begin(), near.end(), [&](int n) { return textOf(n).contains(right(f)); })) continue;
        const QString now = f.base + "^{" + f.sign + R"(\\frac{)" + f.top + "}{" + f.bottom + "}}", shown = QString(now).replace(R"(\\)", R"(\)");
        auto other = f;
        other.sign = f.sign.isEmpty() ? "-" : "";
        const QRegularExpression split(frac.arg(f.top, QRegularExpression::escape(f.base) + R"(\s*\^\s*\{?\s*)" + f.bottom + R"(\s*\}?)"));
        for (int n : near) {
            auto body = textOf(n);
            auto &q = sheet.questions[n];
            const auto wrong = body.count(split) == 1 ? split : !has(n, other) && body.count(right(other)) == 1 ? right(other) : QRegularExpression();
            if (!wrong.pattern().isEmpty()) {
                const auto m = wrong.match(body);
                body.replace(m.capturedStart(), m.capturedLength(), now);
                q.body = QJsonDocument::fromJson(body.toUtf8()).object();
                q.notes.append("小字放大后是 $" + shown + "$，已经改过来，请看一眼");
                if (!looksAlike(q)) q.notes.removeAll(alike);
                break;
            }
            // 题里有这个底数的分数指数，放大后却没见过：多半是数字认错了，改成哪个说不准
            bool isOdd = false;
            for (auto all = power.globalMatch(QString(body).replace(R"(\\)", R"(\)")); all.hasNext();) { const auto g = formOf(all.next()); isOdd |= g.base == f.base && !has(n, g); }
            if (isOdd) { q.notes.append("放大看有 $" + shown + "$，题里没有，请对照原图"); break; }
        }
    }
}

QByteArray crop(const QImage &page, const QRectF &ratio) {
    const auto r = scaled(ratio, page.width(), page.height()).toAlignedRect().intersected(page.rect());
    if (r.isEmpty()) return {};
    auto image = page.copy(r).convertToFormat(QImage::Format_RGB32);
    Layout::clean(image);
    QByteArray out;
    QBuffer buffer(&out);
    buffer.open(QBuffer::WriteOnly);
    image.save(&buffer, "PNG");
    return out;
}

/// 一道题占几行，按抄下来的字数估
static double needed(const Reply::Question &q, double cap) {
    auto widths = [](const QJsonArray &list, const char *key) { QVector<double> out; for (const auto &v : list) out.append(Layout::widthOf(key ? v.toObject()[key].toString() : v.toString())); return out; };
    return Layout::rowsNeeded(Layout::widthOf(q.body["stem"].toString()), widths(q.body["options"].toArray(), "text"), widths(q.body["statements"].toArray(), nullptr), widths(q.body["parts"].toArray(), "stem"), cap);
}

/// 几道题在一版里各从哪行到哪行（0 起）。模型报的行号大体准，偶尔差一两行：题目开头多半靠着左边界，照这个在附近挪。
/// hints 是模型报的，按次序
static QVector<std::pair<int, int>> settle(const Panel &p, const QVector<std::pair<int, int>> &hints) {
    const int n = int(p.rows.size()), m = int(hints.size());
    if (!n || !m) return {};
    const double em = p.layout.text, never = 1e9;
    // 每一栏的左边界：报上来的开头里靠左的
    QMap<int, QVector<double>> lefts;
    for (const auto &h : hints) { const auto &r = p.rows[std::clamp(h.first, 0, n - 1)]; lefts[r.column].append(r.rect.left()); }
    // 报的整体差一行时，这些开头全是缩进的行，所以也看整栏的行
    QMap<int, QVector<double>> all;
    for (const auto &r : p.rows) all[r.column].append(r.rect.left());
    for (auto it = all.begin(); it != all.end(); ++it) { auto &v = it.value(); std::sort(v.begin(), v.end()); if (v.size() >= 6) for (qsizetype k = 0, c = lefts[it.key()].size(); k < c; ++k) lefts[it.key()][k] = std::min(lefts[it.key()][k], std::max(lefts[it.key()][k] - em * 3, v[v.size() / 5])); }
    for (auto &l : lefts) std::sort(l.begin(), l.end());
    auto cost = [&](int k, int at) {
        const auto &r = p.rows[at];
        const auto &l = lefts[r.column];
        const double indent = l.isEmpty() ? 0 : (r.rect.left() - l[l.size() / 4]) / em;
        return std::min(std::abs(at - hints[k].first), 6) + 1.6 * std::clamp(indent - 0.5, 0.0, 1.2);
    };
    // 每道题的开头一行比一行靠后，总的挪动最少
    QVector<QVector<double>> best(m, QVector<double>(n, never));
    QVector<QVector<int>> from(m, QVector<int>(n, -1));
    for (int k = 0; k < m; ++k) {
        double low = k ? never : 0;
        int at = -1;
        for (int i = 0; i < n; ++i) {
            if (k && i && best[k - 1][i - 1] < low) { low = best[k - 1][i - 1]; at = i - 1; }
            if (low < never) { best[k][i] = low + cost(k, i); from[k][i] = at; }
        }
    }
    QVector<int> starts(m);
    int at = int(std::min_element(best[m - 1].begin(), best[m - 1].end()) - best[m - 1].begin());
    // 题比行还多，对不上，照报的写
    if (best[m - 1][at] >= never) { for (int k = 0; k < m; ++k) starts[k] = std::clamp(hints[k].first, 0, n - 1); }
    else for (int k = m - 1; k >= 0; --k) { starts[k] = at; at = from[k][at]; }
    QVector<std::pair<int, int>> out;
    for (int k = 0; k < m; ++k) {
        const int last = std::clamp(hints[k].second, starts[k], n - 1);
        out.append({starts[k], k + 1 < m ? std::max(starts[k], std::min(last, starts[k + 1] - 1)) : last});
    }
    return out;
}

/// 去掉值为 null 的字段，避免落进题库
static void stripNulls(QJsonObject &obj);
static QJsonArray stripNullsArray(const QJsonArray &arr) {
    QJsonArray out;
    for (const QJsonValue &v : arr) {
        if (v.isObject()) { auto o = v.toObject(); stripNulls(o); out.append(o); }
        else if (v.isArray()) out.append(stripNullsArray(v.toArray()));
        else if (!v.isNull()) out.append(v);
    }
    return out;
}
static void stripNulls(QJsonObject &obj) {
    for (auto it = obj.begin(); it != obj.end();) {
        if (it.value().isNull()) { it = obj.erase(it); continue; }
        if (it.value().isObject()) { auto o = it.value().toObject(); stripNulls(o); it.value() = o; }
        else if (it.value().isArray()) it.value() = stripNullsArray(it.value().toArray());
        ++it;
    }
}

/// 在题目里按 path 放一张图
static void place(QJsonObject &body, const QJsonArray &path, const QJsonObject &figure) {
    if (path[0] == "figures") { auto list = body["figures"].toArray(); list.append(figure); body["figures"] = list; return; }
    const QString key = path[0].toString();
    auto list = body[key].toArray();
    const int i = path[1].toInt();
    if (i >= list.size()) return;
    auto item = list[i].toObject();
    if (key == "options") item["figure"] = figure["asset"]; else { auto inner = item["figures"].toArray(); inner.append(figure); item["figures"] = inner; }
    list[i] = item;
    body[key] = list;
}

/// 模型自己估的框常偏一截：从框里的墨迹出发，连着的都算上，正文的行不算。画得很淡的虚线图本机没认出来，就靠这个
static QRectF snap(const QImage &image, const Panel &p, const QRectF &rough, bool isAgain = false) {
    const double em = p.layout.text, cell = em * 0.3;
    // 只在附近找，免得连到别处
    const auto around = rough.adjusted(-rough.width() * 0.5 - em, -rough.height() - em * 2, rough.width() * 0.5 + em, rough.height() + em * 2).intersected(QRectF(image.rect()));
    const int columns = int(around.width() / cell), lines = int(around.height() / cell);
    if (columns < 4 || lines < 4) return rough;
    const auto gray = image.convertToFormat(QImage::Format_Grayscale8);
    QVector<char> ink(columns * lines);
    for (int j = 0; j < lines; ++j) for (int i = 0; i < columns; ++i) {
        const QRectF c(around.x() + i * cell, around.y() + j * cell, cell, cell);
        // 行的右端可能伸到图上，只去掉图左边的正文
        if (std::any_of(p.rows.begin(), p.rows.end(), [&](const Layout::Row &r) { return r.rect.left() < rough.left() - em && r.rect.contains(c.center()) && c.center().x() < rough.left() - em * 0.5; })) continue;
        int dark = 0;
        for (int y = int(c.top()); y < int(c.bottom()); ++y) { const auto *line = gray.constScanLine(y); for (int x = int(c.left()); x < int(c.right()); ++x) dark += line[x] < 205; }
        ink[j * columns + i] = dark >= 3;
    }
    // 隔两格以内算连着，虚线也连得上。留和原来的框重叠的里面最大的一团
    QRectF best, beside;
    QVector<char> seen(ink.size());
    for (int s = 0; s < ink.size(); ++s) {
        if (!ink[s] || seen[s]) continue;
        QVector<int> queue{s};
        seen[s] = 1;
        int a = columns, b = lines, c = 0, d = 0;
        for (qsizetype q = 0; q < queue.size(); ++q) {
            const int i = queue[q] % columns, j = queue[q] / columns;
            a = std::min(a, i), b = std::min(b, j), c = std::max(c, i), d = std::max(d, j);
            for (int y = std::max(0, j - 2); y <= std::min(lines - 1, j + 2); ++y) for (int x = std::max(0, i - 2); x <= std::min(columns - 1, i + 2); ++x) if (ink[y * columns + x] && !seen[y * columns + x]) { seen[y * columns + x] = 1; queue.append(y * columns + x); }
        }
        const QRectF r(around.x() + a * cell, around.y() + b * cell, (c - a + 1) * cell, (d - b + 1) * cell);
        // 大小差太多的是正文，或者连错了
        const bool isLikely = r.width() > rough.width() * 0.4 && r.height() > rough.height() * 0.4 && r.width() < rough.width() * 1.7 && r.height() < rough.height() * 1.9;
        if (isLikely && r.intersects(rough) && r.width() * r.height() > best.width() * best.height()) best = r;
        if (isLikely && !r.intersects(rough) && r.width() * r.height() > beside.width() * beside.height()) beside = r;
    }
    if (!best.isNull()) return best;
    // 框里几乎是空的：估偏了整整一截，改以旁边最像的一团为准，再找一次（刚才可能只看见一部分）
    if (isAgain || beside.isNull()) return rough;
    int filled = 0;
    for (int j = 0; j < lines; ++j) for (int i = 0; i < columns; ++i) filled += ink[j * columns + i] && rough.contains(around.x() + (i + 0.5) * cell, around.y() + (j + 0.5) * cell);
    return filled * cell * cell < rough.width() * rough.height() * 0.03 ? snap(image, p, beside, true) : rough;
}

QJsonArray drafts(const Prepared &prepared, const QImage &page, const Reply::Sheet &given, const Keep &keep) {
    auto sheet = given;
    // 同一块图，选项说了是自己的，题目又说一遍：只算选项的
    for (auto &q : sheet.questions) {
        QSet<int> mine;
        for (const auto &f : std::as_const(q.figures)) if (f.path[0] == "options" && f.mark > 0) mine.insert(f.mark);
        q.figures.removeIf([&](const Reply::Figure &f) { return f.path[0] == "figures" && mine.contains(f.mark); });
    }
    struct Spot { int panel = -1; QRectF box; };
    const auto &questions = sheet.questions;
    const double w = prepared.size.width(), h = prepared.size.height();
    // 一版一版地把行分给题目
    QVector<QVector<std::pair<int, std::pair<int, int>>>> taken(questions.size());
    for (int n = 0; n < prepared.panels.size(); ++n) {
        const auto &p = prepared.panels[n];
        const int from = p.firstRow, to = p.firstRow + int(p.rows.size()) - 1;
        QVector<int> here;
        QVector<std::pair<int, int>> hints;
        for (int i = 0; i < questions.size(); ++i) {
            const auto &q = questions[i];
            if (q.first < 1 || q.first > to || q.last < from) continue;
            here.append(i);
            hints.append({std::max(q.first, from) - from, std::min(q.last, to) - from});
        }
        const auto ranges = settle(p, hints);
        for (qsizetype k = 0; k < ranges.size(); ++k) taken[here[k]].append({n, ranges[k]});
    }
    // 抄下来的字比框住的几行装得下的多，就是少报了行：把旁边没人要的行补进来，先往下再往上
    QSet<std::pair<int, int>> claimed;
    for (const auto &t : taken) for (const auto &[n, r] : t) for (int i = r.first; i <= r.second; ++i) claimed.insert({n, i});
    for (int i = 0; i < questions.size(); ++i) {
        if (taken[i].isEmpty()) continue;
        auto &head = taken[i].first(), &tail = taken[i].last();
        const auto &layout = prepared.panels[tail.first].layout;
        const double want = needed(questions[i], std::max(10.0, (layout.right - layout.left) / (layout.text * 1.1)));
        int have = 0;
        for (const auto &[n, r] : taken[i]) have += r.second - r.first + 1;
        auto isFree = [&](int n, int at, int beside) {
            const auto &rows = prepared.panels[n].rows;
            if (at < 0 || at >= rows.size() || claimed.contains({n, at}) || rows[at].column != rows[beside].column) return false;
            const auto &a = rows[std::min(at, beside)].rect, &b = rows[std::max(at, beside)].rect;
            return b.top() - a.bottom() < prepared.panels[n].layout.text * 1.6;
        };
        while (want >= have + 0.9) {
            if (isFree(tail.first, tail.second.second + 1, tail.second.second)) claimed.insert({tail.first, ++tail.second.second});
            else if (isFree(head.first, head.second.first - 1, head.second.first)) claimed.insert({head.first, --head.second.first});
            else break;
            ++have;
        }
    }
    // 几个选项说的是同一块时，按从左到右、从上到下平分
    QMap<int, QVector<std::pair<int, int>>> shared;
    for (int i = 0; i < questions.size(); ++i) for (int k = 0; k < questions[i].figures.size(); ++k) if (questions[i].figures[k].mark > 0) shared[questions[i].figures[k].mark].append({i, k});
    auto locate = [&](int i, int k) -> Spot {
        const auto &f = questions[i].figures[k];
        for (int n = 0; n < prepared.panels.size(); ++n) {
            const auto &p = prepared.panels[n];
            const int at = f.mark - p.firstMark;
            if (f.mark < 1 || at < 0 || at >= p.marks.size()) continue;
            auto box = p.marks[at];
            const auto &users = shared[f.mark];
            if (users.size() > 1) {
                const int order = int(users.indexOf(std::pair(i, k))), count = int(users.size());
                // 横排一行，或者两行两列
                const int columns = box.width() > box.height() * 1.6 ? count : 2, lines = (count + columns - 1) / columns;
                box = QRectF(box.x() + box.width() * (order % columns) / columns, box.y() + box.height() * (order / columns) / lines, box.width() / columns, box.height() / lines);
            }
            return {n, box};
        }
        const int n = std::max(0, f.image - 1);
        if (f.box.isEmpty() || n >= prepared.slices.size()) return {};
        const auto &slice = prepared.slices[n];
        return {slice.panel, snap(page.copy(prepared.panels[slice.panel].place), prepared.panels[slice.panel], scaled(f.box, slice.place.width() / 1000.0, slice.place.height() / 1000.0).translated(slice.place.topLeft()))};
    };
    auto ratio = [&](int panel, const QRectF &r) { return scaled(r.translated(prepared.panels[panel].place.topLeft()), 1 / w, 1 / h).intersected(QRectF(0, 0, 1, 1)); };
    auto json = [](const QRectF &r) { auto f = [](double v) { return std::round(v * 10000) / 10000; }; return QJsonArray{f(r.left()), f(r.top()), f(r.right()), f(r.bottom())}; };
    QJsonArray out;
    for (int i = 0; i < questions.size(); ++i) {
        const auto &q = questions[i];
        auto body = q.body;
        QJsonArray figures;
        QMap<int, QVector<QRectF>> boxes;
        QStringList notes = q.notes;
        for (int k = 0; k < q.figures.size(); ++k) {
            const auto spot = locate(i, k);
            if (spot.panel < 0) { notes.append("有一张图没找到位置，请自己框"); continue; }
            const auto &p = prepared.panels[spot.panel];
            const double em = p.layout.text;
            const auto at = ratio(spot.panel, spot.box.adjusted(-em * 0.4, -em * 0.4, em * 0.4, em * 0.4));
            const auto key = keep(crop(page, at));
            if (key.isEmpty()) continue;
            boxes[spot.panel].append(spot.box);
            const double content = std::max(1.0, p.layout.right - p.layout.left);
            const auto &side = q.figures[k].side;
            const bool isBeside = side == "right" || side == "left" || side.isEmpty() && spot.box.left() > p.layout.left + content / 2;
            auto round = [](double v) { return std::round(v * 100) / 100; };
            QJsonObject figure{{"asset", key}, {"width", round(std::clamp(spot.box.width() / content, 0.12, 1.0))}, {"aspect", round(spot.box.height() / std::max(1.0, spot.box.width()))}, {"caption", q.figures[k].caption}, {"wrap", isBeside ? side == "left" ? "left" : "right" : "none"}};
            if (isBeside || side == "above") figure["at"] = 0;
            place(body, q.figures[k].path, figure);
            // 没位置的图已经跳过，次序要照实际放进去的写
            auto path = q.figures[k].path;
            if (path[0] == "figures") path[1] = body["figures"].toArray().size() - 1;
            else if (path[0] == "parts") path[3] = body["parts"].toArray()[path[1].toInt()].toObject()["figures"].toArray().size() - 1;
            figures.append(QJsonObject{{"path", path}, {"rect", json(at)}});
        }
        QJsonArray regions;
        for (const auto &[n, range] : taken[i]) {
            const auto &p = prepared.panels[n];
            for (const auto &r : Layout::regions(p.layout, p.rows, range.first + 1, range.second + 1, boxes.value(n))) regions.append(QJsonObject{{"rect", json(ratio(n, r))}});
        }
        if (!q.unsure.isEmpty()) notes.prepend(q.unsure);
        QJsonObject layout{{"regions", regions}, {"figures", figures}};
        if (!notes.isEmpty()) layout["unsure"] = notes.join("；");
        if (q.goesOn) layout["goesOn"] = true;
        if (!q.section.isEmpty()) layout["section"] = q.section;
        stripNulls(body);
        out.append(QJsonObject{{"question", QJsonObject{{"type_id", q.type}, {"body", body}, {"source_number", q.number}}}, {"layout", layout}});
    }
    return out;
}
}
