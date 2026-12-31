import CoreBase
/// 答案、解析、留白显示到什么程度，随文档保存，和 EE 的「显示／隐藏／完全隐藏」对应。内容本身不删。
public struct Edition: Codable, Hashable, Sendable {
    public enum Part: String, Codable, CaseIterable, Sendable {
        /// blank 只留位置，hidden 连位置也不留
        case shown, blank, hidden
        public var title: String { ["显示", "隐藏，留位置", "完全隐藏"][Self.allCases.firstIndex(of: self)!] }
    }
    /// 单独隐藏的一种段落（EE「隐藏类似段落」），比类型、题类和缩进级别
    public struct Kind: Codable, Hashable, Sendable {
        public var kind: ParagraphKind, category: QuestionClass?, level: Int
        public init(kind: ParagraphKind, category: QuestionClass? = nil, level: Int = 0) { (self.kind, self.category, self.level) = (kind, category, level) }
        public init(_ p: Paragraph) { self.init(kind: p.kind, category: p.question?.category, level: p.level) }
        public var title: String { (category.map { $0.title + "的" } ?? "") + kind.title + (level > 0 ? "（级别 \(level)）" : "") }
    }

    public var answers = Part.shown, analysis = Part.shown, space = Part.shown
    public var kinds: Set<Kind> = []

    public init(answers: Part = .shown, analysis: Part = .shown, space: Part = .shown) { (self.answers, self.analysis, self.space) = (answers, analysis, space) }

    /// 全部显示：新文档和编辑时的样子，也就是教师卷
    public static let all = Edition()
    /// 常用的两种。学生卷不带答案和解析
    public static let teacher = all, student = Edition(answers: .hidden, analysis: .hidden)
    public static let presets = [teacher, student]

    public var title: String {
        !kinds.isEmpty ? "自选内容" : isTeacher ? "教师卷" : isStudent ? "学生卷" : "自选内容"
    }

    /// 看答案和解析，不管留白
    public var isTeacher: Bool { answers == .shown && analysis == .shown && kinds.isEmpty }
    public var isStudent: Bool { answers == .hidden && analysis == .hidden && kinds.isEmpty }

    /// 换成教师卷或学生卷，留白照旧
    public func switched(to preset: Edition) -> Edition { Edition(answers: preset.answers, analysis: preset.analysis, space: space) }

    /// 题后的答题空间只在不带答案时留
    public var leavesRoom: Bool { hidesAnswers && space != .hidden }
    /// 填空线、答题括号里的答案和答案段一起隐藏
    public var hidesAnswers: Bool { answers != .shown }

    public func state(of p: Paragraph) -> Part {
        if !kinds.isEmpty, kinds.contains(Kind(p)) { return .hidden }
        switch p.kind {
        case .answer: return answers
        case .analysis: return analysis
        case .space: return space
        default: return .shown
        }
    }
    public func shows(_ p: Paragraph) -> Bool { state(of: p) != .hidden }
}

extension Document {
    /// audit/ee-alignment 里的检查脚本用的旧名字
    public var defaultEdition: Edition { edition }
}

// MARK: .wsd 里的标志

extension Edition {
    /// 答案和解析的标志：0x02、0x08 答案留位、全隐，0x10、0x04 解析留位、全隐；另一个 u16 里 0x10、0x08 留白留位、全隐（逐个命令在 EE 里试过）
    private static let bits: (answers: (UInt16, UInt16), analysis: (UInt16, UInt16), space: (UInt16, UInt16)) = ((0x02, 0x08), (0x10, 0x04), (0x10, 0x08))

    init(exam: UInt16, space: UInt16, table: [UInt8]) {
        func part(_ v: UInt16, _ b: (UInt16, UInt16)) -> Part { v & b.1 != 0 ? .hidden : v & b.0 != 0 ? .blank : .shown }
        self.init(answers: part(exam, Self.bits.answers), analysis: part(exam, Self.bits.analysis), space: part(space, Self.bits.space))
        for (n, byte) in table.enumerated() where byte != 0 {
            guard let (kind, category) = Self.slots.first(where: { $0.value == n })?.key.pair else { continue }
            for level in 0..<8 where byte & 1 << level != 0 { kinds.insert(.init(kind: kind, category: category, level: level)) }
        }
    }

    func flags(exam: UInt16, space old: UInt16) -> (exam: UInt16, space: UInt16) {
        func bit(_ p: Part, _ b: (UInt16, UInt16)) -> UInt16 { p == .hidden ? b.1 : p == .blank ? b.0 : 0 }
        return (exam & ~0x1e | bit(answers, Self.bits.answers) | bit(analysis, Self.bits.analysis), old & ~0x18 | bit(space, Self.bits.space))
    }

    /// 「隐藏类似段落」的 32 字节表：每种段落一个字节，每个缩进级别一位
    var table: [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        for k in kinds { if let n = Self.slots[Slot(k.kind, k.category)] { out[n] |= 1 << UInt8(min(k.level, 7)) } }
        return out
    }

    private struct Slot: Hashable {
        var kind: ParagraphKind, category: QuestionClass?
        init(_ kind: ParagraphKind, _ category: QuestionClass?) { (self.kind, self.category) = (kind, category) }
        var pair: (ParagraphKind, QuestionClass?) { (kind, category) }
    }
    /// 题内的段落按题类错开 8：题干 8、答案 9、解析 10、留白 11、选项 12、题目 15，二类 +8、三类 +16
    private static let slots: [Slot: Int] = {
        var out: [Slot: Int] = [:]
        for kind in ParagraphKind.allCases where !kind.isQuestionPart && kind != .other { out[Slot(kind, nil)] = Int(WsdImport.kindCode(kind)) }
        for (kind, n) in [(ParagraphKind.stem, 8), (.answer, 9), (.analysis, 10), (.space, 11), (.options, 12), (.questionTitle, 15)] {
            out[Slot(kind, .one)] = n; out[Slot(kind, .two)] = n + 8; out[Slot(kind, .three)] = n + 16
        }
        return out.filter { $0.value < 32 }
    }()
}
