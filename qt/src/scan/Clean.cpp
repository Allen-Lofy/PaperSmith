#include "Clean.h"
#include <QPainter>
#include <algorithm>
#include <numeric>

namespace Clean {
QVector<QRect> panels(const QImage &page) {
    const QRect whole = page.rect();
    if (page.width() < page.height() * 1.15) return {whole};
    // 缩小了看：中间一带哪一列最空
    const auto small = page.scaledToWidth(800, Qt::SmoothTransformation).convertToFormat(QImage::Format_Grayscale8);
    const int w = small.width(), h = small.height();
    QVector<int> ink(w);
    for (int y = h / 20; y < h - h / 20; ++y) for (int x = w * 2 / 5; x < w * 3 / 5; ++x) ink[x] += small.constScanLine(y)[x] < 150;
    // 连着最宽的一段空白。手写的字可能伸过来一点，每列允许有几个点
    int best = 0, middle = w / 2, from = -1;
    for (int x = w * 2 / 5; x <= w * 3 / 5; ++x) {
        const bool isBlank = x < w * 3 / 5 && ink[x] <= h / 60;
        if (isBlank && from < 0) from = x;
        if (!isBlank && from >= 0) { if (x - from > best) { best = x - from; middle = (x + from) / 2; } from = -1; }
    }
    if (best < w / 80) return {whole};
    // 只有一边有字时不分两版
    int left = 0, right = 0;
    for (int y = h / 20; y < h - h / 20; ++y) {
        const auto *line = small.constScanLine(y);
        for (int x = w / 20; x < w - w / 20; ++x) if (line[x] < 150) ++(x < middle ? left : right);
    }
    const int minInk = std::max(50, w * h / 4000);
    if (left < minInk || right < minInk) return {whole};
    const int cut = int(qint64(middle) * page.width() / w);
    return {{0, 0, cut, page.height()}, {cut, 0, page.width() - cut, page.height()}};
}

void dropInk(QImage &panel) {
    panel.convertTo(QImage::Format_RGB32);
    const int w = panel.width(), h = panel.height();
    QVector<uchar> hit(qsizetype(w) * h);
    // 又要颜色分明，又要够鲜：黑字边上压缩出来的一点颜色不算
    auto isInk = [](int r, int g, int b) { const int high = std::max({r, g, b}), gap = high - std::min({r, g, b}); return gap > 45 && gap * 4 > high; };
    for (int y = 0; y < h; ++y) {
        const auto *line = reinterpret_cast<const QRgb *>(panel.constScanLine(y));
        for (int x = 0; x < w; ++x) {
            const auto c = line[x];
            if (!isInk(qRed(c), qGreen(c), qBlue(c))) continue;
            // Windows 屏幕上的黑字边上带红蓝两色，不是笔迹。它是拿三倍宽的灰度字做的，挨着的红、绿、蓝变得缓；
            // 笔迹的颜色在一个像素里就跳得很大。颜色浅、跳得不大的，看横着平均五格以后还有没有颜色
            auto at = [&](int i) { return line[std::clamp(x + i, 0, w - 1)]; };
            const int run[] = {qBlue(at(-1)), qRed(c), qGreen(c), qBlue(c), qRed(at(1))};
            bool isSharp = false;
            for (int i = 0; i < 4; ++i) isSharp |= std::abs(run[i] - run[i + 1]) > 95;
            if (!isSharp) {
                int r = 0, g = 0, b = 0;
                for (int i = -2; i <= 2; ++i) { r += qRed(at(i)); g += qGreen(at(i)); b += qBlue(at(i)); }
                isSharp = isInk(r / 5, g / 5, b / 5);
            }
            hit[qsizetype(y) * w + x] = isSharp;
        }
    }
    for (int y = 0; y < h; ++y) {
        auto *line = reinterpret_cast<QRgb *>(panel.scanLine(y));
        for (int x = 0; x < w; ++x) {
            bool isNear = false;
            for (int j = std::max(0, y - 1); j <= std::min(h - 1, y + 1) && !isNear; ++j) for (int i = std::max(0, x - 1); i <= std::min(w - 1, x + 1); ++i) if (hit[qsizetype(j) * w + i]) { isNear = true; break; }
            // 笔迹边上颜色变淡的一圈也擦掉，真正黑的字留着
            if (isNear && (hit[qsizetype(y) * w + x] || qGray(line[x]) > 90)) line[x] = qRgb(255, 255, 255);
        }
    }
}

QRectF nameBar(const Layout::Page &panel) {
    const double em = panel.text, limit = panel.height * 0.25;
    // 纸有点歪时，一条线会斜着占几个像素高，分行的时候当成了字
    QVector<QRectF> rules;
    for (const auto &r : panel.rules) if (r.center().y() < limit && r.width() >= em * 1.2 && r.width() < em * 30) rules.append(r);
    for (const auto &r : panel.lines) {
        if (r.center().y() >= limit || r.width() < em * 1.2 || r.height() >= em * (r.width() > em * 3 ? 0.6 : 0.3)) continue;
        // 避免与 rules 里已有的同一条横线重复计入
        const bool dup = std::any_of(rules.begin(), rules.end(), [&](const QRectF &o) {
            return std::min(o.right(), r.right()) > std::max(o.left(), r.left()) && std::abs(o.center().y() - r.center().y()) < em * 0.4;
        });
        if (!dup) rules.append(r);
    }
    // 下面紧接着还有字的是分数线
    rules.removeIf([&](const QRectF &r) {
        return std::any_of(panel.lines.begin(), panel.lines.end(), [&](const QRectF &t) { return t.left() < r.right() && t.right() > r.left() && t.top() < r.center().y() + em * 0.5 && t.bottom() > r.center().y() + em * 0.6; });
    });
    std::sort(rules.begin(), rules.end(), [](auto &a, auto &b) { return a.center().y() < b.center().y(); });
    QRectF found;
    for (const auto &rule : rules) {
        const double base = rule.center().y();
        QVector<QRectF> row;
        for (const auto &r : rules) if (std::abs(r.center().y() - base) < em * 0.4) row.append(r);
        // 只有一条横线的多半是很短的填空题。盖错题目比漏盖更糟，宁可漏掉
        if (row.size() < 2) continue;
        // 横线短的，要有三条以上、长短差不多才算
        if (rule.width() < em * 3.5) {
            const auto [low, high] = std::minmax_element(row.begin(), row.end(), [](auto &a, auto &b) { return a.width() < b.width(); });
            if (row.size() < 3 || low->width() < em * 1.8 || high->width() > low->width() * 2) continue;
        }
        std::sort(row.begin(), row.end(), [](auto &a, auto &b) { return a.left() < b.left(); });
        double lines = 0, left = row.first().left(), right = row.last().right(), top = base - em * 1.2;
        bool isBar = true;
        for (qsizetype k = 0; k < row.size(); ++k) { lines += row[k].width(); if (k > 0 && row[k].left() - row[k - 1].right() > em * 16) isBar = false; }
        for (const auto &t : panel.lines) {
            if (t.bottom() < base - em * 1.1 || t.top() > base + em * 0.2) continue;
            // 靠左的一段字和横线之间空着，那是别的东西
            if (t.left() < left && left - t.right() < em * 3) left = t.left();
            if (t.left() > right && t.left() - right < em * 3) right = t.right();
            top = std::min(top, std::max(t.top(), base - em * 1.8));
        }
        // 整行大半是横线，前面只有几个字
        if (!isBar || row.first().left() - left > em * 9 || lines < (right - left) * 0.4) continue;
        // 上面最多是卷头，两三行，没有整行的正文
        int above = 0;
        for (const auto &t : panel.lines) above += t.bottom() < top && t.width() > em * 12;
        if (above > 2 || top > em * 30) continue;
        const QRectF bar(0, std::max(0.0, top - em * 0.2), panel.width, base + em * 0.5 - std::max(0.0, top - em * 0.2));
        if (found.isNull() || bar.top() - found.bottom() < em * 2) found |= bar;
    }
    return found;
}

bool isAnswerSheet(const Layout::Page &panel) {
    if (panel.width <= 0 || panel.height <= 0) return false;
    QVector<QRectF> boxes;
    double height = 0, area = 0;
    for (const auto &f : panel.figures) {
        if (f.width() > panel.width * 0.6 && f.height() > panel.height * 0.12) {
            boxes.append(f);
            height += f.height();
            area += f.width() * f.height();
        }
    }
    if (height <= panel.height * 0.5 || area <= panel.width * panel.height * 0.3) return false;
    // 框外还有大量正文行的是带大图的卷子，不是答题纸
    int outside = 0;
    for (const auto &l : panel.lines) {
        if (l.width() <= panel.text * 10) continue;
        const bool inside = std::any_of(boxes.begin(), boxes.end(), [&](const QRectF &b) { return b.contains(l.center()); });
        if (!inside) ++outside;
    }
    return outside < 6;
}

bool isScan(const QImage &page) {
    const auto small = page.scaledToWidth(400).convertToFormat(QImage::Format_Grayscale8);
    int grey = 0, all = 0;
    for (int y = 0; y < small.height(); ++y) for (int x = 0; x < small.width(); ++x) { const int v = small.constScanLine(y)[x]; if (v > 170) { ++all; grey += v < 255; } }
    return grey > all / 20;
}
}
