#include "Ink.h"
#include "Effects.h"
#include <QJsonArray>
#include <QPainter>
#include <utility>

namespace {
double widthFor(Ink::Tool tool) {
    return playConfig()["pens"][tool == Ink::Highlighter ? "highlighter" : "width"].toDouble();
}

QPainterPath roundPath(const QPainterPath &path, double radius) {
    QPainterPathStroker stroker;
    stroker.setWidth(2 * radius);
    stroker.setCapStyle(Qt::RoundCap);
    stroker.setJoinStyle(Qt::RoundJoin);
    return stroker.createStroke(path);
}
}

Ink::Ink() : color(playConfig()["pens"]["colors"].toArray().first().toString()) {}

void Ink::Stroke::append(QPointF at) {
    if (points.isEmpty()) path.moveTo(at);
    else {
        const auto last = points.last();
        if (at == last) return;
        path.quadTo(last, (last + at) / 2);
    }
    points.append(at);
}

QPainterPath Ink::Stroke::outline() const {
    const double radius = widthFor(tool) / 2;
    QPainterPath result = path;
    if (points.size() == 1) {
        result.addEllipse(points.first(), radius, radius);
        return result;
    }
    result.lineTo(points.last());
    return roundPath(result, radius);
}

void Ink::begin(int page, Tool tool, QPointF at) {
    end();
    if (tool != Pen && tool != Highlighter && tool != Eraser) return;
    activePage = page;
    activeTool = tool;
    previous = at;
    edit = {};
    if (tool == Eraser) {
        erase(at, at);
    } else {
        Stroke stroke{tool, {}, {}, color};
        stroke.append(at);
        pages[page].strokes.append(std::move(stroke));
        edit.added = true;
    }
}

void Ink::move(QPointF at) {
    if (activePage < 0) return;
    if (activeTool == Eraser) erase(previous, at);
    else pages[activePage].strokes.last().append(at);
    previous = at;
}

void Ink::end() {
    if (activePage < 0) return;
    if (edit.added || !edit.removed.isEmpty()) pages[activePage].undo.append(std::move(edit));
    activePage = -1;
}

void Ink::erase(QPointF from, QPointF to) {
    auto page = pages.find(activePage);
    if (page == pages.end()) return;
    const double radius = playConfig()["ink"]["eraserRadius"].toDouble();
    QPainterPath sweep;
    if (from == to) {
        sweep.addEllipse(to, radius, radius);
    } else {
        sweep.moveTo(from);
        sweep.lineTo(to);
        sweep = roundPath(sweep, radius);
    }
    const auto bounds = sweep.boundingRect();
    for (qsizetype i = page->strokes.size(); i-- > 0;) {
        const auto &stroke = page->strokes.at(i);
        const double radius = widthFor(stroke.tool) / 2;
        const auto end = stroke.points.last();
        const auto area = stroke.path.boundingRect().adjusted(-radius, -radius, radius, radius)
            .united(QRectF(end - QPointF(radius, radius), QSizeF(2 * radius, 2 * radius)));
        if (area.intersects(bounds) && stroke.outline().intersects(sweep))
            edit.removed.append({i, page->strokes.takeAt(i)});
    }
}

void Ink::clear(int page) {
    end();
    auto it = pages.find(page);
    if (it == pages.end() || it->strokes.isEmpty()) return;
    Edit cleared;
    while (!it->strokes.isEmpty()) {
        const auto index = it->strokes.size() - 1;
        cleared.removed.append({index, it->strokes.takeLast()});
    }
    it->undo.append(std::move(cleared));
}

void Ink::undo(int page) {
    end();
    auto it = pages.find(page);
    if (it == pages.end() || it->undo.isEmpty()) return;
    auto last = it->undo.takeLast();
    if (last.added) it->strokes.removeLast();
    for (auto removed = last.removed.rbegin(); removed != last.removed.rend(); ++removed)
        it->strokes.insert(removed->index, std::move(removed->stroke));
    if (it->undo.isEmpty() && it->strokes.isEmpty()) pages.erase(it);
}

void Ink::draw(QPainter &p, int page) const {
    const auto it = pages.constFind(page);
    if (it == pages.cend() || it->strokes.isEmpty()) return;
    static const QColor highlighter = [] {
        const auto ink = playConfig()["ink"];
        QColor color(ink["highlighterColor"].toString());
        color.setAlphaF(ink["highlighterOpacity"].toDouble());
        return color;
    }();
    p.save();
    p.setRenderHint(QPainter::Antialiasing);
    for (const auto &stroke : it->strokes) {
        const bool highlight = stroke.tool == Highlighter;
        p.setCompositionMode(highlight ? QPainter::CompositionMode_Multiply : QPainter::CompositionMode_SourceOver);
        p.fillPath(stroke.outline(), highlight ? highlighter : stroke.color);
    }
    p.restore();
}
