#include "MathGuide.h"
#include "Core.h"
#include "Drawing.h"
#include "Help.h"
#include "Theme.h"
#include <QGridLayout>
#include <QJsonArray>
#include <QLabel>
#include <QPainter>
#include <QPushButton>
#include <QVBoxLayout>
#include <cmath>

namespace {
/// 一行：左边怎么按，中间出来什么，右边叫什么
class Row : public QPushButton {
public:
    Row(const QJsonObject &o, const QString &press) : press(press), name(o["name"].toString()), shows(o["shows"].toString()) {
        setObjectName("mathRow");
        setAccessibleName(name);
        // 焦点留在纸上
        setFocusPolicy(Qt::NoFocus);
        setCursor(Qt::PointingHandCursor);
        draw();
        setFixedHeight(std::max(24, qCeil(size.height()) + 4));
    }
protected:
    void paintEvent(QPaintEvent *event) override {
        QPushButton::paintEvent(event);
        // 换了深浅色要重画
        if (ink != Theme::color("ink").name()) draw();
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(Theme::color("accent"));
        p.drawText(QRect(8, 0, 78, height()), Qt::AlignVCenter, press);
        p.setPen(Theme::color("inkSoft"));
        p.drawText(QRect(150, 0, width() - 156, height()), Qt::AlignVCenter, name);
        p.translate(92, (height() - size.height()) / 2);
        play(picture, p);
    }
private:
    void draw() { ink = Theme::color("ink").name(); picture = Core::snippet(shows, 13, ink, &size); }
    QString press, name, shows, ink;
    PageDrawing picture;
    QSizeF size;
};
}

MathGuide::MathGuide(const std::function<QString(const QString &)> &key, QWidget *parent) : QWidget(parent) {
    setObjectName("mathGuide");
    setAttribute(Qt::WA_StyledBackground);
    setFixedWidth(232);
    const auto config = Help::math();
    auto column = new QVBoxLayout(this);
    column->setContentsMargins(6, 7, 6, 7);
    column->setSpacing(0);
    auto label = [](const QString &text, const char *name) { auto l = new QLabel(text); l->setObjectName(name); l->setWordWrap(true); l->setContentsMargins(8, 1, 6, 1); return l; };
    auto head = new QHBoxLayout;
    head->addWidget(label(config["title"].toString(), "mathTitle"), 1);
    auto never = new QPushButton("不再显示");
    never->setObjectName("mathLink");
    never->setFocusPolicy(Qt::NoFocus);
    never->setCursor(Qt::PointingHandCursor);
    connect(never, &QPushButton::clicked, this, &MathGuide::declined);
    head->addWidget(never);
    column->addLayout(head);
    for (const QJsonValue v : config["rows"].toArray()) {
        const auto o = v.toObject();
        // 按键照键位表写，改了键位这里跟着变
        auto row = new Row(o, o.contains("key") ? key(o["key"].toString()) : o["press"].toString());
        connect(row, &QPushButton::clicked, this, [this, markup = o["insert"].toString()] { emit insertion(markup); });
        column->addWidget(row);
    }
    for (const QJsonValue v : config["foot"].toArray()) column->addWidget(label(Help::filled(v.toString()), "mathNote"));
    hide();
}

bool MathGuide::place(const QRect &room, const QRect &caret) {
    adjustSize();
    if (height() + 24 > room.height()) return false;
    QRect r(QPoint(room.right() - width() - 12, room.bottom() - height() - 12), size());
    if (r.intersects(caret.adjusted(-60, -40, 60, 40))) r.moveTop(room.top() + 12);
    move(r.topLeft());
    return true;
}
