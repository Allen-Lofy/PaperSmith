#pragma once
#include "Bank.h"
#include "Core.h"
#include <QAbstractScrollArea>
#include <functional>

class QMimeData;

/// 中间的白纸：题目按卷面大小连续排列。只排看得见的几道，一万道题也不卡
class QuestionList : public QAbstractScrollArea {
    Q_OBJECT
public:
    explicit QuestionList(QWidget *parent = nullptr);
    /// 每道题下面的一行小字，点了可以跳过去
    struct Chip { QString text, kind; qint64 id; QColor color; };
    /// 题目和小字从哪里来
    std::function<PageDrawing(qint64 id, int number, QSizeF *size)> draw;
    std::function<QVector<Chip>(qint64 id)> chips;

    void setQuestions(const Bank::Ids &ids);
    const Bank::Ids &questions() const { return ids; }
    /// 内容变了，重新排；reload 只重排这几道
    void reload();
    void reload(const Bank::Ids &ids);
    Bank::Ids selection() const;
    QMimeData *copied(const Bank &bank, bool answers = false) const;
    void select(const Bank::Ids &ids, bool reveals = true);
    /// 没有题时写什么
    void setNote(const QString &text) { note = text; viewport()->update(); }
signals:
    void selected();
    void opened(qint64 id);
    void chipClicked(const QString &kind, qint64 id);
    void menuAsked(QPoint place);
    void deleteAsked();
    void copyAsked();
    /// ⌘回车：放进正在编辑的文档
    void putAsked();
protected:
    void paintEvent(QPaintEvent *) override;
    void resizeEvent(QResizeEvent *) override;
    void scrollContentsBy(int, int) override { viewport()->update(); }
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void mouseDoubleClickEvent(QMouseEvent *) override;
    void contextMenuEvent(QContextMenuEvent *) override;
    void keyPressEvent(QKeyEvent *) override;
private:
    struct Row { double height = 120; PageDrawing drawing; QSizeF size; QVector<Chip> chips; QVector<QRectF> places; bool isReady = false; };
    void prepare(int row);
    /// 从现在看到的地方起把够一屏的题排好，前面的高度变了时画面不跳
    void fill();
    void arrange();
    double zoom() const;
    QRectF sheet() const;
    int rowAt(double y) const;
    const Chip *chipAt(QPointF point, qint64 *id = nullptr) const;
    void pick(int row, Qt::KeyboardModifiers keys);

    Bank::Ids ids;
    QVector<Row> rows;
    QVector<double> tops;
    QSet<qint64> on;
    QString note;
    int last = -1;
    QPoint pressed;
    bool canDrag = false, picksLater = false;
};
