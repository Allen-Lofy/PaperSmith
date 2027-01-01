import CoreBase

// 分值写在卷面上，不另存一份：大题标题后面“（每题 5 分，共 10 分）”，题目开头“（12 分）”。存成 .wsd、Word 再打开也认得出来。
// 写法是自定的，EE 没有这项功能

/// 分值在卷面上的写法
public enum ScoreText {
    static func points(_ v: Double) -> String { plainNumber(v) + " 分" }
    /// 大题标题后面的话：都一样写每题几分，不一样写一共几分，都没填就不写
    public static func note(_ scores: [Double]) -> String {
        let sum = scores.reduce(0, +)
        if sum <= 0 { return "" }
        return scores.count > 1 && isEven(scores) ? "（每题 \(points(scores[0]))，共 \(points(sum))）" : "（\(points(sum))）"
    }
    /// 题目开头的话。标题上看得出这一题几分时不写
    public static func lead(_ score: Double, among scores: [Double], hasHeading: Bool) -> String {
        score > 0 && !(hasHeading && isEven(scores)) ? "（\(points(score))）" : ""
    }
    /// 副标题：几题、多少分
    public static func summary(_ scores: [Double]) -> String {
        let sum = scores.reduce(0, +)
        return "\(scores.count) 题" + (sum > 0 ? "　共 \(points(sum))" : "")
    }
    static func isEven(_ scores: [Double]) -> Bool { scores.allSatisfy { $0 == scores[0] } }

    private static let number = "(\\d+(?:\\.\\d+)?)"
    /// 这里自己写的两种
    static let ownNote = try! TextPattern("（(?:每题 \(number) 分，共 )?\(number) 分）\\s*$")
    static let ownLead = try! TextPattern("^（\(number) 分）")
    static let ownSummary = try! TextPattern("^(\\d+) 题(?:　共 \(number) 分)?$")
    /// 卷子上常见的别的写法
    static let lead = try! TextPattern("^\\s*[（(]\\s*(?:本题|本小题|满分|共|\\s)*\(number)\\s*分\\s*[)）]")
    static let each = try! TextPattern("每\\s*小?题\\s*\(number)\\s*分")
    static let sum = try! TextPattern("(?:共|计|满分)\\s*\(number)\\s*分")
    static let count = try! TextPattern("(?:共|计)\\s*(\\d+)\\s*小?题")
    static let single = try! TextPattern("[（(]\\s*\(number)\\s*分\\s*[)）]\\s*$")
}

private extension TextPattern {
    func first(in text: String, _ group: Int = 1) -> (value: Double, place: Range<Int>)? {
        guard let m = matches(in: text, limit: 1).first, group < m.groups.count, let r = m.groups[group], let v = Double(Array(text.utf16)[r].reduce(into: "") { $0.unicodeScalars.append(Unicode.Scalar($1)!) }) else { return nil }
        return (v, r)
    }
    func whole(in text: String) -> Range<Int>? { matches(in: text, limit: 1).first?.range }
}

public extension Document {
    /// 一个标题和它下面的题，都是第几段
    private struct Part { var heading: Int?, questions: [Int] = [] }
    private var parts: [Part] {
        var out = [Part()], last: UUID?
        for (i, p) in paragraphs.enumerated() {
            if let id = p.question?.id { if id != last { out[out.count - 1].questions.append(i) } }
            else if [.heading1, .heading2, .heading3, .smallTitle].contains(p.kind) { out.append(Part(heading: i)) }
            last = p.question?.id
        }
        return out.filter { !$0.questions.isEmpty }
    }
    /// 一段的字，公式、图这些各占一个位置，和光标的位置对得上
    private func flat(_ i: Int) -> String { paragraphs[i].content.map { $0.run?.text ?? "\u{FFFC}" }.joined() }

    func scoreLeadLength(at i: Int) -> Int {
        let text = flat(i)
        guard let lead = ScoreText.ownLead.whole(in: text) else { return 0 }
        return String(decoding: text.utf16.prefix(lead.upperBound), as: UTF16.self).count
    }

    /// 卷面上写着的分值，按题
    func scores() -> [UUID: Double] {
        var out: [UUID: Double] = [:]
        for part in parts {
            let title = part.heading.map(flat) ?? "", each = ScoreText.each.first(in: title)?.value
            let alone = part.questions.count == 1 ? (ScoreText.single.first(in: title) ?? ScoreText.sum.first(in: title))?.value : nil
            for i in part.questions { if let v = ScoreText.lead.first(in: flat(i))?.value ?? each ?? alone, v > 0 { out[paragraphs[i].question!.id] = v } }
        }
        return out
    }

    /// 还没有分值的题：同一个大题里别的同类题都是一样多分，就也给这么多
    func fill(_ scores: inout [UUID: Double]) {
        for part in parts {
            // 选择、填空、解答各看各的，选择题放到解答题里不会也得十几分
            for kind in QuestionClass.allCases {
                let ids = part.questions.compactMap { paragraphs[$0].question }.filter { $0.category == kind }.map(\.id), known = ids.compactMap { scores[$0] }.filter { $0 > 0 }
                if let v = known.first, known.allSatisfy({ $0 == v }) { for id in ids where scores[id] == nil { scores[id] = v } }
            }
        }
    }

    /// 改题目、改分值以后，把卷面上的分值、题数、总分重写一遍。new 是改好的分值。
    /// 标题、副标题原来的数对得上的才跟着改，老师自己写的别的话不动；isForced 里的题所在的大题一定改
    mutating func write(scores new: [UUID: Double], since old: Document, forcing isForced: Set<UUID> = []) {
        let before = old.scores()
        var steady: Set<UUID> = []
        for part in old.parts {
            guard let h = part.heading else { continue }
            let title = old.flat(h), list = part.questions.map { before[old.paragraphs[$0].question!.id] ?? 0 }
            let isRight = ScoreText.count.first(in: title).map { Int($0.value) == list.count } ?? true
            if isRight, (ScoreText.sum.first(in: title) ?? ScoreText.single.first(in: title)).map({ $0.value == list.reduce(0, +) }) ?? true { steady.insert(old.paragraphs[h].id) }
        }
        let all = parts
        for part in all {
            let ids = part.questions.map { paragraphs[$0].question!.id }, list = ids.map { new[$0] ?? 0 }
            // 标题上没写分值、题目开头写了的，照旧写在题目开头
            let title = part.heading.map(flat) ?? "", isOnTitle = ScoreText.each.isFound(in: title) || ScoreText.sum.isFound(in: title) || ScoreText.single.isFound(in: title)
            let hasHeading = part.heading != nil && (isOnTitle || !part.questions.contains { ScoreText.lead.isFound(in: flat($0)) })
            for (i, v) in zip(part.questions, list) { write(lead: v, among: list, at: i, hasHeading: hasHeading) }
            guard let h = part.heading, hasHeading, steady.contains(paragraphs[h].id) || !isForced.isDisjoint(with: ids) else { continue }
            write(note: list, at: h)
        }
        // 标题下面没有题了，分值也去掉
        let used = Set(all.compactMap(\.heading))
        for i in paragraphs.indices where !used.contains(i) && steady.contains(paragraphs[i].id) { if let r = ScoreText.ownNote.whole(in: flat(i)) { replace(r, at: i, with: "") } }
        let was = old.parts.reduce(0) { $0 + $1.questions.count }
        for i in paragraphs.indices where paragraphs[i].kind == .subtitle {
            let text = flat(i)
            guard let n = ScoreText.ownSummary.first(in: text), Int(n.value) == was else { continue }
            replace(0..<text.utf16.count, at: i, with: ScoreText.summary(all.flatMap { $0.questions.map { new[paragraphs[$0].question!.id] ?? 0 } }))
        }
    }

    private mutating func write(lead v: Double, among list: [Double], at i: Int, hasHeading: Bool) {
        let text = flat(i), want = ScoreText.lead(v, among: list, hasHeading: hasHeading)
        guard let found = ScoreText.lead.first(in: text) else { if !want.isEmpty { replace(0..<0, at: i, with: want) }; return }
        // 别的写法只换数字，例如“（本题满分 12 分）”
        if let own = ScoreText.ownLead.whole(in: text) { replace(own, at: i, with: want) }
        else if v <= 0 { replace(ScoreText.lead.whole(in: text)!, at: i, with: "") }
        else if found.value != v { replace(found.place, at: i, with: plainNumber(v)) }
    }
    private mutating func write(note list: [Double], at i: Int) {
        let text = flat(i)
        if let own = ScoreText.ownNote.whole(in: text) { return replace(own, at: i, with: ScoreText.note(list)) }
        var changes: [(Range<Int>, Double)] = []
        if let each = ScoreText.each.first(in: text), ScoreText.isEven(list), list[0] > 0 { changes.append((each.place, list[0])) }
        if let sum = ScoreText.sum.first(in: text) ?? ScoreText.single.first(in: text) { changes.append((sum.place, list.reduce(0, +))) }
        let hasScore = !changes.isEmpty || ScoreText.each.isFound(in: text)
        if let count = ScoreText.count.first(in: text) { changes.append((count.place, Double(list.count))) }
        // 从后往前换，前面的位置不变
        for (place, v) in changes.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) { replace(place, at: i, with: plainNumber(v)) }
        if !hasScore { let end = flat(i).utf16.count; replace(end..<end, at: i, with: ScoreText.note(list)) }
    }
    /// 换掉一段里的几个字，格式照旁边的。位置按 UTF-16 数
    private mutating func replace(_ range: Range<Int>, at i: Int, with new: String) {
        let text = flat(i), units = text.utf16
        func place(_ n: Int) -> Int { text.distance(from: text.startIndex, to: units.index(units.startIndex, offsetBy: n)) }
        let lower = place(range.lowerBound), upper = place(range.upperBound)
        if String(text.dropFirst(lower).prefix(upper - lower)) == new { return }
        var at = 0, look: (TextMode, TextFormat)?
        for item in paragraphs[i].content { if let run = item.run, at <= lower, lower <= at + item.length, run.mode == .normal { look = (run.mode, run.format) }; at += item.length }
        let (mode, format) = look ?? (.normal, TextFormat())
        paragraphs[i].content = paragraphs[i].content.replacing(lower..<upper, with: new.isEmpty ? [] : [.run(new, mode, format)])
    }
}
