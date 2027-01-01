#pragma once
#include <QColor>
#include <QHash>
#include <QList>
#include <QPainterPath>

class QPainter;

class Ink {
public:
    enum Tool { Mouse, Pen, Highlighter, Eraser, Laser };
    Ink();
    /// 接下来画的颜色，荧光笔总用自己的
    QColor color;

    void begin(int page, Tool tool, QPointF at);
    void move(QPointF at);
    void end();
    void clear(int page);
    void undo(int page);
    void draw(QPainter &p, int page) const;

private:
    struct Stroke {
        Tool tool;
        QList<QPointF> points;
        QPainterPath path;
        QColor color;
        void append(QPointF at);
        QPainterPath outline() const;
    };
    struct Removed { qsizetype index; Stroke stroke; };
    struct Edit { bool added = false; QList<Removed> removed; };
    struct Page { QList<Stroke> strokes; QList<Edit> undo; };

    void erase(QPointF from, QPointF to);
    QHash<int, Page> pages;
    int activePage = -1;
    Tool activeTool = Mouse;
    QPointF previous;
    Edit edit;
};
