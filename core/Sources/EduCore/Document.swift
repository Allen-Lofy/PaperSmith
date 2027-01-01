import CoreBase
public struct PageSetup: Codable, Hashable, Sendable {
    public var name = "A4 纵向"
    /// 毫米
    public var width = 210.0, height = 297.0
    public var top = 22.0, bottom = 20.0, left = 26.0, right = 24.0
    /// 装订线：左边另外多留的宽度，毫米
    public var gutter = 0.0
    public var seal: PageSeal?
    public var backdrop: PageBackdrop?
    /// 文字左边到纸边的距离和版心宽，毫米
    public var textLeft: Double { left + gutter }
    public var textWidth: Double { width - left - gutter - right }
    /// 分栏和栏间距，毫米
    public var columns = 1, columnGap = 6.0
    /// 不超过半页的题不拆到两页（自定规则）
    public var keepsQuestions = true
    /// 页眉和页脚，可以写 {页码}、{总页数}、{卷名}
    public var header = "", footer = ""
    public init() {}

    enum CodingKeys: String, CodingKey { case name, width, height, top, bottom, left, right, columns, columnGap, keepsQuestions, header, footer, gutter, seal, backdrop }

    /// 只写和默认值不同的字段也能读。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ path: WritableKeyPath<PageSetup, T>) throws {
            if let value = try c.decodeIfPresent(T.self, forKey: key) { self[keyPath: path] = value }
        }
        try read(.name, \.name)
        for (key, path) in [(CodingKeys.width, \PageSetup.width), (.height, \.height), (.top, \.top), (.bottom, \.bottom), (.left, \.left), (.right, \.right), (.gutter, \.gutter)] {
            try read(key, path)
        }
        seal = try c.decodeIfPresent(PageSeal.self, forKey: .seal)
        backdrop = try c.decodeIfPresent(PageBackdrop.self, forKey: .backdrop)
        try read(.columns, \.columns)
        try read(.columnGap, \.columnGap)
        try read(.keepsQuestions, \.keepsQuestions)
        try read(.header, \.header)
        try read(.footer, \.footer)
    }
}

/// 从某一页开始的一节：可以有自己的背景、页边距和栏数。
///
/// 背景是配图的名字，画在正文下面，坐标以版心左上角为原点。
public struct PageSection: Codable, Hashable, Sendable {
    public var every: [String] = []
    /// 首页、偶数页单独用的，nil 为和其他页一样
    public var first: [String]?, even: [String]?
    /// 左、上、右、下，毫米；nil 为用整份文档的
    public var margins: [Double]?
    /// 偶数页的左右页边距互换
    public var isMirrored: Bool?
    /// 整页的底色
    public var color: String?
    /// 用表格排的页眉和页脚，nil 为接着用前一节的
    public var header: Running?, footer: Running?
    /// 页眉、页脚离正文的距离，毫米；nil 为 3（EE 的默认值）
    public var runningGaps: [Double]?
    public static let defaultGaps = [3.0, 3]
    public var number: PageNumber?
    /// 页码从几开始，nil 为接着前一节数
    public var startNumber: Int?
    /// 这一节的第一页必须是奇数页或偶数页，不是时页码多跳一个
    public enum Parity: String, Codable, Hashable, Sendable { case odd, even }
    public var startsOn: Parity?
    /// 播放时换到这一节各页的效果，nil 为用整份文档的
    public var turn: PageTurn?

    /// 前面排到 previous 页时，这一节的第一页是第几页
    public func firstNumber(after previous: Int) -> Int {
        let n = startNumber ?? previous + 1
        return startsOn == .odd && n % 2 == 0 || startsOn == .even && n % 2 != 0 ? n + 1 : n
    }
    public struct Divider: Codable, Hashable, Sendable {
        public var width: Double
        public var kind: UInt8
        public var color: String
    }
    public var divider: Divider?
    public var columns: Int?, columnGap: Double?
    public init() {}
    var names: [String] { every + (first ?? []) + (even ?? []) }
    var tables: [Table] { [header, footer].compactMap { $0 }.flatMap { [$0.every, $0.first, $0.even].compactMap { $0 } } }

    /// 一节的页眉或页脚。首页、偶数页没有单独的就用平常的那份。
    public struct Running: Codable, Hashable, Sendable {
        public var every: Table?, first: Table?, even: Table?
        /// 改回用整份文档的页眉页脚文字；nil 为用这里的表格，都没有就是不显示
        public var usesDocument: Bool?
        /// 首页留空
        public var hidesFirst: Bool { first.map { t in t.cells.allSatisfy { $0.paragraphs.allSatisfy(\.content.isEmpty) && !$0.borders.contains(true) } } ?? false }
        public init(every: Table? = nil, first: Table? = nil, even: Table? = nil) { (self.every, self.first, self.even) = (every, first, even) }
    }

    /// 单独放的页码，位置从版心的边算起。
    public struct PageNumber: Codable, Hashable, Sendable {
        /// outer 为单页在右、双页在左，inner 反过来
        public enum Side: String, Codable, Hashable, Sendable { case left, center, right, outer, inner }
        /// 可以写 {页码}、{总页数}
        public var text: String
        public var side: Side
        public var isTop: Bool, hidesFirst: Bool
        /// 离版心上下边和左右边的距离，毫米
        public var gap: Double, inset: Double
        public var size: Double, color: String?
        /// nil 为 1、2、3
        public var numerals: NumberFormat.Numerals?
        public init(text: String, side: Side = .center, isTop: Bool = false, hidesFirst: Bool = false, gap: Double = 5, inset: Double = 0, size: Double = 9, color: String? = nil,
                    numerals: NumberFormat.Numerals? = nil) {
            (self.text, self.side, self.isTop, self.hidesFirst, self.gap, self.inset, self.size, self.color) = (text, side, isTop, hidesFirst, gap, inset, size, color)
            self.numerals = numerals
        }
    }
}

public struct Document: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var page = PageSetup()
    public var paragraphs: [Paragraph]
    public var styles: ParagraphStyleTable
    /// 随文档保存的配图
    public var figures: [String: Figure] = [:]
    /// 图片原始数据，PNG、JPEG 等
    public var pictures: [String: Data] = [:]
    /// 段落用名字引用，从那一段起生效
    public var sections: [String: PageSection] = [:]
    /// 输出时答案、解析、留白显示到什么程度
    public var edition = Edition.all
    /// 播放设置，nil 为没设过，按出厂的几条
    public var playback: Playback?
    /// 公式的大小、间距和样子
    public var mathLook = MathLook()
    /// 从 .wsd 打开时保留的原文件，保存时没改的部分照抄
    public var source: WsdSource?

    public init(name: String, paragraphs: [Paragraph] = [], styles: ParagraphStyleTable) {
        self.name = name
        self.paragraphs = paragraphs
        self.styles = styles
    }

    /// 题目所在的连续范围。
    public func questionRange(at index: Int) -> ClosedRange<Int>? {
        guard paragraphs.indices.contains(index), let id = paragraphs[index].question?.id else { return nil }
        var lower = index, upper = index
        while lower > 0, paragraphs[lower - 1].question?.id == id { lower -= 1 }
        while upper + 1 < paragraphs.count, paragraphs[upper + 1].question?.id == id { upper += 1 }
        return lower...upper
    }

    public struct OutlineEntry: Identifiable, Hashable, Sendable {
        public var id: UUID
        public var title: String
        public var depth: Int
        public var category: QuestionClass?
        public var isBigTitle: Bool
    }

    /// 导航目录。先比类型，同类型再比级别；大标题独立显示（A03 17:56）。
    public func outline(showing categories: Set<QuestionClass>) -> [OutlineEntry] {
        let numbers = numbering()
        var stack: [(rank: Int, level: Int)] = []
        var out: [OutlineEntry] = []
        for p in paragraphs {
            guard let rank = p.kind.outlineRank else { continue }
            if let c = p.question?.category, !categories.contains(c) { continue }
            // “1.1 集合”中间空一格，“一、集合”不用
            let number = numbers[p.id] ?? "", needsGap = number.last.map { $0.isLetter || $0.isNumber } ?? false
            let title = number + (needsGap ? " " : "") + p.plainText
            if p.kind == .bigTitle {
                stack = []
                out.append(.init(id: p.id, title: title, depth: 0, category: nil, isBigTitle: true))
                continue
            }
            while let last = stack.last, (last.rank, last.level) >= (rank, p.level) { stack.removeLast() }
            out.append(.init(id: p.id, title: title, depth: stack.count, category: p.question?.category, isBigTitle: false))
            stack.append((rank, p.level))
        }
        return out
    }
}
