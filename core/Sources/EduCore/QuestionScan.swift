import CoreBase
/// 识别试题用的写法，来自 recognize.json。都是正则表达式，去掉段首空白以后再匹配。
public struct RecognizeRules: Codable, Sendable {
    public struct Category: Codable, Sendable { public var pattern: String, category: QuestionClass }
    public struct AnswerRow: Sendable { var number: String, answer: String }
    /// 大题标题，另外还要含有 sectionNeeds 里的字
    public var section: String, sectionNeeds: String
    /// 题号，第一组是数字；带“例”“变式”等字样的题不看连不连续
    public var question: String, labeledQuestion: String, subquestion: String
    /// 选项字母，第一组是字母
    public var option: String
    /// 整段只有选项字母，写在一排图的下面。没写这一条就不认
    public var optionLabels: String?
    public var answer: String, reply: String, analysis: String
    /// 单独成段、把前后题目分开的小标题
    public var boundary: String
    /// 卷末答案：标题、单独一行的“2.6”、一行里接连几题的题号（“4．6　5．4；2”）、“1.A 2.B”、“1-5 ABCDA”、表格里“题号”“答案”两行的第一格
    public var answerArea: String, answerNumber: String, answerMark: String, answerPair: String, answerRun: String, answerRow: [String]
    public var choice: String, blank: String
    /// 答案段里只有选项字母
    public var answerText: String
    public var categories: [Category]
    /// 开头居中的短段落当作大标题
    public var titleLimit: Int
}

/// 从普通段落里找出试题（自定功能，原版的“批量标记试题”只确认了入口）。
///
/// 只提出建议：每一段是什么可以改，确认以后才改文档。认不准的段落保持原样。
public struct QuestionScan {
    public enum Role: String, CaseIterable, Sendable {
        case outside, section, title, stem, options, answer, analysis, empty, merged
        public var title: String {
            switch self {
            case .outside: "题外"
            case .section: "大题标题"
            case .title: "新的一题"
            case .stem: "题干"
            case .options: "选项"
            case .answer: "答案"
            case .analysis: "解析"
            case .empty: "空行"
            case .merged: "已并入各题"
            }
        }
        /// 可以手动选的
        public static let choices: [Role] = [.title, .stem, .options, .answer, .analysis, .section, .outside]
        public var isQuestionPart: Bool { [.title, .stem, .options, .answer, .analysis].contains(self) }
    }

    public struct Line: Identifiable, Sendable {
        public let id: Int
        /// 原来是第几段；从卷末答案拆出来的没有
        public let source: Int?
        public fileprivate(set) var content: [Inline]
        public var role: Role
        /// 原来的题号
        public fileprivate(set) var number: Int?
        /// 只在题目第一段上有用；nil 时按所在大题和内容判断
        public var category: QuestionClass?
    }

    public struct Question: Identifiable, Sendable {
        public var id: Int
        /// 在 lines 里的位置，含中间的空行
        public var lines: Range<Int>
        public var number: Int?, category: QuestionClass
        public var optionCount: Int, hasAnswer: Bool, hasAnalysis: Bool
        public var concerns: [String]
    }

    public private(set) var lines: [Line] = []
    /// 卷末的参考答案有没有并回各题；nil 表示没有卷末答案
    public private(set) var mergedAnswers: Bool?
    public var removesEmpty = true
    private let paragraphs: [Paragraph], rules: Rules, styles: ParagraphStyleTable

    // MARK: 规则

    private final class Pattern: @unchecked Sendable {
        private let regex: TextPattern?
        /// 写错的规则当作没有
        init(_ text: String) { regex = try? TextPattern(text) }

        /// 匹配的位置按字符数，第二项是第一组
        func all(_ text: Plain) -> [(range: Range<Int>, groups: [String])] {
            guard let regex else { return [] }
            return regex.matches(in: text.string).compactMap { match in
                guard let range = text.string.characters(match.range) else { return nil }
                let lower = text.string.distance(from: text.string.startIndex, to: range.lowerBound), count = text.string.distance(from: range.lowerBound, to: range.upperBound)
                return (lower..<(lower + count), match.groups.dropFirst().map { $0.map(text.string.part) ?? "" })
            }
        }
        func first(_ text: Plain) -> (range: Range<Int>, groups: [String])? { all(text).first }
        func matches(_ text: Plain) -> Bool { regex?.isFound(in: text.string) == true }
    }

    /// 每个编辑单位正好一个字符，公式、图片等换成占位符
    private struct Plain {
        var string: String
        /// 去掉的段首空白
        var lead: Int
        init(_ content: [Inline]) {
            var chars: [Character] = []
            for inline in content {
                if let run = inline.run { chars += run.text } else {
                    switch inline {
                    case .tab: chars.append("\t")
                    case .softBreak: chars.append("\n")
                    case .blank: chars.append("＿")
                    default: chars.append("\u{FFFC}")
                    }
                }
            }
            lead = chars.prefix { $0.isWhitespace }.count
            string = String(chars[lead...])
        }
        var isEmpty: Bool { string.isEmpty }
    }

    private struct Rules {
        let section, needs, question, labeled, sub, option, answer, reply, analysis, boundary, area, bare, mark, pair, run, choice, blank, letters: Pattern
        let labels: Pattern?
        let rows: [Pattern], categories: [(Pattern, QuestionClass)], titleLimit: Int
        init(_ r: RecognizeRules) {
            (section, needs, question, labeled, sub, option) = (Pattern(r.section), Pattern(r.sectionNeeds), Pattern(r.question), Pattern(r.labeledQuestion), Pattern(r.subquestion), Pattern(r.option))
            (answer, reply, analysis, boundary, area, bare) = (Pattern(r.answer), Pattern(r.reply), Pattern(r.analysis), Pattern(r.boundary), Pattern(r.answerArea), Pattern(r.answerNumber))
            (mark, pair, run, choice, blank, letters) = (Pattern(r.answerMark), Pattern(r.answerPair), Pattern(r.answerRun), Pattern(r.choice), Pattern(r.blank), Pattern(r.answerText))
            labels = r.optionLabels.map(Pattern.init)
            rows = r.answerRow.map(Pattern.init)
            categories = r.categories.map { (Pattern($0.pattern), $0.category) }
            titleLimit = r.titleLimit
        }
        func isAnswer(_ t: Plain) -> Bool { answer.matches(t) }
        func isAnalysis(_ t: Plain) -> Bool { analysis.matches(t) }
        func isSection(_ t: Plain) -> Bool { section.matches(t) && needs.matches(t) }
        func isLabel(_ t: Plain) -> Bool { isAnswer(t) || isAnalysis(t) }
        func number(_ t: Plain) -> Int? { question.first(t).flatMap { Int($0.groups[0]) } }

        /// 从 letter 开始依次出现的选项字母。段首的字母前面不能有别的字
        func markers(_ t: Plain, from letter: Character = "A", atStart: Bool = true) -> [(letter: Character, range: Range<Int>)] {
            var out: [(Character, Range<Int>)] = [], next = letter
            let chars = Array(t.string)
            for match in option.all(t) where match.groups[0] == String(next) {
                let at = match.range.lowerBound, before = at > 0 ? chars[at - 1] : nil
                if out.isEmpty {
                    guard atStart ? at == 0 : before.map({ $0.isWhitespace || "）)＿\u{FFFC}。．.".contains($0) }) ?? true else { continue }
                } else if let before, before.isASCII, before.isLetter { continue }
                out.append((next, match.range))
                next = Character(UnicodeScalar(next.asciiValue! + 1))
            }
            return out
        }
    }

    // MARK: 识别

    /// range 为 nil 时看整份文档。mergesAnswers 为 false 时不动卷末答案。
    public init(_ document: Document, range: ClosedRange<Int>? = nil, rules: RecognizeRules, mergesAnswers: Bool = true) {
        paragraphs = document.paragraphs
        styles = document.styles
        self.rules = Rules(rules)
        guard !paragraphs.isEmpty else { return }
        lines = Array(range ?? 0...(paragraphs.count - 1)).map { Line(id: $0, source: $0, content: paragraphs[$0].content, role: .outside) }
        let original = lines, paired = pairPictures()
        scan(mergesAnswers, isPart: range != nil)
        // 没当成选项的放回原样，图不能丢
        if lines.contains(where: { paired.contains($0.id) && $0.role != .options }) {
            (lines, mergedAnswers) = (original, nil)
            scan(mergesAnswers, isPart: range != nil)
        }
    }

    /// 选项是图、字母写在图下面：一排图接一排同样多的字母时，把图分给各个字母，写成“A．图　B．图”。可以分几排，字母要从 A 起连着。
    /// 返回改过的段落
    private mutating func pairPictures() -> Set<Int> {
        guard let labels = rules.labels else { return [] }
        /// 除了空白只有图
        func pictures(_ content: [Inline]) -> [Inline]? {
            var out: [Inline] = []
            for inline in content {
                if case .figure = inline { out.append(inline) } else if inline != .tab, inline != .softBreak, inline.run?.text.allSatisfy(\.isWhitespace) != true { return nil }
            }
            return out.isEmpty ? nil : out
        }
        var done: Set<Int> = [], group: [(pictures: Int, labels: Int, content: [Inline])] = [], next = 65, i = 0
        func commit(_ lines: inout [Line]) {
            if next > 66 { for pair in group { (lines[pair.pictures].content, lines[pair.labels].content) = ([], pair.content); done.insert(lines[pair.labels].id) } }
            (group, next) = ([], 65)
        }
        while i < lines.count {
            if Plain(lines[i].content).isEmpty { i += 1; continue }
            let below = lines.indices[(i + 1)...].first { !Plain(lines[$0].content).isEmpty }
            guard let found = pictures(lines[i].content), let below, labels.matches(Plain(lines[below].content)) else { commit(&lines); i += 1; continue }
            let letters = Plain(lines[below].content).string.filter { ("A"..."H").contains($0) }.map { Int($0.asciiValue!) }
            if letters.first == 65 { commit(&lines) }
            guard letters.count == found.count, letters == Array(next..<(next + letters.count)) else { commit(&lines); i += 1; continue }
            group.append((i, below, zip(letters, found).flatMap { [.text(String(UnicodeScalar(UInt8($0))) + "．", .normal), $1, .tab] }))
            next += letters.count
            i = below + 1
        }
        commit(&lines)
        return done
    }

    private mutating func scan(_ mergesAnswers: Bool, isPart: Bool) {
        enum State { case outside, stem, answer, analysis }
        let base = lines[0].id
        let texts = lines.map { Plain($0.content) }
        let owners = lines.map { paragraphs[$0.source!] }
        let isEmpty = zip(texts, owners).map { $0.isEmpty && $1.figure == nil }
        let sections = lines.indices.filter { !isEmpty[$0] && rules.isSection(texts[$0]) }
        func isHeading(_ i: Int) -> Bool { (owners[i].kind.isTitleLike && owners[i].kind != .questionTitle) || owners[i].kind == .special }
        /// 下一处题号、大题或小标题
        func nextStart(_ i: Int) -> Int {
            lines.indices[(i + 1)...].first { !isEmpty[$0] && (rules.number(texts[$0]) != nil || rules.labeled.matches(texts[$0]) || rules.isSection(texts[$0]) || rules.boundary.matches(texts[$0]) || isHeading($0)) } ?? lines.count
        }
        /// 后面有选项、答案、填空或答题括号，才像是一道题
        func looksLikeQuestion(_ i: Int, strictly: Bool = false) -> Bool {
            (i..<nextStart(i)).contains { j in
                rules.choice.matches(texts[j]) || rules.blank.matches(texts[j]) || texts[j].string.contains("＿") || j > i && rules.isLabel(texts[j])
                    || !strictly && (j > i && rules.markers(texts[j]).count > 0 || rules.markers(texts[j], atStart: false).count > 2)
            }
        }
        func optionsEnd(_ i: Int) -> Int? { self.optionsEnd(i, texts, isEmpty) }

        var state = State.outside, last: Int?, inner: Int?, isFresh = true, hadAnswer = false, i = 0
        var sectionClass: QuestionClass?, isAfterSection = false
        // 整份都没有答案、解析标记的练习，只能靠题号
        let hasLabels = lines.indices.contains { !isEmpty[$0] && rules.isLabel(texts[$0]) }
        func start(_ n: Int, _ number: Int?, _ role: inout [Line]) {
            role[n].role = .title
            role[n].number = number
            role[n].category = sectionClass
            (state, inner, isFresh, hadAnswer) = (.stem, nil, false, false)
        }
        /// 没有题号的题：把紧挨着的前几段题外内容当作题目
        func startBefore(_ n: Int, _ list: inout [Line], most: Int) -> Bool {
            var first = n, k = n - 1, count = 0
            while k >= 0, count < most {
                if isEmpty[k] { k -= 1; continue }
                guard list[k].role == (state == .outside ? .outside : .analysis) || list[k].role == .answer && state != .outside, !isHeading(k), !rules.boundary.matches(texts[k]), !rules.isLabel(texts[k]), owners[k].question == nil, k != 0 || owners[k].style.align != .center else { break }
                (first, count) = (k, count + 1)
                k -= 1
            }
            guard first < n, !rules.sub.matches(texts[first]) else { return false }
            start(first, nil, &list)
            for m in (first + 1)..<n where !isEmpty[m] { list[m].role = .stem }
            return true
        }

        while i < lines.count {
            defer { i += 1 }
            let text = texts[i]
            if isEmpty[i] { lines[i].role = .empty; continue }
            // 已经是试题的不动
            if owners[i].question != nil { (state, last, isFresh) = (.outside, nil, true); continue }
            let number = rules.number(text)
            if rules.area.matches(text), lines[..<i].contains(where: { $0.role == .title }) {
                mergedAnswers = mergesAnswers && merge(from: i, texts, isEmpty)
                // 并回以后行数变了，空行要按原来的段落查
                                for k in lines.indices where lines[k].role == .outside {
                    if let source = lines[k].source, source - base >= i, isEmpty[source - base] { lines[k].role = .empty }
                }
                break
            }
            if rules.isSection(text), state == .outside || state == .stem || rules.categories.contains(where: { $0.0.matches(text) }) {
                lines[i].role = .section
                sectionClass = rules.categories.first { $0.0.matches(text) }?.1
                (state, isFresh, inner, isAfterSection) = (.outside, true, nil, true)
                continue
            }
            if isHeading(i) && !(number != nil && looksLikeQuestion(i)) || rules.boundary.matches(text) { (state, isFresh, inner, isAfterSection) = (.outside, true, nil, false); continue }
            if rules.labeled.matches(text) { start(i, nil, &lines); continue }
            if let n = number {
                let isBeforeSections = sections.first.map { i < $0 } ?? false
                let accepts: Bool = if isFresh {
                    !isBeforeSections && (n == 1 || last.map { n == $0 + 1 } ?? isPart) && (isAfterSection || !hasLabels) || looksLikeQuestion(i)
                } else if let last, n == last + 1 {
                    // 解析里自己的“1. 2.”也会接上题号，这时要有别的依据；逐项分析的 A、B 不算
                    state != .analysis || inner == nil || looksLikeQuestion(i, strictly: true)
                } else if n == 1 {
                    state != .stem && looksLikeQuestion(i)
                } else { last.map { n > $0 } ?? true && state != .analysis && looksLikeQuestion(i) }
                if accepts { start(i, n, &lines); last = n; continue }
                if state != .outside { inner = n }
            }
            if let end = optionsEnd(i) {
                var isOptions = state == .stem
                if !isOptions {
                    // 解析里也会逐项写 A．B．。后面先遇到答案、再遇到下一题，才是没有题号的新题
                    let limit = nextStart(end), label = (end + 1..<max(limit, end + 1)).first { rules.isLabel(texts[$0]) }
                    if state == .outside || label.map({ rules.isAnswer(texts[$0]) }) == true { isOptions = startBefore(i, &lines, most: state == .outside ? 6 : 1) }
                }
                if isOptions {
                    for k in i...end { lines[k].role = isEmpty[k] ? .empty : .options }
                    i = end
                    continue
                }
            }
            if rules.isAnswer(text) || state == .stem && rules.reply.matches(text) {
                if state == .outside || hadAnswer { _ = startBefore(i, &lines, most: state == .outside ? 6 : 1) }
                if state != .outside { lines[i].role = .answer; (state, hadAnswer) = (.answer, true); continue }
            } else if rules.isAnalysis(text) {
                if state == .outside { _ = startBefore(i, &lines, most: 6) }
                if state != .outside { lines[i].role = .analysis; state = .analysis; continue }
            }
            switch state {
            case .outside: break
            case .stem: lines[i].role = .stem
            case .answer: lines[i].role = .answer
            case .analysis: lines[i].role = .analysis
            }
        }
    }

    /// 从 i 开始的选项占到哪一段；不成一组时为 nil
    private func optionsEnd(_ i: Int, _ texts: [Plain], _ isEmpty: [Bool]) -> Int? {
        var found = rules.markers(texts[i]).count, last = i, j = i + 1
        guard found > 0 else { return nil }
        while j < texts.count, found < 8 {
            if isEmpty[j] { j += 1; continue }
            let more = rules.markers(texts[j], from: Character(UnicodeScalar(65 + UInt8(found)))).count
            if more > 0 { found += more; last = j } else if j - last > 2 || rules.isLabel(texts[j]) || rules.number(texts[j]) != nil || rules.isSection(texts[j]) { break }
            j += 1
        }
        return found > 1 ? last : nil
    }

    // MARK: 卷末答案

    /// 把卷末答案按题号并回各题。题号对不上时什么都不动，返回 false。
    private mutating func merge(from start: Int, _ texts: [Plain], _ isEmpty: [Bool]) -> Bool {
        var places: [Int: Int] = [:]
        for (n, line) in lines.enumerated() where line.role == .title {
            guard let number = line.number else { continue }
            guard places[number] == nil else { return false }
            places[number] = n
        }
        var found: [Int: [Line]] = [:], used: Set<Int> = [start], current: Int?, latest = 0, nextID = (lines.map(\.id).max() ?? 0) + 1
        func short(_ number: Int, _ letters: String) {
            found[number, default: []].append(Line(id: nextID, source: nil, content: [.text("【答案】" + letters.filter { !$0.isWhitespace }, .normal)], role: .answer))
            nextID += 1
            latest = number
        }
        func add(_ number: Int, _ content: [Inline], _ source: Int?) {
            let rest = Plain(content)
            defer { latest = number }
            if rest.string.allSatisfy(\.isWhitespace) { return }
            let letters = rest.string.filter { ("A"..."H").contains($0) }
            if source == nil, !letters.isEmpty, rest.string.allSatisfy({ $0.isWhitespace || ".．。;；".contains($0) || ("A"..."H").contains($0) }) { return short(number, letters) }
            found[number, default: []].append(Line(id: nextID, source: source, content: content, role: rules.isAnalysis(rest) ? .analysis : rules.isAnswer(rest) || rest.string.count <= rules.titleLimit ? .answer : .analysis))
            nextID += 1
        }
        /// 一行里从头接连着的几道题
        func marks(_ text: Plain) -> [(number: Int, range: Range<Int>)] {
            var out: [(number: Int, range: Range<Int>)] = []
            for m in rules.mark.all(text) { if let n = Int(m.groups[0]), places[n] != nil, out.last.map({ last in n == places.keys.filter { $0 > last.number }.min() }) ?? (m.range.lowerBound == 0) { out.append((n, m.range)) } }
            return out
        }
        /// “3.6”可能是小数，也可能是第 3 题答案为 6：正好接上前一题时才当题号
        func next(_ text: Plain) -> (range: Range<Int>, groups: [String])? { rules.bare.first(text).flatMap { Int($0.groups[0]) == latest + 1 && places[latest + 1] != nil ? $0 : nil } }
        for i in (start + 1)..<max(lines.count, start + 1) {
            if isEmpty[i] { continue }
            let text = texts[i]
            if case .table(let table)? = lines[i].content.first, lines[i].content.count == 1 {
                let pairs = answers(in: table)
                if !pairs.isEmpty { pairs.forEach { short($0.0, $0.1) }; used.insert(i); continue }
            }
            let runs = rules.run.all(text), pairs = rules.pair.all(text), marks = marks(text)
            if !runs.isEmpty {
                for run in runs {
                    guard let a = Int(run.groups[0]), let b = Int(run.groups[1]) else { return false }
                    let letters = run.groups[2].filter { !$0.isWhitespace }
                    // 有多选时分不清哪几个字母是一题
                    guard b >= a, letters.count == b - a + 1 else { return false }
                    for (k, letter) in letters.enumerated() { short(a + k, String(letter)) }
                }
                used.insert(i)
                current = nil
            } else if marks.count > 1, marks.count >= pairs.count {
                for (k, mark) in marks.enumerated() {
                    let end = k + 1 < marks.count ? marks[k + 1].range.lowerBound : text.string.count
                    add(mark.number, lines[i].content.slice((text.lead + mark.range.upperBound)..<(text.lead + end)), nil)
                }
                used.insert(i)
                // 全是字母时和下面一样，后面的段落不跟着它
                current = marks.count > pairs.count ? marks.last?.number : nil
            } else if pairs.count > 1 {
                for pair in pairs { if let n = Int(pair.groups[0]) { short(n, pair.groups[1]) } }
                used.insert(i)
                current = nil
            } else if let match = rules.question.first(text) ?? next(text), let n = Int(match.groups[0]), current == nil || n == current! + 1 || places[n] != nil && n > current! {
                (current, latest) = (n, n)
                used.insert(i)
                add(n, lines[i].content.slice((text.lead + match.range.upperBound)..<lines[i].content.length), i)
            } else if rules.isSection(text) {
                used.insert(i)
                current = nil
            } else if let n = current {
                var line = lines[i]
                // 没有标记的跟着上一段
                line.role = rules.isAnswer(text) ? .answer : rules.isAnalysis(text) ? .analysis : found[n]?.last?.role ?? .analysis
                found[n, default: []].append(line)
                used.insert(i)
            }
        }
        guard !found.isEmpty, found.keys.allSatisfy({ places[$0] != nil }) else { return false }
        for i in used { lines[i].role = .merged }
        // 从后往前插，前面的位置不变
        for (number, place) in places.sorted(by: { $0.value > $1.value }) {
            guard let new = found[number] else { continue }
            var end = place + 1
            while end < start, lines[end].role.isQuestionPart && lines[end].role != .title || lines[end].role == .empty { end += 1 }
            lines.insert(contentsOf: new, at: end)
        }
        // 移走的段落在原处不再出现，编号错开
        let moved = Set(found.values.joined().compactMap(\.source))
        lines.removeAll { $0.role == .merged && $0.source.map(moved.contains) == true }
        return true
    }

    private func answers(in table: Table) -> [(Int, String)] {
        guard rules.rows.count == 2 else { return [] }
        func text(_ cell: Table.Cell) -> String { cell.paragraphs.map(\.plainText).joined().trimmed() }
        var out: [(Int, String)] = [], numbers: [Int: Int] = [:]
        for row in 0..<table.heights.count {
            let cells = table.cells.filter { $0.row == row }.sorted { $0.column < $1.column }
            guard let head = cells.first.map({ Plain([.text(text($0), .normal)]) }) else { continue }
            if rules.rows[0].matches(head) { numbers = Dictionary(cells.dropFirst().compactMap { c in Int(text(c)).map { (c.column, $0) } }, uniquingKeysWith: { a, _ in a }) }
            else if rules.rows[1].matches(head) { out += cells.dropFirst().compactMap { c in numbers[c.column].flatMap { text(c).isEmpty ? nil : ($0, text(c)) } } }
        }
        return out
    }

    // MARK: 修改和检查

    public mutating func set(_ role: Role, line id: Int) {
        guard let n = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[n].role = role
    }

    public mutating func set(_ category: QuestionClass, question id: Int) {
        guard let n = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[n].category = category
    }

    public var questions: [Question] {
        var out: [Question] = [], n = 0
        while n < lines.count {
            guard lines[n].role == .title else { n += 1; continue }
            var end = n + 1, last = n + 1
            while end < lines.count, lines[end].role == .empty || lines[end].role.isQuestionPart && lines[end].role != .title { end += 1; if lines[end - 1].role != .empty { last = end } }
            out.append(question(n..<last))
            n = end
        }
        let answered = out.filter(\.hasAnswer).count, analysed = out.filter(\.hasAnalysis).count
        var previous: Int?
        for k in out.indices {
            if let number = out[k].number {
                if let previous, number != previous + 1, number != 1 { out[k].concerns.append("题号从 \(previous) 跳到 \(number)") }
                previous = number
            } else if rules.labeled.first(Plain(lines[out[k].lines.lowerBound].content)) == nil { out[k].concerns.append("没有题号") }
            if !out[k].hasAnswer, !out[k].hasAnalysis, max(answered, analysed) * 2 > out.count { out[k].concerns.append("没有答案和解析") }
        }
        return out
    }

    private func question(_ range: Range<Int>) -> Question {
        let part = lines[range], title = lines[range.lowerBound]
        let built = options(of: part.filter { $0.role == .options }.map(\.content)), split = built == nil ? splitTitle(part) : nil
        let count = (built ?? split?.options)?.filter { $0 == .option }.count ?? 0
        let stems = part.filter { $0.role == .title || $0.role == .stem }.map { Plain($0.content) }
        let category = title.category ?? (count > 0 ? .one : stems.contains { rules.blank.matches($0) || $0.string.contains("＿") } ? .two : .three)
        var concerns: [String] = []
        if part.contains(where: { $0.role == .options }), built == nil { concerns.append("选项字母不连续") }
        if (1..<4).contains(count) { concerns.append("只有 \(count) 个选项") }
        if count == 0, stems.contains(where: { rules.choice.matches($0) }), title.category == .one { concerns.append("没有找到选项") }
        if let letters = letters(part), count > 0, letters.contains(where: { $0.asciiValue! - 65 >= count }) { concerns.append("答案 \(letters) 不在选项里") }
        return Question(id: title.id, lines: range, number: title.number, category: category, optionCount: count, hasAnswer: part.contains { $0.role == .answer }, hasAnalysis: part.contains { $0.role == .analysis }, concerns: concerns)
    }

    /// 答案段只写了选项字母时取出来
    private func letters(_ part: ArraySlice<Line>) -> String? {
        part.first { $0.role == .answer }.flatMap { rules.letters.first(Plain($0.content))?.groups[0] }
    }

    // MARK: 转成试题

    private static func trimmed(_ content: [Inline]) -> [Inline] {
        func isSpace(_ i: Inline?) -> Bool { i == .tab || i == .softBreak || i?.run?.text.allSatisfy(\.isWhitespace) == true }
        var out = content
        while isSpace(out.first) { out.removeFirst() }
        while isSpace(out.last) { out.removeLast() }
        if let run = out.first?.run { out[0] = .run(String(run.text.drop(while: \.isWhitespace)), run.mode, run.format) }
        if let run = out.last?.run {
            var text = run.text
            while text.last?.isWhitespace == true { text.removeLast() }
            out[out.count - 1] = .run(text, run.mode, run.format)
        }
        return out
    }

    /// 几段选项合成一段，字母换成自动编号的选项。没有字母的段落（例如图）接在前一项后面。
    private func options(of parts: [[Inline]]) -> [Inline]? {
        var out: [Inline] = [], letter = 0
        for content in parts {
            let text = Plain(content), marks = rules.markers(text, from: Character(UnicodeScalar(65 + UInt8(min(letter, 20)))))
            let starts = marks.map { ($0.range.lowerBound + text.lead, $0.range.upperBound + text.lead) }
            let head = Self.trimmed(content.slice(0..<(starts.first?.0 ?? content.length)))
            if !head.isEmpty { if letter == 0 { return nil }; out += head }
            for (n, mark) in starts.enumerated() { out += [.option] + Self.trimmed(content.slice(mark.1..<(n + 1 < starts.count ? starts[n + 1].0 : content.length))) }
            letter += marks.count
        }
        return letter > 1 ? out : nil
    }

    /// 选项和题干写在同一段里
    private func splitTitle(_ part: ArraySlice<Line>) -> (line: Int, content: [Inline], options: [Inline])? {
        for (n, line) in zip(part.indices, part) where line.role == .title || line.role == .stem {
            let text = Plain(line.content), marks = rules.markers(text, atStart: false)
            guard marks.count > 2 else { continue }
            let at = text.lead + marks[0].range.lowerBound
            if let options = options(of: [line.content.slice(at..<line.content.length)]) { return (n, line.content.slice(0..<at), options) }
        }
        return nil
    }

    private static func replacing(_ content: [Inline], _ range: Range<Int>, with new: Inline) -> [Inline] { content.slice(0..<range.lowerBound) + [new] + content.slice(range.upperBound..<content.length) }

    /// 按现在的划分改好的段落，换掉原来的那一段范围。
    public func result() -> [Paragraph] {
        var work = Builder(scan: self), n = 0
        let questions = Dictionary(uniqueKeysWithValues: self.questions.map { ($0.lines.lowerBound, $0) }), first = lines.first { $0.role != .empty }?.id
        while n < lines.count {
            if let question = questions[n] {
                work.add(question)
                n = question.lines.upperBound
            } else {
                work.add(lines[n], isFirst: lines[n].id == first)
                n += 1
            }
        }
        return work.out
    }

    /// 单独一道题转换后的样子
    public func result(of question: Question) -> [Paragraph] {
        var work = Builder(scan: self)
        work.add(question)
        return work.out
    }

    private struct Builder {
        let scan: QuestionScan
        var out: [Paragraph] = []
        private var startsPage = false, startsColumn = false, headings = 0
        /// 三类试题各数各的
        private var number: [QuestionClass: Int] = [:]

        init(scan: QuestionScan) { self.scan = scan }

        /// 删掉的空段如果带着换页或换栏，留给下一段
        private mutating func keepBreak(_ p: Paragraph) {
            if p.startsPage { startsPage = true }
            if p.startsColumn { startsColumn = true }
        }

        private mutating func append(_ p: Paragraph) {
            var p = p
            if startsPage { p.startsPage = true; startsPage = false }
            if startsColumn { p.startsColumn = true; startsColumn = false }
            out.append(p)
        }

        /// 段落换成新的类型，外观用样式表的；和样式不同的局部格式留着
        private mutating func add(_ line: Line, _ kind: ParagraphKind, _ content: [Inline], _ ref: QuestionRef? = nil, item: ItemKind = .none, start: Int? = nil) {
            var p = line.source.map { scan.paragraphs[$0] } ?? Paragraph(kind: kind, content: [], style: ParagraphStyle())
            let tabs = p.style.tabs, isHeading = kind.isTitleLike && kind != .questionTitle
            (p.kind, p.item, p.question, p.level, p.startNumber) = (kind, item, ref, 0, start)
            p.style = scan.styles.resolve(p.feature)
            if kind != .options { p.style.tabs = tabs }
            p.content = content.map { inline in
                guard var (text, mode, format) = inline.run else { return inline }
                // 标题的字号、加粗由样式管
                if isHeading { format = TextFormat() } else { format.drop(sameAs: p.style, mode: mode) }
                return .run(text, mode, format)
            }
            append(p)
        }

        mutating func add(_ line: Line, isFirst: Bool) {
            let source = line.source.map { scan.paragraphs[$0] }, text = Plain(line.content)
            switch line.role {
            case .merged: break
            case .empty where scan.removesEmpty: if let source { keepBreak(source) }
            case .section:
                // “一、”换成自动编号，接不上前一个时按原来的数字
                let mark = scan.rules.section.first(text)
                let digits = mark.map { text.string.prefix($0.range.count).filter { "一二三四五六七八九十".contains($0) } } ?? ""
                let own = (1...30).first { NumberFormat.numeral($0, .chinese) == digits }, item = scan.styles.definition(for: StyleFeature(kind: .heading1))?.feature.item ?? .none
                let isNumbered = own != nil && item == .number
                let content = isNumbered ? line.content.slice((text.lead + mark!.range.upperBound)..<line.content.length) : line.content
                add(line, .heading1, QuestionScan.trimmed(content), item: isNumbered ? item : .none, start: isNumbered && own != headings + 1 ? own : nil)
                if isNumbered { headings = own! }
            default:
                // 开头居中的短段落是大标题
                if isFirst, let source, source.kind == .body, source.question == nil, source.style.align == .center, (1...scan.rules.titleLimit).contains(text.string.count) {
                    return add(line, .bigTitle, QuestionScan.trimmed(line.content))
                }
                if let source { append(source) }
            }
        }

        mutating func add(_ question: Question) {
            let part = scan.lines[question.lines], ref = QuestionRef(category: question.category)
            var contents = Dictionary(uniqueKeysWithValues: part.map { ($0.id, $0.content) })
            let split = question.optionCount > 0 && !part.contains { $0.role == .options } ? scan.splitTitle(part) : nil
            if let split { contents[scan.lines[split.line].id] = split.content }
            // 填空线和答题括号换成能识别的对象
            let stems = part.filter { $0.role == .title || $0.role == .stem }
            for line in stems {
                contents[line.id] = QuestionScan.filling(contents[line.id]!, scan.rules.blank)
            }
            if question.optionCount > 0, let line = stems.last(where: { scan.rules.choice.matches(Plain(contents[$0.id]!)) }) {
                let content = contents[line.id]!, text = Plain(content), range = scan.rules.choice.all(text).last!.range
                contents[line.id] = QuestionScan.replacing(content, (range.lowerBound + text.lead)..<(range.upperBound + text.lead), with: .choice(scan.letters(part) ?? ""))
            }
            let options = split?.options ?? scan.options(of: part.filter { $0.role == .options }.map(\.content))
            var hasOptions = false
            for (n, line) in zip(part.indices, part) {
                let content = contents[line.id]!
                switch line.role {
                case .title:
                    let text = Plain(content), mark = line.number == nil ? nil : scan.rules.question.first(text)
                    let stem = QuestionScan.trimmed(mark.map { content.slice((text.lead + $0.range.upperBound)..<content.length) } ?? content)
                    let style = StyleFeature(kind: .questionTitle, category: question.category)
                    let item = mark == nil ? ItemKind.none : scan.styles.definition(for: style)?.feature.item ?? .number
                    add(line, .questionTitle, stem, ref, item: item, start: mark != nil && line.number != number[question.category, default: 0] + 1 ? line.number : nil)
                    if mark != nil { number[question.category] = line.number! }
                case .stem: add(line, .stem, QuestionScan.trimmed(content), ref)
                case .answer: add(line, .answer, QuestionScan.trimmed(content), ref)
                case .analysis: add(line, .analysis, QuestionScan.trimmed(content), ref)
                case .options:
                    // 字母不连续时按原来的文字逐段留着
                    if let options { if !hasOptions {
                        add(line, .options, options, ref)
                        out[out.count - 1].figure = part.compactMap { $0.role == .options ? $0.source.flatMap { scan.paragraphs[$0].figure } : nil }.first
                        hasOptions = true
                    } } else { add(line, .stem, content, ref) }
                case .empty where !scan.removesEmpty: add(line, .stem, content, ref)
                case .empty: if let source = line.source { keepBreak(scan.paragraphs[source]) }
                default: break
                }
                if let split, split.line == n { add(Line(id: -1, source: nil, content: split.options, role: .options), .options, split.options, ref) }
            }
        }
    }
}

// MARK: 换成答题框

extension QuestionScan {
    /// 手打的横线换成填空框
    static func filling(_ content: [Inline], rules: RecognizeRules) -> [Inline] { filling(content, Pattern(rules.blank)) }

    private static func filling(_ content: [Inline], _ pattern: Pattern) -> [Inline] {
        var out = content
        let text = Plain(content)
        for match in pattern.all(text).reversed() {
            out = replacing(out, (match.range.lowerBound + text.lead)..<(match.range.upperBound + text.lead), with: .blank(min(max(Double(match.range.count) / 2, 3), 10)))
        }
        return out
    }

    /// 最后一个手打的空括号换成选择框，没有时返回 nil
    static func boxing(_ content: [Inline], rules: RecognizeRules) -> [Inline]? {
        let text = Plain(content)
        guard let range = Pattern(rules.choice).all(text).last?.range else { return nil }
        return replacing(content, (range.lowerBound + text.lead)..<(range.upperBound + text.lead), with: .choice(""))
    }
}

// MARK: 分出选择题

extension QuestionScan {
    /// 已经是试题、选项还是手打的：只换选项和答题括号，其余段落不动。
    fileprivate static func splitOptions(_ range: ClosedRange<Int>, in document: Document, rules: RecognizeRules) -> [Paragraph]? {
        let scan = QuestionScan(document, range: range, rules: rules, mergesAnswers: false), texts = scan.lines.map { Plain($0.content) }
        var part = Array(document.paragraphs[range])
        let isEmpty = zip(texts, part).map { $0.isEmpty && $1.figure == nil }, isStem = part.map { $0.kind == .questionTitle || $0.kind == .stem || $0.kind == .options }
        var base = part[0], options: [Inline]?, title = 0
        for i in part.indices where isStem[i] {
            if i > 0, let end = scan.optionsEnd(i, texts, isEmpty), isStem[i...end].allSatisfy({ $0 }), let found = scan.options(of: part[i...end].map(\.content)) {
                (base, options, title) = (part[i], found, i - 1)
                base.figure = part[i...end].compactMap(\.figure).first
                part.removeSubrange(i...end)
            } else if let split = scan.splitTitle(ArraySlice([scan.marked(i)])) {
                (base, options, title) = (part[i], split.options, i)
                (base.id, base.figure, base.startsPage, base.startsColumn, base.startNumber, base.item) = (UUID(), nil, false, false, nil, .none)
                part[i].content = trimmed(split.content)
            }
            if options != nil { break }
        }
        guard let options else { return nil }
        for i in stride(from: title, through: 0, by: -1) where isStem[i] {
            let text = Plain(part[i].content)
            guard let match = scan.rules.choice.all(text).last else { continue }
            part[i].content = replacing(part[i].content, (match.range.lowerBound + text.lead)..<(match.range.upperBound + text.lead), with: .choice(""))
            break
        }
        (base.kind, base.content, base.level) = (.options, options, 0)
        base.style = document.styles.resolve(base.feature)
        part.insert(base, at: title + 1)
        return part
    }

    private func marked(_ i: Int) -> Line {
        var line = lines[i]
        line.role = .stem
        return line
    }

    /// 选项后面跟着的无关文字不算这道题：后面再没有答案、解析的，或者隔了空行又没有标记的
    fileprivate mutating func dropTail(of question: Question) {
        let range = question.lines, texts = lines[range].map { Plain($0.content) }, start = range.lowerBound
        guard let last = lines[range].lastIndex(where: { $0.role == .options }) ?? splitTitle(lines[range])?.line else { return }
        var isApart = false
        for i in last + 1..<max(range.upperBound, last + 1) {
            if lines[i].role == .empty { isApart = true; continue }
            let isLoose = lines[i].role == .stem && !lines[i..<range.upperBound].contains { $0.role == .answer || $0.role == .analysis }
            if isLoose || isApart && !rules.isLabel(texts[i - start]) {
                for k in i..<range.upperBound where lines[k].role != .empty { lines[k].role = .outside }
                return
            }
            isApart = false
        }
    }

    fileprivate func sources(of question: Question) -> ClosedRange<Int>? {
        let all = lines[question.lines].compactMap(\.source)
        return all.first.flatMap { first in all.last.map { first...$0 } }
    }
}

extension Document {
    /// 把手打的选择题分成题目和选项：题号、选项字母换成自动编号，几行选项合成一段，答题括号换成对象，列数按宽度自动定。
    ///
    /// 选中几段时处理选中的部分；只有光标时处理光标所在的那一题。返回改过的段落和题数，没有可分的返回 nil。
    public mutating func splitChoices(in range: ClosedRange<Int>, rules: RecognizeRules) -> (range: ClosedRange<Int>, questions: Int)? {
        let isSelection = range.count > 1
        if let whole = questionRange(at: range.lowerBound), whole.contains(range.upperBound) {
            guard let new = QuestionScan.splitOptions(whole, in: self, rules: rules) else { return nil }
            paragraphs.replaceSubrange(whole, with: new)
            return (whole.lowerBound...(whole.lowerBound + new.count - 1), 1)
        }
        var place = range, new: [Paragraph] = [], count = 1
        if isSelection {
            let scan = QuestionScan(self, range: range, rules: rules, mergesAnswers: false)
            (new, count) = (scan.result(), scan.questions.count)
            guard count > 0 else { return nil }
        } else {
            // 有题号的按整份文档判断；没有题号的只看前后没有空行隔开的几段，免得把别的文字并进来
            func isLoose(_ i: Int) -> Bool { paragraphs.indices.contains(i) && paragraphs[i].question == nil && !paragraphs[i].plainText.allSatisfy(\.isWhitespace) }
            guard isLoose(range.lowerBound) else { return nil }
            var near = range
            while isLoose(near.lowerBound - 1) { near = (near.lowerBound - 1)...near.upperBound }
            while isLoose(near.upperBound + 1) { near = near.lowerBound...(near.upperBound + 1) }
            var found = false
            for part in [nil, near] as [ClosedRange<Int>?] where !found {
                var scan = QuestionScan(self, range: part, rules: rules, mergesAnswers: false)
                func here() -> QuestionScan.Question? { scan.questions.first { $0.optionCount > 0 && (part != nil || $0.number != nil) && scan.sources(of: $0)?.contains(range.lowerBound) == true } }
                guard let whole = here() else { continue }
                scan.dropTail(of: whole)
                guard let question = here(), let sources = scan.sources(of: question) else { continue }
                (place, new, found) = (sources, scan.result(of: question), true)
            }
            guard found else { return nil }
        }
        paragraphs.replaceSubrange(place, with: new)
        // 正好接上前一题的不用单独记题号
        for i in place.lowerBound..<(place.lowerBound + new.count) where paragraphs[i].startNumber != nil && paragraphs[i].kind == .questionTitle {
            let id = paragraphs[i].id, start = paragraphs[i].startNumber, number = numbering()[id]
            paragraphs[i].startNumber = nil
            if numbering()[id] != number { paragraphs[i].startNumber = start }
        }
        return (place.lowerBound...(place.lowerBound + max(new.count, 1) - 1), count)
    }
}
