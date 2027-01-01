import CoreBase
/// 把 Word 自己的公式（OMML）读成本软件的公式，和 OfficeMath 相反。
struct OfficeMathReader {
    /// 认不出、按里面的内容照搬的结构
    private(set) var problems: Set<String> = []
    /// 公式里也能套域（如自动编号 ①）。每层记着现在是不是域的代码，代码不显示
    private var codes: [Bool] = []
    /// 公式里文字的颜色等，由正文那边算好
    var look: (XmlNode) -> TextFormat = { _ in TextFormat() }

    mutating func convert(_ node: XmlNode) -> [Inline] {
        var out = MathList()
        for child in node.children { read(child, into: &out) }
        return out.finished
    }

    /// 一定要有的槽，空着就放方框
    private mutating func part(_ node: XmlNode, _ name: String) -> [Inline] {
        optional(node, name) ?? [.slot]
    }

    private mutating func optional(_ node: XmlNode, _ name: String) -> [Inline]? {
        guard let content = node[name].map({ convert($0) }), !content.isEmpty else { return nil }
        return content
    }

    private mutating func rows(_ body: [Inline]) -> [[Inline]] {
        if body.count == 1, case .fence("", "", let rows) = body[0] { return rows }
        return [body]
    }

    private mutating func run(_ node: XmlNode, into out: inout MathList) {
        let property = node["m:rPr"], style = property?["m:sty"]?.value ?? "i"
        var format = look(node)
        format.italic = nil
        format.bold = style.hasPrefix("b") ? true : nil
        for child in node.children {
            switch child.name {
            case "w:fldChar":
                switch child.attributes["w:fldCharType"] {
                case "begin": codes.append(true)
                case "separate": if !codes.isEmpty { codes[codes.count - 1] = false }
                default: _ = codes.popLast()
                }
            case "m:t" where codes.contains(true), "w:t" where codes.contains(true): break
            case "m:t", "w:t":
                if property?.isOn("m:nor") == true {
                    // 普通文字。字母和数字留在公式里，免得一条公式断成几截
                    var plain = format
                    plain.italic = false
                    out.addText(child.text.swapping(" ", for: "\u{A0}"), plain)
                } else {
                    let text = child.text.filter { $0 != " " }
                    if style == "p" || style == "b" {
                        // 直立的词可能是函数名
                        var word = ""
                        func flush() { if !word.isEmpty { if format.isEmpty { out.addWord(word) } else { var f = format; f.italic = false; out.addText(word, f) } }; word = "" }
                        for c in text { if c.isASCII, c.isLetter { word.append(c) } else { flush(); var f = format; f.italic = Self.isUprightByDefault(c) ? nil : false; out.addText(String(c), f) } }
                        flush()
                    } else {
                        for c in text { var f = format; if Self.isUprightByDefault(c), c.isLetter { f.italic = true }; out.addText(String(c), f) }
                    }
                }
            case "w:br": out.add([.softBreak])
            case "w:tab": out.add([.tab])
            default: break
            }
        }
    }

    /// 大写希腊字母不指定时就是直立的，和导出时的规则一致
    private static func isUprightByDefault(_ c: Character) -> Bool { !c.isLetter || (0x391...0x3A9).contains(c.unicodeScalars.first!.value) }

    private mutating func read(_ node: XmlNode, into out: inout MathList) {
        func property(_ name: String) -> XmlNode? { node[node.name + "Pr"]?[name] }
        switch node.name {
        case "m:r": run(node, into: &out)
        case "m:f":
            let type = property("m:type")?.value ?? "bar"
            let top = part(node, "m:num"), bottom = part(node, "m:den")
            switch type {
            case "lin", "skw": out.add(top + [.text("/", .math)] + bottom)
            case "noBar": out.add([.fence(left: "", right: "", rows: [top, bottom])])
            default: out.add([.fraction(top, bottom)])
            }
        case "m:rad":
            let isHidden = node["m:radPr"]?.isOn("m:degHide") == true
            out.add([.root(index: isHidden ? nil : optional(node, "m:deg"), body: part(node, "m:e"))])
        case "m:sSup": base(node, into: &out); script(node, sup: true, sub: false, into: &out)
        case "m:sSub": base(node, into: &out); script(node, sup: false, sub: true, into: &out)
        case "m:sSubSup": base(node, into: &out); script(node, sup: true, sub: true, into: &out)
        case "m:sPre": script(node, sup: true, sub: true, into: &out); base(node, into: &out)
        case "m:nary":
            let symbol = property("m:chr")?.value ?? "∫", c = symbol.first ?? "∫"
            let isStacked = (property("m:limLoc")?.value ?? (Inline.integrals.contains(c) ? "subSup" : "undOvr")) == "undOvr"
            let under = node["m:naryPr"]?.isOn("m:subHide") == true ? nil : optional(node, "m:sub"), over = node["m:naryPr"]?.isOn("m:supHide") == true ? nil : optional(node, "m:sup")
            out.add(MathList.operation(symbol, over: over, under: under, body: optional(node, "m:e") ?? [], isStacked: isStacked))
        case "m:d":
            // 没写时是圆括号，写了空串是不要这一边
            func side(_ name: String, _ usual: String) -> String {
                let mark = property(name).map { $0.value ?? "" } ?? usual
                return ["⟨": "〈", "⟩": "〉", " ": "", "∣": "|", "∥": "‖"][mark] ?? mark
            }
            var body: [Inline] = []
            for (n, e) in node.all("m:e").enumerated() {
                if n > 0 { body.append(.text(property("m:sepChr").map { $0.value ?? "" } ?? "|", .math)) }
                body += convert(e)
            }
            out.add([MathList.fence(side("m:begChr", "("), side("m:endChr", ")"), body)])
        case "m:m":
            var rows: [[Inline]] = []
            for row in node.all("m:mr") {
                var cells: [[Inline]] = []
                for e in row.all("m:e") { cells.append(convert(e)) }
                rows.append(Array(cells.joined(separator: [.tab])))
            }
            out.add([.fence(left: "", right: "", rows: rows)])
        case "m:eqArr":
            var rows: [[Inline]] = []
            for e in node.all("m:e") { rows.append(aligned(convert(e))) }
            // 每行都以 & 开头只是让各行靠左
            while rows.allSatisfy({ $0.first == .tab }) { rows = rows.map { Array($0.dropFirst()) } }
            out.add([.fence(left: "", right: "", rows: rows)])
        case "m:acc":
            let body = part(node, "m:e")
            let kinds: [String: Inline.Accent] = ["\u{20D7}": .arrow, "\u{20D1}": .arrow, "→": .arrow, "\u{20D6}": .leftArrow, "\u{20D0}": .leftArrow, "\u{20E1}": .doubleArrow, "\u{0302}": .hat, "^": .hat, "\u{0303}": .tilde, "~": .tilde,
                                                    "\u{0307}": .dot, "\u{0308}": .doubleDot, "\u{20DB}": .tripleDot, "\u{0301}": .acute, "\u{0300}": .grave, "\u{0306}": .breve, "\u{030C}": .check, "\u{030A}": .ring, "\u{0305}": .bar, "\u{0304}": .bar, "¯": .bar, "\u{033F}": .doubleBar, "⏜": .arc, "⌢": .arc, "\u{0311}": .arc]
            let mark = property("m:chr")?.value ?? "\u{0302}"
            if let kind = kinds[mark] { out.add([.accent(kind, body)]) } else { problems.insert("字母上的少见符号"); out.add(body) }
        case "m:bar":
            let isTop = property("m:pos")?.value == "top", body = part(node, "m:e")
            // 上下各套一层就是双线
            if body.count == 1, case .accent(let inner, let content) = body[0], inner == (isTop ? .bar : .underBar) { out.add([.accent(isTop ? .doubleBar : .underDoubleBar, content)]) }
            else { out.add([.accent(isTop ? .bar : .underBar, body)]) }
        case "m:groupChr":
            let mark = property("m:chr").map { $0.value ?? "" } ?? "⏟", isTop = property("m:pos")?.value == "top", body = part(node, "m:e")
            switch mark {
            case "⏟": out.add([.accent(.underBrace, body)])
            case "⏞": out.add([.accent(.overBrace, body)])
            case "⏜", "⌒": out.add([.accent(.arc, body)])
            // 箭头上下写字：字在上时箭头在下面，反过来也一样
            case "": out.add(body)
            default: out.add([.limits(base: [.text(mark, .math)], over: isTop ? nil : body, under: isTop ? body : nil, stacked: true)])
            }
        case "m:func": out.add(node["m:fName"].map { convert($0) } ?? []); out.add(optional(node, "m:e") ?? [])
        case "m:limLow", "m:limUpp":
            let isLow = node.name == "m:limLow", limit = part(node, "m:lim")
            var body = part(node, "m:e")
            // 上下都有的套了两层；带字的箭头也可能套在里面
            if body.count == 1, case .limits(let base, let over, let under, true) = body[0], (isLow ? under : over) == nil {
                out.add([.limits(base: base, over: isLow ? over : limit, under: isLow ? limit : under, stacked: true)])
            } else {
                // 只写了 lim 几个字母也算函数
                if body.count == 1, let run = body[0].run, Markup.limitNames.contains(run.text) { body = [.function(run.text)] }
                out.add([.limits(base: body, over: isLow ? nil : limit, under: isLow ? limit : nil, stacked: true)])
            }
        case "m:borderBox": out.add([.boxed(rows(part(node, "m:e")))])
        case "m:box", "m:phant", "m:oMath", "w:ins", "w:smartTag", "w:sdt", "w:sdtContent", "w:hyperlink", "m:oMathPara", "m:e": out.add(convert(node))
        default: break
        }
    }

    private mutating func base(_ node: XmlNode, into out: inout MathList) { out.add(optional(node, "m:e") ?? []) }

    private mutating func script(_ node: XmlNode, sup: Bool, sub: Bool, into out: inout MathList) {
        let high = sup ? optional(node, "m:sup") : nil, low = sub ? optional(node, "m:sub") : nil
        // 撇号写在上标里是 Word 的习惯
        if low == nil, let text = high?.count == 1 ? high?[0].run?.text : nil, !text.isEmpty, text.allSatisfy({ "′'″‴".contains($0) }) {
            out.add([.text(text.map { $0 == "″" ? "′′" : $0 == "‴" ? "′′′" : "′" }.joined(), .math)])
        } else if high != nil || low != nil { out.add([.script(sup: high, sub: low)]) }
    }

    /// 公式组里的 & 依次是对齐点和间隔，换成制表符。
    private func aligned(_ row: [Inline]) -> [Inline] {
        var out: [Inline] = []
        for inline in row {
            guard let (text, mode, format) = inline.run, text.contains("&") else { out.append(inline); continue }
            for (n, piece) in text.split(separator: "&", omittingEmptySubsequences: false).enumerated() {
                if n > 0 { out.append(.tab) }
                if !piece.isEmpty { out.append(.run(String(piece), mode, format)) }
            }
        }
        return out
    }
}
