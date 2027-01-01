#include "Effects.h"
#include <QFile>
#include <QJsonDocument>
#include <QPainter>
#include <QPainterPath>
#include <algorithm>
#include <array>
#include <cmath>
#include <numbers>
#include <numeric>
#include <random>

const QJsonObject &playConfig() {
    static const auto data = [] {
        QFile file(":/config/play.json");
        return file.open(QIODevice::ReadOnly) ? QJsonDocument::fromJson(file.readAll()).object() : QJsonObject();
    }();
    return data;
}

double eased(double t, bool in, bool out) {
    t = std::clamp(t, 0.0, 1.0);
    if (in && out) return t * t * (3 - 2 * t);
    if (in) return t * t;
    if (out) return t * (2 - t);
    return t;
}

namespace {
const std::array<QPoint, 8> entrance{{{0, 1}, {-1, 0}, {1, 0}, {0, -1},
                                       {-1, 1}, {1, 1}, {-1, -1}, {1, -1}}};
const std::array<QPoint, 4> stairs{{{-1, 1}, {1, 1}, {-1, -1}, {1, -1}}};

QPoint direction(const QString &id) {
    return {int(id.contains("Right")) - int(id.contains("Left")),
            int(id.contains("Down")) - int(id.contains("Up"))};
}

QRectF part(const QRectF &r, double x, double y, double w, double h) {
    return {r.x() + x * r.width(), r.y() + y * r.height(), w * r.width(), h * r.height()};
}

QRectF wipe(const QRectF &r, QPoint from, double t) {
    if (from.x()) return part(r, from.x() > 0 ? 1 - t : 0, 0, t, 1);
    return part(r, 0, from.y() > 0 ? 1 - t : 0, 1, t);
}

void image(QPainter &p, const QRectF &r, const QImage &img) {
    p.drawImage(r, img, QRectF(img.rect()));
}

QPainterPath shape(const QRectF &r, const QString &kind, double t, bool inward = false) {
    QPainterPath path;
    if (inward) path.addRect(r);
    const auto c = r.center();
    const double x = r.width() / 2, y = r.height() / 2;
    if (kind == "circle") {
        const double radius = std::hypot(x, y) * t;
        path.addEllipse(c, radius, radius);
    } else if (kind == "diamond") {
        path.addPolygon(QPolygonF{c + QPointF(0, -2 * y * t), c + QPointF(2 * x * t, 0),
                                  c + QPointF(0, 2 * y * t), c + QPointF(-2 * x * t, 0)});
        path.closeSubpath();
    } else if (kind == "plus") {
        const double a = x * t, b = y * t;
        path.addPolygon(QPolygonF{c + QPointF(-a, -y), c + QPointF(a, -y),
                                  c + QPointF(a, -b), c + QPointF(x, -b),
                                  c + QPointF(x, b), c + QPointF(a, b),
                                  c + QPointF(a, y), c + QPointF(-a, y),
                                  c + QPointF(-a, b), c + QPointF(-x, b),
                                  c + QPointF(-x, -b), c + QPointF(-a, -b)});
        path.closeSubpath();
    } else {
        path.addRect(part(r, (1 - t) / 2, (1 - t) / 2, t, t));
    }
    return path;
}

QPainterPath bands(const QRectF &r, double t, bool vertical, bool checker = false) {
    QPainterPath path;
    constexpr int across = 8, down = 8;
    const int columns = vertical || checker ? across : 1;
    const int rows = !vertical || checker ? down : 1;
    for (int y = 0; y < rows; ++y)
        for (int x = 0; x < columns; ++x) {
            const double f = checker ? std::clamp(2 * t - ((x + y) % 2), 0.0, 1.0) : t;
            if (f > 0) path.addRect(part(r, double(x) / columns, double(y) / rows,
                                       (vertical ? f : 1) / columns, (vertical ? 1 : f) / rows));
        }
    return path;
}

QPainterPath steps(const QRectF &r, QPoint toward, double t) {
    QPainterPath path;
    constexpr int count = 12;
    for (int row = 0; row < count; ++row) {
        const double extent = std::clamp(t * (2 - 1.0 / count) - double(row) / count, 0.0, 1.0);
        if (extent > 0) {
            const int y = toward.y() > 0 ? row : count - row - 1;
            path.addRect(part(r, toward.x() > 0 ? 0 : 1 - extent, double(y) / count, extent, 1.0 / count));
        }
    }
    return path;
}

QPainterPath sweep(const QRectF &r, int spokes, double t, bool wedge = false) {
    QPainterPath path;
    path.setFillRule(Qt::WindingFill);
    const auto center = r.center() + QPointF(0.125, 0.25);
    const double radius = std::hypot(r.width(), r.height());
    const double angle = 2 * std::numbers::pi / spokes;
    const double extent = angle * t;
    constexpr double step = std::numbers::pi / 4;
    const auto edge = [&](double rotation) {
        return center + QPointF(radius * std::sin(rotation), -radius * std::cos(rotation));
    };
    for (int i = 0; i < spokes; ++i) {
        const double start = angle * i - (wedge ? extent / 2 : 0);
        path.moveTo(center);
        for (double offset = 0; offset < extent; offset += step) path.lineTo(edge(start + offset));
        path.lineTo(edge(start + extent));
        path.closeSubpath();
    }
    return path;
}

/// 从中间往两边，或者从两边往中间
QPainterPath split(const QRectF &r, bool rows, bool inward, double t) {
    QPainterPath path;
    const double a = inward ? t / 2 : (1 - t) / 2;
    if (inward) path.addRect(r);
    path.addRect(rows ? part(r, 0, a, 1, 1 - 2 * a) : part(r, a, 0, 1 - 2 * a, 1));
    return path;
}

template<int columns, int rows>
QPainterPath scattered(const QRectF &r, double t) {
    static const auto ranks = [] {
        std::array<int, columns * rows> values;
        std::iota(values.begin(), values.end(), 0);
        std::mt19937 random(13563);
        std::shuffle(values.begin(), values.end(), random);
        return values;
    }();
    QPainterPath path;
    const int shown = int(t * ranks.size());
    for (int y = 0; y < rows; ++y) {
        int x = 0;
        while (x < columns) {
            const int first = x;
            while (x < columns && ranks[y * columns + x] < shown) ++x;
            if (x > first)
                path.addRect(part(r, double(first) / columns, double(y) / rows, double(x - first) / columns, 1.0 / rows));
            else
                ++x;
        }
    }
    return path;
}

void transformed(QPainter &p, const QRectF &r, const QImage &img, double angle, double x, double y) {
    p.translate(r.center());
    p.rotate(angle);
    p.scale(x, y);
    image(p, r.translated(-r.center()), img);
}
}

void drawCue(QPainter &p, const QImage &layer, const QRectF &place, const QRectF &box,
             const QRectF &stage, const QString &effect, int option, double t) {
    if (layer.isNull()) return;
    if (t >= 1 || effect == "appear") {
        image(p, place, layer);
        return;
    }
    if (t <= 0 || (effect == "flash" && t >= 1.0 / 3 && t < 2.0 / 3)) return;

    p.save();
    p.setClipRect(stage, Qt::IntersectClip);
    const QPoint side = entrance[std::clamp(option, 0, effect == "fly" ? 7 : 3)];
    QRectF target = place;
    if (effect == "fly" || effect == "peek") {
        const auto edge = effect == "fly" ? stage : box;
        const double x = side.x() < 0 ? edge.left() - box.right() : edge.right() - box.left();
        const double y = side.y() < 0 ? edge.top() - box.bottom() : edge.bottom() - box.top();
        if (effect == "peek") p.setClipRect(box, Qt::IntersectClip);
        target.translate(side.x() ? x * (1 - t) : 0, side.y() ? y * (1 - t) : 0);
    } else if (effect == "wipe") {
        p.setClipRect(wipe(box, side, t), Qt::IntersectClip);
    } else if (effect == "blinds" || effect == "checker") {
        p.setClipPath(bands(box, t, effect == "checker" ? option == 0 : option == 1, effect == "checker"), Qt::IntersectClip);
    } else if (effect == "box" || effect == "diamond" || effect == "plus") {
        p.setClipRect(box, Qt::IntersectClip);
        p.setClipPath(shape(box, effect, option == 0 ? 1 - t : t, option == 0), Qt::IntersectClip);
    } else if (effect == "strips") {
        p.setClipPath(steps(box, stairs[std::clamp(option, 0, 3)], t), Qt::IntersectClip);
    } else if (effect == "wedge" || effect == "wheel") {
        constexpr std::array spokes{1, 2, 3, 4, 8};
        p.setClipRect(box, Qt::IntersectClip);
        p.setClipPath(sweep(box, effect == "wedge" ? 1 : spokes[std::clamp(option, 0, 4)], t, effect == "wedge"), Qt::IntersectClip);
    } else if (effect == "split") {
        p.setClipPath(split(box, option < 2, option % 2 == 0, t), Qt::IntersectClip);
    } else if (effect == "draw") {
        // 按书写的方向一点点露出来，没有真的沿笔画走
        p.setClipRect(wipe(box, {option == 0 ? -1 : 1, 0}, t), Qt::IntersectClip);
    } else if (effect == "bars" || effect == "dissolve") {
        p.setClipPath(effect == "bars" ? scattered<1, 48>(box, t) : scattered<64, 36>(box, t), Qt::IntersectClip);
    } else if (effect.startsWith("fade") || effect == "rise" || effect == "random") {
        p.setOpacity(p.opacity() * t);
        if (effect == "rise") target.translate(0, box.height() * 0.22 * (1 - t));
    }

    if (effect == "fadeSpin" || effect == "fadeZoom" || effect == "stretch") {
        p.translate(box.center());
        if (effect == "fadeSpin") p.rotate(360 * (t - 1));
        if (effect == "fadeZoom") p.scale(t, t);
        if (effect == "stretch") p.scale(option == 0 ? t : 1, option == 0 ? 1 : t);
        image(p, place.translated(-box.center()), layer);
    } else {
        image(p, target, layer);
    }
    p.restore();
}

void drawTurn(QPainter &p, const QImage &from, const QImage &to, const QString &effect, double t) {
    if (t <= 0 || t >= 1) {
        p.drawImage(QPointF(), t <= 0 ? from : to);
        return;
    }
    const QRectF stage(QPointF(), to.isNull() ? from.deviceIndependentSize() : to.deviceIndependentSize());
    if (effect.isEmpty() || effect == "cut") {
        image(p, stage, to);
        return;
    }

    p.save();
    p.setClipRect(stage, Qt::IntersectClip);
    const QPoint d = direction(effect);
    const QPointF travel(d.x() * stage.width(), d.y() * stage.height());
    if (effect == "fadeBlack" || effect == "cutBlack") {
        static const QColor black(playConfig()["player"]["black"].toString());
        p.fillRect(stage, black);
        if (effect == "fadeBlack") p.setOpacity(p.opacity() * std::abs(2 * t - 1));
        if (effect == "fadeBlack" || t >= 0.5) image(p, stage, t < 0.5 ? from : to);
    } else if (effect.startsWith("push")) {
        image(p, stage.translated(travel * t), from);
        image(p, stage.translated(travel * (t - 1)), to);
    } else if (effect.startsWith("uncover")) {
        image(p, stage, to);
        image(p, stage.translated(travel * t), from);
    } else if (effect.startsWith("comb")) {
        image(p, stage, from);
        const bool vertical = effect.endsWith("Down");
        for (int i = 0; i < 8; ++i) {
            p.save();
            p.setClipRect(vertical ? part(stage, i / 8.0, 0, 0.125, 1) : part(stage, 0, i / 8.0, 1, 0.125), Qt::IntersectClip);
            const double offset = (i % 2 ? 1 : -1) * (1 - t);
            image(p, stage.translated(vertical ? QPointF(0, stage.height() * offset) : QPointF(stage.width() * offset, 0)), to);
            p.restore();
        }
    } else {
        image(p, stage, from);
        if (effect.startsWith("cover")) {
            image(p, stage.translated(travel * (t - 1)), to);
            p.restore();
            return;
        }
        if (effect == "news") {
            transformed(p, stage, to, 720 * (t - 1), t, t);
            p.restore();
            return;
        }

        QPainterPath clip;
        if (effect.startsWith("blinds") || effect.startsWith("checker")) {
            const bool checker = effect.startsWith("checker");
            clip = bands(stage, t, checker ? effect.endsWith("Across") : effect.endsWith("Down"), checker);
        } else if (effect == "boxIn" || effect == "boxOut" || effect == "circle" || effect == "diamond" || effect == "plus") {
            clip = shape(stage, effect.startsWith("box") ? QString("box") : effect,
                         effect == "boxIn" ? 1 - t : t, effect == "boxIn");
        } else if (effect.startsWith("split")) {
            clip = split(stage, effect.startsWith("splitRows"), effect.endsWith("In"), t);
        } else if (effect.startsWith("strips")) {
            clip = steps(stage, d, t);
        } else if (effect == "wedge" || effect.startsWith("wheel")) {
            const int spokes = effect == "wedge" ? 1 : std::max(1, effect.sliced(5).toInt());
            clip = sweep(stage, spokes, t, effect == "wedge");
        } else if (effect.startsWith("wipe")) {
            p.setClipRect(wipe(stage, -d, t), Qt::IntersectClip);
        } else if (effect == "dissolve") {
            clip = scattered<64, 36>(stage, t);
        } else if (effect == "barsAcross" || effect == "barsDown") {
            clip = effect == "barsAcross" ? scattered<1, 48>(stage, t) : scattered<48, 1>(stage, t);
        } else {
            p.setOpacity(p.opacity() * t);
        }
        if (!clip.isEmpty()) p.setClipPath(clip, Qt::IntersectClip);
        if (!clip.isEmpty() || (effect != "dissolve" && !effect.startsWith("bars"))) image(p, stage, to);
    }
    p.restore();
}
