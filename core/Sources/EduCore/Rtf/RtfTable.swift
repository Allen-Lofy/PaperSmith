import CoreBase

final class RtfTable {
    private struct Cell {
        var edge = 0, horizontal = 0, vertical = 0
        var fill: String?, align: String?, borders: [String: String] = [:]
    }
    private struct Row {
        var left = 0, height = 0, align = "left", header = false
        var definitions: [Cell] = [], cells: [[String]] = []
    }

    var blocks: [String] = []
    private var cell = Cell(), row = Row(), rows: [Row] = []
    private var border: String?, totalCells = 0

    func resetDefinition() {
        (row.left, row.height, row.align, row.header) = (0, 0, "left", false)
        row.definitions.removeAll(keepingCapacity: true)
        (cell, border) = (Cell(), nil)
    }

    func control(_ name: String, _ n: Int?, color: (Int) -> String?) -> Bool {
        let value = n ?? 1
        let side = name.hasPrefix("clbrdr") ? Rtf.sides[String(name.dropFirst(6))] : ["cldgll": "tl2br", "cldglu": "tr2bl"][name]
        if let side { border = side; cell.borders[side] = "nil"; return true }
        if name.hasPrefix("brdr"), let border {
            if name == "brdrnil" || name == "brdrnone" { cell.borders[border] = "nil" }
            else if name != "brdrw", name != "brdrcf" { cell.borders[border] = "single" }
            return true
        }
        switch name {
        case "trleft": row.left = max(-60_000, min(60_000, value))
        case "trrh": row.height = min(30_000, abs(value))
        case "trql", "trqr", "trqc": row.align = Rtf.alignments["q" + String(name.dropFirst(3))] ?? "left"
        case "trhdr": row.header = value != 0
        case "clmgf", "clmrg": cell.horizontal = name == "clmgf" ? 1 : 2
        case "clvmgf", "clvmrg": cell.vertical = name == "clvmgf" ? 1 : 2
        case "clcbpat": cell.fill = color(value)
        case "clvertalt", "clvertalc", "clvertalb": cell.align = ["clvertalt": "top", "clvertalc": "center", "clvertalb": "bottom"][name]
        case "cellx":
            if row.definitions.count <= 256 {
                cell.edge = min(120_000, max(-60_000, value))
                row.definitions.append(cell)
            }
            (cell, border) = (Cell(), nil)
        default: return false
        }
        return true
    }

    func finishCell() throws {
        guard row.cells.count < 256 else { throw Rtf.Failure.tooLarge }
        row.cells.append(blocks)
        blocks = []
    }

    func finishRow() throws {
        if !blocks.isEmpty { try finishCell() }
        let count = max(row.cells.count, row.definitions.count)
        guard count <= 256, rows.count < 4096, totalCells + count <= 16_000 else { throw Rtf.Failure.tooLarge }
        totalCells += count
        if count > 0 { rows.append(row) }
        row = Row()
        (cell, border) = (Cell(), nil)
    }

    func xml() throws -> String {
        if !blocks.isEmpty || !row.cells.isEmpty || !row.definitions.isEmpty { try finishRow() }
        guard let first = rows.first else { return "" }
        var edges: Set<Int> = [0]
        for r in rows.indices {
            var last = 0
            let count = max(rows[r].cells.count, rows[r].definitions.count)
            for c in 0..<count {
                if c >= rows[r].definitions.count { rows[r].definitions.append(Cell(edge: rows[r].left + last + 1000)) }
                let end = max(last + 1, rows[r].definitions[c].edge - rows[r].left)
                edges.insert(end)
                rows[r].definitions[c].edge = end
                last = end
            }
        }
        guard edges.count <= 257, edges.count * rows.count <= 70_000 else { throw Rtf.Failure.tooLarge }
        let grid = edges.sorted(), indices = Dictionary(uniqueKeysWithValues: grid.enumerated().map { ($0.element, $0.offset) })
        let columns = zip(grid, grid.dropFirst()).map { Xml.tag("w:gridCol", ["w:w": $1 - $0]) }.joined()
        let contents = rows.map { row -> String in
            var cells: [String] = [], c = 0, start = 0
            while c < row.definitions.count {
                let base = c, cell = row.definitions[c]
                var borders = cell.borders
                c += 1
                if cell.horizontal == 1 {
                    while c < row.definitions.count, row.definitions[c].horizontal == 2 {
                        borders["right"] = row.definitions[c].borders["right"]
                        c += 1
                    }
                }
                let edge = row.definitions[c - 1].edge, span = indices[edge]! - indices[start]!
                var properties = Xml.tag("w:tcW", ["w:w": edge - start, "w:type": "dxa"])
                if span > 1 { properties += Xml.value("w:gridSpan", span) }
                if cell.vertical != 0 { properties += Xml.value("w:vMerge", cell.vertical == 1 ? "restart" : "continue") }
                if let fill = cell.fill { properties += Xml.tag("w:shd", ["w:val": "clear", "w:fill": fill]) }
                if let align = cell.align { properties += Xml.value("w:vAlign", align) }
                if !borders.isEmpty {
                    properties += Xml.tag("w:tcBorders", [:], borders.keys.sorted().map { Xml.value("w:" + $0, borders[$0]!) }.joined())
                }
                let body = (min(base, row.cells.count)..<min(c, row.cells.count)).flatMap { row.cells[$0] }.joined()
                cells.append(Xml.tag("w:tc", [:], Xml.tag("w:tcPr", [:], properties) + (body.isEmpty ? "<w:p/>" : body)))
                start = edge
            }
            let properties = Xml.tag("w:trHeight", ["w:val": row.height, "w:hRule": "atLeast"]) + (row.header ? "<w:tblHeader/>" : "")
            return Xml.tag("w:tr", [:], Xml.tag("w:trPr", [:], properties) + cells.joined())
        }.joined()
        return Xml.tag("w:tbl", [:], Xml.tag("w:tblPr", [:], Xml.value("w:jc", first.align)) + Xml.tag("w:tblGrid", [:], columns) + contents)
    }
}
