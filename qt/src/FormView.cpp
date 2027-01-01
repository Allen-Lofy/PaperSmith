#include "FormView.h"
#include "Drawing.h"
#include "Theme.h"
#include <QButtonGroup>
#include <QCheckBox>
#include <QColorDialog>
#include <QComboBox>
#include <QDoubleSpinBox>
#include <QGridLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QFontDatabase>
#include <QLineEdit>
#include <QMouseEvent>
#include <QPainter>
#include <QPlainTextEdit>
#include <QPointer>
#include <QToolButton>
#include <QVBoxLayout>
#include <QWheelEvent>

namespace {
template <class Layout> Layout *tight(QWidget *owner, int spacing) {
    auto l = new Layout(owner);
    l->setContentsMargins(0, 0, 0, 0);
    l->setSpacing(spacing);
    return l;
}
/// 滚动面板时不会顺手改了数值：没点进去就不理滚轮
template <class Base> class Calm : public Base {
public:
    using Base::Base;
    Calm() { this->setFocusPolicy(Qt::StrongFocus); }
protected:
    void wheelEvent(QWheelEvent *e) override { if (this->hasFocus()) Base::wheelEvent(e); else e->ignore(); }
};
class Number : public Calm<QDoubleSpinBox> {
public:
    QString textFromValue(double v) const override { return QString::number(v, 'f', 2).remove(QRegularExpression("\\.?0+$")); }
};
void quietly(QWidget *w, const std::function<void()> &body) { const QSignalBlocker quiet(w); body(); }

/// 按原来的比例画一张小图
class Picture : public QWidget {
public:
    QPixmap image;
    void show(const QPixmap &p) { image = p; setMinimumHeight(int(p.height() / p.devicePixelRatio())); setMaximumHeight(minimumHeight()); QWidget::update(); }
    QSize sizeHint() const override { return image.size() / image.devicePixelRatio(); }
protected:
    void paintEvent(QPaintEvent *) override { QPainter p(this); p.drawPixmap(0, 0, image); }
};

/// 卡片：点一下选中，前面可以有勾选框，下面可以有小按钮
class Card : public QWidget {
public:
    std::function<void()> pick;
    QCheckBox *check = nullptr;
    QLabel *title, *detail, *warning;
    Picture *picture;
    QHBoxLayout *buttons;
    explicit Card(bool canCheck) {
        setObjectName("card");
        setAttribute(Qt::WA_StyledBackground);
        auto all = tight<QHBoxLayout>(this, 8);
        all->setContentsMargins(8, 5, 8, 5);
        if (canCheck) { check = new QCheckBox; all->addWidget(check, 0, Qt::AlignTop); }
        auto column = new QVBoxLayout;
        column->setSpacing(4);
        all->addLayout(column, 1);
        title = new QLabel; title->setObjectName("cardTitle"); title->setWordWrap(true);
        picture = new Picture;
        detail = new QLabel; detail->setObjectName("caption"); detail->setWordWrap(true);
        warning = new QLabel; warning->setObjectName("notice"); warning->setWordWrap(true);
        for (QWidget *w : std::initializer_list<QWidget *>{title, picture, detail, warning}) column->addWidget(w);
        buttons = new QHBoxLayout;
        buttons->setSpacing(4);
        column->addLayout(buttons);
    }
protected:
    void mouseReleaseEvent(QMouseEvent *e) override { if (pick && rect().contains(e->position().toPoint())) pick(); }
};

/// 表格的样子，点一格交回是第几格。第一行、第一列是行号列名
class Cells : public QWidget {
public:
    QJsonArray cells;
    std::function<void(int)> pick;
    void show(const QJsonArray &c, bool isHeaded) {
        cells = c;
        head = isHeaded ? 1 : 0;
        rows = columns = 1;
        for (const QJsonValue v : c) { rows = std::max(rows, v["row"].toInt() + v["rows"].toInt()); columns = std::max(columns, v["column"].toInt() + v["columns"].toInt()); }
        setFixedHeight(std::min(rows * 26 + 1, 240));
        update();
    }
protected:
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        for (const QJsonValue v : cells) {
            const auto r = place(v);
            const bool isHead = isTitle(v), isPicked = v["isPicked"].toBool();
            p.setPen(Theme::color("line"));
            p.setBrush(Theme::color(isPicked ? "accentSoft" : isHead ? "chrome" : "surface"));
            p.drawRect(r);
            p.setPen(Theme::color(isPicked ? "accent" : isHead ? "inkSoft" : "ink"));
            p.drawText(r.adjusted(4, 0, -4, 0), Qt::AlignCenter, p.fontMetrics().elidedText(v["title"].toString(), Qt::ElideRight, int(r.width()) - 8));
        }
    }
    void mousePressEvent(QMouseEvent *e) override {
        for (int i = 0; i < cells.size(); ++i) if (const QJsonValue c = cells[i]; !isTitle(c) && place(c).contains(e->position())) return pick(i);
    }
private:
    QRectF place(const QJsonValue &v) const {
        // 行号那一列窄一些
        const double first = head * 30, w = (width() - 1 - first) / std::max(columns - head, 1), h = (height() - 1.0) / rows;
        const int c = v["column"].toInt();
        const double x = c >= head ? first + (c - head) * w : 0;
        return QRectF(x, v["row"].toInt() * h, c >= head ? w * v["columns"].toInt() : first, h * v["rows"].toInt());
    }
    bool isTitle(const QJsonValue &v) const { return v["row"].toInt() < head || v["column"].toInt() < head; }
    int rows = 1, columns = 1, head = 1;
};

/// 大图上几条可以左右拖的线
class Board : public QWidget {
public:
    QPixmap image;
    QJsonArray guides;
    std::function<void(int, double)> drag;
    Board() { setMouseTracking(true); }
protected:
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setPen(Theme::color("line"));
        p.setBrush(Qt::white);
        p.drawRect(rect().adjusted(0, 0, -1, -1));
        p.drawPixmap(0, 0, image);
        int n = 0;
        for (const QJsonValue g : guides) {
            const double x = g["x"].toDouble();
            const QColor color(g["color"].toString());
            p.setPen(QPen(color, 1.5));
            p.drawLine(QPointF(x, 22), QPointF(x, height()));
            // 名字交错着放，挨得近也看得清
            const auto text = g["title"].toString();
            const double w = p.fontMetrics().horizontalAdvance(text) + 8;
            const QRectF label(std::clamp(x - w / 2, 0.0, width() - w), n++ % 2 ? height() - 17 : 3, w, 16);
            p.fillRect(label, color);
            p.setPen(Qt::white);
            p.drawText(label, Qt::AlignCenter, text);
        }
    }
    int near(double x) const {
        int best = -1;
        for (int i = 0; i < guides.size(); ++i) if (std::abs(guides[i]["x"].toDouble() - x) < 7 && (best < 0 || std::abs(guides[i]["x"].toDouble() - x) < std::abs(guides[best]["x"].toDouble() - x))) best = i;
        return best;
    }
    void mousePressEvent(QMouseEvent *e) override { held = near(e->position().x()); }
    void mouseMoveEvent(QMouseEvent *e) override {
        if (held >= 0 && e->buttons()) drag(held, std::clamp(e->position().x(), 0.0, double(width())));
        else setCursor(near(e->position().x()) >= 0 ? Qt::SplitHCursor : Qt::ArrowCursor);
    }
    void mouseReleaseEvent(QMouseEvent *) override { held = -1; }
private:
    int held = -1;
};

void paint(QToolButton *b, const QString &color) {
    QPixmap image(56, 28);
    image.setDevicePixelRatio(2);
    image.fill(Qt::transparent);
    QPainter p(&image);
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(QPen(Theme::color("inkSoft"), 1));
    p.setBrush(color.isEmpty() ? QBrush(Theme::color("surface")) : QBrush(QColor(color)));
    p.drawRoundedRect(QRectF(0.5, 0.5, 27, 13), 3, 3);
    if (color.isEmpty()) { p.setPen(Theme::color("redPen")); p.drawLine(QPointF(3, 12), QPointF(25, 2)); }
    p.end();
    b->setIcon(image);
    b->setProperty("color", color);
}

/// 新旧两串从头、从尾各有几个一样的，中间的才要换
template <class Old> std::pair<int, int> same(const Old &old, const QStringList &fresh) {
    const int most = std::min(int(old.size()), int(fresh.size()));
    int head = 0, tail = 0;
    while (head < most && old[head].shape == fresh[head]) ++head;
    while (tail < most - head && old[old.size() - 1 - tail].shape == fresh[fresh.size() - 1 - tail]) ++tail;
    return {head, tail};
}
/// 正在处理的点击可能就来自这个控件，等它走完再删
void drop(QWidget *w) { w->hide(); if (auto l = w->parentWidget()->layout()) l->removeWidget(w); w->deleteLater(); }
}

FormView::FormView(const QByteArray &form, QWidget *parent) : QWidget(parent), form(form) { column = tight<QVBoxLayout>(this, 0); column->addStretch(); }

/// 这一行是什么种类、有哪些建好以后不再换的东西。一样时只换数值
QString FormView::shape(const QJsonObject &r) {
    const auto kind = r["kind"].toString();
    QString out = kind + ":" + r["id"].toString() + (r["isOn"].isUndefined() ? "" : "+");
    for (const QJsonValue b : r["buttons"].toArray()) out += "," + b["id"].toString();
    if (kind == "segments") for (const QJsonValue t : r["options"].toArray()) out += "|" + t.toString();
    if (kind == "number") for (auto key : {"lower", "upper", "step"}) out += "|" + QString::number(r[key].toDouble());
    if (kind == "number") out += r["unit"].toString();
    if (kind == "text" || kind == "lines" || kind == "color") out += "|" + r["detail"].toString();
    if (kind == "card") out += r["isEnabled"].toBool(true) ? "" : "-";
    return out;
}

void FormView::update(Core *source, const QJsonArray &groups) {
    core = source;
    QStringList fresh;
    for (const QJsonValue g : groups) fresh << QString("%1|%2").arg(g["title"].toString()).arg(g["columns"].toInt(1));
    const auto [head, tail] = same(made, fresh);
    for (int i = int(made.size()) - tail - 1; i >= head; --i) { drop(made[i].box); made.removeAt(i); }
    for (int i = head; i < groups.size() - tail; ++i) { made.insert(i, build(groups[i].toObject())); column->insertWidget(i, made[i].box); made[i].box->show(); }
    for (int i = 0; i < groups.size(); ++i) {
        fill(made[i], groups[i].toObject());
        const auto list = groups[i]["rows"].toArray();
        for (int n = 0; n < list.size(); ++n) if (const auto &set = made[i].rows[n].set) set(list[n].toObject());
    }
}
void FormView::repaint() { for (auto &g : made) drop(g.box); made.clear(); }

QPixmap FormView::picture(const QJsonObject &p) const {
    const double ratio = devicePixelRatioF(), w = p["width"].toDouble(), h = p["height"].toDouble();
    QPixmap image(QSize(std::max(1, qCeil(w * ratio)), std::max(1, qCeil(h * ratio))));
    image.fill(Qt::white);
    QPainter painter(&image);
    painter.scale(ratio, ratio);
    if (core) play(core->picture(form, p["index"].toInt()), painter);
    painter.end();
    image.setDevicePixelRatio(ratio);
    return image;
}

FormView::Group FormView::build(const QJsonObject &g) {
    const auto title = g["title"].toString();
    auto box = new QWidget(this);
    box->setObjectName("formGroup");
    box->setAttribute(Qt::WA_StyledBackground);
    auto inside = tight<QVBoxLayout>(box, 4);
    inside->setContentsMargins(12, 7, 12, 8);
    if (!title.isEmpty()) { auto l = new QLabel(title); l->setObjectName("formTitle"); inside->addWidget(l); }
    return {QString("%1|%2").arg(title).arg(g["columns"].toInt(1)), box, inside, {}};
}

/// 把一组里的行补齐、去掉多的
void FormView::fill(Group &made, const QJsonObject &g) {
    const auto list = g["rows"].toArray();
    const int columns = g["columns"].toInt(1), first = g["title"].toString().isEmpty() ? 0 : 1;
    QStringList fresh;
    for (const QJsonValue r : list) fresh << shape(r.toObject());
    const auto [head, tail] = same(made.rows, fresh);
    if (head == fresh.size() && head == made.rows.size()) return;
    for (int i = int(made.rows.size()) - tail - 1; i >= head; --i) { drop(made.rows[i].widget); made.rows.removeAt(i); }
    for (int i = head; i < list.size() - tail; ++i) {
        Row one;
        one.shape = fresh[i];
        one.widget = row(list[i].toObject(), one);
        made.rows.insert(i, one);
        if (columns == 1) { made.inside->insertWidget(first + i, one.widget); one.widget->show(); }
    }
    if (columns == 1) return;
    // 分几列的重新摆一遍位置，控件还是原来的
    if (made.inside->count() > first) delete made.inside->takeAt(first);
    auto grid = new QGridLayout;
    grid->setSpacing(4);
    for (int c = 0; c < columns; ++c) grid->setColumnStretch(c, 1);
    made.inside->addLayout(grid);
    for (int i = 0; i < made.rows.size(); ++i) { grid->addWidget(made.rows[i].widget, i / columns, i % columns); made.rows[i].widget->show(); }
}

QWidget *FormView::titled(const QString &title, QWidget *field, const QString &help) {
    auto w = new QWidget;
    auto line = tight<QHBoxLayout>(w, 8);
    if (!title.isEmpty()) {
        auto l = new QLabel(title);
        l->setObjectName("fieldName");
        l->setBuddy(field);
        line->addWidget(l);
        field->setAccessibleName(title);
        line->addStretch();
    }
    line->addWidget(field, title.isEmpty() ? 1 : 0);
    w->setToolTip(help);
    return w;
}

QWidget *FormView::button(const QJsonObject &b, std::function<void(const QString &, bool)> press) {
    auto made = new QToolButton;
    made->setText(b["title"].toString());
    made->setToolTip(b["help"].toString());
    made->setProperty("main", b["isMain"].toBool());
    made->setProperty("look", "button");
    made->setCheckable(!b["isOn"].isUndefined());
    made->setFocusPolicy(Qt::TabFocus);
    const auto id = b["id"].toString();
    const bool isMain = b["isMain"].toBool();
    connect(made, &QToolButton::clicked, made, [press, id, isMain] { press(id, isMain); });
    return made;
}

QWidget *FormView::row(const QJsonObject &o, Row &out) {
    const auto kind = o["kind"].toString(), id = o["id"].toString(), title = o["title"].toString(), help = o["help"].toString();
    auto send = [this, id](const QString &value) { emit changed(id, value); };

    if (kind == "number") {
        auto box = new Number;
        box->setKeyboardTracking(false);
        box->setDecimals(2);
        box->setRange(o["lower"].toDouble(), o["upper"].toDouble());
        box->setSingleStep(o["step"].toDouble());
        const auto unit = o["unit"].toString();
        if (!unit.isEmpty()) box->setSuffix(" " + unit);
        box->setFixedWidth(96);
        connect(box, &QDoubleSpinBox::valueChanged, this, [send](double v) { send(QString::number(v, 'f', 2)); });
        out.set = [box](const QJsonObject &r) { quietly(box, [&] { const double v = r["value"].toString().toDouble(); if (box->value() != v) box->setValue(v); }); };
        return titled(title, box, help);
    }
    if (kind == "text") {
        auto field = new QLineEdit;
        field->setPlaceholderText(o["detail"].toString());
        connect(field, &QLineEdit::textEdited, this, send);
        out.set = [field](const QJsonObject &r) { if (field->text() != r["value"].toString()) field->setText(r["value"].toString()); };
        auto w = new QWidget;
        auto line = tight<QHBoxLayout>(w, 8);
        if (!title.isEmpty()) { auto l = new QLabel(title); l->setObjectName("fieldName"); line->addWidget(l); field->setAccessibleName(title); }
        line->addWidget(field, 1);
        return w;
    }
    if (kind == "lines") {
        auto field = new QPlainTextEdit;
        field->setPlaceholderText(o["detail"].toString());
        field->setAccessibleName(title);
        field->setLineWrapMode(QPlainTextEdit::NoWrap);
        field->setTabChangesFocus(true);
        // 要等宽字体。系统给的那个名字以点开头，写进样式表找不到，所以按名字挑
        QFont font;
        for (const auto &name : {"Menlo", "Consolas", "Courier New"}) if (QFontDatabase::hasFamily(name)) { font.setFamily(name); break; }
        font.setPixelSize(14);
        // 字体只能写在样式里，setFont 会被全局样式盖掉
        field->setStyleSheet(QString("QPlainTextEdit { font-family: \"%1\"; font-size: 14px; }").arg(font.family()));
        field->setFixedHeight(QFontMetrics(font).lineSpacing() * 8 + 12);
        connect(field, &QPlainTextEdit::textChanged, this, [field, send] { send(field->toPlainText()); });
        out.set = [field](const QJsonObject &r) { quietly(field, [&] { if (field->toPlainText() != r["value"].toString()) field->setPlainText(r["value"].toString()); }); };
        return field;
    }
    if (kind == "toggle") {
        auto box = new QCheckBox(title);
        box->setToolTip(help);
        connect(box, &QCheckBox::toggled, this, [send](bool on) { send(on ? "1" : "0"); });
        out.set = [box](const QJsonObject &r) { quietly(box, [&] { box->setChecked(r["isOn"].toBool()); }); box->setEnabled(r["isEnabled"].toBool(true)); };
        return box;
    }
    if (kind == "choice" || kind == "line") {
        auto box = new Calm<QComboBox>;
        box->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        box->setMinimumContentsLength(kind == "line" ? 5 : 9);
        if (kind == "choice") box->setMinimumWidth(140);
        connect(box, &QComboBox::activated, this, [send](int i) { send(QString::number(i)); });
        auto fill = [box](const QJsonObject &r) {
            quietly(box, [&] {
                QStringList options;
                for (const QJsonValue t : r["options"].toArray()) options << t.toString();
                // 选项很多时不要每次重填
                if (box->property("options").toStringList() != options) { box->clear(); box->addItems(options); box->setProperty("options", options); }
                const auto value = r["value"].toString();
                box->setPlaceholderText(r["detail"].toString("—"));
                box->setCurrentIndex(value.isEmpty() ? -1 : value.toInt());
                box->setEnabled(r["isEnabled"].toBool(true));
            });
        };
        if (kind == "choice") { out.set = fill; return titled(title, box, help); }
        auto w = new QWidget;
        auto line = tight<QHBoxLayout>(w, 8);
        auto bar = new QWidget;
        bar->setFixedWidth(3);
        auto image = new Picture;
        box->setFixedWidth(104);
        line->addWidget(box, 0, Qt::AlignTop);
        line->addWidget(bar);
        line->addWidget(image, 1);
        out.set = [this, fill, bar, image](const QJsonObject &r) {
            fill(r);
            bar->setStyleSheet("background:" + (r["dot"].toString().isEmpty() ? Theme::color("line").name() : r["dot"].toString()));
            image->show(picture(r["picture"].toObject()));
        };
        return w;
    }
    if (kind == "segments") {
        auto strip = new QWidget;
        strip->setObjectName("segments");
        strip->setAttribute(Qt::WA_StyledBackground);
        auto line = tight<QHBoxLayout>(strip, 0);
        auto group = new QButtonGroup(strip);
        for (const QJsonValue t : o["options"].toArray()) {
            auto b = new QToolButton;
            b->setText(t.toString());
            b->setCheckable(true);
            b->setFocusPolicy(Qt::TabFocus);
            b->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
            group->addButton(b, int(group->buttons().size()));
            line->addWidget(b);
        }
        connect(group, &QButtonGroup::idClicked, this, [send](int i) { send(QString::number(i)); });
        out.set = [strip, group](const QJsonObject &r) {
            const auto value = r["value"].toString();
            group->setExclusive(false);
            for (auto b : group->buttons()) b->setChecked(!value.isEmpty() && group->id(b) == value.toInt());
            group->setExclusive(true);
            strip->setEnabled(r["isEnabled"].toBool(true));
        };
        return titled(title, strip, help);
    }
    if (kind == "color") {
        auto w = new QWidget;
        auto line = tight<QHBoxLayout>(w, 4);
        auto swatch = new QToolButton;
        swatch->setProperty("look", "button");
        swatch->setIconSize({28, 14});
        line->addWidget(swatch);
        connect(swatch, &QToolButton::clicked, this, [this, swatch, send, title] {
            const auto now = QColor(swatch->property("color").toString());
            const auto c = QColorDialog::getColor(now.isValid() ? now : Qt::black, window(), title);
            if (c.isValid()) send(c.name().toUpper());
        });
        QToolButton *clear = nullptr;
        if (const auto name = o["detail"].toString(); !name.isEmpty()) {
            clear = new QToolButton;
            clear->setText(name);
            clear->setProperty("look", "button");
            connect(clear, &QToolButton::clicked, this, [send] { send(""); });
            line->addWidget(clear);
        }
        out.set = [swatch, clear](const QJsonObject &r) { paint(swatch, r["value"].toString()); if (clear) clear->setEnabled(!r["value"].toString().isEmpty()); };
        return titled(title, w, help);
    }
    if (kind == "caption" || kind == "label" || kind == "notice") {
        auto l = new QLabel;
        l->setObjectName(kind);
        l->setWordWrap(true);
        out.set = [l](const QJsonObject &r) { l->setText(r["detail"].toString()); };
        return l;
    }
    if (kind == "buttons") {
        // 一行放不下就换行
        auto w = new QWidget;
        auto grid = tight<QGridLayout>(w, 5);
        QVector<QPointer<QToolButton>> made;
        const auto list = o["buttons"].toArray();
        int width = 0, line = 0, place = 0;
        const int room = 226;
        QHBoxLayout *now = nullptr;
        for (const QJsonValue b : list) {
            auto one = button(b.toObject(), [this](const QString &id, bool) { emit changed(id, ""); });
            const int need = one->fontMetrics().horizontalAdvance(b["title"].toString()) + 26;
            if (!now || (width + need > std::max(room, property("room").toInt()))) { now = new QHBoxLayout; now->setSpacing(5); grid->addLayout(now, line++, 0, Qt::AlignLeft); width = 0; }
            width += need + 5;
            now->addWidget(one);
            made << static_cast<QToolButton *>(one);
            ++place;
        }
        out.set = [made](const QJsonObject &r) {
            const auto list = r["buttons"].toArray();
            for (int i = 0; i < made.size() && i < list.size(); ++i) if (made[i]) { made[i]->setEnabled(list[i]["isEnabled"].toBool()); made[i]->setChecked(list[i]["isOn"].toBool()); made[i]->setText(list[i]["title"].toString()); }
        };
        return w;
    }
    if (kind == "card") {
        auto card = new Card(!o["isOn"].isUndefined());
        QVector<QToolButton *> made;
        for (const QJsonValue b : o["buttons"].toArray()) { auto one = button(b.toObject(), [this](const QString &id, bool) { emit changed(id, ""); }); card->buttons->addWidget(one); made << static_cast<QToolButton *>(one); }
        card->buttons->addStretch();
        if (o["isEnabled"].toBool(true)) { card->pick = [send] { send(""); }; card->setCursor(Qt::PointingHandCursor); }
        if (card->check) connect(card->check, &QCheckBox::toggled, this, [send](bool on) { send(on ? "1" : "0"); });
        out.set = [this, card, made](const QJsonObject &r) {
            card->title->setText(r["title"].toString());
            for (auto [label, key] : {std::pair{card->detail, "detail"}, {card->warning, "warning"}}) { label->setText(r[key].toString()); label->setVisible(!r[key].toString().isEmpty()); }
            card->picture->setVisible(r.contains("picture"));
            if (r.contains("picture")) card->picture->show(picture(r["picture"].toObject()));
            if (card->check) quietly(card->check, [&] { card->check->setChecked(r["isOn"].toBool()); });
            const bool isPicked = r["isPicked"].toBool();
            if (card->property("picked").toBool() != isPicked) { card->setProperty("picked", isPicked); card->style()->unpolish(card); card->style()->polish(card); }
            const auto list = r["buttons"].toArray();
            for (int i = 0; i < made.size() && i < list.size(); ++i) made[i]->setEnabled(list[i]["isEnabled"].toBool());
        };
        return card;
    }
    if (kind == "cells") {
        auto cells = new Cells;
        cells->pick = [send](int i) { send(QString::number(i)); };
        out.set = [cells](const QJsonObject &r) { cells->show(r["cells"].toArray(), r["isOn"].toBool()); };
        return cells;
    }
    if (kind == "board") {
        auto board = new Board;
        board->drag = [send](int i, double x) { send(QString("%1 %2").arg(i).arg(x)); };
        out.set = [this, board](const QJsonObject &r) {
            const auto p = r["picture"].toObject();
            board->setFixedSize(p["width"].toInt(), p["height"].toInt());
            board->image = picture(p);
            board->guides = r["guides"].toArray();
            board->update();
        };
        return board;
    }
    auto image = new Picture;
    out.set = [this, image](const QJsonObject &r) { image->show(picture(r["picture"].toObject())); };
    return image;
}
