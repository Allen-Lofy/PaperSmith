import CoreBase
extension Markup {
    /// 给别的软件用的 LaTeX：排版私有标记换成普通写法。
    public func latex(of content: [Inline]) -> String {
        // 同一段里用换行和制表符排的推导，写成按等号对齐的几行
        let rows = content.split(separator: .softBreak).map { $0.filter { $0 != .tab } }
        if content.contains(.softBreak), rows.count > 1, rows.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isMath) }) {
            let lines = rows.map { row in
                let source = Array(row.map(\.portable)), at = source.firstRelation
                return at.map { write(source.slice(0..<$0), inMath: true) + " & " + write(source.slice($0..<source.length), inMath: true) } ?? write(source, inMath: true)
            }
            return "$$\\begin{aligned}" + lines.joined(separator: " \\\\ ") + "\\end{aligned}$$"
        }
        var letter = 0
        return source(of: content.map { inline in
            switch inline {
            case .option:
                letter += 1
                return .text((letter > 1 ? "　" : "") + NumberFormat(numerals: .letter, suffix: ". ").text(letter), .normal)
            case .tab, .softBreak: return .text(" ", .normal)
            case .blank: return .text("______", .normal)
            default: return inline.portable
            }
        })
    }

    /// 从别处复制来的文字里有没有 LaTeX 公式。$…$ 里有中文时多半是价格之类，不算。
    public static func looksLikeLatex(_ text: String) -> Bool {
        if text.contains("\\(") || text.contains("\\[") || text.contains("\\begin{") { return true }
        let parts = text.split(separator: "$", omittingEmptySubsequences: false)
        return parts.count >= 3 && stride(from: 1, to: parts.count - 1, by: 2).contains { n in
            !parts[n].isEmpty && !parts[n].contains("\n") && !parts[n].unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        }
    }
}

extension Inline {
    /// 本身就是公式里的内容，不含汉字
    var isMath: Bool {
        switch self {
        case .text(let s, let mode), .styled(let s, let mode, _): mode == .math || s.allSatisfy { $0 == " " }
        case .function, .fraction, .root, .script, .fence, .accent, .limits, .operation: true
        default: false
        }
    }
}

private extension Inline {
    /// 标准 LaTeX 没有的界符换成相近的
    var portable: Inline {
        var new = self
        let similar = ["〔": "[", "〕": "]", "⟦": "[", "⟧": "]", "《": "〈", "》": "〉", Inline.classMark: "{"]
        if case .fence(let l, let r, let rows) = self { new = .fence(left: similar[l] ?? l, right: similar[r] ?? r, rows: rows) }
        for (i, group) in new.groups.enumerated() where !holdsParagraphs { new = new.replacingGroup(i, with: group.map(\.portable)) }
        return new
    }
}

extension Markup {
    /// 把粘贴的文字分段。公式和多行环境里的换行不算分段。
    public static func paragraphs(in text: String) -> [String] {
        var out: [String] = [], depth = 0
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            if depth > 0 { out[out.count - 1] += " " + line } else { out.append(line) }
            let all = out[out.count - 1]
            func count(_ s: String) -> Int { all.pieces(between: s).count - 1 }
            // 没有配对的 $、\[ 或 \begin 时，下一行还是同一段
            let dollars = (count("$") - count("\\$")) % 2 != 0 || count("$$") % 2 != 0
            depth = max(0, count("\\begin{") - count("\\end{")) + max(0, count("\\[") - count("\\\\[") - count("\\]")) + (dollars ? 1 : 0)
        }
        return out
    }
}

public extension [Inline] {
    /// 有没有可以用来对齐的等号或不等号，只看最外层
    var hasRelation: Bool { contains { $0.run?.text.contains(where: TabStop.relations.contains) == true } }

    /// 段里有等号的每一行开头补一个制表符，已经有的不动。
    var tabbedAtRelations: [Inline] {
        let rows = split(separator: .softBreak, omittingEmptySubsequences: false).map { row -> [Inline] in
            let row = Array(row)
            return row.hasRelation && !row.contains(.tab) ? [.tab] + row : row
        }
        return Array(rows.joined(separator: [Inline.softBreak]))
    }
}

private extension [Inline] {
    var firstRelation: Int? { (0..<length).first { unit(at: $0)?.run?.text.first.map(Inline.relations.contains) == true } }
}

/// 把行内内容写回标记文字。公式用标准 LaTeX，方便别的软件和人直接读；
/// \opt \tab \br \blank \slot 是排版用的私有标记。
extension Markup {
    public func source(of content: [Inline]) -> String { write(content.normalized, inMath: false) }

    /// 写出再读回是否一模一样。自定义、尺寸等文字类型和少数特殊字符写不出来，由文件格式另存原始结构。
    public func canWrite(_ content: [Inline]) -> Bool { parse(source(of: content)).normalized == content.normalized }

    private func write(_ content: [Inline], inMath: Bool, inIndex: Bool = false) -> String {
        var out = "", math = inMath
        func set(_ on: Bool) {
            guard !inMath, math != on else { return }
            out += "$"
            math = on
        }
        for inline in content {
            switch inline {
            // 只有加粗、直立、倾斜有标准写法，其余格式由文件格式另存原始结构
            case .text(let s, let mode), .styled(let s, let mode, _):
                let format = inline.run!.format
                if mode == .math {
                    set(true)
                    let name = format.bold == true ? (format.italic == false ? "mathbf" : "boldsymbol") : format.italic == false ? "mathrm" : nil
                    let text = escape(s, inMath: true, inIndex: inIndex)
                    out += name.map { "\\\($0){" + text + "}" } ?? text
                } else {
                    set(false)
                    let name = format.bold == true ? "textbf" : format.italic == true ? "textit" : inMath ? "text" : nil, text = escape(s, inMath: false)
                    out += name.map { "\\\($0){" + text + "}" } ?? text
                }
            case .option: set(false); out += "\\opt "
            case .softBreak: out += "\\br "
            case .tab: out += "\\tab "
            case .slot: out += "\\slot "
            case .blank(let width): out += "\\blank{" + plainNumber(width) + "}"
            case .function(let name): set(true); out += name == "mod" ? "\\bmod " : functions.contains(name) ? "\\" + name + " " : "\\mathrm{" + name + "}"
            case .fraction(let a, let b, let style):
                set(true)
                let cmd = style?.kind == .bar && style?.scale == .small && style?.isBarless == false ? "\\tfrac" : "\\frac"
                out += cmd + "{" + write(a, inMath: true) + "}{" + write(b, inMath: true) + "}"
            case .root(let index, let body):
                set(true)
                out += "\\sqrt" + (index.map { "[" + write($0, inMath: true, inIndex: true) + "]" } ?? "") + "{" + write(body, inMath: true) + "}"
            case .script(let sup, let sub):
                set(true)
                if let sup { out += "^{" + write(sup, inMath: true) + "}" }
                if let sub { out += "_{" + write(sub, inMath: true) + "}" }
            case .accent(let kind, let body):
                set(true)
                let name = switch kind {
                case .arrow: body.length > 1 ? "overrightarrow" : "vec"
                case .bar: "overline"
                case .arc: "overparen"
                case .hat: body.length > 1 ? "widehat" : "hat"
                case .leftArrow: "overleftarrow"
                case .doubleArrow: "overleftrightarrow"
                case .doubleBar: "overline"
                case .tilde: body.length > 1 ? "widetilde" : "tilde"
                case .underBar, .underDoubleBar: "underline"
                case .dot: "dot"
                case .doubleDot: "ddot"
                case .tripleDot: "dddot"
                case .acute: "acute"
                case .grave: "grave"
                case .breve: "breve"
                case .check: "check"
                case .ring: "mathring"
                case .underArrow: "underrightarrow"
                case .underLeftArrow: "underleftarrow"
                case .underDoubleArrow: "underleftrightarrow"
                case .overBrace: "overbrace"
                case .underBrace: "underbrace"
                }
                out += "\\" + name + "{" + write(body, inMath: true) + "}"
            case .fill(_, let answer): set(true); out += "\\underline{" + write(answer, inMath: true) + "}"
            case .choice(let answer): set(false); out += "（　" + answer + "　）"
            case .limits(let base, let over, let under, let stacked):
                set(true)
                let main = write(base, inMath: true)
                var takesLimits = false
                if base.count == 1 {
                    if case .function(let name) = base[0] { takesLimits = Self.limitNames.contains(name) }
                    if case .accent(let kind, _) = base[0] { takesLimits = kind == .overBrace || kind == .underBrace }
                }
                if stacked, !takesLimits {
                    let inner = under.map { "\\underset{" + write($0, inMath: true) + "}{" + main + "}" } ?? main
                    out += over.map { "\\overset{" + write($0, inMath: true) + "}{" + inner + "}" } ?? inner
                    continue
                }
                out += takesLimits ? main.trimmedSpaces() : "{" + main + "}"
                if let over { out += "^{" + write(over, inMath: true) + "}" }
                if let under { out += "_{" + write(under, inMath: true) + "}" }
            case .operation(let symbol, let over, let under, let body, let stacked):
                set(true)
                out += symbolNames[symbol].map { "\\" + $0 } ?? symbol
                let isIntegral = symbol.first.map(Inline.integrals.contains) == true
                if stacked == isIntegral, over != nil || under != nil { out += stacked ? "\\limits" : "\\nolimits" }
                if let under { out += "_{" + write(under, inMath: true) + "}" }
                if let over { out += "^{" + write(over, inMath: true) + "}" }
                // 读回时主体到加减号或关系符为止，超出这个范围的用花括号标明
                let text = write(body, inMath: true)
                out += isBare(body, isIntegral: isIntegral) ? " " + text : "{" + text + "}"
            case .boxed(let rows, _) where rows.count == 1 && rows[0].allSatisfy(\.isMath): set(true); out += "\\boxed{" + write(rows[0], inMath: true) + "}"
            case .boxed(let rows, _): set(false); out += rows.map { write($0, inMath: false) }.joined(separator: "\\br ")
            case .table(let table): set(false); out += table.cells.flatMap(\.paragraphs).map { write($0.content, inMath: false) }.joined(separator: "\\tab ")
            // 书签在标记里没有写法，由文件格式另存
            case .figure, .bookmark: break
            case .note(let note): set(false); out += (note.isEnd ? "\\endnote{" : "\\footnote{") + note.rows.map { write($0, inMath: false) }.joined(separator: "\\br ") + "}"
            case .foreign(_, let title): set(false); out += "[" + title + "]"
            case .fence(let left, let right, let rows):
                // LaTeX 没有树状线和分类框，写成大括号
                let left = [Inline.treeMark, Inline.classMark].contains(left) ? "{" : left
                set(true)
                func delimiter(_ mark: String) -> String { mark == "〈" ? "\\langle " : mark == "〉" ? "\\rangle " : mark == "‖" ? "\\|" : mark.isEmpty ? "." : "{}".contains(mark) ? "\\" + mark : symbolNames[mark].map { "\\" + $0 + " " } ?? mark }
                if rows.count == 1 {
                    out += "\\left" + delimiter(left) + " " + write(rows[0], inMath: true) + "\\right" + delimiter(right) + " "
                } else {
                    let body = rows.map { row in
                        row.split(separator: .tab, omittingEmptySubsequences: false).map { write(Array($0), inMath: true) }.joined(separator: " & ")
                    }.joined(separator: " \\\\ ")
                    let isCases = left == "{" && right.isEmpty
                    if inline.isAligned {
                        let block = "\\begin{aligned}" + body + "\\end{aligned}"
                        out += left.isEmpty ? block : "\\left\\{" + block + "\\right. "
                        continue
                    }
                    let name = isCases ? "cases" : "matrix"
                    let block = "\\begin{\(name)}" + body + "\\end{\(name)}"
                    out += isCases || left.isEmpty && right.isEmpty ? block : "\\left" + delimiter(left) + " " + block + "\\right" + delimiter(right) + " "
                }
            }
        }
        set(inMath)
        return out
    }

    /// 求和、积分的主体不加花括号，读回来是不是同一个范围
    private func isBare(_ body: [Inline], isIntegral: Bool) -> Bool {
        guard body.count == 1, let run = body[0].run, run.mode == .math else { return false }
        return run.text.allSatisfy { $0.isLetter || $0.isNumber || isIntegral && "+-−()".contains($0) }
    }

    private static let command = try! TextPattern("\\\\[A-Za-z]+")

    /// 右方括号只在根指数里转义，别处写成 \] 会被别的软件当作公式结束。
    private func escape(_ s: String, inMath: Bool, inIndex: Bool = false) -> String {
        // 不认识的命令原样留着
        if inMath, let command = Self.command.matches(in: s, limit: 1).first?.range {
            return escape(s.part(0..<command.lowerBound), inMath: true, inIndex: inIndex) + s.part(command) + " " + escape(s.part(command.upperBound..<s.utf16.count), inMath: true, inIndex: inIndex)
        }
        return s.map { c in
            switch c {
            case "\\": inMath ? "\\backslash " : "\\\\"
            case "′" where inMath: "'"
            case "°" where inMath: "^{\\circ}"
            case "$": "\\$"
            case "]": inIndex ? "\\]" : "]"
            case "{", "}", "&", "^", "_", " ": inMath || c == "{" || c == "}" ? "\\" + String(c) : String(c)
            default: inMath ? symbolNames[String(c)].map { "\\" + $0 + " " } ?? String(c) : String(c)
            }
        }.joined()
    }
}

extension [Inline] {
    /// 合并相邻的同类文字，比较内容时不受断开方式影响。
    public var normalized: [Inline] {
        var out: [Inline] = []
        for inline in self {
            if let (s, mode, format) = inline.run {
                if s.isEmpty { continue }
                if let last = out.last?.run, last.mode == mode, last.format == format { out[out.count - 1] = .run(last.text + s, mode, format); continue }
                out.append(.run(s, mode, format))
            } else {
                var copy = inline
                for (i, group) in inline.groups.enumerated() { copy = copy.replacingGroup(i, with: group.normalized) }
                out.append(copy)
            }
        }
        return out
    }
}
