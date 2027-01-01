import CoreBase

public struct ChemicalStructure {
    public var expression: String
    public init(expression: String) { self.expression = expression }

    private struct Problem: LocalizedError {
        var row: Int, column: Int, reason: String
        var errorDescription: String? { "第 \(row + 1) 行第 \(column + 1) 列：\(reason)" }
    }

    private struct Glyph {
        var text: String, column: Int, isLetter: Bool, x: Double, raise: Double, style: ParagraphStyle, ink: CGRect
    }

    private struct Atom {
        var columns: Range<Int>, glyphs: [Glyph], left: Double, right: Double
    }

    private struct Bond {
        var row: Int, columns: Range<Int>, kind: Character, order: Int
        var slope: Int { kind == "/" ? -1 : kind == "\\" ? 1 : 0 }
        var isHorizontal: Bool { kind == "-" || kind == "=" || kind == "#" }
        func error(_ reason: String) -> Problem { Problem(row: row, column: columns.lowerBound, reason: reason) }
    }

    private struct Edge {
        var a: Int, b: Int, from: CGPoint, to: CGPoint, direction: CGPoint, bond: Bond
    }

    private static func isLetter(_ c: Character) -> Bool { ("A"..."Z").contains(c) || ("a"..."z").contains(c) }
    private static func isDigit(_ c: Character) -> Bool { ("0"..."9").contains(c) }

    public func figure(style: ParagraphStyle, bondLength: Double? = nil) throws -> Figure {
        var drawing = FormulaDrawing(style)
        let look = drawing.style, scale = style.size / 10.5, gap = 1.5 * scale, length = (bondLength ?? 14) * scale
        let font = FormulaDrawing.font(look)
        let axis = Double(Host.services.ink(TextLine("H", font)).midY)
        var rows: [[Int]] = [], atoms: [Atom] = [], bonds: [Bond] = []

        for (r, line) in expression.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            rows.append([])
            let chars = Array(line)
            var i = 0
            while i < chars.count {
                let c = chars[i], start = i
                if c.isWhitespace { i += 1; continue }
                switch c {
                case "-", "=", "#", "|", "‖", "/", "\\":
                    i += 1
                    if c == "|" { while i < chars.count && chars[i] == "|" { i += 1 } }
                    let order = c == "#" ? 3 : c == "=" || c == "‖" ? 2 : i - start
                    let bond = Bond(row: r, columns: start..<i, kind: c, order: order)
                    guard order <= 3 else { throw bond.error("竖键最多三条线") }
                    bonds.append(bond)
                default:
                    var glyphs: [Glyph] = [], x = 0.0, depth = 0
                    func append(_ c: Character, script: Int) {
                        var style = look
                        if script != 0 { style.size *= 0.67 }
                        let s = String(c == "-" ? "−" : c)
                        let line = TextLine(s, script == 0 ? font : FormulaDrawing.font(style))
                        let ink = Host.services.ink(line)
                        glyphs.append(Glyph(text: s, column: i, isLetter: Self.isLetter(c), x: x,
                                            raise: script > 0 ? look.size * 0.45 : script < 0 ? -look.size * 0.21 : 0,
                                            style: style, ink: ink))
                        x += Host.services.width(line)
                        i += 1
                    }

                    while i < chars.count {
                        let c = chars[i]
                        if Self.isDigit(c) { append(c, script: -1) }
                        else if Self.isLetter(c) || c == "(" || c == ")" || c == "+" || c == "−" {
                            if c == "(" { depth += 1 }
                            if c == ")" { depth -= 1 }
                            guard depth >= 0 else { throw Problem(row: r, column: i, reason: "括号没有配对") }
                            append(c, script: 0)
                        } else if c == "^" {
                            let mark = i
                            i += 1
                            let first = i
                            while i < chars.count && Self.isDigit(chars[i]) { append(chars[i], script: 1) }
                            if i < chars.count && "+−-".contains(chars[i]) { append(chars[i], script: 1) }
                            guard i > first else { throw Problem(row: r, column: mark, reason: "请在 ^ 后写上标数字或电荷") }
                            break
                        } else { break }
                    }
                    guard glyphs.contains(where: \.isLetter) else { throw Problem(row: r, column: start, reason: "这里需要原子或原子团") }
                    guard depth == 0 else { throw Problem(row: r, column: start, reason: "括号没有配对") }
                    rows[r].append(atoms.count)
                    atoms.append(Atom(columns: start..<i, glyphs: glyphs,
                                      left: glyphs.map { $0.x + $0.ink.minX }.min()!,
                                      right: glyphs.map { $0.x + $0.ink.maxX }.max()!))
                }
            }
        }
        guard !atoms.isEmpty else {
            if let bond = bonds.first { throw bond.error("键的两端都要连到原子") }
            throw Problem(row: 0, column: 0, reason: "请输入化学结构式")
        }

        func endpoint(_ bond: Bond, step: Int) -> (Int, Double)? {
            for distance in 1..<rows.count {
                let row = bond.row + distance * step
                guard rows.indices.contains(row) else { break }
                let shift = distance * step * bond.slope
                let columns = (bond.columns.lowerBound + shift)..<(bond.columns.upperBound + shift)
                let column = Double(columns.lowerBound + columns.upperBound - 1) / 2
                if let atom = rows[row].filter({ atoms[$0].columns.overlaps(columns) }).min(by: {
                    abs(Double(atoms[$0].columns.lowerBound) - column) < abs(Double(atoms[$1].columns.lowerBound) - column)
                }) { return (atom, column) }
            }
            return nil
        }

        var edges: [Edge] = [], links = Array(repeating: [Int](), count: atoms.count)
        for bond in bonds {
            let edge: Edge
            if bond.isHorizontal {
                guard let a = rows[bond.row].last(where: { atoms[$0].columns.upperBound <= bond.columns.lowerBound }),
                      let b = rows[bond.row].first(where: { atoms[$0].columns.lowerBound >= bond.columns.upperBound })
                else { throw bond.error("横键的两端都要连到原子") }
                edge = Edge(a: a, b: b, from: CGPoint(x: atoms[a].right, y: axis),
                            to: CGPoint(x: atoms[b].left, y: axis), direction: CGPoint(x: 1, y: 0), bond: bond)
            } else {
                guard let (a, ac) = endpoint(bond, step: -1), let (b, bc) = endpoint(bond, step: 1)
                else { throw bond.error("键的两端都要连到原子") }
                let dx = Double(bond.slope), norm = (1 + dx * dx).squareRoot(), direction = CGPoint(x: dx / norm, y: 1 / norm)
                func anchor(_ atom: Int, _ column: Double, _ sign: Double) -> CGPoint {
                    let g = atoms[atom].glyphs.filter(\.isLetter).min { abs(Double($0.column) - column) < abs(Double($1.column) - column) }!
                    let dy = sign > 0 ? g.ink.maxY - g.ink.midY : g.ink.midY - g.ink.minY
                    let reach = dx == 0 ? dy : min(dy, g.ink.width / 2)
                    return CGPoint(x: g.x + g.ink.midX + sign * dx * reach, y: g.ink.midY + sign * reach)
                }
                edge = Edge(a: a, b: b, from: anchor(a, ac, 1), to: anchor(b, bc, -1), direction: direction, bond: bond)
            }
            links[edge.a].append(edges.count); links[edge.b].append(edges.count); edges.append(edge)
        }

        var positions = Array<CGPoint?>(repeating: nil, count: atoms.count), used: Set<Int> = [], nextX = 0.0
        for root in atoms.indices where positions[root] == nil {
            positions[root] = .zero
            var pending = [root], component = [root]
            while let a = pending.popLast() {
                let p = positions[a]!
                for i in links[a] where used.insert(i).inserted {
                    let e = edges[i], forward = a == e.a, b = forward ? e.b : e.a
                    guard positions[b] == nil else { throw e.bond.error("这里的键形成闭环或重复连接") }
                    let distance = length + 2 * gap, sign = forward ? 1.0 : -1.0
                    let dx = e.from.x - e.to.x + e.direction.x * distance
                    let dy = e.from.y - e.to.y + e.direction.y * distance
                    positions[b] = CGPoint(x: p.x + sign * dx, y: p.y + sign * dy)
                    pending.append(b); component.append(b)
                }
            }
            let left = component.map { positions[$0]!.x + atoms[$0].left }.min()!
            let right = component.map { positions[$0]!.x + atoms[$0].right }.max()!
            for a in component { positions[a]!.x += nextX - left }
            nextX += right - left + length + 2 * gap
        }

        for (atom, position) in zip(atoms, positions) {
            let p = position!
            for g in atom.glyphs {
                drawing.text(g.text, p.x + g.x, p.y - g.raise, style: g.style) {
                    Paragraph(kind: .body, content: [.text($0, .normal)], style: $1)
                }
            }
        }
        for e in edges {
            let a = positions[e.a]!, b = positions[e.b]!, d = e.direction
            let start = [a.x + e.from.x + d.x * gap, a.y + e.from.y + d.y * gap]
            let end = [b.x + e.to.x - d.x * gap, b.y + e.to.y - d.y * gap]
            for i in 0..<e.bond.order {
                let offset = (Double(i) - Double(e.bond.order - 1) / 2) * look.size * 0.22
                drawing.shape(.line, [start, end].map { [$0[0] - d.y * offset, $0[1] + d.x * offset] })
            }
        }
        return drawing.figure()
    }
}
