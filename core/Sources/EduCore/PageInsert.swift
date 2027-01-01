import CoreBase
/// 插入整页（EE 的“插入文档页”）。EE 里一页就是一节，所以插入一页就是插入一节：从新的一页开始，边距和背景接着旁边那一节的。
/// EE 的表格页、图纸页各是一种页面记录，里面只能放一张表或一张画布；这里都做成普通的一节，
/// 里面放一张占满版心的表或画布，这样还能接着写字、加行（自定规则），EE 照样打得开
public enum PagePlace: String, CaseIterable, Sendable {
    case before, after, caret
    public var title: String { switch self { case .before: "这一节之前"; case .after: "这一节之后"; case .caret: "光标处" } }
}

extension Document {
    /// 插进去，返回从第几段开始。光标在题目里时放到整道题前面，不把题拆开
    public mutating func insertPage(_ new: [Paragraph], _ place: PagePlace, at caret: Caret, startsOn: PageSection.Parity? = nil, isSingle: Bool = false) -> Int {
        guard !new.isEmpty, paragraphs.indices.contains(caret.paragraph) else { return caret.paragraph }
        let old = section(at: caret.paragraph), start = sectionStart(at: caret.paragraph)
        var at: Int
        switch place {
        case .before: at = start
        case .after: at = sectionStarts.first { $0 > start } ?? paragraphs.count
        case .caret:
            at = questionRange(at: caret.paragraph)?.lowerBound ?? caret.paragraph
            if at == caret.paragraph, caret.path.isEmpty, caret.offset > 0, paragraphs[at].question == nil {
                let content = paragraphs[at].content
                if caret.offset < content.length {
                    var rest = paragraphs[at]
                    paragraphs[at].content = content.slice(0..<caret.offset)
                    (rest.id, rest.content, rest.section) = (UUID(), content.slice(caret.offset..<content.length), nil)
                    paragraphs.insert(rest, at: at + 1)
                }
                at += 1
            }
        }
        var section = continued(from: old)
        section.startsOn = startsOn
        if isSingle { section.columns = 1 }
        // 后面的内容从新的一页接着，边距、栏数还是原来的
        if paragraphs.indices.contains(at), at > 0 || paragraphs[at].section == nil {
            if paragraphs[at].section == nil { paragraphs[at].section = addSection(at == 0 ? PageSection() : continued(from: old)) }
            paragraphs[at].startsPage = true
        } else if paragraphs.indices.contains(at) { paragraphs[at].startsPage = true }
        var new = new
        new[0].section = addSection(section)
        new[0].startsPage = at > 0
        paragraphs.insert(contentsOf: new, at: at)
        return at
    }
}
