#include "Side.h"
#include "Drawing.h"
#include "FormView.h"
#include "Theme.h"
#include <QButtonGroup>
#include <QFile>
#include <QHBoxLayout>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLabel>
#include <QPainter>
#include <QScrollArea>
#include <QStackedWidget>
#include <QStyledItemDelegate>
#include <QToolButton>
#include <QVBoxLayout>

static QScrollArea *scrolling(QWidget *page) {
    auto area = new QScrollArea;
    area->setWidget(page);
    area->setWidgetResizable(true);
    area->setFrameShape(QFrame::NoFrame);
    area->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    return area;
}

// ---- 页签 ----

TabPane::TabPane(int width, QWidget *parent) : QWidget(parent) {
    setObjectName("pane");
    setAttribute(Qt::WA_StyledBackground);
    setFixedWidth(width);
    auto column = new QVBoxLayout(this);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    auto bar = new QWidget;
    bar->setObjectName("paneTabs");
    bar->setAttribute(Qt::WA_StyledBackground);
    strip = new QHBoxLayout(bar);
    strip->setContentsMargins(6, 4, 6, 4);
    strip->setSpacing(2);
    names = new QButtonGroup(this);
    stack = new QStackedWidget;
    column->addWidget(bar);
    column->addWidget(stack, 1);
    connect(names, &QButtonGroup::idClicked, this, &TabPane::turn);
}
void TabPane::add(const QString &name, QWidget *page) {
    auto b = new QToolButton;
    b->setText(name);
    b->setCheckable(true);
    b->setFocusPolicy(Qt::TabFocus);
    b->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
    names->addButton(b, stack->count());
    strip->addWidget(b);
    stack->addWidget(page);
    if (stack->count() == 1) b->setChecked(true);
}
int TabPane::current() const { return stack->currentIndex(); }
void TabPane::turn(int page) { stack->setCurrentIndex(page); names->button(page)->setChecked(true); emit turned(page); }

// ---- 导航 ----

namespace {
enum { Depth = Qt::UserRole, Category, Big, On, Paragraph };
class OutlineDelegate : public QStyledItemDelegate {
    using QStyledItemDelegate::QStyledItemDelegate;
    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &) const override { return {0, 24}; }
    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        const bool isOn = index.data(On).toBool(), isBig = index.data(Big).toBool();
        const int category = index.data(Category).toInt();
        QRectF r = QRectF(option.rect).adjusted(6, 1, -6, -1);
        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        if (isOn || option.state & QStyle::State_MouseOver) { p->setPen(Qt::NoPen); p->setBrush(Theme::color(isOn ? "accentSoft" : "hover")); p->drawRoundedRect(r, 5, 5); }
        r.adjust(8 + index.data(Depth).toInt() * 13, 0, -6, 0);
        if (category) { p->setPen(Qt::NoPen); p->setBrush(Theme::color("class" + QString::number(category))); p->drawEllipse(QPointF(r.x() + 3.5, r.center().y()), 3.5, 3.5); r.adjust(13, 0, 0, 0); }
        auto font = option.font;
        font.setPixelSize(12);
        font.setWeight(isBig ? QFont::DemiBold : category ? QFont::Normal : QFont::Medium);
        p->setFont(font);
        p->setPen(Theme::color(isOn ? "accent" : "ink"));
        p->drawText(r, Qt::AlignVCenter, QFontMetricsF(font).elidedText(index.data().toString(), Qt::ElideRight, r.width()));
        p->restore();
    }
};
}

OutlineList::OutlineList(QWidget *parent) : QWidget(parent) {
    auto column = new QVBoxLayout(this);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    list = new QListWidget;
    list->setItemDelegate(new OutlineDelegate(list));
    list->setFocusPolicy(Qt::NoFocus);
    list->setMouseTracking(true);
    list->setUniformItemSizes(true);
    list->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    connect(list, &QListWidget::itemClicked, this, [this](QListWidgetItem *i) { emit picked(i->data(::Paragraph).toInt()); });
    auto bar = new QWidget;
    bar->setObjectName("paneFoot");
    bar->setAttribute(Qt::WA_StyledBackground);
    filters = new QHBoxLayout(bar);
    filters->setContentsMargins(6, 3, 6, 3);
    column->addWidget(list, 1);
    column->addWidget(bar);
}
void OutlineList::show(const QJsonObject &outline) {
    if (outline == shown) return;
    shown = outline;
    const auto entries = outline["entries"].toArray();
    while (list->count() > entries.size()) delete list->takeItem(list->count() - 1);
    for (int i = 0; i < entries.size(); ++i) {
        const QJsonValue e = entries[i];
        if (i == list->count()) list->addItem(new QListWidgetItem);
        auto item = list->item(i);
        item->setText(e["title"].toString());
        item->setData(Depth, e["depth"].toInt());
        item->setData(Category, e["category"].toInt());
        item->setData(Big, e["isBig"].toBool());
        item->setData(On, e["isOn"].toBool());
        item->setData(::Paragraph, e["paragraph"].toInt());
        if (e["isOn"].toBool()) list->scrollToItem(item);
    }
    const auto names = outline["names"].toArray(), isShown = outline["shown"].toArray();
    if (!filters->count()) {
        for (int i = 0; i < names.size(); ++i) {
            auto b = new QToolButton;
            b->setText(names[i].toString().left(2));
            b->setCheckable(true);
            b->setIconSize({9, 9});
            b->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
            connect(b, &QToolButton::clicked, this, [this, i] { emit toggled(i + 1); });
            filters->addWidget(b);
        }
        filters->addStretch();
    }
    for (int i = 0; i < names.size(); ++i) {
        auto b = static_cast<QToolButton *>(filters->itemAt(i)->widget());
        QPixmap dot(18, 18);
        dot.setDevicePixelRatio(2);
        dot.fill(Qt::transparent);
        QPainter p(&dot);
        p.setRenderHint(QPainter::Antialiasing);
        p.setOpacity(isShown[i].toBool() ? 1 : 0.3);
        p.setPen(Qt::NoPen);
        p.setBrush(Theme::color("class" + QString::number(i + 1)));
        p.drawEllipse(QRectF(1, 1, 7, 7));
        p.end();
        b->setIcon(dot);
        b->setChecked(isShown[i].toBool());
        b->setToolTip((isShown[i].toBool() ? "从导航里隐藏" : "在导航里显示") + names[i].toString());
    }
}

// ---- 右侧栏 ----

static const char *const formNames[] = {"paragraph", "document", "template"};

SidePane::SidePane(QWidget *parent) : TabPane(262, parent) {
    const QString names[] = {"段落", "整卷", "模板"};
    for (int i = 0; i < 3; ++i) {
        forms[i] = new FormView(formNames[i]);
        connect(forms[i], &FormView::changed, this, [this, i](const QString &id, const QString &value) { emit changed(formNames[i], id, value); });
        add(names[i], scrolling(forms[i]));
    }
    favorites = new QWidget;
    favorites->setLayout(new QVBoxLayout);
    favorites->layout()->setContentsMargins(10, 8, 10, 10);
    favorites->layout()->setSpacing(5);
    add("收藏", scrolling(favorites));
}
void SidePane::refresh(Core *core) {
    if (!core || !isVisible()) return;
    if (current() < 3) forms[current()]->update(core, QJsonDocument::fromJson(core->query(QByteArray("form.") + formNames[current()]))["groups"].toArray());
    else if (!favorites->layout()->count()) fillFavorites();
}
void SidePane::repaint() {
    for (auto f : forms) f->repaint();
    while (auto item = favorites->layout()->takeAt(0)) { delete item->widget(); delete item; }
}
/// 常用公式，点一下插到光标处。内容在 library.json
void SidePane::fillFavorites() {
    auto column = static_cast<QVBoxLayout *>(favorites->layout());
    QFile f(":/config/library.json");
    if (!f.open(QFile::ReadOnly)) return;
    const double ratio = devicePixelRatioF();
    for (const QJsonValue group : QJsonDocument::fromJson(f.readAll())["favorites"].toArray()) {
        auto title = new QLabel(group["title"].toString());
        title->setObjectName("formTitle");
        column->addWidget(title);
        for (const QJsonValue v : group["items"].toArray()) {
            const auto markup = v.toString();
            QSizeF size;
            const auto drawing = Core::snippet(markup, 14, Theme::color("ink").name(), &size);
            const double k = std::min({1.0, 224 / size.width(), 60 / size.height()});
            QPixmap image((size * k * ratio).toSize() + QSize(2, 2));
            image.fill(Qt::transparent);
            QPainter p(&image);
            p.scale(k * ratio, k * ratio);
            play(drawing, p);
            p.end();
            image.setDevicePixelRatio(ratio);
            auto b = new QToolButton;
            b->setIcon(image);
            b->setIconSize((size * k).toSize() + QSize(2, 2));
            b->setProperty("look", "tile");
            b->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
            b->setAccessibleName(markup);
            b->setToolTip("插入到光标处");
            connect(b, &QToolButton::clicked, this, [this, markup] { emit insertion(markup); });
            column->addWidget(b);
        }
    }
    column->addStretch();
}
