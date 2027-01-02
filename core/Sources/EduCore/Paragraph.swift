import CoreBase
/// 段落类型。原始值写进 JSON，改名会影响已保存的文件。
public enum ParagraphKind: String, Codable, CaseIterable, Sendable {
    case bigTitle, appendix, heading1, heading2, heading3, smallTitle, subtitle
    case body
    case questionTitle, stem, options, answer, analysis
    case special
    /// 留白：学生答题的空白；其他、目录见 wsd-format.md
    case space, other, contents

    public var title: String {
        switch self {
        case .bigTitle: "大标题"
        case .appendix: "附录"
        case .heading1: "标题1"
        case .heading2: "标题2"
        case .heading3: "标题3"
        case .smallTitle: "小标题"
        case .subtitle: "副标题"
        case .body: "正文"
        case .questionTitle: "题目"
        case .stem: "题干"
        case .options: "选项段落"
        case .answer: "答案"
        case .analysis: "解析"
        case .special: "特殊段落"
        case .space: "留白"
        case .other: "其他"
        case .contents: "目录"
        }
    }

    /// 标题类匹配时忽略项目类型（A04 11:04）。题目按标题类看待（B05 03:26）。
    public var isTitleLike: Bool {
        switch self {
        case .bigTitle, .appendix, .heading1, .heading2, .heading3, .smallTitle, .subtitle, .questionTitle: true
        default: false
        }
    }

    public var isQuestionPart: Bool {
        switch self {
        case .questionTitle, .stem, .options, .answer, .analysis, .space: true
        default: false
        }
    }

    /// 导航等级，数字越小等级越高；nil 表示不进导航（A03 17:02）。
    public var outlineRank: Int? {
        switch self {
        case .bigTitle: 0
        case .appendix: 1
        case .heading1: 2
        case .heading2: 3
        case .heading3: 4
        case .smallTitle: 5
        case .questionTitle: 6
        default: nil
        }
    }
}

/// 一、二、三类试题。只用于分组和样式匹配，与选择题、填空题无关。
public enum QuestionClass: Int, Codable, CaseIterable, Sendable {
    case one = 1, two, three
    public var title: String { ["一类试题", "二类试题", "三类试题"][rawValue - 1] }
}

public struct QuestionRef: Codable, Hashable, Sendable {
    public var id: UUID
    public var category: QuestionClass
    /// 题后分页
    public var breaksAfter = false
    /// 学生卷里题后留的答题空间，毫米
    public var answerSpace = 0.0
    /// 从题库哪一道、哪一版来的，由题库写、题库认（Bank::source），这里只带着。没有的是自己写的
    public var source: String?
    public init(id: UUID = UUID(), category: QuestionClass) {
        self.id = id
        self.category = category
    }
}

/// 项目类型。“无”也参与匹配。
public enum ItemKind: String, Codable, CaseIterable, Sendable {
    case none, bullet, number, multiNumber, label
    public var title: String {
        switch self {
        case .none: "无"
        case .bullet: "项目符号"
        case .number: "项目编号"
        case .multiNumber: "多级编号"
        case .label: "项目标识"
        }
    }
}

public struct Paragraph: Identifiable, Hashable, Codable, Sendable {
    public static let levelRange = 0...7

    public var id = UUID()
    public var kind: ParagraphKind
    /// 缩进级别，和实际缩进距离是两回事。
    public var level = 0
    public var item: ItemKind = .none
    public var question: QuestionRef?
    public var content: [Inline]
    public var style: ParagraphStyle
    /// 选项的对齐列数；nil 表示默认。
    public var optionColumns: Int?
    /// 指定起始编号；nil 接着前面数
    public var startNumber: Int?
    /// 从新的一页开始
    public var startsPage = false
    /// 从下一栏开始，没有下一栏时就是下一页
    public var startsColumn = false
    /// 不单独留在页末，和下一段的开头排在同一页
    public var keepsNext = false
    /// 从这一段起是哪一节，nil 为接着前面的
    public var section: String?
    /// 靠右浮动的配图，先找文档自带的图，再找 figures.json。
    public var figure: String?
    /// 播放时这一段自己的出现方式，nil 为按默认动画。关着的是不要动画
    public var play: PlayRule?

    public init(kind: ParagraphKind, content: [Inline], style: ParagraphStyle) {
        self.kind = kind
        self.content = content
        self.style = style
    }

    public var feature: StyleFeature {
        StyleFeature(kind: kind, level: level, item: item, category: question?.category)
    }

    public var plainText: String { content.map(\.plainText).joined() }
}
