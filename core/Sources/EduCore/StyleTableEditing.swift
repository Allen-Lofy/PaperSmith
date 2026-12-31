import CoreBase
/// 样式管理器里的操作。
public extension ParagraphStyleTable {
    /// 前面已经有同特征的一条，这一条用不到（EE 允许克隆出重复的，再去改特征，A05 08:32）
    func isShadowed(_ id: UUID) -> Bool {
        guard let i = definitions.firstIndex(where: { $0.id == id }) else { return false }
        return definitions[..<i].contains { $0.feature.isSimilar(to: definitions[i].feature) }
    }

    /// 复制一条，放在原来那条后面。
    @discardableResult
    mutating func clone(_ id: UUID) -> UUID? {
        guard let i = definitions.firstIndex(where: { $0.id == id }) else { return nil }
        var new = definitions[i]
        new.id = UUID()
        definitions.insert(new, at: i + 1)
        return new.id
    }

    mutating func remove(_ ids: Set<UUID>) { definitions.removeAll { ids.contains($0.id) } }

    /// 换成另一张表。编号重新生成，界面上的勾选不会串到新表里
    mutating func reset(to other: ParagraphStyleTable) {
        definitions = other.definitions.map { StyleDefinition(feature: $0.feature, style: $0.style) }
    }
}

public extension Document {
    /// 全文里和选区各段同类的段落，按选区里出现的几种特征一起找（A05 12:08）。
    func similar(to range: ClosedRange<Int>) -> [Int] {
        let features = Set(range.map { paragraphs[$0].feature })
        return paragraphs.indices.filter { i in features.contains { $0.isSimilar(to: paragraphs[i].feature) } }
    }

    enum StyleApplication: Equatable, Sendable { case applied(Int), mixesQuestions, missing(ParagraphKind) }

    /// 把一条样式用到这些段落，普通段落的类型、级别和编号也跟着变。试题和非试题的样式不能互套（A05 11:14）；
    /// 题内只用到同角色的段落，角色和类别不变（自定）。
    mutating func apply(_ definition: StyleDefinition, to list: [Int]) -> StyleApplication {
        let feature = definition.feature, isQuestion = feature.category != nil || feature.kind.isQuestionPart
        guard list.allSatisfy({ (paragraphs[$0].question != nil) == isQuestion }) else { return .mixesQuestions }
        let targets = isQuestion ? list.filter { paragraphs[$0].kind == feature.kind } : list
        guard !targets.isEmpty else { return .missing(feature.kind) }
        for i in targets {
            if !isQuestion {
                if paragraphs[i].kind != feature.kind { setKind(feature.kind, in: i...i) }
                (paragraphs[i].level, paragraphs[i].item) = (feature.level, feature.item)
            }
            paragraphs[i].style = isQuestion ? paragraphs[i].style.adopting(definition.style) : definition.style
        }
        return .applied(targets.count)
    }
}
