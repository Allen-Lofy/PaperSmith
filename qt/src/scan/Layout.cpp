#include "Layout.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <numeric>
#include <numbers>
#include <queue>

namespace Layout {
namespace {
QRectF box(double x0, double y0, double x1, double y1)
{
    return {QPointF(x0, y0), QPointF(x1, y1)};
}

QRectF bounds(const QRectF &a, const QRectF &b)
{
    return box(std::min(a.left(), b.left()), std::min(a.top(), b.top()),
               std::max(a.right(), b.right()), std::max(a.bottom(), b.bottom()));
}

QRectF grow(const QRectF &r, double d)
{
    return r.adjusted(-d, -d, d, d);
}

bool touches(const QRectF &a, const QRectF &b)
{
    return a.left() <= b.right() && b.left() <= a.right()
        && a.top() <= b.bottom() && b.top() <= a.bottom();
}

bool inside(const QRectF &r, QPointF p)
{
    return r.left() <= p.x() && p.x() <= r.right()
        && r.top() <= p.y() && p.y() <= r.bottom();
}

double area(const QRectF &r)
{
    return std::max(0.0, r.width()) * std::max(0.0, r.height());
}

double overlap(const QRectF &a, const QRectF &b)
{
    return std::max(0.0, std::min(a.right(), b.right()) - std::max(a.left(), b.left()))
        * std::max(0.0, std::min(a.bottom(), b.bottom()) - std::max(a.top(), b.top()));
}

double iou(const QRectF &a, const QRectF &b)
{
    const double common = overlap(a, b);
    return common > 0 ? common / (area(a) + area(b) - common) : 0;
}

struct Sets {
    QVector<int> parent;
    explicit Sets(int n = 0) : parent(n) { std::iota(parent.begin(), parent.end(), 0); }

    int root(int i)
    {
        while (parent[i] != i) {
            parent[i] = parent[parent[i]];
            i = parent[i];
        }
        return i;
    }

    void join(int a, int b)
    {
        a = root(a);
        b = root(b);
        parent[std::max(a, b)] = std::min(a, b);
    }
};

class Boxes {
    struct Node {
        QRectF rect;
        int parent, left = -1, right = -1, item = -1;
        bool live = true;
    };
    QVector<Node> nodes;
    QVector<int> leaves;

    int build(const QVector<QRectF> &rects, int *first, int *last, int parent)
    {
        const int id = nodes.size();
        QRectF rect = rects[*first];
        for (auto p = first + 1; p != last; ++p)
            rect = bounds(rect, rects[*p]);
        nodes.append(Node{rect, parent});
        if (last - first == 1) {
            nodes[id].item = *first;
            leaves[*first] = id;
        } else {
            const bool horizontal = rect.width() >= rect.height();
            auto mid = first + (last - first) / 2;
            std::nth_element(first, mid, last, [&](int a, int b) {
                return horizontal ? rects[a].center().x() < rects[b].center().x()
                                  : rects[a].center().y() < rects[b].center().y();
            });
            const int left = build(rects, first, mid, id);
            const int right = build(rects, mid, last, id);
            nodes[id].left = left;
            nodes[id].right = right;
        }
        return id;
    }

    template<class Visit>
    bool visit(int i, const QRectF &query, const Visit &f) const
    {
        const auto &n = nodes[i];
        if (!n.live || !touches(n.rect, query))
            return false;
        if (n.item >= 0)
            return f(n.item);
        return visit(n.left, query, f) || visit(n.right, query, f);
    }

public:
    explicit Boxes(const QVector<QRectF> &rects) : leaves(rects.size())
    {
        if (rects.isEmpty())
            return;
        QVector<int> ids(rects.size());
        std::iota(ids.begin(), ids.end(), 0);
        nodes.reserve(2 * rects.size() - 1);
        build(rects, ids.data(), ids.data() + ids.size(), -1);
    }

    template<class Visit>
    bool visit(const QRectF &query, const Visit &f) const
    {
        return !nodes.isEmpty() && visit(0, query, f);
    }

    void update(int item, const QRectF &rect, bool live)
    {
        const int leaf = leaves[item];
        nodes[leaf].rect = rect;
        nodes[leaf].live = live;
        for (int i = nodes[leaf].parent; i >= 0; i = nodes[i].parent) {
            auto &n = nodes[i];
            const auto &a = nodes[n.left];
            const auto &b = nodes[n.right];
            n.live = a.live || b.live;
            n.rect = a.live && b.live ? bounds(a.rect, b.rect) : a.live ? a.rect : b.rect;
        }
    }
};

QImage gray(const QImage &image)
{
    if (image.format() == QImage::Format_Grayscale8)
        return image;
    const QImage rgb = image.format() == QImage::Format_RGB32 || image.format() == QImage::Format_ARGB32
        ? image : image.convertToFormat(QImage::Format_ARGB32);
    QImage out(image.size(), QImage::Format_Grayscale8);
    if (rgb.isNull() || out.isNull())
        return {};
    for (int y = 0; y < out.height(); ++y) {
        const auto *src = reinterpret_cast<const QRgb *>(rgb.constScanLine(y));
        auto *dst = out.scanLine(y);
        for (int x = 0; x < out.width(); ++x)
            dst[x] = (2126 * qRed(src[x]) + 7152 * qGreen(src[x]) + 722 * qBlue(src[x])) / 10000;
    }
    return out;
}

int otsu(const QImage &image)
{
    std::array<qint64, 256> hist{};
    for (int y = 0; y < image.height(); ++y) {
        const auto *p = image.constScanLine(y);
        for (int x = 0; x < image.width(); ++x)
            ++hist[p[x]];
    }
    const qint64 total = qint64(image.width()) * image.height();
    double sum = 0;
    for (int t = 0; t < 256; ++t)
        sum += double(t) * hist[t];
    qint64 w0 = 0;
    double sum0 = 0, best = 0;
    int threshold = 128;
    for (int t = 0; t < 256; ++t) {
        w0 += hist[t];
        if (!w0)
            continue;
        const auto w1 = total - w0;
        if (!w1)
            break;
        sum0 += double(t) * hist[t];
        const double delta = sum0 / w0 - (sum - sum0) / w1;
        const double between = double(w0) * w1 * (delta * delta);
        if (between > best) {
            best = between;
            threshold = t;
        }
    }
    return std::clamp(threshold, 90, 190);
}

struct Run {
    int x0, x1, y;
};

struct Component {
    QRectF rect;
    qint64 pixels = 0;
};

// 相邻扫描行的墨迹段按 8 邻接合并，根保留最先出现的段。
QVector<Component> components(const QImage &image, int threshold, QVector<Run> &runs, Sets &sets)
{
    int previous = 0, end = 0;
    for (int y = 0; y < image.height(); ++y) {
        const auto *row = image.constScanLine(y);
        int near = previous;
        for (int x = 0; x < image.width();) {
            if (row[x] >= threshold) {
                ++x;
                continue;
            }
            const int left = x++;
            while (x < image.width() && row[x] < threshold)
                ++x;
            const int i = runs.size();
            runs.append(Run{left, x, y});
            sets.parent.append(i);
            while (near < end && runs[near].x1 < left)
                ++near;
            for (int j = near; j < end && runs[j].x0 <= x; ++j)
                sets.join(i, j);
        }
        previous = end;
        end = runs.size();
    }

    QVector<Component> out(runs.size());
    for (int i = 0; i < runs.size(); ++i) {
        const auto [left, right, y] = runs[i];
        auto &c = out[sets.root(i)];
        const QRectF r(left, y, right - left, 1);
        c.rect = c.pixels ? bounds(c.rect, r) : r;
        c.pixels += right - left;
    }
    return out;
}

QVector<QRectF> mergeCores(QVector<QRectF> cores, double padding)
{
    Boxes index(cores);
    QVector<bool> pending(cores.size(), true), live(cores.size(), true);
    std::priority_queue<int, std::vector<int>, std::greater<int>> queue;
    for (int i = 0; i < cores.size(); ++i)
        queue.push(i);
    while (!queue.empty()) {
        const int i = queue.top();
        queue.pop();
        pending[i] = false;
        if (!live[i])
            continue;
        int next = cores.size();
        index.visit(grow(cores[i], padding), [&](int j) {
            if (j > i)
                next = std::min(next, j);
            return false;
        });
        if (next == cores.size())
            continue;

        cores[i] = bounds(cores[i], cores[next]);
        live[next] = false;
        index.update(next, {}, false);
        index.update(i, cores[i], true);
        // 外框变大后，只需重查它和新碰到的、更早出现的块。
        index.visit(grow(cores[i], padding), [&](int j) {
            if (j <= i && !pending[j]) {
                pending[j] = true;
                queue.push(j);
            }
            return false;
        });
    }
    QVector<QRectF> merged;
    for (int i = 0; i < cores.size(); ++i)
        if (live[i])
            merged.append(cores[i]);
    return merged;
}

QVector<QRectF> rules(const QVector<Component> &comps, const QVector<Run> &runs, Sets &connected, double th, qint64 pixelCount)
{
    const double maxHeight = th * 0.25, gap = th * 0.5, rise = th * 0.3;
    const double maxSlope = std::tan(2.0 * std::numbers::pi / 180.0);
    struct Ends {
        int leftTop = std::numeric_limits<int>::max(), leftBottom = -1;
        int rightTop = std::numeric_limits<int>::max(), rightBottom = -1;
        QVector<std::pair<int, int>> spans;
        double left() const { return (double(leftTop) + leftBottom) / 2; }
        double right() const { return (double(rightTop) + rightBottom) / 2; }
    };
    QVector<int> ids(comps.size(), -1);
    QVector<Ends> ends;
    QVector<QRectF> candidates;
    for (int i = 0; i < comps.size(); ++i) {
        const auto &c = comps[i];
        if (!c.pixels || c.pixels == pixelCount
            || c.rect.height() > maxHeight + (c.rect.width() - 1) * maxSlope + 1)
            continue;
        ids[i] = candidates.size();
        candidates.append(c.rect);
        ends.append(Ends{});
        if (c.rect.height() > maxHeight)
            ends.back().spans = QVector<std::pair<int, int>>(int(c.rect.height()), {std::numeric_limits<int>::max(), -1});
    }
    for (int i = 0; i < runs.size(); ++i) {
        const int id = ids[connected.root(i)];
        if (id < 0)
            continue;
        auto &e = ends[id];
        const auto &r = runs[i];
        if (r.x0 == candidates[id].left()) {
            e.leftTop = std::min(e.leftTop, r.y);
            e.leftBottom = std::max(e.leftBottom, r.y);
        }
        if (r.x1 == candidates[id].right()) {
            e.rightTop = std::min(e.rightTop, r.y);
            e.rightBottom = std::max(e.rightBottom, r.y);
        }
        if (!e.spans.isEmpty()) {
            auto &[left, right] = e.spans[r.y - int(candidates[id].top())];
            left = std::min(left, r.x0);
            right = std::max(right, r.x1 - 1);
        }
    }
    const auto fitsSlope = [&](const Ends &e, bool mirrored) {
        double low = 0, high = maxSlope;
        for (int a = 0; a < e.spans.size(); ++a) {
            const auto [leftA, rightA] = e.spans[a];
            for (int b = 0; b < e.spans.size(); ++b) {
                const auto [leftB, rightB] = e.spans[b];
                // 每行的两端限制去斜后的高度，也就限制了可用斜率。
                const double dx = mirrored ? leftB - rightA : leftA - rightB;
                const double dy = a - b - maxHeight;
                if (dx > 0)
                    low = std::max(low, dy / dx);
                else if (dx < 0)
                    high = std::min(high, dy / dx);
                else if (dy > 0)
                    return false;
                if (high < low || high <= 0)
                    return false;
            }
        }
        return true;
    };

    QVector<QRectF> rects;
    QVector<Ends> thin;
    for (int i = 0; i < candidates.size(); ++i) {
        const auto &r = candidates[i];
        const auto &e = ends[i];
        // 对斜线比较去斜后像素中心的跨度，计入栅格取整。
        if (r.height() <= maxHeight || fitsSlope(e, false) || fitsSlope(e, true)) {
            rects.append(r);
            thin.append(e);
        }
    }

    // 笔画压在横线上时会连成高块：把高块里连续的水平长段按薄条带捞出来
    QVector<Run> longRuns;
    for (int i = 0; i < runs.size(); ++i) {
        const auto &r = runs[i];
        const int root = connected.root(i);
        if (ids[root] < 0 && comps[root].pixels != pixelCount && r.x1 - r.x0 >= th * 2.5)
            longRuns.append(r);
    }
    if (!longRuns.isEmpty()) {
        Sets bands(longRuns.size());
        int prev = 0, end = 0;
        for (int i = 0; i < longRuns.size(); ++i) {
            if (i > 0 && longRuns[i].y != longRuns[i - 1].y) {
                prev = longRuns[i].y == longRuns[i - 1].y + 1 ? end : i;
                end = i;
            }
            for (int j = prev; j < end; ++j)
                if (longRuns[j].x1 >= longRuns[i].x0 && longRuns[j].x0 <= longRuns[i].x1)
                    bands.join(i, j);
        }
        QVector<QRectF> bandBox(longRuns.size());
        for (int i = 0; i < longRuns.size(); ++i) {
            const auto &r = longRuns[i];
            auto &b = bandBox[bands.root(i)];
            const QRectF one(r.x0, r.y, r.x1 - r.x0, 1);
            b = b.isNull() ? one : bounds(b, one);
        }
        for (const auto &b : bandBox) {
            if (b.isNull() || b.height() > maxHeight)
                continue;
            Ends e;
            e.leftTop = e.rightTop = int(b.top());
            e.leftBottom = e.rightBottom = int(b.bottom()) - 1;
            rects.append(b);
            thin.append(e);
        }
    }

    Sets groups(rects.size());
    const Boxes index(rects);
    for (int i = 0; i < rects.size(); ++i) {
        const auto &r = rects[i];
        const double y = thin[i].right();
        index.visit(box(r.right(), y - rise, r.right() + gap, y + rise + 1), [&](int j) {
            if (rects[j].left() >= r.right() && std::abs(y - thin[j].left()) <= rise)
                groups.join(i, j);
            return false;
        });
    }
    QVector<QRectF> extent(rects.size());
    for (int i = 0; i < rects.size(); ++i) {
        auto &r = extent[groups.root(i)];
        r = r.isNull() ? rects[i] : bounds(r, rects[i]);
    }
    QVector<QRectF> out;
    for (const auto &r : extent)
        if (r.width() >= th * 2.5)
            out.append(r);
    return out;
}
} // namespace

bool Page::hasCaption(const QRectF &figure) const
{
    for (int i = 0; i < figures.size(); ++i) {
        const auto &f = figures[i];
        if (f.left() == figure.left() && f.top() == figure.top()
            && f.right() == figure.right() && f.bottom() == figure.bottom())
            return captioned.value(i);
    }
    return false;
}

Page analyze(const QImage &image)
{
    Page page;
    page.width = image.width();
    page.height = image.height();
    page.right = page.width;
    if (image.isNull())
        return page;

    const double scale = std::min(1.0, 1400.0 / image.width());
    const QImage original = gray(image);
    QImage small = original;
    if (scale < 1)
        small = original.scaled(int(image.width() * scale), std::max(1, int(image.height() * scale)),
                             Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    if (small.isNull())
        return page;
    const int w = small.width(), h = small.height();
    QVector<Run> runs;
    Sets connected;
    const int threshold = otsu(small);
    const auto all = components(small, threshold, runs, connected);
    QVector<QRectF> comps;
    QVector<int> heights;
    for (const auto &c : all) {
        const auto &r = c.rect;
        if (c.pixels < 4)
            continue;
        if ((r.left() <= 1 || r.top() <= 1 || r.right() >= w - 1 || r.bottom() >= h - 1)
            && (r.width() > w * 0.05 || r.height() > h * 0.05))
            continue;
        comps.append(r);
        if (r.height() >= 4 && r.height() <= w / 20.0)
            heights.append(r.height());
    }

    std::sort(heights.begin(), heights.end());
    const double th = std::max(6, heights.value(heights.size() * 3 / 4, 14));
    const auto back = [scale](const QRectF &r) {
        return box(r.left() / scale, r.top() / scale, r.right() / scale, r.bottom() / scale);
    };
    page.text = th / scale;
    page.right = w / scale;
    QVector<int> lefts, rights;
    QVector<QRectF> cores, smalls;
    for (const auto &r : comps) {
        if (r.height() >= th * 0.5 && r.height() <= th * 2.5) {
            lefts.append(r.left());
            rights.append(r.right());
        }
        const auto rw = r.width(), rh = r.height();
        if ((rw >= 3 * th && rh >= 3 * th) || rh >= 4 * th || (rw >= 6 * th && rh >= 1.5 * th))
            cores.append(r);
        else if (rh <= 2.2 * th)
            smalls.append(r);
    }
    if (lefts.size() >= 10) {
        std::sort(lefts.begin(), lefts.end());
        std::sort(rights.begin(), rights.end());
        const auto l = lefts[lefts.size() / 50], r = rights[rights.size() * 49 / 50];
        if (l < r) {
            page.left = l / scale;
            page.right = r / scale;
        } else {
            page.right = page.width;
        }
    }

    cores = mergeCores(std::move(cores), th * 0.8);
    const Boxes smallIndex(smalls);
    Sets words(smalls.size());
    for (int i = 0; i < smalls.size(); ++i) {
        const auto &a = smalls[i];
        smallIndex.visit(a.adjusted(0, 0, 2.5 * th, 0), [&](int j) {
            const auto &b = smalls[j];
            if (b.left() < a.left() || (b.left() == a.left() && j <= i))
                return false;
            const double common = std::min(a.bottom(), b.bottom()) - std::max(a.top(), b.top());
            if (common >= 0.5 * std::min(a.height(), b.height()))
                words.join(i, j);
            return false;
        });
    }

    QVector<QRectF> extent(smalls.size());
    for (int i = 0; i < smalls.size(); ++i) {
        auto &r = extent[words.root(i)];
        r = r.isNull() ? smalls[i] : bounds(r, smalls[i]);
    }
    const auto isLabel = [&](int i) { return extent[words.root(i)].width() <= 6 * th; };
    for (auto &core : cores) {
        const auto bare = core;
        for (int pass = 0; pass < 2; ++pass) {
            smallIndex.visit(grow(core, th * 1.5), [&](int i) {
                if (isLabel(i))
                    core = bounds(core, smalls[i]);
                return false;
            });
        }
        const double l = bare.left() + bare.width() * 0.3, r = bare.right() - bare.width() * 0.3;
        page.captioned.append(smallIndex.visit(core, [&](int i) {
            const auto &g = smalls[i];
            const auto x = g.center().x();
            return g.bottom() > bare.bottom() + 0.3 * th && x >= l && x <= r
                && core.left() <= g.left() && g.right() <= core.right()
                && g.bottom() <= core.bottom() && isLabel(i);
        }));
        page.figures.append(back(core));
    }

    const Boxes coreIndex(cores);
    for (const auto &r : extent) {
        if (r.width() < th || r.height() > 2.5 * th)
            continue;
        const auto center = r.center();
        if (!coreIndex.visit(QRectF(center, QSizeF(0, 0)), [](int) { return true; }))
            page.lines.append(back(r));
    }
    const qint64 pixelCount = qint64(original.width()) * original.height();
    if (scale < 1) {
        // 单像素横线缩小后可能消失，横线直接在原图上量。
        runs.clear();
        connected.parent.clear();
        const auto full = components(original, threshold, runs, connected);
        page.rules = rules(full, runs, connected, page.text, pixelCount);
    } else {
        page.rules = rules(all, runs, connected, th, pixelCount);
    }
    return page;
}

std::pair<double, double> calibrate(const Page &page, const QVector<QRectF> &model)
{
    if (model.isEmpty() || page.figures.isEmpty())
        return {1, 1};
    const auto score = [&](double sx, double sy) {
        double sum = 0;
        for (const auto &m : model) {
            const auto r = box(m.left() * sx, m.top() * sy, m.right() * sx, m.bottom() * sy);
            double single = 0;
            QRectF group;
            int count = 0;
            for (const auto &f : page.figures) {
                single = std::max(single, iou(r, f));
                if (overlap(r, f) / std::max(1.0, area(f)) >= 0.5) {
                    group = count ? bounds(group, f) : f;
                    ++count;
                }
            }
            sum += std::max(single, count >= 2 ? iou(r, group) : 0);
        }
        return sum;
    };
    const double base = score(1, 1);
    double best = base;
    std::pair<double, double> scale{1, 1};
    for (int x = 0; x <= 40; ++x) {
        for (int y = 0; y <= 40; ++y) {
            const double sx = 0.7 + x * 0.02, sy = 0.7 + y * 0.02;
            const double value = score(sx, sy);
            if (value > best) {
                best = value;
                scale = {sx, sy};
            }
        }
    }
    return best > base + 0.1 * model.size() ? scale : std::pair{1.0, 1.0};
}

// 没有可用行号时，用模型的题框贴合文字行。
QVector<std::optional<QRectF>> refineRegions(const Page &page, const QVector<std::optional<QRectF>> &regions,
                                             const QVector<QVector<QRectF>> &figures, std::pair<double, double> hint)
{
    if (page.lines.isEmpty() || std::none_of(regions.begin(), regions.end(), [](const auto &r) { return r.has_value(); }))
        return regions;
    const auto [sx, sy0] = hint;
    const double th = page.text;
    auto rects = regions;
    QVector<QVector<QRectF>> rows(rects.size());
    for (int i = 0; i < rects.size(); ++i) {
        if (!rects[i])
            continue;
        auto &r = *rects[i];
        r = box(r.left() * sx, r.top(), r.right() * sx, r.bottom());
        QVector<QRectF> segs;
        for (const auto &l : page.lines)
            if (l.right() > r.left() + th && l.left() < r.right() - th)
                segs.append(l);
        std::stable_sort(segs.begin(), segs.end(), [](const auto &a, const auto &b) { return a.top() < b.top(); });
        auto &merged = rows[i];
        for (const auto &l : segs) {
            if (!merged.isEmpty() && l.top() < merged.back().bottom() - 0.3 * th)
                merged.back() = bounds(merged.back(), l);
            else
                merged.append(l);
        }
    }
    const auto gapAt = [th](const QVector<QRectF> &lines, double y) {
        if (lines.isEmpty())
            return 0.0;
        if (y < lines.front().top() || y > lines.back().bottom())
            return 1.2 * th;
        for (int i = 1; i < lines.size(); ++i)
            if (y >= lines[i - 1].bottom() && y <= lines[i].top())
                return lines[i].top() - lines[i - 1].bottom();
        return -0.8 * th;
    };
    double sy = sy0, oy = 0, best = std::numeric_limits<double>::lowest();
    for (int i = -15; i <= 15; ++i) {
        const double scale = sy0 * (1 + i * 0.01);
        for (int k = -24; k <= 24; ++k) {
            const double offset = k * 0.2 * th;
            double value = 0;
            for (int j = 0; j < rects.size(); ++j)
                if (rects[j])
                    value += gapAt(rows[j], rects[j]->top() * scale + offset)
                           + gapAt(rows[j], rects[j]->bottom() * scale + offset);
            value -= 0.03 * std::abs(offset);
            value -= 2 * th * std::abs(scale / sy0 - 1);
            if (value > best) {
                best = value;
                sy = scale;
                oy = offset;
            }
        }
    }
    for (int i = 0; i < rects.size(); ++i) {
        if (!rects[i])
            continue;
        auto &r = *rects[i];
        const double y0 = r.top() * sy + oy, y1 = r.bottom() * sy + oy;
        if (rows[i].isEmpty()) {
            r = box(r.left(), y0, r.right(), y1);
            continue;
        }
        double top = y0, bottom = y1;
        double near = std::numeric_limits<double>::max();
        for (const auto &l : rows[i]) {
            const auto d = std::abs(l.top() - y0);
            if (d < near) {
                near = d;
                top = l.top();
            }
        }
        near = std::numeric_limits<double>::max();
        for (const auto &l : rows[i]) {
            const auto d = std::abs(l.bottom() - y1);
            if (l.bottom() > top && d < near) {
                near = d;
                bottom = l.bottom();
            }
        }
        r = box(r.left(), top - 0.2 * th, r.right(), bottom + 0.2 * th);
    }

    QVector<std::optional<QRectF>> owned(rects.size());
    for (const auto &l : page.lines) {
        const auto center = l.center();
        int pick = -1;
        double near = std::numeric_limits<double>::max();
        for (int i = 0; i < rects.size(); ++i) {
            if (!rects[i] || !inside(*rects[i], center))
                continue;
            const auto d = std::abs(rects[i]->center().y() - center.y());
            if (d < near) {
                near = d;
                pick = i;
            }
        }
        if (pick >= 0)
            owned[pick] = owned[pick] ? bounds(*owned[pick], l) : l;
    }
    for (int i = 0; i < rects.size(); ++i) {
        if (!rects[i])
            continue;
        auto r = owned[i].value_or(*rects[i]);
        if (i < figures.size())
            for (const auto &f : figures[i])
                r = bounds(r, f);
        r = grow(r, th * 0.4);
        rects[i] = box(std::max(0.0, r.left()), std::max(0.0, r.top()),
                       std::min(page.width, r.right()), std::min(page.height, r.bottom()));
    }
    return rects;
}

QVector<QVector<QRectF>> match(const Page &page, const QVector<std::pair<QRectF, bool>> &model,
                               const QVector<QVector<QRectF>> &zones)
{
    const int n = page.figures.size();
    const double th = page.text, far = std::max(page.width, page.height) * 0.12;
    QVector<bool> used(n, false);
    Sets cluster(n);
    if (!model.isEmpty()) {
        QVector<QRectF> expanded;
        for (const auto &f : page.figures)
            expanded.append(grow(f, th * 1.25));
        const Boxes index(expanded);
        for (int i = 0; i < n; ++i)
            index.visit(expanded[i], [&](int j) {
                if (j > i)
                    cluster.join(i, j);
                return false;
            });
    }

    const auto splitOrMerge = [&](const QVector<int> &ids) -> QVector<QRectF> {
        if (ids.size() >= 2 && std::all_of(ids.begin(), ids.end(), [&](int i) { return page.captioned.value(i); })) {
            QVector<QRectF> sorted;
            for (int i : ids)
                sorted.append(page.figures[i]);
            const auto key = [&](const QRectF &r) { return std::pair(std::round(r.top() / (th * 2)), r.left()); };
            std::stable_sort(sorted.begin(), sorted.end(), [&](const auto &a, const auto &b) {
                return key(a) < key(b);
            });
            return sorted;
        }
        auto r = page.figures[ids.front()];
        for (int i : ids)
            r = bounds(r, page.figures[i]);
        return {r};
    };

    QVector<QVector<QRectF>> out;
    for (int k = 0; k < model.size(); ++k) {
        const auto &[m, group] = model[k];
        const bool zoned = k < zones.size() && !zones[k].isEmpty();
        const auto available = [&](int i) {
            return !used[i] && (!zoned || std::any_of(zones[k].begin(), zones[k].end(), [&](const auto &r) {
                return inside(r, page.figures[i].center());
            }));
        };
        QVector<int> members;
        const auto expanded = grow(m, th);
        for (int i = 0; i < n; ++i)
            if (available(i) && overlap(page.figures[i], expanded) / std::max(1.0, area(page.figures[i])) >= 0.6)
                members.append(i);

        if (members.size() < 2) {
            members.clear();
            int best = -1;
            double bestScore = -1;
            for (int i = 0; i < n; ++i) {
                if (!available(i))
                    continue;
                const auto &f = page.figures[i];
                const double common = iou(m, f);
                const auto delta = m.center() - f.center();
                const double dist = std::sqrt(delta.x() * delta.x() + delta.y() * delta.y());
                double score;
                if (common > 0)
                    score = 1 + common;
                else if (dist < far)
                    score = 1 - dist / far;
                else if (zoned)
                    score = 0.5 / (1 + dist / far);
                else
                    continue;
                if (score > bestScore) {
                    best = i;
                    bestScore = score;
                }
            }
            if (best < 0) {
                const auto r = grow(m, th * 0.5);
                out.append(QVector<QRectF>{box(std::max(0.0, r.left()), std::max(0.0, r.top()),
                                              std::min(page.width, r.right()), std::min(page.height, r.bottom()))});
                continue;
            }
            if (group) {
                const int root = cluster.root(best);
                for (int i = 0; i < n; ++i)
                    if (available(i) && cluster.root(i) == root)
                        members.append(i);
            } else {
                members.append(best);
            }
        }
        for (int i : members)
            used[i] = true;
        out.append(splitOrMerge(members));
    }
    return out;
}

void clean(QImage &image)
{
    if (image.isNull())
        return;
    QImage rgb = image.convertToFormat(image.hasAlphaChannel() ? QImage::Format_ARGB32 : QImage::Format_RGB32);
    if (rgb.isNull())
        return;
    std::array<qint64, 256> hist{};
    const int w = rgb.width(), h = rgb.height();
    const auto luminance = [](QRgb p) { return (3 * qRed(p) + 6 * qGreen(p) + qBlue(p)) / 10; };
    for (int y = 0; y < h; ++y) {
        const auto *p = reinterpret_cast<const QRgb *>(rgb.constScanLine(y));
        for (int x = 0; x < w; ++x)
            ++hist[luminance(p[x])];
    }
    const qint64 count = qint64(w) * h;
    int level = 0;
    qint64 seen = hist[0];
    while (seen <= count * 3 / 4)
        seen += hist[++level];
    const float paper = std::max(1, level);
    const float lightGrey = float(std::accumulate(hist.begin() + 170, hist.begin() + 248, qint64(0))) / float(count);
    if (paper < 120 || (paper >= 250 && lightGrey < 0.04))
        return;

    const auto lift = [paper](int c) { return std::min(255.0f, float(c) * 255.0f / paper); };
    QVector<uchar> dark(count);
    for (int y = 0; y < h; ++y) {
        auto *p = reinterpret_cast<QRgb *>(rgb.scanLine(y));
        for (int x = 0; x < w; ++x) {
            const auto r = lift(qRed(p[x])), g = lift(qGreen(p[x])), b = lift(qBlue(p[x]));
            dark[qsizetype(y) * w + x] = (r * 3 + g * 6 + b) / 10 <= 215;
            p[x] = qRgba(int(r), int(g), int(b), qAlpha(p[x]));
        }
    }
    for (int y = 0; y < h; ++y) {
        auto *p = reinterpret_cast<QRgb *>(rgb.scanLine(y));
        for (int x = 0; x < w; ++x) {
            int nearby = 0;
            if (dark[qsizetype(y) * w + x]) {
                for (int ny = std::max(0, y - 1); ny <= std::min(h - 1, y + 1); ++ny)
                    for (int nx = std::max(0, x - 1); nx <= std::min(w - 1, x + 1); ++nx)
                        nearby += dark[qsizetype(ny) * w + nx];
            }
            // 计入自身后，至少要有三个暗点。
            if (nearby < 3)
                p[x] = qRgba(255, 255, 255, qAlpha(p[x]));
        }
    }
    image = std::move(rgb);
}
} // namespace Layout
