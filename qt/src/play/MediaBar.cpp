#include "MediaBar.h"
#include "Media.h"
#include <QEvent>
#include <QFontMetricsF>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QVariantAnimation>
#include <algorithm>
#include <cmath>

namespace {

constexpr int kBarHeight = 36;
constexpr int kMargin = 8;

QPainterPath playIcon(const QRectF &r) {
    const QPointF c = r.center();
    const double s = std::min(r.width(), r.height()) * 0.34;
    QPainterPath path;
    path.moveTo(c.x() - s * 0.65, c.y() - s);
    path.lineTo(c.x() + s * 0.95, c.y());
    path.lineTo(c.x() - s * 0.65, c.y() + s);
    path.closeSubpath();
    return path;
}

QPainterPath pauseIcon(const QRectF &r) {
    const QPointF c = r.center();
    const double h = std::min(r.width(), r.height()) * 0.54;
    const double w = h * 0.28;
    const double gap = w * 0.9;
    QPainterPath path;
    path.addRoundedRect(QRectF(c.x() - gap * 0.5 - w, c.y() - h * 0.5, w, h), 1.0, 1.0);
    path.addRoundedRect(QRectF(c.x() + gap * 0.5, c.y() - h * 0.5, w, h), 1.0, 1.0);
    return path;
}

QPainterPath speakerBodyIcon(const QRectF &r) {
    const QPointF c = r.center();
    const double s = std::min(r.width(), r.height()) * 0.36;
    QPainterPath path;
    path.moveTo(c.x() - s * 1.15, c.y() - s * 0.42);
    path.lineTo(c.x() - s * 0.48, c.y() - s * 0.42);
    path.lineTo(c.x() + s * 0.12, c.y() - s * 0.98);
    path.lineTo(c.x() + s * 0.12, c.y() + s * 0.98);
    path.lineTo(c.x() - s * 0.48, c.y() + s * 0.42);
    path.lineTo(c.x() - s * 1.15, c.y() + s * 0.42);
    path.closeSubpath();
    return path;
}

QPainterPath speakerWavesIcon(const QRectF &r, double vol) {
    const QPointF c = r.center();
    const double s = std::min(r.width(), r.height()) * 0.36;
    QPainterPath path;
    if (vol <= 0.001) {
        path.moveTo(c.x() + s * 0.45, c.y() - s * 0.5);
        path.lineTo(c.x() + s * 1.15, c.y() + s * 0.5);
        path.moveTo(c.x() + s * 1.15, c.y() - s * 0.5);
        path.lineTo(c.x() + s * 0.45, c.y() + s * 0.5);
        return path;
    }
    const double r1 = s * 0.58;
    path.arcMoveTo(QRectF(c.x() + s * 0.12 - r1, c.y() - r1, r1 * 2, r1 * 2), -45);
    path.arcTo(QRectF(c.x() + s * 0.12 - r1, c.y() - r1, r1 * 2, r1 * 2), -45, 90);
    if (vol > 0.5) {
        const double r2 = s * 1.02;
        path.arcMoveTo(QRectF(c.x() + s * 0.12 - r2, c.y() - r2, r2 * 2, r2 * 2), -48);
        path.arcTo(QRectF(c.x() + s * 0.12 - r2, c.y() - r2, r2 * 2, r2 * 2), -48, 96);
    }
    return path;
}

QPainterPath loopIcon(const QRectF &r) {
    const QPointF c = r.center();
    const double rx = std::min(r.width(), r.height()) * 0.34;
    const double ry = rx * 0.62;
    const double a = rx * 0.34;
    QPainterPath path;
    // 上半向右并带箭头
    path.moveTo(c.x() - rx, c.y() - ry * 0.15);
    path.cubicTo(c.x() - rx, c.y() - ry, c.x() - rx * 0.45, c.y() - ry, c.x() + rx * 0.65, c.y() - ry);
    path.moveTo(c.x() + rx * 0.65 - a, c.y() - ry - a * 0.85);
    path.lineTo(c.x() + rx * 0.65 + a * 0.3, c.y() - ry);
    path.lineTo(c.x() + rx * 0.65 - a, c.y() - ry + a * 0.85);
    // 下半向左并带箭头
    path.moveTo(c.x() + rx, c.y() + ry * 0.15);
    path.cubicTo(c.x() + rx, c.y() + ry, c.x() + rx * 0.45, c.y() + ry, c.x() - rx * 0.65, c.y() + ry);
    path.moveTo(c.x() - rx * 0.65 + a, c.y() + ry - a * 0.85);
    path.lineTo(c.x() - rx * 0.65 - a * 0.3, c.y() + ry);
    path.lineTo(c.x() - rx * 0.65 + a, c.y() + ry + a * 0.85);
    return path;
}

} // namespace

MediaBar::MediaBar(MediaView *v, bool loops) : QWidget(v), view(v), loops(loops) {
    setMouseTracking(true);
    fadeDelay.setSingleShot(true);
    fadeDelay.setInterval(2000);
    connect(&fadeDelay, &QTimer::timeout, this, [this] {
        if (!isAudioOnly() && drag == Drag::None) startFadeTo(0.0);
    });

    fadeAnim = new QVariantAnimation(this);
    fadeAnim->setDuration(220);
    connect(fadeAnim, &QVariantAnimation::valueChanged, this, [this](const QVariant &val) {
        opacity = val.toDouble();
        update();
    });
    connect(fadeAnim, &QVariantAnimation::finished, this, [this] {
        if (opacity <= 0.01 && !isAudioOnly()) hide();
    });

    if (view) {
        view->setMouseTracking(true);
        view->installEventFilter(this);
        view->setLoops(loops);
        connect(view, &MediaView::opened, this, [this] {
            reposition();
            if (isAudioOnly()) wake();
            else scheduleFade();
            update();
        });
        connect(view, &MediaView::changed, this, [this] { update(); });
        connect(view, &MediaView::finished, this, [this] {
            wake();
            update();
        });
        reposition();
    }
}

MediaBar::~MediaBar() {
    if (view) view->removeEventFilter(this);
}

bool MediaBar::isAudioOnly() const {
    return !view || view->videoSize().isEmpty();
}

void MediaBar::reposition() {
    if (!view) return;
    const int w = std::max(0, view->width() - kMargin * 2);
    const int h = std::min(kBarHeight, std::max(24, view->height() - kMargin));
    const int x = (view->width() - w) / 2;
    const int y = isAudioOnly() && view->height() <= kBarHeight * 2
                      ? (view->height() - h) / 2
                      : std::max(0, view->height() - h - kMargin);
    setGeometry(x, y, w, h);
    raise();
}

void MediaBar::wake() {
    fadeDelay.stop();
    if (!isVisible()) show();
    if (opacity < 0.99 || fadeAnim->state() == QAbstractAnimation::Running) startFadeTo(1.0);
}

void MediaBar::scheduleFade() {
    if (isAudioOnly() || drag != Drag::None) return;
    fadeDelay.start();
}

void MediaBar::startFadeTo(double target) {
    fadeAnim->stop();
    if (std::abs(opacity - target) < 0.01) {
        opacity = target;
        if (opacity <= 0.01 && !isAudioOnly()) hide();
        update();
        return;
    }
    if (target > 0.0 && !isVisible()) show();
    fadeAnim->setStartValue(opacity);
    fadeAnim->setEndValue(target);
    fadeAnim->start();
}

bool MediaBar::eventFilter(QObject *obj, QEvent *event) {
    if (obj == view) {
        switch (event->type()) {
        case QEvent::Resize:
            reposition();
            break;
        case QEvent::Enter:
        case QEvent::MouseMove:
            wake();
            break;
        case QEvent::Leave:
            scheduleFade();
            break;
        case QEvent::MouseButtonPress: {
            auto *me = static_cast<QMouseEvent *>(event);
            if (me->button() == Qt::LeftButton) {
                view->isPlaying() ? view->pause() : view->play();
                wake();
                return true;
            }
            break;
        }
        default:
            break;
        }
    }
    return QWidget::eventFilter(obj, event);
}

QString MediaBar::formatTime(double seconds) {
    const int total = std::max(0, int(std::floor(seconds + 0.0001)));
    const int h = total / 3600;
    const int m = (total % 3600) / 60;
    const int s = total % 60;
    if (h > 0) return QStringLiteral("%1:%2:%3").arg(h).arg(m, 2, 10, QLatin1Char('0')).arg(s, 2, 10, QLatin1Char('0'));
    return QStringLiteral("%1:%2").arg(m).arg(s, 2, 10, QLatin1Char('0'));
}

MediaBar::Zones MediaBar::zones() const {
    Zones z;
    const double h = height();
    const double w = width();
    const double pad = 8.0;
    const double btn = std::min(26.0, h - 6.0);
    const double cy = (h - btn) * 0.5;

    double left = pad;
    z.play = QRectF(left, cy, btn, btn);
    left += btn + 6.0;

    double right = w - pad;
    z.loop = QRectF(right - btn, cy, btn, btn);
    right -= btn + 6.0;

    const bool showVolBar = w >= 240.0;
    if (showVolBar) {
        const double volW = 48.0;
        z.volume = QRectF(right - volW, 0.0, volW, h);
        right -= volW + 4.0;
    }
    z.mute = QRectF(right - btn, cy, btn, btn);
    right -= btn + 8.0;

    QFont f = font();
    f.setPixelSize(11);
    const QString text = view ? QStringLiteral("%1 / %2").arg(formatTime(view->position()), formatTime(view->duration()))
                              : QStringLiteral("0:00 / 0:00");
    const double timeW = std::max(72.0, QFontMetricsF(f).horizontalAdvance(text) + 6.0);
    z.time = QRectF(right - timeW, 0.0, timeW, h);
    right -= timeW + 8.0;

    if (right > left + 20.0) z.seek = QRectF(left, 0.0, right - left, h);
    return z;
}

void MediaBar::paintEvent(QPaintEvent *) {
    if (opacity <= 0.01) return;
    QPainter p(this);
    p.setRenderHint(QPainter::Antialiasing, true);
    p.setOpacity(opacity);

    const QRectF bg = QRectF(rect()).adjusted(0.5, 0.5, -0.5, -0.5);
    p.setPen(QPen(QColor(255, 255, 255, 36), 1.0));
    p.setBrush(QColor(18, 18, 22, 198));
    p.drawRoundedRect(bg, 7.0, 7.0);

    const Zones z = zones();
    const QColor fg(245, 245, 248);
    const QColor muted(255, 255, 255, 110);
    const QColor accent(90, 175, 255);

    // 播放/暂停
    p.setPen(Qt::NoPen);
    p.setBrush(fg);
    p.drawPath(view && view->isPlaying() ? pauseIcon(z.play) : playIcon(z.play));

    // 进度条
    const double dur = view ? view->duration() : 0.0;
    const double pos = view ? view->position() : 0.0;
    const double ratio = dur > 0.0 ? std::clamp(pos / dur, 0.0, 1.0) : 0.0;
    if (z.seek.isValid()) {
        const double y = z.seek.center().y();
        const double trackH = 4.0;
        const QRectF track(z.seek.left(), y - trackH * 0.5, z.seek.width(), trackH);
        p.setBrush(QColor(255, 255, 255, 55));
        p.drawRoundedRect(track, 2.0, 2.0);
        if (ratio > 0.0) {
            p.setBrush(accent);
            p.drawRoundedRect(QRectF(track.left(), track.top(), track.width() * ratio, trackH), 2.0, 2.0);
        }
        const double kx = track.left() + track.width() * ratio;
        p.setBrush(fg);
        p.drawEllipse(QPointF(kx, y), drag == Drag::Seek ? 5.5 : 4.5, drag == Drag::Seek ? 5.5 : 4.5);
    }

    // 时间
    QFont f = p.font();
    f.setPixelSize(11);
    p.setFont(f);
    p.setPen(fg);
    const QString timeText = QStringLiteral("%1 / %2").arg(formatTime(pos), formatTime(dur));
    p.drawText(z.time, Qt::AlignCenter, timeText);

    // 音量图标
    p.setPen(Qt::NoPen);
    p.setBrush(volume <= 0.001 ? muted : fg);
    p.drawPath(speakerBodyIcon(z.mute));
    p.setBrush(Qt::NoBrush);
    p.setPen(QPen(volume <= 0.001 ? muted : fg, 1.5, Qt::SolidLine, Qt::RoundCap));
    p.drawPath(speakerWavesIcon(z.mute, volume));

    // 音量滑条
    if (z.volume.isValid()) {
        const double y = z.volume.center().y();
        const double trackH = 3.5;
        const QRectF track(z.volume.left(), y - trackH * 0.5, z.volume.width(), trackH);
        p.setPen(Qt::NoPen);
        p.setBrush(QColor(255, 255, 255, 55));
        p.drawRoundedRect(track, 1.75, 1.75);
        p.setBrush(fg);
        p.drawRoundedRect(QRectF(track.left(), track.top(), track.width() * volume, trackH), 1.75, 1.75);
        p.drawEllipse(QPointF(track.left() + track.width() * volume, y), 3.8, 3.8);
    }

    // 循环图标
    p.setBrush(Qt::NoBrush);
    p.setPen(QPen(loops ? accent : muted, 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    p.drawPath(loopIcon(z.loop));
}

void MediaBar::seekAt(double x) {
    if (!view) return;
    const Zones z = zones();
    if (!z.seek.isValid() || view->duration() <= 0.0) return;
    const double r = std::clamp((x - z.seek.left()) / z.seek.width(), 0.0, 1.0);
    view->seek(r * view->duration());
    update();
}

void MediaBar::volumeAt(double x) {
    if (!view) return;
    const Zones z = zones();
    if (!z.volume.isValid()) return;
    volume = std::clamp((x - z.volume.left()) / z.volume.width(), 0.0, 1.0);
    if (volume > 0.01) savedVolume = volume;
    view->setVolume(volume);
    update();
}

void MediaBar::mousePressEvent(QMouseEvent *e) {
    if (!view || e->button() != Qt::LeftButton) return;
    wake();
    const QPointF pt = e->position();
    const Zones z = zones();

    if (z.play.contains(pt)) {
        view->isPlaying() ? view->pause() : view->play();
        update();
    } else if (z.seek.isValid() && z.seek.adjusted(-4, 0, 4, 0).contains(pt)) {
        drag = Drag::Seek;
        seekAt(pt.x());
    } else if (z.mute.contains(pt)) {
        if (volume > 0.001) {
            savedVolume = volume;
            volume = 0.0;
        } else {
            volume = savedVolume > 0.01 ? savedVolume : 1.0;
        }
        view->setVolume(volume);
        update();
    } else if (z.volume.isValid() && z.volume.adjusted(-4, 0, 4, 0).contains(pt)) {
        drag = Drag::Volume;
        volumeAt(pt.x());
    } else if (z.loop.contains(pt)) {
        loops = !loops;
        view->setLoops(loops);
        update();
    }
    e->accept();
}

void MediaBar::mouseMoveEvent(QMouseEvent *e) {
    wake();
    const QPointF pt = e->position();
    if (drag == Drag::Seek) {
        seekAt(pt.x());
        e->accept();
        return;
    }
    if (drag == Drag::Volume) {
        volumeAt(pt.x());
        e->accept();
        return;
    }

    const Zones z = zones();
    if (z.play.contains(pt)) {
        setCursor(Qt::PointingHandCursor);
        setToolTip(view && view->isPlaying() ? QStringLiteral("暂停") : QStringLiteral("播放"));
    } else if (z.seek.isValid() && z.seek.contains(pt)) {
        setCursor(Qt::PointingHandCursor);
        setToolTip(QStringLiteral("拖动调整播放进度"));
    } else if (z.mute.contains(pt)) {
        setCursor(Qt::PointingHandCursor);
        setToolTip(volume <= 0.001 ? QStringLiteral("取消静音") : QStringLiteral("静音"));
    } else if (z.volume.isValid() && z.volume.contains(pt)) {
        setCursor(Qt::PointingHandCursor);
        setToolTip(QStringLiteral("拖动调节音量"));
    } else if (z.loop.contains(pt)) {
        setCursor(Qt::PointingHandCursor);
        setToolTip(loops ? QStringLiteral("关闭循环播放") : QStringLiteral("开启循环播放"));
    } else {
        unsetCursor();
        setToolTip({});
    }
    e->accept();
}

void MediaBar::mouseReleaseEvent(QMouseEvent *e) {
    if (drag != Drag::None && e->button() == Qt::LeftButton) {
        drag = Drag::None;
        update();
        if (view && !view->rect().contains(view->mapFromGlobal(QCursor::pos()))) scheduleFade();
    }
    e->accept();
}

void MediaBar::enterEvent(QEnterEvent *) {
    wake();
}

void MediaBar::leaveEvent(QEvent *) {
    if (view && !view->rect().contains(view->mapFromGlobal(QCursor::pos()))) scheduleFade();
}
