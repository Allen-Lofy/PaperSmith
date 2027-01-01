import CoreBase

/// 一道题里要填的几处：空着的选项、只有标签还没写的答案和解析。录题、套模板、补写解析都用。
/// 光标的这些规则是自定的，不是 EE 的。
public extension Document {
    /// 开头的“【答案】”“（1）”占几个单位，没有是 0。只认答案、解析段和题里的小问
    func labelLength(of index: Int) -> Int {
        let p = paragraphs[index]
        if p.kind == .stem, p.question != nil, let text = p.content.first?.run?.text, text.first == "（", let end = text.firstIndex(of: "）") {
            let number = text[text.index(after: text.startIndex)..<end]
            return !number.isEmpty && number.allSatisfy(\.isNumber) ? number.count + 2 : 0
        }
        guard [.answer, .analysis].contains(p.kind), let run = p.content.first?.run, run.text.first == "【", let end = run.text.firstIndex(of: "】") else { return 0 }
        return run.text.distance(from: run.text.startIndex, to: end) + 1
    }
    /// 只有标签，还没写内容
    func isUnanswered(_ index: Int) -> Bool {
        let label = labelLength(of: index)
        return label > 0 && Paragraph(kind: .body, content: paragraphs[index].content.slice(label..<paragraphs[index].content.length), style: paragraphs[index].style).isBlankText
    }
    /// 落在还没写的“【答案】”几个字中间时，挪到标签后面，免得把答案打进括号里
    func settled(_ caret: Caret) -> Caret {
        guard caret.path.isEmpty, paragraphs.indices.contains(caret.paragraph), isUnanswered(caret.paragraph) else { return caret }
        let end = labelLength(of: caret.paragraph)
        return caret.offset < end ? Caret(paragraph: caret.paragraph, offset: end) : caret
    }

    /// 一段里还空着、等着填的一处。name 也是 questions.json 里提示字的名字
    struct Blank: Equatable, Sendable {
        public enum Name: String, Sendable { case stem, stemChoice, stemFill, part, option, answer, answers, analysis }
        public var name: Name, offset: Int
    }
    func blanks(in index: Int) -> [Blank] {
        let p = paragraphs[index]
        guard p.question != nil else { return [] }
        if isUnanswered(index) { return [Blank(name: p.kind == .stem ? .part : p.kind == .analysis ? .analysis : gapCount(of: index) > 1 ? .answers : .answer, offset: labelLength(of: index))] }
        if p.kind == .questionTitle {
            // 除了答题括号、横线和句号，什么都还没写
            let content = p.content.slice(scoreLeadLength(at: index)..<p.content.length)
            let words = content.compactMap(\.run?.text).joined().filter { !$0.isWhitespace }, boxes = content.filter { $0.run == nil }
            let isFill = boxes.allSatisfy { if case .blank = $0 { true } else if case .fill = $0 { true } else { false } }
            guard ["", "。", Self.manyMark, Self.manyMark + "。"].contains(words) || isFill && words.allSatisfy({ "，、；。".contains($0) }), boxes.count <= 1 || isFill else { return [] }
            switch boxes.first {
            case nil: return [Blank(name: .stem, offset: stemStart(of: index).offset)]
            case .choice: return [Blank(name: .stemChoice, offset: stemStart(of: index).offset)]
            case .blank, .fill: return [Blank(name: .stemFill, offset: stemStart(of: index).offset)]
            default: return []
            }
        }
        guard p.kind == .options else { return [] }
        var out: [Blank] = [], at = 0, open: Int?
        for inline in p.content + [.option] {
            if inline == .option {
                if let open { out.append(Blank(name: .option, offset: open)) }
                open = at + 1
            } else if inline.run.map({ !$0.text.allSatisfy(\.isWhitespace) }) ?? true { open = nil }
            at += inline.length
        }
        return out
    }
    /// 多选题题干开头的字
    static let manyMark = "（多选）"

    /// 这道题里光标后面第一处还空着的
    func nextBlank(after caret: Caret) -> Caret? {
        guard caret.path.isEmpty, let whole = questionRange(at: caret.paragraph) else { return nil }
        for i in caret.paragraph...whole.upperBound {
            if let next = blanks(in: i).first(where: { i > caret.paragraph || $0.offset > caret.offset }) { return Caret(paragraph: i, offset: next.offset) }
        }
        return nil
    }

    /// 这道题题干里有几个空
    func gapCount(of index: Int) -> Int {
        guard let whole = questionRange(at: index) else { return 0 }
        func count(_ list: [Inline]) -> Int { list.filter { if case .blank = $0 { true } else if case .fill = $0 { true } else { false } }.count }
        return whole.reduce(0) { $0 + ([.questionTitle, .stem].contains(paragraphs[$1].kind) ? count(paragraphs[$1].content) : 0) }
    }
    /// 有几个空的题，光标在答案末尾时：正在写第几个空的答案（从 1 数），这个空写了没有，写下一个前补什么。
    /// 每个空的答案用分号隔开，自己一直用逗号、顿号的就跟着用。公式里、括号里的不算。都写够了，或者不在这种地方，是空的
    func gapAnswer(at caret: Caret) -> (number: Int, isWritten: Bool, mark: String)? {
        let p = paragraphs[caret.paragraph], label = labelLength(of: caret.paragraph)
        guard caret.path.isEmpty, p.kind == .answer, caret.offset == p.content.length, label > 0 else { return nil }
        let count = gapCount(of: caret.paragraph)
        guard count > 1, let whole = questionRange(at: caret.paragraph), whole.filter({ paragraphs[$0].kind == .answer }).count == 1 else { return nil }
        func read(_ marks: String) -> (number: Int, isWritten: Bool, mark: String?) {
            var out: (number: Int, isWritten: Bool, mark: String?) = (1, false, nil), depth = 0
            for inline in p.content.slice(label..<p.content.length) {
                guard let (text, mode, _) = inline.run, mode != .math else { out.isWritten = out.isWritten || inline.run.map { !$0.text.allSatisfy(\.isWhitespace) } ?? true; continue }
                for c in text {
                    if depth == 0, marks.contains(c) { out = (out.number + 1, false, String(c)); continue }
                    if "([{（【".contains(c) { depth += 1 } else if ")]}）】".contains(c) { depth = max(0, depth - 1) }
                    if !c.isWhitespace { out.isWritten = true }
                }
            }
            return out
        }
        var now = read("；;")
        if now.mark == nil { now = read("，,、") }
        return now.number > count || now.number == count && now.isWritten ? nil : (now.number, now.isWritten, now.mark ?? "；")
    }

    /// 题目段里从哪儿开始打题干：答题括号、填空横线前面，都没有时在段末
    func stemStart(of index: Int) -> Caret {
        var at = 0
        for inline in paragraphs[index].content {
            switch inline { case .choice, .blank, .fill: return Caret(paragraph: index, offset: at); default: at += inline.length }
        }
        return end(of: index)
    }

    /// 整道题一个字都还没写
    func isEmptyQuestion(_ range: ClosedRange<Int>) -> Bool {
        range.allSatisfy { i in
            paragraphs[i].figure == nil && (isUnanswered(i) || paragraphs[i].content.allSatisfy { inline in
                switch inline { case .option, .choice(""), .blank: true; default: inline.run.map { $0.text.allSatisfy(\.isWhitespace) } ?? false }
            })
        }
    }

    /// 补上答案和解析，样式照这份文档的。已经写了的不动，只有标签的换掉；没有标签的接在题目最后。
    /// letters 是选择题的答案，题干的括号还空着时填进去。返回有没有补上
    mutating func answer(question id: UUID, with new: [Paragraph], letters: String) -> Bool {
        guard let first = paragraphs.firstIndex(where: { $0.question?.id == id }), let whole = questionRange(at: first), let ref = paragraphs[first].question else { return false }
        var isDone = false
        for kind in [ParagraphKind.answer, .analysis] {
            let given = new.filter { $0.kind == kind }, range = questionRange(at: first) ?? whole, own = range.filter { paragraphs[$0].kind == kind }
            guard !given.isEmpty, own.allSatisfy({ isUnanswered($0) || paragraphs[$0].isBlankText }) else { continue }
            let place = own.first ?? (kind == .answer ? range.first { paragraphs[$0].kind == .analysis } : nil) ?? range.upperBound + 1
            for i in own.reversed() { paragraphs.remove(at: i) }
            for (n, source) in given.enumerated() {
                var p = Paragraph(kind: kind, content: source.content, style: source.style)
                p.question = ref
                paragraphs.insert(p, at: place + n)
                restyle(place + n)
            }
            isDone = true
            guard kind == .answer, !letters.isEmpty else { continue }
            for i in range where i < place { paragraphs[i].content = paragraphs[i].content.map { $0 == .choice("") ? .choice(letters) : $0 } }
        }
        return isDone
    }
}

public extension BankKit {
    /// 去掉自动加的“【答案】”。打字打进括号里的也找得回来：标签的几个字去掉，别的留下
    static func unlabeled(_ content: [Inline], _ name: String) -> [Inline]? {
        var rest = Array("【" + name + "】"), out: [Inline] = []
        for inline in content {
            guard !rest.isEmpty, let (text, mode, format) = inline.run, mode == .normal else { out.append(inline); continue }
            var kept = ""
            for c in text { if c == rest.first { rest.removeFirst() } else if rest.count == name.count + 2, !c.isWhitespace { return nil } else { kept.append(c) } }
            if !kept.isEmpty { out.append(.run(kept, .normal, format)) }
        }
        return rest.isEmpty ? out.normalized : nil
    }
}
