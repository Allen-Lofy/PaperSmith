#pragma once
#include "Core.h"
#include <QJsonObject>
#include <QWidget>
class PageView;

/// 厘米标尺，版心以外用深色。横的上面有制表位：点一下放，拖着移，拖出去删掉
class Ruler : public QWidget {
    Q_OBJECT
public:
    static constexpr int thickness = 20;
    Ruler(Qt::Orientation axis, PageView *view);
    void refresh();
    /// 制表位的记号，底边中点在 p
    static void mark(QPainter &painter, int kind, QPointF p);
    /// 核心给的标尺内容，两把尺和交点上的按钮共用
    static QJsonObject read(PageView *view);
signals:
    void changed(const QByteArray &name, const QString &value);
protected:
    void paintEvent(QPaintEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
private:
    double stopAt(int i) const;
    int near(double x) const;
    PageView *view;
    bool isAcross;
    QJsonObject data;
    int dragged = -1;
    bool isOutside = false;
};

/// 两把标尺交点处的按钮，选点标尺时放哪种制表位
class TabKind : public QWidget {
    Q_OBJECT
public:
    explicit TabKind(PageView *view);
signals:
    void changed(const QByteArray &name, const QString &value);
    void more();
protected:
    void paintEvent(QPaintEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
private:
    PageView *view;
};
