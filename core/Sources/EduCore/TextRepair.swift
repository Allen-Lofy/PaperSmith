import CoreBase
/// 综合修正用的对照表，放在 repair.json。EE 只说明了标点纠正和空格、换行的处理办法，其余判断是自定的。
public struct RepairRules: Codable, Sendable {
    /// 半角标点换成哪个全角标点；句号另外处理
    public var punctuation: [String: String]
    /// 句号的几种写法，文档里哪种用得多就换成哪种，一样多用第一种
    public var fullStops: [String]
    /// 换行前是这些字时分成两段，否则删掉换行
    public var sentenceEnds: String
    /// 数学里直立的函数名、不算变量的单位，以及两三个字符写成的符号
    public var functions: [String], units: [String], symbols: [String: String]
    public init(punctuation: [String: String], fullStops: [String], sentenceEnds: String, functions: [String], units: [String], symbols: [String: String]) {
        (self.punctuation, self.fullStops, self.sentenceEnds, self.functions, self.units, self.symbols) = (punctuation, fullStops, sentenceEnds, functions, units, symbols)
    }
}

/// 综合修正。range 为 nil 时改全文，返回改了几处。
public extension Document {
    mutating func fixPunctuation(in range: CaretRange? = nil, rules: RepairRules) -> Int {
        let text = paragraphs.map(\.plainText).joined(), counts = rules.fullStops.map { text.pieces(between: $0).count }
        let stop = counts.firstIndex(of: counts.max() ?? 0).map { rules.fullStops[$0] } ?? "。"
        return rewrite(in: range) { units, whole, base in Self.punctuated(&units, whole, base, rules, stop: stop) }
    }

    /// 删掉多余的空格：段首段尾的、中文旁边的，连续几个只留一个。英文单词、数字和单位之间的留着。
    mutating func removeSpaces(in range: CaretRange? = nil) -> Int {
        rewrite(in: range) { units, whole, base in
            var out: [Inline] = [], count = 0, i = 0
            func isSpace(_ u: Inline?) -> Bool { if let run = u?.run { run.text == " " && run.format.underline != true } else { false } }
            while i < units.count {
                guard isSpace(units[i]) else { out.append(units[i]); i += 1; continue }
                var end = i
                while end < units.count, isSpace(units[end]) { end += 1 }
                let a = i + base > 0 ? whole[i + base - 1] : nil, b = end + base < whole.count ? whole[end + base] : nil
                // 选择题的空括号
                let isBox = "（(".contains(a?.run?.text ?? "x") && "）)".contains(b?.run?.text ?? "x")
                let keep = isBox ? end - i : a == nil || b == nil || Self.side(a) == .cjk || Self.side(b) == .cjk || b == .softBreak || a == .softBreak ? 0 : 1
                out += units[i..<(i + keep)]
                count += end - i - keep
                i = end
            }
            units = out
            return count
        }
    }

    /// 清除换行符：前面是一句话的结尾就分段，否则接起来（EE“智能清除换行符”）。选项段不动。
    mutating func joinLines(in range: CaretRange? = nil, rules: RepairRules) -> Int {
        var count = 0
        for i in (range?.paragraphs ?? paragraphs.indices.lowerBound...(paragraphs.count - 1)).reversed() where range?.start.path.isEmpty ?? true && paragraphs[i].kind != .options {
            let lower = i == range?.start.paragraph ? range!.start.offset : 0, upper = i == range?.end.paragraph ? range!.end.offset : paragraphs[i].content.length
            for at in (lower..<max(lower, upper)).reversed() where paragraphs[i].content.unit(at: at) == .softBreak {
                let before = at > 0 ? paragraphs[i].content.unit(at: at - 1)?.run?.text : nil
                paragraphs[i].content = paragraphs[i].content.replacing(at..<(at + 1), with: [])
                if let before, rules.sentenceEnds.contains(before) { _ = insertNewline(at: Caret(paragraph: i, offset: at)) }
                count += 1
            }
        }
        return count
    }

    /// 把正文里的变量、式子改成数学。单独的数字、英文单词、单位、开头的“A.”不算。
    mutating func mathize(in range: CaretRange? = nil, rules: RepairRules, markup: Markup) -> Int {
        let operators = Set("+-−*=<>≤≥≠≈±×÷·∈∉⊂⊆∩∪∞√π°∥⫽⊥∠△^_/|()[]!%'′")
        func isMath(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) || c == "." || operators.contains(c) || ("α"..."ω").contains(c) }
        return rewrite(in: range) { units, whole, base in
            var out: [Inline] = [], count = 0, i = 0
            while i < units.count {
                guard let first = units[i].run, first.mode == .normal, isMath(Character(first.text)) else { out = out.joined(with: [units[i]]); i += 1; continue }
                var end = i, text = ""
                while end < units.count, let run = units[end].run, run.mode == .normal, run.format == first.format, isMath(Character(run.text)) { text += run.text; end += 1 }
                // 末尾的句点是标点
                while text.last == "." { text.removeLast(); end -= 1 }
                let next = end < units.count ? units[end].run?.text : nil
                if Self.isFormula(text, isAtStart: i + base == 0, next: next, rules) {
                    var source = text
                    for (a, b) in rules.symbols.sorted(by: { $0.key.count > $1.key.count }) { source = source.swapping(a, for: b) }
                    for name in rules.functions.sorted(by: { $0.count > $1.count }) { source = (try? TextPattern("(?<![A-Za-z\\\\])\(name)(?![a-z]{2})"))?.replacing(in: source) { _ in "\\\(name) " } ?? source }
                    var new = markup.parse("$" + source.swapping("%", for: "\\%") + "$")
                    if !first.format.isEmpty { new = new.formatted { f, _ in f = first.format } }
                    out = out.joined(with: new)
                    count += 1
                } else { out = out.joined(with: Array(units[i..<end])) }
                if end == i { out = out.joined(with: [units[i]]); end += 1 }
                i = end
            }
            units = out
            return count
        }
    }

    /// 向量的两种写法互换：印刷体用粗体字母，手写用箭头。几个字母共用一个箭头的（如 AB）不动，EE 默认也不动。
    mutating func convertVectors(_ rule: VectorRule, in range: CaretRange? = nil) -> Int {
        var count = 0
        let toBold = rule.task != .arrow
        func convert(_ list: [Inline]) -> [Inline] {
            list.reduce(into: []) { out, inline in
                if rule.task == .bold, case .accent(.arrow, let body) = inline, body.length == 1, let run = body.first?.run, rule.takes(run.text.first!, run.format) {
                    var format = run.format
                    format.bold = true
                    if run.text == "0" { format.italic = false }
                    count += 1
                    out = out.joined(with: [.run(run.text, run.mode, format)])
                } else if rule.task == .fix, let run = inline.run, run.mode == .math, run.format.bold == true {
                    for (i, c) in run.text.enumerated() {
                        var format = run.format
                        if rule.takes(c, run.format), !rule.isInRun(run.text, i) { format.italic = c == "0" ? false : nil }
                        if format != run.format { count += 1 }
                        out = out.joined(with: [.run(String(c), .math, format)])
                    }
                } else if !toBold, let run = inline.run, run.mode == .math, run.format.bold == true || !rule.onlyBold {
                    var format = run.format
                    format.bold = nil
                    if run.text.allSatisfy({ $0 == "0" }) { format.italic = nil }
                    for (i, c) in run.text.enumerated() {
                        // 没加粗的 0 就是数字
                        guard rule.takes(c, run.format), c != "0" || run.format.bold == true, !rule.isInRun(run.text, i) else { out = out.joined(with: [.run(String(c), .math, run.format)]); continue }
                        count += 1
                        out.append(.accent(.arrow, [.run(String(c), .math, format)]))
                    }
                } else {
                    out = out.joined(with: [inline.groups.enumerated().reduce(inline) { $0.replacingGroup($1.offset, with: convert($1.element)) }])
                }
            }
        }
        for i in range?.paragraphs ?? 0...(paragraphs.count - 1) {
            paragraphs[i].content.updateList(at: range?.start.path ?? []) { list in
                let lower = i == range?.start.paragraph ? range!.start.offset : 0, upper = i == range?.end.paragraph ? range!.end.offset : list.length
                list = list.replacing(lower..<upper, with: convert(list.slice(lower..<upper)))
            }
        }
        return count
    }
}

/// 向量两种写法怎么换（EE-03-15）
public struct VectorRule: Equatable, Sendable {
    public enum Task: Sendable { case bold, arrow, fix }
    public var task = Task.arrow
    /// nil 为所有字母
    public var letters: Set<Character>?
    public var includesZero = true
    /// 原来要是斜体、直体；nil 都行
    public var italic: Bool?
    public var onlyBold = true, skipsRuns = false
    public init(task: Task = .arrow) { self.task = task }

    /// “a-c,F,G”；写得不对时为 nil
    public static func letters(_ text: String) -> Set<Character>? {
        var out: Set<Character> = []
        for part in text.split(whereSeparator: { ",，、 ".contains($0) }) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(ends.count), ends.allSatisfy({ $0.count == 1 && $0.first!.isASCII && $0.first!.isLetter }), let a = ends[0].first?.asciiValue, let b = ends.last!.first?.asciiValue, a <= b, (a < 97) == (b < 97) else { return nil }
            out.formUnion((a...b).map { Character(Unicode.Scalar($0)) })
        }
        return out.isEmpty ? nil : out
    }
    func takes(_ c: Character, _ format: TextFormat) -> Bool {
        if c == "0" { return includesZero }
        return c.isLetter && letters?.contains(c) != false && (italic == nil || italic == (format.italic != false))
    }
    func isInRun(_ text: String, _ i: Int) -> Bool {
        guard skipsRuns else { return false }
        let all = Array(text)
        return i > 0 && all[i - 1].isLetter || i + 1 < all.count && all[i + 1].isLetter
    }
}

private extension Document {
    enum Side { case none, cjk, digit, latin, formula }

    static func side(_ unit: Inline?) -> Side {
        guard let unit else { return .none }
        if unit == .softBreak || unit == .option || unit == .tab { return .none }
        guard let run = unit.run, let s = run.text.unicodeScalars.first else { return .formula }
        if s.isCJK { return .cjk }
        return run.text.first!.isNumber ? .digit : .latin
    }

    /// 逐个列表改：正文，以及表格和方框里的段落。公式里面不改。
    /// change 拿到范围内的单位、整个列表的单位、范围从第几个开始。
    mutating func rewrite(in range: CaretRange?, _ change: (inout [Inline], [Inline], Int) -> Int) -> Int {
        var count = 0
        func units(_ list: [Inline]) -> [Inline] { list.flatMap { inline in inline.run.map { r in r.text.map { .run(String($0), r.mode, r.format) } } ?? [inline] } }
        func visit(_ list: [Inline], _ part: Range<Int>) -> [Inline] {
            let whole = units(list)
            var own = Array(whole[part])
            for i in own.indices {
                switch own[i] {
                case .table, .boxed, .note: own[i] = own[i].groups.enumerated().reduce(own[i]) { $0.replacingGroup($1.offset, with: $1.element.isPlaceholder ? $1.element : visit($1.element, 0..<$1.element.length)) }
                default: break
                }
            }
            count += change(&own, whole, part.lowerBound)
            return ([whole[..<part.lowerBound], own[...], whole[part.upperBound...]].joined()).reduce(into: []) { $0 = $0.joined(with: [$1]) }
        }
        for i in range?.paragraphs ?? 0...(paragraphs.count - 1) {
            let path = range?.start.path ?? []
            // 选区在公式里面时不改
            if let range, !path.isEmpty, !isParagraphText(range.start) { continue }
            paragraphs[i].content.updateList(at: path) { list in
                guard !list.isPlaceholder else { return }
                let lower = i == range?.start.paragraph ? range!.start.offset : 0, upper = i == range?.end.paragraph ? range!.end.offset : list.length
                list = visit(list, lower..<max(lower, upper))
            }
        }
        return count
    }

    private func isParagraphText(_ caret: Caret) -> Bool {
        guard let step = caret.path.last else { return true }
        switch list(at: caret.leaving(after: false)).unit(at: step.offset) {
        case .table?, .boxed?, .note?: return true
        default: return false
        }
    }

    static func punctuated(_ units: inout [Inline], _ whole: [Inline], _ base: Int, _ rules: RepairRules, stop: String) -> Int {
        guard whole.contains(where: { side($0) == .cjk }) else { return 0 }
        var count = 0, opened: [Int] = [], pairs: [Int: Int] = [:], quotes = 0
        for (i, u) in whole.enumerated() {
            if u.run?.text == "(" { opened.append(i) } else if u.run?.text == ")", let a = opened.popLast() { pairs[a] = i; pairs[i] = a }
        }
        /// 括号里有汉字，或者左括号跟在汉字后面。数学状态的括号可能是坐标、区间，只看里面有没有汉字
        func isOuter(_ i: Int) -> Bool {
            guard let other = pairs[i] else { return false }
            let a = min(i, other), b = max(i, other)
            return whole[(a + 1)..<max(b, a + 1)].contains { side($0) == .cjk } || whole[a].run?.mode != .math && a > 0 && side(whole[a - 1]) == .cjk
        }
        for (i, u) in whole.enumerated() {
            guard let run = u.run else { continue }
            let c = run.text, a = side(i > 0 ? whole[i - 1] : nil), b = side(i + 1 < whole.count ? whole[i + 1] : nil)
            func at(_ n: Int) -> String? { whole.indices.contains(n) ? whole[n].run?.text : nil }
            var new: String?
            switch c {
            case ".":
                // 省略号、小数、题号“1.”和选项“A.”不动
                if at(i - 1) == "." || at(i + 1) == "." { break }
                if a == .cjk && !(at(i + 1)?.first.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false) || a != .none && b == .none && i > 2 { new = stop }
            case "(", ")": if isOuter(i) { new = rules.punctuation[c] }
            case "\"":
                quotes += 1
                new = quotes % 2 == 1 ? "“" : "”"
            default:
                guard let full = rules.punctuation[c], !(a == .digit && b == .digit) else { break }
                if a == .cjk || b == .cjk || a != .none && b == .none { new = full }
            }
            if let new, i >= base, i < base + units.count {
                units[i - base] = .run(new, .normal, run.format)
                count += 1
            }
        }
        return count
    }

    /// 这一串字母、数字和符号像不像数学式子。
    static func isFormula(_ text: String, isAtStart: Bool, next: String?, _ rules: RepairRules) -> Bool {
        let words = text.split { !($0.isASCII && $0.isLetter) }.map(String.init)
        guard text.contains(where: { $0.isLetter }) || text.dropFirst().contains(where: { "=<>≤≥≠≈±×÷+^".contains($0) }) else { return false }
        // 选项字母、小问的编号
        if isAtStart, text.count == 1, [".", "．", "、"].contains(next ?? "") { return false }
        // 只有数字和单位
        if let only = words.first, words.count == 1, rules.units.contains(only), text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "/" }) { return false }
        return words.allSatisfy { word in
            if word.count <= 2 || word.count <= 5 && word.allSatisfy(\.isUppercase) { return true }
            // 函数名可以连着变量，如 sinx
            guard let name = rules.functions.filter({ word.hasPrefix($0) }).max(by: { $0.count < $1.count }) else { return false }
            return word.count - name.count <= 2
        }
    }
}
