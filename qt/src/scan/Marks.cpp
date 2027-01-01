#include "Layout.h"

#include <QPainter>
#include <algorithm>
#include <cmath>
#include <limits>

namespace Layout {

QVector<std::pair<double, double>> columns(const Page &page)
{
    const double w = page.width, step = 4;
    const int n = int(std::ceil(w / step)) + 1;
    QVector<qsizetype> cover(n + 1);
    for (const auto &l : page.lines) {
        const int first = int(std::max(0.0, l.left() / step));
        const int last = int(std::clamp(l.right() / step, 0.0, double(n - 1)));
        if (first <= last) {
            ++cover[first];
            --cover[last + 1];
        }
    }
    const int lo = int(w * 0.3 / step), hi = int(w * 0.7 / step);
    int start = -1, bestStart = 0, bestEnd = 0;
    qsizetype count = 0;
    for (int b = 0; b <= hi; ++b) {
        count += cover[b];
        if (b < lo)
            continue;
        if (b < hi && count <= page.lines.size() / 40) {
            if (start < 0)
                start = b;
        } else if (start >= 0) {
            if (b - start > bestEnd - bestStart) {
                bestStart = start;
                bestEnd = b;
            }
            start = -1;
        }
    }
    if (bestEnd > bestStart && (bestEnd - bestStart) * step >= 2.5 * page.text) {
        const double mid = (bestStart + bestEnd) * step / 2;
        const auto left = std::count_if(page.lines.begin(), page.lines.end(), [mid](const auto &r) {
            return r.right() <= mid;
        });
        const auto right = std::count_if(page.lines.begin(), page.lines.end(), [mid](const auto &r) {
            return r.left() >= mid;
        });
        const auto size = std::max<qsizetype>(1, page.lines.size());
        if (left * 5 >= size && right * 5 >= size)
            return {{0, mid}, {mid, w}};
    }
    return {{0, w}};
}

QVector<Row> rows(const Page &page)
{
    const auto cols = columns(page);
    const double th = page.text, top = page.height * 0.065, bottom = page.height * 0.935;
    QVector<Row> out;
    for (int i = 0; i < cols.size(); ++i) {
        const auto [left, right] = cols[i];
        QVector<QRectF> segments, merged;
        for (const auto &r : page.lines)
            if (r.center().x() >= left && r.center().x() < right)
                segments.append(r);
        std::stable_sort(segments.begin(), segments.end(), [](const auto &a, const auto &b) {
            return a.top() < b.top();
        });
        for (const auto &r : segments) {
            if (!merged.isEmpty() && r.top() < merged.back().bottom() - 0.3 * th)
                merged.back() = merged.back().united(r);
            else
                merged.append(r);
        }
        for (const auto &r : merged)
            if (r.width() >= 1.5 * th && r.height() >= 0.5 * th
                && !((r.center().y() < top || r.center().y() > bottom) && r.height() <= 2 * th))
                out.append(Row{r, i});
    }
    return out;
}

void number(QImage &image, const QVector<Row> &rows, double text, double scale, int first)
{
    constexpr unsigned char digits[10][5] = {
        {0b111, 0b101, 0b101, 0b101, 0b111},
        {0b010, 0b110, 0b010, 0b010, 0b111},
        {0b111, 0b001, 0b111, 0b100, 0b111},
        {0b111, 0b001, 0b111, 0b001, 0b111},
        {0b101, 0b101, 0b111, 0b001, 0b001},
        {0b111, 0b100, 0b111, 0b001, 0b111},
        {0b111, 0b100, 0b111, 0b101, 0b111},
        {0b111, 0b001, 0b010, 0b010, 0b010},
        {0b111, 0b101, 0b111, 0b101, 0b111},
        {0b111, 0b101, 0b111, 0b001, 0b111},
    };
    if (image.isNull() || rows.isEmpty() || first < 1)
        return;
    if (image.format() != QImage::Format_RGB32 && image.format() != QImage::Format_ARGB32)
        image = image.convertToFormat(image.hasAlphaChannel() ? QImage::Format_ARGB32 : QImage::Format_RGB32);
    if (image.isNull())
        return;
    const QColor red(215, 30, 30);
    const int cell = int(std::clamp(std::round(text * scale * 0.2), 2.0, double(std::numeric_limits<int>::max() / 128)));
    QVector<double> left;
    for (const auto &r : rows) {
        if (left.size() <= r.column)
            left.insert(left.size(), r.column + 1 - left.size(), std::numeric_limits<double>::max());
        left[r.column] = std::min(left[r.column], r.rect.left());
    }
    const int places = QByteArray::number(qint64(first) + rows.size() - 1).size();
    const int width = (places * 4 + 3) * cell, height = 9 * cell;
    const int border = cell / 2 + 1;
    const auto pixel = [](double v) { return int(std::clamp(v, 0.0, double(std::numeric_limits<int>::max() / 2))); };
    QPainter painter(&image);
    for (int i = 0; i < rows.size(); ++i) {
        const auto &row = rows[i];
        const auto label = QByteArray::number(qint64(first) + i);
        const int x = std::max(0, pixel(left[row.column] * scale) - width - cell * 4);
        const int y = std::max(0, pixel(row.rect.center().y() * scale) - height / 2);
        painter.fillRect(x, y, width, height, red);
        painter.fillRect(x + border, y + border, width - 2 * border, height - 2 * border, Qt::white);
        const int x0 = x + width - (1 + int(label.size()) * 4) * cell, y0 = y + 2 * cell;
        for (int k = 0; k < label.size(); ++k) {
            const auto &digit = digits[label[k] - '0'];
            for (int dy = 0; dy < 5; ++dy)
                for (int dx = 0; dx < 3; ++dx)
                    if (digit[dy] & (0b100 >> dx))
                        painter.fillRect(x0 + (k * 4 + dx) * cell, y0 + dy * cell, cell, cell, red);
        }
    }
}

double widthOf(const QString &text)
{
    double width = 0;
    const auto asciiLetter = [](QChar c) {
        return (c >= u'a' && c <= u'z') || (c >= u'A' && c <= u'Z');
    };
    for (qsizetype i = 0; i < text.size(); ++i) {
        const auto c = text[i];
        if (c == u'\\') {
            const auto before = i;
            while (i + 1 < text.size() && asciiLetter(text[i + 1]))
                ++i;
            width += i > before ? 0.8 : 0.5;
        } else if (c != u'{' && c != u'}' && c != u'$' && c != u'^' && c != u'_') {
            if (c.isHighSurrogate() && i + 1 < text.size() && text[i + 1].isLowSurrogate())
                ++i;
            width += c.unicode() < 128 ? 0.55 : 1;
        }
    }
    return width - text.count(QStringLiteral("{{blank")) * (7 * 0.55 + 4 - 5);
}

double rowsNeeded(double stem, const QVector<double> &options, const QVector<double> &statements,
                  const QVector<double> &parts, double cap)
{
    const auto lines = [cap](double w) { return std::fmax(1.0, std::ceil(w / cap)); };
    double count = lines(stem + 2);
    if (!options.isEmpty()) {
        double widest = 0;
        for (double w : options)
            widest = std::fmax(widest, w);
        widest += 3;
        if (widest * options.size() <= cap)
            count += 1;
        else if (widest * 2 <= cap)
            count += std::ceil(options.size() / 2.0);
        else
            for (double w : options)
                count += lines(w + 3);
    }
    double statementLines = 0, partLines = 0;
    for (double w : statements)
        statementLines += lines(w + 2);
    for (double w : parts)
        partLines += lines(w + 4);
    return count + statementLines + partLines;
}

QVector<Range> assign(const Page &page, const QVector<Row> &rows, const QVector<double> &needed,
                      const QVector<Range> &hinted)
{
    const int n = rows.size(), m = needed.size();
    QVector<Range> out(m);
    if (!m || n < m)
        return out;
    const double th = page.text;
    QVector<double> right, pitches;
    for (int i = 0; i < n; ++i) {
        const auto &r = rows[i];
        if (right.size() <= r.column)
            right.resize(r.column + 1);
        right[r.column] = std::max(right[r.column], r.rect.right());
        if (i > 0 && rows[i - 1].column == r.column)
            pitches.append(r.rect.center().y() - rows[i - 1].rect.center().y());
    }
    std::sort(pitches.begin(), pitches.end());
    const double base = std::max(th, pitches.value(pitches.size() / 4, th * 1.6));
    QVector<double> start(n, 1);
    for (int i = 1; i < n; ++i) {
        const auto &prev = rows[i - 1], &r = rows[i];
        if (prev.column != r.column)
            continue;
        const double ratio = (r.rect.center().y() - prev.rect.center().y()) / base;
        start[i] = std::clamp((ratio - 1.25) * 8, -2.0, 2.0);
        if (ratio < 1.4 && prev.rect.right() >= right[r.column] - 1.5 * th)
            start[i] -= 1;
    }

    const auto lengthCost = [&](int q, int len) { return 0.7 * std::abs(len - needed[q]); };
    const auto hintCost = [&](int q, int line, bool end) {
        const auto h = hinted.value(q);
        return h ? 0.25 * std::min(4.0, std::abs(line + 1.0 - (end ? h->second : h->first))) : 0;
    };
    const double skip = 0.3, inf = std::numeric_limits<double>::max() / 4;
    QVector<QVector<int>> from(m, QVector<int>(n));
    QVector<double> prev(n), current(n, inf);
    // prev[s] 是前面各题排好、当前题从第 s 行开始的代价。
    for (int s = 0; s < n; ++s)
        prev[s] = skip * s - start[s] + hintCost(0, s, false);
    for (int q = 1; q < m; ++q) {
        for (int s = q; s < n; ++s) {
            double best = inf;
            int at = 0;
            for (int t = q - 1; t < s; ++t) {
                const double cost = prev[t] + lengthCost(q - 1, s - t);
                if (cost < best) {
                    best = cost;
                    at = t;
                }
            }
            current[s] = best - start[s] + hintCost(q, s, false);
            from[q][s] = at;
        }
        prev.swap(current);
    }
    double best = inf;
    int begin = 0, end = 0;
    for (int s = m - 1; s < n; ++s) {
        for (int e = s; e < n; ++e) {
            const double cost = prev[s] + lengthCost(m - 1, e - s + 1) + skip * (n - 1 - e)
                                + hintCost(m - 1, e, true);
            if (cost < best) {
                best = cost;
                begin = s;
                end = e;
            }
        }
    }
    for (int q = m - 1; q >= 0; --q) {
        out[q] = std::pair{begin + 1, end + 1};
        if (q > 0) {
            end = begin - 1;
            begin = from[q][begin];
        }
    }
    return out;
}

QVector<QRectF> zones(const Page &page, const QVector<Row> &rows, int from, int to, int next)
{
    if (from < 1 || to < from || to > rows.size())
        return {};
    const auto cols = columns(page);
    QVector<std::pair<int, QRectF>> byColumn;
    for (int i = from - 1; i < to; ++i) {
        const auto &r = rows[i];
        const auto it = std::find_if(byColumn.begin(), byColumn.end(), [&](const auto &z) {
            return z.first == r.column;
        });
        if (it != byColumn.end()) {
            it->second.setBottom(std::max(it->second.bottom(), r.rect.bottom()));
        } else {
            const auto [left, right] = cols.value(r.column, {0, page.width});
            byColumn.append({r.column, QRectF(QPointF(left, r.rect.top() - 0.5 * page.text),
                                               QPointF(right, r.rect.bottom()))});
        }
    }
    QVector<QRectF> out;
    for (auto &[c, z] : byColumn) {
        double below = std::numeric_limits<double>::max();
        for (int i = next > 0 ? next - 1 : 0; i < rows.size(); ++i)
            if (rows[i].column == c && rows[i].rect.top() > z.bottom())
                below = std::min(below, rows[i].rect.top());
        z.setBottom(below < std::numeric_limits<double>::max() ? below - 0.2 * page.text : page.height * 0.935);
        out.append(z);
    }
    return out;
}

QVector<QRectF> regions(const Page &page, const QVector<Row> &rows, int from, int to,
                        const QVector<QRectF> &figures)
{
    if (from < 1 || to < from || to > rows.size())
        return {};
    const double th = page.text;
    QVector<std::pair<int, QRectF>> byColumn;
    for (int i = from - 1; i < to; ++i) {
        const auto &r = rows[i];
        const auto it = std::find_if(byColumn.begin(), byColumn.end(), [&](const auto &z) {
            return z.first == r.column;
        });
        if (it != byColumn.end())
            it->second = it->second.united(r.rect);
        else
            byColumn.append({r.column, r.rect});
    }
    for (const auto &f : figures) {
        const auto [x, y] = std::pair{f.center().x(), f.center().y()};
        double distance = std::numeric_limits<double>::max();
        QRectF *best = nullptr;
        for (auto &[c, r] : byColumn) {
            if (x < r.left() - th || x > r.right() + th)
                continue;
            const double d = std::max({0.0, r.top() - y, y - r.bottom()});
            if (d < distance) {
                distance = d;
                best = &r;
            }
        }
        if (best)
            *best = best->united(f);
    }
    QVector<QRectF> out;
    for (const auto &[c, r] : byColumn) {
        double above = 0, below = page.height;
        for (const auto &row : rows) {
            if (row.column != c)
                continue;
            if (row.rect.bottom() <= r.top())
                above = std::max(above, row.rect.bottom());
            if (row.rect.top() >= r.bottom())
                below = std::min(below, row.rect.top());
        }
        const double x0 = std::max(0.0, r.left() - th * 0.4);
        const double y0 = std::max(0.0, std::min(r.top() - 1, std::max(r.top() - th * 0.9, (r.top() + above) / 2)));
        const double x1 = std::min(page.width, r.right() + th * 0.4);
        const double y1 = std::min(page.height, std::max(r.bottom() + 1, std::min(r.bottom() + th * 0.9, (r.bottom() + below) / 2)));
        out.append(QRectF(QPointF(x0, y0), QPointF(x1, y1)));
    }
    return out;
}
} // namespace Layout
