import CoreBase
/// 样式面板的修改范围。
public enum StyleScope: String, CaseIterable, Sendable {
    case selection, question, similar, role
    public var title: String {
        switch self {
        case .selection: "当前段"
        case .question: "本题"
        case .similar: "同类"
        case .role: "整卷"
        }
    }
}

/// 可以另存、套用的整卷外观：页面设置加样式表，不含内容。
public struct StyleTemplate: Codable, Hashable, Sendable {
    public var name: String
    public var page: PageSetup
    public var styles: ParagraphStyleTable
    public init(name: String, page: PageSetup, styles: ParagraphStyleTable) {
        self.name = name
        self.page = page
        self.styles = styles
    }
}

extension Document {
    /// 范围内的段落。本题包含题内各段；同类指同特征的段落；整卷指同一种段落，不分试题类别和级别。
    public func targets(of scope: StyleScope, from range: ClosedRange<Int>) -> [Int] {
        switch scope {
        case .selection:
            return Array(range)
        case .question:
            let ids = Set(range.compactMap { paragraphs[$0].question?.id })
            return paragraphs.indices.filter { i in range.contains(i) || paragraphs[i].question.map { ids.contains($0.id) } == true }
        case .similar:
            let features = Set(range.map { paragraphs[$0].feature })
            return paragraphs.indices.filter { i in features.contains { $0.isSimilar(to: paragraphs[i].feature) } }
        case .role:
            let kinds = Set(range.map { paragraphs[$0].kind })
            return paragraphs.indices.filter { kinds.contains(paragraphs[$0].kind) }
        }
    }

    /// 只改 change 动到的那一项，其余外观不变。同类和整卷还会更新样式表，之后新建的段落也一致。
    public mutating func changeStyle(in scope: StyleScope, from range: ClosedRange<Int>, _ change: (inout ParagraphStyle) -> Void) {
        let affected = targets(of: scope, from: range)
        if scope == .similar || scope == .role {
            for feature in Set(range.map { paragraphs[$0].feature }) where styles.definition(for: feature) == nil {
                styles.register(styles.resolve(feature), for: feature)
            }
            let features = range.map { paragraphs[$0].feature }
            for i in styles.definitions.indices {
                let own = styles.definitions[i].feature
                if features.contains(where: { scope == .role ? $0.kind == own.kind : $0.isSimilar(to: own) }) { change(&styles.definitions[i].style) }
            }
        }
        for i in affected { change(&paragraphs[i].style) }
    }

    /// 范围涉及的试题。当前段和本题都是所在的题，同类是同一类试题，整卷是全部试题。
    public func questions(of scope: StyleScope, from range: ClosedRange<Int>) -> Set<UUID> {
        let own = range.compactMap { paragraphs[$0].question }
        let categories = Set(own.map(\.category))
        return Set(paragraphs.compactMap(\.question).filter { q in
            switch scope {
            case .selection, .question: own.contains { $0.id == q.id }
            case .similar: categories.contains(q.category)
            case .role: true
            }
        }.map(\.id))
    }

    /// 题后分页、答题空间等整题设置。
    public mutating func changeQuestions(in scope: StyleScope, from range: ClosedRange<Int>, _ change: (inout QuestionRef) -> Void) {
        let ids = questions(of: scope, from: range)
        for i in paragraphs.indices {
            guard var ref = paragraphs[i].question, ids.contains(ref.id) else { continue }
            change(&ref)
            paragraphs[i].question = ref
        }
    }

    public func template(named name: String) -> StyleTemplate { StyleTemplate(name: name, page: page, styles: styles) }

    /// 换整卷外观，不动内容。单独调过对齐方式的段落保留自己的对齐。
    public mutating func apply(_ template: StyleTemplate) {
        let old = styles
        page = template.page
        styles = template.styles
        for i in paragraphs.indices {
            if paragraphs[i].kind.isTitleLike, let definition = styles.definition(for: paragraphs[i].feature) { paragraphs[i].item = definition.feature.item }
            let feature = paragraphs[i].feature, align = paragraphs[i].style.align
            paragraphs[i].style = styles.resolve(feature)
            if align != old.resolve(feature).align { paragraphs[i].style.align = align }
        }
    }
}

extension Document {
    /// 标题和题目显示不显示编号。同类和整卷连样式表一起改，之后新建的也一致。
    public mutating func changeItem(in scope: StyleScope, from range: ClosedRange<Int>, to item: ItemKind) {
        let affected = targets(of: scope, from: range).filter { paragraphs[$0].kind.isTitleLike }
        let features = range.map { paragraphs[$0].feature }
        if scope == .similar || scope == .role {
            for i in styles.definitions.indices where styles.definitions[i].feature.kind.isTitleLike {
                let own = styles.definitions[i].feature
                if features.contains(where: { scope == .role ? $0.kind == own.kind : $0.isSimilar(to: own) }) { styles.definitions[i].feature.item = item }
            }
        }
        for i in affected { paragraphs[i].item = item }
    }
}
