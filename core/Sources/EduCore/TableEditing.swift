import CoreBase
/// 表格的结构：增删行列、合并拆分。改完后单元格仍按先行后列排，和光标的走法一致。
public extension Table {
    init(rows: Int, columns: Int, width: Double, height: Double = 20, style: ParagraphStyle) {
        let cells = (0..<rows).flatMap { r in
            (0..<columns).map { c in Cell(column: c, row: r, columnEnd: c + 1, rowEnd: r + 1, paragraphs: [Paragraph(kind: .body, content: [], style: style)]) }
        }
        self.init(widths: Array(repeating: width / Double(columns), count: columns), heights: Array(repeating: height, count: rows), cells: cells)
    }

    private mutating func settle() {
        cells.sort { ($0.row, $0.column) < ($1.row, $1.column) }
        // 结构变了，不能再照抄 .wsd 原件里的表格
        origin = nil
    }

    /// 新格沿用旁边那一格的外观，内容为空。
    private static func blank(like cell: Cell, column: Range<Int>, row: Range<Int>) -> Cell {
        var new = cell
        (new.column, new.columnEnd, new.row, new.rowEnd) = (column.lowerBound, column.upperBound, row.lowerBound, row.upperBound)
        var p = cell.paragraphs.first ?? Paragraph(kind: .body, content: [], style: ParagraphStyle())
        (p.id, p.content, p.figure, p.item, p.question) = (UUID(), [], nil, .none, nil)
        new.paragraphs = [p]
        new.formula = nil
        for side in 4..<6 { new.setLine(side, nil) }
        return new
    }

    /// 在第 at 行之前插入一行，at 等于行数时加在最后。跨过这里的格变高。
    mutating func insertRow(at index: Int) {
        let like = max(min(index, heights.count) - 1, 0), source = index < heights.count && index == 0 ? 0 : like
        let models = cells.filter { $0.row <= source && $0.rowEnd > source }
        for i in cells.indices {
            let old = cells[i]
            if old.row >= index { cells[i].row += 1 }
            if old.rowEnd > index { cells[i].rowEnd += 1 }
        }
        for m in models where !(m.row < index && m.rowEnd > index) {
            cells.append(Self.blank(like: m, column: m.column..<m.columnEnd, row: index..<(index + 1)))
        }
        heights.insert(heights[source], at: index)
        shiftFormulas(rows: { $0 >= index ? $0 + 1 : $0 }, columns: { $0 })
        settle()
    }

    /// 新列和旁边那一列一样宽；整张表比 room 宽时各列一起缩窄。
    mutating func insertColumn(at index: Int, room: Double) {
        let source = index == 0 ? 0 : index - 1, models = cells.filter { $0.column <= source && $0.columnEnd > source }
        for i in cells.indices {
            let old = cells[i]
            if old.column >= index { cells[i].column += 1 }
            if old.columnEnd > index { cells[i].columnEnd += 1 }
        }
        for m in models where !(m.column < index && m.columnEnd > index) {
            cells.append(Self.blank(like: m, column: index..<(index + 1), row: m.row..<m.rowEnd))
        }
        let before = widths.reduce(0, +), limit = max(before, room)
        widths.insert(widths[source], at: index)
        let total = widths.reduce(0, +)
        if fillsWidth != true, total > limit { widths = widths.map { $0 * limit / total } }
        shiftFormulas(rows: { $0 }, columns: { $0 >= index ? $0 + 1 : $0 })
        settle()
    }

    mutating func removeRows(_ rows: ClosedRange<Int>) {
        for r in rows.reversed() where heights.count > 1 {
            cells.removeAll { $0.row == r && $0.rowEnd == r + 1 }
            for i in cells.indices {
                if cells[i].row > r { cells[i].row -= 1 }
                if cells[i].rowEnd > r { cells[i].rowEnd -= 1 }
            }
            heights.remove(at: r)
            shiftFormulas(rows: { $0 == r ? nil : $0 > r ? $0 - 1 : $0 }, columns: { $0 })
        }
        settle()
    }

    mutating func removeColumns(_ columns: ClosedRange<Int>) {
        for c in columns.reversed() where widths.count > 1 {
            cells.removeAll { $0.column == c && $0.columnEnd == c + 1 }
            for i in cells.indices {
                if cells[i].column > c { cells[i].column -= 1 }
                if cells[i].columnEnd > c { cells[i].columnEnd -= 1 }
            }
            widths.remove(at: c)
            shiftFormulas(rows: { $0 }, columns: { $0 == c ? nil : $0 > c ? $0 - 1 : $0 })
        }
        settle()
    }

    /// 包住这些格的矩形里的全部格；有合并过的格伸出去时，矩形跟着扩大。
    func region(_ picked: Set<Int>) -> Set<Int> {
        var picked = picked
        while true {
            let own = picked.map { cells[$0] }
            guard let left = own.map(\.column).min(), let right = own.map(\.columnEnd).max(), let top = own.map(\.row).min(), let bottom = own.map(\.rowEnd).max() else { return picked }
            let all = Set(cells.indices.filter { cells[$0].column < right && cells[$0].columnEnd > left && cells[$0].row < bottom && cells[$0].rowEnd > top })
            if all == picked { return all }
            picked = all
        }
    }

    /// 合并成一格，各格的内容依次接在一起。返回合并后是第几格。
    @discardableResult
    mutating func merge(_ picked: Set<Int>) -> Int? {
        let all = region(picked).sorted()
        guard all.count > 1, let first = all.first else { return nil }
        let own = all.map { cells[$0] }
        var new = cells[first]
        (new.column, new.columnEnd) = (own.map(\.column).min()!, own.map(\.columnEnd).max()!)
        (new.row, new.rowEnd) = (own.map(\.row).min()!, own.map(\.rowEnd).max()!)
        let filled = own.flatMap(\.paragraphs).filter { !$0.content.isEmpty }
        new.paragraphs = filled.isEmpty ? [cells[first].paragraphs[0]] : filled
        // 合并后内容接在一起，不再是算出来的数
        if filled.count > 1 { new.formula = nil }
        // 四边取最外面那几格的线
        for (side, cell) in [(0, own.first { $0.column == new.column }), (1, own.first { $0.row == new.row }), (2, own.first { $0.columnEnd == new.columnEnd }), (3, own.first { $0.rowEnd == new.rowEnd })] {
            guard let cell else { continue }
            new.setLine(side, cell.line(side))
        }
        let corner = (new.row, new.column)
        for i in all.reversed() { cells.remove(at: i) }
        cells.append(new)
        settle()
        return cells.firstIndex { ($0.row, $0.column) == corner }
    }

    /// 拆成左右（或上下）两格，内容留在前一格。没有现成的分界时把这一列（行）从中间分开。
    mutating func split(_ index: Int, intoRows: Bool) {
        let cell = cells[index]
        if intoRows ? cell.rowEnd - cell.row == 1 : cell.columnEnd - cell.column == 1 {
            if intoRows {
                let r = cell.row
                for i in cells.indices {
                    if cells[i].row > r { cells[i].row += 1 }
                    if cells[i].rowEnd > r { cells[i].rowEnd += 1 }
                }
                heights.insert(heights[r], at: r)
                shiftFormulas(rows: { $0 > r ? $0 + 1 : $0 }, columns: { $0 })
            } else {
                let c = cell.column
                for i in cells.indices {
                    if cells[i].column > c { cells[i].column += 1 }
                    if cells[i].columnEnd > c { cells[i].columnEnd += 1 }
                }
                widths[c] /= 2
                widths.insert(widths[c], at: c)
                shiftFormulas(rows: { $0 }, columns: { $0 > c ? $0 + 1 : $0 })
            }
        }
        var first = cells[index]
        if intoRows {
            let middle = (first.row + first.rowEnd) / 2
            cells.append(Self.blank(like: first, column: first.column..<first.columnEnd, row: middle..<first.rowEnd))
            first.rowEnd = middle
        } else {
            let middle = (first.column + first.columnEnd) / 2
            cells.append(Self.blank(like: first, column: middle..<first.columnEnd, row: first.row..<first.rowEnd))
            first.columnEnd = middle
        }
        cells[index] = first
        settle()
    }

    /// 拖动第 index 条竖线。最右边的线改变整张表的宽度，里面的线只在左右两列之间分。
    mutating func moveColumnLine(_ index: Int, by delta: Double) {
        let least = 8.0
        guard index > 0, index <= widths.count else { return }
        let room = index < widths.count ? widths[index] - least : .infinity
        let d = min(max(delta, least - widths[index - 1]), room)
        widths[index - 1] += d
        if index < widths.count { widths[index] -= d }
        settle()
    }

    enum Borders: String, CaseIterable, Sendable { case all, outer, none }

    /// 给选中的格画线。相邻两格共用的那条线两边都要改，否则另一格还会画。
    mutating func setBorders(_ kind: Borders, _ line: Cell.Line, in picked: Set<Int>) {
        let all = region(picked), own = all.map { cells[$0] }
        guard let left = own.map(\.column).min(), let right = own.map(\.columnEnd).max(), let top = own.map(\.row).min(), let bottom = own.map(\.rowEnd).max() else { return }
        for i in cells.indices {
            let c = cells[i], isIn = all.contains(i)
            let spansRows = c.row < bottom && c.rowEnd > top, spansColumns = c.column < right && c.columnEnd > left
            let edges = [(0, c.column, left, right, spansRows), (1, c.row, top, bottom, spansColumns), (2, c.columnEnd, left, right, spansRows), (3, c.rowEnd, top, bottom, spansColumns)]
            for (side, at, low, high, touches) in edges where touches && at >= low && at <= high {
                let isOuter = at == low || at == high
                guard isIn || isOuter else { continue }
                cells[i].setLine(side, kind == .all || kind == .outer && isOuter ? line : nil)
            }
        }
        origin = nil
    }

    enum Diagonal: String, CaseIterable, Sendable {
        /// 从左上到右下、从右上到左下
        case down, up
        var side: Int { self == .down ? 4 : 5 }
    }

    /// 给选中的格画斜线，都有了就去掉。空格子顺便分成两段，字正好在斜线两边（自定，EE 只画线）。
    mutating func toggleDiagonal(_ kind: Diagonal, _ line: Cell.Line, in picked: Set<Int>) {
        let isOn = picked.allSatisfy { cells[$0].line(kind.side) != nil }
        for i in picked {
            cells[i].setLine(kind.side, isOn ? nil : line)
            guard !isOn, cells[i].paragraphs.count == 1, cells[i].paragraphs[0].content.isEmpty else { continue }
            var second = cells[i].paragraphs[0]
            second.id = UUID()
            cells[i].paragraphs[0].style.align = kind == .down ? .right : .left
            second.style.align = kind == .down ? .left : .right
            cells[i].paragraphs.append(second)
        }
        origin = nil
    }
}

extension Table.Cell {
    mutating func setLine(_ side: Int, _ line: Line?) {
        // 没有斜线时只记四边
        while borders.count <= side { borders.append(false) }
        borders[side] = line != nil
        while borders.count > 4, borders.last == false { borders.removeLast() }
        guard let line, line != .standard || lines != nil else { return }
        var own = lines ?? [nil, nil, nil, nil]
        while own.count <= max(side, 3) { own.append(nil) }
        own[side] = line == .standard ? nil : line
        lines = own.allSatisfy { $0 == nil } ? nil : own
    }
}

/// 光标所在的表格，以及它在文档里的位置。
public struct TablePlace: Hashable, Sendable {
    public var paragraph: Int
    /// 表格所在的列表，以及它在列表里的位置
    public var path: [CaretStep]
    public var offset: Int
    /// 光标在第几格的第几段
    public var cell: Int
    public var line: Int

    public init(paragraph: Int, path: [CaretStep], offset: Int, cell: Int, line: Int) {
        (self.paragraph, self.path, self.offset, self.cell, self.line) = (paragraph, path, offset, cell, line)
    }

    public func caret(_ slot: Int, offset at: Int = 0) -> Caret { Caret(paragraph: paragraph, path: path + [CaretStep(offset: offset, slot: slot)], offset: at) }
}

public extension Document {
    func table(at place: TablePlace) -> Table? {
        if case .table(let table)? = paragraphs[place.paragraph].content.list(at: place.path)?.unit(at: place.offset) { table } else { nil }
    }

    /// 光标在表格里时，最里面的那张表。
    func tablePlace(at caret: Caret) -> TablePlace? {
        guard paragraphs.indices.contains(caret.paragraph) else { return nil }
        for depth in caret.path.indices.reversed() {
            let step = caret.path[depth], path = Array(caret.path[..<depth])
            if case .table(let table)? = paragraphs[caret.paragraph].content.list(at: path)?.unit(at: step.offset), let at = table.place(of: step.slot) {
                return TablePlace(paragraph: caret.paragraph, path: path, offset: step.offset, cell: at.cell, line: at.paragraph)
            }
        }
        return nil
    }

    /// 选区跨了几格时，这几格；在一格里面选字时为 nil。
    func cellSelection(_ selection: CaretSelection) -> (place: TablePlace, cells: Set<Int>)? {
        let a = selection.anchor, b = selection.head
        guard a.paragraph == b.paragraph else { return nil }
        for depth in 0..<min(a.path.count, b.path.count) {
            let (x, y) = (a.path[depth], b.path[depth])
            if x == y { continue }
            guard x.offset == y.offset else { return nil }
            let place = TablePlace(paragraph: a.paragraph, path: Array(a.path[..<depth]), offset: x.offset, cell: 0, line: 0)
            guard let table = table(at: place), let first = table.place(of: x.slot), let last = table.place(of: y.slot), first.cell != last.cell else { return nil }
            var own = place
            (own.cell, own.line) = (first.cell, first.paragraph)
            return (own, table.region([first.cell, last.cell]))
        }
        return nil
    }

    /// 表格命令作用的格：选中的几格，没有选区时是光标所在的格。
    func cells(for selection: CaretSelection) -> (place: TablePlace, cells: Set<Int>)? {
        cellSelection(selection) ?? tablePlace(at: selection.head).map { ($0, [$0.cell]) }
    }

    mutating func updateTable(at place: TablePlace, _ body: (inout Table) -> Void) {
        guard var table = table(at: place) else { return }
        body(&table)
        paragraphs[place.paragraph].content.updateList(at: place.path) { $0 = $0.replacing(place.offset..<(place.offset + 1), with: [.table(table)]) }
    }

    /// 清掉选中的内容，返回光标。跨格选择时只清空这些格，表格留着。
    @discardableResult
    mutating func clear(_ selection: CaretSelection) -> Caret {
        guard !selection.isEmpty else { return selection.head }
        guard let (place, cells) = cellSelection(selection) else { return delete(selection.range) }
        updateTable(at: place) { table in
            for i in cells {
                table.cells[i].paragraphs = [table.cells[i].paragraphs[0]]
                table.cells[i].paragraphs[0].content = []
            }
        }
        guard let table = table(at: place) else { return selection.head }
        return place.caret(table.slot(cell: cells.min() ?? 0, paragraph: 0))
    }

    /// 选区换成一个个可以单独处理的范围：跨格选择时每格每段一个。
    func ranges(of selection: CaretSelection) -> [CaretRange] {
        guard let (place, cells) = cellSelection(selection), let table = table(at: place) else { return [selection.range] }
        return cells.sorted().flatMap { i in
            table.cells[i].paragraphs.indices.map { line in
                let slot = table.slot(cell: i, paragraph: line)
                return CaretRange(place.caret(slot), place.caret(slot, offset: table.cells[i].paragraphs[line].content.length))
            }
        }
    }

    /// 光标所在的段落，在表格里就是格里的那一段，在注释里就是那一行注文。
    func innerParagraph(at caret: Caret) -> Paragraph {
        if let place = notePlace(at: caret) { return Paragraph(kind: .body, content: place.note.rows[place.row], style: noteStyle) }
        guard let place = tablePlace(at: caret), let table = table(at: place) else { return paragraphs[caret.paragraph] }
        return table.cells[place.cell].paragraphs[place.line]
    }

    /// 选区涉及的段落，范围和 updateParagraphs 一样
    func innerParagraphs(in selection: CaretSelection) -> [Paragraph] {
        var copy = self, out: [Paragraph] = []
        copy.updateParagraphs(in: selection) { out.append($0) }
        return out
    }

    /// 改选区涉及的段落；光标或选区在表格里时改格里的段落。
    mutating func updateParagraphs(in selection: CaretSelection, _ body: (inout Paragraph) -> Void) {
        guard let (place, cells) = cells(for: selection) else {
            for i in selection.range.paragraphs { body(&paragraphs[i]) }
            return
        }
        let isWhole = cellSelection(selection) != nil
        updateTable(at: place) { table in
            for i in cells {
                for line in table.cells[i].paragraphs.indices where isWhole || line == place.line { body(&table.cells[i].paragraphs[line]) }
            }
        }
    }

    /// 格里回车：分成两段。
    internal mutating func splitCellParagraph(at caret: Caret) -> Caret? {
        guard let place = tablePlace(at: caret), caret.path.count == place.path.count + 1 else { return nil }
        updateTable(at: place) { table in
            var next = table.cells[place.cell].paragraphs[place.line]
            table.cells[place.cell].paragraphs[place.line].content = next.content.slice(0..<caret.offset)
            (next.id, next.content) = (UUID(), next.content.slice(caret.offset..<next.content.length))
            table.cells[place.cell].paragraphs.insert(next, at: place.line + 1)
        }
        return place.caret(caret.path.last!.slot + 1)
    }

    /// 格里一段的开头退格：并到上一段。格的开头不动，返回 nil。
    internal mutating func joinCellParagraph(at caret: Caret) -> Caret? {
        guard let place = tablePlace(at: caret), caret.path.count == place.path.count + 1, place.line > 0 else { return nil }
        var end = 0
        updateTable(at: place) { table in
            let gone = table.cells[place.cell].paragraphs.remove(at: place.line)
            end = table.cells[place.cell].paragraphs[place.line - 1].content.length
            table.cells[place.cell].paragraphs[place.line - 1].content = table.cells[place.cell].paragraphs[place.line - 1].content.joined(with: gone.content)
        }
        return place.caret(caret.path.last!.slot - 1, offset: end)
    }

    /// 插入表格。表格单独占一段；光标停在第一格。
    mutating func insert(_ table: Table, at caret: Caret) -> Caret {
        guard caret.path.isEmpty else {
            let end = insert([.table(table)], at: caret)
            return Caret(paragraph: end.paragraph, path: end.path + [CaretStep(offset: end.offset - 1, slot: 0)])
        }
        var i = caret.paragraph
        if !paragraphs[i].content.isEmpty {
            // 有字的段从光标处分开，表格放在中间
            let atEnd = caret.offset >= paragraphs[i].content.length
            if caret.offset > start(of: i).offset, let next = insertNewline(at: caret) { i = next.paragraph }
            if !(atEnd && paragraphs[i].content.isEmpty) { paragraphs.insert(holder(like: i), at: i) }
        }
        paragraphs[i] = holder(like: i, id: paragraphs[i].id)
        paragraphs[i].content = [.table(table)]
        // 表格后面总留一段，方便接着打字
        if i + 1 == paragraphs.count { paragraphs.append(holder(like: i)) }
        return Caret(paragraph: i, path: [CaretStep(offset: 0, slot: 0)])
    }

    private func holder(like i: Int, id: UUID = UUID()) -> Paragraph {
        var p = paragraphs[i]
        (p.id, p.content, p.figure, p.item, p.optionColumns) = (id, [], nil, .none, nil)
        if p.kind != .answer, p.kind != .analysis { p.kind = p.question == nil ? .body : .stem }
        p.style.firstLineIndent = 0
        return p
    }
}
