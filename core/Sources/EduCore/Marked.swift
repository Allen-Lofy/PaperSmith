import CoreBase
/// 把带标记的整段文字（LaTeX、Markdown、AI 的回复）转成段落：标题、列表、表格、单独成行的公式、粗斜体。
/// 不用先选是哪一种，几种写法一起认。原文的一行就是一段，不把相邻的行并起来（自定规则，题目和选项常常只隔一个换行）。
public struct MarkedText {
    public struct Cell: Equatable {
        public var rows: Range<Int>, columns: Range<Int>
        public var content: [Inline]
        public var align: TextAlign?

        public init(rows: Range<Int>, columns: Range<Int>, content: [Inline] = [], align: TextAlign? = nil) {
            (self.rows, self.columns, self.content, self.align) = (rows, columns, content, align)
        }
    }
    public enum Block: Equatable {
        case text([Inline]), heading(Int, [Inline]), bullet([Inline]), number([Inline]), formula([Inline])
        /// 各行各格，和每一列在分隔行里用冒号写的对齐，没写的是 nil
        case table([[[Inline]]], [TextAlign?])
        /// 网页表格的单元格可以跨行跨列，并各自指定对齐
        case grid(rows: Int, columns: Int, cells: [Cell])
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
    private static let newLine = try! TextPattern("<br\\s*/?>")

    /// 第 n 行是表头：有竖线，下一行是 |---|:-:| 这样的分隔
    private static func startsTable(_ lines: [String], _ n: Int) -> Bool {
        n + 1 < lines.count && lines[n].contains("|") && lines[n + 1].contains("|") && rule.isFound(in: lines[n + 1])
    }
    /// 里面有没有 Markdown 表格。普通粘贴靠它决定要不要转换
    public static func hasTable(in source: String) -> Bool {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { String($0).trimmedSpaces() }
        return lines.indices.contains { startsTable(lines, $0) }
    }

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
            // 成对的已经换成占位的字，剩下的是普通字符，如价格
            return markup.parse(restored(s.swapping("\\$", for: "$").swapping("$", for: "\\$")))
        }
        func parts(_ line: String) -> [String] {
            // \| 是格子里的竖线，不分格
            let bar = "\u{F8FF}"
            var parts = line.swapping("\\|", for: bar).split(separator: "|", omittingEmptySubsequences: false).map { String($0).swapping(bar, for: "|").trimmedSpaces() }
            if parts.count > 1, parts.first?.isEmpty == true { parts.removeFirst() }
            if parts.count > 1, parts.last?.isEmpty == true { parts.removeLast() }
            return parts
        }
        func cells(_ line: String) -> [[Inline]] {
            parts(line).map { cell in
                let rows = newLine.replacing(in: cell) { _ in "\n" }.split(separator: "\n", omittingEmptySubsequences: false).map { inline(String($0).trimmedSpaces()) }
                return Array(rows.joined(separator: [.softBreak]))
            }
        }
        var out: [Block] = [], waiting: [String] = []
        // 表格一行就是一行，先挑出来；剩下的再把没写完的公式接成一段
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { String($0).trimmedSpaces() }
        var n = 0
        while n < lines.count {
            guard startsTable(lines, n) else { waiting.append(lines[n]); n += 1; continue }
            plain(waiting)
            waiting = []
            let aligns = parts(lines[n + 1]).map { mark -> TextAlign? in
                mark.hasPrefix(":") ? mark.hasSuffix(":") ? .center : .left : mark.hasSuffix(":") ? .right : nil
            }
            var rows = [cells(lines[n])]
            n += 2
            while n < lines.count, lines[n].contains("|"), !startsTable(lines, n) { rows.append(cells(lines[n])); n += 1 }
            out.append(.table(rows, aligns))
        }
        plain(waiting)
        return out

        func plain(_ lines: [String]) {
            for source in Markup.paragraphs(in: lines.joined(separator: "\n")) {
                var line = source.trimmedSpaces()
                if line.isEmpty || divider.isFound(in: line) { continue }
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
        }
    }
}
