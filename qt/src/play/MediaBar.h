#pragma once
#include <QPointer>
#include <QTimer>
#include <QWidget>

class MediaView;
class QVariantAnimation;

/// 叠在媒体画面底部的半透明控制条：播放/暂停、进度、时间、音量、循环
class MediaBar : public QWidget {
    Q_OBJECT
public:
    explicit MediaBar(MediaView *view, bool loops = false);
    ~MediaBar() override;

protected:
    bool eventFilter(QObject *obj, QEvent *event) override;
    void paintEvent(QPaintEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void enterEvent(QEnterEvent *) override;
    void leaveEvent(QEvent *) override;

private:
    enum class Drag { None, Seek, Volume };
    struct Zones {
        QRectF play;
        QRectF seek;
        QRectF time;
        QRectF mute;
        QRectF volume;
        QRectF loop;
    };

    Zones zones() const;
    void reposition();
    void wake();
    void scheduleFade();
    void startFadeTo(double target);
    bool isAudioOnly() const;
    void seekAt(double x);
    void volumeAt(double x);
    static QString formatTime(double seconds);

    QPointer<MediaView> view;
    QTimer fadeDelay;
    QVariantAnimation *fadeAnim = nullptr;
    double opacity = 1.0;
    double volume = 1.0;
    double savedVolume = 1.0;
    bool loops = false;
    Drag drag = Drag::None;
};
