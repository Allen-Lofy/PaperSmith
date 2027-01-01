#include "SearchBar.h"
#include "Theme.h"
#include <QHBoxLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMenu>
#include <QPainter>
#include <QStyledItemDelegate>
#include <QToolButton>

namespace {
enum { Item = Qt::UserRole };
/// 一处：第几段、前文、命中、换成什么、后文
class FoundDelegate : public QStyledItemDelegate {
public:
    explicit FoundDelegate(const SearchBar *bar) : QStyledItemDelegate(const_cast<SearchBar *>(bar)), bar(bar) {}
    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &) const override { return {0, 25}; }
    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        const auto o = index.data(Item).toJsonObject();
        const QRectF r = QRectF(option.rect).adjusted(2, 1, -2, -1);
        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        if (option.state & (QStyle::State_Selected | QStyle::State_MouseOver)) { p->setPen(Qt::NoPen); p->setBrush(Theme::color(option.state & QStyle::State_Selected ? "accentSoft" : "hover")); p->drawRoundedRect(r, 4, 4); }
        auto font = option.font;
        font.setPixelSize(12);
        double x = r.x() + 34;
        auto put = [&](const QString &text, const char *color, bool isBold, bool isStruck) {
            font.setBold(isBold); font.setStrikeOut(isStruck);
            p->setFont(font);
            p->setPen(Theme::color(color));
            const QFontMetricsF m(font);
            const auto shown = m.elidedText(text, Qt::ElideRight, std::max(0.0, r.right() - 4 - x));
            p->drawText(QPointF(x, r.center().y() + m.ascent() / 2 - 1), shown);
            x += m.horizontalAdvance(shown);
        };
        p->setFont(font);
        p->setPen(Theme::color("inkSoft"));
        p->drawText(QRectF(r.x(), r.y(), 28, r.height()), Qt::AlignVCenter | Qt::AlignRight, o["paragraph"].toVariant().toString());
        const bool isNew = bar->showsReplace && o["new"].isString();
        if (o["isInner"].toBool()) put(o["isFixed"].toBool() ? "图（只能找） " : "图 ", "inkSoft", false, false);
        put(o["before"].toString(), "inkSoft", false, false);
        put(o["text"].toString(), isNew ? "redPen" : "accent", true, isNew);
        if (isNew) put(o["new"].toString(), "accent", true, false);
        put(o["after"].toString(), "inkSoft", false, false);
        p->restore();
    }
private:
    const SearchBar *bar;
};
}

SearchBar::SearchBar(QWidget *parent) : QWidget(parent) {
    setObjectName("search");
    setAttribute(Qt::WA_StyledBackground);
    setFixedWidth(410);
    parent->installEventFilter(this);
    auto column = new QVBoxLayout(this);
    column->setContentsMargins(11, 10, 11, 10);
    column->setSpacing(7);
    auto line = [&] { auto l = new QHBoxLayout; l->setSpacing(5); column->addLayout(l); return l; };
    auto button = [&](const QString &text, const QString &help, auto &&press) {
        auto b = new QToolButton;
        b->setText(text);
        b->setToolTip(help);
        b->setFocusPolicy(Qt::TabFocus);
        connect(b, &QToolButton::clicked, this, press);
        return b;
    };
    auto run = [this](const char *id) { return [this, id] { emit triggered(id); }; };

    auto first = line();
    pattern = new QLineEdit;
    pattern->setPlaceholderText("查找");
    pattern->setAccessibleName("查找");
    connect(pattern, &QLineEdit::textEdited, this, [this](const QString &t) { send("pattern", t); });
    auto star = button("收藏", "常用写法和收藏", [this] { showPresets(); });
    auto close = button("关闭", "Esc", run("search.close"));
    first->addWidget(pattern, 1); first->addWidget(star); first->addWidget(close);

    second = new QWidget;
    auto replace = new QHBoxLayout(second);
    replace->setContentsMargins(0, 0, 0, 0);
    replace->setSpacing(5);
    replacement = new QLineEdit;
    replacement->setPlaceholderText("替换为");
    replacement->setAccessibleName("替换为");
    connect(replacement, &QLineEdit::textEdited, this, [this](const QString &t) { send("replacement", t); });
    replace->addWidget(replacement, 1);
    replace->addWidget(button("替换", "换掉这一处，跳到下一处", run("search.replaceOne")));
    replace->addWidget(button("全部", "全部替换，可以撤销", run("search.replaceAll")));
    column->addWidget(second);

    auto chips = line();
    const std::tuple<const char *, const char *, const char *> all_[] = {
        {"正则", "isRegex", "正则表达式。\\p 段首，\\x08 公式，替换里 \\1 是第一个括号，$\\frac{\\1}{\\2}$ 写成公式"},
        {"几个词", "isWordList", "一次找几个词，用空格或顿号隔开。替换时写一样多的词就一一对应，只写一个就都换成它"},
        {"Aa", "matchesCase", "区分大小写"}, {"全字", "wholeWord", "英文整个单词才算"}, {"全半角", "matchesWidth", "区分全角和半角"},
    };
    for (const auto &[title, key, help] : all_) {
        const QByteArray name = key;
        auto b = button(title, help, [this, name](bool on) {
            auto q = data["query"].toObject();
            q[name] = on;
            if (on && name == "isRegex") q["isWordList"] = false;
            if (on && name == "isWordList") q["isRegex"] = false;
            emit changed("search.query", QJsonDocument(q).toJson(QJsonDocument::Compact));
        });
        b->setCheckable(true);
        options.append({b, name});
        chips->addWidget(b);
    }
    scope = button("限定范围", "只在选中的内容里找；没有选中时只在这道题里找", [this] { emit changed("search.scope", ""); });
    scope->setCheckable(true);
    chips->addWidget(scope);
    chips->addStretch();

    auto foot = line();
    more = button("替换…", "", [this] { begin(!showsReplace); });
    all = button("列出全部", "", [this] { list->setVisible(list->isHidden()); refresh(shown); });
    summary = new QLabel;
    foot->addWidget(more); foot->addWidget(all); foot->addStretch(); foot->addWidget(summary);
    foot->addWidget(button("上一处", "", run("edit.findPrevious"))); foot->addWidget(button("下一处", "", run("edit.findNext")));

    list = new QListWidget;
    list->setItemDelegate(new FoundDelegate(this));
    list->setUniformItemSizes(true);
    list->setMouseTracking(true);
    list->setFocusPolicy(Qt::NoFocus);
    list->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    list->hide();
    connect(list, &QListWidget::itemClicked, this, [this](QListWidgetItem *i) { emit changed("search.show", QString::number(list->row(i))); });
    column->addWidget(list);
    hide();
}

void SearchBar::send(const char *key, const QJsonValue &value) {
    auto q = data["query"].toObject();
    q[key] = value;
    emit changed("search.query", QJsonDocument(q).toJson(QJsonDocument::Compact));
}

void SearchBar::refresh(Core *core) {
    const bool isOpen = core && core->commandState("edit.find") & EDU_ON;
    shown = core;
    if (!isOpen) return hide();
    data = QJsonDocument::fromJson(core->query("search")).object();
    const auto q = data["query"].toObject();
    if (pattern->text() != q["pattern"].toString()) pattern->setText(q["pattern"].toString());
    if (replacement->text() != q["replacement"].toString()) replacement->setText(q["replacement"].toString());
    for (const auto &[b, key] : options) b->setChecked(q[key].toBool());
    scope->setChecked(data["isScoped"].toBool());
    second->setVisible(showsReplace);
    more->setText(showsReplace ? "收起替换" : "替换…");
    const int count = data["count"].toInt();
    const auto problem = data["problem"].toString();
    summary->setObjectName(problem.isEmpty() ? "caption" : "notice");
    summary->setStyleSheet(QString("color:%1").arg(Theme::color(problem.isEmpty() ? "inkSoft" : "redPen").name()));
    const auto text = !problem.isEmpty() ? problem : q["pattern"].toString().isEmpty() ? "" : !count ? "没有找到" : (data.contains("current") ? QString("第 %1 处，").arg(data["current"].toInt() + 1) : "") + QString("共 %1 处").arg(count);
    summary->setText(summary->fontMetrics().elidedText(text, Qt::ElideRight, 170));
    summary->setToolTip(text);
    all->setEnabled(count);
    if (!count) list->hide();
    if (!list->isHidden()) {
        const auto items = data["items"].toArray();
        while (list->count() > items.size()) delete list->takeItem(list->count() - 1);
        for (int i = 0; i < items.size(); ++i) { if (i == list->count()) list->addItem(new QListWidgetItem); list->item(i)->setData(Item, items[i].toObject()); }
        list->setFixedHeight(std::min<int>(items.size(), 9) * 25 + 4);
        list->setCurrentRow(data.contains("current") ? data["current"].toInt() : -1);
    }
    all->setText(list->isHidden() ? "列出全部" : "收起列表");
    show();
    place();
}
void SearchBar::begin(bool replacing) {
    showsReplace = replacing;
    second->setVisible(replacing);
    more->setText(replacing ? "收起替换" : "替换…");
    place();
    pattern->setFocus();
    pattern->selectAll();
}
void SearchBar::place() { adjustSize(); move(parentWidget()->width() - width() - 22, 12); raise(); }
bool SearchBar::eventFilter(QObject *o, QEvent *e) { if (e->type() == QEvent::Resize && isVisible()) place(); return QWidget::eventFilter(o, e); }

void SearchBar::keyPressEvent(QKeyEvent *e) {
    if (e->key() == Qt::Key_Escape) return void(emit triggered("search.close"));
    if (e->key() == Qt::Key_Return || e->key() == Qt::Key_Enter) return void(emit triggered(replacement->hasFocus() ? "search.replaceOne" : e->modifiers() & Qt::ShiftModifier ? "edit.findPrevious" : "edit.findNext"));
    // 别的键不漏到编辑区去
    e->accept();
}

/// 不分组的直接列出，分了组的各是一个子菜单
void SearchBar::showPresets() {
    auto menu = new QMenu(this);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    auto fill = [&](const QString &title, const QJsonArray &presets) {
        if (presets.isEmpty()) return;
        menu->addSection(title);
        QHash<QString, QMenu *> groups;
        for (const QJsonValue p : presets) {
            const auto group = p["group"].toString();
            if (!group.isEmpty() && !groups.contains(group)) groups[group] = menu->addMenu(group);
            (group.isEmpty() ? menu : groups[group])->addAction(p["title"].toString(), this, [this, p] {
                auto q = data["query"].toObject();
                for (auto key : {"pattern", "replacement"}) q[key] = p[key];
                q["isRegex"] = p["isRegex"].toBool();
                q["isWordList"] = p["isWordList"].toBool();
                showsReplace = showsReplace || !p["replacement"].toString().isEmpty();
                emit changed("search.query", QJsonDocument(q).toJson(QJsonDocument::Compact));
            });
        }
    };
    fill("现成的写法", data["presets"].toArray());
    fill("我的收藏", data["own"].toArray());
    menu->addSeparator();
    menu->addAction("收藏现在的写法", this, [this] { emit changed("search.keep", ""); });
    menu->addAction("整理收藏…", this, [this] { emit triggered("search.organize"); });
    menu->popup(static_cast<QWidget *>(sender())->mapToGlobal(QPoint(0, 24)));
}
