import CoreBase
/// 播放时一样内容怎么出现。效果的名字和方向在 play.json
public struct Motion: Codable, Hashable, Sendable {
    /// 和前一个同时，前一个放完，任意点击，点中它自己
    public enum Trigger: String, Codable, Hashable, CaseIterable, Sendable { case with, after, click, hit }
    public var effect: String, option = 0, trigger = Trigger.click
    /// 秒
    public var delay = 0.0, length = 0.5
    public var easesIn: Bool?, easesOut: Bool?
    public init(_ effect: String, option: Int = 0, trigger: Trigger = .click, length: Double = 0.5) { (self.effect, self.option, self.trigger, self.length) = (effect, option, trigger, length) }
}

/// 一种入场效果，来自 play.json。wsd 是 .wsd 里的编号和后面两个字节，wsdAlso 是读进来当成它的其他编号
public struct PlayEffect: Decodable, Sendable {
    public var id: String, title: String, options: [String]?
    var wsd: [UInt8]?, wsdAlso: [UInt8]?
    nonisolated(unsafe) public static var all: [PlayEffect] = []
    /// 哪张表里都没有时用的
    static let fallback = PlayEffect(id: "fade", title: "渐变", options: nil, wsd: nil, wsdAlso: nil)
}

/// 换到下一页的效果
public struct PageTurn: Codable, Hashable, Sendable {
    /// 空的是直接换
    public var effect = "", length = 0.75
    /// 本页放完后等几秒自动翻页，nil 为只等点击
    public var wait: Double?
    /// 各种效果的 id，次序和 .wsd 里的编号一样，来自 play.json
    nonisolated(unsafe) public static var names: [String] = []
    public init() {}
}

/// 一条默认动画：哪种内容，怎么出现
public struct PlayRule: Codable, Hashable, Sendable {
    /// 段落里的一块：填空的答案、选择题的答案、文字框、图、表格
    public enum Piece: String, Codable, Hashable, CaseIterable, Sendable { case fill, choice, box, figure, table
        public var title: String { switch self { case .fill: "填空的答案"; case .choice: "选择题答案"; case .box: "文字框"; case .figure: "图"; case .table: "表格" } }
    }
    /// .wsd 没有一段自己的动画，记在段末的小标记里，见 WsdLink
    static let keyword = "EduEditor-Play"
    /// kind 和 piece 只写一个。category、level 不写是不论
    public var kind: ParagraphKind?, category: QuestionClass?, level: Int?
    public var piece: Piece?
    public var isOn = true
    public var motion: Motion
    /// 一行一行出现，不写是整段一起
    public var byLine: Bool?
    /// 连着的同类同级段落一起出现
    public var joins: Bool?
    public init(kind: ParagraphKind? = nil, category: QuestionClass? = nil, level: Int? = nil, piece: Piece? = nil, isOn: Bool = true, motion: Motion) {
        (self.kind, self.category, self.level, self.piece, self.isOn, self.motion) = (kind, category, level, piece, isOn, motion)
    }

    func matches(_ p: Paragraph) -> Bool { kind == p.kind && (category == nil || category == p.question?.category) && (level == nil || level == p.level) }
    public var title: String {
        if let piece { return piece.title }
        return (category.map { $0.title + "·" } ?? "") + (kind?.title ?? "本段") + (level.map { "，\($0) 级" } ?? "")
    }
    /// 写得越细的越先用
    var weight: Int { (category == nil ? 0 : 2) + (level == nil ? 0 : 1) }
}

/// 一份文档的播放设置。没设过时用出厂的几条
public struct Playback: Codable, Hashable, Sendable {
    /// 出厂的几条，来自 play.json，程序启动时设一次
    nonisolated(unsafe) public static var factory: [PlayRule] = []
    /// 关掉时所有内容一开始就在，只剩换页的效果
    public var isOn = true
    public var rules: [PlayRule]
    /// 每一页都用的换页效果，分节可以另设
    public var turn: PageTurn?
    public init(rules: [PlayRule] = Self.factory) { self.rules = rules }

    public func rule(for p: Paragraph) -> PlayRule? {
        guard isOn else { return nil }
        if let own = p.play { return own.isOn ? own : nil }
        return rules.filter { $0.isOn && $0.piece == nil && $0.matches(p) }.max { $0.weight < $1.weight }
    }
    public func rule(for piece: PlayRule.Piece) -> PlayRule? { isOn ? rules.first { $0.isOn && $0.piece == piece } : nil }
}
