#include "Fonts.h"
#include "Core.h"
#include "Drawing.h"
#include "Platform.h"
#include <QBuffer>
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFontDatabase>
#include <QFontInfo>
#include <QFontVariableAxis>
#include <QImageReader>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <QSet>
#include <QTextLayout>

Fonts &Fonts::shared() { static Fonts f; return f; }

Fonts::Fonts() {
    QFile file(":/faces.json");
    if (!file.open(QFile::ReadOnly)) return;
    // 默认的公式字体编在程序里，LaTeX 的字形
    for (const auto *style : {"Regular", "Bold", "Italic", "BoldItalic"}) QFontDatabase::addApplicationFont(QString(":/fonts/PaperSmithMath-%1.otf").arg(style));
    // 随程序带的字体（公式用的 STIX Two），放在程序旁边的 fonts 里。Mac 系统自带，不用带
    const QDir extra(QCoreApplication::applicationDirPath() + "/fonts");
    for (const auto &f : extra.entryList({"*.ttf", "*.otf"}, QDir::Files)) QFontDatabase::addApplicationFont(extra.filePath(f));
    // EDU_FACES 只在比对时用：在 Windows 上装了 Mac 的字体后，用同一套字体比排版
    const auto own = QJsonDocument::fromJson(file.readAll())[qEnvironmentVariable("EDU_FACES", Platform::name)].toObject();
    for (auto it = own.begin(); it != own.end(); ++it) {
        if (it.key() == "fallback") { fallback = it->toString(); continue; }
        if (it.key() == "symbols") { symbols = it->toString(); continue; }
        const auto o = it->toObject();
        auto family = o["family"].toString();
        for (const auto &f : o["family"].toArray()) {
            if (family.isEmpty()) family = f.toString();
            if (QFontDatabase::hasFamily(f.toString())) { family = f.toString(); break; }
        }
        aliases[it.key()] = {family, o["style"].toString(), o["bold"].toString(), o["italic"].toBool()};
    }
}

Face Fonts::pick(const FontKey &key) const {
    const auto alias = aliases.value(key.name, {key.name, {}, {}, false});
    Face out;
    out.family = alias.family;
    out.isExact = QFontDatabase::hasFamily(alias.family);
    if (!out.isExact) out.family = fallback;
    const auto styles = QFontDatabase::styles(out.family);
    const bool wantsItalic = key.isItalic || alias.isItalic;
    // 斜体是不是真有；再按粗细挑最接近的
    auto isItalic = [&](const QString &s) { return QFontDatabase::italic(out.family, s); };
    const bool hasItalic = std::any_of(styles.begin(), styles.end(), isItalic);
    auto nearest = [&](int weight, int least) {
        QString best;
        int gap = 10000;
        for (const auto &s : styles) {
            const int w = QFontDatabase::weight(out.family, s);
            if (isItalic(s) != (wantsItalic && hasItalic) || w < least) continue;
            if (std::abs(w - weight) < gap) { gap = std::abs(w - weight); best = s; }
        }
        return best;
    };
    QString style = alias.style.isEmpty() ? nearest(QFont::Normal, 0) : alias.style;
    if (key.isBold) {
        const auto heavy = alias.bold.isEmpty() ? nearest(QFont::Bold, QFont::DemiBold) : alias.bold;
        if (!heavy.isEmpty()) { style = heavy; out.isBold = true; }
    }
    out.isItalic = key.isItalic && hasItalic;
    out.font = QFontDatabase::font(out.family, style, 12);
    if (!symbols.isEmpty()) out.font.setFamilies({out.family, symbols});
    // 可变字体的几种粗细共用一个文件。不写明粗细，导出 PDF 时 Qt 会把它们当成同一种字体，常规字印成粗体
    const auto weight = QFont::Tag("wght");
    const auto axes = QFontInfo(out.font).variableAxes();
    if (std::any_of(axes.begin(), axes.end(), [&](const QFontVariableAxis &x) { return x.tag() == weight; })) out.font.setVariableAxis(weight, QFontDatabase::weight(out.family, style));
    out.font.setPixelSize(unit);
    out.font.setHintingPreference(QFont::PreferNoHinting);
    return out;
}

const Face &Fonts::face(const FontKey &key) {
    auto it = faces.find(key);
    if (it == faces.end()) it = faces.insert(key, pick(key));
    return *it;
}

const Shaped &Fonts::shape(const FontKey &key, const QString &text) {
    const auto id = qMakePair(key, text);
    auto it = lines.find(id);
    if (it != lines.end()) return *it;
    if (lines.size() > 20000) lines.clear();
    QTextLayout layout(text, face(key).font);
    QTextOption option(Qt::AlignLeft);
    option.setWrapMode(QTextOption::NoWrap);
    option.setTextDirection(Qt::LeftToRight);
    option.setUseDesignMetrics(true);
    option.setFlags(QTextOption::IncludeTrailingSpaces);
    layout.setTextOption(option);
    layout.setCacheEnabled(true);
    layout.beginLayout();
    auto line = layout.createLine();
    line.setLineWidth(1e7);
    layout.endLayout();
    Shaped out;
    const double base = line.ascent();
    for (auto run : line.glyphRuns()) {
        // 换成以基线为原点
        auto at = run.positions();
        for (auto &p : at) p.ry() -= base;
        run.setPositions(at);
        out.runs.append(run);
    }
    for (int i = 0; i <= text.size(); ++i) out.carets.append(line.cursorToX(i));
    out.width = line.horizontalAdvance();
    return *lines.insert(id, out);
}

const QPainterPath &Fonts::glyph(const QRawFont &font, quint32 index) {
    const auto id = qMakePair(font.familyName() + '/' + font.styleName(), index);
    auto it = glyphs.find(id);
    if (it == glyphs.end()) it = glyphs.insert(id, font.pathForGlyph(index));
    return *it;
}

QPainterPath Fonts::outline(const Shaped &line) {
    QPainterPath out;
    out.setFillRule(Qt::WindingFill);
    for (const auto &run : line.runs) {
        const auto indexes = run.glyphIndexes();
        const auto at = run.positions();
        for (qsizetype i = 0; i < indexes.size(); ++i) out.addPath(glyph(run.rawFont(), indexes[i]).translated(at[i]));
    }
    return out;
}

// ---- 给核心的函数 ----

static QString string(const uint16_t *text, int32_t count) { return QString(reinterpret_cast<const QChar *>(text), count); }
static FontKey keyOf(const EduFont *f) { return {string(f->name, f->nameCount), f->isBold != 0, f->isItalic != 0}; }
static void giveText(const QString &s, void *sink, EduGive give) { give(sink, s.utf16(), s.size() * 2); }
static void givePng(const QImage &image, void *sink, EduGive give) {
    QByteArray bytes;
    QBuffer buffer(&bytes);
    if (image.isNull() || !image.save(&buffer, "PNG")) return;
    give(sink, bytes.constData(), bytes.size());
}

/// 按字体的压窄、推斜、字号，从 unit 字号的坐标换成磅
QTransform fontTransform(double size, double slant, double squeeze) {
    const double k = size / Fonts::unit;
    return QTransform(k * squeeze, 0, -slant * k * squeeze, k, 0, 0);
}

EduHost makeHost() {
    EduHost h{};
    h.face = [](const uint16_t *name, int32_t count, int32_t bold, int32_t italic, int32_t traits[3], void *sink, EduGive give) {
        const auto &f = Fonts::shared().face({string(name, count), bold != 0, italic != 0});
        traits[0] = f.isBold; traits[1] = f.isItalic; traits[2] = f.isExact;
        giveText(f.family, sink, give);
    };
    h.metrics = [](const EduFont *f, double out[4]) {
        const auto raw = QRawFont::fromFont(Fonts::shared().face(keyOf(f)).font);
        const double k = f->size / Fonts::unit;
        out[0] = raw.ascent() * k; out[1] = raw.descent() * k; out[2] = -raw.underlinePosition() * k; out[3] = raw.lineThickness() * k;
    };
    h.width = [](const EduFont *f, const uint16_t *text, int32_t count) {
        return Fonts::shared().shape(keyOf(f), string(text, count)).width * f->size / Fonts::unit * f->squeeze;
    };
    h.ink = [](const EduFont *f, const uint16_t *text, int32_t count) {
        auto &fonts = Fonts::shared();
        const auto r = fontTransform(f->size, f->slant, f->squeeze).map(fonts.outline(fonts.shape(keyOf(f), string(text, count)))).boundingRect();
        return EduRect{r.x(), r.y(), r.width(), r.height()};
    };
    h.caret = [](const EduFont *f, const uint16_t *text, int32_t count, int32_t index) {
        const auto &line = Fonts::shared().shape(keyOf(f), string(text, count));
        return line.carets.value(std::clamp(index, 0, count)) * f->size / Fonts::unit * f->squeeze;
    };
    h.outline = [](const EduFont *f, const uint16_t *text, int32_t count, const EduPoint *positions, void *sink, EduStep step) {
        TextRun run{string(text, count), keyOf(f), f->size, f->slant, f->squeeze, f->thickness, {}, false};
        if (positions) { run.hasPositions = true; for (int i = 0; i < count; ++i) run.positions.append({positions[i].x, positions[i].y}); }
        QPainterPath path;
        for (const auto &piece : placed(run)) path.addPath(piece.transform.map(Fonts::shared().outline({{piece.run}, {}, 0})));
        EduPoint p[3];
        bool isOpen = false;
        for (int i = 0; i < path.elementCount(); ++i) {
            const auto e = path.elementAt(i);
            p[0] = {e.x, e.y};
            if (e.isMoveTo()) { if (isOpen) step(sink, 4, nullptr); step(sink, 0, p); isOpen = true; }
            else if (e.isLineTo()) step(sink, 1, p);
            else {
                const auto b = path.elementAt(++i), c = path.elementAt(++i);
                p[1] = {b.x, b.y}; p[2] = {c.x, c.y};
                step(sink, 3, p);
            }
        }
        if (isOpen) step(sink, 4, nullptr);
    };
    h.pixels = [](const void *bytes, int64_t count, int32_t size[2]) -> int32_t {
        auto raw = QByteArray::fromRawData(static_cast<const char *>(bytes), count);
        QBuffer buffer(&raw);
        buffer.open(QBuffer::ReadOnly);
        QImageReader reader(&buffer);
        auto s = reader.size();
        // 有的格式不先解码就不知道大小
        if (!s.isValid()) s = reader.read().size();
        if (s.isEmpty()) return 0;
        size[0] = s.width(); size[1] = s.height();
        return 1;
    };
    h.convert = [](const void *bytes, int64_t count, const EduRect *crop, void *sink, EduGive give) {
        auto image = QImage::fromData(static_cast<const uchar *>(bytes), int(count));
        if (crop) image = image.copy(QRectF(crop->x, crop->y, crop->width, crop->height).toAlignedRect());
        givePng(image, sink, give);
    };
    h.render = [](const EduDrawing *drawing, int32_t width, int32_t height, void *sink, EduGive give) {
        QImage image(width, height, QImage::Format_ARGB32_Premultiplied);
        if (image.isNull()) return;
        image.fill(Qt::transparent);
        QPainter painter(&image);
        play(PageDrawing::borrowed(drawing), painter);
        painter.end();
        givePng(image, sink, give);
    };
    h.combine = [](const double *a, int32_t aCount, const double *b, int32_t bCount, int32_t subtracts, void *sink, EduGive give) {
        auto path = [](const double *v, int32_t count) {
            QPainterPath p;
            p.setFillRule(Qt::WindingFill);
            for (int i = 0; i + 2 < count; i += 3) { if (v[i] == 1) { if (i) p.closeSubpath(); p.moveTo(v[i + 1], v[i + 2]); } else p.lineTo(v[i + 1], v[i + 2]); }
            p.closeSubpath();
            return p;
        };
        const auto one = path(a, aCount), two = path(b, bCount), got = subtracts ? one.subtracted(two) : one.intersected(two);
        QVector<double> out;
        for (int i = 0; i < got.elementCount(); ++i) { const auto e = got.elementAt(i); out << (e.isMoveTo() ? 1 : 0) << e.x << e.y; }
        give(sink, out.constData(), out.size() * qsizetype(sizeof(double)));
    };
    h.decode = [](const void *bytes, int64_t count, int32_t codepage, void *sink, EduGive give) {
        const auto s = Platform::decode(QByteArray(static_cast<const char *>(bytes), count), codepage);
        if (s) giveText(*s, sink, give);
    };
    h.missing = [](const EduFont *f, const uint16_t *text, int32_t count, void *sink, EduGive give) {
        if (count <= 0) return;
        const auto s = string(text, count);
        QTextLayout layout(s, Fonts::shared().face(keyOf(f)).font);
        QTextOption option(Qt::AlignLeft);
        option.setWrapMode(QTextOption::NoWrap);
        option.setTextDirection(Qt::LeftToRight);
        layout.setTextOption(option);
        layout.beginLayout();
        auto line = layout.createLine();
        line.setLineWidth(1e7);
        layout.endLayout();
        QSet<qsizetype> covered;
        const auto runs = line.glyphRuns(-1, -1, QTextLayout::RetrieveGlyphIndexes | QTextLayout::RetrieveStringIndexes);
        for (const auto &run : runs) {
            const auto indexes = run.glyphIndexes();
            const auto at = run.stringIndexes();
            const auto raw = run.rawFont();
            const bool isLastResort = raw.familyName().contains("LastResort", Qt::CaseInsensitive);
            if (isLastResort) continue;
            for (qsizetype i = 0; i < indexes.size() && i < at.size(); ++i) {
                if (indexes[i] == 0) continue;
                const qsizetype pos = at[i];
                if (pos < 0 || pos >= s.size()) continue;
                const qsizetype len = (s[pos].isHighSurrogate() && pos + 1 < s.size() && s[pos + 1].isLowSurrogate()) ? 2 : 1;
                const uint ucs4 = (len == 2) ? QChar::surrogateToUcs4(s[pos], s[pos + 1]) : s[pos].unicode();
                if (raw.supportsCharacter(ucs4)) covered.insert(pos);
            }
        }
        QString out;
        QSet<QString> seen;
        for (qsizetype pos = 0; pos < s.size();) {
            const qsizetype len = (s[pos].isHighSurrogate() && pos + 1 < s.size() && s[pos + 1].isLowSurrogate()) ? 2 : 1;
            const QString ch = s.mid(pos, len);
            if (!ch.trimmed().isEmpty() && !covered.contains(pos) && !seen.contains(ch)) {
                seen.insert(ch);
                out += ch;
            }
            pos += len;
        }
        if (!out.isEmpty()) giveText(out, sink, give);
    };
    return h;
}
