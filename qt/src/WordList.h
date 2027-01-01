#pragma once
#include "Core.h"
#include <QPixmap>
#include <QVector>
#include <QWidget>

/// 公式提示：候选列表浮在光标下面，挑中的那条有同一类的写法时列在底下。不抢焦点，按键仍由编辑区处理
class WordList : public QWidget {
    Q_OBJECT
public:
    explicit WordList(QWidget *parent);
    /// 重新取候选；没有时收起
    void update(Core *core);
    /// 现在显示着几条；一共找到几条
    int count() const { return int(rows.size()); }
    int total() const { return all; }
    QRect rowRect(int i) const { return {inset, rows[i].y, width() - inset * 2, rows[i].height}; }
    QRect familyRect(int i) const { return family[i].place; }
    int familyCount() const { return int(family.size()); }
signals:
    /// 交给核心的话：第几条、“family:第几种”、“scroll:几条”
    void picked(const QString &what);
protected:
    void paintEvent(QPaintEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void wheelEvent(QWheelEvent *) override;
private:
    struct Row { QString key, note; QPixmap image; bool isPicked; int y, height; };
    struct Kind { QPixmap image; bool isPicked; QRect place; };
    static constexpr int inset = 4;
    QVector<Row> rows;
    QVector<Kind> family;
    int all = 0, top = 0, wheel = 0;
};
