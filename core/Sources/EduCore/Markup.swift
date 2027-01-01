import CoreBase
/// 把一行标记文字转成行内内容，供 JSON 里的示例、题库、收藏、公式模板使用。
///
/// `$...$` 内为数学。支持 \frac{}{} \sqrt[]{} ^{} _{} \cases{甲;乙} \abs{} \vec{} \line{} \arc{}
/// \paren{} \interval{[}{)}{} \slot \tab \br \opt \blank{8}，以及 symbols.json 里登记的符号名。
/// 同时认标准写法，范围包住 GeoSketch 的标注（GeoKernel/LatexToTypst.swift），两边的公式可以互相复制：
/// \left…\right、cases / matrix / aligned 一类环境、\sum \int \lim 的上下限、\overset、\underbrace、\mathbf、\text 等。
/// 不认识的命令留下原文，用 unknownCommands 可以列出来。
/// 写回时用标准写法，见 MarkupWriter.swift。
public struct Markup {
    public var symbols: [String: String] { didSet { symbolNames = Self.names(symbols) } }
    /// 由符号反查名称。只收标准 LaTeX 里有的名字，其余符号写回时用原字符
    private(set) var symbolNames: [String: String]
    private static let readOnlyNames: Set<String> = ["deg", "degree", "empty", "and", "or", "lt", "gt", "implies", "iff", "impliedby", "Longrightarrow", "Longleftrightarrow", "longrightarrow", "longleftrightarrow",
                                                     "dagger", "ddagger", "leqslant", "geqslant", "rightarrow", "gets", "bigtriangleup", "Box", "subsetneqq", "supsetneqq", "owns", "vartriangle"]
    private static func names(_ symbols: [String: String]) -> [String: String] {
        Dictionary(symbols.filter { !readOnlyNames.contains($0.key) }.map { ($0.value, $0.key) }, uniquingKeysWith: { min($0, $1) })
    }
    public var functions: Set<String> = ["sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
                                         "log", "ln", "lg", "exp", "lim", "max", "min", "sup", "inf", "det", "gcd", "mod", "dim", "ker", "arg", "arccot"]
    /// 下标写在正下方的函数
    static let limitNames: Set<String> = ["lim", "max", "min", "sup", "inf", "gcd", "det", "Pr"]

    /// 只读不写的名字，来自 latex.json
    public struct More: Decodable, Sendable {
        public var symbols: [String: String] = [:], functions: Set<String> = [], colors: [String: String] = [:]
        public init() {}
    }
    public var more = More()
    private func symbol(_ name: String) -> String? { symbols[name] ?? more.symbols[name] }

    public init(symbols: [String: String] = [:]) {
        self.symbols = symbols
        symbolNames = Self.names(symbols)
    }

    public func parse(_ source: String, mode: TextMode = .normal) -> [Inline] {
        var parser = Parser(chars: Array(source), markup: self, mode: mode)
        return parser.sequence(until: nil)
    }

    /// 主体还空着的求和、积分，把后面跟着的一项归进去。
    static func attachingBodies(_ list: [Inline]) -> [Inline] { Parser.filled(list) }

    /// 解析后仍是原文的命令，例如 ["foo"]。
    public static func unknownCommands(in content: [Inline]) -> [String] {
        var out: [String] = []
        for inline in content {
            if let (text, mode, _) = inline.run, mode == .math {
                for part in text.split(separator: "\\", omittingEmptySubsequences: false).dropFirst() {
                    let name = String(part.prefix { $0.isASCII && $0.isLetter })
                    if !name.isEmpty, !out.contains(name) { out.append(name) }
                }
            }
            for name in inline.groups.flatMap({ unknownCommands(in: $0) }) where !out.contains(name) { out.append(name) }
        }
        return out
    }

    private struct Parser {
        let chars: [Character]
        let markup: Markup
        var mode: TextMode
        var i = 0
        /// 当前公式由 $$ 或 \[ 开始，要用对应的写法结束
        var display: Character?

        mutating func sequence(until end: Character?) -> [Inline] {
            var out: [Inline] = []
            var buffer = ""
            func flushed(_ buffer: inout String, _ mode: TextMode) -> [Inline] {
                defer { buffer = "" }
                return buffer.isEmpty ? [] : [.text(buffer, mode)]
            }
            while i < chars.count {
                let c = chars[i]
                if c == end { i += 1; break }
                switch c {
                case "$":
                    out += flushed(&buffer, mode)
                    let isDouble = i + 1 < chars.count && chars[i + 1] == "$" && (mode == .normal || display == "$")
                    display = isDouble && mode == .normal ? "$" : nil
                    mode = mode == .math ? .normal : .math
                    i += isDouble ? 2 : 1
                case "\\":
                    i += 1
                    let name = word()
                    if name == "(" || name == "[" {
                        out += flushed(&buffer, mode)
                        mode = .math
                        display = name == "[" ? "[" : nil
                    } else if name == ")" || name == "]" && display == "[" {
                        out += flushed(&buffer, mode)
                        mode = .normal
                        display = nil
                    } else if let symbol = markup.symbol(name), !(mode == .math && startsOperation(symbol)) {
                        buffer += symbol
                    } else if name == "\\", mode == .normal {
                        buffer += "\\"
                    } else {
                        out += flushed(&buffer, mode)
                        out += command(name)
                    }
                case "&" where mode == .math:
                    out += flushed(&buffer, mode)
                    out.append(.tab)
                    i += 1
                case "^", "_":
                    guard mode == .math else { fallthrough }
                    let script = script()
                    // 角度的 ^\circ 就是度数符号
                    if script == .script(sup: [.text("∘", .math)], sub: nil) { buffer += "°"; continue }
                    // f^{\prime} 和 f' 一样
                    if case .script(let sup?, nil) = script, sup.count == 1, let s = sup[0].run?.text, s.allSatisfy({ $0 == "′" }) { buffer += s; continue }
                    out += flushed(&buffer, mode)
                    out.append(script)
                case "{" where mode == .math:
                    out += flushed(&buffer, mode)
                    out += group()
                case "'" where mode == .math:
                    buffer += "′"
                    i += 1
                case "~" where mode == .math:
                    buffer += "\u{A0}"
                    i += 1
                default:
                    // 数学里的空格只用来分隔命令
                    if !(c == " " && mode == .math) { buffer.append(c) }
                    i += 1
                }
            }
            return Self.filled(out + flushed(&buffer, mode))
        }

        /// 求和、积分后面跟着的一项归到它的主体里：积分到关系符为止，其余到加减号为止（自定规则，加花括号可以明确范围；积分遇到 dx 也结束）。
        fileprivate static func filled(_ list: [Inline]) -> [Inline] {
            var list = list
            for n in list.indices.reversed() {
                guard case .operation(let symbol, let over, let under, let body, let stacked) = list[n], body.isEmpty else { continue }
                let isIntegral = symbol.first.map(Inline.integrals.contains) == true, stops = Inline.relations.union(",;，。；、")
                var taken: [Inline] = [], rest = Array(list[(n + 1)...]), depth = 0
                while let next = rest.first {
                    guard next != .tab, next != .softBreak else { break }
                    guard let (text, mode, format) = next.run else { taken.append(next); rest.removeFirst(); continue }
                    guard mode == .math else { break }
                    let end = text.indices.first { k in
                        let c = text[k]
                        if "([".contains(c) { depth += 1 } else if ")]".contains(c) { depth -= 1 }
                        if depth < 0 || depth == 0 && stops.contains(c) { return true }
                        guard depth == 0, "+-−±∓".contains(c) else { return false }
                        // 积分到 dx 才算完；其余的，开头的正负号属于这一项
                        let before = (taken.map(\.plainText).joined() + text[..<k]).suffix(2)
                        return isIntegral ? before.count == 2 && before.first == "d" : !before.isEmpty
                    }
                    rest.removeFirst()
                    let head = String(text[..<(end ?? text.endIndex)])
                    if !head.isEmpty { taken.append(.run(head, mode, format)) }
                    if let end { rest.insert(.run(String(text[end...]), mode, format), at: 0); break }
                }
                list = Array(list[..<n]) + [.operation(symbol, over: over, under: under, body: taken.isEmpty ? [.slot] : taken, stacked: stacked)] + rest
            }
            return list
        }

        /// 大符号带上下限时是一个整体；积分号总是。
        private func startsOperation(_ symbol: String) -> Bool {
            guard let c = symbol.first, symbol.count == 1, Inline.bigOperators.contains(c) else { return false }
            var k = i
            while k < chars.count, chars[k] == " " { k += 1 }
            guard k < chars.count else { return false }
            return Inline.integrals.contains(c) || "^_".contains(chars[k]) || ["\\limits", "\\nolimits"].contains { String(chars[k...].prefix($0.count)) == $0 }
        }

        /// 上下限写在正上正下还是右边：\limits、\nolimits 说了算，没写时用 usual。
        private mutating func ends(stacked usual: Bool) -> (sup: [Inline]?, sub: [Inline]?, stacked: Bool) {
            var stacked = usual
            while i < chars.count {
                if chars[i] == " " { i += 1; continue }
                let isLimits = String(chars[i...].prefix(7)) == "\\limits"
                guard isLimits || String(chars[i...].prefix(9)) == "\\nolimits" else { break }
                stacked = isLimits
                i += isLimits ? 7 : 9
            }
            guard case .script(let sup, let sub) = script() else { return (nil, nil, stacked) }
            return (sup, sub, stacked)
        }

        mutating func word() -> String {
            var name = ""
            while i < chars.count, chars[i].isLetter, chars[i].isASCII { name.append(chars[i]); i += 1 }
            if name.isEmpty, i < chars.count { name = String(chars[i]); i += 1 }
            else if i < chars.count, chars[i] == " " { i += 1 }
            return name
        }

        /// 花括号里的一组；没有花括号时取一个字符。
        mutating func group() -> [Inline] {
            while i < chars.count, chars[i] == " " { i += 1 }
            guard i < chars.count else { return [] }
            if chars[i] == "{" {
                i += 1
                let saved = mode
                defer { mode = saved }
                return sequence(until: "}")
            }
            if chars[i] == "\\" {
                i += 1
                let name = word()
                return markup.symbol(name).map { [.text($0, mode)] } ?? command(name)
            }
            defer { i += 1 }
            return [.text(String(chars[i]), mode)]
        }

        mutating func rawGroup() -> String {
            guard i < chars.count, chars[i] == "{" else { return "" }
            var depth = 0, out = ""
            while i < chars.count {
                let c = chars[i]
                i += 1
                // 转义的花括号按原字符处理，例如 \\interval{\\{}{\\}}{...}
                if c == "\\", i < chars.count, "{}".contains(chars[i]) {
                    if depth == 1, i + 1 < chars.count, chars[i + 1] == "}" { out.append(chars[i]) } else { out += "\\" + String(chars[i]) }
                    i += 1
                    continue
                }
                if c == "{" { depth += 1; if depth == 1 { continue } }
                if c == "}" { depth -= 1; if depth == 0 { break } }
                out.append(c)
            }
            return out
        }

        /// 从当前位置取到配对的结束命令之前，跳过结束命令本身。
        mutating func raw(open: String, close: String) -> String {
            var depth = 1, out = ""
            while i < chars.count {
                guard chars[i] == "\\" else { out.append(chars[i]); i += 1; continue }
                var j = i + 1
                while j < chars.count, chars[j].isLetter, chars[j].isASCII { j += 1 }
                let name = String(chars[(i + 1)..<j])
                if name.isEmpty { j = min(j + 1, chars.count) }
                if name == open { depth += 1 } else if name == close { depth -= 1 }
                if depth == 0 { i = j; return out }
                out += String(chars[i..<j])
                i = j
            }
            return out
        }

        /// \left 和 \right 后面的界符，句点表示没有。
        mutating func delimiter() -> String {
            guard i < chars.count else { return "" }
            if chars[i] == "\\" {
                i += 1
                let name = word()
                // 公式里的尖括号和 .wsd 用同一对字符
                return ["langle": "〈", "rangle": "〉"][name] ?? markup.symbol(name) ?? Self.delimiters[name] ?? (name.count == 1 ? name : "")
            }
            defer { i += 1 }
            return [".": "", "<": "〈", ">": "〉", "⟨": "〈", "⟩": "〉"][chars[i]] ?? String(chars[i])
        }
        private static let delimiters = ["lvert": "|", "rvert": "|", "vert": "|", "lbrace": "{", "rbrace": "}", "lbrack": "[", "rbrack": "]", "Vert": "‖", "lVert": "‖", "rVert": "‖", "|": "‖",
                                         "lparen": "(", "rparen": ")"]

        /// 多行环境的内容按 \\ 分行，里层环境和花括号里的不算。
        func splitRows(_ body: String) -> [[Inline]] {
            let text = Array(body)
            var rows = [""], depth = 0, k = 0
            while k < text.count {
                if text[k] == "\\", k + 1 < text.count {
                    let rest = String(text[k...].prefix(6))
                    if text[k + 1] == "\\", depth == 0 {
                        rows.append("")
                        k += 2
                        if k < text.count, text[k] == "*" { k += 1 }
                        // \\[4pt] 里的行距不要
                        let next = String(text[k...].prefix(12))
                        if let size = Self.rowGap.matches(in: next, limit: 1).first { k += next.part(size.range).count }
                        continue
                    }
                    if rest.hasPrefix("\\begin") { depth += 1 } else if rest.hasPrefix("\\end") { depth -= 1 }
                    rows[rows.count - 1] += String(text[k...(k + 1)])
                    k += 2
                    continue
                }
                if text[k] == "{" { depth += 1 } else if text[k] == "}" { depth -= 1 }
                rows[rows.count - 1].append(text[k])
                k += 1
            }
            if rows.count > 1, rows.last!.allSatisfy(\.isWhitespace) { rows.removeLast() }
            return rows.map { row in
                let content = markup.parse(row, mode: .math)
                return content.isEmpty ? [.slot] : content
            }
        }

        private static let rowGap = try! TextPattern("^\\s*\\[\\s*-?[0-9.]+\\s*(pt|em|ex|mm|cm|in)\\s*\\]"), eqnarrayGap = try! TextPattern("&\\s*(=|\\\\[a-z]+)\\s*&")

        mutating func environment() -> [Inline] {
            var name = rawGroup()
            if name.hasSuffix("*") { name.removeLast() }
            var body = raw(open: "begin", close: "end")
            _ = rawGroup()
            if ["equation", "displaymath", "math"].contains(name) { return markup.parse(body.trimmed(), mode: .math) }
            if name == "eqnarray" { body = Self.eqnarrayGap.replacing(in: body) { "&" + $0[1]! + " " } }
            if ["array", "alignat", "alignedat"].contains(name), body.hasPrefix("{"), let end = body.firstIndex(of: "}") { body = String(body[body.index(after: end)...]) }
            let plain = ["matrix", "smallmatrix", "array", "aligned", "align", "alignat", "alignedat", "gathered", "gather", "split", "eqnarray", "multline"]
            let sides: [String: (String, String)] = ["cases": ("{", ""), "dcases": ("{", ""), "rcases": ("", "}"), "pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"), "vmatrix": ("|", "|"), "Vmatrix": ("‖", "‖")]
                .merging(plain.map { ($0, ("", "")) }) { $1 }
            guard let (left, right) = sides[name] else { return [.text("\\begin{\(name)}\(body)\\end{\(name)}", mode)] }
            return [.fence(left: left, right: right, rows: splitRows(body))]
        }

        mutating func rows() -> [[Inline]] {
            rawGroup().split(separator: ";", omittingEmptySubsequences: false)
                .map { markup.parse(String($0), mode: .math) }
        }

        mutating func script() -> Inline {
            var sup: [Inline]?, sub: [Inline]?
            while i < chars.count {
                var k = i
                while k < chars.count, chars[k] == " " { k += 1 }
                guard k < chars.count else { break }
                if chars[k] == "^", sup == nil { i = k + 1; sup = group() }
                else if chars[k] == "_", sub == nil { i = k + 1; sub = group() }
                else { break }
            }
            return .script(sup: sup, sub: sub)
        }

        /// 可以在上面和下面加字的主体，后面跟着上下标时一起收进来
        private mutating func limited(_ base: [Inline]) -> [Inline] {
            let (over, under, _) = ends(stacked: true)
            return over == nil && under == nil ? base : [.limits(base: base, over: over, under: under, stacked: true)]
        }

        private static func isLimit(_ name: String) -> Bool { Markup.limitNames.contains(name) }

        private mutating func optional() -> [Inline]? {
            guard i < chars.count, chars[i] == "[" else { return nil }
            i += 1
            return sequence(until: "]")
        }

        private mutating func styled(_ change: (inout TextFormat) -> Void) -> [Inline] { group().formatted { format, _ in change(&format) } }

        private static let sets: [Character: String] = ["R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ"]

        mutating func command(_ name: String) -> [Inline] {
            if let symbol = markup.symbol(name), startsOperation(symbol) {
                let (over, under, stacked) = ends(stacked: !Inline.integrals.contains(symbol.first!))
                while i < chars.count, chars[i] == " " { i += 1 }
                // 主体加了花括号时范围就是它，否则由 filled 往后找
                return [.operation(symbol, over: over, under: under, body: i < chars.count && chars[i] == "{" ? group() : [], stacked: stacked)]
            }
            switch name {
            case "left":
                let left = delimiter(), body = raw(open: "left", close: "right"), right = delimiter()
                let inner = markup.parse(body, mode: .math)
                if case .fence("", "", let rows)? = inner.first, inner.count == 1 { return [.fence(left: left, right: right, rows: rows)] }
                return [.fence(left: left, right: right, rows: [inner.isEmpty ? [.slot] : inner])]
            case "begin": return environment()
            case "text", "textrm", "textbf", "textit", "textup", "textsf", "texttt", "mbox", "hbox":
                let saved = mode
                mode = .normal
                defer { mode = saved }
                return name == "textbf" ? styled { $0.bold = true } : name == "textit" ? styled { $0.italic = true } : group()
            case "mathrm", "operatorname":
                // 直立的词按函数名处理，单个字母（如微分的 d）只改成直立
                if i < chars.count, chars[i] == "*" { i += 1 }
                let start = i, word = rawGroup()
                if word.count > 1 || name == "operatorname", !word.isEmpty, word.allSatisfy({ $0.isASCII && $0.isLetter }) { return Self.isLimit(word) ? limited([.function(word)]) : [.function(word)] }
                i = start
                return styled { $0.italic = false }
            case "mathbf": return styled { ($0.bold, $0.italic) = (true, false) }
            case "boldsymbol", "bm", "pmb": return styled { $0.bold = true }
            // 这几种字体没有对应的外观，只取内容
            case "mathit", "mathsf", "mathcal", "mathscr", "mathfrak", "mathnormal", "textcolor", "color", "phantom", "mathop", "mathbin", "mathrel", "mathstrut", "smash":
                if name == "textcolor" {
                    let color = rawGroup().trimmedSpaces()
                    if let hex = markup.more.colors[color.lowercased()] { return styled { $0.color = hex } }
                } else if name == "color" { _ = rawGroup() }
                if name == "phantom" { _ = rawGroup(); return [.text("\u{2003}", mode)] }
                return name == "color" || name == "mathstrut" ? [] : name == "mathop" ? limited(group()) : group()
            case "mathbb": return [.text(rawGroup().map { Self.sets[$0] ?? String($0) }.joined(), mode)]
            // 讲义里常自定义的简写
            case "R", "N", "Z", "Q": return [.text(Self.sets[name.first!]!, .math)]
            case "binom": let a = group(); return [.fence(left: "(", right: ")", rows: [a, group()])]
            // 只影响字号和间距的命令，排版自己决定
            case "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr", "bigm", "Bigm", "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle",
                 "limits", "nolimits", "right", "!", "hline", "notag", "nonumber", "centering", "allowbreak": return []
            case "end", "label", "hspace", "vspace", "kern": _ = rawGroup(); return []
            case "tag": return [.text("\u{2003}(", mode)] + group() + [.text(")", mode)]
            case "middle": return [.text(delimiter(), mode)]
            case "\\", "newline", "cr": return mode == .math ? [.softBreak] : [.text("\\", mode)]
            case "backslash": return [.text("\\", mode)]
            case "not":
                while i < chars.count, chars[i] == " " { i += 1 }
                let base = group()
                guard base.count == 1, let s = base[0].run?.text, s.count == 1 else { return base }
                let struck = struckThrough(s)
                return [.text(struck, mode)]
            case "pmod": return [.text("(", mode), .function("mod")] + group() + [.text(")", mode)]
            case "bmod": return [.function("mod")]
            case "overset", "stackrel":
                let over = group()
                // 弧 AB 常写成 \overset{\frown}{AB}
                if over == [.text("⌢", .math)] { return [.accent(.arc, group())] }
                return [.limits(base: group(), over: over, under: nil, stacked: true)]
            case "underset": let under = group(); return [.limits(base: group(), over: nil, under: under, stacked: true)]
            case "xrightarrow", "xleftarrow", "xleftrightarrow", "xlongequal", "xRightarrow":
                let mark = ["xrightarrow": "→", "xleftarrow": "←", "xleftrightarrow": "↔", "xlongequal": "=", "xRightarrow": "⇒"][name]!, under = optional(), over = group()
                return [.limits(base: [.text(mark, .math)], over: over.isEmpty ? nil : over, under: under, stacked: true)]
            case "substack": return [.fence(left: "", right: "", rows: splitRows(rawGroup()))]
            case "boxed", "fbox":
                let saved = mode
                if name == "fbox" { mode = .normal }
                defer { mode = saved }
                return [.boxed([group()])]
            case "footnote", "endnote":
                let saved = mode
                mode = .normal
                defer { mode = saved }
                return [.note(Note(isEnd: name == "endnote", rows: group().split(separator: .softBreak, omittingEmptySubsequences: false).map(Array.init)))]
            case "frac", "dfrac", "cfrac": let a = group(); return [.fraction(a, group())]
            case "tfrac": let a = group(); return [.fraction(a, group(), FractionStyle(scale: .small))]
            case "sqrt":
                let index = optional()
                return [.root(index: index, body: group())]
            case "cases": return [.fence(left: "{", right: "", rows: rows())]
            case "abs": return [.fence(left: "|", right: "|", rows: [group()])]
            case "paren": return [.fence(left: "(", right: ")", rows: [group()])]
            case "interval":
                let l = rawGroup(), r = rawGroup()
                return [.fence(left: l, right: r, rows: [group()])]
            case "vec", "vecbox", "overrightarrow", "vv": return [.accent(.arrow, group())]
            case "line", "linebox", "overline", "bar": return [.accent(.bar, group())]
            case "arc", "arcbox", "overparen", "wideparen", "overarc": return [.accent(.arc, group())]
            case "hat", "widehat": return [.accent(.hat, group())]
            case "tilde", "widetilde": return [.accent(.tilde, group())]
            case "dot": return [.accent(.dot, group())]
            case "ddot": return [.accent(.doubleDot, group())]
            case "dddot": return [.accent(.tripleDot, group())]
            case "acute": return [.accent(.acute, group())]
            case "grave": return [.accent(.grave, group())]
            case "breve": return [.accent(.breve, group())]
            case "check", "widecheck": return [.accent(.check, group())]
            case "mathring": return [.accent(.ring, group())]
            case "underrightarrow": return [.accent(.underArrow, group())]
            case "underleftarrow": return [.accent(.underLeftArrow, group())]
            case "underleftrightarrow": return [.accent(.underDoubleArrow, group())]
            // 微分号，直立
            case "diff": return [.run("d", .math, { var f = TextFormat(); f.italic = false; return f }())]
            case "overleftarrow": return [.accent(.leftArrow, group())]
            case "overleftrightarrow": return [.accent(.doubleArrow, group())]
            case "underline", "underbar": return mode == .math ? [.accent(.underBar, group())] : styled { $0.underline = true }
            case "overbrace": return limited([.accent(.overBrace, group())])
            case "underbrace": return limited([.accent(.underBrace, group())])
            case "ce": return markup.chemistry(rawGroup())
            case "slot": return [.slot]
            case "tab": return [.tab]
            case "br": return [.softBreak]
            case "opt": return [.option]
            case "blank": return [.blank(Double(rawGroup()) ?? 6)]
            case "limsup", "liminf": return limited([.function(name)])
            case _ where markup.functions.contains(name) || markup.more.functions.contains(name): return Self.isLimit(name) ? limited([.function(name)]) : [.function(name)]
            case _ where Self.delimiters[name] != nil: return [.text(Self.delimiters[name]!, mode)]
            default: return [.text(name.count == 1 ? name : "\\" + name, mode)]
            }
        }
    }
}

// MARK: 化学式

extension Markup {
    /// \ce{} 里的写法：元素直立，元素和右括号后面的数字是下标，^2+ 和末尾的 +、- 是电荷，-> 是箭头，单独的 ^ 和 v 是气体、沉淀。
    /// 够中学用；键、同位素左上角标这些不认，照原样写出来
    func chemistry(_ source: String) -> [Inline] {
        let arrows = [("<=>", "⇌"), ("<->", "↔"), ("->", "→"), ("<-", "←"), ("=", "=")]
        var out: [Inline] = []
        func put(_ text: String) { var f = TextFormat(); f.italic = false; out.append(.run(text, .math, f)) }
        func raised(_ text: String) -> [Inline] { var f = TextFormat(); f.italic = false; return [.run(text.swapping("-", for: "−"), .math, f)] }
        for word in source.split(separator: " ").map(String.init) {
            if let arrow = arrows.first(where: { word.hasPrefix($0.0) }) {
                // 箭头上下的条件写在方括号里
                let ends = word.dropFirst(arrow.0.count).split(separator: "[").map { chemistry(String($0.filter { $0 != "]" })) }
                let mark = Inline.text(arrow.1, .math)
                out.append(ends.isEmpty ? mark : .limits(base: [mark], over: ends[0], under: ends.count > 1 ? ends[1] : nil, stacked: true))
                continue
            }
            if word == "^" || word == "v" { put(word == "^" ? "↑" : "↓"); continue }
            if word == "+" { put("+"); continue }
            let s = Array(word)
            var i = 0, canCount = false
            while i < s.count {
                if s[i] == "^" || s[i] == "_" {
                    let isUp = s[i] == "^"
                    var text = ""
                    i += 1
                    if i < s.count, s[i] == "{" { i += 1; while i < s.count, s[i] != "}" { text.append(s[i]); i += 1 }; i += 1 } else { while i < s.count, s[i].isNumber || "+-".contains(s[i]) { text.append(s[i]); i += 1 } }
                    out.append(.script(sup: isUp ? raised(text) : nil, sub: isUp ? nil : raised(text)))
                } else if s[i].isNumber, canCount {
                    var text = ""
                    while i < s.count, s[i].isNumber { text.append(s[i]); i += 1 }
                    out.append(.script(sup: nil, sub: raised(text)))
                } else if canCount, "+-".contains(s[i]), i == s.count - 1 { out.append(.script(sup: raised(String(s[i])), sub: nil)); i += 1 }
                else { canCount = s[i].isLetter || ")]".contains(s[i]); put(s[i] == "*" ? "·" : String(s[i])); i += 1 }
            }
        }
        return out.normalized
    }
}
