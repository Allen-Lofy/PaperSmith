import CoreBase

/// 把剪贴板里的 HTML 片段读成可编辑的段落、公式和表格。
public enum HtmlText {
    public static func blocks(in source: String, _ markup: Markup) -> [MarkedText.Block] {
        var lexer = Lexer(bytes: Array(source.utf8))
        lexer.scan()
        let result = Reader(bytes: lexer.bytes, nodes: lexer.nodes, markup: markup).flow(lexer.nodes.indices)
        return result.hasOversizedTable ? [] : result.blocks
    }

    private static func space(_ byte: UInt8) -> Bool { byte == 32 || byte >= 9 && byte <= 13 }
    private static func lower(_ byte: UInt8) -> UInt8 { byte >= 65 && byte <= 90 ? byte + 32 : byte }
    private static func letter(_ byte: UInt8) -> Bool {
        let ascii = lower(byte)
        return ascii >= 97 && ascii <= 122
    }

    private static let entities = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "hellip": "…",
        "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "sup2": "²", "sup3": "³", "bull": "•", "middot": "·", "times": "×", "divide": "÷", "minus": "−", "plusmn": "±",
        "le": "≤", "ge": "≥", "ne": "≠", "infin": "∞", "deg": "°", "copy": "©", "reg": "®",
    ]

    private static func decoded(_ bytes: ArraySlice<UInt8>) -> String {
        guard var i = bytes.firstIndex(of: 38) else { return String(decoding: bytes, as: UTF8.self) }
        var out = Array(bytes[..<i])
        while i < bytes.endIndex {
            if bytes[i] == 38 {
                // 实体必须带分号。未知的名字照抄，最多向前看一个短名字。
                let start = i + 1
                var end = start
                while end < bytes.endIndex, end - start < 32,
                      letter(bytes[end]) || bytes[end] >= 48 && bytes[end] <= 57 || bytes[end] == 35 { end += 1 }
                if end < bytes.endIndex, bytes[end] == 59 {
                    let name = String(decoding: bytes[start..<end], as: UTF8.self)
                    let value: String?
                    if name.hasPrefix("#") {
                        let number = name.dropFirst()
                        let hex = number.first == "x" || number.first == "X"
                        let scalar = UInt32(hex ? number.dropFirst() : number, radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init)
                        value = scalar.map { $0.value == 0 ? "�" : String($0) } ?? "�"
                    } else {
                        value = entities[name] ?? entities[name.lowercased()]
                    }
                    if let value { out.append(contentsOf: value.utf8); i = end + 1; continue }
                }
            }
            out.append(bytes[i])
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static let headings = ["h1": 1, "h2": 2, "h3": 3, "h4": 3, "h5": 3, "h6": 3]
    private static let sections: Set<String> = ["thead", "tbody", "tfoot"]
    private static let cells: Set<String> = ["td", "th"]

    /// 结点按出现顺序存放，end 指向子树之后。开标签用显式栈配对，坏标签也只扫一次。
    private struct Node {
        var name: String
        var attrs: [String: String] = [:]
        var text: Range<Int> = 0..<0
        var end: Int
        var previous: Int?
    }

    private struct Lexer {
        let bytes: [UInt8]
        var nodes: [Node] = []
        private var stack: [Int] = [], opened: [String: Int] = [:]
        private var i = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        private static let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
        private static let attributes: Set<String> = ["align", "style", "rowspan", "colspan", "class", "encoding", "type", "data-latex", "alttext", "display"]

        mutating func scan() {
            while i < bytes.count {
                let start = i
                if bytes[i] == 60, tag() { continue }
                i += 1
                while i < bytes.count, bytes[i] != 60 { i += 1 }
                nodes.append(Node(name: "", text: start..<i, end: nodes.count + 1))
            }
            close(from: 0)
        }

        private func begins(_ word: [UInt8], at start: Int, insensitive: Bool = false) -> Bool {
            guard start + word.count <= bytes.count else { return false }
            return word.indices.allSatisfy { (insensitive ? lower(bytes[start + $0]) : bytes[start + $0]) == word[$0] }
        }

        private mutating func spaces() {
            while i < bytes.count, space(bytes[i]) { i += 1 }
        }

        private mutating func close(from first: Int) {
            while let last = stack.last, last >= first {
                stack.removeLast()
                let node = nodes[last]
                nodes[last].end = nodes.count
                opened[node.name] = node.previous
            }
        }

        private mutating func implied(_ name: String) {
            let section = sections.contains(name)
            if section || name == "tr" || cells.contains(name) {
                let table = opened["table"] ?? -1, row = opened["tr"] ?? -1
                let cell = max(opened["td"] ?? -1, opened["th"] ?? -1)
                let group = section ? sections.compactMap { opened[$0] }.max() ?? -1 : -1
                if group > table { close(from: group) }
                else if (section || name == "tr"), row > table { close(from: row) }
                else if cell > max(table, row) { close(from: cell) }
            }
            if name == "li", let item = opened["li"], item > max(opened["ul"] ?? -1, opened["ol"] ?? -1) { close(from: item) }
            if (["p", "div", "table", "ol", "ul", "li"].contains(name) || headings[name] != nil),
               let p = opened["p"], p > max(opened["table"] ?? -1, opened["td"] ?? -1, opened["th"] ?? -1) { close(from: p) }
            if name == "body", let head = opened["head"] { close(from: head) }
        }

        private mutating func tag() -> Bool {
            let start = i
            guard i + 1 < bytes.count else { return false }
            if begins([60, 33, 45, 45], at: i) {
                i += 4
                while i < bytes.count, bytes[i] != 45 || !begins([45, 45, 62], at: i) { i += 1 }
                i = min(i + 3, bytes.count)
                return true
            }
            if bytes[i + 1] == 33 || bytes[i + 1] == 63 {
                while i < bytes.count, bytes[i] != 62 { i += 1 }
                i = min(i + 1, bytes.count)
                return true
            }
            i += 1
            let closing = bytes[i] == 47
            if closing { i += 1 }
            guard i < bytes.count, letter(bytes[i]) else { i = start; return false }
            let nameStart = i
            while i < bytes.count, !space(bytes[i]), ![47, 60, 62].contains(bytes[i]) { i += 1 }
            let name = String(decoding: bytes[nameStart..<i], as: UTF8.self).lowercased()
            var node = Node(name: name, end: nodes.count + 1)
            var selfClosing = false
            while i < bytes.count {
                spaces()
                guard i < bytes.count, bytes[i] != 60 else { break }
                if bytes[i] == 62 { i += 1; break }
                if bytes[i] == 47 { selfClosing = begins([47, 62], at: i); i += 1; continue }
                let keyStart = i
                while i < bytes.count, !space(bytes[i]), ![47, 60, 61, 62].contains(bytes[i]) { i += 1 }
                guard i > keyStart else { i += 1; continue }
                let key = String(decoding: bytes[keyStart..<i], as: UTF8.self).lowercased()
                spaces()
                guard i < bytes.count, bytes[i] == 61 else { continue }
                i += 1
                spaces()
                let quote = i < bytes.count && (bytes[i] == 34 || bytes[i] == 39) ? bytes[i] : nil
                if quote != nil { i += 1 }
                let valueStart = i
                while i < bytes.count {
                    if let quote { if bytes[i] == quote { break } }
                    else if space(bytes[i]) || bytes[i] == 60 || bytes[i] == 62 { break }
                    i += 1
                }
                if Self.attributes.contains(key), node.attrs[key] == nil { node.attrs[key] = decoded(bytes[valueStart..<i]) }
                if quote != nil, i < bytes.count { i += 1 }
            }
            if closing {
                // 里面的坏结束标签不能误关掉外层表格。
                if let first = opened[name], first >= (opened["table"] ?? -1) || !cells.contains(name) && name != "tr" && !sections.contains(name) {
                    close(from: first)
                }
                return true
            }
            implied(name)
            if !selfClosing, ["script", "style", "annotation"].contains(name) {
                let contentStart = i, end = Array(("</" + name).utf8)
                while i < bytes.count {
                    if bytes[i] == 60, begins(end, at: i, insensitive: true) {
                        let next = i + end.count
                        if next == bytes.count || bytes[next] == 62 || space(bytes[next]) { break }
                    }
                    i += 1
                }
                node.text = contentStart..<i
                if i < bytes.count {
                    while i < bytes.count, bytes[i] != 62 { i += 1 }
                    i = min(i + 1, bytes.count)
                }
            } else if !selfClosing, !Self.void.contains(name) {
                node.previous = opened.updateValue(nodes.count, forKey: name)
                stack.append(nodes.count)
            }
            nodes.append(node)
            return true
        }
    }

    private enum Kind: Equatable {
        case text, heading(Int), bullet, number
    }

    private struct Look: Equatable {
        var format = TextFormat()
        var script: String?
    }

    private struct Flow {
        let inCell: Bool
        private(set) var blocks: [MarkedText.Block] = [], content: [Inline] = []
        var kind = Kind.text
        var ordered = false
        var hasOversizedTable = false
        private(set) var look = Look()
        private var buffer = "", spacePending = false, breakPending = false

        init(inCell: Bool) { self.inCell = inCell }

        mutating func setLook(_ next: Look) {
            if next != look { flushText(); look = next }
        }

        private mutating func flushText() {
            guard !buffer.isEmpty else { return }
            let run = Inline.run(buffer, .normal, look.format)
            switch look.script {
            case "sub": content.append(.script(sup: nil, sub: [run]))
            case "sup": content.append(.script(sup: [run], sub: nil))
            default: content.append(run)
            }
            buffer = ""
        }

        private mutating func startContent() {
            if breakPending {
                flushText()
                content.append(.softBreak)
            } else if spacePending, !buffer.isEmpty || (!content.isEmpty && content.last != .softBreak) {
                buffer.append(" ")
            }
            (spacePending, breakPending) = (false, false)
        }

        mutating func text(_ value: String) {
            var part: [UInt8] = []
            var gap = false
            for byte in value.utf8 {
                if space(byte) {
                    gap = true
                } else {
                    if part.isEmpty {
                        spacePending = spacePending || gap
                        startContent()
                    } else if gap {
                        part.append(32)
                    }
                    part.append(byte)
                    gap = false
                }
            }
            spacePending = spacePending || gap
            if !part.isEmpty { buffer += String(decoding: part, as: UTF8.self) }
        }

        mutating func softBreak() {
            flushText()
            (spacePending, breakPending) = (false, false)
            content.append(.softBreak)
        }

        mutating func boundary() {
            flushText()
            spacePending = false
            if inCell { breakPending = !content.isEmpty && content.last != .softBreak; return }
            guard !content.isEmpty else { return }
            switch kind {
            case .text: blocks.append(.text(content))
            case .heading(let level): blocks.append(.heading(level, content))
            case .bullet: blocks.append(.bullet(content)); kind = .text
            case .number: blocks.append(.number(content)); kind = .text
            }
            content = []
        }

        mutating func formula(_ items: [Inline], display: Bool) {
            let styled = look.format.isEmpty ? items : items.formatted { format, _ in
                format.bold = format.bold ?? look.format.bold
                format.italic = format.italic ?? look.format.italic
            }
            if display {
                boundary()
                if !inCell { blocks.append(.formula(styled)); return }
            }
            startContent()
            flushText()
            content += styled
            if display { boundary() }
        }

        mutating func table(_ block: MarkedText.Block) {
            boundary()
            blocks.append(block)
        }
    }

    private struct Reader {
        let bytes: [UInt8], nodes: [Node], markup: Markup

        private struct Frame {
            var end: Int
            var look: Look
            var kind: Kind?
            var ordered: Bool
            var boundary: Bool
        }

        func flow(_ range: Range<Int>, inCell: Bool = false, bold: Bool = false) -> Flow {
            var out = Flow(inCell: inCell)
            if bold { var look = Look(); look.format.bold = true; out.setLook(look) }
            var frames: [Frame] = []
            var i = range.lowerBound, nestedEnd = i, wrappers = 0
            while i <= range.upperBound {
                while let frame = frames.last, frame.end <= i {
                    if frame.boundary { out.boundary() }
                    if let kind = frame.kind { out.kind = kind }
                    out.ordered = frame.ordered
                    out.setLook(frame.look)
                    frames.removeLast()
                }
                if i == range.upperBound { break }
                let node = nodes[i]
                let name = node.name
                if name.isEmpty { out.text(decoded(bytes[node.text])); i += 1; continue }
                if ["head", "script", "style", "annotation", "mjx-assistive-mml"].contains(name) { i = node.end; continue }
                if name == "table", !inCell {
                    guard let block = table(at: i) else { out.hasOversizedTable = true; return out }
                    // 网页常拿表格排版：套在外面的一格、上下两格的分数、一行选项。至少两行两列才当表格（自定规则），其余拆成文字；
                    // 只拆外面几层，免得套得极深时反复数格子
                    if case .grid(let rows, let columns, _) = block, rows > 1 && columns > 1 || wrappers == 16 {
                        out.table(block)
                        i = node.end
                        continue
                    }
                    wrappers += 1
                }
                if name == "table", i >= nestedEnd { nestedEnd = node.end }
                let classes = classNames(node)
                if name == "mjx-container" || name == "math" || classes.contains("katex") || classes.contains("katex-display") ||
                    classes.contains("katex-mathml") || classes.contains("MathJax") || classes.contains("MathJax_Display") {
                    i = math(at: i, end: range.upperBound, classes: classes, asText: i < nestedEnd, into: &out)
                    continue
                }
                if name == "br" { out.softBreak(); i += 1; continue }
                let level = headings[name]
                let block = level != nil || ["p", "div", "li", "ol", "ul", "table", "tr"].contains(name)
                var look = out.look
                switch name {
                case "b", "strong", "th": look.format.bold = true
                case "i", "em": look.format.italic = true
                case "sub", "sup": look.script = name
                default: break
                }
                if block || look != out.look {
                    if block { out.boundary() }
                    let oldKind = level != nil || name == "li" ? out.kind : nil
                    frames.append(Frame(end: node.end, look: out.look, kind: oldKind, ordered: out.ordered, boundary: block))
                    out.setLook(look)
                    if let level { out.kind = .heading(level) }
                    if name == "ol" || name == "ul" { out.ordered = name == "ol" }
                    if name == "li" { out.kind = out.ordered ? .number : .bullet }
                }
                if cells.contains(name) { out.text(" ") }
                i += 1
            }
            out.boundary()
            return out
        }

        private func classNames(_ node: Node) -> [Substring] {
            node.attrs["class"]?.split(whereSeparator: \.isWhitespace) ?? []
        }

        private func align(_ node: Node) -> TextAlign? {
            var result = node.attrs["align"].flatMap { TextAlign(rawValue: $0.trimmed().lowercased()) }
            for declaration in node.attrs["style"]?.split(separator: ";") ?? [] {
                let pair = declaration.split(separator: ":", maxSplits: 1)
                if pair.count == 2, pair[0].trimmed().lowercased() == "text-align" {
                    let value = pair[1].prefix { $0 != "!" }.trimmed().lowercased()
                    if let align = TextAlign(rawValue: value) { result = align }
                }
            }
            return result
        }

        private func display(_ node: Node) -> Bool {
            let value = node.attrs["display"]?.trimmed().lowercased()
            return value == "block" || value == "true"
        }

        private func math(at start: Int, end: Int, classes: [Substring], asText: Bool, into out: inout Flow) -> Int {
            let root = nodes[start]
            var next = root.end, visible = (start + 1)..<root.end
            var latex: String?, alt: String?
            var separate = classes.contains("katex-display") || classes.contains("MathJax_Display")
            func isTex(_ node: Node) -> Bool { node.name == "script" && node.attrs["type"]?.trimmed().lowercased().hasPrefix("math/tex") == true }
            var following = next
            while following < end, nodes[following].name.isEmpty, bytes[nodes[following].text].allSatisfy(space) { following += 1 }
            if following < end {
                if isTex(nodes[following]) { next = following + 1 }
                else if (root.name == "math" || classes.contains("katex-mathml")), classNames(nodes[following]).contains("katex-html") {
                    next = nodes[following].end
                }
            }
            for i in start..<next {
                let node = nodes[i]
                if display(node) { separate = true }
                if latex == nil { latex = node.attrs["data-latex"].flatMap { $0.trimmed().isEmpty ? nil : $0 } }
                if alt == nil { alt = node.attrs["alttext"].flatMap { $0.trimmed().isEmpty ? nil : $0 } }
                if node.name == "annotation", node.attrs["encoding"]?.trimmed().lowercased() == "application/x-tex" {
                    let value = decoded(bytes[node.text]).trimmed()
                    if !value.isEmpty { latex = value }
                }
                if isTex(node) {
                    let type = node.attrs["type"]!.lowercased().filter { !$0.isWhitespace }
                    separate = separate || type.contains("mode=display")
                    let value = String(decoding: bytes[node.text], as: UTF8.self).trimmed()
                    if latex == nil, !value.isEmpty { latex = value }
                }
                if node.attrs["class"] != nil, classNames(node).contains("katex-html") { visible = (i + 1)..<node.end }
            }
            if !asText, var value = (latex ?? alt)?.trimmed(), !value.isEmpty {
                if value.hasPrefix("$$"), value.hasSuffix("$$"), value.count >= 4 {
                    value = String(value.dropFirst(2).dropLast(2))
                    separate = true
                } else if value.hasPrefix("\\["), value.hasSuffix("\\]") {
                    value = String(value.dropFirst(2).dropLast(2))
                    separate = true
                } else if value.hasPrefix("\\("), value.hasSuffix("\\)") {
                    value = String(value.dropFirst(2).dropLast(2))
                } else if value.hasPrefix("$"), value.hasSuffix("$"), value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                // LaTeX 的解析器会递归。限制可能把递归加深的记号，超出时保留可见文字。
                var depth = 0, commands = 0
                for byte in value.utf8 {
                    if byte == 123 { depth += 1 }
                    if byte == 125 { depth = max(0, depth - 1) }
                    if byte == 92 { commands += 1 }
                    if depth > 128 || commands > 256 { value = ""; break }
                }
                if !value.isEmpty {
                    let items = markup.parse(value, mode: .math)
                    if !items.isEmpty { out.formula(items, display: separate); return next }
                }
            }
            if separate { out.boundary() }
            var i = visible.lowerBound
            while i < visible.upperBound {
                let node = nodes[i]
                if ["script", "style", "head", "annotation", "mjx-assistive-mml"].contains(node.name) {
                    i = node.end
                    continue
                }
                if node.name.isEmpty { out.text(decoded(bytes[node.text])) }
                if node.name == "br" { out.softBreak() }
                i += 1
            }
            if separate { out.boundary() }
            return next
        }

        private struct Row {
            var node: Int
            var section: Int
            var cells: [Int] = []
        }

        private func table(at start: Int) -> MarkedText.Block? {
            let end = nodes[start].end
            var rows: [Row] = [], i = start + 1
            var rowEnd = i, section = start
            while i < end {
                let node = nodes[i]
                if i >= nodes[section].end { section = start }
                if sections.contains(node.name) {
                    section = i
                } else if node.name == "tr" {
                    rows.append(Row(node: i, section: section))
                    rowEnd = node.end
                } else if cells.contains(node.name) {
                    if i >= rowEnd {
                        rows.append(Row(node: section, section: section))
                        rowEnd = nodes[section].end
                    }
                    rows[rows.count - 1].cells.append(i)
                    i = node.end
                    continue
                } else if ["table", "head", "script", "style"].contains(node.name) {
                    i = node.end
                    continue
                }
                i += 1
            }
            if rows.isEmpty { rows.append(Row(node: start, section: start)) }

            var groupEnds = Array(repeating: rows.count, count: rows.count)
            for r in rows.indices.dropLast().reversed() {
                groupEnds[r] = rows[r].section == rows[r + 1].section ? groupEnds[r + 1] : r + 1
            }
            let tableAlign = align(nodes[start])
            // 限制稀疏或畸形的表格补空格时的开销。超出时交给原来的粘贴流程。
            let givenCells = rows.reduce(0) { $0 + $1.cells.count }
            let maxColumns = max(250_000, 4 * givenCells) / rows.count
            var placed: [MarkedText.Cell] = [], occupied: [Int] = []
            for (r, row) in rows.enumerated() {
                var column = 0
                let rowAlign = align(nodes[row.node]) ?? align(nodes[row.section]) ?? tableAlign
                for i in row.cells {
                    let node = nodes[i]
                    let width = min(max(Int(node.attrs["colspan"]?.trimmed() ?? "") ?? 1, 1), 1000)
                    let height = Int(node.attrs["rowspan"]?.trimmed() ?? "") ?? 1
                    let bottom = height == 0 ? groupEnds[r] : r + min(max(height, 1), groupEnds[r] - r)
                    // 跨行格已占用的位置后移，直到能放下整格。
                    while column < occupied.count {
                        let end = min(column + width, occupied.count)
                        guard let taken = occupied[column..<end].firstIndex(where: { $0 > r }) else { break }
                        column = taken + 1
                    }
                    let right = column + width
                    guard right <= maxColumns else { return nil }
                    if right > occupied.count { occupied += repeatElement(0, count: right - occupied.count) }
                    for c in column..<right { occupied[c] = bottom }
                    let content = flow((i + 1)..<node.end, inCell: true, bold: node.name == "th").content
                    placed.append(.init(rows: r..<bottom, columns: column..<right, content: content, align: align(node) ?? rowAlign))
                    column = right
                }
            }
            let columns = max(occupied.count, 1)
            guard columns <= maxColumns else { return nil }
            occupied = Array(repeating: 0, count: columns)
            var complete: [MarkedText.Cell] = [], next = 0
            for r in rows.indices {
                var c = 0
                while c < columns {
                    if occupied[c] > r { c += 1; continue }
                    if next < placed.count, placed[next].rows.lowerBound == r, placed[next].columns.lowerBound == c {
                        let cell = placed[next]
                        for col in cell.columns { occupied[col] = cell.rows.upperBound }
                        complete.append(cell)
                        next += 1
                        c = cell.columns.upperBound
                    } else {
                        complete.append(.init(rows: r..<(r + 1), columns: c..<(c + 1)))
                        c += 1
                    }
                }
            }
            return .grid(rows: rows.count, columns: columns, cells: complete)
        }
    }
}
