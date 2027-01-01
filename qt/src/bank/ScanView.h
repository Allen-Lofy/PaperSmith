#pragma once
#include <QAbstractScrollArea>
#include <QImage>
#include <QPixmap>

/// 入库时左边的原卷：一页的图，上面画着题框、配图框和遮住的地方。位置都按页面宽高的比例
class ScanView : public QAbstractScrollArea {
    Q_OBJECT
public:
    explicit ScanView(QWidget *parent = nullptr);
    enum State { Waiting, Doubtful, Saved, Skipped };
    struct Box { qint64 draft; QRectF rect; State state; QString tag; };
    struct Figure { qint64 draft; int index; QRectF rect; };
    void setPicture(const QImage &image);
    /// 没有图时写什么
    void setNote(const QString &text);
    void setBoxes(const QVector<Box> &boxes, const QVector<Figure> &figures);
    /// own 是老师自己遮的，可以点叉去掉
    void setMasks(const QList<QRectF> &own);
    /// 自动盖住的班级姓名
    void setNameBar(const QRectF &bar);
    void select(qint64 draft, bool reveals = true);
    /// 接下来拖出来的一块是什么：Look 平常，Mask 遮住，Crop 给选中的题框一张图
    enum Mode { Look, Mask, Crop };
    void setMode(Mode mode);
    Mode mode() const { return now; }
    /// 1 是正好一版宽
    void setZoom(double zoom);
    double zoom() const { return scale; }
signals:
    void picked(qint64 draft);
    void opened(qint64 draft);
    void drawn(QRectF rect);
    void figureMoved(qint64 draft, int index, QRectF rect);
    void maskCut(int index);
    void modeChanged();
protected:
    void paintEvent(QPaintEvent *) override;
    void resizeEvent(QResizeEvent *) override;
    void scrollContentsBy(int, int) override { viewport()->update(); }
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void mouseDoubleClickEvent(QMouseEvent *) override;
    void wheelEvent(QWheelEvent *) override;
    void keyPressEvent(QKeyEvent *) override;
private:
    QRectF sheet() const;
    QRectF onScreen(const QRectF &ratio) const;
    QPointF ratioAt(QPointF point) const;
    QRectF cross(int mask) const;
    /// 抓住了选中的题的哪张图、哪几条边（左 1 上 2 右 4 下 8，整个是 15）
    int grip(QPointF at, int *figure) const;
    void arrange();
    QImage image;
    QPixmap shown;
    QString note;
    QVector<Box> boxes;
    QVector<Figure> figures;
    QList<QRectF> masks;
    QRectF nameBar;
    qint64 on = 0;
    Mode now = Look;
    double scale = 1;
    QPointF from;
    QRectF drag, before;
    int held = -1, edges = 0;
    bool isDragging = false;
};
