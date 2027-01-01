import CoreBase
/// 公式对象的标志和本软件公式结构的对应关系，读写共用。标志的含义见 wsd-format.md 第 7 节。
enum WsdFormula {
    case fill
    case fraction(FractionStyle?)
    case root(hasIndex: Bool)
    case fence(String, String)
    case accent(Inline.Accent)
    /// 单个字母上的符号
    case letter(Inline.Accent, UInt16)
    case arrow(String, over: Bool, under: Bool)
    case script(sup: Bool, sub: Bool)
    /// 只有一两个数字或撇号的上下标
    case digits(sup: Bool, String)
    case limits(over: Bool, under: Bool, stacked: Bool)
    /// 没有主体时，上下限直接跟着符号
    case operation(String, over: Bool, under: Bool, hasBody: Bool, stacked: Bool)
    /// 上方或下方的大括号，另一个框是说明
    case brace(over: Bool)
    case matrix(columns: Int)
    case word(String)
    case choice, option, boxed

    static let symbols: [UInt16: String] = [0: "∑", 1: "∫", 2: "∬", 3: "∭", 4: "∮", 5: "∯", 6: "∰", 9: "∏", 0xa: "∐", 0xb: "⋂", 0xc: "⋃"]
    static let accents: [UInt16: Inline.Accent] = [
        0x4011: .arrow, 0x4110: .leftArrow, 0x4111: .doubleArrow, 0x1001: .tilde, 0x1002: .hat, 0x1003: .arc,
        0x3001: .bar, 0x3002: .doubleBar, 0xb001: .underBar, 0xb002: .underDoubleBar, 0x2001: .overBrace, 0xa001: .underBrace,
        0x1005: .breve, 0xc011: .underArrow, 0xc110: .underLeftArrow, 0xc111: .underDoubleArrow,
    ]
    /// 字母上方符号在 PM Extra 字体里的字符码
    static let letters: [UInt16: Inline.Accent] = [0xf020: .acute, 0xf021: .check, 0xf022: .grave, 0xf025: .tripleDot, 0xf030: .breve, 0xf031: .ring, 0xf023: .dot, 0xf024: .doubleDot, 0xf026: .bar, 0xf027: .hat, 0xf028: .tilde, 0xf029: .arrow, 0xf02a: .leftArrow, 0xf02b: .doubleArrow, 0xf02f: .arc]
    /// 上下可以带字的箭头。读的时候只看 arrowBits 里的位，写的时候另加上字或下字
    static let arrows: [(mark: String, flags: UInt16)] = [("→", 0x0001), ("←", 0x1400), ("↔", 0x1001), ("⇒", 0x003a), ("⇐", 0xa030), ("⇔", 0xa03a)]
    static let arrowBits: UInt16 = 0xb03f
    /// 括号形状的左右两种写法
    static let fences: [UInt16: (String, String)] = [
        1: ("{", "}"), 2: ("[", "]"), 3: ("〔", "〕"), 4: ("(", ")"), 5: ("|", "|"), 6: ("‖", "‖"), 7: ("⟦", "⟧"), 8: ("〈", "〉"), 9: ("《", "》"), 0xa: ("⌊", "⌋"), 0xb: ("⌈", "⌉"),
    ]

    init?(_ o: WsdObject) {
        let flags = o.flags, count = o.boxes.count
        switch o.kind {
        case WsdKind.blank where count == 1: self = .fill
        case WsdKind.fraction where count == 2:
            // 旧版的 0x30 改成 0x24；0x100 是排版时才有的自动缩小位，读入时清掉
            let f = (flags == 0x0030 ? 0x0024 : flags) & ~0x0100
            let kind = FractionStyle.Kind(rawValue: Int(f & 0x0003)) ?? .bar
            // 仅当子框确实带 level 4 缩放位（0x0014）时视为 60% 角标号；旧版 0x30→0x24 子框为 0x0000 时保留原字号
            let isCompactSized = f & 0x0020 != 0 && o.boxes.allSatisfy { $0.flags & 0x0007 == 4 }
            let scale: FractionStyle.Scale = isCompactSized ? .compact : f & 0x0010 != 0 ? .small : .normal
            let style = FractionStyle(kind: kind, scale: scale, isBarless: f & 0x0004 != 0).normalized
            self = .fraction(style)
        case WsdKind.root where count == 1 || count == 2: self = .root(hasIndex: count == 2)
        case WsdKind.brace where count == 1:
            func side(_ code: UInt16) -> String? {
                guard code & 0xf != 0 else { return "" }
                return Self.fences[code & 0xf].map { code & 0x80 != 0 ? $0.1 : $0.0 }
            }
            guard let left = side(flags >> 8), let right = side(flags & 0xff) else { return nil }
            self = .fence(left, right)
        // 分类框：左边一个大括号，右边几行
        // 0x10 画成树状线，其余为大括号
        case WsdKind.classBox where count == 1: self = .fence(flags & 0xf0 == 0x10 ? Inline.treeMark : Inline.classMark, "")
        case WsdKind.vector where count == 1:
            guard let kind = Self.accents[flags] else { return nil }
            self = .accent(kind)
        case WsdKind.upper:
            guard let mark = o.strings.first?.utf16, mark.count == 1, let kind = Self.letters[mark.first!] else { return nil }
            self = .letter(kind, o.value)
        case WsdKind.arrow:
            let over = flags & 0x100 != 0, under = flags & 0x200 != 0
            guard let mark = Self.arrows.first(where: { $0.flags & Self.arrowBits == flags & Self.arrowBits })?.mark, count == (over ? 1 : 0) + (under ? 1 : 0), count > 0 else { return nil }
            self = .arrow(mark, over: over, under: under)
        case WsdKind.script:
            let over = flags & 0x40 != 0, under = flags & 0x80 != 0, hasBase = flags & 0x10 != 0
            guard over || under, count == (hasBase ? 1 : 0) + (over ? 1 : 0) + (under ? 1 : 0) else { return nil }
            self = hasBase ? .limits(over: over, under: under, stacked: flags & 0x200 != 0) : .script(sup: over, sub: under)
        case WsdKind.smallScript:
            switch flags >> 8 & 3 {
            case 1: self = .digits(sup: true, String(flags & 0xff))
            case 2: self = .digits(sup: false, String(flags & 0xff))
            case 3 where (1...4).contains(flags & 0xff): self = .digits(sup: true, String(repeating: "′", count: Int(flags & 0xff)))
            default: return nil
            }
        case WsdKind.matrix:
            let rows = Int(flags >> 4 & 0xf), columns = Int(flags & 0xf)
            guard rows > 0, columns > 0, count == rows * columns else { return nil }
            self = .matrix(columns: columns)
        case WsdKind.integral, WsdKind.function:
            let over = flags & 0x500 != 0, under = flags & 0xa00 != 0
            let hasBody = count == 1 + (over ? 1 : 0) + (under ? 1 : 0)
            guard hasBody || count == (over ? 1 : 0) + (under ? 1 : 0), hasBody == (flags & 0x80 != 0) else { return nil }
            let name = o.kind == WsdKind.function ? o.strings.first : Self.symbols[flags >> 12]
            guard let name, !name.isEmpty else { return nil }
            self = .operation(name, over: over, under: under, hasBody: hasBody, stacked: flags & 0x300 != 0)
        case WsdKind.bigParen where count == 2 && (flags == 1 || flags == 2): self = .brace(over: flags == 1)
        case WsdKind.word:
            guard let word = o.strings.first, !word.isEmpty, word.utf16.allSatisfy({ $0 < 0x80 }) else { return nil }
            self = .word(word)
        case WsdKind.chooseBox where o.strings.count == 2: self = .choice
        case WsdKind.choice: self = .option
        case WsdKind.box where count == 1: self = .boxed
        default: return nil
        }
    }

    // MARK: 几行怎么写

    /// 公式框里各行的对齐，在框标志的 0x70 位。relation 按等号对齐，只对矩阵的格子起作用
    enum Align { static let mask: UInt16 = 0x70, center: UInt16 = 0x10, right: UInt16 = 0x20, relation: UInt16 = 0x30 }

    /// 一个 fence 在 .wsd 里的写法
    enum Rows: Equatable {
        /// 括号里放几行
        case lines
        /// 按等号对齐的几行：只有一列的矩阵，每格都标 relation，外面没有括号
        case aligned(rows: Int)
        /// 矩阵，外面没有括号
        case matrix(rows: Int, columns: Int)
        /// 括号里放一个矩阵
        case fenced(rows: Int, columns: Int)
    }

    static func rows(_ inline: Inline) -> Rows? {
        guard case .fence(let left, let right, let rows) = inline else { return nil }
        let cells = rows.map { $0.split(separator: .tab, omittingEmptySubsequences: false) }, columns = cells.map(\.count).max() ?? 1
        // 矩阵的行数和列数各占 4 位
        guard columns > 1, columns < 16, rows.count < 16 else { return .lines }
        let isBare = left.isEmpty && right.isEmpty
        if inline.isAligned, columns == 2, rows.count > 1, rows.allSatisfy({ splitAtRelation($0.filter { $0 != .tab }) == $0 }) { return isBare ? .aligned(rows: rows.count) : .fenced(rows: rows.count, columns: 1) }
        return isBare ? .matrix(rows: rows.count, columns: columns) : .fenced(rows: rows.count, columns: columns)
    }

    static func rows(_ o: WsdObject) -> Rows? {
        func size(_ flags: UInt16) -> (rows: Int, columns: Int) { (Int(flags >> 4 & 0xf), Int(flags & 0xf)) }
        switch o.kind {
        case WsdKind.matrix:
            let n = size(o.flags)
            if n.columns == 1, n.rows > 1, o.boxes.allSatisfy({ $0.flags & Align.mask == Align.relation }) { return .aligned(rows: n.rows) }
            return .matrix(rows: n.rows, columns: n.columns)
        case WsdKind.brace, WsdKind.classBox:
            guard let box = o.boxes.first else { return nil }
            if box.lines.count == 1, box.lines[0].atoms.count == 1, case .object(let inner) = box.lines[0].atoms[0], inner.kind == WsdKind.matrix, o.flags != 0 {
                let n = size(inner.flags)
                if case .aligned? = rows(inner) { return .fenced(rows: n.rows, columns: 1) }
                if n.columns > 1 { return .fenced(rows: n.rows, columns: n.columns) }
            }
            return .lines
        default: return nil
        }
    }

    /// 公式框按等号对齐时认的字符，取自 2.0.7 程序。比制表位少一个 >
    private static let alignMarks = Set("<=≤≥≈")

    /// 在第一个关系符前面放制表符，本软件用它记对齐的位置。没有关系符时返回 nil。
    static func splitAtRelation(_ row: [Inline]) -> [Inline]? {
        var out: [Inline] = []
        for (i, inline) in row.enumerated() {
            guard let (text, mode, format) = inline.run, let at = text.firstIndex(where: alignMarks.contains) else { out.append(inline); continue }
            if at > text.startIndex { out.append(.run(String(text[..<at]), mode, format)) }
            return out.filter { $0 != .slot } + [.tab, .run(String(text[at...]), mode, format)] + row[(i + 1)...]
        }
        return nil
    }
}
