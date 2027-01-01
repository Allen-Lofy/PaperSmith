import CoreBase
/// 文字类型，对应“常规 / 数学 / 自定义 / 尺寸”。
public enum TextMode: String, Codable, CaseIterable, Sendable {
    case normal, math, custom, size
    public var title: String {
        switch self {
        case .normal: "常规"
        case .math: "数学"
        case .custom: "自定义"
        case .size: "尺寸"
        }
    }
}

/// 一段文字里和段落样式不同的外观。只写不同的项，段落样式改了，其余仍跟着变。
public struct TextFormat: Hashable, Codable, Sendable {
    public var color: String?
    public var bold: Bool?
    public var italic: Bool?
    public var underline: Bool?
    /// EE 线型编号 0…15，nil 表示普通单线。
    public var underlineStyle: UInt8?
    /// 下划线的颜色，nil 时和文字一样
    public var underlineColor: String?
    public var size: Double?
    public var cjkFont: String?
    public var latinFont: String?
    /// 整体上移，磅
    public var raise: Double?
    public init() {}
    public var isEmpty: Bool { self == TextFormat() }

    /// 去掉和段落样式相同的项。数学里直立和字体都是单独指定的，不能去。
    mutating func drop(sameAs style: ParagraphStyle, mode: TextMode) {
        if color == style.color { color = nil }
        if bold == style.bold { bold = nil }
        if mode != .math, italic == style.italic { italic = nil }
        if underline == false { underline = nil }
        if underline == nil { underlineColor = nil; underlineStyle = nil }
        if underlineStyle == 0 { underlineStyle = nil }
        if size == style.size { size = nil }
        if cjkFont == style.cjkFont { cjkFont = nil }
        if mode != .math, latinFont == style.latinFont { latinFont = nil }
        if raise == 0 { raise = nil }
    }
}

/// 方框的样子，长度单位为磅。
public struct BoxLook: Hashable, Codable, Sendable {
    public enum Shape: Int, Codable, Sendable { case rect, ellipse, rounded, leftRounded, rightRounded, capsule, leftHalf, rightHalf, arrow, chevron }
    public var shape = Shape.rect
    public var width = 0.6
    public var color: String?
    public var fill: String?
    /// 框里、框外的左右和上下空白
    public var paddingX = 3.0, paddingY = 2.0, marginX = 0.0, marginY = 0.0
    public var align = TextAlign.left
    public init() {}
}

/// 分式的变体外观，对应文件里分式对象（0x11）的标志位（不含排版时才有的自动缩小位 0x0100）。
public struct FractionStyle: Hashable, Codable, Sendable {
    /// 形态（flags & 0x03）：横线分式、错位斜分式、行内斜分式、竖分隔。
    public enum Kind: Int, Hashable, Codable, Sendable { case bar = 0, beveled = 1, slash = 2, vertical = 3 }
    /// 字号档位（flags & 0xF0）：正常（0x00）、小号（0x10，子框 0x8015）、角标号/紧凑（0x20，子框 0x0014）。
    public enum Scale: Int, Hashable, Codable, Sendable { case normal = 0, small = 1, compact = 2 }
    public var kind = Kind.bar
    public var scale = Scale.normal
    /// 无线分式（flags & 0x04），不画分数线。
    public var isBarless = false
    public init(kind: Kind = .bar, scale: Scale = .normal, isBarless: Bool = false) {
        (self.kind, self.scale, self.isBarless) = (kind, scale, isBarless)
    }
    public var isDefault: Bool { self == FractionStyle() }
    public var normalized: FractionStyle? { isDefault ? nil : self }
}

/// 行内内容。公式是结构而不是图片，可以继续编辑和嵌套。
public indirect enum Inline: Hashable, Codable, Sendable {
    case text(String, TextMode)
    /// 带局部格式的文字
    case styled(String, TextMode, TextFormat)
    /// 数学里要直立的词，例如 sin、log
    case function(String)
    /// 分式。第三项为变体外观，nil 表示默认普通横分式（向后兼容既有 .edudoc）。
    case fraction([Inline], [Inline], FractionStyle? = nil)
    case root(index: [Inline]?, body: [Inline])
    case script(sup: [Inline]?, sub: [Inline]?)
    /// 左右界可以不同，也可以为空；多行时界符随高度伸展
    case fence(left: String, right: String, rows: [[Inline]])
    case accent(Accent, [Inline])
    /// 待填的空槽
    case slot
    case tab
    case softBreak
    /// 结构化选项，字母按顺序生成，手打的 “A.” 不算
    case option
    /// 填空横线，参数为字符宽度
    case blank(Double)
    /// 带答案的填空，参数为最小字符宽度和答案。学生卷只留横线
    case fill(Double, [Inline])
    /// 选择题的答案括号。学生卷里空着
    case choice(String)
    /// 上下带内容的主体，如 lim；stacked 为正上正下，否则在右上右下
    case limits(base: [Inline], over: [Inline]?, under: [Inline]?, stacked: Bool)
    /// 求和、积分等
    case operation(String, over: [Inline]?, under: [Inline]?, body: [Inline], stacked: Bool)
    /// 加框的几行文字。第二项为框的样子，nil 为普通方框
    case boxed([[Inline]], BoxLook? = nil)
    case table(Table)
    /// 配图，名称指向文档的 figures
    case figure(String)
    /// 脚注、尾注
    case note(Note)
    /// 书签，只记一个位置，不占宽度
    case bookmark(String)
    /// 本软件还不能显示的内容，参数为出处和说明。写回 .wsd 时照抄
    case foreign(String, String)

    public enum Accent: String, Codable, Sendable { case arrow, bar, arc, hat, leftArrow, doubleArrow, doubleBar, tilde, underBar, underDoubleBar, dot, doubleDot, overBrace, underBrace
        case tripleDot, acute, grave, breve, check, ring, underArrow, underLeftArrow, underDoubleArrow
        public var isUnder: Bool { [.underBar, .underDoubleBar, .underBrace, .underArrow, .underLeftArrow, .underDoubleArrow].contains(self) }
    }

    /// 多行公式是不是按等号对齐：每行从第二格起，隔一格以关系符开头，例如 \begin{aligned}（自定规则）。
    /// 只看左边没有界符或是花括号的，免得把矩阵当成对齐。
    public var isAligned: Bool {
        guard case .fence(let left, let right, let rows) = self, right.isEmpty, left.isEmpty || Self.isBrace(left) else { return false }
        let cells = rows.map { $0.split(separator: .tab, omittingEmptySubsequences: false) }
        let heads = cells.flatMap { row in row.indices.filter { $0 % 2 == 1 }.map { row[$0].first?.run?.text.first } }
        return heads.contains { $0 != nil } && heads.allSatisfy { $0.map(Self.relations.contains) ?? true }
    }

    /// 是不是矩阵：分了几列，又不是按等号对齐或分段函数。矩阵的各列居中
    public var isMatrix: Bool {
        guard case .fence(let left, let right, let rows) = self else { return false }
        return !(Self.isBrace(left) && right.isEmpty) && !isAligned && rows.contains { $0.contains(.tab) }
    }

    /// 分类用的树状线，写在 fence 的左界符里
    public static let treeMark = "├"
    /// 分类用的大括号，行距比公式里的分段函数松一点。只来自 .wsd 的分类框，别处都当作 {
    public static let classMark = "⎨"
    public static func isBrace(_ mark: String) -> Bool { mark == "{" || mark == classMark }

    /// 公式里的关系符，两边留的空比运算符大
    public static let relations = Set("=≠<>≤≥≈≡∈∉⊆⊇⊂⊃∥⫽⊥→⇒⇔∽≌≅∝←↔⇐≃≢≜≔≐≪≫∋⊊⊋⊄⊈∤∦↦≺≻∣")
    /// 有上下限的大符号
    public static let bigOperators = Set("∑∏∐⋃⋂∫∬∭∮∯∰")
    public static let integrals = Set("∫∬∭∮∯∰")

    /// 文字和它的格式；不是文字时为 nil。
    public var run: (text: String, mode: TextMode, format: TextFormat)? {
        switch self {
        case .text(let s, let mode): (s, mode, TextFormat())
        case .styled(let s, let mode, let format): (s, mode, format)
        default: nil
        }
    }

    public static func run(_ text: String, _ mode: TextMode, _ format: TextFormat) -> Inline { format.isEmpty ? .text(text, mode) : .styled(text, mode, format) }

    public var plainText: String {
        switch self {
        case .text(let s, _), .styled(let s, _, _), .function(let s): s
        case .fraction(let a, let b, _): Self.wrapped(a) + "/" + Self.wrapped(b)
        case .root(_, let body): "√" + Self.wrapped(body)
        case .script(let sup, let sub): Self.small(sub, "₀₁₂₃₄₅₆₇₈₉", "_") + Self.small(sup, "⁰¹²³⁴⁵⁶⁷⁸⁹", "^")
        case .fence(let l, let r, let rows): l + rows.map { $0.map(\.plainText).joined() }.joined(separator: "; ") + r
        case .accent(_, let body): body.map(\.plainText).joined()
        case .slot: "□"
        case .tab, .softBreak: " "
        case .option: "  "
        case .blank: "____"
        case .fill(_, let answer): answer.isPlaceholder ? "____" : answer.map(\.plainText).joined()
        case .choice(let answer): "(" + (answer.isEmpty ? "  " : answer) + ")"
        case .limits(let base, let over, let under, _): base.map(\.plainText).joined() + Self.small(under, "₀₁₂₃₄₅₆₇₈₉", "_") + Self.small(over, "⁰¹²³⁴⁵⁶⁷⁸⁹", "^")
        case .operation(let symbol, let over, let under, let body, _):
            symbol + Self.small(under, "₀₁₂₃₄₅₆₇₈₉", "_") + Self.small(over, "⁰¹²³⁴⁵⁶⁷⁸⁹", "^") + body.map(\.plainText).joined()
        case .boxed(let rows, _): rows.map { $0.map(\.plainText).joined() }.joined(separator: " ")
        case .table(let table): table.cells.flatMap(\.paragraphs).map(\.plainText).joined(separator: " ")
        case .figure, .note, .bookmark: ""
        case .foreign(_, let title): "[" + title + "]"
        }
    }

    /// 摘要里的分式和根式，内容不止一个字符时加括号，避免读错
    private static func wrapped(_ content: [Inline]) -> String {
        let text = content.map(\.plainText).joined()
        return text.count > 1 && !text.allSatisfy(\.isNumber) ? "(" + text + ")" : text
    }

    private static func small(_ content: [Inline]?, _ digits: String, _ mark: String) -> String {
        guard let content else { return "" }
        let text = content.map(\.plainText).joined(), table = Array(digits)
        if text.allSatisfy({ $0.isASCII && $0.isNumber }) { return String(text.map { table[$0.wholeNumberValue!] }) }
        return mark + text
    }
}
