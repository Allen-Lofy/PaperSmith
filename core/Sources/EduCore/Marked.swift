import CoreBase
/// 把带标记的整段文字（LaTeX、Markdown、AI 的回复）转成段落：标题、列表、表格、单独成行的公式、粗斜体。
/// 不用先选是哪一种，几种写法一起认。原文的一行就是一段，不把相邻的行并起来（自定规则，题目和选项常常只隔一个换行）。
public struct MarkedText {
    public enum Block: Equatable {
        case text([Inline]), heading(Int, [Inline]), bullet([Inline]), number([Inline]), formula([Inline]), table([[[Inline]]])
    }
    private static let math = try! TextPattern("\\$\\$[\\s\\S]+?\\$\\$|\\$[^$\\n]+?\\$|\\\\\\([\\s\\S]+?\\\\\\)|\\\\\\[[\\s\\S]+?\\\\\\]")
    private static let environments = try! TextPattern("\\\\(begin|end)\\{(itemize|enumerate|center|document|quote|flushleft)\\}(\\[[^\\]]*\\])?|\\\\item\\b[ \\t]*")
    private static let section = try! TextPattern("\\\\(sub)?(sub)?section\\*?\\{([^{}]*)\\}")
    private static let preamble = try! TextPattern("\\\\(documentclass|usepackage|title|author|date)(\\[[^\\]]*\\])?\\{[^{}]*\\}|\\\\(maketitle|tableofcontents)\\b")
    private static let heading = try! TextPattern("^(#{1,6})\\s+(.*?)\\s*#*$")
    private static let bullet = try! TextPattern("^[-*+•]\\s+(.*)$")
    private static let number = try! TextPattern("^\\d{1,3}[.)]\\s+(.*)$")
    private static let divider = try! TextPattern("^\\s*(-{3,}|\\*{3,}|_{3,}|`{3,}.*)\\s*$")
    private static let rule = try! TextPattern("^\\|?\\s*:?-+:?\\s*(\\|\\s*:?-+:?\\s*)*\\|?$")
    /// 依次换掉的行内写法。单个星号夹在字母、数字中间时当乘号
    private static let marks: [(TextPattern, (String) -> String)] = [
        ("`+([^`]+)`+", { $0 }), ("!?\\[([^\\]\\n]*)\\]\\([^)\\s]*\\)", { $0 }), ("~~(.+?)~~", { $0 }),
        ("\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*", { "\\textbf{" + $0 + "}" }), ("__(?=\\S)(.+?)(?<=\\S)__", { "\\textbf{" + $0 + "}" }),
        ("(?<![\\*\\\\A-Za-z0-9])\\*(?=[^\\s*])(.+?)(?<=[^\\s*])\\*(?![*A-Za-z0-9])", { "\\textit{" + $0 + "}" }), ("\\\\([*#_|`>])", { $0 }),
    ].map { (try! TextPattern($0), $1) }

    public static func blocks(in source: String, _ markup: Markup) -> [Block] {
        // 公式先换成一个占位的字，里面的 *、_、| 就不会当成标记
        var kept: [String] = []
        var text = math.replacing(in: source.swapping("\r\n", for: "\n")) { groups in
            guard kept.count < 0x1000 else { return groups[0]! }
            kept.append(groups[0]!.swapping("\n", for: " "))
            return String(Unicode.Scalar(0xE000 + UInt32(kept.count) - 1)!)
        }
        var lists: [Bool] = []
        text = environments.replacing(in: preamble.replacing(in: text) { _ in "" }) { groups in
            guard let kind = groups[1] else { return lists.last == true ? "\n1. " : "\n- " }
            if kind == "begin" { lists.append(groups[2] == "enumerate") } else if !lists.isEmpty { lists.removeLast() }
            return "\n"
        }
        text = section.replacing(in: text) { groups in "\n" + String(repeating: "#", count: 1 + (groups[1] == nil ? 0 : 1) + (groups[2] == nil ? 0 : 1)) + " " + groups[3]! + "\n" }

        func restored(_ s: String) -> String { s.map { c in c.unicodeScalars.first.flatMap { (0xE000..<0xE000 + UInt32(kept.count)).contains($0.value) ? kept[Int($0.value) - 0xE000] : nil } ?? String(c) }.joined() }
        func inline(_ s: String) -> [Inline] {
            var s = s
            for (pattern, new) in marks { s = pattern.replacing(in: s) { new($0[1] ?? "") } }
            return markup.parse(restored(s))
        }
        func cells(_ line: String) -> [[Inline]] {
            var parts = line.split(separator: "|", omittingEmptySubsequences: false).map { String($0).trimmedSpaces() }
            if parts.first?.isEmpty == true { parts.removeFirst() }
            if parts.last?.isEmpty == true { parts.removeLast() }
            return parts.map(inline)
        }
        var out: [Block] = []
        let lines = Markup.paragraphs(in: text).map { $0.trimmedSpaces() }.filter { !$0.isEmpty }
        var n = 0
        while n < lines.count {
            var line = lines[n]
            n += 1
            if n < lines.count, line.contains("|"), rule.isFound(in: lines[n]) {
                var rows = [cells(line)]
                n += 1
                while n < lines.count, lines[n].contains("|") { rows.append(cells(lines[n])); n += 1 }
                out.append(.table(rows))
                continue
            }
            if divider.isFound(in: line) { continue }
            while line.hasPrefix(">") { line = String(line.dropFirst()).trimmedSpaces() }
            func first(_ p: TextPattern) -> [String?]? {
                var found: [String?]?
                _ = p.replacing(in: line) { found = $0; return "" }
                return found
            }
            if line.count == 1, let whole = Optional(restored(line)), whole.hasPrefix("$$") || whole.hasPrefix("\\[") { out.append(.formula(markup.parse(whole))) }
            else if let g = first(heading) { out.append(.heading(min(g[1]!.count, 3), inline(g[2]!))) }
            else if let g = first(bullet) { out.append(.bullet(inline(g[1]!))) }
            else if let g = first(number) { out.append(.number(inline(g[1]!))) }
            else if !line.isEmpty { out.append(.text(inline(line))) }
        }
        return out
    }
}
