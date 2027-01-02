#pragma once
#include "Bank.h"
#include <QHash>
#include <QListWidget>
#include <QPointer>
#include <QSet>
#include <QTimer>
#include <QWidget>
#include <functional>
class QDialog;
class QLabel;

/// 大题和题目的列表。右边的分值框点一下就改，红字点一下就对照
class PaperList : public QListWidget {
    Q_OBJECT
public:
    /// Number 是第几道题，大题标题没有；Owns 是大题标题下面有哪几道，Bare 是这几道都还没填分值
    enum { Number = Qt::UserRole, Note, On, Paragraph, Score, Owns, Bare };
    explicit PaperList(QWidget *parent = nullptr);
    QRect scoreBox(const QModelIndex &row) const;
    /// 打开这一行的分值框
    void editScore(int row);
signals:
    void scored(const QList<int> &questions, double score);
    void noteClicked(int question);
protected:
    void mousePressEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
private:
    bool isTaken = false;
};

/// 编辑器左侧的“组卷”：这份文档里的大题和题目，能拖着换次序、填分值、换一题、拿掉；题库里出过的、放进来以后题库里改过的，在下面提醒一句
class PaperPane : public QWidget {
    Q_OBJECT
public:
    explicit PaperPane(QWidget *parent = nullptr);
    /// 提醒、换题要用的题库，没有就不提醒
    std::function<Bank *()> bank;
    /// 这份文档叫什么，题库里同名的卷就是它自己，不提醒
    std::function<QString()> name;
    /// 文档里标好的试题，同核心的 questions。要算一会儿，停手以后才问
    std::function<QJsonObject()> harvest;
    /// paper 同核心的 paper
    void show(const QJsonObject &paper);
    /// 马上查一遍出过没有
    void check();
    /// 换成同章节、同题型的另一道，没出过的、难度近的在前；接着按接着换
    void swap(int question);
    /// 这份卷的和出过的、和题库里现在的并排看
    void compare(int question);
    PaperList *rows() const { return list; }
    QString note(int question) const { return hits.value(question).note; }
signals:
    void picked(int paragraph);
    void moved(int from, int to);
    void removed(int question);
    void scored(const QList<int> &questions, double score);
    /// 第几道题换成题库里的哪一道
    void swapped(int question, qint64 id);
    /// 第几道题不用跟着题库改，来源记成现在这一版
    void settled(int question, const QString &source);
    void said(const QString &text);
    void wanted();
private:
    /// 题库里和它一样的、很像的那道，和要提醒的话
    struct Hit { qint64 same = 0, like = 0, changed = 0; QString note, where; bool operator==(const Hit &) const = default; };
    void drop();
    void menu(QPoint at);
    PaperList *list;
    QLabel *sum;
    QJsonObject shown;
    QList<Hit> hits;
    /// 换下来的不再换回去；说过“就用它”的不再提醒
    QSet<qint64> gone, kept;
    QTimer later;
    QPointer<QDialog> sheet;
    bool isFilling = false;
};
