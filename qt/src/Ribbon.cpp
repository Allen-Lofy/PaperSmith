#include "Ribbon.h"
#include "Drawing.h"
#include "Help.h"
#include "Theme.h"
#include <QButtonGroup>
#include <QCheckBox>
#include <QFile>
#include <QHBoxLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QMenu>
#include <QMouseEvent>
#include <QPainter>
#include <QScrollArea>
#include <QScrollBar>
#include <QStackedWidget>
#include <QToolButton>
#include <QWheelEvent>
#include <QWidgetAction>

namespace {
constexpr int barHeight = 84, arrowHeight = 10;
/// 次序和核心里画笔的箭头一致
const QStringList arrowNames{"无箭头", "终点箭头", "两端箭头"};

QJsonObject config(const char *name) {
    QFile f(QString(":/config/%1.json").arg(name));
    return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject();
}
QStringList strings(const QJsonValue &v) { QStringList out; for (const auto &s : v.toArray()) out << s.toString(); return out; }
QString points(double v) { return QString::number(v, 'g', 4); }

template <class Layout> Layout *tight(QWidget *owner, int spacing) {
    auto l = new Layout(owner);
    l->setContentsMargins(0, 0, 0, 0);
    l->setSpacing(spacing);
    return l;
}
QWidget *line() {
    auto w = new QWidget;
    w->setObjectName("line");
    w->setAttribute(Qt::WA_StyledBackground);
    w->setFixedWidth(1);
    return w;
}
/// 大按钮下面留一条放小箭头，没有菜单的空着，几个按钮的字才在一条线上
QWidget *raised(QWidget *button) {
    auto w = new QWidget;
    auto column = tight<QVBoxLayout>(w, 0);
    column->addStretch();
    column->addWidget(button, 0, Qt::AlignHCenter);
    column->addSpacing(arrowHeight);
    column->addStretch();
    return w;
}
QPixmap dot(const QString &color, bool isOn) {
    QPixmap image(36, 36);
    image.setDevicePixelRatio(2);
    image.fill(Qt::transparent);
    QPainter p(&image);
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(isOn ? QPen(Theme::color("accent"), 1.5) : QPen(Qt::NoPen));
    if (isOn) p.drawEllipse(QRectF(1.5, 1.5, 15, 15));
    p.setPen(QPen(Theme::color("line"), color.isEmpty() || QColor(color).lightness() > 235 ? 1 : 0.01));
    p.setBrush(QColor(color));
    p.drawEllipse(QRectF(3.5, 3.5, 11, 11));
    return image;
}

/// 内容比窗口宽时左右滚，不出滚动条
class Strip : public QScrollArea {
public:
    explicit Strip(QWidget *page) {
        setObjectName("ribbonPage");
        setWidget(page);
        setWidgetResizable(true);
        setFrameShape(NoFrame);
        setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    }
protected:
    void wheelEvent(QWheelEvent *e) override {
        const auto d = e->pixelDelta().isNull() ? e->angleDelta() / 4 : e->pixelDelta();
        horizontalScrollBar()->setValue(horizontalScrollBar()->value() - (d.x() ? d.x() : d.y()));
        e->accept();
    }
};

/// 划过去选几行几列的格子
class GridPicker : public QWidget {
public:
    std::function<void(int, int)> pick;
    GridPicker(int rows, int columns) : rows(rows), columns(columns) {
        setMouseTracking(true);
        setFixedSize(columns * cell + 2 * pad, rows * cell + 2 * pad + 22);
    }
protected:
    void mouseMoveEvent(QMouseEvent *e) override { place(e->position()); }
    void leaveEvent(QEvent *) override { at = {}; update(); }
    void mouseReleaseEvent(QMouseEvent *e) override { place(e->position()); if (at.x() && at.y()) pick(at.y(), at.x()); }
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        for (int r = 0; r < rows; ++r) for (int c = 0; c < columns; ++c) {
            const bool isOn = r < at.y() && c < at.x();
            p.setPen(Theme::color(isOn ? "accent" : "line"));
            p.setBrush(Theme::color(isOn ? "accentSoft" : "surface"));
            p.drawRect(pad + c * cell, pad + r * cell, cell - 3, cell - 3);
        }
        p.setPen(Theme::color("inkSoft"));
        p.drawText(QRect(0, height() - 24, width(), 20), Qt::AlignCenter, at.isNull() ? "选择行数和列数" : QString("%1 行 %2 列").arg(at.y()).arg(at.x()));
    }
private:
    static constexpr int cell = 20, pad = 10;
    void place(QPointF p) {
        const QPoint now(int(p.x() - pad) / cell + 1, int(p.y() - pad) / cell + 1);
        at = p.x() < pad || p.y() < pad || now.x() > columns || now.y() > rows ? QPoint() : now;
        update();
    }
    int rows, columns;
    QPoint at;
};
}

/// 条目里可以再放条目的几处
static const auto parts = {"items", "stack", "row", "menu"};
/// 记下里面用到的命令
static void note(const QJsonObject &item, QSet<QString> &ids) {
    ids << item["id"].toString();
    for (auto part : parts) for (const auto &c : item[part].toArray()) note(c.toObject(), ids);
}

Ribbon::Ribbon(State state, Key key, const QJsonObject &home, QWidget *parent) : QWidget(parent), state(std::move(state)), key(std::move(key)), fontConfig(config("fonts")), drawConfig(config("drawing")) {
    setObjectName("ribbon");
    setAttribute(Qt::WA_StyledBackground);
    setFixedHeight(barHeight);
    lineColor = drawConfig["color"].toString();
    lineWidth = drawConfig["width"].toDouble();
    strip = new QWidget;
    strip->setObjectName("tabs");
    auto row = tight<QHBoxLayout>(strip, 2);
    names = new QButtonGroup(this);
    stack = new QStackedWidget;
    tight<QVBoxLayout>(this, 0)->addWidget(stack);

    QSet<QString> placed;
    auto pages = config("ribbon")["tabs"].toArray();
    if (!home.isEmpty()) pages.prepend(home);
    for (const auto &v : std::as_const(pages)) {
        const auto o = v.toObject();
        Tab tab{o["id"].toString(), new QWidget, {}};
        tab.page->setObjectName("ribbonRow");
        auto groups = tight<QHBoxLayout>(tab.page, 0);
        groups->setContentsMargins(6, 0, 6, 0);
        // 整组都还没做的不显示。能用的在前面几页里都有了的页，等有了自己的内容再显示（如绘图页里只有插图能用时）
        const auto page = QJsonObject{{"stack", o["groups"].toArray()}};
        if (!hasKnown(page, placed)) { delete tab.page; continue; }
        // “常用”页里的都是别处也有的，不算已经放过
        if (o != home) note(page, placed);
        for (const auto &g : o["groups"].toArray()) {
            const auto items = g.toObject()["items"].toArray();
            if (std::none_of(items.begin(), items.end(), [this](const auto &i) { return hasKnown(i.toObject()); })) continue;
            groups->addWidget(group(g.toObject(), tab));
            auto l = line();
            l->setFixedHeight(barHeight - 22);
            groups->addWidget(l, 0, Qt::AlignVCenter);
        }
        groups->addStretch(1);
        auto name = new QToolButton;
        name->setText(o["title"].toString());
        name->setCheckable(true);
        name->setFocusPolicy(Qt::TabFocus);
        names->addButton(name, int(all.size()));
        row->addWidget(name);
        stack->addWidget(new Strip(tab.page));
        all.append(tab);
    }
    connect(names, &QButtonGroup::idClicked, this, [this](int i) { show(all[i].id); });
    if (!all.isEmpty()) names->button(0)->setChecked(true);
    repaintIcons();
}

void Ribbon::show(const QString &id) {
    for (int i = 0; i < all.size(); ++i) if (all[i].id == id) { stack->setCurrentIndex(i); names->button(i)->setChecked(true); emit turned(); }
}

void Ribbon::setShown(const QString &id, bool isShown) {
    for (int i = 0; i < all.size(); ++i) if (all[i].id == id) {
        names->button(i)->setVisible(isShown);
        if (!isShown && names->button(i)->isChecked() && i + 1 < all.size()) show(all[i + 1].id);
    }
}

/// 里面有没有已经能用的
bool Ribbon::hasKnown(const QJsonObject &item, const QSet<QString> &except) const {
    if (item.contains("gallery") || item.contains("symbols")) return true;
    if (item.contains("widget")) return QStringList{"modes", "font", "tableGrid", "cellFill", "lineStyle", "brush"}.contains(item["widget"].toString());
    if (const auto id = item["id"].toString(); isKnown(id) && !except.contains(id)) return true;
    for (auto part : parts) for (const auto &c : item[part].toArray()) if (hasKnown(c.toObject(), except)) return true;
    return false;
}

// ---- 各种条目 ----

QWidget *Ribbon::group(const QJsonObject &o, Tab &tab) {
    auto w = new QWidget;
    auto column = tight<QVBoxLayout>(w, 0);
    column->setContentsMargins(5, 5, 5, 4);
    auto items = new QWidget;
    auto row = tight<QHBoxLayout>(items, 2);
    for (const auto &i : o["items"].toArray()) add(i.toObject(), row, tab);
    auto title = new QLabel(o["title"].toString());
    title->setObjectName("groupTitle");
    title->setAlignment(Qt::AlignCenter);
    column->addWidget(items, 1);
    auto foot = tight<QHBoxLayout>(nullptr, 2);
    foot->addStretch();
    foot->addWidget(title);
    // 组名旁边的小按钮打开这一组的完整设置
    if (const auto id = o["launcher"].toString(); isKnown(id)) {
        auto b = new QToolButton;
        b->setProperty("look", "icon");
        b->setFocusPolicy(Qt::NoFocus);
        b->setIconSize({9, 9});
        b->setFixedSize(13, 12);
        b->setToolTip("打开" + o["title"].toString() + "设置");
        b->setAccessibleName(o["title"].toString() + "设置");
        icons[b] = "launcher";
        tab.items.append({b, id});
        connect(b, &QToolButton::clicked, this, [this, id] { emit triggered(id); });
        foot->addWidget(b);
    }
    foot->addStretch();
    column->addLayout(foot);
    return w;
}

void Ribbon::add(const QJsonObject &item, QBoxLayout *row, Tab &tab) {
    if (item.contains("stack")) {
        auto w = new QWidget;
        auto column = tight<QVBoxLayout>(w, 0);
        column->addStretch();
        for (const auto &v : item["stack"].toArray()) {
            const auto child = v.toObject();
            if (!child.contains("row")) { column->addWidget(command(child, Small, tab)); continue; }
            auto cells = new QWidget;
            auto inner = tight<QHBoxLayout>(cells, 1);
            for (const auto &c : child["row"].toArray()) inner->addWidget(command(c.toObject(), Icon, tab));
            inner->addStretch();
            column->addWidget(cells);
        }
        column->addStretch();
        row->addWidget(w);
    } else if (item.contains("widget")) {
        if (auto w = widget(item["widget"].toString(), item, tab)) {
            if (qobject_cast<QToolButton *>(w)) row->addWidget(raised(w)); else row->addWidget(w, 0, Qt::AlignVCenter);
        }
    } else if (item.contains("gallery")) {
        QVector<QPair<QString, QString>> entries;
        for (const QJsonValue v : item["gallery"].toArray()) entries.append({v["title"].toString(), v["text"].toString()});
        row->addWidget(gallery(entries, item["rows"].toInt(2)));
    } else if (item.contains("symbols")) {
        QVector<QPair<QString, QString>> entries;
        for (const auto &s : strings(item["symbols"])) entries.append({"\\" + s, "$\\" + s + " $"});
        row->addWidget(gallery(entries, item["rows"].toInt(2)));
    } else row->addWidget(command(item, Large, tab));
}

void Ribbon::explain(QAbstractButton *b, const QString &title, const QString &id) {
    const auto shortcut = isKnown(id) ? key(id) : QString(), about = Help::say(id);
    notes[b] = title + (shortcut.isEmpty() ? "" : "　" + shortcut) + (about.isEmpty() ? "" : "\n" + about);
    b->setToolTip(notes[b]);
}

QWidget *Ribbon::command(const QJsonObject &item, Look look, Tab &tab) {
    const auto id = item["id"].toString(), title = item["title"].toString();
    const auto entries = item["menu"].toArray();
    const bool isReady = isKnown(id), hasMenu = look == Large && std::any_of(entries.begin(), entries.end(), [this](const auto &v) { return isKnown(v.toObject()["id"].toString()); });
    auto b = new QToolButton;
    b->setText(title);
    b->setFocusPolicy(Qt::NoFocus);
    b->setAccessibleName(title);
    b->setProperty("look", look == Large ? "large" : look == Small ? "small" : "icon");
    b->setToolButtonStyle(look == Large ? Qt::ToolButtonTextUnderIcon : look == Small ? Qt::ToolButtonTextBesideIcon : Qt::ToolButtonIconOnly);
    b->setIconSize(look == Large ? QSize(17, 17) : look == Small ? QSize(12, 12) : QSize(14, 14));
    icons[b] = item["icon"].toString();
    if (isReady || hasMenu) explain(b, title, id); else b->setToolTip(title + "　还没有做");
    if (look == Large) b->setMinimumSize(std::max(44, b->fontMetrics().horizontalAdvance(title) + 6), 42); else if (look == Icon) b->setFixedSize(25, 23); else b->setFixedHeight(18);
    if (isReady) {
        b->setCheckable(true);
        tab.items.append({b, id});
        connect(b, &QToolButton::clicked, this, [this, id] { emit triggered(id); });
    } else {
        b->setEnabled(false);
        // 只有菜单的按钮，跟着菜单里第一条命令变灰
        for (const QJsonValue v : item["menu"].toArray()) if (hasMenu && isKnown(v["id"].toString())) { tab.items.append({b, v["id"].toString()}); break; }
    }
    if (look != Large) return b;

    if (!hasMenu) return raised(b);

    // 下面的小箭头打开菜单；按钮本身没有动作时，点哪里都打开菜单
    auto w = new QWidget;
    w->setSizePolicy(QSizePolicy::Maximum, QSizePolicy::Preferred);
    auto column = tight<QVBoxLayout>(w, 0);
    auto arrow = new QToolButton;
    arrow->setFocusPolicy(Qt::NoFocus);
    arrow->setProperty("look", "arrow");
    arrow->setIconSize({9, 9});
    arrow->setFixedHeight(arrowHeight);
    arrow->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
    arrow->setAccessibleName(title + "的更多选项");
    icons[arrow] = "chevron.down";
    auto m = menu(item["menu"].toArray());
    auto open = [w, m] { m->popup(w->mapToGlobal(QPoint(0, w->height()))); };
    connect(arrow, &QToolButton::clicked, w, open);
    if (!isReady) connect(b, &QToolButton::clicked, w, open);
    column->addStretch();
    column->addWidget(b, 0, Qt::AlignHCenter);
    column->addWidget(arrow);
    column->addStretch();
    return w;
}

QMenu *Ribbon::menu(const QJsonArray &entries) {
    auto m = new QMenu(this);
    QVector<QPair<QAction *, QString>> items;
    for (const QJsonValue v : entries) {
        const auto id = v["id"].toString();
        if (id.isEmpty()) { m->addSeparator(); continue; }
        if (!isKnown(id)) continue;
        auto a = m->addAction(v["title"].toString());
        a->setCheckable(true);
        connect(a, &QAction::triggered, this, [this, id] { emit triggered(id); });
        items.append({a, id});
    }
    m->setSeparatorsCollapsible(true);
    connect(m, &QMenu::aboutToShow, this, [this, items] { for (const auto &[a, id] : items) { const int s = state(id); a->setChecked(s & EDU_ON); a->setEnabled(s & EDU_ENABLED); } });
    return m;
}

QWidget *Ribbon::gallery(const QVector<QPair<QString, QString>> &entries, int rows) {
    auto w = new QWidget;
    auto cells = tight<QGridLayout>(w, 1);
    const int columns = int(entries.size() + rows - 1) / rows;
    const bool isSymbol = entries.size() && entries[0].first.startsWith('\\');
    for (int i = 0; i < entries.size(); ++i) {
        auto b = new QToolButton;
        b->setFocusPolicy(Qt::NoFocus);
        b->setProperty("look", "icon");
        b->setToolTip(entries[i].first + (isSymbol ? "" : [&] { const auto k = key("template." + entries[i].first); return k.isEmpty() ? k : "　" + k; }()));
        b->setAccessibleName(entries[i].first);
        b->setFixedSize(isSymbol ? QSize(26, 26) : rows == 1 ? QSize(60, 54) : QSize(38, 26));
        b->setIconSize(b->size() - QSize(6, 4));
        snippets[b] = entries[i].second;
        connect(b, &QToolButton::clicked, this, [this, markup = entries[i].second] { emit insertion(markup); });
        cells->addWidget(b, i / columns, i % columns);
    }
    return w;
}

// ---- 特别的控件 ----

QWidget *Ribbon::widget(const QString &name, const QJsonObject &item, Tab &tab) {
    if (name == "modes") return modes(tab);
    if (name == "font") return fonts(item, tab);
    if (name == "brush") return brush();
    const auto table = drawConfig["table"].toObject();
    if (name == "tableGrid") {
        gridMenu = new QMenu(this);
        auto picker = new GridPicker(table["rows"].toInt(8), table["columns"].toInt(10));
        auto a = new QWidgetAction(gridMenu);
        a->setDefaultWidget(picker);
        gridMenu->addAction(a);
        picker->pick = [this](int rows, int columns) { gridMenu->close(); emit picked("table.insert", QString("%1 %2%3").arg(rows).arg(columns).arg(isSmallTable ? " small" : "")); };
        // 从小表格打开的只管这一次
        connect(gridMenu, &QMenu::aboutToHide, this, [this] { QMetaObject::invokeMethod(this, [this] { isSmallTable = false; }, Qt::QueuedConnection); });
        return grid = choice("新建表格", "tablecells", gridMenu);
    }
    if (name == "cellFill") {
        auto b = choice("背景色", "paintbrush", swatches(strings(table["fills"]), "去掉底色", [this](const QString &c) { emit picked("table.fill", c); }));
        tab.items.append({b, "table.split"});
        return b;
    }
    if (name == "lineStyle") {
        // 接下来画的表格线
        auto tell = [this] {
            const bool isStandard = lineColor == drawConfig["color"].toString() && lineWidth == drawConfig["width"].toDouble();
            emit picked("table.line", isStandard ? "" : lineColor + " " + QString::number(lineWidth));
        };
        auto m = swatches(strings(drawConfig["colors"]), {}, [this, tell](const QString &c) { lineColor = c; tell(); });
        m->addSeparator();
        for (const auto &v : drawConfig["widths"].toArray()) {
            auto a = m->addAction(points(v.toDouble()) + " 毫米");
            a->setCheckable(true);
            connect(a, &QAction::triggered, this, [this, tell, v] { lineWidth = v.toDouble(); tell(); });
            connect(m, &QMenu::aboutToShow, a, [this, a, v] { a->setChecked(lineWidth == v.toDouble()); });
        }
        return choice("线条", "slider.horizontal.3", m);
    }
    return nullptr;
}

/// 点一下就打开菜单的大按钮
QToolButton *Ribbon::choice(const QString &title, const QString &icon, QMenu *menu) {
    auto b = new QToolButton;
    b->setText(title);
    b->setToolTip(title);
    b->setFocusPolicy(Qt::NoFocus);
    b->setProperty("look", "large");
    b->setToolButtonStyle(Qt::ToolButtonTextUnderIcon);
    b->setIconSize({17, 17});
    b->setMinimumSize(44, 42);
    icons[b] = icon;
    connect(b, &QToolButton::clicked, b, [b, menu] { menu->popup(b->mapToGlobal(QPoint(0, b->height()))); });
    return b;
}

QMenu *Ribbon::swatches(const QStringList &list, const QString &none, std::function<void(QString)> pick) {
    auto m = new QMenu(this);
    auto w = new QWidget;
    auto row = tight<QHBoxLayout>(w, 2);
    row->setContentsMargins(8, 6, 8, 6);
    for (const auto &c : list) {
        auto b = new QToolButton;
        b->setProperty("look", "icon");
        b->setFixedSize(24, 24);
        b->setIconSize({18, 18});
        b->setIcon(dot(c, false));
        b->setToolTip(c);
        connect(b, &QToolButton::clicked, m, [m, pick, c] { m->close(); pick(c); });
        row->addWidget(b);
    }
    auto a = new QWidgetAction(m);
    a->setDefaultWidget(w);
    m->addAction(a);
    if (!none.isEmpty()) connect(m->addAction(none), &QAction::triggered, m, [pick] { pick({}); });
    return m;
}

/// 输入模式。数学用辅助色，和纸面上的样子一致
QWidget *Ribbon::modes(Tab &tab) {
    auto w = new QWidget;
    auto column = tight<QVBoxLayout>(w, 5);
    auto group = new QWidget;
    group->setObjectName("group");
    group->setAttribute(Qt::WA_StyledBackground);
    auto row = tight<QHBoxLayout>(group, 0);
    row->setContentsMargins(1, 1, 1, 1);
    for (auto [id, title] : {std::pair{"mode.normal", "常规"}, {"mode.math", "数学"}}) {
        auto b = new QToolButton;
        b->setText(title);
        b->setCheckable(true);
        b->setFocusPolicy(Qt::NoFocus);
        b->setProperty("mode", id);
        b->setToolTip(QString(title) + "　" + key(id));
        row->addWidget(b);
        tab.items.append({b, id});
        connect(b, &QToolButton::clicked, this, [this, id = QString(id)] { emit triggered(id); });
    }
    auto aid = new QCheckBox("数学显示辅助色");
    aid->setFocusPolicy(Qt::NoFocus);
    aid->setToolTip("只是屏幕提示，打印和 PDF 仍用实际颜色");
    tab.items.append({aid, "view.aid"});
    connect(aid, &QCheckBox::clicked, this, [this] { emit triggered("view.aid"); });
    column->addWidget(group, 0, Qt::AlignHCenter);
    column->addWidget(aid, 0, Qt::AlignLeft);
    return w;
}

/// 写着现在的值、点开有菜单的小框
QToolButton *Ribbon::field(int width, const QString &tip) {
    auto b = new QToolButton;
    b->setProperty("look", "field");
    b->setFocusPolicy(Qt::NoFocus);
    b->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
    b->setLayoutDirection(Qt::RightToLeft);
    b->setIconSize({9, 9});
    b->setFixedSize(width, 22);
    b->setToolTip(tip);
    b->setAccessibleName(tip);
    icons[b] = "chevron.down";
    return b;
}

/// 线条颜色、粗细、线型、箭头和填充。选中了图形就改图形，没有选就设定接下来画的样子（EE 也是这样）
QWidget *Ribbon::brush() {
    auto w = new QWidget;
    auto row = tight<QHBoxLayout>(w, 4);
    auto left = tight<QVBoxLayout>(nullptr, 4);
    auto top = tight<QHBoxLayout>(nullptr, 1), bottom = tight<QHBoxLayout>(nullptr, 4);
    for (const auto &c : strings(drawConfig["colors"])) {
        auto b = new QToolButton;
        b->setProperty("look", "icon");
        b->setFocusPolicy(Qt::NoFocus);
        b->setFixedSize(18, 22);
        b->setIconSize({16, 16});
        b->setToolTip("线条颜色 " + c);
        connect(b, &QToolButton::clicked, this, [this, c] { emit picked("brush.color", c); });
        inks.append({b, c});
        top->addWidget(b);
    }
    top->addStretch(1);
    auto open = [](QToolButton *b, QMenu *m) { connect(b, &QToolButton::clicked, b, [b, m] { m->popup(b->mapToGlobal(QPoint(0, b->height()))); }); };
    auto widths = new QMenu(this), dashes = new QMenu(this), ends = new QMenu(this);
    for (const auto &v : drawConfig["widths"].toArray()) connect(widths->addAction(points(v.toDouble()) + " 毫米"), &QAction::triggered, this, [this, v] { emit picked("brush.width", QString::number(v.toDouble())); });
    const auto kinds = drawConfig["dashes"].toArray();
    for (int i = 0; i < kinds.size(); ++i) connect(dashes->addAction(kinds[i]["title"].toString()), &QAction::triggered, this, [this, i] { emit picked("brush.dash", QString::number(i)); });
    for (int i = 0; i < arrowNames.size(); ++i) connect(ends->addAction(arrowNames[i]), &QAction::triggered, this, [this, i] { emit picked("brush.arrows", QString::number(i)); });
    open(thick = field(76, "线条粗细"), widths);
    open(dash = field(62, "线型"), dashes);
    open(arrows = field(74, "箭头"), ends);
    for (auto b : {thick, dash, arrows}) bottom->addWidget(b);
    left->addLayout(top);
    left->addLayout(bottom);
    row->addLayout(left);
    auto fills = swatches(strings(drawConfig["fills"]), "不填充", [this](const QString &c) { emit picked("brush.fill", c); });
    fills->addSeparator();
    for (const auto &[name, title] : {std::pair{"hatch", "斜线"}, {"backHatch", "反斜线"}, {"cross", "交叉线"}})
        connect(fills->addAction(title), &QAction::triggered, this, [this, name = QString(name)] { emit picked("brush.fill", drawConfig["color"].toString() + " " + name); });
    row->addWidget(choice("填充", "drop.halffull", fills));
    return w;
}

/// 选中一部分文字时改这些字，否则改整段
QWidget *Ribbon::fonts(const QJsonObject &item, Tab &tab) {
    auto w = new QWidget;
    auto column = tight<QVBoxLayout>(w, 4);
    auto top = tight<QHBoxLayout>(nullptr, 4);
    top->addWidget(family = field(92, "中文字体"));
    top->addWidget(size = field(58, "字号"));
    top->addStretch();
    auto families = new QMenu(this), sizes = new QMenu(this);
    for (const QJsonValue v : fontConfig["families"].toArray()) connect(families->addAction(v["title"].toString()), &QAction::triggered, this, [this, n = v["name"].toString()] { emit picked("text.font", n); });
    for (const QJsonValue v : fontConfig["sizes"].toArray()) connect(sizes->addAction(QString("%1（%2 磅）").arg(v["title"].toString(), points(v["points"].toDouble()))), &QAction::triggered, this, [this, n = v["points"].toDouble()] { emit picked("text.size", QString::number(n)); });
    for (auto [b, m] : {std::pair{family, families}, {size, sizes}}) connect(b, &QToolButton::clicked, b, [b, m] { m->popup(b->mapToGlobal(QPoint(0, b->height()))); });
    column->addLayout(top);

    auto bottom = tight<QHBoxLayout>(nullptr, 1);
    for (const auto &v : item["row"].toArray()) bottom->addWidget(command(v.toObject(), Icon, tab));
    bottom->addSpacing(5);
    for (const auto &c : strings(fontConfig["colors"])) {
        auto b = new QToolButton;
        b->setProperty("look", "icon");
        b->setFocusPolicy(Qt::NoFocus);
        b->setFixedSize(17, 22);
        b->setIconSize({16, 16});
        b->setToolTip("文字颜色 " + c);
        connect(b, &QToolButton::clicked, this, [this, c] { emit picked("text.color", c); });
        colors.append({b, c});
        bottom->addWidget(b);
    }
    column->addLayout(bottom);
    return w;
}

void Ribbon::askTable(bool isSmall) {
    if (!grid) return;
    for (const auto &t : all) if (t.page->isAncestorOf(grid)) show(t.id);
    isSmallTable = isSmall;
    gridMenu->popup(grid->mapToGlobal(QPoint(0, grid->height())));
}

// ---- 更新 ----

void Ribbon::refresh(Core *core) {
    if (all.isEmpty() || !core) return;
    const auto &tab = all[stack->currentIndex()];
    for (const auto &[b, id] : tab.items) {
        const int s = state(id);
        b->setChecked(b->isCheckable() && (s & EDU_ON));
        b->setEnabled(s & EDU_ENABLED);
        if (const auto note = notes.constFind(b); note != notes.constEnd()) {
            const auto reason = s & EDU_ENABLED || !why ? QString() : why(id);
            b->setToolTip(reason.isEmpty() ? *note : *note + "\n现在点不了：" + reason);
        }
    }
    auto mark = [](const QVector<QPair<QToolButton *, QString>> &dots, const QString &color) {
        for (const auto &[b, c] : dots) {
            const bool isOn = QColor(c) == QColor(color);
            if (b->property("isOn") == isOn) continue;
            b->setProperty("isOn", isOn);
            b->setIcon(dot(c, isOn));
        }
    };
    if (thick && tab.page->isAncestorOf(thick)) {
        const auto pen = QJsonDocument::fromJson(core->query("drawing"))["pen"].toObject();
        mark(inks, pen["color"].toString());
        thick->setText(points(pen["width"].toDouble()) + " 毫米");
        dash->setText(pen.contains("dash") ? drawConfig["dashes"][pen["dash"].toInt()]["title"].toString() : "线型");
        arrows->setText(arrowNames.value(pen["arrows"].toInt()));
    }
    if (!family || !tab.page->isAncestorOf(family)) return;
    const auto look = QJsonDocument::fromJson(core->query("look")).object();
    const auto name = look["font"].toString();
    QString title = name.isEmpty() ? "多种字体" : name, points_ = look.contains("size") ? points(look["size"].toDouble()) : "多种";
    for (const QJsonValue v : fontConfig["families"].toArray()) if (v["name"].toString() == name) title = v["title"].toString();
    for (const QJsonValue v : fontConfig["sizes"].toArray()) if (look.contains("size") && std::abs(v["points"].toDouble() - look["size"].toDouble()) < 0.01) points_ = v["title"].toString();
    family->setText(title);
    size->setText(points_);
    mark(colors, look["color"].toString());
}

void Ribbon::repaintIcons() {
    for (auto it = icons.begin(); it != icons.end(); ++it) it.key()->setIcon(Theme::icon("ribbon/" + it.value()));
    const double ratio = 2;
    for (auto it = snippets.begin(); it != snippets.end(); ++it) {
        QSizeF size;
        const auto drawing = Core::snippet(it.value(), 13, Theme::color("ink").name(), &size);
        const QSize room = it.key()->iconSize();
        QPixmap image(room * ratio);
        image.setDevicePixelRatio(ratio);
        image.fill(Qt::transparent);
        QPainter p(&image);
        p.setRenderHints(QPainter::Antialiasing | QPainter::TextAntialiasing);
        const double fit = std::min({1.0, room.width() / size.width(), room.height() / size.height()});
        p.translate((room.width() - size.width() * fit) / 2, (room.height() - size.height() * fit) / 2);
        p.scale(fit, fit);
        play(drawing, p);
        p.end();
        it.key()->setIcon(image);
    }
    for (const auto &list : {colors, inks}) for (const auto &[b, c] : list) b->setProperty("isOn", QVariant());
}
