#pragma once
#include "Bank.h"
#include <QTreeWidget>

class QAbstractItemDelegate;
/// 目录树的一行怎么画，资料页也用
QAbstractItemDelegate *treeRows(QObject *parent);
/// 展开、收起的小箭头
void drawFold(QPainter *p, const QRect &rect, bool isOpen);

/// 左边的目录：按知识点是章节树，按试卷是各年级的卷。题目可以拖到上面，章节可以拖着换位置
class BankTree : public QTreeWidget {
    Q_OBJECT
public:
    enum Mode { ByTopic, ByPaper };
    enum Role { Kind = Qt::UserRole, Id, Count, Note };
    explicit BankTree(QWidget *parent = nullptr);
    void show(const Bank &bank, Mode mode, const QString &subject);
    Mode mode() const { return now; }
    /// 选中的这一项要列出哪些题，写法同 Bank::list
    QJsonObject filter() const;
    QString title() const;
    /// kind 是 topic、paper、all、unclassified、deleted
    bool go(const QString &kind, qint64 id = 0);
    QString kind() const { return currentItem() ? currentItem()->data(0, Kind).toString() : QString(); }
    qint64 id() const { return currentItem() ? currentItem()->data(0, Id).toLongLong() : 0; }
    void rename(QTreeWidgetItem *item) { editItem(item); }
signals:
    void picked();
    void renamed(const QString &kind, qint64 id, const QString &name);
    void topicMoved(qint64 id, qint64 parent, int index);
    void questionsDropped(const Bank::Ids &questions, const QString &kind, qint64 id);
    void menuAsked(QTreeWidgetItem *item, QPoint place);
protected:
    void dragMoveEvent(QDragMoveEvent *) override;
    void dragEnterEvent(QDragEnterEvent *) override;
    void dropEvent(QDropEvent *) override;
    void drawBranches(QPainter *, const QRect &, const QModelIndex &) const override;
private:
    QTreeWidgetItem *add(QTreeWidgetItem *parent, const QString &kind, qint64 id, const QString &title, int count, const QString &note = {});
    void head(const QString &title);
    Mode now = ByTopic;
    bool isFilling = false;
};
