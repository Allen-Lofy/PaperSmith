#include "Parts.h"
#include "Core.h"
#include "Drawing.h"
#include <QDateTime>
#include <QPainter>
#include <QMouseEvent>
#include <QButtonGroup>

const char *Parts::questionMime = "application/x-papersmith-questions";

QWidget *Parts::segments(const QStringList &titles, int on, std::function<void(int)> pick) {
    auto box = panel("segments");
    auto line = row(box, 0);
    auto group = new QButtonGroup(box);
    for (int i = 0; i < titles.size(); ++i) {
        auto b = new QToolButton;
        b->setText(titles[i]);
        b->setCheckable(true);
        b->setChecked(i == on);
        b->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
        group->addButton(b, i);
        line->addWidget(b);
    }
    QObject::connect(group, &QButtonGroup::idClicked, box, pick);
    return box;
}
Parts::LinkRow::LinkRow(const QString &text, const QString &note, bool isOn) {
    setObjectName("linkRow");
    setAttribute(Qt::WA_StyledBackground);
    setProperty("picked", isOn);
    setCursor(Qt::PointingHandCursor);
    auto r = row(this, 6);
    r->setContentsMargins(10, 6, 6, 6);
    auto name = label(text);
    name->setTextFormat(Qt::PlainText);
    r->addWidget(name, 1);
    if (!note.isEmpty()) { auto n = label(note, "caption"); n->setWordWrap(false); r->addWidget(n); }
    close = link("×");
    close->setToolTip("去掉");
    close->hide();
    r->addWidget(close);
    connect(close, &QToolButton::clicked, this, [this] { if (cut) cut(); });
}
void Parts::LinkRow::mouseReleaseEvent(QMouseEvent *e) { if (e->button() == Qt::LeftButton && rect().contains(e->pos()) && go) go(); }
QWidget *Parts::panel(const char *name) { auto w = new QWidget; w->setObjectName(name); w->setAttribute(Qt::WA_StyledBackground); return w; }
QScrollArea *Parts::scroller(QWidget *body) {
    auto s = new QScrollArea;
    s->setWidgetResizable(true);
    s->setFrameShape(QFrame::NoFrame);
    s->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    s->setWidget(body);
    return s;
}
void Parts::empty(QLayout *layout) {
    while (auto item = layout->takeAt(0)) {
        if (auto w = item->widget()) { w->hide(); w->deleteLater(); }
        if (auto l = item->layout()) empty(l);
        delete item;
    }
}
QString Parts::date(const QString &text) {
    const auto p = text.split('T')[0].split('-');
    return p.size() < 2 ? text : QString("%1 年 %2 月").arg(p[0]).arg(p[1].toInt());
}
QByteArray Parts::packed(const Bank::Ids &ids) { QStringList out; for (auto id : ids) out << QString::number(id); return out.join(',').toUtf8(); }
Bank::Ids Parts::unpacked(const QByteArray &bytes) { Bank::Ids out; for (const auto &s : bytes.split(',')) if (const auto id = s.toLongLong()) out << id; return out; }
QString Parts::day(const QString &stamp, bool hasTime) {
    auto at = QDateTime::fromString(stamp, Qt::ISODate).toLocalTime();
    if (!at.isValid()) return {};
    if (hasTime) return at.toString("yyyy 年 M 月 d 日 HH:mm");
    const auto days = at.date().daysTo(QDate::currentDate());
    return days == 0 ? "今天" : days == 1 ? "昨天" : at.toString(at.date().year() == QDate::currentDate().year() ? "M 月 d 日" : "yyyy 年 M 月 d 日");
}
QString Parts::levelName(const QString &level) { return level == "same" ? "同一道题" : level == "numbers" ? "只换了数字" : "可能是类题"; }
QColor Parts::levelColor(const QString &level) { return level == "same" ? Theme::color("redPen") : level == "numbers" ? QColor(Theme::isDark() ? "#E0A458" : "#A85B00") : Theme::color("inkSoft"); }

namespace {
class Sample : public QWidget {
public:
    Sample(PageDrawing d, QSizeF s) : drawing(std::move(d)) { setFixedSize(int(s.width()) + 4, int(s.height()) + 8); setAttribute(Qt::WA_TransparentForMouseEvents); }
protected:
    void paintEvent(QPaintEvent *) override { QPainter p(this); p.setRenderHint(QPainter::Antialiasing); p.fillRect(rect(), Qt::white); p.translate(2, 4); if (drawing) play(drawing, p); }
private:
    PageDrawing drawing;
};
}
QWidget *Parts::sample(const Bank &bank, const QJsonObject &question, int width, int number, bool hasAnswers) {
    QJsonObject how{{"number", number}, {"width", width / 72.0 * 25.4}};
    if (hasAnswers) how["answers"] = QJsonObject{{"place", "each"}, {"detail", "full"}};
    return picture(text(bank.sheet(question, how)));
}
QWidget *Parts::picture(const QByteArray &sheet) {
    QSizeF size;
    const auto drawing = Core::question(sheet, &size);
    return new Sample(drawing, size);
}
