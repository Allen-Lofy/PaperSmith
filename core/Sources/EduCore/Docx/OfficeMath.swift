import CoreBase
/// 把公式写成 Word 自己的公式（OMML），在 Word 里可以继续编辑。
struct OfficeMath {
    /// 数学字体、字号、颜色等，写进每个字和每个结构
    let look: (TextFormat, _ isPlain: Bool, _ scale: Double) -> String
    var style: ParagraphStyle
    var edition: Edition
    /// 行内分式里的字要放大多少
    var fractionScale: Double
    var scale = 1.0

    /// 一个字符，或一个完整的结构
    private enum Item {
        case char(Character, TextMode, TextFormat)
        case whole(String)
        /// sin、lim 等，后面跟着它作用的内容
        case function(String)
        /// 多行公式的对齐点
        case align
    }

    // MARK: 横向列表

    func convert(_ content: [Inline], display: Bool = true) -> String { write(items(content, display)) }

    private func items(_ content: [Inline], _ display: Bool) -> [Item] {
        var out: [Item] = [], n = 0
        while n < content.count {
            defer { n += 1 }
            switch content[n] {
            case .text(let s, let mode): out += s.map { .char($0, mode, TextFormat()) }
            case .styled(let s, let mode, let format): out += s.map { .char($0, mode, format) }
            case .function(let name): out.append(.function(run(name, sty: "p")))
            case .script(var sup, var sub):
                // 分开写的上标和下标合成一个
                if n + 1 < content.count, case .script(let sup2, let sub2) = content[n + 1], sup == nil ? sup2 != nil && sub2 == nil : sub == nil && sub2 != nil && sup2 == nil {
                    sup = sup ?? sup2
                    sub = sub ?? sub2
                    n += 1
                }
                // 底是紧挨着的一个字符或结构，数字取整个数
                var base = "", isFunction = false
                switch out.last {
                case .whole(let xml): base = xml; out.removeLast()
                case .function(let xml): base = xml; isFunction = true; out.removeLast()
                case .char(let c, _, _):
                    var start = out.count - 1
                    if c.isASCII, c.isNumber {
                        while start > 0, case .char(let d, _, _) = out[start - 1], d.isASCII, d.isNumber || d == "." { start -= 1 }
                    }
                    base = write(Array(out[start...]))
                    out.removeSubrange(start...)
                case .align, nil: break
                }
                let xml = scripted(base, sup, sub)
                out.append(isFunction ? .function(xml) : .whole(xml))
            case .limits(let base, let over, let under, let stacked):
                // 极限的主体是 lim、max 这类词时，后面的内容归它管
                let isFunction = base.contains { if case .function = $0 { true } else { false } }
                var xml = convert(base, display: false)
                if stacked {
                    if let under { xml = Xml.tag("m:limLow", [:], Xml.tag("m:e", [:], xml) + Xml.tag("m:lim", [:], convert(under, display: false))) }
                    if let over { xml = Xml.tag("m:limUpp", [:], Xml.tag("m:e", [:], xml) + Xml.tag("m:lim", [:], convert(over, display: false))) }
                } else { xml = scripted(xml, over, under) }
                out.append(isFunction ? .function(xml) : .whole(xml))
            case .tab: out.append(.char("\u{2003}", .math, TextFormat()))
            case .softBreak: out.append(.char(" ", .math, TextFormat()))
            default: out.append(.whole(structure(content[n], display)))
            }
        }
        return out
    }

    private func scripted(_ base: String, _ sup: [Inline]?, _ sub: [Inline]?) -> String {
        let e = Xml.tag("m:e", [:], base)
        let low = sub.map { Xml.tag("m:sub", [:], convert($0, display: false)) }, high = sup.map { Xml.tag("m:sup", [:], convert($0, display: false)) }
        return switch (low, high) {
        case (let low?, let high?): Xml.tag("m:sSubSup", [:], e + low + high)
        case (let low?, nil): Xml.tag("m:sSub", [:], e + low)
        case (nil, let high?): Xml.tag("m:sSup", [:], e + high)
        case (nil, nil): base
        }
    }

    private func write(_ items: [Item]) -> String {
        var out = "", text = "", mode = TextMode.math, format = TextFormat(), sty: String?, isCJK = false
        func flush() {
            if !text.isEmpty { out += run(text, sty: mode == .math && !isCJK ? sty ?? "i" : nil, format: format) }
            (text, sty) = ("", nil)
        }
        var n = 0
        while n < items.count {
            switch items[n] {
            case .whole(let xml): flush(); out += xml
            case .align: flush(); out += Xml.tag("m:r", [:], Xml.tag("m:t", [:], "&amp;"))
            case .function(let name):
                flush()
                // 函数作用到下一个运算符、关系符、标点或另一个函数为止；括号里的不算
                var end = n + 1, depth = 0
                scan: while end < items.count {
                    switch items[end] {
                    case .align: break scan
                    case .function where depth == 0 && end > n + 1: break scan
                    case .char(let c, let mode, _):
                        if "([{（".contains(c) { depth += 1 }
                        if ")]}）".contains(c) { depth -= 1 }
                        if depth < 0 || mode != .math && c.unicodeScalars.first!.isCJK { break scan }
                        if depth == 0, Inline.relations.contains(c) || ",;，；。、：:|".contains(c) || (end > n + 1 || c == "+") && "+-−±∓×÷·/".contains(c) { break scan }
                    default: break
                    }
                    end += 1
                }
                let inner = write(Array(items[(n + 1)..<end]))
                out += inner.isEmpty ? name : Xml.tag("m:func", [:], Xml.tag("m:fName", [:], name) + Xml.tag("m:e", [:], inner))
                n = end - 1
            case .char(let c, let m, let f):
                let cjk = c.unicodeScalars.first!.isCJK && c != "…", own = self.sty(of: c, f)
                if !text.isEmpty, m != mode || f != format || cjk != isCJK || own != nil && sty != nil && own != sty { flush() }
                (mode, format, isCJK, sty) = (m, f, cjk, sty ?? own)
                // 斜的平行号不是每台电脑的公式字体都有，Word 里用通用的那个
                text.append(m == .math && c == "-" ? "−" : c == "⫽" ? "∥" : c)
            }
            n += 1
        }
        flush()
        return out
    }

    /// 字母的字形；数字和符号跟着旁边的走，返回 nil。
    private func sty(of c: Character, _ format: TextFormat) -> String? {
        let bold = format.bold ?? style.bold
        guard c.isLetter, c != "∅" else { return bold ? "b" : nil }
        let isCapitalGreek = (0x391...0x3A9).contains(c.unicodeScalars.first!.value)
        let upright = format.italic.map { !$0 } ?? isCapitalGreek
        return bold ? (upright ? "b" : "bi") : upright ? "p" : "i"
    }

    /// sty 为 nil 时是普通文字，不按公式排
    private func run(_ text: String, sty: String?, format: TextFormat = TextFormat()) -> String {
        // 斜体是默认的，不用写；数字和符号本来就是直立的
        let kind = sty.map { $0 == "i" ? "" : Xml.tag("m:rPr", [:], Xml.value("m:sty", style.bold && $0 == "p" ? "b" : $0)) } ?? Xml.tag("m:rPr", [:], Xml.tag("m:nor"))
        return Xml.tag("m:r", [:], kind + look(format, sty == nil, scale) + Xml.tag("m:t", ["xml:space": "preserve"], Xml.escape(text)))
    }

    // MARK: 结构

    private func structure(_ inline: Inline, _ display: Bool) -> String {
        func e(_ content: [Inline], _ name: String = "m:e") -> String { Xml.tag(name, [:], convert(content, display: display)) }
        let control = Xml.tag("m:ctrlPr", [:], look(TextFormat(), false, scale))
        func properties(_ name: String, _ inner: String = "") -> String { Xml.tag(name, [:], inner + control) }

        switch inline {
        case .fraction(let a, let b, let style):
            // Word 会把行内分式缩小，而且不理会 m:argSz，只能把里面的字号调大，和本软件的显示一致
            var inner = self
            if display, style?.scale != .small, style?.scale != .compact { inner.scale *= fractionScale }
            let typeVal: String? = switch style?.kind {
            case .beveled: "skw"
            case .slash: "lin"
            default: style?.isBarless == true ? "noBar" : nil
            }
            let typeTag = typeVal.map { Xml.value("m:type", $0) } ?? ""
            func part(_ name: String, _ content: [Inline]) -> String { Xml.tag(name, [:], inner.convert(content, display: false)) }
            return Xml.tag("m:f", [:], properties("m:fPr", typeTag) + part("m:num", a) + part("m:den", b))
        case .root(let index, let body):
            return Xml.tag("m:rad", [:], properties("m:radPr", index == nil ? Xml.value("m:degHide", 1) : "") + Xml.tag("m:deg", [:], index.map { convert($0, display: false) } ?? "") + e(body))
        case .fence(let left, let right, let rows):
            // 中文书名号形状相近，但 Word 不会拉高它；树状线 Word 没有，写成大括号
            let known = ["〈": "⟨", "〉": "⟩", Inline.treeMark: "{", Inline.classMark: "{"], (left, right) = (known[left] ?? left, known[right] ?? right)
            let inner = lines(rows, isAligned: inline.isAligned, isCentered: inline.isMatrix || !right.isEmpty, display)
            guard !left.isEmpty || !right.isEmpty else { return inner }
            return Xml.tag("m:d", [:], properties("m:dPr", Xml.value("m:begChr", left) + Xml.value("m:endChr", right)) + Xml.tag("m:e", [:], inner))
        case .accent(let kind, let body): return accent(kind, body, display, control)
        case .operation(let symbol, let over, let under, let body, let stacked):
            guard symbol.count == 1, Inline.bigOperators.contains(symbol.first!) else {
                let base: [Inline] = [.limits(base: [.function(symbol)], over: over, under: under, stacked: stacked)]
                return convert(base + body, display: display)
            }
            let options = Xml.value("m:chr", symbol) + Xml.value("m:limLoc", stacked ? "undOvr" : "subSup") + (under == nil ? Xml.value("m:subHide", 1) : "") + (over == nil ? Xml.value("m:supHide", 1) : "")
            func limit(_ name: String, _ content: [Inline]?) -> String { Xml.tag(name, [:], content.map { convert($0, display: false) } ?? "") }
            return Xml.tag("m:nary", [:], properties("m:naryPr", options) + limit("m:sub", under) + limit("m:sup", over) + e(body))
        case .boxed(let rows, _): return Xml.tag("m:borderBox", [:], properties("m:borderBoxPr") + Xml.tag("m:e", [:], lines(rows, isAligned: false, isCentered: false, display)))
        // 空槽在 Word 里也是一个可以点进去填的虚框；单独出现时不留东西
        case .slot: return ""
        case .blank(let width): return under([.text(Self.spaces(width), .math)], control)
        case .fill(let width, let answer):
            let isBlank = edition.hidesAnswers || answer.isPlaceholder
            let side = Inline.text(Self.spaces(max((width - Double(answer.map(\.plainText).joined().count) * 0.6) / 2, 0.5)), .math)
            return under(isBlank ? [.text(Self.spaces(width), .math)] : [side] + answer + [side], control)
        case .choice(let answer): return run("（" + (edition.hidesAnswers || answer.isEmpty ? "\u{3000}" : answer) + "）", sty: nil)
        default: return run(inline.plainText, sty: nil)
        }
    }

    private func under(_ content: [Inline], _ control: String) -> String {
        Xml.tag("m:bar", [:], Xml.tag("m:barPr", [:], Xml.value("m:pos", "bot") + control) + Xml.tag("m:e", [:], convert(content)))
    }

    static func spaces(_ width: Double) -> String {
        String(repeating: "\u{3000}", count: Int(width)) + (width - width.rounded(.down) >= 0.25 ? "\u{2002}" : "")
    }

    /// 多行：等号对齐的写成公式组，有列的写成矩阵。
    private func lines(_ rows: [[Inline]], isAligned: Bool, isCentered: Bool, _ display: Bool) -> String {
        let cells = rows.map { $0.split(separator: .tab, omittingEmptySubsequences: false).map(Array.init) }
        let columns = cells.map(\.count).max() ?? 1, control = Xml.tag("m:ctrlPr", [:], look(TextFormat(), false, scale))
        if rows.count == 1, columns == 1 { return convert(rows[0], display: display) }
        if columns == 1 && !isCentered || isAligned {
            let body = cells.map { row in
                var list: [Item] = []
                for (n, cell) in row.enumerated() { list += (n > 0 ? [.align] : []) + items(cell, display) }
                // 只有一列时行首放对齐点，各行左对齐
                return Xml.tag("m:e", [:], write((columns == 1 ? [.align] : []) + list))
            }.joined()
            return Xml.tag("m:eqArr", [:], Xml.tag("m:eqArrPr", [:], control) + body)
        }
        let shape = Xml.tag("m:mcs", [:], Xml.tag("m:mc", [:], Xml.tag("m:mcPr", [:], Xml.value("m:count", columns) + Xml.value("m:mcJc", isCentered ? "center" : "left"))))
        let body = cells.map { row in
            Xml.tag("m:mr", [:], (0..<columns).map { Xml.tag("m:e", [:], $0 < row.count ? convert(row[$0], display: display) : "") }.joined())
        }.joined()
        return Xml.tag("m:m", [:], Xml.tag("m:mPr", [:], Xml.value("m:plcHide", 1) + shape + control) + body)
    }

    private func accent(_ kind: Inline.Accent, _ body: [Inline], _ display: Bool, _ control: String) -> String {
        let e = Xml.tag("m:e", [:], convert(body, display: display))
        func mark(_ c: String) -> String { Xml.tag("m:acc", [:], Xml.tag("m:accPr", [:], Xml.value("m:chr", c) + control) + e) }
        func bar(_ position: String, _ e: String) -> String { Xml.tag("m:bar", [:], Xml.tag("m:barPr", [:], Xml.value("m:pos", position) + control) + e) }
        func over(_ c: String) -> String {
            Xml.tag("m:groupChr", [:], Xml.tag("m:groupChrPr", [:], Xml.value("m:chr", c) + Xml.value("m:pos", "top") + Xml.value("m:vertJc", "bot") + control) + e)
        }
        func under(_ c: String) -> String { Xml.tag("m:groupChr", [:], Xml.tag("m:groupChrPr", [:], Xml.value("m:chr", c) + control) + e) }
        switch kind {
        case .arrow: return mark("\u{20D7}")
        case .leftArrow: return mark("\u{20D6}")
        case .doubleArrow: return mark("\u{20E1}")
        case .hat: return mark("\u{0302}")
        case .tilde: return mark("\u{0303}")
        case .dot: return mark("\u{0307}")
        case .doubleDot: return mark("\u{0308}")
        case .tripleDot: return mark("\u{20DB}")
        case .acute: return mark("\u{0301}")
        case .grave: return mark("\u{0300}")
        case .breve: return mark("\u{0306}")
        case .check: return mark("\u{030C}")
        case .ring: return mark("\u{030A}")
        case .underArrow: return under("→")
        case .underLeftArrow: return under("←")
        case .underDoubleArrow: return under("↔")
        case .bar: return bar("top", e)
        case .underBar: return bar("bot", e)
        case .doubleBar: return bar("top", Xml.tag("m:e", [:], bar("top", e)))
        case .underDoubleBar: return bar("bot", Xml.tag("m:e", [:], bar("bot", e)))
        case .arc: return over("⏜")
        case .overBrace: return over("⏞")
        // 下大括号是默认样子，只写空属性，和 Word 自己存的一样
        case .underBrace: return Xml.tag("m:groupChr", [:], Xml.tag("m:groupChrPr", [:], control) + e)
        }
    }
}
