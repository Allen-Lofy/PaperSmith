import CoreBase

/// 脚注、尾注。正文里是一个小编号，注文每一行是一段
public struct Note: Codable, Hashable, Sendable {
    /// 尾注，注文在文末；否则在当页页底
    public var isEnd = false
    public var rows: [[Inline]] = [[]]
    /// 编号，排版时才填，不存
    public var number = 0
    public init(isEnd: Bool = false, rows: [[Inline]] = [[]]) { (self.isEnd, self.rows) = (isEnd, rows) }

    private enum CodingKeys: String, CodingKey { case isEnd, rows }
    public var label: String { NumberFormat.numeral(number, isEnd ? NoteLook.current.end : NoteLook.current.foot) }
}

/// 注释的样子，来自 notes.json。EE 没做完这个功能，这里按 Word 的习惯
public struct NoteLook: Decodable, Sendable {
    /// 编号的写法
    public var foot = NumberFormat.Numerals.circled, end = NumberFormat.Numerals.smallRoman
    /// 注文的字号和行距
    public var size = 9.0, lineSpacing = 1.25
    /// 正文里的编号，字号是正文的几倍，抬高几个字
    public var markSize = 0.7, markRise = 0.3
    /// 编号占几个注文字宽，折行后对齐到编号后面
    public var hang = 1.5
    /// 分隔线占栏宽的几分之几、线宽，以及线上、线下的空，磅
    public var rule = 0.33, ruleWidth = 0.5, above = 6.0, below = 4.0
    public init() {}

    nonisolated(unsafe) public static var current = NoteLook()

    /// 注文的段落样式：字体、颜色跟正文
    public func style(from body: ParagraphStyle) -> ParagraphStyle {
        var style = ParagraphStyle()
        (style.cjkFont, style.latinFont, style.mathFont, style.color) = (body.cjkFont, body.latinFont, body.mathFont, body.color)
        (style.size, style.lineSpacing, style.leftIndent, style.firstLineIndent, style.align) = (size, lineSpacing, hang, 0, .justify)
        return style
    }
}

public extension Document {
    var noteStyle: ParagraphStyle { NoteLook.current.style(from: styles.resolve(StyleFeature(kind: .body))) }

    /// 给注释编上号，整份文档连着编，脚注、尾注各编各的。shows 说哪些段落要显示，不显示的不占号
    func numberingNotes(shows: (Paragraph) -> Bool) -> Document {
        guard paragraphs.contains(where: { $0.content.hasNote }) else { return self }
        var copy = self, foot = 0, end = 0
        func numbered(_ list: [Inline]) -> [Inline] {
            list.map { inline in
                if case .note(var note) = inline {
                    if note.isEnd { end += 1; note.number = end } else { foot += 1; note.number = foot }
                    return .note(note)
                }
                guard !inline.groups.isEmpty else { return inline }
                return inline.groups.enumerated().reduce(inline) { $0.replacingGroup($1.offset, with: numbered($1.element)) }
            }
        }
        for i in copy.paragraphs.indices where copy.paragraphs[i].content.hasNote && shows(copy.paragraphs[i]) { copy.paragraphs[i].content = numbered(copy.paragraphs[i].content) }
        return copy
    }

    /// 光标在注释里时，注释在哪、光标在第几行
    func notePlace(at caret: Caret) -> (note: Note, caret: Caret, row: Int)? {
        guard paragraphs.indices.contains(caret.paragraph) else { return nil }
        for depth in caret.path.indices.reversed() {
            let step = caret.path[depth], outer = Caret(paragraph: caret.paragraph, path: Array(caret.path[..<depth]), offset: step.offset)
            if case .note(let note)? = list(at: outer).unit(at: step.offset) { return (note, outer, step.slot) }
        }
        return nil
    }

    /// 光标外面几层是段落（表格的格子、注释），打字时不算在公式里
    func paragraphDepth(at caret: Caret) -> Int {
        max(tablePlace(at: caret).map { $0.path.count + 1 } ?? 0, notePlace(at: caret).map { $0.caret.path.count + 1 } ?? 0)
    }
}

public extension [Inline] {
    var hasNote: Bool { contains { if case .note = $0 { true } else { $0.groups.contains(where: \.hasNote) } } }
}
