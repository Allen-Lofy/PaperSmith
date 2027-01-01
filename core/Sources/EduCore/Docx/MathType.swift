import CoreBase
/// 读 MathType 公式。旧式 Word 文件把它存成嵌入对象，公式在名为 Equation Native 的数据里，格式叫 MTEF。
/// 只认第 5 版（MathType 4 以后）和第 3 版（Word 自带的公式 3.0）。
struct MathType {
    /// 认不出、已经跳过的内容
    private(set) var problems: Set<String> = []

    /// 从嵌入对象里读出公式。不是公式或读不懂时返回 nil。
    static func formula(object: Data) -> (content: [Inline], problems: Set<String>)? {
        guard let stream = CompoundFile(object)?.stream("Equation Native") else { return nil }
        return formula(native: stream)
    }

    static func formula(native stream: [UInt8]) -> (content: [Inline], problems: Set<String>)? {
        guard stream.count > 28 else { return nil }
        let head = Int(stream[0]) | Int(stream[1]) << 8
        guard head < stream.count else { return nil }
        return formula(mtef: Array(stream[head...]))
    }

    static func formula(mtef bytes: [UInt8]) -> (content: [Inline], problems: Set<String>)? {
        guard let version = bytes.first, version == 5 || version == 3 else { return nil }
        var parser = Parser(bytes: bytes, isOld: version == 3)
        guard let nodes = try? parser.document() else { return nil }
        var builder = MathType()
        let content = builder.convert(nodes)
        return content.isEmpty ? nil : (content, builder.problems)
    }

    // MARK: 结构

    indirect enum Node {
        /// face 为字体类别，见 Face；marks 为加在字上的符号
        case char(UInt32, face: Int, marks: [UInt8])
        case template(kind: Int, variation: Int, [Node])
        /// 一行；nil 表示这个槽不用
        case line([Node]?)
        case pile([Node])
        case matrix(columns: Int, [Node])
    }

    /// 字体类别。负数是直接指定的字体
    private enum Face { static let text = 1, function = 2, vector = 7, wide = 12, stretched = 22, space = 24 }

    private struct Damaged: Error {}

    private struct Parser {
        let bytes: [UInt8]
        let isOld: Bool
        var i = 0, depth = 0

        init(bytes: [UInt8], isOld: Bool) { (self.bytes, self.isOld) = (bytes, isOld) }

        mutating func u8() throws -> UInt8 {
            guard i < bytes.count else { throw Damaged() }
            i += 1
            return bytes[i - 1]
        }
        mutating func u16() throws -> Int { Int(try u8()) | Int(try u8()) << 8 }
        mutating func skip(_ n: Int) throws { guard i + n <= bytes.count else { throw Damaged() }; i += n }
        mutating func name() throws { while try u8() != 0 {} }
        /// 小数字用一个字节，255 后面跟两个字节
        mutating func count() throws -> Int { let v = try u8(); return v == 255 ? try u16() : Int(v) }

        mutating func document() throws -> [Node] {
            // 版本、平台、软件、两个版本号；第 5 版还有软件名和选项
            try skip(5)
            if !isOld { try name(); try skip(1) }
            return try list(isTop: true)
        }

        private mutating func nudge(_ options: UInt8) throws {
            guard options & 8 != 0 else { return }
            if try u8() == 128, bytes[i] == 128 { try skip(5) } else { try skip(1) }
        }
        private mutating func ruler() throws { for _ in 0..<(try u8()) { try skip(3) } }
        /// 按半个字节存的尺寸，每个以 15 结束
        private mutating func sizes() throws {
            var rest = Int(try u8()), isHigh = true
            while rest > 0 {
                guard i < bytes.count else { throw Damaged() }
                let half = isHigh ? bytes[i] >> 4 : bytes[i] & 15
                if !isHigh { i += 1 }
                isHigh.toggle()
                if half == 15 { rest -= 1 }
            }
            if !isHigh { i += 1 }
        }

        private mutating func list(isTop: Bool = false) throws -> [Node] {
            depth += 1
            defer { depth -= 1 }
            guard depth < 60 else { throw Damaged() }
            var out: [Node] = []
            while true {
                if isTop, i >= bytes.count { return out }
                var type = try u8(), options: UInt8 = 0
                // 第 3 版把选项放在类型的高 4 位
                if isOld, type < 0xf0 { (type, options) = (type & 15, type >> 4) }
                func read(_ p: inout Parser) throws { if !p.isOld { options = try p.u8() }; try p.nudge(options) }
                switch type {
                case 0: return out
                case 1:
                    try read(&self)
                    if options & 4 != 0 { try skip(2) }
                    if options & 2 != 0 { try ruler() }
                    out.append(.line(options & 1 != 0 ? nil : try list()))
                case 2:
                    try read(&self)
                    let face = Int(try u8()) - 128
                    var code = 0, marks: [UInt8] = []
                    if isOld {
                        code = try u16()
                        if options & 2 != 0 { marks = try embellishments() }
                    } else {
                        if options & 0x20 == 0 { code = try u16() }
                        if options & 4 != 0 { let c = Int(try u8()); if options & 0x20 != 0 { code = c } }
                        if options & 0x10 != 0 { try skip(2) }
                        if options & 1 != 0 { marks = try embellishments() }
                    }
                    out.append(.char(UInt32(code), face: face, marks: marks))
                case 3:
                    try read(&self)
                    let kind = Int(try u8())
                    var variation = Int(try u8())
                    if !isOld, variation & 0x80 != 0 { variation = variation & 0x7f | Int(try u8()) << 7 }
                    try skip(1)
                    let (own, detail) = isOld ? Self.modern(kind, variation) : (kind, variation)
                    out.append(.template(kind: own, variation: detail, try list()))
                case 4:
                    try read(&self)
                    try skip(2)
                    if options & 2 != 0 { try ruler() }
                    out.append(.pile(try list()))
                case 5:
                    try read(&self)
                    try skip(3)
                    let rows = Int(try u8()), columns = Int(try u8())
                    try skip((rows + 4) / 4 + (columns + 4) / 4)
                    out.append(.matrix(columns: max(columns, 1), try list()))
                case 6: try read(&self); try skip(1)
                case 7: try ruler()
                case 8: try skip(isOld ? 0 : 2); if isOld { try skip(2); try name() }
                case 9:
                    let size = try u8()
                    try skip(size == 101 ? 2 : size == 100 ? 3 : 1)
                case 10...14: break
                case 15 where !isOld: _ = try count()
                case 16 where !isOld:
                    options = try u8()
                    try skip(options & 1 != 0 ? 8 : 6)
                    if options & 4 != 0 { try name() }
                case 17 where !isOld: _ = try count(); try name()
                case 18 where !isOld:
                    try skip(1)
                    try sizes()
                    try sizes()
                    for _ in 0..<(try u8()) where try u8() != 0 { try skip(1) }
                case 19 where !isOld: try name()
                case 100... where !isOld: try skip(try count())
                default: throw Damaged()
                }
            }
        }

        private mutating func embellishments() throws -> [UInt8] {
            var out: [UInt8] = []
            while true {
                let type = try u8()
                if type == 0 { return out }
                guard type & (isOld ? 15 : 255) == 6 else { throw Damaged() }
                try nudge(isOld ? type >> 4 : try u8())
                out.append(try u8())
            }
        }

        /// 第 3 版的模板编号换成第 5 版的
        private static func modern(_ kind: Int, _ v: Int) -> (Int, Int) {
            // 括号：0 两边，1 只有左边，2 只有右边
            func sides(_ v: Int) -> Int { [3, 1, 2][min(v, 2)] }
            // 上下限：0 没有，1 下，2 上下都有
            func limits(_ v: Int) -> Int { [0, 0x10, 0x30][min(v, 2)] }
            switch kind {
            case 0...7: return (kind, sides(v))
            case 8: return (9, 0x22)
            case 9: return (9, 0x33)
            case 10: return (9, 0x23)
            case 11: return (9, 0x12)
            case 12: return (9, 0x30)
            case 13: return (10, v)
            case 14: return (11, v == 1 ? 1 : 0)
            // 上标、下标、都有
            case 15: return ([28, 27, 29][min(v, 2)], 0)
            case 16: return (12, v)
            case 17: return (13, v)
            case 18: return (14, 0x10 | (v == 0 ? 4 : v == 1 ? 8 : 12))
            case 19: return (14, 0x20 | (v == 0 ? 4 : v == 1 ? 8 : 12))
            case 20: return (14, 0x30 | (v == 0 ? 4 : v == 1 ? 8 : 12))
            case 21...26: return (15, (kind - 21) % 3 + 1 | limits(v) | (kind > 23 ? 0x40 : 0))
            case 27: return (24, 1)
            case 28: return (24, 0)
            case 29, 30: return (16, limits(v) | (kind == 29 ? 0x40 : 0))
            case 31, 32: return (17, limits(v) | (kind == 31 ? 0x40 : 0))
            case 33, 34: return (18, limits(v) | (kind == 33 ? 0x40 : 0))
            case 35, 36: return (19, limits(v) | (kind == 35 ? 0x40 : 0))
            case 37, 38: return (20, limits(v) | (kind == 37 ? 0x40 : 0))
            case 39: return (23, [0x20, 0x10, 0x30][min(v, 2)])
            case 41: return (11, 2)
            case 44: return ([28, 27, 29][min(v, 2)], 1)
            default: return (kind + 100, v)
            }
        }
    }

    // MARK: 换成本软件的公式

    private mutating func convert(_ nodes: [Node]) -> [Inline] {
        var out = MathList(), word = ""
        func flush() {
            guard !word.isEmpty else { return }
            out.addWord(word)
            word = ""
        }
        for node in nodes {
            if case .char(let code, Face.function, let marks) = node, marks.isEmpty, let u = Unicode.Scalar(code), u.isASCII, u.properties.isAlphabetic { word.unicodeScalars.append(u); continue }
            flush()
            switch node {
            case .char(let code, let face, let marks): add(code, face, marks, to: &out)
            case .template(let kind, let variation, let parts): out.add(template(kind, variation, parts))
            case .line(let inner?): out.add(convert(inner))
            case .line(nil): break
            case .pile(let lines): out.add([.fence(left: "", right: "", rows: rows(lines))])
            case .matrix(let columns, let cells): out.add([.fence(left: "", right: "", rows: table(cells, columns))])
            }
        }
        flush()
        return out.finished
    }

    private mutating func rows(_ lines: [Node]) -> [[Inline]] {
        // 对齐记号按关系符重新找，行内的制表位不搬
        let rows = lines.compactMap { if case .line(let inner) = $0 { convert(inner ?? []) } else { nil } }
        return rows.isEmpty ? [[.slot]] : rows
    }

    private mutating func table(_ cells: [Node], _ columns: Int) -> [[Inline]] {
        let content = cells.compactMap { if case .line(let inner) = $0 { convert(inner ?? []) } else { nil } }
        return stride(from: 0, to: content.count, by: columns).map { Array(content[$0..<min($0 + columns, content.count)].joined(separator: [.tab])) }
    }

    private mutating func add(_ code: UInt32, _ face: Int, _ marks: [UInt8], to out: inout MathList) {
        guard let c = Self.character(code) else { problems.insert("MathType 的专用符号"); return }
        guard !c.isEmpty else { return }
        var format = TextFormat()
        if face == Face.vector { (format.bold, format.italic) = (true, false) }
        // 直立的字母：文字、函数、指定了字体的
        if face == Face.text || face == Face.function || face == Face.wide || face < 0, c.first!.isLetter { format.italic = false }
        let isWide = c.unicodeScalars.first!.isCJK && c != "…"
        let base: Inline = .run(c, isWide ? .normal : .math, isWide ? TextFormat() : format)
        guard !marks.isEmpty else { out.add([base]); return }
        var inner = [base], after: [Inline] = []
        for mark in marks {
            switch mark {
            case 2: inner = [.accent(.dot, inner)]
            case 3: inner = [.accent(.doubleDot, inner)]
            case 4: inner = [.accent(.tripleDot, inner)]
            case 5, 6, 18: after.append(.text(String(repeating: "′", count: mark == 5 ? 1 : mark == 6 ? 2 : 3), .math))
            case 8: inner = [.accent(.tilde, inner)]
            case 9: inner = [.accent(.hat, inner)]
            case 10:
                if let not = ["∈": "∉", "=": "≠", "⊂": "⊄", "⊆": "⊈", "∥": "∦", "⫽": "∦", "≡": "≢", "∼": "≁"][c] { inner = [.run(not, .math, format)] } else { problems.insert("斜线划掉的符号") }
            case 11, 14: inner = [.accent(.arrow, inner)]
            case 12, 15: inner = [.accent(.leftArrow, inner)]
            case 13: inner = [.accent(.doubleArrow, inner)]
            case 17: inner = [.accent(.bar, inner)]
            case 19: inner = [.accent(.arc, inner)]
            default: problems.insert("字母上的少见符号")
            }
        }
        out.add(inner + after)
    }

    /// 字符换成普通 Unicode；nil 是认不出，空串是不占位置的
    private static func character(_ code: UInt32) -> String? {
        switch code {
        // 各种宽度的空格
        case 0, 0xef00, 0xef01, 0xeb00...0xeb08: return ""
        case 0xef02, 0xef03: return "\u{2009}"
        case 0xef04: return "\u{2005}"
        case 0xef05...0xef08: return "\u{2003}"
        case 0x20: return "\u{A0}"
        case 0xe000...0xf8ff: return nil
        default: return Unicode.Scalar(code).map { MathList.usual(Character($0)) }
        }
    }

    private mutating func template(_ kind: Int, _ v: Int, _ parts: [Node]) -> [Inline] {
        var slots: [[Node]?] = [], marks: [UInt32] = []
        for part in parts {
            switch part {
            case .line(let inner): slots.append(inner)
            // 伸缩的括号、求和号等跟在后面
            case .char(let c, _, _): marks.append(c)
            default: slots.append([part])
            }
        }
        var filled: [[Inline]?] = []
        for slot in slots { filled.append(slot.map { convert($0) }) }
        func slot(_ i: Int) -> [Inline]? { i < filled.count ? filled[i].flatMap { $0.isEmpty ? nil : $0 } : nil }
        /// 一定要有的槽，空着就放方框
        func part(_ i: Int) -> [Inline] { slot(i) ?? [.slot] }
        func fence(_ left: String, _ right: String) -> [Inline] {
            [MathList.fence(left, right, part(0))]
        }
        switch kind {
        case 0...8:
            let pair = [("〈", "〉"), ("(", ")"), ("{", "}"), ("[", "]"), ("|", "|"), ("‖", "‖"), ("⌊", "⌋"), ("⌈", "⌉"), ("⟦", "⟧")][kind]
            return fence(v & 1 != 0 ? pair.0 : "", v & 2 != 0 ? pair.1 : "")
        case 9:
            let shapes = ["(", ")", "[", "]"]
            return fence(shapes[v & 3], shapes[v >> 4 & 3])
        case 10: return [.root(index: v == 1 ? slot(1) : nil, body: part(0))]
        case 11:
            if v & 2 != 0 { return part(0) + [.text("/", .math)] + part(1) }
            return [.fraction(part(0), part(1))]
        case 12: return [.accent(v & 1 != 0 ? .underDoubleBar : .underBar, part(0))]
        case 13: return [.accent(v & 1 != 0 ? .doubleBar : .bar, part(0))]
        case 14:
            let isDouble = v & 3 == 1, direction = v >> 4 & 3
            let mark = isDouble ? ["⇒", "⇐", "⇒", "⇔"][direction] : ["→", "←", "→", "↔"][direction]
            return [.limits(base: [.text(mark, .math)], over: slot(0), under: slot(1), stacked: true)]
        case 15...22:
            var symbol = kind == 15 ? ["∫", "∫", "∬", "∭"][v & 3] : ["∑", "∏", "∐", "⋃", "⋂", "∫", "∑"][kind - 16]
            if kind == 15, v & 0xc != 0 { symbol = ["∮", "∮", "∯", "∰"][v & 3] }
            let isStacked = v & 0x40 != 0, under = v & 0x10 != 0 ? slot(1) : nil, over = v & 0x20 != 0 ? slot(2) : nil
            // 最后两种可以换成任意符号，例如用来写组合数的 C
            if kind > 20, let c = marks.last.flatMap(Unicode.Scalar.init) { symbol = String(c) }
            else if kind > 20, let last = slots.last ?? nil, slots.count > 3, let c = convert(last).first?.run?.text { symbol = c }
            return MathList.operation(symbol, over: over, under: under, body: slot(0) ?? [], isStacked: isStacked)
        case 23: return [.limits(base: part(0), over: v & 0x20 != 0 ? slot(2) ?? slot(1) : nil, under: v & 0x10 != 0 ? slot(1) : nil, stacked: true)]
        case 24:
            let body = Inline.accent(v & 1 != 0 ? .overBrace : .underBrace, part(0))
            return [slot(1).map { .limits(base: [body], over: v & 1 != 0 ? $0 : nil, under: v & 1 != 0 ? nil : $0, stacked: true) } ?? body]
        case 27...29:
            let sub = slot(0), sup = slot(1)
            guard sub != nil || sup != nil else { return [] }
            return [.script(sup: sup, sub: sub)]
        case 31:
            let isUnder = v & 4 != 0
            if isUnder { problems.insert("下方的箭头") }
            return [.accent(v & 3 == 1 ? .leftArrow : v & 3 == 3 ? .doubleArrow : .arrow, part(0))]
        case 32: return [.accent(.tilde, part(0))]
        case 33: return [.accent(.hat, part(0))]
        case 34: return [.accent(.arc, part(0))]
        case 37: return [.boxed([part(0)])]
        default:
            problems.insert("少见的公式结构")
            return filled.compactMap { $0 }.flatMap { $0 }
        }
    }
}

/// 拼公式内容：相同外观的字连成一段，sin、lim 等识别成函数名，主体空着的求和把后一项收进来。
struct MathList {
    private(set) var items: [Inline] = []
    private static let functions = Markup().functions.union(["arctan", "sgn", "card"])

    mutating func add(_ new: [Inline]) {
        for inline in new {
            if let (text, mode, format) = inline.run {
                if text.isEmpty { continue }
                if let last = items.last?.run, last.mode == mode, last.format == format { items[items.count - 1] = .run(last.text + text, mode, format); continue }
            }
            items.append(inline)
        }
    }

    /// 同一个符号有几个编码，统一成本软件输入时用的
    static func usual(_ c: Character) -> String {
        switch c {
        case "−": "-"
        case "⋅", "∙": "·"
        case "⩽": "≤"
        case "⩾": "≥"
        default: String(c)
        }
    }

    mutating func replaceLast(_ inline: Inline) { items[items.count - 1] = inline }

    /// 一段普通的公式文字。汉字按文字排，其余按公式排
    mutating func addText(_ text: String, _ format: TextFormat = TextFormat()) {
        for c in text {
            let isWide = c.unicodeScalars.first!.isCJK && c != "…"
            var own = format
            // 数字和符号本来就直立，不用记；汉字不分
            if isWide || !c.isLetter { own.italic = nil }
            add([.run(isWide ? String(c) : Self.usual(c), isWide ? .normal : .math, own)])
        }
    }

    /// 里面只有几行或一个矩阵时，直接当作括号的内容
    static func fence(_ left: String, _ right: String, _ body: [Inline]) -> Inline {
        if body.count == 1, case .fence("", "", let rows) = body[0] { return .fence(left: left, right: right, rows: rows) }
        return .fence(left: left, right: right, rows: [body.isEmpty ? [.slot] : body])
    }

    /// 求和、积分一类；别的符号带上下限时当作普通内容
    static func operation(_ symbol: String, over: [Inline]?, under: [Inline]?, body: [Inline], isStacked: Bool) -> [Inline] {
        if let c = symbol.first, symbol.count == 1, Inline.bigOperators.contains(c) { return [.operation(symbol, over: over, under: under, body: body, stacked: isStacked)] }
        let base = Inline.text(symbol, .math)
        return (over == nil && under == nil ? [base] : isStacked ? [.limits(base: [base], over: over, under: under, stacked: true)] : [base, .script(sup: over, sub: under)]) + body
    }

    /// 直立的一串字母
    mutating func addWord(_ word: String) {
        if Self.functions.contains(word) { return items.append(.function(word)) }
        var format = TextFormat()
        format.italic = false
        add([.run(word, .math, format)])
    }

    var finished: [Inline] { Markup.attachingBodies(items) }
}

/// 读 OLE 复合文件里的一个数据流，嵌入对象都用这种格式。
struct CompoundFile {
    private let bytes: [UInt8]
    private let sector: Int, cutoff: Int
    private var table: [Int] = [], smallTable: [Int] = [], small: [UInt8] = []
    private var streams: [String: (start: Int, size: Int)] = [:]
    private func u16(_ at: Int) -> Int { at + 2 <= bytes.count ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : 0 }
    private func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }

    init?(_ data: Data) {
        bytes = [UInt8](data)
        guard bytes.count >= 512, Array(bytes[0..<8]) == [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1] else { return nil }
        let shift = Int(bytes[30])
        guard (7...16).contains(shift) else { return nil }
        sector = 1 << shift
        cutoff = Int(bytes[56]) | Int(bytes[57]) << 8 | Int(bytes[58]) << 16
        for k in 0..<109 {
            let at = u32(76 + 4 * k)
            guard at >= 0, at < bytes.count / sector - 1 else { break }
            table += (0..<(sector / 4)).map { u32(sector * (at + 1) + 4 * $0) }
        }
        let directory = chain(u32(48))
        smallTable = Self.words(chain(u32(60)))
        for at in stride(from: 0, to: directory.count - 127, by: 128) {
            let length = Int(directory[at + 64]) | Int(directory[at + 65]) << 8
            guard (2...64).contains(length) else { continue }
            let name = String(decoding: stride(from: at, to: at + length - 2, by: 2).map { UInt16(directory[$0]) | UInt16(directory[$0 + 1]) << 8 }, as: UTF16.self)
            let place = Self.words(Array(directory[(at + 116)..<(at + 124)]))
            if directory[at + 66] == 5 { small = chain(place[0]) } else { streams[name] = (place[0], place[1]) }
        }
    }

    private static func words(_ b: [UInt8]) -> [Int] {
        stride(from: 0, to: b.count - 3, by: 4).map { at in (0..<4).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } }
    }

    private func chain(_ start: Int) -> [UInt8] {
        var out: [UInt8] = [], at = start, seen: Set<Int> = []
        while at >= 0, at < table.count, at < (bytes.count - 1) / sector, seen.insert(at).inserted {
            out += bytes[(sector * (at + 1))..<min(sector * (at + 2), bytes.count)]
            at = table[at]
        }
        return out
    }

    func stream(_ name: String) -> [UInt8]? {
        guard let (start, size) = streams[name], start >= 0, size >= 0, size <= bytes.count else { return nil }
        guard size < cutoff else { return Array(chain(start).prefix(size)) }
        var out: [UInt8] = [], at = start, seen: Set<Int> = []
        while at >= 0, at < smallTable.count, at < (small.count + 63) / 64, out.count < size, seen.insert(at).inserted {
            out += small[(64 * at)..<min(64 * (at + 1), small.count)]
            at = smallTable[at]
        }
        return Array(out.prefix(size))
    }
}
