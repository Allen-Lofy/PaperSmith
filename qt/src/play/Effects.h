#pragma once
#include <QJsonObject>
#include <QImage>
#include <QRectF>

class QPainter;

const QJsonObject &playConfig();
double eased(double t, bool in, bool out);
void drawCue(QPainter &, const QImage &layer, const QRectF &place, const QRectF &box,
             const QRectF &stage, const QString &effect, int option, double t);
void drawTurn(QPainter &, const QImage &from, const QImage &to, const QString &effect, double t);
