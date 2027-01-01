import CoreBase
public enum TextAlign: String, Codable, Sendable, CaseIterable { case left, center, right, justify }

public struct NumberFormat: Codable, Hashable, Sendable {
    /// 没有指定项目符号时用的
    public static let bullet = "●"
    public enum Numerals: String, Codable, Sendable, CaseIterable {
        case arabic, paddedArabic, chinese, roman, letter, smallLetter, smallRoman, circled, parenthesized, dotted, parenthesizedChinese, financial, stem, branch, stemBranch, wideArabic
    }
    public var numerals: Numerals = .arabic
    /// 多级编号里的位置：第一级不带上级，中间级上下都带，最末级不影响别的级
    public enum Role: String, Codable, Sendable, CaseIterable {
        case first, middle, last
        public var title: String { switch self { case .first: "第一级"; case .middle: "中间级"; case .last: "最末级" } }
    }
    public enum Align: String, Codable, Sendable, CaseIterable { case left, center, right }

    public var prefix = ""
    public var suffix = "."
    /// 接着前面同级的数；false 为自动，遇到更高级别就重数；nil 按段落类型
    public var continues: Bool?
    public var role = Role.middle
    /// 多级编号显示最后几级，0 为全部
    public var depth = 0
    /// 悬挂缩进比编号宽时，编号在里面靠哪边
    public var align = Align.left
    /// 编号和正文之间一共留的空，以字高计。EE 不写这一项时就是 0.2
    public var gap = Self.defaultGap
    public static let defaultGap = 0.2

    public init(numerals: Numerals = .arabic, prefix: String = "", suffix: String = ".") {
        self.numerals = numerals
        self.prefix = prefix
        self.suffix = suffix
    }

    /// 刚改成多级编号时的写法，如 1.2
    public static let multi = NumberFormat(suffix: "")
    public static func continuesByDefault(_ kind: ParagraphKind) -> Bool { kind == .questionTitle }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { if let v = try c.decodeIfPresent(T.self, forKey: key) { value = v } }
        try read(.numerals, &numerals)
        try read(.prefix, &prefix)
        try read(.suffix, &suffix)
        continues = try c.decodeIfPresent(Bool.self, forKey: .continues)
        try read(.role, &role)
        try read(.depth, &depth)
        try read(.align, &align)
        try read(.gap, &gap)
    }

    /// parents 是多级编号的上级数字，各级用同一种数字写法
    public func text(_ n: Int, parents: [Int] = [], separator: String = ".") -> String { prefix + (parents + [n]).map { Self.numeral($0, numerals) }.joined(separator: separator) + suffix }

    private static func pick(_ n: Int, _ list: String) -> String { n > 0 && n <= list.count ? String(Array(list)[n - 1]) : String(n) }

    public static func numeral(_ n: Int, _ kind: Numerals) -> String {
        switch kind {
        case .arabic:
            return String(n)
        case .paddedArabic: return n < 10 ? "0\(n)" : String(n)
        case .wideArabic: return String(String.UnicodeScalarView(String(n).unicodeScalars.map { UnicodeScalar($0.value + 0xfee0)! }))
        case .stemBranch: return n > 0 && n <= 60 ? numeral((n - 1) % 10 + 1, .stem) + numeral((n - 1) % 12 + 1, .branch) : String(n)
        case .letter:
            return n > 0 && n <= 26 ? String(UnicodeScalar(UInt8(64 + n))) : String(n)
        case .smallLetter: return numeral(n, .letter).lowercased()
        case .smallRoman: return numeral(n, .roman).lowercased()
        // 这几种有现成字符的范围是 1–20 或 1–10，超出时用阿拉伯数字
        case .circled: return (1...20).contains(n) ? String(UnicodeScalar(UInt32(0x2460 + n - 1))!) : String(n)
        case .parenthesized: return (1...20).contains(n) ? String(UnicodeScalar(UInt32(0x2474 + n - 1))!) : "(\(n))"
        case .dotted: return (1...20).contains(n) ? String(UnicodeScalar(UInt32(0x2488 + n - 1))!) : "\(n)."
        case .parenthesizedChinese: return (1...10).contains(n) ? String(UnicodeScalar(UInt32(0x3220 + n - 1))!) : "（" + numeral(n, .chinese) + "）"
        case .financial: return pick(n, "壹贰叁肆伍陆柒捌玖拾")
        case .stem: return pick(n, "甲乙丙丁戊己庚辛壬癸")
        case .branch: return pick(n, "子丑寅卯辰巳午未申酉戌亥")
        case .chinese:
            let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
            guard n > 0, n < 100 else { return String(n) }
            if n < 10 { return digits[n] }
            return (n / 10 == 1 ? "" : digits[n / 10]) + "十" + (n % 10 == 0 ? "" : digits[n % 10])
        case .roman:
            var rest = n, out = ""
            for (value, mark) in [(100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
                while rest >= value { out += mark; rest -= value }
            }
            return out
        }
    }
}

public struct Frame: Codable, Hashable, Sendable {
    public var color = "#3A4458"
    public var width = 0.7
    public var dashed = false
    public var radius = 0.0
    /// 上边线穿过首行、下边线穿过末行文字的中间，标题标签常这样压在边框上
    public var startsInLine: Bool?, endsInLine: Bool?
    /// 右下方有浅灰色的阴影
    public var hasShadow: Bool?
    public init() {}
}

/// 每行文字下面贯穿整栏的横线，笔记栏、作文格常用。粗细固定
public struct RowLine: Codable, Hashable, Sendable {
    public static let width = 0.15 * 72 / 25.4
    public var color: String
    /// 线段和空隙依次的长度，单位为线宽。空的是实线
    public var dash: [Double]
    public init(color: String, dash: [Double] = []) { (self.color, self.dash) = (color, dash) }
}

/// 制表位。位置从版心（分栏时为本栏）左边算起，单位毫米。
public struct TabStop: Codable, Hashable, Sendable {
    /// 顺序和 .wsd 里的编号一致
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case left, center, right, bar, decimal, equals
        public var title: String {
            switch self {
            case .left: "左对齐"
            case .center: "居中对齐"
            case .right: "右对齐"
            case .bar: "竖线"
            case .decimal: "小数点对齐"
            case .equals: "等号对齐"
            }
        }
    }
    /// 前导线，填在跳过的空白里。顺序和 .wsd 里的编号一致
    public enum Leader: String, Codable, Sendable, CaseIterable {
        case none, dots, dashes, line, middleDots
        public var title: String {
            switch self {
            case .none: "无"
            case .dots: "点线"
            case .dashes: "虚线"
            case .line: "横线"
            case .middleDots: "中点线"
            }
        }
    }
    public var position: Double
    public var kind: Kind
    public var leader: Leader
    public init(_ position: Double, _ kind: Kind = .left, leader: Leader = .none) { (self.position, self.kind, self.leader) = (position, kind, leader) }

    /// 没有设置制表位时，每隔这么远一个，毫米（A04 19:17）
    public static let step = 7.5
    /// 等号对齐时认的关系符，和原版一致
    public static let relations = Set("<=>≤≥≈")

    /// 让哪个字符落在制表位上；nil 表示按整段文字的左边、中间或右边对齐
    public var anchors: Set<Character>? { kind == .equals ? Self.relations : kind == .decimal ? ["."] : nil }
}

/// 段落的外观。长度单位：字号和间距为磅，缩进为字符。
/// JSON 里可以只写和默认值不同的字段。
public struct ParagraphStyle: Hashable, Sendable {
    public var cjkFont = "Songti SC"
    /// 和 .wsd 里写的一致：Windows 没有 STIX
    public var latinFont = "Times New Roman"
    public var size = 10.5
    public var bold = false
    public var color = "#1A1A1A"
    public var firstLineIndent = 0.0
    public var leftIndent = 0.0
    public var rightIndent = 0.0
    public var lineSpacing = 1.5
    /// 最小行高，磅。留白段落用它定高度
    public var minimumHeight = 0.0
    /// 最小行高，字号的倍数。来自 .wsd，改行距时清掉
    public var minimumSpacing: Double?
    /// 几行留白合成一行来排时，第一行基线以上的高度。到栏底只看第一行放不放得下，其余的就地截掉。只在排版时用，不存盘
    public var firstRowRise: Double?
    /// 空段落的主要字体是西文时记下名字：空行的高低按它算，不按中文字体
    public var emptyFont: String?
    /// 紧凑排列：高的公式先占用行距，占满了才撑开这一行；否则行距总是加在内容之外
    public var isCompact = true
    public var italic = false
    public var before = 0.0
    public var after = 0.0
    public var numberFormat = NumberFormat()
    public var numberColor: String?
    /// 编号独立的字体，没指定的属性跟随正文。
    public var numberFont: TextFormat?
    /// 编号和标题的装饰
    public var ornament: Ornament?
    public var fill: String?
    public var frame: Frame?
    public var rowLine: RowLine?
    public var padding = 6.0
    /// 底框上下的内边距；nil 为和左右一样
    public var paddingY: Double?
    /// 数学字体，取 fonts.json 里 mathFamilies 的名称；nil 用默认
    public var mathFont: String?
    /// 折行后对齐到编号后面，而不是回到左缩进
    public var hangsNumber = false
    /// 选项列之间至少留的空，单位为字符。放不下时自动减少列数
    public var optionGap = 1.0
    /// 以下属于单段设置，不随 F3 / F12 传播（A04 05:42）。
    public var align = TextAlign.left
    public var tabs: [TabStop] = []
    /// 没有制表位时，制表符把后面的文字推到行末，中间画这种线；nil 为按默认间距跳
    public var endTab: TabStop.Leader?

    public init() {}

    /// 只有文字时的行高是字号的几倍
    public var pitch: Double { max(lineSpacing, minimumSpacing ?? 0) }

    /// 取 other 的外观，保留自己的单段设置。
    public func adopting(_ other: ParagraphStyle) -> ParagraphStyle {
        var result = other
        result.align = align
        result.tabs = tabs
        result.endTab = endTab
        return result
    }
}

extension ParagraphStyle: Codable {
    enum CodingKeys: String, CodingKey {
        case cjkFont, latinFont, size, bold, color, firstLineIndent, leftIndent, lineSpacing
        case before, after, numberFormat, numberColor, numberFont, ornament, fill, frame, rowLine, padding, paddingY, align, mathFont, hangsNumber, optionGap, rightIndent, minimumHeight, minimumSpacing, isCompact, italic, tabs, endTab, emptyFont
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ path: WritableKeyPath<ParagraphStyle, T>) throws {
            if let value = try c.decodeIfPresent(T.self, forKey: key) { self[keyPath: path] = value }
        }
        try read(.cjkFont, \.cjkFont)
        try read(.latinFont, \.latinFont)
        emptyFont = try c.decodeIfPresent(String.self, forKey: .emptyFont)
        try read(.size, \.size)
        try read(.bold, \.bold)
        try read(.color, \.color)
        try read(.firstLineIndent, \.firstLineIndent)
        try read(.leftIndent, \.leftIndent)
        try read(.lineSpacing, \.lineSpacing)
        try read(.before, \.before)
        try read(.after, \.after)
        try read(.numberFormat, \.numberFormat)
        try read(.padding, \.padding)
        paddingY = try c.decodeIfPresent(Double.self, forKey: .paddingY)
        try read(.align, \.align)
        try read(.hangsNumber, \.hangsNumber)
        try read(.optionGap, \.optionGap)
        try read(.rightIndent, \.rightIndent)
        try read(.minimumHeight, \.minimumHeight)
        try read(.italic, \.italic)
        try read(.isCompact, \.isCompact)
        minimumSpacing = try c.decodeIfPresent(Double.self, forKey: .minimumSpacing)
        try read(.tabs, \.tabs)
        endTab = try c.decodeIfPresent(TabStop.Leader.self, forKey: .endTab)
        mathFont = try c.decodeIfPresent(String.self, forKey: .mathFont)
        numberFont = try c.decodeIfPresent(TextFormat.self, forKey: .numberFont)
        numberColor = try c.decodeIfPresent(String.self, forKey: .numberColor)
        ornament = try c.decodeIfPresent(Ornament.self, forKey: .ornament)
        fill = try c.decodeIfPresent(String.self, forKey: .fill)
        frame = try c.decodeIfPresent(Frame.self, forKey: .frame)
        rowLine = try c.decodeIfPresent(RowLine.self, forKey: .rowLine)
    }
}

/// 段落特征：类型、级别、项目类型，题内再加试题类别。
public struct StyleFeature: Codable, Hashable, Sendable {
    public var kind: ParagraphKind
    public var level: Int
    public var item: ItemKind
    public var category: QuestionClass?

    public init(kind: ParagraphKind, level: Int = 0, item: ItemKind = .none, category: QuestionClass? = nil) {
        self.kind = kind
        self.level = level
        self.item = item
        self.category = category
    }

    /// 是否算“类似段落”。标题类忽略项目类型。
    public func isSimilar(to other: StyleFeature) -> Bool {
        guard kind == other.kind, level == other.level, category == other.category else { return false }
        return kind.isTitleLike || item == other.item
    }
}

public struct StyleDefinition: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var feature: StyleFeature
    public var style: ParagraphStyle

    public init(feature: StyleFeature, style: ParagraphStyle) {
        self.feature = feature
        self.style = style
    }

    enum CodingKeys: String, CodingKey { case kind, level, item, category, style }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        feature = StyleFeature(
            kind: try c.decode(ParagraphKind.self, forKey: .kind),
            level: try c.decodeIfPresent(Int.self, forKey: .level) ?? 0,
            item: try c.decodeIfPresent(ItemKind.self, forKey: .item) ?? .none,
            category: try c.decodeIfPresent(QuestionClass.self, forKey: .category))
        style = try c.decode(ParagraphStyle.self, forKey: .style)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(feature.kind, forKey: .kind)
        try c.encode(feature.level, forKey: .level)
        try c.encode(feature.item, forKey: .item)
        try c.encodeIfPresent(feature.category, forKey: .category)
        try c.encode(style, forKey: .style)
    }
}

public struct ParagraphStyleTable: Codable, Hashable, Sendable {
    public var definitions: [StyleDefinition]
    /// 出厂样式，程序启动时设一次。表里找不到时用它，所以清空了样式表仍能新建各种段落（A05 06:24）
    nonisolated(unsafe) public static var factory: [StyleDefinition] = []
    public init(definitions: [StyleDefinition] = []) { self.definitions = definitions }

    public func definition(for feature: StyleFeature) -> StyleDefinition? {
        definitions.first { $0.feature.isSimilar(to: feature) }
    }

    /// 登记：同特征则替换，否则新增。
    public mutating func register(_ style: ParagraphStyle, for feature: StyleFeature) {
        if let i = definitions.firstIndex(where: { $0.feature.isSimilar(to: feature) }) {
            definitions[i].style = style
            // 标题类匹配时忽略项目类型，所以要单独记下有没有编号（EE-06-06）
            if feature.kind.isTitleLike { definitions[i].feature.item = feature.item }
        } else {
            definitions.append(StyleDefinition(feature: feature, style: style))
        }
    }

    /// 查表；题内角色缺少定义时借用题目的底色和边框（B06 02:05）。
    /// 找不到时依次用：同类同角色的其他级别、不分类别的角色默认值、出厂样式、内置默认值。
    /// 不去借别的类别，否则改了一类题，二、三类会跟着变（EE-06-09）。
    public func resolve(_ feature: StyleFeature) -> ParagraphStyle {
        if let found = definition(for: feature) { return found.style }
        func nearest(_ list: [StyleDefinition]) -> ParagraphStyle? {
            let sameKind = list.filter { $0.feature.kind == feature.kind }
            return (sameKind.first { $0.feature.category == feature.category && $0.feature.level == feature.level }
                ?? sameKind.first { $0.feature.category == feature.category }
                ?? sameKind.first { $0.feature.category == nil })?.style
        }
        var style = nearest(definitions) ?? nearest(Self.factory) ?? ParagraphStyle()
        if let category = feature.category, feature.kind != .questionTitle,
           let title = definition(for: StyleFeature(kind: .questionTitle, category: category)) {
            style.fill = title.style.fill
            style.frame = title.style.frame
        }
        return style
    }
}
