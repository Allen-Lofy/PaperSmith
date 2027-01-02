#include "PaperPane.h"
#include "Core.h"
#include "Parts.h"
#include <QDialog>
#include <QDoubleValidator>
#include <QJsonArray>
#include <QLineEdit>
#include <QMenu>
#include <QMouseEvent>
#include <QPainter>
#include <QStyledItemDelegate>

namespace {
constexpr int Line = 26;
QFont fontOf(const QWidget *w, int size, bool isBold = false) { auto f = w->font(); f.setPixelSize(size); f.setWeight(isBold ? QFont::DemiBold : QFont::Normal); return f; }

class RowDelegate : public QStyledItemDelegate {
public:
    explicit RowDelegate(PaperList *l) : QStyledItemDelegate(l), list(l) {}
    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &i) const override { return {0, i.data(PaperList::Note).toString().isEmpty() ? Line : Line + 16}; }
    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        const bool isQuestion = !index.data(PaperList::Number).isNull(), isOn = index.data(PaperList::On).toBool(), isUnder = option.state & QStyle::State_MouseOver;
        const auto note = index.data(PaperList::Note).toString();
        QRectF r = QRectF(option.rect).adjusted(6, 1, -6, -1);
        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        if (isOn || isUnder) { p->setPen(Qt::NoPen); p->setBrush(Theme::color(isOn ? "accentSoft" : "hover")); p->drawRoundedRect(r, 5, 5); }
        r.adjust(isQuestion ? 12 : 6, 0, -6, 0);
        QRectF top(r.x(), r.y(), r.width(), 24);
        // 填了的、整个大题都没填的一直显示，别的指到才显示
        const double score = index.data(PaperList::Score).toDouble();
        if (const auto box = QRectF(list->scoreBox(index)); !box.isEmpty() && (score > 0 || isUnder || index.data(PaperList::Bare).toBool())) {
            p->setPen(Theme::color("line"));
            p->setBrush(Theme::color("surface"));
            p->drawRoundedRect(box, 4, 4);
            p->setFont(fontOf(list, 11));
            p->setPen(Theme::color(score > 0 ? "ink" : "inkSoft"));
            p->drawText(box, Qt::AlignCenter, score > 0 ? QString::number(score) + " 分" : isQuestion ? "几分" : "每题几分");
            top.setRight(box.left() - 5);
        }
        auto font = fontOf(list, 12, !isQuestion);
        p->setFont(font);
        p->setPen(Theme::color(isOn ? "accent" : "ink"));
        p->drawText(top, Qt::AlignVCenter, QFontMetricsF(font).elidedText(index.data().toString(), Qt::ElideRight, top.width()));
        if (!note.isEmpty()) {
            font = fontOf(list, 11);
            p->setFont(font);
            p->setPen(Theme::color("redPen"));
            p->drawText(QRectF(r.x(), r.y() + 21, r.width(), 17), Qt::AlignVCenter, QFontMetricsF(font).elidedText(note, Qt::ElideMiddle, r.width()));
        }
        p->restore();
    }
    QWidget *createEditor(QWidget *parent, const QStyleOptionViewItem &, const QModelIndex &) const override {
        auto e = new QLineEdit(parent);
        auto only = new QDoubleValidator(0, 1000, 2, e);
        only->setNotation(QDoubleValidator::StandardNotation);
        e->setValidator(only);
        e->setAlignment(Qt::AlignCenter);
        e->setStyleSheet("padding:0 2px;font-size:12px");
        return e;
    }
    void setEditorData(QWidget *w, const QModelIndex &i) const override {
        const double v = i.data(PaperList::Score).toDouble();
        const auto e = static_cast<QLineEdit *>(w);
        e->setText(v > 0 ? QString::number(v) : QString());
        e->selectAll();
    }
    void setModelData(QWidget *w, QAbstractItemModel *, const QModelIndex &i) const override {
        const double v = static_cast<QLineEdit *>(w)->text().toDouble();
        if (v == i.data(PaperList::Score).toDouble()) return;
        QList<int> questions;
        if (const auto n = i.data(PaperList::Number); !n.isNull()) questions << n.toInt(); else for (const auto &x : i.data(PaperList::Owns).toList()) questions << x.toInt();
        // 编辑框还开着，等它收好再改文档
        QMetaObject::invokeMethod(list, [l = list, questions, v] { emit l->scored(questions, v); }, Qt::QueuedConnection);
    }
    void updateEditorGeometry(QWidget *w, const QStyleOptionViewItem &, const QModelIndex &i) const override { w->setGeometry(list->scoreBox(i).adjusted(-2, -1, 2, 1)); }
private:
    PaperList *list;
};
}

PaperList::PaperList(QWidget *parent) : QListWidget(parent) {
    setItemDelegate(new RowDelegate(this));
    setFocusPolicy(Qt::NoFocus);
    setMouseTracking(true);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    setDragDropMode(QAbstractItemView::InternalMove);
    setDefaultDropAction(Qt::MoveAction);
    setContextMenuPolicy(Qt::CustomContextMenu);
    setEditTriggers(NoEditTriggers);
}
QRect PaperList::scoreBox(const QModelIndex &i) const {
    const bool isQuestion = !i.data(Number).isNull();
    if (!isQuestion && i.data(Owns).toList().isEmpty()) return {};
    const auto r = visualRect(i);
    const int width = isQuestion ? 42 : 54;
    return {r.right() - 9 - width, r.y() + 4, width, 18};
}
void PaperList::editScore(int row) {
    const auto at = model()->index(row, 0);
    if (scoreBox(at).isEmpty()) return;
    item(row)->setFlags(item(row)->flags() | Qt::ItemIsEditable);
    edit(at);
}
void PaperList::mousePressEvent(QMouseEvent *e) {
    const auto at = indexAt(e->position().toPoint());
    isTaken = false;
    if (e->button() == Qt::LeftButton && at.isValid()) {
        if (scoreBox(at).contains(e->position().toPoint())) { isTaken = true; return editScore(at.row()); }
        if (!at.data(Note).toString().isEmpty() && e->position().y() > visualRect(at).y() + Line - 3) { isTaken = true; emit noteClicked(at.data(Number).toInt()); return; }
    }
    QListWidget::mousePressEvent(e);
}
// 点的是分值或红字，就不再跳到那道题
void PaperList::mouseReleaseEvent(QMouseEvent *e) { if (!std::exchange(isTaken, false)) QListWidget::mouseReleaseEvent(e); }

PaperPane::PaperPane(QWidget *parent) : QWidget(parent) {
    auto column = Parts::column(this);
    list = new PaperList;
    connect(list, &QListWidget::itemClicked, this, [this](QListWidgetItem *i) { emit picked(i->data(PaperList::Paragraph).toInt()); });
    // 拖完以后列表已经换了次序，照它去改文档，再由文档刷新列表
    auto dropped = [this] { if (!isFilling) QTimer::singleShot(0, this, &PaperPane::drop); };
    connect(list->model(), &QAbstractItemModel::rowsMoved, this, dropped);
    connect(list->model(), &QAbstractItemModel::rowsInserted, this, dropped);
    connect(list, &PaperList::scored, this, &PaperPane::scored);
    connect(list, &PaperList::noteClicked, this, &PaperPane::compare);
    connect(list, &QListWidget::customContextMenuRequested, this, &PaperPane::menu);
    column->addWidget(list, 1);
    auto foot = Parts::panel("paneFoot");
    auto line = Parts::row(foot, 4);
    line->setContentsMargins(10, 5, 8, 5);
    sum = Parts::label("", "caption");
    sum->setWordWrap(false);
    line->addWidget(sum, 1);
    auto more = Parts::button("从题库选题", true);
    connect(more, &QToolButton::clicked, this, &PaperPane::wanted);
    line->addWidget(more);
    column->addWidget(foot);
    later.setSingleShot(true);
    later.setInterval(700);
    connect(&later, &QTimer::timeout, this, &PaperPane::check);
}

void PaperPane::menu(QPoint at) {
    const auto item = list->itemAt(at);
    if (!item || (item->data(PaperList::Number).isNull() && item->data(PaperList::Owns).toList().isEmpty())) return;
    const int row = list->row(item);
    auto m = new QMenu(this);
    m->setAttribute(Qt::WA_DeleteOnClose);
    if (item->data(PaperList::Number).isNull()) {
        m->addAction("每题几分…", this, [this, row] { list->editScore(row); });
        return m->popup(list->viewport()->mapToGlobal(at));
    }
    const int n = item->data(PaperList::Number).toInt(), count = int(hits.size());
    m->addAction("换一题", this, [this, n] { swap(n); });
    if (!note(n).isEmpty()) m->addAction(hits[n].changed ? "和题库里的比一比…" : "和出过的比一比…", this, [this, n] { compare(n); });
    m->addAction("几分…", this, [this, row] { list->editScore(row); });
    m->addSeparator();
    m->addAction("上移", this, [this, n] { emit moved(n, n - 1); })->setEnabled(n > 0);
    m->addAction("下移", this, [this, n] { emit moved(n, n + 2); })->setEnabled(n + 1 < count);
    m->addSeparator();
    m->addAction("从卷里拿掉", this, [this, n] { emit removed(n); });
    m->popup(list->viewport()->mapToGlobal(at));
}

void PaperPane::show(const QJsonObject &paper) {
    if (paper == shown && list->count()) return;
    shown = paper;
    isFilling = true;
    const auto known = hits;
    hits.clear();
    list->clear();
    double total = 0;
    QListWidgetItem *heading = nullptr;
    for (const QJsonValue e : paper["entries"].toArray()) {
        auto item = new QListWidgetItem(e["title"].toString());
        item->setData(PaperList::Paragraph, e["paragraph"].toInt());
        item->setData(PaperList::On, e["isOn"].toBool());
        if (e["category"].toInt()) {
            const int n = int(hits.size());
            item->setData(PaperList::Number, n);
            item->setData(PaperList::Score, e["score"].toDouble());
            total += e["score"].toDouble();
            hits << known.value(n);
            item->setData(PaperList::Note, hits.last().note);
            item->setFlags(Qt::ItemIsEnabled | Qt::ItemIsDragEnabled);
            if (heading) { auto owns = heading->data(PaperList::Owns).toList(); heading->setData(PaperList::Owns, owns << n); heading->setData(PaperList::Bare, (owns.size() == 1 || heading->data(PaperList::Bare).toBool()) && e["score"].toDouble() <= 0); }
        } else { item->setFlags(Qt::ItemIsEnabled); heading = e["isBig"].toBool() ? nullptr : item; }
        item->setToolTip(item->text());
        list->addItem(item);
    }
    if (hits.isEmpty()) {
        auto item = new QListWidgetItem("还没有试题");
        item->setFlags(Qt::NoItemFlags);
        list->addItem(item);
    }
    list->doItemsLayout();
    isFilling = false;
    sum->setText(QString("共 %1 题").arg(hits.size()) + (total > 0 ? QString("　%1 分").arg(total) : ""));
    if (!hits.isEmpty()) later.start();
}

/// 现在列表里题目的次序和原来的差在哪一道
void PaperPane::drop() {
    QList<int> now;
    for (int i = 0; i < list->count(); ++i) if (const auto n = list->item(i)->data(PaperList::Number); !n.isNull()) now << n.toInt();
    shown = {};
    if (now.size() != hits.size()) return;
    for (int i = 0; i < now.size(); ++i) {
        if (now[i] == i) continue;
        // 后面的提前来了，或者这一道挪到后面去了
        if (now[i] != i + 1) return emit moved(now[i], i);
        const int to = int(now.indexOf(i));
        return emit moved(i, to + 1);
    }
    emit moved(0, 0);
}

void PaperPane::check() {
    later.stop();
    const auto b = bank ? bank() : nullptr;
    if (!b || !harvest || hits.isEmpty()) return;
    auto all = harvest();
    // 只比文字，图不用存进题库
    all.remove("pictures");
    QHash<qint64, int> seen;
    QStringList sources;
    for (const QJsonValue e : shown["entries"].toArray()) if (e["category"].toInt()) sources << e["source"].toString();
    const auto own = name ? name() : QString();
    QList<Hit> next;
    try {
        for (const QJsonValue q : b->collected(all)) {
            Hit hit;
            for (const QJsonValue s : b->similar(q.toObject(), 6)) {
                if (s["level"] == "maybe") continue;
                const bool isSame = s["level"] == "same";
                const auto id = s["id"].toInteger();
                if (auto &to = isSame ? hit.same : hit.like; !to) to = id;
                if (!hit.note.isEmpty()) continue;
                if (const auto it = seen.find(id); isSame && it != seen.end()) { hit.note = hit.where = QString("和第 %1 题一样").arg(*it + 1); continue; }
                if (isSame) seen.insert(id, int(next.size()));
                if (kept.contains(id)) continue;
                for (const QJsonValue p : b->papersWith(id)) {
                    if (p["title"] == own) continue;
                    hit.where = p["title"].toString() + QString(" 第 %1 题").arg(p["number"].toInt());
                    hit.note = (isSame ? "出过：" : "出过很像的：") + hit.where;
                    if (!p["held_on"].toString().isEmpty()) hit.where += "，" + Parts::date(p["held_on"].toString()) + "考过";
                    // 对照看的是提醒的那一道
                    (isSame ? hit.same : hit.like) = id;
                    break;
                }
            }
            // 放进来以后题库里改过，这份里的又和现在的不一样
            bool isChanged = false;
            if (const auto id = b->find(sources.value(next.size()), &isChanged); isChanged && id != hit.same) { hit.changed = id; hit.note = "题库里改过这道题"; hit.where = "题库里现在的"; }
            next << hit;
        }
    } catch (const BankError &e) { return emit said(e.text); }
    if (next.size() != hits.size() || next == hits) return;
    hits = next;
    for (int i = 0; i < list->count(); ++i) if (const auto n = list->item(i)->data(PaperList::Number); !n.isNull()) list->item(i)->setData(PaperList::Note, hits[n.toInt()].note);
    list->doItemsLayout();
}

void PaperPane::swap(int n) {
    check();
    const auto b = bank ? bank() : nullptr;
    if (!b) return emit said("还没有题库，先点左边的“题库”建一个");
    if (n < 0 || n >= hits.size()) return;
    const auto from = hits[n].same ? hits[n].same : hits[n].like;
    if (!from) return emit said("这道题不在题库里，找不到同类的。先用菜单“题库 › 把试题收进题库”收进去");
    Bank::Ids except(gone.begin(), gone.end());
    for (const auto &h : std::as_const(hits)) if (h.same) except << h.same;
    try {
        const auto found = b->substitutes(from, except << from, 1);
        if (found.isEmpty()) return emit said(b->question(from)["knowledge_points"].toArray().isEmpty() ? "这道题还没归到章节，找不到同类的。在题库里给它选一个知识点" : "题库里没有同章节、同题型的别的题了");
        gone << from;
        emit swapped(n, found[0]);
        check();
        emit said(QString("第 %1 题换好了。不满意就再换，⌘Z 换回来").arg(n + 1).replace("⌘Z", QKeySequence(QKeySequence::Undo).toString(QKeySequence::NativeText)));
    } catch (const BankError &e) { emit said(e.text); }
}

void PaperPane::compare(int n) {
    const auto b = bank ? bank() : nullptr;
    if (!b || n < 0 || n >= hits.size() || hits[n].note.isEmpty()) return;
    const auto hit = hits[n];
    const bool isSame = hit.note.startsWith("出过：") || !hit.like;
    const auto other = hit.changed ? hit.changed : isSame ? hit.same : hit.like;
    if (sheet) sheet->close();
    sheet = new QDialog(window());
    sheet->setAttribute(Qt::WA_DeleteOnClose);
    sheet->setObjectName("sheet");
    sheet->setWindowTitle(hit.changed ? "和题库里的比一比" : "和出过的比一比");
    sheet->setStyleSheet(Theme::sheet());
    auto all = Parts::column(sheet);
    auto body = new QWidget;
    auto across = Parts::row(body, 14);
    across->setContentsMargins(16, 14, 16, 14);
    constexpr int Width = 400;
    auto side = [&](const QString &title, QWidget *picture) {
        auto w = new QWidget;
        w->setFixedWidth(Width);
        auto in = Parts::column(w, 0, 6);
        in->addWidget(Parts::label(title, "formTitle"));
        in->addWidget(picture);
        in->addStretch();
        across->addWidget(w);
    };
    try {
        // 这份卷上的题还没存进题库，图直接从文档里拿
        const auto all = harvest();
        auto bare = all;
        bare.remove("pictures");
        const auto mine = b->collected(bare).at(n).toObject();
        auto what = b->sheet(QJsonObject{{"body", mine["body"]}, {"type_id", mine["type_id"]}}, {{"number", n + 1}, {"width", Width / 72.0 * 25.4}});
        what["pictures"] = all["pictures"];
        side("这份卷　第 " + QString::number(n + 1) + " 题", Parts::picture(Parts::text(what)));
        side(hit.where, Parts::sample(*b, b->question(other), Width));
    } catch (const BankError &e) { delete sheet; return emit said(e.text); }
    all->addWidget(body, 1);
    auto foot = Parts::panel("sheetFoot");
    auto line = Parts::row(foot, 8);
    line->setContentsMargins(16, 9, 16, 9);
    line->addWidget(Parts::label(hit.changed ? "放进来以后，题库里改过这道题" : isSame ? "同一道题" : "只换了数字", "caption"), 1);
    auto keep = Parts::button(hit.changed ? "不用改" : "就用它"), change = Parts::button(hit.changed ? "换成题库里的" : "换一题", true);
    keep->setToolTip(hit.changed ? "题库里再改时还会提醒" : "这次不再提醒这一道");
    if (hit.changed) {
        connect(keep, &QToolButton::clicked, this, [this, n, source = Bank::source(b->question(hit.changed))] { sheet->close(); emit settled(n, source); check(); });
        connect(change, &QToolButton::clicked, this, [this, n, id = hit.changed] { sheet->close(); emit swapped(n, id); check(); });
    } else {
        connect(keep, &QToolButton::clicked, this, [this, hit] { for (auto id : {hit.same, hit.like}) if (id) kept << id; sheet->close(); check(); });
        connect(change, &QToolButton::clicked, this, [this, n] { sheet->close(); swap(n); });
    }
    line->addWidget(keep);
    line->addWidget(change);
    all->addWidget(foot);
    sheet->open();
}
