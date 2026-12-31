import CoreBase
/// 结构命令。界面、菜单和快捷键都走这里，每个命令只改一次文档，便于整体撤销。
extension Document {

    // MARK: 就近学习

    /// 先向上、再向下找类似段落，最后查样式表（B04 04:39）。
    public func learnedStyle(for feature: StyleFeature, at index: Int) -> ParagraphStyle {
        let above = paragraphs[..<index].last { $0.feature.isSimilar(to: feature) }
        let below = paragraphs[min(index + 1, paragraphs.count)...].first { $0.feature.isSimilar(to: feature) }
        return (above ?? below)?.style ?? styles.resolve(feature)
    }

    mutating func restyle(_ index: Int) {
        // 先按原文档算出样式，避免学到自己
        paragraphs[index].style = learnedStyle(for: paragraphs[index].feature, at: index)
    }

    // MARK: 段落

    /// 设为题外的某种段落。题内段落改类型后脱离试题。
    public mutating func setKind(_ kind: ParagraphKind, in range: ClosedRange<Int>) {
        for i in range {
            let tail = questionRange(at: i)?.upperBound
            paragraphs[i].question = nil
            paragraphs[i].kind = kind
            paragraphs[i].item = (styles.definitions.first { $0.feature.kind == kind } ?? ParagraphStyleTable.factory.first { $0.feature.kind == kind })?.feature.item ?? .none
            restyle(i)
            // 从题目中间脱离时，后半段不再属于原题（自定规则：一并回到正文）
            if let tail, tail > i, !range.contains(i + 1) {
                for j in (i + 1)...tail {
                    paragraphs[j].question = nil
                    paragraphs[j].kind = .body
                    paragraphs[j].item = .none
                    restyle(j)
                }
            }
        }
    }

    public mutating func shiftLevel(_ delta: Int, in range: ClosedRange<Int>) {
        for i in range {
            let next = paragraphs[i].level + delta
            guard Paragraph.levelRange.contains(next) else { continue }
            paragraphs[i].level = next
            let feature = paragraphs[i].feature
            let known = paragraphs.enumerated().contains { $0.offset != i && $0.element.feature.isSimilar(to: feature) }
            if known || styles.definition(for: feature) != nil {
                restyle(i)
            } else {
                // 没有可学习的样式时，每级多缩进 2 字符（自定规则）
                paragraphs[i].style.leftIndent = max(0, paragraphs[i].style.leftIndent + Double(delta) * 2)
            }
        }
    }

    public mutating func setItem(_ item: ItemKind, in range: ClosedRange<Int>) {
        for i in range {
            paragraphs[i].item = paragraphs[i].item == item ? .none : item
            guard paragraphs[i].item == .multiNumber else { continue }
            // 样式表里有这种段落的多级编号就照着它，没有时写成 1.2 这样
            let known = styles.definition(for: paragraphs[i].feature)?.style ?? paragraphs[..<i].last { $0.feature.isSimilar(to: paragraphs[i].feature) }?.style
            paragraphs[i].style.numberFormat = known?.numberFormat ?? .multi
            if known == nil, NumberFormat.continuesByDefault(paragraphs[i].kind) { paragraphs[i].style.numberFormat.continues = false }
        }
    }

    // MARK: 试题

    public enum QuestionAction: Equatable, Sendable { case create, dissolve, split }

    /// F9 在当前位置会做什么。
    public func questionAction(at index: Int) -> QuestionAction {
        guard let range = questionRange(at: index) else { return .create }
        return range.lowerBound == index ? .dissolve : .split
    }

    public mutating func toggleQuestion(in range: ClosedRange<Int>) {
        switch questionAction(at: range.lowerBound) {
        case .create:
            let i = range.lowerBound
            // 类别先看上方、再看下方，都没有取一类（A04 14:06）
            let category = paragraphs[..<i].last { $0.question != nil }?.question?.category
                ?? paragraphs[(range.upperBound + 1)...].first { $0.question != nil }?.question?.category
                ?? .one
            makeQuestion(range, category: category)
        case .dissolve:
            guard let whole = questionRange(at: range.lowerBound) else { return }
            for i in whole {
                paragraphs[i].question = nil
                paragraphs[i].kind = .body
                paragraphs[i].item = .none
            }
            for i in whole { restyle(i) }
        case .split:
            guard let whole = questionRange(at: range.lowerBound),
                  let category = paragraphs[range.lowerBound].question?.category else { return }
            // 题后分页、答题空间跟着后半部分走，它们本来就在题末
            var ref = paragraphs[range.lowerBound].question ?? QuestionRef(category: category)
            ref.id = UUID()
            for i in range.lowerBound...whole.upperBound { paragraphs[i].question = ref }
            for i in whole.lowerBound..<range.lowerBound {
                paragraphs[i].question?.breaksAfter = false
                paragraphs[i].question?.answerSpace = 0
            }
            paragraphs[range.lowerBound].kind = .questionTitle
            paragraphs[range.lowerBound].item = titleItem(category)
            restyle(range.lowerBound)
        }
    }

    /// 这类题要不要题号，以样式表为准。
    func titleItem(_ category: QuestionClass) -> ItemKind {
        styles.definition(for: StyleFeature(kind: .questionTitle, category: category))?.feature.item ?? .number
    }

    private mutating func makeQuestion(_ range: ClosedRange<Int>, category: QuestionClass) {
        let ref = QuestionRef(category: category)
        for i in range {
            paragraphs[i].question = ref
            paragraphs[i].item = i == range.lowerBound ? titleItem(category) : .none
            if i == range.lowerBound {
                paragraphs[i].kind = .questionTitle
            } else if paragraphs[i].content.first == .option {
                paragraphs[i].kind = .options
            } else {
                paragraphs[i].kind = .stem
            }
        }
        for i in range { restyle(i) }
    }

    /// 题外按选区建题，题内整题改类。
    public mutating func setCategory(_ category: QuestionClass, in range: ClosedRange<Int>) {
        guard let whole = questionRange(at: range.lowerBound) else { return makeQuestion(range, category: category) }
        for i in whole { paragraphs[i].question?.category = category }
        for i in whole { restyle(i) }
    }

    /// 答案、解析：再次执行恢复为题干。题目段不能改。
    public mutating func toggleRole(_ role: ParagraphKind, in range: ClosedRange<Int>) {
        for i in range where paragraphs[i].question != nil && paragraphs[i].kind != .questionTitle {
            paragraphs[i].kind = paragraphs[i].kind == role ? .stem : role
            restyle(i)
        }
    }

    public mutating func setOptionColumns(_ columns: Int?, at index: Int, similar: Bool = false) {
        guard paragraphs[index].kind == .options else { return }
        let feature = paragraphs[index].feature
        for i in paragraphs.indices where i == index || (similar && paragraphs[i].feature.isSimilar(to: feature)) {
            paragraphs[i].optionColumns = columns
        }
    }

    // MARK: 样式表

    /// F3：先把选区内各段登记到样式表，再刷新全文类似段落。先全部登记再写回，避免互相覆盖。
    @discardableResult
    public mutating func spreadStyle(from range: ClosedRange<Int>) -> Int {
        let sources = range.map { paragraphs[$0] }
        for p in sources { styles.register(p.style, for: p.feature) }
        var changed = 0
        for i in paragraphs.indices where !range.contains(i) {
            let feature = paragraphs[i].feature
            let isTarget = sources.contains { source in
                source.feature.isSimilar(to: feature)
                    || (source.kind == .questionTitle && feature.category == source.question?.category
                        && feature.kind.isQuestionPart && styles.definition(for: feature) == nil)
            }
            if isTarget {
                if feature.kind.isTitleLike, let source = sources.last(where: { $0.feature.isSimilar(to: feature) }) {
                    paragraphs[i].item = source.item
                }
                paragraphs[i].style = paragraphs[i].style.adopting(styles.resolve(feature))
                changed += 1
            }
        }
        return changed
    }

    /// F12：按样式表刷新选区，不采集选区样式。only 为 nil 时用全部定义。
    public mutating func refreshStyle(in range: ClosedRange<Int>, only: Set<UUID>? = nil) {
        for i in range {
            let feature = paragraphs[i].feature
            if let only {
                guard let d = styles.definition(for: feature), only.contains(d.id) else { continue }
            }
            paragraphs[i].style = paragraphs[i].style.adopting(styles.resolve(feature))
        }
    }

    public mutating func insert(_ new: [Paragraph], after index: Int) {
        paragraphs.insert(contentsOf: new, at: min(index + 1, paragraphs.count))
    }
}
