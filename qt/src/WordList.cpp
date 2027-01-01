#include "WordList.h"
#include "Drawing.h"
#include "Theme.h"
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMouseEvent>
#include <QPainter>
#include <QWheelEvent>

static constexpr int lineHeight = 26, listWidth = 320, pictureWidth = 110, cellHeight = 30, gap = 8;

WordList::WordList(QWidget *parent) : QWidget(parent) {
    setFocusPolicy(Qt::NoFocus);
    setCursor(Qt::ArrowCursor);
    hide();
}

void WordList::update(Core *core) {
    rows.clear();
    family.clear();
    const auto now = core ? QJsonDocument::fromJson(core->query("words")).object() : QJsonObject();
    all = now["count"].toInt();
    top = now["top"].toInt();
    const auto groups = core ? QJsonDocument::fromJson(core->query("form.words"))["groups"].toArray() : QJsonArray();
    const double ratio = devicePixelRatioF();
    auto picture = [&](const QJsonObject &row) {
        const auto p = row["picture"].toObject();
        const double w = p["width"].toDouble(), h = p["height"].toDouble();
        QPixmap image(QSize(std::max(1, qCeil(w * ratio)), std::max(1, qCeil(h * ratio))));
        image.fill(Qt::white);
        QPainter painter(&image);
        painter.scale(ratio, ratio);
        play(core->picture("words", p["index"].toInt()), painter);
        painter.end();
        image.setDevicePixelRatio(ratio);
        return image;
    };
    int y = inset;
    for (const auto &v : groups.isEmpty() ? QJsonArray() : groups[0].toObject()["rows"].toArray()) {
        const auto r = v.toObject();
        const auto image = picture(r);
        // 竖着的公式比一行高，按内容放大
        const int height = std::max(lineHeight, qCeil(image.deviceIndependentSize().height()) + 2);
        rows.append({r["title"].toString(), r["detail"].toString(), image, r["isPicked"].toBool(), y, height});
        y += height;
    }
    if (groups.size() > 1) {
        // 同一类的写法排成一行，放不下就换行
        y += inset + 1;
        int x = inset, tallest = cellHeight;
        for (const auto &v : groups[1].toObject()["rows"].toArray()) {
            const auto image = picture(v.toObject());
            const QSize size = image.deviceIndependentSize().toSize();
            if (x + size.width() > listWidth - inset) { x = inset; y += tallest + 2; tallest = cellHeight; }
            tallest = std::max(tallest, size.height() + 2);
            family.append({image, v.toObject()["isPicked"].toBool(), QRect(x, y, size.width(), tallest)});
            x += size.width() + 2;
        }
        y += tallest;
    }
    resize(listWidth, y + inset);
    setVisible(!rows.isEmpty());
    QWidget::update();
}

void WordList::paintEvent(QPaintEvent *) {
    QPainter painter(this);
    // 小图是白纸上的样子，列表也一直用白底
    painter.setPen(QPen(Theme::paper("accent"), 1));
    painter.setBrush(Qt::white);
    painter.drawRect(rect().adjusted(0, 0, -1, -1));
    auto tint = Theme::paper("accent");
    auto mark = [&](const QRect &r) { tint.setAlpha(36); painter.fillRect(r, tint); tint.setAlpha(255); };
    for (int i = 0; i < rows.size(); ++i) {
        const auto &r = rows[i];
        const auto line = rowRect(i);
        const int h = r.image.deviceIndependentSize().toSize().height();
        painter.drawPixmap(line.x() + gap, line.y() + (line.height() - h) / 2, r.image);
        if (r.isPicked) { mark(line); painter.fillRect(QRect(line.x(), line.y(), 3, line.height()), tint); }
        const auto text = line.adjusted(gap + pictureWidth + gap, 0, -gap, 0);
        painter.setPen(Qt::black);
        painter.drawText(text, Qt::AlignVCenter | Qt::AlignLeft, r.key);
        const int used = painter.fontMetrics().horizontalAdvance(r.key) + 12;
        painter.setPen(QColor(120, 120, 120));
        const auto note = text.adjusted(used, 0, 0, 0);
        painter.drawText(note, Qt::AlignVCenter | Qt::AlignRight, painter.fontMetrics().elidedText(r.note, Qt::ElideRight, note.width()));
    }
    // 还有没显示的，右边画一小条表示翻到哪里
    if (all > rows.size() && !rows.isEmpty()) {
        const int from = rows.first().y, length = rows.last().y + rows.last().height - from;
        tint.setAlpha(110);
        painter.fillRect(QRect(width() - 4, from + length * top / all, 2, std::max(8, int(length * rows.size() / all))), tint);
        tint.setAlpha(255);
    }
    if (family.isEmpty()) return;
    painter.fillRect(QRect(inset, family.first().place.y() - 3, width() - inset * 2, 1), QColor(0, 0, 0, 30));
    for (const auto &k : family) {
        const int h = k.image.deviceIndependentSize().toSize().height();
        painter.drawPixmap(k.place.x(), k.place.y() + (k.place.height() - h) / 2, k.image);
        if (k.isPicked) mark(k.place);
    }
}

void WordList::mousePressEvent(QMouseEvent *event) { event->accept(); }
void WordList::mouseReleaseEvent(QMouseEvent *event) {
    const auto at = event->position().toPoint();
    for (int i = 0; i < family.size(); ++i) if (family[i].place.contains(at)) return emit picked("family:" + QString::number(i));
    for (int i = 0; i < rows.size(); ++i) if (rowRect(i).contains(at)) return emit picked(QString::number(i));
}
void WordList::wheelEvent(QWheelEvent *event) {
    event->accept();
    // 触控板一次只来几个单位，攒够一条再翻
    wheel += event->angleDelta().y();
    const int lines = wheel / 40;
    if (lines == 0) return;
    wheel -= lines * 40;
    emit picked("scroll:" + QString::number(-lines));
}
