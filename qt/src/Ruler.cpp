#include "Ruler.h"
#include "PageView.h"
#include "Theme.h"
#include <QJsonArray>
#include <QJsonDocument>
#include <QMenu>
#include <QMouseEvent>
#include <QPainter>

static constexpr double cm = 72 / 2.54;

Ruler::Ruler(Qt::Orientation axis, PageView *view) : view(view), isAcross(axis == Qt::Horizontal) {
    isAcross ? setFixedHeight(thickness) : setFixedWidth(thickness);
    if (isAcross) setToolTip("点一下放制表位，拖动移动，拖出标尺删除");
}
QJsonObject Ruler::read(PageView *view) { return view->core() ? QJsonDocument::fromJson(view->core()->query("ruler")).object() : QJsonObject(); }
void Ruler::refresh() { if (dragged < 0 || !isOutside) data = read(view); update(); }

void Ruler::mark(QPainter &p, int kind, QPointF at) {
    auto line = [&](double x1, double y1, double x2, double y2) { p.drawLine(at + QPointF(x1, y1), at + QPointF(x2, y2)); };
    // 次序同核心里的 TabStop.Kind
    static const QStringList kinds{"left", "center", "right", "bar", "decimal", "equals"};
    const auto name = kinds.value(kind);
    if (name == "equals") { line(-3.5, -5, 3.5, -5); line(-3.5, -2, 3.5, -2); return; }
    line(0, name == "bar" ? -8 : -7, 0, name == "bar" ? 1 : 0);
    if (name == "left") line(0, 0, 5, 0);
    else if (name == "right") line(0, 0, -5, 0);
    else if (name == "center" || name == "decimal") line(-4, 0, 4, 0);
    if (name == "decimal") line(2.5, -3, 4, -3);
}

void Ruler::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.fillRect(rect(), Theme::color("chrome"));
    if (!view->core()) return;
    const int page = view->currentPage();
    const auto place = view->pageRect(page);
    const auto content = data["pages"].toArray()[page].toArray();
    if (content.size() < 4) return;
    const double k = view->zoom(), start = isAcross ? place.x() : place.y(), length = isAcross ? place.width() : place.height();
    const double from = start + content[isAcross ? 0 : 2].toDouble() * k, to = start + content[isAcross ? 1 : 3].toDouble() * k, end = isAcross ? width() : height();
    auto strip = [&](double a, double b) { return isAcross ? QRectF(a, 4, b - a, thickness - 8) : QRectF(4, a, thickness - 8, b - a); };
    auto dim = Theme::color("line");
    p.fillRect(strip(start, start + length), dim);
    p.fillRect(strip(from, to), Theme::color("surface"));
    auto font = p.font();
    font.setPixelSize(9);
    p.setFont(font);
    auto soft = Theme::color("inkSoft");
    p.setPen(soft);
    for (int n = int(std::ceil((start - from) / (cm * k))); from + n * cm * k <= start + length; ++n) {
        const double x = from + n * cm * k, half = x + cm * k / 2;
        if (x < -cm * k || x > end + cm * k) continue;
        p.fillRect(isAcross ? QRectF(half, thickness / 2.0 - 2, 1, 4) : QRectF(thickness / 2.0 - 2, half, 4, 1), soft);
        if (n) p.drawText(isAcross ? QRectF(x - 15, 0, 30, thickness) : QRectF(0, x - 8, thickness, 16), Qt::AlignCenter, QString::number(std::abs(n)));
    }
    if (!isAcross) return;
    const auto stops = data["stops"].toArray();
    p.setRenderHint(QPainter::Antialiasing);
    for (int i = 0; i < stops.size(); ++i) {
        if (i == dragged && isOutside) continue;
        p.setPen(QPen(Theme::color(i == dragged ? "accent" : "ink"), 1.4));
        mark(p, stops[i]["kind"].toInt(), QPointF(stopAt(i), thickness - 5));
    }
}

double Ruler::stopAt(int i) const { return view->pageRect(view->currentPage()).x() + (data["column"].toDouble() + data["stops"][i]["x"].toDouble()) * view->zoom(); }
int Ruler::near(double x) const {
    int best = -1;
    for (int i = 0; i < data["stops"].toArray().size(); ++i) if (std::abs(stopAt(i) - x) < 6 && (best < 0 || std::abs(stopAt(i) - x) < std::abs(stopAt(best) - x))) best = i;
    return best;
}
/// 横坐标换成从栏的左边界起几磅
static double offset(double x, PageView *view, const QJsonObject &data) { return (x - view->pageRect(view->currentPage()).x()) / view->zoom() - data["column"].toDouble(); }

void Ruler::mousePressEvent(QMouseEvent *e) {
    if (!isAcross || e->button() != Qt::LeftButton || view->isOutput) return;
    const double x = e->position().x();
    dragged = near(x);
    if (dragged < 0) {
        const auto content = data["pages"].toArray()[view->currentPage()].toArray();
        const double at = offset(x, view, data);
        if (at <= 0 || at + data["column"].toDouble() > content[1].toDouble()) return;
        emit changed("ruler.add", QString::number(at));
        dragged = near(x);
    }
    update();
}
void Ruler::mouseMoveEvent(QMouseEvent *e) {
    if (dragged < 0) return;
    isOutside = e->position().y() < -16 || e->position().y() > height() + 16;
    if (!isOutside) emit changed("ruler.move", QString("%1 %2").arg(dragged).arg(std::max(offset(e->position().x(), view, data), 0.0)));
    update();
}
void Ruler::mouseReleaseEvent(QMouseEvent *) {
    const int i = dragged;
    dragged = -1;
    if (i >= 0 && isOutside) { isOutside = false; emit changed("ruler.remove", QString::number(i)); }
    isOutside = false;
    refresh();
}

TabKind::TabKind(PageView *view) : view(view) {
    setFixedSize(Ruler::thickness, Ruler::thickness);
    setToolTip("制表位类型");
    setAccessibleName("制表位类型");
}
void TabKind::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.setRenderHint(QPainter::Antialiasing);
    p.fillRect(rect(), Theme::color("chrome"));
    p.setPen(Qt::NoPen);
    p.setBrush(Theme::color("surface"));
    p.drawRoundedRect(QRectF(rect()).adjusted(3, 3, -3, -3), 2, 2);
    p.setPen(QPen(Theme::color("ink"), 1.4));
    Ruler::mark(p, Ruler::read(view)["kind"].toInt(), QPointF(width() / 2.0, height() / 2.0 + 3.5));
}
void TabKind::mousePressEvent(QMouseEvent *e) {
    auto menu = new QMenu(this);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    const auto data = Ruler::read(view);
    const auto kinds = data["kinds"].toArray();
    for (int i = 0; i < kinds.size(); ++i) {
        auto a = menu->addAction(kinds[i].toString() + "制表位", this, [this, i] { emit changed("ruler.kind", QString::number(i)); update(); });
        a->setCheckable(true);
        a->setChecked(i == data["kind"].toInt());
    }
    menu->addSeparator();
    menu->addAction("制表位…", this, &TabKind::more);
    menu->popup(mapToGlobal(rect().bottomLeft()));
    e->accept();
}
