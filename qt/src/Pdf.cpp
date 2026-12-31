#include "Pdf.h"
#include "Drawing.h"
#include <QBuffer>
#include <QPainter>
#include <QPdfWriter>
#include <QRegularExpression>
#include <map>

namespace {
/// 每磅分 100 格，位置误差不到 0.01 磅
constexpr int fine = 100;

/// 有的字体里几个字符共用一个字形，例如“页”和部首“⻚”。Qt 写复制、搜索用的对照表时总取编码最小的，
/// 结果搜不到原来的字。这里按实际用到的字算出要换回什么
QHash<ushort, ushort> realCharacters(const UsedText &used) {
    QHash<ushort, ushort> out;
    static const QString all = [] { QString s(0x10000, Qt::Uninitialized); for (int i = 0; i < 0x10000; ++i) s[i] = QChar(i >= 0xD800 && i < 0xE000 ? 0 : i); return s; }();
    for (auto it = used.begin(); it != used.end(); ++it) {
        const auto raw = QRawFont::fromFont(Fonts::shared().face(it.key()).font);
        const auto glyphs = raw.glyphIndexesForString(all);
        if (glyphs.size() != all.size()) continue;
        QHash<quint32, ushort> lowest;
        for (int c = 1; c < 0x10000; ++c) if (glyphs[c] && !lowest.contains(glyphs[c])) lowest.insert(glyphs[c], c);
        for (const auto c : *it) {
            const auto low = lowest.value(glyphs[c.unicode()]);
            if (low && low != c.unicode()) out.insert(low, c.unicode());
        }
    }
    return out;
}

/// 改几处文字，再把各对象的位置重新写对
QByteArray edited(const QByteArray &pdf, const std::map<qsizetype, std::pair<qsizetype, QByteArray>> &edits) {
    QByteArray out;
    qsizetype from = 0;
    for (const auto &[at, change] : edits) { out += QByteArrayView(pdf).sliced(from, at - from); out += change.second; from = at + change.first; }
    out += QByteArrayView(pdf).sliced(from);
    auto moved = [&](qsizetype place) {
        qsizetype shift = 0;
        for (const auto &[at, change] : edits) { if (at >= place) break; shift += change.second.size() - change.first; }
        return place + shift;
    };
    // Qt 只写一张对照表，每行固定 20 个字节
    const auto old = pdf.lastIndexOf("startxref\n");
    const auto table = pdf.mid(old + 10, 20).split('\n')[0].trimmed().toLongLong();
    const auto start = moved(table);
    auto line = out.indexOf('\n', out.indexOf('\n', start) + 1) + 1;
    for (; out.mid(line + 17, 1) == "n" || out.mid(line + 17, 1) == "f"; line += 20)
        if (out[line + 17] == 'n') out.replace(line, 10, QByteArray::number(moved(out.mid(line, 10).toLongLong())).rightJustified(10, '0'));
    const auto tail = out.lastIndexOf("startxref\n") + 10;
    out.replace(tail, out.indexOf('\n', tail) - tail, QByteArray::number(start));
    return out;
}

QByteArray corrected(const QByteArray &pdf, QSizeF size, const QHash<ushort, ushort> &real) {
    std::map<qsizetype, std::pair<qsizetype, QByteArray>> edits;
    // 页面大小 Qt 取成了整数。内容是从上边量的，所以上边不动，改下边和右边
    for (const QByteArray name : {"/MediaBox [", "/TrimBox ["}) for (qsizetype at = 0; (at = pdf.indexOf(name, at)) >= 0; ++at) {
        const auto from = at + name.size(), end = pdf.indexOf(']', from);
        const double top = pdf.mid(from, end - from).split(' ').value(3).toDouble();
        edits[from] = {end - from, "0 " + QByteArray::number(top - size.height(), 'f', 4) + " " + QByteArray::number(size.width(), 'f', 4) + " " + QByteArray::number(top, 'f', 4)};
    }
    static const QRegularExpression value("<([0-9A-Fa-f]{4})>");
    for (qsizetype at = 0; !real.isEmpty() && (at = pdf.indexOf("begincmap", at)) >= 0; ++at) {
        const auto end = pdf.indexOf("endcmap", at), length = pdf.lastIndexOf("/Length ", at) + 8;
        qsizetype grown = 0;
        for (auto line = pdf.indexOf("beginbfrange\n", at); line >= 0 && line < end; line = pdf.indexOf('\n', line + 1)) {
            // <起> <止> [<字> <字>…]，或 <起> <止> <第一个字>
            const auto stop = pdf.indexOf('\n', line + 1), from = line + 15;
            if (pdf.mid(line + 1, 1) != "<" || stop < from) continue;
            const auto text = QString::fromLatin1(pdf.mid(from, stop - from));
            QList<ushort> units;
            for (const auto &m : value.globalMatch(text)) units.append(m.captured(1).toUShort(nullptr, 16));
            if (units.isEmpty()) continue;
            const int first = pdf.mid(line + 2, 4).toInt(nullptr, 16), last = pdf.mid(line + 9, 4).toInt(nullptr, 16);
            if (!text.contains('[')) while (units.size() < last - first + 1) units.append(units.last() + 1);
            if (std::none_of(units.begin(), units.end(), [&](ushort u) { return real.contains(u); })) continue;
            QByteArray fresh = "[";
            for (const auto u : units) fresh += "<" + QByteArray::number(real.value(u, u), 16).toUpper().rightJustified(4, '0') + "> ";
            fresh += "]";
            grown += fresh.size() - (stop - from);
            edits[from] = {stop - from, fresh};
        }
        if (grown) { const auto stop = pdf.indexOf(' ', length); edits[length] = {stop - length, QByteArray::number(pdf.mid(length, stop - length).toLongLong() + grown)}; }
    }
    return edited(pdf, edits);
}
}

QByteArray makePdf(const Core &core, const QString &title) {
    const auto state = core.state();
    const QSizeF size(state.pageWidth, state.pageHeight);
    QByteArray bytes;
    QBuffer buffer(&bytes);
    buffer.open(QBuffer::WriteOnly);
    QPdfWriter pdf(&buffer);
    pdf.setResolution(72 * fine);
    pdf.setTitle(title);
    pdf.setCreator("PaperSmith");
    pdf.setPageMargins(QMarginsF());
    pdf.setPageSize(QPageSize(size, QPageSize::Point, {}, QPageSize::ExactMatch));
    QPainter painter;
    if (!painter.begin(&pdf)) return {};
    UsedText used;
    const int pages = core.outputPages();
    for (int i = 0; i < pages; ++i) {
        if (i > 0 && !pdf.newPage()) return {};
        painter.save();
        painter.scale(fine, fine);
        play(core.page(i, EDU_OUTPUT), painter, &used);
        painter.restore();
    }
    if (!painter.end()) return {};
    return corrected(bytes, size, realCharacters(used));
}
