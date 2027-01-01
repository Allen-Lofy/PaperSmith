#pragma once
#include "Ink.h"
#include "Stage.h"
#include <QElapsedTimer>
#include <QPointer>
#include <QTimer>
#include <QVariantAnimation>
#include <QWidget>
#include <functional>
#include <memory>

class QMenu;

class Player : public QWidget {
    Q_OBJECT
public:
    Player(std::shared_ptr<PlaySource> source, int page);
    void begin(QScreen *screen);
    int page() const { return current; }
    /// 这么大的页面放在窗口的哪里
    QRectF pageRect(QSizeF page) const;
    /// 选画笔、橡皮等；再选一次放下
    void setTool(Ink::Tool selected);
    std::function<QWidget *(const PlayMedia &, QWidget *parent)> makeMedia;

signals:
    void finished(int page);

protected:
    bool event(QEvent *) override;
    void showEvent(QShowEvent *) override;
    void closeEvent(QCloseEvent *) override;
    void paintEvent(QPaintEvent *) override;
    void resizeEvent(QResizeEvent *) override;
    void keyPressEvent(QKeyEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void leaveEvent(QEvent *) override;
    void wheelEvent(QWheelEvent *) override;
    void contextMenuEvent(QContextMenuEvent *) override;

private:
    struct Layers {
        PlayPage page;
        /// 每一层只留有内容的部分，places 是它在页面上的位置
        QList<QImage> images;
        QList<QRectF> places;
        qsizetype loaded = 0;
    };
    struct CueFrame {
        double start, end;
        QString effect;
        int option;
    };
    struct Group { int first, end; double duration; };
    enum Screen { Normal, Black, White, End };
    enum Command { Back, Next, Pen, Highlight, Erase, Laser, Clear, Quit };

    /// 竖版页面整页放下字太小，放大到屏宽，跟着播放往下滚
    bool isWide(QSizeF page) const;
    double viewHeight() const;   // 屏幕能看到页面上多高，磅
    double scrollRoom() const;   // 最多往下滚多少
    void scrollTo(double top, bool animate = true);
    /// 滚到看得见 box。离得太远、中间还有没看过的内容时只往下滚一屏，返回 false
    bool reveal(const QRectF &box, bool force = false);
    QPointF onPage(QPointF point) const;
    Layers &layers(int page);
    void loadLayer(int page);
    void loadThrough(int page, int cue);
    void prepare();
    void geometryChanged();

    void enter(int page, bool revealed, bool animate);
    void buildGroups();
    bool ready(int cue) const;
    int nextClick() const;
    int hitAt(QPointF point) const;
    void startGroup(int group);
    void advance(QPointF *point = nullptr);
    void back();
    void jump(int page);
    void frame();
    bool playing() const;
    void settle();
    void armAuto();
    void blank(Screen color);
    void toggleZoom();
    double elapsed() const;

    void drawPage(QPainter &p);
    QImage snapshot();
    void removeMedia();
    void layoutMedia();

    void mouseActivity(QPointF point, bool moved);
    void refreshCursor();
    void fadeToolbar(bool show);
    QRect toolRect(int button) const;
    int toolAt(QPointF point) const;
    void drawToolbar(QPainter &p);
    void command(Command action);

    std::shared_ptr<PlaySource> source;
    const int pageCount;
    int current;
    bool started = false, closed = false;
    Screen screenState = Normal, unblankTo = Normal;
    QHash<int, Layers> cache;
    PlayPage shownPage;
    QList<CueFrame> cues;
    QList<Group> groups;
    QList<int> history;
    QList<bool> shown;
    int activeGroup = -1;
    enum Zoom { Auto, Whole, Wide } zoom = Auto;
    double top = 0;
    QVariantAnimation scrolling;
    QImage turnFrom, turnTo;
    QString turnEffect;
    QElapsedTimer clock;
    qint64 animationStart = 0, pausedAt = 0;
    QTimer frames, autoAdvance, preload;
    QList<QPointer<QWidget>> media;
    bool mediaCreated = false;
    QString digits;
    qint64 wheelAngle = 0, wheelPixels = 0;

    Ink ink;
    Ink::Tool tool = Ink::Mouse;
    QTimer cursorIdle, toolbarIdle;
    QVariantAnimation toolbarFade;
    QPointer<QMenu> menu;
    QPointF mouse;
    bool mouseInside = false, cursorHidden = false, drawing = false;
};
