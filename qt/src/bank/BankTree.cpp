#include "BankTree.h"
#include "Parts.h"
#include <QDropEvent>
#include <QHeaderView>
#include <QMimeData>
#include <QPainter>
#include <QStyledItemDelegate>
#include <functional>

namespace {
/// 名字在左，题数在右；“待归类”的题数用醒目的颜色
class TreeDelegate : public QStyledItemDelegate {
    using QStyledItemDelegate::QStyledItemDelegate;
    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &i) const override { return {10, i.data(BankTree::Kind) == "head" ? 32 : 28}; }
    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &i) const override {
        const auto kind = i.data(BankTree::Kind).toString();
        const bool isHead = kind == "head", isOn = option.state & QStyle::State_Selected, isWaiting = kind == "unclassified" && i.data(BankTree::Count).toInt() > 0;
        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        const QRect full(4, option.rect.y() + 1, option.widget->width() - 8, option.rect.height() - 2);
        if (isOn || option.state & QStyle::State_MouseOver) if (!isHead) { p->setPen(Qt::NoPen); p->setBrush(Theme::color(isOn ? "accentSoft" : "hover")); p->drawRoundedRect(full, 6, 6); }
        auto font = option.font;
        font.setPixelSize(isHead ? 11 : 13);
        font.setBold(isOn);
        p->setFont(font);
        const QColor amber(Theme::isDark() ? "#E0A458" : "#A85B00");
        QRect at(option.rect.x() + 4, option.rect.y(), full.right() - option.rect.x() - 10, option.rect.height());
        if (const int n = i.data(BankTree::Count).toInt(); n >= 0 && !isHead) {
            auto small = font;
            small.setPixelSize(12);
            p->setFont(small);
            p->setPen(isWaiting ? amber : isOn ? Theme::color("accent") : Theme::color("inkSoft"));
            const auto text = QString::number(n);
            p->drawText(at, Qt::AlignRight | Qt::AlignVCenter, text);
            at.setWidth(at.width() - p->fontMetrics().horizontalAdvance(text) - 10);
            p->setFont(font);
        }
        p->setPen(isHead ? Theme::color("inkSoft") : isWaiting ? amber : isOn ? Theme::color("accent") : Theme::color("ink"));
        const auto name = i.data().toString(), note = i.data(BankTree::Note).toString();
        if (isHead) at.setTop(at.top() + 8);
        const auto shown = p->fontMetrics().elidedText(name, Qt::ElideRight, at.width());
        p->drawText(at, Qt::AlignLeft | Qt::AlignVCenter, shown);
        if (!note.isEmpty()) {
            const int x = p->fontMetrics().horizontalAdvance(shown) + 10;
            font.setBold(false);
            font.setPixelSize(11);
            p->setFont(font);
            p->setPen(Theme::color("inkSoft"));
            if (at.width() - x > 24) p->drawText(at.adjusted(x, 0, 0, 0), Qt::AlignLeft | Qt::AlignVCenter, p->fontMetrics().elidedText(note, Qt::ElideRight, at.width() - x));
        }
        p->restore();
    }
};
}

QAbstractItemDelegate *treeRows(QObject *parent) { return new TreeDelegate(parent); }

BankTree::BankTree(QWidget *parent) : QTreeWidget(parent) {
    setObjectName("bankTree");
    setItemDelegate(new TreeDelegate(this));
    setHeaderHidden(true);
    setIndentation(16);
    setFrameShape(NoFrame);
    setEditTriggers(EditKeyPressed);
    setDragDropMode(DragDrop);
    setDefaultDropAction(Qt::MoveAction);
    setDropIndicatorShown(true);
    setAutoExpandDelay(600);
    setContextMenuPolicy(Qt::CustomContextMenu);
    setVerticalScrollMode(ScrollPerPixel);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    header()->setStretchLastSection(true);
    connect(this, &QTreeWidget::currentItemChanged, this, [this] { if (!isFilling) emit picked(); });
    connect(this, &QTreeWidget::itemChanged, this, [this](QTreeWidgetItem *i) { if (!isFilling) emit renamed(i->data(0, Kind).toString(), i->data(0, Id).toLongLong(), i->text(0)); });
    connect(this, &QWidget::customContextMenuRequested, this, [this](QPoint at) { emit menuAsked(itemAt(at), viewport()->mapToGlobal(at)); });
}
QTreeWidgetItem *BankTree::add(QTreeWidgetItem *parent, const QString &kind, qint64 id, const QString &title, int count, const QString &note) {
    auto i = parent ? new QTreeWidgetItem(parent) : new QTreeWidgetItem(this);
    i->setText(0, title);
    i->setToolTip(0, title);
    i->setData(0, Kind, kind);
    i->setData(0, Id, id);
    i->setData(0, Count, count);
    i->setData(0, Note, note);
    Qt::ItemFlags flags = Qt::ItemIsEnabled;
    if (kind != "head") flags |= Qt::ItemIsSelectable;
    if (kind == "topic") flags |= Qt::ItemIsEditable | Qt::ItemIsDragEnabled | Qt::ItemIsDropEnabled;
    if (kind == "paper") flags |= Qt::ItemIsEditable | Qt::ItemIsDropEnabled;
    i->setFlags(flags);
    return i;
}
void BankTree::head(const QString &title) { add(nullptr, "head", 0, title, -1); }

void BankTree::show(const Bank &bank, Mode mode, const QString &subject) {
    const auto keptKind = kind();
    const auto kept = id();
    // 收起来的章节还是收着
    QSet<qint64> closed;
    const bool isSame = mode == now && topLevelItemCount() > 0;
    for (QTreeWidgetItemIterator it(this); *it; ++it) if ((*it)->childCount() && !(*it)->isExpanded()) closed << (*it)->data(0, Id).toLongLong();
    const int depth = isSame ? 0 : 1;
    now = mode;
    isFilling = true;
    clear();
    auto count = [&](QJsonObject f) { f["subject"] = subject; return int(bank.list(f).size()); };
    add(nullptr, "all", 0, "全部题目", count({}));
    if (mode == ByTopic) {
        add(nullptr, "unclassified", 0, "待归类", count({{"unclassified", true}}));
        head("教材章节");
        QHash<qint64, QList<QJsonObject>> below;
        for (const QJsonValue t : bank.topics(subject)) below[t["parent_id"].toInteger()] << t.toObject();
        // 上级的题数含下级；一道题挂在两处时只算一次，所以有下级的单独数
        std::function<void(QTreeWidgetItem *, qint64)> fill = [&](QTreeWidgetItem *parent, qint64 of) {
            for (const auto &t : below.value(of)) {
                const auto id = t["id"].toInteger();
                fill(add(parent, "topic", id, t["name"].toString(), below.contains(id) ? count({{"knowledge_point", id}}) : t["count"].toInt(), t["grade"].toString()), id);
            }
        };
        fill(nullptr, 0);
    } else {
        QMap<QString, QList<QJsonObject>> groups;
        for (const QJsonValue p : bank.papers()) groups[p["kind"] == "made" ? "1我组的卷" : "2" + (p["grade"].toString().isEmpty() ? "没填年级" : p["grade"].toString())] << p.toObject();
        for (auto it = groups.begin(); it != groups.end(); ++it) {
            head(it.key().mid(1));
            for (const auto &p : *it) add(nullptr, "paper", p["id"].toInteger(), p["title"].toString(), p["question_count"].toInt(), Parts::date(p["held_on"].toString()));
        }
    }
    add(nullptr, "deleted", 0, "回收站", count({{"deleted", true}}));
    for (QTreeWidgetItemIterator it(this); *it; ++it) {
        int level = 0;
        for (auto p = (*it)->parent(); p; p = p->parent()) ++level;
        (*it)->setExpanded(isSame ? !closed.contains((*it)->data(0, Id).toLongLong()) : level < depth);
    }
    if (!go(keptKind, kept)) go("all");
    isFilling = false;
}
bool BankTree::go(const QString &kind, qint64 id) {
    if (kind.isEmpty()) return false;
    for (QTreeWidgetItemIterator it(this); *it; ++it) if ((*it)->data(0, Kind) == kind && (*it)->data(0, Id).toLongLong() == id) {
        for (auto p = (*it)->parent(); p; p = p->parent()) p->setExpanded(true);
        setCurrentItem(*it);
        scrollToItem(*it);
        return true;
    }
    return false;
}
QJsonObject BankTree::filter() const {
    const auto k = kind();
    if (k == "topic") return {{"knowledge_point", id()}};
    if (k == "paper") return {{"paper", id()}};
    if (k == "unclassified") return {{"unclassified", true}};
    if (k == "deleted") return {{"deleted", true}};
    return {};
}
QString BankTree::title() const { return currentItem() ? currentItem()->text(0) : QString(); }

void BankTree::dragEnterEvent(QDragEnterEvent *e) { if (e->mimeData()->hasFormat(Parts::questionMime)) e->acceptProposedAction(); else QTreeWidget::dragEnterEvent(e); }
void BankTree::dragMoveEvent(QDragMoveEvent *e) {
    QTreeWidget::dragMoveEvent(e);
    const auto i = itemAt(e->position().toPoint());
    const auto k = i ? i->data(0, Kind).toString() : QString();
    const bool isQuestion = e->mimeData()->hasFormat(Parts::questionMime);
    // 题目只能放到章节、试卷上，章节只能放到章节上或两个章节之间
    e->setAccepted(isQuestion ? k == "topic" || k == "paper" || k == "deleted" : e->source() == this && k == "topic");
    if (isQuestion && i) e->setDropAction(Qt::CopyAction);
}
void BankTree::dropEvent(QDropEvent *e) {
    const auto i = itemAt(e->position().toPoint());
    if (!i) return;
    const auto to = i->data(0, Id).toLongLong();
    if (e->mimeData()->hasFormat(Parts::questionMime)) {
        emit questionsDropped(Parts::unpacked(e->mimeData()->data(Parts::questionMime)), i->data(0, Kind).toString(), to);
        e->acceptProposedAction();
        return;
    }
    const auto moved = currentItem();
    if (!moved || moved == i || i->data(0, Kind) != "topic") return;
    const auto parent = i->parent();
    auto parentId = [](QTreeWidgetItem *p) { return p ? p->data(0, Id).toLongLong() : 0; };
    // 同一层里数第几个，不算正在拖的这个
    auto place = [&](int extra) {
        int n = 0;
        const int count = parent ? parent->childCount() : topLevelItemCount();
        for (int k = 0; k < count; ++k) {
            const auto x = parent ? parent->child(k) : topLevelItem(k);
            if (x == i) return n + extra;
            if (x != moved && x->data(0, Kind) == "topic") ++n;
        }
        return n;
    };
    e->setDropAction(Qt::IgnoreAction);
    e->accept();
    const auto id = moved->data(0, Id).toLongLong();
    // 改完会重新列一遍，等这次拖放收尾再做
    const auto where = dropIndicatorPosition();
    const qint64 under = where == OnItem ? to : parentId(parent);
    const int index = where == OnItem ? 1000000 : place(where == BelowItem ? 1 : 0);
    QMetaObject::invokeMethod(this, [=, this] { emit topicMoved(id, under, index); }, Qt::QueuedConnection);
}
void BankTree::drawBranches(QPainter *p, const QRect &rect, const QModelIndex &index) const { if (model()->hasChildren(index)) drawFold(p, rect, isExpanded(index)); }
void drawFold(QPainter *p, const QRect &rect, bool isOpen) {
    const QPointF c(rect.right() - 6, rect.center().y() + 0.5);
    p->save();
    p->setRenderHint(QPainter::Antialiasing);
    p->setPen(QPen(Theme::color("inkSoft"), 1.4, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    p->drawPolyline(isOpen ? QPolygonF{c + QPointF(-3.5, -1.8), c + QPointF(0, 1.8), c + QPointF(3.5, -1.8)} : QPolygonF{c + QPointF(-1.8, -3.5), c + QPointF(1.8, 0), c + QPointF(-1.8, 3.5)});
    p->restore();
}
