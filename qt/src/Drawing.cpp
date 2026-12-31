#include "Drawing.h"
#include <QCache>
#include <QPaintEngine>
#include <QPainter>
#include <cstring>

namespace {
/// 依次读出指令里的各项。一次调用的括号里最多读一项：几个参数谁先算，各编译器不同（花括号才保证从左到右）
class Reader {
public:
    explicit Reader(QByteArrayView b) : at(b.data()), end(b.data() + b.size()) {}
    bool atEnd() const { return at >= end; }
    template <class T> T get() { T v{}; if (at + sizeof(T) <= end) std::memcpy(&v, at, sizeof(T)); at += sizeof(T); return v; }
    int integer() { return get<int32_t>(); }
    double number() { return get<double>(); }
    QPointF point() { const double x = number(); return {x, number()}; }
    QColor color() { const double r = number(), g = number(), b = number(); return QColor::fromRgbF(r, g, b, number()); }
    QTransform transform() { double m[6]; for (auto &v : m) v = number(); return {m[0], m[1], m[2], m[3], m[4], m[5]}; }
    QString string() {
        const int n = integer();
        if (n <= 0 || at + n * 2 > end) return {};
        QString s(n, Qt::Uninitialized);
        std::memcpy(s.data(), at, n * 2);
        at += n * 2;
        return s;
    }
    QPainterPath path() {
        QPainterPath p;
        for (int n = integer(); n > 0 && !atEnd(); --n) {
            switch (integer()) {
            case 0: p.moveTo(point()); break;
            case 1: p.lineTo(point()); break;
            case 2: { const auto c = point(); p.quadTo(c, point()); break; }
            case 3: { const auto a = point(), b = point(); p.cubicTo(a, b, point()); break; }
            default: p.closeSubpath();
            }
        }
        return p;
    }
private:
    const char *at, *end;
};

/// 解好的图片，按占的内存留最近用过的。照原大小解一份，屏幕上缩小显示时另存一份缩好的
QImage decoded(const PageDrawing &drawing, qint64 id) {
    static QCache<qint64, QImage> cache(96 << 10);
    if (auto known = cache.object(id)) return *known;
    auto image = QImage::fromData(drawing.picture(id));
    cache.insert(id, new QImage(image), int(image.sizeInBytes() >> 10) + 1);
    return image;
}
QImage reduced(const PageDrawing &drawing, qint64 id, QSize size) {
    using Key = std::pair<qint64, QSize>;
    static QCache<Key, QImage> cache(48 << 10);
    if (auto known = cache.object({id, size})) return *known;
    auto image = decoded(drawing, id).scaled(size, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    cache.insert({id, size}, new QImage(image), int(image.sizeInBytes() >> 10) + 1);
    return image;
}

void drawText(Reader &in, QPainter &painter, UsedText *used) {
    TextRun t;
    t.text = in.string(); t.font.name = in.string();
    t.font.isBold = in.integer(); t.font.isItalic = in.integer();
    t.size = in.number(); t.slant = in.number(); t.squeeze = in.number(); t.thickness = in.number();
    t.hasPositions = in.integer();
    if (t.hasPositions) for (qsizetype i = 0; i < t.text.size(); ++i) t.positions.append(in.point());
    const auto color = in.color();
    const auto place = in.transform();
    if (used) { auto &set = (*used)[t.font]; for (const auto c : t.text) set.insert(c); }
    painter.save();
    painter.setTransform(place, true);
    painter.setPen(color);
    const auto base = painter.transform();
    for (const auto &piece : placed(t)) {
        painter.setTransform(piece.transform * base);
        painter.drawGlyphRun({}, piece.run);
        if (t.thickness > 0) {
            // 没有粗体的字体，沿轮廓再描一圈
            painter.setTransform(base);
            painter.strokePath(piece.transform.map(Fonts::shared().outline({{piece.run}, {}, 0})), QPen(color, t.size * t.thickness, Qt::SolidLine, Qt::FlatCap, Qt::RoundJoin));
        }
    }
    painter.restore();
}

void drawImage(Reader &in, QPainter &painter, const PageDrawing &drawing) {
    const auto id = in.get<int64_t>();
    const auto origin = in.point();
    const double w = in.number(), h = in.number();
    const auto place = in.transform();
    const bool isSmooth = in.integer();
    const double opacity = in.number();
    painter.save();
    painter.setTransform(place, true);
    painter.setOpacity(painter.opacity() * opacity);
    painter.setRenderHint(QPainter::SmoothPixmapTransform, isSmooth);
    QImage image = decoded(drawing, id);
    const bool isPdf = painter.paintEngine()->type() == QPaintEngine::Pdf;
    if (isPdf) {
        // 照片照样压成 JPEG，带透明或颜色少的图不损失细节
        painter.setRenderHint(QPainter::LosslessImageRendering, image.hasAlphaChannel() || image.colorCount() > 0 || !drawing.picture(id).startsWith("\xFF\xD8"));
    } else {
        // 缩小很多时先缩好再画，不然会有锯齿
        const auto m = painter.deviceTransform();
        const QSize shown(qRound(w * std::hypot(m.m11(), m.m12())), qRound(h * std::hypot(m.m21(), m.m22())));
        if (isSmooth && !shown.isEmpty() && shown.width() * 4 < image.width() * 3) image = reduced(drawing, id, shown);
    }
    painter.drawImage(QRectF(origin, QSizeF(w, h)), image);
    painter.restore();
}
}

QVector<PlacedRun> placed(const TextRun &t) {
    const auto &line = Fonts::shared().shape(t.font, t.text);
    const auto shape = fontTransform(t.size, t.slant, t.squeeze);
    QVector<PlacedRun> out;
    if (!t.hasPositions) { for (const auto &run : line.runs) out.append({run, shape}); return out; }
    // 每个字单独放：字形排在哪个字符上，就挪到那个字符指定的位置
    for (const auto &run : line.runs) {
        const auto at = run.positions();
        const auto indexes = run.glyphIndexes();
        for (qsizetype i = 0; i < at.size(); ++i) {
            qsizetype n = 0;
            while (n + 1 < t.text.size() && line.carets.value(n + 1) <= at[i].x() + 0.5) ++n;
            QGlyphRun one;
            one.setRawFont(run.rawFont());
            one.setGlyphIndexes({indexes[i]});
            one.setPositions({QPointF(0, at[i].y())});
            const auto p = t.positions.value(n);
            out.append({one, shape * QTransform::fromTranslate(p.x(), p.y())});
        }
    }
    return out;
}

void play(const PageDrawing &drawing, QPainter &painter, UsedText *used) {
    painter.setRenderHints(QPainter::Antialiasing | QPainter::TextAntialiasing);
    Reader in(drawing.bytes());
    int depth = 0;
    while (!in.atEnd()) {
        switch (in.integer()) {
        case 1: {
            auto path = in.path();
            path.setFillRule(in.integer() ? Qt::OddEvenFill : Qt::WindingFill);
            painter.save();
            ++depth;
            painter.setClipPath(path, Qt::IntersectClip);
            break;
        }
        case 2: if (depth > 0) { painter.restore(); --depth; } break;
        case 3: {
            auto path = in.path();
            const auto color = in.color();
            path.setFillRule(in.integer() ? Qt::OddEvenFill : Qt::WindingFill);
            painter.fillPath(path, color);
            break;
        }
        case 4: {
            const auto path = in.path();
            const auto color = in.color();
            const double width = in.number();
            QPen pen(color, width);
            constexpr Qt::PenCapStyle caps[] = {Qt::FlatCap, Qt::RoundCap, Qt::SquareCap};
            constexpr Qt::PenJoinStyle joins[] = {Qt::SvgMiterJoin, Qt::RoundJoin, Qt::BevelJoin};
            pen.setCapStyle(caps[std::clamp(in.integer(), 0, 2)]);
            pen.setJoinStyle(joins[std::clamp(in.integer(), 0, 2)]);
            pen.setMiterLimit(in.number());
            // Qt 的虚线按线宽的倍数算
            QList<qreal> dash;
            for (int n = in.integer(); n > 0; --n) dash.append(in.number() / std::max(width, 1e-6));
            if (dash.size() % 2) dash += dash;
            if (!dash.isEmpty()) pen.setDashPattern(dash);
            painter.save();
            painter.setTransform(in.transform(), true);
            painter.strokePath(path, pen);
            painter.restore();
            break;
        }
        case 5: drawText(in, painter, used); break;
        case 6: drawImage(in, painter, drawing); break;
        case 7: {
            QGradientStops stops;
            for (int n = in.integer(); n > 0; --n) { const double at = in.number(); stops.append({std::clamp(at, 0.0, 1.0), in.color()}); }
            const auto a = in.point(), b = in.point();
            QLinearGradient gradient(a, b);
            gradient.setStops(stops);
            const auto room = painter.clipBoundingRect();
            const bool isClear = std::any_of(stops.begin(), stops.end(), [](const QGradientStop &s) { return s.second.alphaF() < 1; });
            if (isClear && painter.paintEngine()->type() == QPaintEngine::Pdf) {
                // Qt 写进 PDF 的半透明渐变，苹果的阅读器整条不画，有的阅读器又当成不透明。先画成图片，边缘仍按路径裁
                constexpr double dense = 300 / 72.0;
                QImage image((room.size() * dense).toSize().expandedTo({1, 1}), QImage::Format_ARGB32);
                image.fill(Qt::transparent);
                QPainter inner(&image);
                inner.scale(image.width() / room.width(), image.height() / room.height());
                inner.translate(-room.topLeft());
                inner.fillRect(room, gradient);
                inner.end();
                painter.setRenderHint(QPainter::LosslessImageRendering);
                painter.drawImage(room, image);
            } else painter.fillRect(room, gradient);
            break;
        }
        // 不认识的指令没法跳过，后面的都不画
        default: while (depth-- > 0) painter.restore(); return;
        }
    }
    while (depth-- > 0) painter.restore();
}
