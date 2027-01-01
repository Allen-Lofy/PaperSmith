import CoreBase
import EduCore

/// 表格里可以拖动的一条竖线：第几条、现在的位置，以及屏幕上的宽度是表格里记的多少倍。
public struct ColumnLine {
    public var place: TablePlace, index: Int, x: CGFloat, scale: CGFloat
}

private extension LaidPage {
    /// 正文的行，接着是注文的行
    var all: [LaidLine] { notes.isEmpty ? lines : lines + notes }
}

/// 光标与坐标互换。所有坐标都是页面坐标，y 向下。
public extension DocumentLayout {
    private struct Place { var page: Int; var line: Int; var spot: Spot }

    private func place(of caret: Caret) -> Place? {
        var fallback: Place?
        for (p, page) in pages.enumerated() {
            for (l, line) in page.all.enumerated() where line.paragraph == caret.paragraph {
                for spot in line.spots where spot.offset == caret.offset && spot.path == caret.path {
                    if spot.isLineEnd == caret.upstream { return Place(page: p, line: l, spot: spot) }
                    fallback = Place(page: p, line: l, spot: spot)
                }
            }
        }
        return fallback
    }

    /// 光标竖线的位置，宽度为 0。
    func rect(of caret: Caret) -> (page: Int, rect: CGRect)? {
        place(of: caret).map { ($0.page, CGRect(x: $0.spot.x, y: $0.spot.top, width: 0, height: $0.spot.bottom - $0.spot.top)) }
    }

    func caret(at point: CGPoint, page: Int) -> Caret? {
        line(at: point, page: page).flatMap { nearest(to: point, in: $0) }
    }

    private func nearest(to point: CGPoint, in line: LaidLine) -> Caret? {
        // 上下偏离算得重一些，这样点分子就进分子
        func distance(_ s: Spot) -> CGFloat {
            abs(s.x - point.x) + max(0, s.top - point.y, point.y - s.bottom) * 3
        }
        var spots = line.spots
        // 点在哪一格就只在那一格里找；嵌套的表格取最里面的
        if let zone = line.zones.filter({ $0.frame.contains(point) }).max(by: { $0.path.count < $1.path.count }) {
            let inside = spots.filter { zone.contains($0.path) }
            if !inside.isEmpty { spots = inside }
        }
        return spots.min { distance($0) < distance($1) }.map { caret(for: $0, in: line) }
    }

    private func caret(for spot: Spot, in line: LaidLine) -> Caret {
        Caret(paragraph: line.paragraph, path: spot.path, offset: spot.offset, upstream: spot.isLineEnd)
    }

    /// 上下移动。公式里先在上下槽之间走，走不动再换行。x 是要保持的横向位置。
    func vertical(from caret: Caret, down: Bool, x: CGFloat) -> Caret? {
        guard let here = place(of: caret) else { return nil }
        let line = pages[here.page].all[here.line]
        if !caret.path.isEmpty {
            let middle = (here.spot.top + here.spot.bottom) / 2
            let zone = zone(of: caret, in: line)
            let candidates = line.spots.filter {
                let y = ($0.top + $0.bottom) / 2
                guard down ? y > middle + 3 : y < middle - 3 else { return false }
                if let zone { return zone.contains($0.path) }
                return !$0.path.isEmpty && $0.path != caret.path && $0.path.first?.offset == caret.path.first?.offset
            }
            if let best = candidates.min(by: { score($0, x, middle) < score($1, x, middle) }) { return self.caret(for: best, in: line) }
        }
        // 在注文里只在注文之间走，正文里不走进注文
        let isNote = here.line >= pages[here.page].lines.count
        func lines(_ page: Int) -> [LaidLine] { isNote ? pages[page].notes : pages[page].lines }
        var (page, index) = (here.page, isNote ? here.line - pages[here.page].lines.count : here.line)
        while true {
            index += down ? 1 : -1
            while !lines(page).indices.contains(index) {
                page += down ? 1 : -1
                guard pages.indices.contains(page) else { return nil }
                index = down ? 0 : lines(page).count - 1
            }
            let target = lines(page)[index]
            // 换到另一栏时，按栏内的相对位置对齐
            let x = x - line.origin + target.origin
            guard !target.zones.isEmpty else { return nearest(to: CGPoint(x: x, y: target.baseline - 3), in: target) }
            // 表格里这一格在这一截可能没有字，接着往下找
            let y = down ? target.frame.minY + 1 : target.frame.maxY - 1
            let zone = target.zones.filter { $0.frame.contains(CGPoint(x: min(max(x, target.frame.minX + 1), target.frame.maxX - 1), y: y)) }.max { $0.path.count < $1.path.count }
            guard let zone, target.spots.contains(where: { zone.contains($0.path) }) else { continue }
            return target.spots.filter { zone.contains($0.path) }.min { score($0, x, y) < score($1, x, y) }.map { self.caret(for: $0, in: target) }
        }
    }

    private func zone(of caret: Caret, in line: LaidLine) -> Zone? {
        line.zones.filter { $0.contains(caret.path) }.max { $0.path.count < $1.path.count }
    }

    private func score(_ s: Spot, _ x: CGFloat, _ y: CGFloat) -> CGFloat { abs(s.x - x) + abs((s.top + s.bottom) / 2 - y) * 2 }

    /// 所在行的首尾，只取正文层的位置；在表格里是这一格的那一行。
    func lineEdge(of caret: Caret, end: Bool) -> Caret? {
        guard let here = place(of: caret) else { return nil }
        let line = pages[here.page].all[here.line], depth = max(zone(of: caret, in: line).map { $0.path.count + 1 } ?? 0, document.notePlace(at: caret).map { $0.caret.path.count + 1 } ?? 0), path = Array(caret.path.prefix(depth))
        let level = line.spots.filter { $0.path == path }
        // 一格里有几行时取竖向最近的一行
        let near = level.map { abs($0.bottom - here.spot.bottom) }.min() ?? 0
        let spots = depth == 0 ? level : level.filter { abs($0.bottom - here.spot.bottom) < near + 2 }
        return (end ? spots.max { $0.offset < $1.offset } : spots.min { $0.offset < $1.offset }).map { self.caret(for: $0, in: line) }
    }

    /// 几个单元格的范围，跨格选择时涂底色用。
    func rects(of cells: Set<Int>, in place: TablePlace, page: Int) -> [CGRect] {
        guard pages.indices.contains(page), let table = document.table(at: place) else { return [] }
        return pages[page].lines.filter { $0.paragraph == place.paragraph }.flatMap(\.zones).filter { zone in
            zone.path == place.path && zone.offset == place.offset && table.place(of: zone.slots.lowerBound).map { cells.contains($0.cell) } == true
        }.map(\.frame)
    }

    /// 某一点附近的表格竖线。整张表最左边的线不算，拖它没有意义。
    func columnLine(at point: CGPoint, page: Int, slack: CGFloat) -> ColumnLine? {
        guard pages.indices.contains(page) else { return nil }
        for line in pages[page].lines where !line.zones.isEmpty {
            for zone in line.zones where point.y > zone.frame.minY && point.y < zone.frame.maxY {
                let isRight = abs(zone.frame.maxX - point.x) < slack
                guard isRight || abs(zone.frame.minX - point.x) < slack else { continue }
                var place = TablePlace(paragraph: line.paragraph, path: zone.path, offset: zone.offset, cell: 0, line: 0)
                guard let table = document.table(at: place), let at = table.place(of: zone.slots.lowerBound) else { continue }
                place.cell = at.cell
                let cell = table.cells[at.cell], index = isRight ? cell.columnEnd : cell.column
                let width = table.widths[cell.column..<cell.columnEnd].reduce(0, +)
                if index > 0 { return ColumnLine(place: place, index: index, x: isRight ? zone.frame.maxX : zone.frame.minX, scale: zone.frame.width / max(CGFloat(width), 1)) }
            }
        }
        return nil
    }

    /// 选区底色。正文按整行高度，公式槽内按槽的高度。
    func rects(of range: CaretRange, page: Int) -> [CGRect] {
        guard !range.isEmpty, pages.indices.contains(page) else { return [] }
        let depth = range.start.path.count
        return pages[page].all.compactMap { line in
            guard range.paragraphs.contains(line.paragraph) else { return nil }
            let lower = line.paragraph == range.start.paragraph ? range.start.offset : 0
            let upper = line.paragraph == range.end.paragraph ? range.end.offset : Int.max
            let edge = line.spots.filter { $0.path == range.start.path && $0.offset >= lower && $0.offset <= upper }
            guard let left = edge.map(\.x).min(), var right = edge.map(\.x).max() else { return nil }
            // 跨段时带上段落标记，空段也看得出被选中
            if line.isParagraphEnd, line.paragraph < range.end.paragraph { right += 8 }
            guard right > left else { return nil }
            if depth == 0 { return CGRect(x: left, y: line.frame.minY, width: right - left, height: line.frame.height) }
            let inside = line.spots.filter {
                $0.path.count >= depth && Array($0.path.prefix(depth)) == range.start.path
                    && ($0.path.count == depth ? $0.offset >= lower && $0.offset <= upper : $0.path[depth].offset >= lower && $0.path[depth].offset < upper)
            }
            let top = inside.map(\.top).min()!, bottom = inside.map(\.bottom).max()!
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
    }
}
