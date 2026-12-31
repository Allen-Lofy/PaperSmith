#pragma once
#include "Core.h"
#include "Fonts.h"
#include <QSet>
#include <QTransform>
class QPainter;

/// 一段文字，照 edu.h 里第 5 种指令
struct TextRun {
    QString text;
    FontKey font;
    double size, slant, squeeze, thickness;
    QVector<QPointF> positions;
    bool hasPositions;
};
struct PlacedRun { QGlyphRun run; QTransform transform; };
/// 排好字形，各自配上换算到磅的变换
QVector<PlacedRun> placed(const TextRun &text);
QTransform fontTransform(double size, double slant, double squeeze);

/// 用到过的字，按字体分开
using UsedText = QHash<FontKey, QSet<QChar>>;

/// 把一页的指令画出来。画笔须已设好变换，1 个单位是 1 磅。画屏幕、图片、PDF、打印都用它
void play(const PageDrawing &drawing, QPainter &painter, UsedText *used = nullptr);
