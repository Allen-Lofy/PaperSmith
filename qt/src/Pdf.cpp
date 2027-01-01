#include "Pdf.h"
#include "Drawing.h"
#include <QBuffer>
#include <QJsonArray>
#include <QJsonDocument>
#include <QPainter>
#include <QPdfWriter>
#include <QPrinter>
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

/// 加书签。Qt 没有这个功能，按 PDF 的增量更新接在文件后面：书签各是一个对象，目录对象换成带书签的
QByteArray marked(const QByteArray &pdf, const QJsonArray &marks) {
    static const QRegularExpression root("/Root (\\d+) 0 R"), size("/Size (\\d+)"), info("/Info (\\d+) 0 R"), kid("(\\d+) 0 R");
    const auto old = pdf.lastIndexOf("startxref\n");
    const auto trailer = QString::fromLatin1(pdf.mid(pdf.lastIndexOf("trailer")));
    const auto number = [&](const QRegularExpression &r) { return r.match(trailer).captured(1).toInt(); };
    const int catalog = number(root), first = number(size);
    const auto at = pdf.indexOf("\n" + QByteArray::number(catalog) + " 0 obj") + 1, end = pdf.indexOf("endobj", at), kids = pdf.indexOf("/Kids");
    const auto box = pdf.indexOf("/MediaBox [");
    if (marks.isEmpty() || !catalog || !first || at < 1 || end < 0 || kids < 0 || box < 0) return pdf;
    QList<int> pages;
    for (const auto &m : kid.globalMatch(QString::fromLatin1(pdf.mid(kids, pdf.indexOf(']', kids) - kids)))) pages.append(m.captured(1).toInt());
    const double top = pdf.mid(box + 11, pdf.indexOf(']', box) - box - 11).split(' ').value(3).toDouble();

    // 每条的上一层、前后、下一层
    struct Node { int parent = -1, previous = -1, next = -1, first = -1, last = -1, count = 0; };
    QList<Node> nodes(marks.size() + 1);
    const int all = int(marks.size());
    QList<int> path{all};
    for (int i = 0; i < all; ++i) {
        path.resize(std::clamp(marks[i]["depth"].toInt() + 1, 1, int(path.size())));
        const int up = path.last();
        nodes[i].parent = up;
        nodes[i].previous = nodes[up].last;
        if (nodes[up].last >= 0) nodes[nodes[up].last].next = i; else nodes[up].first = i;
        nodes[up].last = i;
        for (const int p : path) ++nodes[p].count;
        path.append(i);
    }
    const auto name = [&](int i) { return QByteArray::number(first + i) + " 0 R"; };
    QByteArray out = pdf;
    if (!out.endsWith('\n')) out += '\n';
    QList<qsizetype> places;
    for (int i = 0; i <= all; ++i) {
        const auto &n = nodes[i];
        places.append(out.size());
        out += QByteArray::number(first + i) + " 0 obj\n<<\n";
        if (i == all) out += "/Type /Outlines\n";
        else {
            QByteArray title = "FEFF";
            for (const QChar c : marks[i]["title"].toString()) title += QByteArray::number(c.unicode(), 16).rightJustified(4, '0');
            out += "/Title <" + title + ">\n/Parent " + name(n.parent) + "\n/Dest [" + QByteArray::number(pages.value(marks[i]["page"].toInt(), pages.value(0))) + " 0 R /XYZ 0 "
                + QByteArray::number(top - std::max(0.0, marks[i]["y"].toDouble() - 4), 'f', 2) + " null]\n";
        }
        if (n.previous >= 0) out += "/Prev " + name(n.previous) + "\n";
        if (n.next >= 0) out += "/Next " + name(n.next) + "\n";
        if (n.first >= 0) out += "/First " + name(n.first) + "\n/Last " + name(n.last) + "\n/Count " + QByteArray::number(n.count) + "\n";
        out += ">>\nendobj\n";
    }
    const auto place = out.size();
    auto body = pdf.mid(at, end - at);
    body.insert(body.lastIndexOf(">>"), "/Outlines " + name(all) + "\n");
    out += body + "endobj\n";
    const auto line = [](qsizetype p) { return QByteArray::number(p).rightJustified(10, '0') + " 00000 n \n"; };
    const auto table = out.size();
    out += "xref\n" + QByteArray::number(catalog) + " 1\n" + line(place) + QByteArray::number(first) + " " + QByteArray::number(all + 1) + "\n";
    for (const auto p : places) out += line(p);
    out += "trailer\n<<\n/Size " + QByteArray::number(first + all + 1) + "\n/Info " + QByteArray::number(number(info)) + " 0 R\n/Root " + QByteArray::number(catalog) + " 0 R\n/Prev "
        + pdf.mid(old + 10, 20).split('\n')[0].trimmed() + "\n>>\nstartxref\n" + QByteArray::number(table) + "\n%%EOF\n";
    return out;
}
}

QByteArray makePdf(const Core &core, const QString &title) {
    const auto state = core.state();
    return marked(makePdf(core, title, EDU_OUTPUT, core.outputPages(), {state.pageWidth, state.pageHeight}), QJsonDocument::fromJson(core.query("bookmarks")).array());
}
bool print(const Core &core, QPrinter &printer, int options, int pages, QSizeF size) {
    printer.setFullPage(true);
    printer.setPageMargins(QMarginsF());
    printer.setPageSize(QPageSize(size, QPageSize::Point, {}, QPageSize::FuzzyMatch));
    QPainter painter;
    if (!painter.begin(&printer)) return false;
    const double k = printer.resolution() / 72.0;
    // 只印选中的几面
    const int from = printer.fromPage() ? printer.fromPage() : 1, to = printer.toPage() ? std::min(printer.toPage(), pages) : pages;
    for (int i = from; i <= to; ++i) {
        if (i > from && !printer.newPage()) return false;
        painter.save();
        painter.scale(k, k);
        play(core.page(i - 1, options), painter);
        painter.restore();
    }
    return painter.end();
}
QByteArray makePdf(const Core &core, const QString &title, int options, int pages, QSizeF size) {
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
    for (int i = 0; i < pages; ++i) {
        if (i > 0 && !pdf.newPage()) return {};
        painter.save();
        painter.scale(fine, fine);
        play(core.page(i, options), painter, &used);
        painter.restore();
    }
    if (!painter.end()) return {};
    return corrected(bytes, size, realCharacters(used));
}
