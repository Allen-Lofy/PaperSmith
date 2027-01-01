import CoreBase
/// 表格里的公式。EE 的表格没有这项功能，写法和规则都是自定的，尽量和 Word、电子表格一样：
/// 列用字母、行用数字，`SUM(B2:B9)`、`AVERAGE(LEFT)`、`(B2+C2)/2`，函数名也可以写中文。
public extension Table {
    struct Formula: Codable, Hashable, Sendable {
        public var text: String
        /// 最多几位小数
        public var digits: Int
        /// 上次算出来写进格子的字。格子里的字和它不同，说明被人改过，公式就不要了
        public var result = ""
        public init(_ text: String, digits: Int = 2) { (self.text, self.digits) = (text, digits) }
    }

    /// 列的字母：A…Z、AA…
    static func columnName(_ column: Int) -> String {
        var n = column, name = ""
        repeat { name = String(UnicodeScalar(UInt8(65 + n % 26))) + name; n = n / 26 - 1 } while n >= 0
        return name
    }

    func address(of cell: Int) -> String { Self.columnName(cells[cell].column) + String(cells[cell].row + 1) }

    private func index(at spot: Calculator.Cell) -> Int? {
        cells.firstIndex { $0.column <= spot.column && spot.column < $0.columnEnd && $0.row <= spot.row && spot.row < $0.rowEnd }
    }

    /// 格子里的数。整格只有一个数或一个算式才算，“第 1 组”这样的不算
    private func plainNumber(_ cell: Int) -> Quantity? {
        let filled = cells[cell].paragraphs.filter { !$0.content.isEmpty }
        guard filled.count == 1, filled[0].plainText.contains(where: { $0.isNumber }) else { return nil }
        // 千分位的逗号不当作分隔
        let content = filled[0].content.map { item in item.run.map { Inline.run($0.text.swapping(",", for: "").swapping("，", for: ""), $0.mode, $0.format) } ?? item }
        return try? content.calculated()
    }

    /// 这一格的公式是不是对左边（上面）的一串格子算的
    private func runs(_ i: Int, _ side: Calculator.Area) -> Bool {
        guard let text = cells[i].formula?.text else { return false }
        let words = side == .left ? ["LEFT", "左边", "左侧"] : ["ABOVE", "上面", "上方"]
        if words.contains(where: text.uppercased().contains) { return true }
        return Self.references(text).contains { a, b in
            guard let b, a != b else { return false }
            return side == .left ? a.row == cells[i].row && b.row == cells[i].row : a.column == cells[i].column && b.column == cells[i].column
        }
    }

    /// 按公式算某一格。公式引用的格自己也有公式时先算它。
    func value(of text: String, in cell: Int, visited: Set<Int> = []) throws -> Quantity {
        guard !visited.contains(cell) else { throw CalculationError.cycle }
        let visited = visited.union([cell])
        func number(_ i: Int) throws -> Quantity? {
            guard i != cell else { throw CalculationError.cycle }
            if let f = cells[i].formula { return try value(of: f.text, in: i, visited: visited) }
            return plainNumber(i)
        }
        func find(_ spot: Calculator.Cell) throws -> Int {
            guard let i = index(at: spot) else { throw CalculationError.reference(Self.columnName(spot.column) + String(spot.row + 1)) }
            return i
        }
        /// 往一个方向走，空格跳过，遇到文字（表头）停下。沿途本来就是往同一方向算出来的数（例如总分）不重复算进去
        func run(_ spots: [Calculator.Cell], _ side: Calculator.Area) throws -> [Quantity] {
            var out: [Quantity] = [], seen = Set<Int>()
            for spot in spots {
                guard let i = index(at: spot), i != cell, seen.insert(i).inserted, !runs(i, side) else { continue }
                if let v = try number(i) { out.append(v) } else if !cells[i].paragraphs.allSatisfy(\.content.isEmpty) { break }
            }
            return out.reversed()
        }
        let own = cells[cell], body = text.trimmedSpaces()
        return try Calculator.value(body.hasPrefix("=") || body.hasPrefix("＝") ? String(body.dropFirst()) : body, lookup: { try number(find($0)) }) { area in
            switch area {
            case .above: return try run((0..<own.row).reversed().map { .init(column: own.column, row: $0) }, .above)
            case .left: return try run((0..<own.column).reversed().map { .init(column: $0, row: own.row) }, .left)
            case .range(let a, let b):
                _ = try (find(a), find(b))
                let columns = min(a.column, b.column)...max(a.column, b.column), rows = min(a.row, b.row)...max(a.row, b.row)
                var out: [Quantity] = []
                for (i, c) in cells.enumerated() where columns.contains(c.column) && rows.contains(c.row) { if let v = try number(i) { out.append(v) } }
                return out
            }
        }
    }

    /// 给几格设公式，nil 为去掉公式、留下现在的数。
    mutating func setFormula(_ formula: Formula?, in picked: Set<Int>) {
        for i in picked {
            guard var new = formula else { cells[i].formula = nil; continue }
            // 结果只有一段，沿用原来的外观
            let kept = cells[i].paragraphs[0]
            new.result = kept.plainText
            (cells[i].paragraphs, cells[i].formula) = ([kept], new)
        }
        origin = nil
        calculate()
    }

    /// 重新算所有公式。返回有没有变
    @discardableResult
    mutating func calculate() -> Bool {
        let picked = cells.indices.filter { cells[$0].formula != nil }
        guard !picked.isEmpty else { return false }
        var changed = false
        for i in picked where cells[i].paragraphs.map(\.plainText).joined(separator: "\n") != cells[i].formula!.result {
            cells[i].formula = nil
            changed = true
        }
        for i in picked {
            guard let f = cells[i].formula else { continue }
            let result = (try? value(of: f.text, in: i))?.decimal(digits: f.digits) ?? "错误"
            guard result != f.result else { continue }
            let format = cells[i].paragraphs[0].content.first?.run?.format ?? TextFormat()
            cells[i].paragraphs[0].content = [.run(result, .normal, format)]
            cells[i].formula?.result = result
            changed = true
        }
        return changed
    }

    /// 插入或删除行列后，公式里的地址跟着变。map 给出原来第几行（列）现在是第几行（列），被删掉的为 nil。
    internal mutating func shiftFormulas(rows: (Int) -> Int?, columns: (Int) -> Int?) {
        for i in cells.indices {
            guard let f = cells[i].formula else { continue }
            cells[i].formula?.text = Self.shifted(f.text, rows: rows, columns: columns)
        }
    }

    /// 公式里的一个地址，$ 表示填到别的格时不挪
    private struct Reference { var column: Int, row: Int, fixesColumn: Bool, fixesRow: Bool
        var name: String { (fixesColumn ? "$" : "") + Table.columnName(column) + (fixesRow ? "$" : "") + String(row + 1) }
    }
    private static let addresses = try! TextPattern("(?<![A-Za-z$])(\\$?)([A-Za-z]{1,2})(\\$?)([1-9][0-9]{0,3})(?:\\s*[:：]\\s*(\\$?)([A-Za-z]{1,2})(\\$?)([1-9][0-9]{0,3}))?(?![A-Za-z0-9(])")

    /// 把每个地址或每片格子换成新的写法
    private static func replacingReferences(_ text: String, _ change: (Reference, Reference?) -> String) -> String {
        var out = "", from = 0
        for match in addresses.matches(in: text) {
            out += text.part(from..<match.range.lowerBound)
            from = match.range.upperBound
            func reference(_ n: Int) -> Reference? {
                guard match.groups[n + 1] != nil else { return nil }
                let part = (n..<n + 4).map { match.groups[$0].map(text.part) ?? "" }
                return .init(column: part[1].uppercased().unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1, row: Int(part[3])! - 1, fixesColumn: !part[0].isEmpty, fixesRow: !part[2].isEmpty)
            }
            out += change(reference(1)!, reference(5))
        }
        return out + text.part(from..<text.utf16.count)
    }

    private static func references(_ text: String) -> [(Calculator.Cell, Calculator.Cell?)] {
        var out: [(Calculator.Cell, Calculator.Cell?)] = []
        _ = replacingReferences(text) { a, b in out.append((.init(column: a.column, row: a.row), b.map { .init(column: $0.column, row: $0.row) })); return "" }
        return out
    }

    /// 同一条公式填到别的格：没有 $ 的地址跟着挪
    static func filled(_ text: String, rows: Int, columns: Int) -> String {
        func move(_ r: Reference) -> String {
            var r = r
            if !r.fixesColumn { r.column = max(r.column + columns, 0) }
            if !r.fixesRow { r.row = max(r.row + rows, 0) }
            return r.name
        }
        return replacingReferences(text) { a, b in move(a) + (b.map { ":" + move($0) } ?? "") }
    }

    private static func shifted(_ text: String, rows: (Int) -> Int?, columns: (Int) -> Int?) -> String {
        replacingReferences(text) { a, b in
            var (a, b) = (a, b)
            guard let end = b else {
                guard let c = columns(a.column), let r = rows(a.row) else { return "已删除" }
                (a.column, a.row) = (c, r)
                return a.name
            }
            // 一片格子删掉一部分时缩小，全删掉才算错
            let wide = (min(a.column, end.column)...max(a.column, end.column)).compactMap(columns), tall = (min(a.row, end.row)...max(a.row, end.row)).compactMap(rows)
            guard let left = wide.min(), let right = wide.max(), let top = tall.min(), let bottom = tall.max() else { return "已删除" }
            (a.column, a.row, b!.column, b!.row) = (left, top, right, bottom)
            return a.name + ":" + b!.name
        }
    }
}

extension Table.Formula {
    /// .wsd 没有放公式的地方：格子里放一个 0.1 毫米大、全透明的浮动图，公式记在图里（自定）。EE 显示不受影响
    static let keyword = "EduEditor-Formula"
}

public extension Document {
    /// 重算正文里各个表格的公式。没有公式时几乎不花时间。
    mutating func calculateTables() {
        func hasFormula(_ list: [Inline]) -> Bool { list.contains { if case .table(let t) = $0 { t.cells.contains { $0.formula != nil } } else { false } } }
        for i in paragraphs.indices where hasFormula(paragraphs[i].content) {
            for (n, item) in paragraphs[i].content.enumerated() {
                guard case .table(var table) = item, table.calculate() else { continue }
                paragraphs[i].content[n] = .table(table)
            }
        }
    }
}

extension Document {
    /// 写 .wsd 前，给有公式的格、有自己动画的段放上小标记。
    mutating func stamp() {
        func mark(_ png: Data, _ name: String) -> Inline {
            var figure = Figure(width: 0.3, height: 0.3)
            figure.pictures = [.init(name: name, frame: [0, 0, 0.3, 0.3])]
            figure.offset = [0, 0]
            (figures[name], pictures[name]) = (figure, png)
            return .figure(name)
        }
        for i in paragraphs.indices {
            if let play = paragraphs[i].play, let png = WsdLink.png(play, PlayRule.keyword) { paragraphs[i].content.append(mark(png, "\(PlayRule.keyword)-\(i)")) }
            for (n, item) in paragraphs[i].content.enumerated() {
                guard case .table(var table) = item, table.cells.contains(where: { $0.formula != nil }) else { continue }
                for c in table.cells.indices {
                    guard let formula = table.cells[c].formula, let png = WsdLink.png(formula, Table.Formula.keyword) else { continue }
                    table.cells[c].paragraphs[0].content.append(mark(png, "\(Table.Formula.keyword)-\(i)-\(n)-\(c)"))
                }
                paragraphs[i].content[n] = .table(table)
            }
        }
    }
}
