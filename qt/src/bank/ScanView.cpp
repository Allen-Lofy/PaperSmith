#include "ScanView.h"
#include "Theme.h"
#include <QKeyEvent>
#include <QMouseEvent>
#include <QPainter>
#include <QScrollBar>

ScanView::ScanView(QWidget *parent) : QAbstractScrollArea(parent) {
    setFrameShape(NoFrame);
    // 一直显示：图按窗口宽度缩放，滚动条一会儿有一会儿没有会反复重排
    setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOn);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOn);
    viewport()->setMouseTracking(true);
    setFocusPolicy(Qt::ClickFocus);
}
void ScanView::setPicture(const QImage &i) { image = i; shown = {}; held = -1; isDragging = false; arrange(); viewport()->update(); }
void ScanView::setNote(const QString &text) { note = text; viewport()->update(); }
void ScanView::setBoxes(const QVector<Box> &b, const QVector<Figure> &f) { boxes = b; figures = f; held = -1; viewport()->update(); }
void ScanView::setMasks(const QList<QRectF> &own) { masks = own; viewport()->update(); }
void ScanView::setNameBar(const QRectF &bar) { nameBar = bar; viewport()->update(); }
void ScanView::setMode(Mode mode) { now = mode; isDragging = false; viewport()->setCursor(mode == Look ? Qt::ArrowCursor : Qt::CrossCursor); viewport()->update(); emit modeChanged(); }
void ScanView::setZoom(double z) {
    const auto middle = ratioAt(QPointF(viewport()->width() / 2.0, viewport()->height() / 2.0));
    scale = std::clamp(z, 0.3, 4.0);
    shown = {};
    arrange();
    const auto r = sheet();
    horizontalScrollBar()->setValue(int(middle.x() * r.width() - viewport()->width() / 2.0));
    verticalScrollBar()->setValue(int(middle.y() * r.height() - viewport()->height() / 2.0));
    viewport()->update();
}

QRectF ScanView::sheet() const {
    if (image.isNull()) return {};
    // 横放的两版按一版的宽度算：放大到 1 时正好看清一版
    const double wide = image.width() > image.height() * 1.15 ? 1.7 : 1;
    const double w = std::max(200.0, (viewport()->width() - 20) * wide * scale), h = w * image.height() / image.width();
    const double x = w + 20 < viewport()->width() ? (viewport()->width() - w) / 2 : 10 - horizontalScrollBar()->value();
    return {x, 10.0 - verticalScrollBar()->value(), w, h};
}
void ScanView::arrange() {
    const auto r = sheet();
    horizontalScrollBar()->setRange(0, std::max(0, int(r.width()) + 20 - viewport()->width()));
    horizontalScrollBar()->setPageStep(viewport()->width());
    verticalScrollBar()->setRange(0, std::max(0, int(r.height()) + 20 - viewport()->height()));
    verticalScrollBar()->setPageStep(viewport()->height());
    horizontalScrollBar()->setSingleStep(24);
    verticalScrollBar()->setSingleStep(24);
}
void ScanView::resizeEvent(QResizeEvent *) { shown = {}; arrange(); }
QRectF ScanView::onScreen(const QRectF &a) const { const auto s = sheet(); return {s.x() + a.x() * s.width(), s.y() + a.y() * s.height(), a.width() * s.width(), a.height() * s.height()}; }
QPointF ScanView::ratioAt(QPointF p) const { const auto s = sheet(); return s.isEmpty() ? QPointF() : QPointF(std::clamp((p.x() - s.x()) / s.width(), 0.0, 1.0), std::clamp((p.y() - s.y()) / s.height(), 0.0, 1.0)); }
QRectF ScanView::cross(int i) const { const auto r = onScreen(masks[i]); return {r.right() - 18, r.top() + 2, 16, 16}; }

void ScanView::select(qint64 draft, bool reveals) {
    on = draft;
    viewport()->update();
    if (!reveals) return;
    for (const auto &b : boxes) if (b.draft == draft) {
        const auto r = onScreen(b.rect);
        if (r.top() < 10 || r.bottom() > viewport()->height() - 10) verticalScrollBar()->setValue(int(verticalScrollBar()->value() + r.top() - viewport()->height() * 0.2));
        if (r.left() < 0 || r.right() > viewport()->width()) horizontalScrollBar()->setValue(int(horizontalScrollBar()->value() + r.left() - 16));
        return;
    }
}

void ScanView::paintEvent(QPaintEvent *) {
    QPainter p(viewport());
    p.fillRect(viewport()->rect(), Theme::color("desk"));
    if (image.isNull()) {
        p.setPen(Theme::color("inkSoft"));
        p.drawText(viewport()->rect().adjusted(40, 0, -40, 0), Qt::AlignCenter | Qt::TextWordWrap, note);
        return;
    }
    const auto r = sheet();
    const double dpr = devicePixelRatioF();
    if (shown.isNull()) { shown = QPixmap::fromImage(image.scaled((r.size() * dpr).toSize(), Qt::IgnoreAspectRatio, Qt::SmoothTransformation)); shown.setDevicePixelRatio(dpr); }
    p.drawPixmap(r.topLeft(), shown);
    p.setRenderHint(QPainter::Antialiasing);
    if (!nameBar.isEmpty()) {
        const auto m = onScreen(nameBar);
        p.fillRect(m, QColor(120, 128, 140, 215));
        auto f = font();
        f.setPixelSize(std::clamp(int(m.height() * 0.5), 8, 12));
        p.setFont(f);
        p.setPen(Qt::white);
        p.drawText(m.adjusted(0, 0, -10, 0), Qt::AlignRight | Qt::AlignVCenter, "班级姓名自动盖住，不发出去");
    }
    for (int i = 0; i < masks.size(); ++i) {
        const auto m = onScreen(masks[i]);
        p.fillRect(m, QColor(120, 128, 140, 215));
        p.fillRect(m, QBrush(QColor(255, 255, 255, 70), Qt::BDiagPattern));
        const auto c = cross(i);
        p.setPen(QPen(Qt::white, 1.6));
        p.drawLine(c.adjusted(4, 4, -4, -4).topLeft(), c.adjusted(4, 4, -4, -4).bottomRight());
        p.drawLine(c.adjusted(4, 4, -4, -4).topRight(), c.adjusted(4, 4, -4, -4).bottomLeft());
    }
    auto small = font();
    small.setPixelSize(11);
    small.setBold(true);
    p.setFont(small);
    for (const auto &b : boxes) {
        const auto at = onScreen(b.rect).adjusted(-3, -2, 3, 2);
        const bool isOn = b.draft == on;
        QColor c = b.state == Doubtful ? QColor("#C77700") : b.state == Waiting ? Theme::paper("accent") : QColor("#8A93A0");
        auto fill = c;
        fill.setAlphaF(isOn ? 0.10 : b.state == Saved || b.state == Skipped ? 0.07 : 0);
        p.setBrush(fill);
        if (!isOn) c.setAlphaF(0.55);
        p.setPen(QPen(c, isOn ? 2 : 1, b.state == Skipped ? Qt::DashLine : Qt::SolidLine));
        p.drawRoundedRect(at, 3, 3);
        // 题号牌放在框外左边，不挡字
        const double w = p.fontMetrics().horizontalAdvance(b.tag) + 8;
        if (at.left() < 0) continue;
        const QRectF plate(std::max(2.0, at.left() - w - 2), at.top(), w, 15);
        c.setAlphaF(1);
        p.setPen(Qt::NoPen);
        p.setBrush(c);
        p.drawRoundedRect(plate, 3, 3);
        p.setPen(Qt::white);
        p.drawText(plate, Qt::AlignCenter, b.tag);
    }
    for (int i = 0; i < figures.size(); ++i) {
        const auto f = onScreen(i == held ? drag : figures[i].rect);
        const bool isOn = figures[i].draft == on;
        p.setBrush(Qt::NoBrush);
        p.setPen(QPen(QColor(224, 122, 20, isOn ? 255 : 130), isOn ? 2 : 1));
        p.drawRect(f);
        if (!isOn) continue;
        p.setBrush(QColor(224, 122, 20));
        p.setPen(Qt::NoPen);
        for (auto c : {f.topLeft(), f.topRight(), f.bottomLeft(), f.bottomRight()}) p.drawRect(QRectF(c - QPointF(3, 3), QSizeF(6, 6)));
    }
    if (isDragging && held < 0) {
        const auto c = now == Mask ? QColor(120, 128, 140) : QColor(224, 122, 20);
        p.setPen(QPen(c, 1.5, Qt::DashLine));
        p.setBrush(QColor(c.red(), c.green(), c.blue(), 50));
        p.drawRect(onScreen(drag));
    }
}

int ScanView::grip(QPointF at, int *figure) const {
    for (int i = 0; i < figures.size(); ++i) {
        if (figures[i].draft != on) continue;
        const auto r = onScreen(figures[i].rect);
        if (!r.adjusted(-6, -6, 6, 6).contains(at)) continue;
        *figure = i;
        const int e = (std::abs(at.x() - r.left()) < 6) * 1 | (std::abs(at.y() - r.top()) < 6) * 2 | (std::abs(at.x() - r.right()) < 6) * 4 | (std::abs(at.y() - r.bottom()) < 6) * 8;
        return e ? e : 15;
    }
    return 0;
}
void ScanView::mousePressEvent(QMouseEvent *e) {
    if (e->button() != Qt::LeftButton || image.isNull()) return;
    const auto at = e->position();
    for (int i = 0; i < masks.size(); ++i) if (now != Crop && cross(i).contains(at)) { emit maskCut(i); return; }
    from = ratioAt(at);
    if (now != Look) { held = -1; isDragging = true; drag = QRectF(from, from); return; }
    int f = -1;
    if ((edges = grip(at, &f))) { held = f; isDragging = true; before = drag = figures[f].rect; return; }
    // 重叠时要最小的那个
    const Box *hit = nullptr;
    for (const auto &b : boxes) if (b.rect.contains(from) && (!hit || b.rect.width() * b.rect.height() < hit->rect.width() * hit->rect.height())) hit = &b;
    if (hit) { const auto id = hit->draft; select(id, false); emit picked(id); }
}
void ScanView::mouseMoveEvent(QMouseEvent *e) {
    const auto at = ratioAt(e->position());
    if (!isDragging) {
        if (now != Look) return;
        int f = -1;
        const int g = grip(e->position(), &f);
        viewport()->setCursor(!g ? Qt::ArrowCursor : g == 15 ? Qt::SizeAllCursor : g == 3 || g == 12 ? Qt::SizeFDiagCursor : g == 6 || g == 9 ? Qt::SizeBDiagCursor : g & 5 ? Qt::SizeHorCursor : Qt::SizeVerCursor);
        return;
    }
    if (held < 0) drag = QRectF(from, at).normalized();
    else {
        const auto by = at - from;
        if (edges == 15) drag = before.translated(std::clamp(by.x(), -before.left(), 1 - before.right()), std::clamp(by.y(), -before.top(), 1 - before.bottom()));
        else {
            drag = before;
            if (edges & 1) drag.setLeft(std::min(at.x(), before.right() - 0.005));
            if (edges & 2) drag.setTop(std::min(at.y(), before.bottom() - 0.005));
            if (edges & 4) drag.setRight(std::max(at.x(), before.left() + 0.005));
            if (edges & 8) drag.setBottom(std::max(at.y(), before.top() + 0.005));
        }
    }
    viewport()->update();
}
void ScanView::mouseReleaseEvent(QMouseEvent *) {
    if (!isDragging) return;
    isDragging = false;
    const int h = std::exchange(held, -1);
    const auto r = drag;
    viewport()->update();
    if (h >= 0) { if (r != before) { const auto f = figures[h]; figures[h].rect = r; emit figureMoved(f.draft, f.index, r); } return; }
    // 点一下不算
    if (r.width() > 0.008 && r.height() > 0.006) emit drawn(r);
}
void ScanView::mouseDoubleClickEvent(QMouseEvent *e) {
    if (now != Look) return;
    const auto at = ratioAt(e->position());
    for (const auto &b : boxes) if (b.draft == on && b.rect.contains(at)) { emit opened(on); return; }
}
void ScanView::wheelEvent(QWheelEvent *e) {
    if (!(e->modifiers() & Qt::ControlModifier)) return QAbstractScrollArea::wheelEvent(e);
    setZoom(scale * std::pow(1.0015, e->angleDelta().y()));
}
void ScanView::keyPressEvent(QKeyEvent *e) { if (e->key() == Qt::Key_Escape && now != Look) setMode(Look); else QAbstractScrollArea::keyPressEvent(e); }
