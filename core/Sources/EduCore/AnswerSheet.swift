import CoreBase
// MARK: 批量加答题框

extension Document {
    /// 一次能加的三种答题框
    public struct AnswerBoxes: Hashable, Sendable {
        /// 有选项的题加选择框（选项在图里、只有手打空括号的题也换），手打的横线换成填空框，没有选项、横线的题加判断框
        public var choices = true, blanks = true, judges = false
        public init() {}
    }

    /// 给没有答题框的题加上，已经有的不重复加。末尾有手打的空括号就换掉它，否则加在题目最后。
    /// ids 为 nil 时处理全部试题，返回改了几题。
    @discardableResult
    public mutating func addAnswerBoxes(_ boxes: AnswerBoxes, to ids: Set<UUID>? = nil, rules: RecognizeRules) -> Int {
        var count = 0
        for range in questionRanges where ids?.contains(paragraphs[range.lowerBound].question!.id) ?? true {
            let old = Array(paragraphs[range]), stems = range.filter { [.questionTitle, .stem].contains(paragraphs[$0].kind) }
            func has(_ test: (Inline) -> Bool) -> Bool { stems.contains { paragraphs[$0].content.contains(where: test) } }
            let hasOptions = range.contains { paragraphs[$0].kind == .options }
            let hasChoice = has { if case .choice = $0 { true } else { false } }
            var hasBlank = has { switch $0 { case .blank, .fill: true; default: false } }
            if boxes.blanks {
                for i in stems {
                    let new = QuestionScan.filling(paragraphs[i].content, rules: rules)
                    if new != paragraphs[i].content { paragraphs[i].content = new; hasBlank = true }
                }
            }
            if !hasChoice, hasOptions ? boxes.choices : boxes.judges && !hasBlank && stems.count == 1 && !range.contains(where: { [.answer, .space].contains(paragraphs[$0].kind) }) {
                addChoice(stems, rules)
            } else if !hasChoice, boxes.choices, let i = stems.last(where: { QuestionScan.boxing(paragraphs[$0].content, rules: rules) != nil }) {
                paragraphs[i].content = QuestionScan.boxing(paragraphs[i].content, rules: rules)!
            }
            if Array(paragraphs[range]) != old { count += 1 }
        }
        return count
    }

    private mutating func addChoice(_ stems: [Int], _ rules: RecognizeRules) {
        for i in stems.reversed() {
            if let new = QuestionScan.boxing(paragraphs[i].content, rules: rules) { paragraphs[i].content = new; return }
        }
        // 选项前面的最后一段题干；句号放到括号后面
        guard let last = stems.last else { return }
        var content = paragraphs[last].content, tail: [Inline] = []
        if let run = content.last?.run, run.mode != .math, let c = run.text.last, "。．.".contains(c) {
            content[content.count - 1] = .run(String(run.text.dropLast()), run.mode, run.format)
            tail = [.run(String(c), run.mode, run.format)]
        }
        paragraphs[last].content = (content + [.choice("")] + tail).normalized
    }

    /// 每道题占的段落
    public var questionRanges: [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        for i in paragraphs.indices where paragraphs[i].question != nil {
            if let last = out.last, last.upperBound == i - 1, paragraphs[i - 1].question?.id == paragraphs[i].question?.id { out[out.count - 1] = last.lowerBound...i } else { out.append(i...i) }
        }
        return out
    }
}

// MARK: 答案集中到一处

extension Document {
    /// 把各题的答案、解析集中插到一处（EE「插入 › 引用 › 答案」）。插入的是普通段落，不受“隐藏答案”影响。
    public struct AnswerSheet: Hashable, Sendable {
        public enum Content: String, CaseIterable, Sendable {
            case answers, analysis, both
            public var title: String { ["答案", "解析", "答案和解析"][Self.allCases.firstIndex(of: self)!] }
        }
        public enum Start: String, CaseIterable, Sendable {
            case line, page, column
            public var title: String { ["接着正文", "新的一页", "新的一栏"][Self.allCases.firstIndex(of: self)!] }
        }
        public var content = Content.both, start = Start.page
        /// 标题，空为不要
        public var heading = "参考答案"
        /// 栏数，和正文不同时另起一节
        public var columns = 1
        public init() {}
    }

    /// 正文段落：每题一段，标签写死题号，悬在左边，文字从一字半处开始。和 EE 插入的样子相同（自造文件对照过）。
    public func answerParagraphs(_ content: AnswerSheet.Content) -> [Paragraph] {
        let numbers = numbering(), base = styles.resolve(StyleFeature(kind: .body))
        return questionRanges.flatMap { range -> [Paragraph] in
            let part = paragraphs[range]
            var found: [[Inline]] = []
            if content != .analysis {
                // 同一题的几个空用逗号连成一段
                let boxes = part.filter { $0.kind != .answer && $0.kind != .analysis }.flatMap { Self.boxed($0.content) }
                if !boxes.isEmpty { found.append(Array(boxes.joined(separator: [.text("，", .normal)]))) }
                found += part.filter { $0.kind == .answer && !$0.isBlankText }.map(\.content)
            }
            if content != .answers { found += part.filter { $0.kind == .analysis && !$0.isBlankText }.map(\.content) }
            return found.enumerated().map { n, content in
                var p = Paragraph(kind: .body, content: content.normalized, style: base)
                (p.style.leftIndent, p.style.firstLineIndent, p.style.hangsNumber) = (Self.sheetIndent, 0, false)
                p.style.numberFormat = NumberFormat(suffix: "")
                let number = numbers[part.first!.id] ?? ""
                if n == 0, !number.isEmpty { (p.item, p.style.numberFormat.prefix, p.style.firstLineIndent) = (.label, number, -Self.sheetIndent) }
                return p
            }
        }
    }

    private static let sheetIndent = 1.5

    /// 填空、括号里的答案；没填的跳过
    private static func boxed(_ content: [Inline]) -> [[Inline]] {
        content.flatMap { inline -> [[Inline]] in
            switch inline {
            case .fill(_, let answer): answer.isPlaceholder || answer.isEmpty ? [] : [answer]
            case .choice(let answer): answer.isEmpty ? [] : [[.text(answer, .normal)]]
            case .table(let t): t.cells.flatMap(\.paragraphs).flatMap { boxed($0.content) }
            default: inline.groups.flatMap(boxed)
            }
        }
    }

    /// 已经插入过的那一处：连着的正文段落，都是汇总的缩进，第一段带题号标签。EE 插入的也认得。
    public var answerSheetRange: ClosedRange<Int>? {
        func isPart(_ p: Paragraph) -> Bool { p.question == nil && p.kind == .body && p.style.leftIndent == Self.sheetIndent && (p.item == .label ? p.style.firstLineIndent == -Self.sheetIndent : p.item == .none && p.style.firstLineIndent == 0) }
        func isHead(_ p: Paragraph) -> Bool { isPart(p) && p.item == .label && p.style.numberFormat.text(0).contains(where: \.isNumber) }
        guard let first = paragraphs.indices.last(where: { isHead(paragraphs[$0]) && ($0 == 0 || !isPart(paragraphs[$0 - 1])) }) else { return nil }
        var end = first
        while end + 1 < paragraphs.count, isPart(paragraphs[end + 1]) { end += 1 }
        return first...end
    }

    /// 插入或更新。已经有的在原处换掉内容，否则加在 index 前面（nil 为文档末尾）。没有答案时返回 nil，什么都不改。
    public mutating func insertAnswerSheet(_ sheet: AnswerSheet, at index: Int? = nil) -> ClosedRange<Int>? {
        var new = answerParagraphs(sheet.content)
        guard !new.isEmpty else { return nil }
        if let old = answerSheetRange {
            // 位置、分节和字体照旧
            let head = paragraphs[old.lowerBound]
            for i in new.indices { (new[i].style.size, new[i].style.color, new[i].style.cjkFont, new[i].style.latinFont, new[i].style.lineSpacing) = (head.style.size, head.style.color, head.style.cjkFont, head.style.latinFont, head.style.lineSpacing) }
            (new[0].startsPage, new[0].startsColumn, new[0].section) = (head.startsPage, head.startsColumn, head.section)
            paragraphs.replaceSubrange(old, with: new)
            return old.lowerBound...(old.lowerBound + new.count - 1)
        }
        let title = sheet.heading.trimmed()
        if !title.isEmpty {
            var p = Paragraph(kind: .heading1, content: [.text(title, .normal)], style: styles.resolve(StyleFeature(kind: .heading1)))
            p.keepsNext = true
            p.style.align = .center
            new.insert(p, at: 0)
        }
        var at = min(index ?? paragraphs.count, paragraphs.count)
        // 不拆开一道题
        if at > 0, at < paragraphs.count, let range = questionRange(at: at), range.lowerBound < at { at = range.upperBound + 1 }
        // 末尾留着的空段不要
        if at == paragraphs.count, let last = paragraphs.last, last.question == nil, last.kind == .body, last.content.isEmpty, last.figure == nil, last.section == nil, paragraphs.count > 1 { paragraphs.removeLast(); at -= 1 }
        let old = section(at: max(at - 1, 0)), current = old?.columns ?? page.columns
        if sheet.columns != current {
            var section = continued(from: old)
            section.columns = sheet.columns
            new[0].section = addSection(section)
            // 后面还有正文时换回原来的
            if at < paragraphs.count, paragraphs[at].section == nil { paragraphs[at].section = addSection(continued(from: old)) }
        } else if sheet.start == .page { new[0].startsPage = true } else if sheet.start == .column { new[0].startsColumn = true }
        paragraphs.insert(contentsOf: new, at: at)
        return at...(at + new.count - 1)
    }
}

extension Paragraph {
    var isBlankText: Bool { content.allSatisfy { $0.run.map { $0.text.allSatisfy(\.isWhitespace) } ?? false } }
}
