import CoreBase
/// Word 导出用的字体对照，来自 word.json。
public struct WordMap: Codable, Sendable {
    /// Mac 字体名 → Word 里用的字体名，没列出的照原名写
    public var fonts: [String: String] = [:]
    /// 打开 Word 文件时另外认得的字体名 → Mac 字体名
    public var aliases: [String: String]?
    public var mathFont = "Cambria Math"
    /// Word 里中文的“单倍行距”约为字号的多少倍（在 Word 里量得）
    public var singleLine = 1.3
    /// Word 把行内分式缩小，分子分母的字号乘上这个数补回来；写 1 就按 Word 的习惯
    public var fractionScale = 1.37
    /// 行顶到文字基线有多少个字高，在 Word 里量得，行距倍数不影响它。标题装饰垫在编号后面时按它对齐
    public var lineBaseline: Double? = 1.06
    /// 基线更低的字体，用 Word 里的字体名
    public var lineBaselines: [String: Double]?
    /// 第一行有高公式时，Word 里比本软件排的高多少倍；里面有根号的另算
    public var mathRise: Double? = 1.16, rootRise: Double? = 1.31
    public init() {}
    func font(_ name: String) -> String { fonts[name] ?? name }
    /// 这种样式的文字，行顶到基线有多少个字高
    public func baseline(_ s: ParagraphStyle) -> Double { max(lineBaseline ?? 1.06, lineBaselines?[font(s.cjkFont)] ?? 0, lineBaselines?[font(s.latinFont)] ?? 0) }
    /// Word 字体名换成 Mac 上的，不认识的照原名
    func macFont(_ name: String) -> String { aliases?[name] ?? fonts.filter { $0.value == name }.keys.min() ?? name }

    /// 下标是 EE 的线型编号。Word 的 words 只给单词画线，读入时近似为普通单线。
    static let underlines = ["single", "double", "thick", "dotted", "dottedHeavy", "dash", "dashedHeavy", "dashLong", "dashLongHeavy",
                             "dotDash", "dashDotHeavy", "dotDotDash", "dashDotDotHeavy", "wave", "wavyHeavy", "wavyDouble"]

    static let numerals: [NumberFormat.Numerals: String] = [
        .arabic: "decimal", .paddedArabic: "decimalZero", .wideArabic: "decimalFullWidth", .stemBranch: "ideographZodiacTraditional", .chinese: "chineseCountingThousand", .roman: "upperRoman", .smallRoman: "lowerRoman", .letter: "upperLetter", .smallLetter: "lowerLetter",
        .circled: "decimalEnclosedCircle", .parenthesized: "decimalEnclosedParen", .dotted: "decimalEnclosedFullstop", .parenthesizedChinese: "chineseCountingThousand",
        .financial: "chineseLegalSimplified", .stem: "ideographTraditional", .branch: "ideographZodiac",
    ]
}

/// 导出时需要排版引擎提供的东西。EduCore 不管绘制，由调用者给。
public struct WordParts {
    public enum Use: Hashable { case inline, floating, backdrop(page: PageSetup, margins: [Double]) }
    public struct Picture {
        public var data: Data
        /// 磅
        public var width: Double, height: Double
        public init(data: Data, width: Double, height: Double) { (self.data, self.width, self.height) = (data, width, height) }
    }
    /// 标题装饰的图形，以及编号、文字放在哪里。横向从正文左边算，磅
    public struct Label {
        public var picture: Picture
        /// 图片左上角，纵向从文字基线算
        public var x: Double, y: Double
        /// 编号的左右两边（不含后面的空）、文字从哪里开始
        public var number: ClosedRange<Double>, textX: Double
        /// 第一行的字和公式比基线高出多少，已经按 Word 的样子放大
        public var ascent: Double
        public init(picture: Picture, x: Double, y: Double, number: ClosedRange<Double>, textX: Double, ascent: Double = 0) { (self.picture, self.x, self.y, self.number, self.textX, self.ascent) = (picture, x, y, number, textX, ascent) }
    }
    /// 一段的标题装饰；room 为这一行能用多宽，不知道时为 nil
    public var label: (_ paragraph: Paragraph, _ number: String, _ room: Double?) -> Label? = { _, _, _ in nil }
    /// 配图画成 PNG
    public var picture: (_ name: String, _ use: Use) -> Picture?
    /// 编号的宽度，磅，含后面的空
    public var numberWidth: (_ paragraph: Paragraph, _ text: String) -> Double
    /// 一行内容的宽度，磅
    public var width: (_ content: [Inline], _ style: ParagraphStyle) -> Double
    /// 选项排几列，每格是不是都宽松到换了字体也放得下
    public var optionColumns: (_ paragraph: Paragraph, _ room: Double) -> (count: Int, isLoose: Bool)
    /// 不拆到两页的题
    public var whole: Set<UUID>
    public init(picture: @escaping (String, Use) -> Picture? = { _, _ in nil }, numberWidth: @escaping (Paragraph, String) -> Double = { p, s in Double(s.count) * p.style.size * 0.6 + p.style.size * 0.4 },
                width: @escaping ([Inline], ParagraphStyle) -> Double = { c, s in Double(c.map(\.plainText).joined().count) * s.size },
                optionColumns: @escaping (Paragraph, Double) -> (count: Int, isLoose: Bool) = { p, _ in (p.optionColumns ?? 1, true) }, whole: Set<UUID> = []) {
        (self.picture, self.numberWidth, self.width, self.optionColumns, self.whole) = (picture, numberWidth, width, optionColumns, whole)
    }
}

public extension Document {
    /// 导出 .docx。公式写成 Word 公式，题号写成自动编号。notes 列出 Word 里做不到、已经换了写法的地方。
    func docx(edition: Edition = .all, map: WordMap = WordMap(), parts: WordParts = WordParts()) -> (data: Data, notes: [String]) {
        let writer = DocxWriter(self, edition, map, parts)
        return (writer.package(), writer.notes)
    }
}

private final class DocxWriter {
    /// 正文、页眉、页脚各是一个部件，图片引用各记各的
    private final class Part { var relations: [(id: String, type: String, target: String)] = [] }
    /// 按 schema 的顺序排好的属性
    private typealias Properties = [(key: String, xml: String)]

    let doc: Document, edition: Edition, map: WordMap, parts: WordParts
    private(set) var notes: [String] = []
    private let numbers: [UUID: Document.Number]
    private var part = Part(), files: [(name: String, xml: String, relations: Part)] = []
    private var media: [(name: String, data: Data)] = [], pictureCount = 0
    private var abstracts: [String] = [], lists: [String: (id: Int, next: Int)] = [:], instances: [(abstract: Int, start: Int?)] = []
    private var styles: [String: (id: String, style: ParagraphStyle)] = [:], styleOrder: [String] = []
    private var isInMargin = false
    private var labels: [UUID: WordParts.Label] = [:]
    /// 刚写完的一段的段后，磅。Word 取段后和下一段段前里大的那个，不相加
    private var lastAfter = 0.0

    init(_ doc: Document, _ edition: Edition, _ map: WordMap, _ parts: WordParts) {
        (self.edition, self.map, self.parts) = (edition, map, parts)
        numbers = doc.numbers()
        // 装饰的图形画成图片垫在文字后面，编号仍是 Word 的自动编号。画不成的只留编号和文字，衬在深色上的浅字换成看得见的颜色
        var plain = doc, labels: [UUID: WordParts.Label] = [:]
        let numbers = numbers
        var whole = Self.columnWidth(PageSection(), doc.page)
        func strip(_ p: inout Paragraph, inTable: Bool = false) -> Bool {
            var found = false
            if let ornament = p.style.ornament {
                if let label = parts.label(p, numbers[p.id]?.text ?? "", inTable ? nil : whole) { labels[p.id] = label } else {
                    p.style.numberColor = ornament.readable(p.style.numberColor ?? p.style.color)
                    p.style.color = ornament.readable(p.style.color)
                    found = true
                }
                if ornament.options.contains(.hidesAffixes), p.item == .number || p.item == .multiNumber { (p.style.numberFormat.prefix, p.style.numberFormat.suffix) = ("", "") }
                p.style.ornament = nil
            }
            p.content = p.content.map { item in
                guard case .table(var table) = item else { return item }
                for c in table.cells.indices { for i in table.cells[c].paragraphs.indices where strip(&table.cells[c].paragraphs[i], inTable: true) { found = true } }
                return .table(table)
            }
            return found
        }
        var found = false
        for i in plain.paragraphs.indices {
            if let section = plain.paragraphs[i].section.flatMap({ doc.sections[$0] }) { whole = Self.columnWidth(section, doc.page) }
            if strip(&plain.paragraphs[i]) { found = true }
        }
        (self.doc, self.labels) = (plain, labels)
        if found { notes.append("标题装饰的图形没有导出，只留了编号和文字") }
    }

    private func note(_ text: String) { if !notes.contains(text) { notes.append(text) } }

    // MARK: 文字外观

    /// 段落样式里的文字部分。每一项都写，方便和样式比较
    private func textLook(_ s: ParagraphStyle) -> Properties {
        let latin = map.font(s.latinFont), cjk = map.font(s.cjkFont)
        return [("rFonts", Xml.tag("w:rFonts", ["w:ascii": latin, "w:eastAsia": cjk, "w:hAnsi": latin, "w:cs": latin])),
                ("b", Xml.value("w:b", s.bold ? 1 : 0)), ("i", Xml.value("w:i", s.italic ? 1 : 0)), ("color", Xml.value("w:color", Self.hex(s.color))),
                ("sz", Xml.value("w:sz", Int((s.size * 2).rounded()))), ("szCs", Xml.value("w:szCs", Int((s.size * 2).rounded())))]
    }

    static func hex(_ color: String) -> String { String(color.drop { $0 == "#" }.prefix(6)).uppercased() }

    private func own(_ properties: Properties, over base: Properties) -> Properties {
        properties.filter { item in !base.contains { $0.key == item.key && $0.xml == item.xml } }
    }

    private func joined(_ p: Properties) -> String { p.map(\.xml).joined() }

    /// 和段落样式不同的部分
    private func runLook(_ format: TextFormat, _ style: ParagraphStyle, base: ParagraphStyle, extra: Properties = []) -> String {
        var s = style
        if let v = format.color { s.color = v }
        if let v = format.bold { s.bold = v }
        if let v = format.italic { s.italic = v }
        if let v = format.size { s.size = v }
        if let v = format.cjkFont { s.cjkFont = v }
        if let v = format.latinFont { s.latinFont = v }
        var list = own(textLook(s), over: textLook(base)) + extra
        if let raise = format.raise, raise != 0 { list.append(("position", Xml.value("w:position", Int((raise * 2).rounded())))) }
        if format.underline == true {
            let type = WordMap.underlines[Int((format.underlineStyle ?? 0) & 15)]
            list.append(("u", format.underlineColor.map { Xml.tag("w:u", ["w:val": type, "w:color": Self.hex($0)]) } ?? Xml.value("w:u", type)))
        }
        let order = ["rFonts", "b", "i", "color", "position", "sz", "szCs", "u", "bdr", "vertAlign"]
        list.sort { order.firstIndex(of: $0.key)! < order.firstIndex(of: $1.key)! }
        return list.isEmpty ? "" : Xml.tag("w:rPr", [:], joined(list))
    }

    private func mathLook(_ style: ParagraphStyle, _ base: ParagraphStyle) -> (TextFormat, Bool, Double) -> String {
        { [map] format, isPlain, scale in
            let color = format.color ?? style.color, size = (format.size ?? style.size) * scale
            let latin = isPlain ? map.font(format.latinFont ?? style.latinFont) : map.mathFont
            return Xml.tag("w:rPr", [:], Xml.tag("w:rFonts", ["w:ascii": latin, "w:eastAsia": map.font(format.cjkFont ?? style.cjkFont), "w:hAnsi": latin])
                + (isPlain && (format.bold ?? style.bold) ? Xml.tag("w:b") : "")
                + (color != base.color ? Xml.value("w:color", Self.hex(color)) : "")
                + (size != base.size ? Xml.value("w:sz", Int((size * 2).rounded())) : ""))
        }
    }

    // MARK: 段落里的内容

    /// 一段的内容：连续的行内内容，或单独成块的表格
    private enum Piece { case inline(String), table(Table) }

    private struct Scope { var style: ParagraphStyle, base: ParagraphStyle }

    private func text(_ s: String, _ format: TextFormat = TextFormat(), _ scope: Scope, extra: Properties = []) -> String {
        guard !s.isEmpty else { return "" }
        // 页眉页脚里的页码写成域，Word 自己会更新
        if isInMargin, let field = [("{页码}", "PAGE"), ("{总页数}", "NUMPAGES")].compactMap({ mark, code in s.firstRange(of: mark).map { ($0, code) } }).min(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            let look = runLook(format, scope.style, base: scope.base, extra: extra)
            return text(String(s[..<field.0.lowerBound]), format, scope, extra: extra)
                + Xml.tag("w:fldSimple", ["w:instr": " \(field.1) "], Xml.tag("w:r", [:], look + Xml.tag("w:t", [:], "1")))
                + text(String(s[field.0.upperBound...]), format, scope, extra: extra)
        }
        let s = isInMargin ? s.swapping("{卷名}", for: doc.name) : s
        // 引号、破折号等中西文共用的字符按中文字体显示。分开写，免得英文里的也变宽
        var out = "", part = "", isWide = false
        func flush() {
            guard !part.isEmpty else { return }
            var look = runLook(format, scope.style, base: scope.base, extra: extra)
            if isWide {
                let hint = "<w:rFonts w:hint=\"eastAsia\""
                if look.contains("<w:rFonts") { look = look.swapping("<w:rFonts", for: hint) }
                else { look = "<w:rPr>" + hint + "/>" + (look.isEmpty ? "</w:rPr>" : String(look.dropFirst("<w:rPr>".count))) }
            }
            out += Xml.tag("w:r", [:], look + Xml.tag("w:t", ["xml:space": "preserve"], Xml.escape(part)))
            part = ""
        }
        let list = Array(s)
        for (n, c) in list.enumerated() {
            let v = c.unicodeScalars.first!.value
            // 英文里的撇号和引号不用全角
            let isLatin = "‘’“”".contains(c) && [n - 1, n + 1].allSatisfy { !list.indices.contains($0) || list[$0].isASCII } && list.contains { $0.isASCII && $0.isLetter }
            let wide = !isLatin && ((0x2010...0x24FF).contains(v) || v == 0xB7 || v == 0xD7 || v == 0xF7 || v == 0xB1 || (0x25A0...0x26FF).contains(v))
            if wide != isWide { flush(); isWide = wide }
            part.append(c)
        }
        flush()
        return out
    }

    private func pieces(_ content: [Inline], _ scope: Scope) -> [Piece] {
        var out: [Piece] = [], xml = "", group: [Inline] = [], letter = 0
        let math = OfficeMath(look: mathLook(scope.style, scope.base), style: scope.style, edition: edition, fractionScale: map.fractionScale)
        // 这一行只有一个公式时，Word 会把它当成单独的公式居中放大，后面加个空格就不会
        var hasMath = false, hasText = false
        func endLine() { if hasMath, !hasText { xml += text(" ", TextFormat(), scope) }; (hasMath, hasText) = (false, false) }
        func flushMath() {
            guard !group.isEmpty else { return }
            // 公式两头的空格留在正文里
            func isSpace(_ i: Inline) -> Bool { i.run?.text.allSatisfy { $0 == " " } == true }
            let lead = group.prefix(while: isSpace), rest = group.dropFirst(lead.count), tail = rest.reversed().prefix(while: isSpace)
            xml += lead.map { text($0.plainText, TextFormat(), scope) }.joined()
            let body = Array(rest.dropLast(tail.count))
            if !body.isEmpty {
                note(foreignIn: body)
                let formula = math.convert(body)
                if !formula.isEmpty { xml += Xml.tag("m:oMath", [:], formula); hasMath = true }
            }
            xml += tail.map { text($0.plainText, TextFormat(), scope) }.joined()
            group = []
        }
        for (n, inline) in content.enumerated() {
            // 普通文字后面的上下标用 Word 的上标、下标，例如 cm²
            if group.isEmpty, case .script(let sup, let sub) = inline, sup == nil || sub == nil, n > 0, let before = content[n - 1].run, before.mode != .math,
               let plain = sup ?? sub, plain.allSatisfy({ $0.run != nil }) {
                xml += plain.map { text($0.run!.text, $0.run!.format, scope, extra: [("vertAlign", Xml.value("w:vertAlign", sup != nil ? "superscript" : "subscript"))]) }.joined()
                continue
            }
            if inline.isMath || inline.isBoxedMath { group.append(inline); continue }
            flushMath()
            if inline == .softBreak { endLine() } else { hasText = true }
            switch inline {
            case .text(let s, _): xml += text(s, TextFormat(), scope)
            case .styled(let s, _, let format): xml += text(s, format, scope)
            case .tab: xml += Xml.tag("w:r", [:], Xml.tag("w:tab"))
            case .softBreak: xml += Xml.tag("w:r", [:], Xml.tag("w:br"))
            case .option:
                letter += 1
                xml += text(NumberFormat(numerals: .letter, suffix: ". ").text(letter), TextFormat(), scope)
            case .blank(let width): xml += underlined(OfficeMath.spaces(width), scope)
            case .fill(let width, let answer):
                if edition.hidesAnswers || answer.isPlaceholder { xml += underlined(OfficeMath.spaces(width), scope); continue }
                if answer.allSatisfy({ $0.run != nil && $0.run!.mode != .math }) {
                    let side = OfficeMath.spaces(max((width - Double(answer.map(\.plainText).joined().count) * 0.7) / 2, 0.5))
                    xml += underlined(side, scope) + answer.map { inline in
                        var format = inline.run!.format
                        format.underline = true
                        return text(inline.run!.text, format, scope)
                    }.joined() + underlined(side, scope)
                } else {
                    xml += Xml.tag("m:oMath", [:], math.convert([inline]))
                }
            case .choice(let answer): xml += text("（" + (edition.hidesAnswers || answer.isEmpty ? "\u{3000}" : " " + answer + " ") + "）", TextFormat(), scope)
            case .boxed(let rows, _) where rows.count == 1 && rows[0].allSatisfy { $0.run != nil && $0.run!.mode != .math }:
                let box = Xml.tag("w:bdr", ["w:val": "single", "w:sz": 4, "w:space": 0, "w:color": Self.hex(scope.style.color)])
                xml += rows[0].map { text($0.run!.text, $0.run!.format, scope, extra: [("bdr", box)]) }.joined()
            // 几行文字的框也写成公式里的框
            case .boxed: xml += Xml.tag("m:oMath", [:], math.convert([inline]))
            case .figure(let name): xml += figure(name, scope, isAlone: content.count == 1)
            case .table(let table):
                hasText = false
                endLine()
                out.append(.inline(xml))
                out.append(.table(table))
                xml = ""
            case .note(let note): xml += self.note(note, scope)
            case .bookmark(let name):
                // Word 的书签名不能有空格和标点，最多 40 个字
                bookmarks += 1
                let id = bookmarks, plain = String(name.map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(38)), start = plain.first?.isLetter == true ? plain : "a" + plain
                xml += Xml.tag("w:bookmarkStart", ["w:id": id, "w:name": Xml.escape(start)]) + Xml.tag("w:bookmarkEnd", ["w:id": id])
            case .foreign(_, let title):
                // 一个字的是特殊符号
                if title.count == 1 { xml += text(title, TextFormat(), scope) } else if !title.isEmpty { note("“\(title)”没有导出") }
            default: break
            }
        }
        flushMath()
        endLine()
        out.append(.inline(xml))
        return out
    }

    // MARK: 注释和目录

    /// 写好的脚注、尾注，各自一个文件
    private var footnotes: [String] = [], endnotes: [String] = [], notePart = [Part(), Part()], bookmarks = 0

    private func note(_ note: Note, _ scope: Scope) -> String {
        let kind = note.isEnd ? "endnote" : "footnote", own = note.isEnd ? 1 : 0, look = doc.noteStyle, inner = part
        part = notePart[own]
        let mark = Xml.tag("w:rPr", [:], Xml.value("w:vertAlign", "superscript"))
        let body = note.rows.enumerated().map { n, row -> String in
            var p = Paragraph(kind: .body, content: row, style: look)
            if n == 0 { p.style.firstLineIndent = -look.leftIndent }
            return block(p, Setting(room: columnWidth, head: n == 0 ? Xml.tag("w:r", [:], mark + Xml.tag("w:\(kind)Ref")) + text(" ", TextFormat(), scope) : ""))
        }.joined()
        notePart[own] = part
        part = inner
        let id = (note.isEnd ? endnotes : footnotes).count + 1, xml = Xml.tag("w:" + kind, ["w:id": id], body)
        if note.isEnd { endnotes.append(xml) } else { footnotes.append(xml) }
        return Xml.tag("w:r", [:], mark + Xml.tag("w:\(kind)Reference", ["w:id": id]))
    }
    private func notesXml(_ kind: String, _ list: [String]) -> String {
        // 前两个是分隔线，Word 要求有
        let lines = [("separator", -1), ("continuationSeparator", 0)].map { Xml.tag("w:" + kind, ["w:type": $0, "w:id": $1], Xml.tag("w:p", [:], Xml.tag("w:r", [:], Xml.tag("w:" + $0)))) }
        return Self.head + "<w:\(kind)s \(Self.namespaces)>" + (lines + list).joined() + "</w:\(kind)s>"
    }

    /// 目录里的第一条和最后一条，写成 Word 的目录域，在 Word 里可以更新
    private lazy var contentsEnds: (first: Set<UUID>, last: Set<UUID>) = {
        let list = doc.paragraphs.indices.filter { doc.isContentsEntry($0) }, all = Set(list)
        return (Set(list.filter { !all.contains($0 - 1) }.map { doc.paragraphs[$0].id }), Set(list.filter { !all.contains($0 + 1) }.map { doc.paragraphs[$0].id }))
    }()
    private func field(_ type: String) -> String { Xml.tag("w:r", [:], Xml.tag("w:fldChar", ["w:fldCharType": type])) }

    private func note(foreignIn content: [Inline]) {
        for inline in content {
            if case .foreign(_, let title) = inline, !title.isEmpty { note("“\(title)”没有导出") }
            switch inline {
            case .figure, .table: note("公式里的配图或表格没有导出")
            default: inline.groups.forEach(note(foreignIn:))
            }
        }
    }

    private func underlined(_ s: String, _ scope: Scope) -> String {
        var format = TextFormat()
        format.underline = true
        return text(s, format, scope)
    }

    // MARK: 图片

    private func relation(_ type: String, _ target: String) -> String {
        if let known = part.relations.first(where: { $0.type == type && $0.target == target }) { return known.id }
        let id = "rId\(part.relations.count + 1)"
        part.relations.append((id, type, target))
        return id
    }

    private func graphic(_ picture: WordParts.Picture, name: String) -> (size: String, properties: String, graphic: String) {
        let file: String
        if let known = media.first(where: { $0.data == picture.data }) { file = known.name } else {
            file = "image\(media.count + 1).png"
            media.append((file, picture.data))
        }
        pictureCount += 1
        let id = relation("image", "media/" + file), cx = Int(picture.width * 12700), cy = Int(picture.height * 12700)
        let fill = Xml.tag("pic:blipFill", [:], Xml.tag("a:blip", ["r:embed": id]) + "<a:stretch><a:fillRect/></a:stretch>")
        let shape = Xml.tag("pic:spPr", [:], Xml.tag("a:xfrm", [:], "<a:off x=\"0\" y=\"0\"/>" + Xml.tag("a:ext", ["cx": cx, "cy": cy])) + "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>")
        let pic = Xml.tag("pic:pic", [:], Xml.tag("pic:nvPicPr", [:], Xml.tag("pic:cNvPr", ["id": pictureCount, "name": file]) + "<pic:cNvPicPr/>") + fill + shape)
        return (Xml.tag("wp:extent", ["cx": cx, "cy": cy]), Xml.tag("wp:docPr", ["id": pictureCount, "name": "配图 \(pictureCount)"]) + "<wp:cNvGraphicFramePr/>",
                Xml.tag("a:graphic", [:], Xml.tag("a:graphicData", ["uri": "http://schemas.openxmlformats.org/drawingml/2006/picture"], pic)))
    }

    /// 和文字排在一行的图，或相对所在行定位的浮动图
    private func figure(_ name: String, _ scope: Scope, isAlone: Bool) -> String {
        guard let picture = parts.picture(name, .inline) else { note("有配图没有导出"); return "" }
        if let figure = doc.figures[name], let offset = figure.offset {
            let align = figure.side == .center ? "center" : figure.side == .right ? "right" : "left"
            // 有偏移时从栏的左边算；居中、靠右的由页面宽度换算
            let edge = align == "left" ? 0 : columnWidth / (align == "center" ? 2 : 1)
            return anchor(picture, name: name, horizontal: ("column", edge + offset[0]), vertical: ("line", offset[1]),
                          wrap: figure.wraps != true ? "<wp:wrapNone/>" : figure.beside == Figure.Beside.none ? "<wp:wrapTopAndBottom/>" : "<wp:wrapSquare wrapText=\"\(figure.beside?.rawValue ?? "bothSides")\"/>", isBehind: false)
        }
        let g = graphic(picture, name: name)
        // 图的中线对齐文字的中线，和本软件一致
        let lower = isAlone ? "" : Xml.tag("w:rPr", [:], Xml.value("w:position", -Int(((picture.height / 2 - scope.style.size * 0.25) * 2).rounded())))
        return Xml.tag("w:r", [:], lower + Xml.tag("w:drawing", [:], Xml.tag("wp:inline", ["distT": 0, "distB": 0, "distL": 0, "distR": 0], g.size + g.properties + g.graphic)))
    }

    /// horizontal 的距离为 nil 时靠右
    private func anchor(_ picture: WordParts.Picture, name: String, horizontal: (from: String, offset: Double?), vertical: (from: String, offset: Double), wrap: String, isBehind: Bool, gap: Double = 0) -> String {
        let g = graphic(picture, name: name)
        func emu(_ v: Double) -> Int { Int(v * 12700) }
        let x = horizontal.offset.map { Xml.tag("wp:posOffset", [:], String(emu($0))) } ?? "<wp:align>right</wp:align>"
        let place = "<wp:simplePos x=\"0\" y=\"0\"/>" + Xml.tag("wp:positionH", ["relativeFrom": horizontal.from], x) + Xml.tag("wp:positionV", ["relativeFrom": vertical.from], Xml.tag("wp:posOffset", [:], String(emu(vertical.offset))))
        let attributes: KeyValuePairs<String, Any> = ["distT": 0, "distB": emu(gap * 0.6), "distL": emu(gap), "distR": 0, "simplePos": 0, "relativeHeight": pictureCount, "behindDoc": isBehind ? 1 : 0, "locked": 0, "layoutInCell": 1, "allowOverlap": 1]
        return Xml.tag("w:r", [:], Xml.tag("w:drawing", [:], Xml.tag("wp:anchor", attributes, place + g.size + wrap + g.properties + g.graphic)))
    }

    // MARK: 编号

    /// 题号写成 Word 的自动编号：接着上一个数的用同一个列表，否则另起并指定从几开始，显示的数字和这里一致。
    private func numbering(_ p: Paragraph, _ number: Document.Number) -> String? {
        guard !number.text.isEmpty else { return nil }
        func plain(_ s: String) -> String { s.swapping("%", for: "％") }
        var format = "bullet", text = plain(number.text)
        if number.value != nil {
            let f = p.style.numberFormat, separator = doc.source?.numberSeparator ?? "."
            format = WordMap.numerals[f.numerals] ?? "decimal"
            text = plain(f.prefix + number.parents.map { NumberFormat.numeral($0, f.numerals) + separator }.joined()) + (f.numerals == .parenthesizedChinese ? "（%1）" : "%1") + plain(f.suffix)
        }
        var look = p.style
        look.color = p.style.numberColor ?? p.style.color
        let face = p.style.numberFont
        look.cjkFont = face?.cjkFont ?? look.cjkFont
        look.latinFont = face?.latinFont ?? look.latinFont
        look.size = face?.size ?? (p.item == .bullet ? look.size * 0.6 : look.size)
        look.bold = face?.bold ?? look.bold
        look.italic = face?.italic ?? look.italic
        let isWide = number.text.unicodeScalars.last!.isCJK && p.item != .bullet
        var fonts = joined(textLook(look))
        if isWide || p.item == .bullet { fonts = fonts.swapping("<w:rFonts", for: "<w:rFonts w:hint=\"eastAsia\"") }
        let level = Xml.tag("w:lvl", ["w:ilvl": 0], Xml.value("w:start", 1) + Xml.value("w:numFmt", format) + Xml.value("w:suff", p.style.hangsNumber || labels[p.id] != nil ? "tab" : isWide ? "nothing" : "space")
            + Xml.value("w:lvlText", text) + Xml.value("w:lvlJc", "left") + Xml.tag("w:rPr", [:], fonts))
        let abstract: Int
        if let known = abstracts.firstIndex(of: level) { abstract = known } else { abstract = abstracts.count; abstracts.append(level) }
        let key = "\(abstract)|\(p.kind.rawValue)|\(p.level)", value = number.value ?? 1
        if let list = lists[key], number.value == nil || list.next == value {
            lists[key]!.next += 1
            return Xml.tag("w:numPr", [:], Xml.value("w:ilvl", 0) + Xml.value("w:numId", list.id))
        }
        instances.append((abstract, number.value))
        lists[key] = (instances.count, value + 1)
        return Xml.tag("w:numPr", [:], Xml.value("w:ilvl", 0) + Xml.value("w:numId", instances.count))
    }

    // MARK: 段落

    private static let order = ["pStyle", "keepNext", "keepLines", "pageBreakBefore", "framePr", "numPr", "pBdr", "shd", "tabs", "spacing", "ind", "jc", "outlineLvl", "rPr", "sectPr"]

    /// 段落外观里能放进样式的部分
    private func paragraphLook(_ s: ParagraphStyle, inset: Double = 0) -> Properties {
        let size = s.size, first = s.firstLineIndent * size
        let natural = s.pitch / map.singleLine
        // 行距按倍数写，改字号后仍合适；小于单倍的写成“最小值”，免得 Word 切掉字的上沿
        let line = max(s.size * s.pitch, s.minimumHeight), isMultiple = natural >= 1 && s.minimumHeight <= s.size * s.pitch
        let spacing = Xml.tag("w:spacing", ["w:before": Xml.twips(points: s.before), "w:after": Xml.twips(points: s.after),
                                             "w:line": isMultiple ? Int((natural * 240).rounded()) : Xml.twips(points: line), "w:lineRule": isMultiple ? "auto" : "atLeast"])
        let align = switch s.align { case .left: "left"; case .center: "center"; case .right: "right"; case .justify: "both" }
        return [("spacing", spacing), ("ind", indent(left: s.leftIndent * size + inset, first: first, right: s.rightIndent * size + inset)), ("jc", Xml.value("w:jc", align))]
    }

    private func indent(left: Double, first: Double, right: Double) -> String {
        Xml.tag("w:ind", ["w:left": Xml.twips(points: left), "w:right": Xml.twips(points: right), (first < 0 ? "w:hanging" : "w:firstLine"): Xml.twips(points: abs(first))])
    }

    private func styleKey(_ p: Paragraph) -> String { p.kind.rawValue + (p.question.map { "\($0.category.rawValue)" } ?? "") }

    /// 每种段落一个 Word 样式，外观取用得最多的那种。改样式就能改整份文档
    private func collectStyles() {
        var used: [String: [ParagraphStyle: (count: Int, order: Int)]] = [:]
        func visit(_ p: Paragraph) {
            let key = styleKey(p)
            if used[key] == nil { styleOrder.append(key) }
            var style = p.style
            style.numberFormat = NumberFormat()
            (style.numberColor, style.fill, style.frame, style.mathFont) = (nil, nil, nil, nil)
            let order = -(used[key]?.count ?? 0)
            used[key, default: [:]][style, default: (0, order)].count += 1
            for case .table(let table) in p.content { table.cells.flatMap(\.paragraphs).forEach(visit) }
        }
        doc.paragraphs.forEach(visit)
        for key in styleOrder {
            // 一样多时取字号大的，再一样就取先出现的，同一份文档每次导出才相同
            let best = used[key]!.max { ($0.value.count, $0.key.size, $0.key.lineSpacing, $0.key.color, $0.value.order) < ($1.value.count, $1.key.size, $1.key.lineSpacing, $1.key.color, $1.value.order) }!
            styles[key] = (["heading1": "Heading1", "heading2": "Heading2", "heading3": "Heading3", "bigTitle": "Title", "subtitle": "Subtitle"][key] ?? "Edu_" + key, best.key)
        }
    }

    /// 等号对齐：Word 没有这种制表位，换成“右对齐 + 紧挨着的左对齐”两个，等号前多加一个制表符，效果一样。
    private func withoutEquals(_ content: [Inline], _ stops: [TabStop]) -> [Inline] {
        let stops = stops.filter { $0.kind != .bar }.sorted { $0.position < $1.position }
        guard stops.contains(where: { $0.kind == .equals }) else { return content }
        var out: [Inline] = [], next = 0, isWaiting = false
        for (n, inline) in content.enumerated() {
            if inline == .softBreak { next = 0; isWaiting = false }
            if inline == .tab {
                isWaiting = false
                let segment = Array(content[(n + 1)...].prefix { $0 != .tab && $0 != .softBreak })
                while next < stops.count {
                    defer { next += 1 }
                    guard stops[next].kind == .equals else { break }
                    if segment.hasRelation { isWaiting = true; break }
                    // 这一段没有等号，跳过这个制表位
                    out += [.tab, .tab]
                }
                next = min(next, stops.count)
            }
            if isWaiting, let (text, mode, format) = inline.run, let at = text.firstIndex(where: TabStop.relations.contains) {
                if at > text.startIndex { out.append(.run(String(text[..<at]), mode, format)) }
                out += [.tab, .run(String(text[at...]), mode, format)]
                isWaiting = false
                continue
            }
            out.append(inline)
        }
        return out
    }

    private func tabs(_ stops: [TabStop], inset: Double) -> String? {
        guard !stops.isEmpty else { return nil }
        let list = stops.sorted { $0.position < $1.position }.flatMap { stop -> [String] in
            let leader = switch stop.leader { case .none: "none"; case .dots: "dot"; case .dashes: "hyphen"; case .line: "underscore"; case .middleDots: "middleDot" }
            func tab(_ kind: String, _ shift: Double = 0, _ leader: String = leader) -> String {
                Xml.tag("w:tab", ["w:val": kind, "w:leader": leader, "w:pos": Xml.twips(mm: stop.position + shift) + Xml.twips(points: inset)])
            }
            return switch stop.kind {
            case .left: [tab("left")]
            case .center: [tab("center")]
            case .right: [tab("right")]
            case .bar: [tab("bar", 0, "none")]
            case .decimal: [tab("decimal")]
            case .equals: [tab("right"), tab("left", 0.6, "none")]
            }
        }
        return Xml.tag("w:tabs", [:], list.joined())
    }

    /// 段落在哪里、和前后的关系
    private struct Setting {
        var inset = 0.0
        /// 单段的底框直接画在段落上，为框线到文字的距离
        var boxPadding: Double?
        var keepsNext = false, keepsLines = false, startsPage = false
        var frame: String?
        /// 题后留的答题空间，磅
        var extraAfter = 0.0
        var room = 0.0
        /// 放在段首的内容，如注文的编号
        var head = ""
    }

    /// 整段只有一个几行的框时写成一格的表格：Word 的公式框放几行文字会切掉下边线
    private func framed(_ p: Paragraph) -> Table? {
        let content = p.content.filter { $0.run?.text.allSatisfy(\.isWhitespace) != true }
        guard content.count == 1, case .boxed(let rows, _) = content[0], rows.count > 1 else { return nil }
        var style = p.style
        (style.leftIndent, style.firstLineIndent, style.rightIndent, style.before, style.after, style.align, style.tabs) = (0, 0, 0, 0, 0, .left, [])
        style.lineSpacing = min(style.lineSpacing, map.singleLine)
        let inner = rows.map { Paragraph(kind: p.kind, content: $0, style: style) }
        // 换了字体会宽一些，多留一成；另加单元格左右的边距
        let width = (rows.map { parts.width($0, style) }.max() ?? 0) * 1.1 + 10
        return Table(widths: [width], heights: [style.size], cells: [.init(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: inner)])
    }

    private func block(_ p: Paragraph, _ setting: Setting) -> String {
        var p = p
        let known = styles[styleKey(p)], base = known?.style ?? ParagraphStyle()
        // 开头挂着的浮动图不算，导出时放进第一个选项里，仍然浮在旁边
        let lead = Array(p.content.prefix { if case .figure(let name) = $0 { doc.figures[name]?.offset != nil } else { false } })
        let isOptions = p.content.dropFirst(lead.count).first == .option
        if isOptions { p.content.removeFirst(lead.count) }
        p.style.after += setting.extraAfter
        if p.kind != .options || !isOptions { p.content = withoutEquals(p.content, p.style.tabs) }
        if let table = framed(p) { p.content = [.table(table)] }
        let scope = Scope(style: p.style, base: base)
        let number = numbers[p.id]

        func paragraph(_ inner: String, _ look: Properties, isFirst: Bool, isLast: Bool, numPr: String? = nil) -> String {
            var list = look
            if !isFirst || !isLast {
                var s = p.style
                if !isFirst { s.before = 0 }
                if !isLast { s.after = 0 }
                list.removeAll { $0.key == "spacing" }
                list.append(paragraphLook(s).first { $0.key == "spacing" }!)
            }
            // 编号自带的缩进会盖过样式，所以有编号时总是写明
            var own = own(list, over: paragraphLook(base))
            if numPr != nil, !own.contains(where: { $0.key == "ind" }) { own.append(list.first { $0.key == "ind" }!) }
            if let known { own.append(("pStyle", Xml.value("w:pStyle", known.id))) }
            if setting.keepsNext || !isLast && setting.keepsLines { own.append(("keepNext", Xml.tag("w:keepNext"))) }
            if setting.keepsLines { own.append(("keepLines", Xml.tag("w:keepLines"))) }
            if setting.startsPage, isFirst { own.append(("pageBreakBefore", Xml.tag("w:pageBreakBefore"))) }
            if let frame = setting.frame { own.append(("framePr", frame)) }
            if let numPr { own.append(("numPr", numPr)) }
            if let padding = setting.boxPadding {
                if let frame = p.style.frame {
                    own.append(("pBdr", Xml.tag("w:pBdr", [:], ["top", "left", "bottom", "right"].map { border("w:" + $0, frame, space: min(Int(padding), 31)) }.joined())))
                }
                if let fill = p.style.fill { own.append(("shd", Xml.tag("w:shd", ["w:val": "clear", "w:color": "auto", "w:fill": Self.hex(fill)]))) }
            }
            let mark = runLook(TextFormat(), p.style, base: base)
            if !mark.isEmpty { own.append(("rPr", mark)) }
            own.sort { Self.order.firstIndex(of: $0.key)! < Self.order.firstIndex(of: $1.key)! }
            return Xml.tag("w:p", [:], (own.isEmpty ? "" : Xml.tag("w:pPr", [:], joined(own))) + inner)
        }

        var look = paragraphLook(p.style, inset: setting.inset)
        if isOptions { return options(p, lead, setting, scope, look) { paragraph($0, $1, isFirst: $2, isLast: $3) } }
        var stops = p.style.tabs
        // 跳到行末的写成右边的制表位
        if let leader = p.style.endTab, p.content.contains(.tab) {
            var end = TabStop((setting.room - p.style.rightIndent * p.style.size) * 25.4 / 72, .right)
            end.leader = leader
            stops.append(end)
        }
        var numPr: String?, head = setting.head, tail = ""
        if let label = labels[p.id] {
            let size = p.style.size, hang = p.style.leftIndent * size, textX = label.textX
            numPr = number.flatMap { numbering(p, $0) }
            look.removeAll { $0.key == "ind" }
            look.append(("ind", indent(left: hang + setting.inset, first: (numPr == nil ? textX : label.number.lowerBound) - hang, right: p.style.rightIndent * size + setting.inset)))
            if numPr != nil {
                stops.append(TabStop(textX * 25.4 / 72))
                // 悬挂的位置本身也算一个制表位，夹在编号和文字中间时要多跳一次
                if label.number.upperBound < hang - 0.5, hang < textX - 0.5 { head += Xml.tag("w:r", [:], Xml.tag("w:tab")) }
            }
            // 图比这一行高时，段前段后把多出的补上
            let out = overhang(label, p.style)
            p.style.before = max(p.style.before + out.above, 0)
            p.style.after += out.below
            look.removeAll { $0.key == "spacing" }
            look.append(paragraphLook(p.style, inset: setting.inset).first { $0.key == "spacing" }!)
            let base = baseline(label, p.style) + max(p.style.before - lastAfter, 0)
            head = anchor(label.picture, name: "", horizontal: ("column", label.x + setting.inset), vertical: ("line", base + label.y), wrap: "<wp:wrapNone/>", isBehind: true) + head
        } else if let number, let made = numbering(p, number) {
            numPr = made
            if p.style.hangsNumber {
                let width = parts.numberWidth(p, number.text), size = p.style.size
                look.removeAll { $0.key == "ind" }
                look.append(("ind", indent(left: (p.style.leftIndent + p.style.firstLineIndent) * size + width + setting.inset, first: -width, right: p.style.rightIndent * size + setting.inset)))
            }
        }
        if let tabs = tabs(stops, inset: setting.inset) { look.append(("tabs", tabs)) }
        if contentsEnds.first.contains(p.id) {
            head += field("begin") + Xml.tag("w:r", [:], Xml.tag("w:instrText", ["xml:space": "preserve"], " TOC \\o \"1-4\" \\h \\z \\u ")) + field("separate")
        }
        if contentsEnds.last.contains(p.id) { tail = field("end") }
        if let name = p.figure {
            if let picture = parts.picture(name, .floating) {
                head += anchor(picture, name: name, horizontal: ("column", nil), vertical: ("paragraph", 0), wrap: "<wp:wrapSquare wrapText=\"bothSides\"/>", isBehind: false, gap: 10)
            } else { note("有配图没有导出") }
        }
        let pieces = pieces(p.content, scope)
        var blocks: [(xml: String, isTable: Bool)] = []
        for (n, piece) in pieces.enumerated() {
            switch piece {
            case .table(let table): blocks.append((self.table(table, p.style, room: setting.room), true))
            case .inline(let xml):
                let isFirst = n == 0, isLast = n == pieces.count - 1, own = (isFirst ? head : "") + xml + (isLast ? tail : "")
                // 表格前后没有内容时不留空段；但相邻的表格之间、表格后面必须有一段
                if own.isEmpty, pieces.count > 1, numPr == nil || !isFirst {
                    if isFirst { continue }
                    blocks.append((Self.separator(), false))
                    continue
                }
                blocks.append((paragraph(own, look, isFirst: isFirst, isLast: isLast, numPr: isFirst ? numPr : nil), false))
            }
        }
        lastAfter = blocks.last?.isTable == false ? p.style.after : 0
        return (setting.startsPage && blocks.first?.isTable == true ? Self.separator(breaksPage: true) : "") + blocks.map(\.xml).joined()
    }

    /// 几乎不占高度的空段
    private static func separator(breaksPage: Bool = false, section: String = "", inner: String = "") -> String {
        "<w:p><w:pPr>" + (breaksPage ? "<w:pageBreakBefore/>" : "") + "<w:spacing w:before=\"0\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/><w:rPr><w:sz w:val=\"2\"/></w:rPr>" + section + "</w:pPr>" + inner + "</w:p>"
    }

    private func border(_ name: String, _ frame: Frame, space: Int = 0) -> String {
        if frame.radius > 0 { note("圆角框在 Word 里是直角") }
        return Xml.tag(name, ["w:val": frame.dashed ? "dashed" : "single", "w:sz": min(max(Int((frame.width * 8).rounded()), 2), 96), "w:space": space, "w:color": Self.hex(frame.color)])
    }

    // MARK: 选项

    /// 放得宽松的用制表位对齐，拥挤或要折行的用没有框线的表格，换了字体也不会错位。
    private func options(_ p: Paragraph, _ lead: [Inline], _ setting: Setting, _ scope: Scope, _ look: Properties, _ paragraph: (String, Properties, Bool, Bool) -> String) -> String {
        let size = p.style.size, inset = (p.style.leftIndent + p.style.firstLineIndent) * size + setting.inset, right = p.style.rightIndent * size + setting.inset
        let room = setting.room - inset - right
        let choices = p.content.split(separator: .option, omittingEmptySubsequences: false).dropFirst().map(Array.init)
        let hasTable = p.content.contains { if case .table = $0 { true } else { false } }
        var (columns, isLoose) = parts.optionColumns(p, setting.room - setting.inset * 2)
        // 制表位之间放不下表格，改用没有框线的表格排
        if hasTable { isLoose = false }
        let cell = room / Double(columns), hang = size * 1.45
        let letters = choices.indices.map { text(NumberFormat(numerals: .letter, suffix: ".").text($0 + 1), TextFormat(), scope) + Xml.tag("w:r", [:], Xml.tag("w:tab")) }
        func inline(_ content: [Inline]) -> String {
            pieces(content, scope).map { if case .inline(let xml) = $0 { return xml } else { return "" } }.joined()
        }
        // 挂在段首的图不属于哪个选项，不算进选项的宽度
        var lead = inline(lead)
        /// 一个选项：字母和文字是段落，里面的表格接在下面
        func choice(_ n: Int, _ look: Properties, room: Double, isFirst: Bool, isLast: Bool) -> String {
            var style = p.style, out = "", isOpen = true
            (style.leftIndent, style.firstLineIndent, style.rightIndent, style.align) = (hang / size, 0, 0, .left)
            for piece in pieces(choices[n], scope) {
                switch piece {
                case .inline(let xml):
                    if isOpen || !xml.isEmpty { out += paragraph((isOpen ? (n == 0 ? lead : "") + letters[n] : "") + xml, look, isFirst, isLast) }
                    isOpen = false
                case .table(let table): out += self.table(table, style, room: room) + Self.separator()
                }
            }
            return out
        }
        func own(_ replaced: Properties) -> Properties { look.filter { item in !replaced.contains { $0.key == item.key } } + replaced }

        if columns == 1 {
            let look = own([("ind", indent(left: inset + hang, first: -hang, right: right))])
            return choices.indices.map { choice($0, look, room: setting.room - inset, isFirst: $0 == 0, isLast: $0 == choices.count - 1) }.joined()
        }
        let starts = Array(stride(from: 0, to: choices.count, by: columns))
        if isLoose {
            // 每格两个制表位：字母的位置和内容的位置
            var stops = ""
            for c in 0..<columns {
                let x = inset + Double(c) * cell
                for stop in c == 0 ? [x + hang] : [x, x + hang] { stops += Xml.tag("w:tab", ["w:val": "left", "w:pos": Xml.twips(points: stop)]) }
            }
            let look = own([("ind", indent(left: inset, first: 0, right: right)), ("tabs", Xml.tag("w:tabs", [:], stops))])
            return starts.map { start in
                let row = (start..<min(start + columns, choices.count)).map { letters[$0] + inline(choices[$0]) }
                return paragraph((start == 0 ? lead : "") + row.joined(separator: Xml.tag("w:r", [:], Xml.tag("w:tab"))), look, start == 0, start + columns >= choices.count)
            }.joined()
        }
        // 放进格子里会把第一格撑开，单独占一段
        let above = lead.isEmpty ? "" : Self.separator(inner: lead)
        lead = ""
        let widths = Array(repeating: cell, count: columns)
        let look2 = own([("ind", indent(left: hang, first: -hang, right: 0))])
        let rows = starts.map { start in
            Xml.tag("w:tr", [:], "<w:trPr><w:cantSplit/></w:trPr>" + (0..<columns).map { c in
                let n = start + c, isLast = start + columns >= choices.count
                return Xml.tag("w:tc", [:], Xml.tag("w:tcPr", [:], Xml.tag("w:tcW", ["w:w": Xml.twips(points: cell), "w:type": "dxa"]))
                    + (n < choices.count ? choice(n, look2, room: cell - min(p.style.optionGap * size, cell / 4), isFirst: start == 0, isLast: isLast) : Self.separator()))
            }.joined())
        }.joined()
        let gap = min(p.style.optionGap * size, cell / 4)
        return above + grid(widths, indent: inset, padding: (0, gap, 0), rows) + Self.separator()
    }

    // MARK: 表格

    private func grid(_ widths: [Double], indent: Double, align: String? = nil, padding: (left: Double, right: Double, vertical: Double), _ rows: String) -> String {
        func margin(_ name: String, _ v: Double) -> String { Xml.tag(name, ["w:w": Xml.twips(points: v), "w:type": "dxa"]) }
        let properties = Xml.tag("w:tblW", ["w:w": Xml.twips(points: widths.reduce(0, +)), "w:type": "dxa"]) + (align.map { Xml.value("w:jc", $0) } ?? "")
            + (align == nil ? margin("w:tblInd", indent) : "") + Xml.tag("w:tblLayout", ["w:type": "fixed"])
            + Xml.tag("w:tblCellMar", [:], margin("w:top", padding.vertical) + margin("w:left", padding.left) + margin("w:bottom", padding.vertical) + margin("w:right", padding.right))
        return Xml.tag("w:tbl", [:], Xml.tag("w:tblPr", [:], properties) + Xml.tag("w:tblGrid", [:], widths.map { Xml.tag("w:gridCol", ["w:w": Xml.twips(points: $0)]) }.joined()) + rows)
    }

    private func table(_ table: Table, _ style: ParagraphStyle, room: Double) -> String {
        let total = table.widths.reduce(0, +), left = style.leftIndent * style.size, limit = max(room - left, 20)
        let scale = total > limit || table.fillsWidth == true && total > 0 ? limit / total : 1, widths = table.widths.map { $0 * scale }
        func sides(_ cell: Table.Cell, _ row: Int) -> String {
            // 跨行的格子只在最上、最下一行画横线
            var on = [row == cell.row ? cell.line(1) : nil, cell.line(0), row == cell.rowEnd - 1 ? cell.line(3) : nil, cell.line(2)]
            if row == cell.row, cell.borders.count > 4 { on += [cell.line(4), cell.line(5)] }
            // Word 的粗细以 1/8 磅为单位，最细 2
            return Xml.tag("w:tcBorders", [:], zip(["w:top", "w:left", "w:bottom", "w:right", "w:tl2br", "w:tr2bl"], on).map { name, line in
                Xml.tag(name, line.map { ["w:val": "single", "w:sz": max(Int($0.width * 8), 2), "w:space": 0, "w:color": Self.hex($0.color)] } ?? ["w:val": "nil"])
            }.joined())
        }
        let header = (1...max(table.heights.count, 1)).first { r in !table.cells.contains { $0.row < r && $0.rowEnd > r } } ?? 1
        let rows = table.heights.indices.map { row -> String in
            var cells = "", column = 0
            while column < widths.count {
                let cell = table.cells.first { $0.row <= row && row < $0.rowEnd && $0.column <= column && column < $0.columnEnd }
                let end = min(max(cell?.columnEnd ?? column + 1, column + 1), widths.count), width = widths[column..<end].reduce(0, +)
                var properties = Xml.tag("w:tcW", ["w:w": Xml.twips(points: width), "w:type": "dxa"]) + (end - column > 1 ? Xml.value("w:gridSpan", end - column) : "")
                var inner = ""
                if let cell {
                    if cell.rowEnd - cell.row > 1 { properties += Xml.value("w:vMerge", row == cell.row ? "restart" : "continue") }
                    properties += sides(cell, row)
                    if let fill = cell.fill { properties += Xml.tag("w:shd", ["w:val": "clear", "w:color": "auto", "w:fill": Self.hex(fill)]) }
                    properties += Xml.value("w:vAlign", "center")
                    if row == cell.row {
                        let shown = cell.paragraphs.filter { edition.shows($0) }
                        lastAfter = 0
                        inner = shown.map { block($0, Setting(room: max(width - 10, 8))) }.joined()
                        // 单元格最后必须是一段文字
                        if inner.hasSuffix("</w:tbl>") { inner += Self.separator() }
                    }
                }
                cells += Xml.tag("w:tc", [:], Xml.tag("w:tcPr", [:], properties) + (inner.isEmpty ? "<w:p/>" : inner))
                column = end
            }
            return Xml.tag("w:tr", [:], Xml.tag("w:trPr", [:], Xml.tag("w:trHeight", ["w:val": Xml.twips(points: table.heights[row]), "w:hRule": "atLeast"]) + (table.repeatsHeader == true && row < header ? "<w:tblHeader/>" : "")) + cells)
        }.joined()
        let align = table.align ?? style.align, pad = table.padding.flatMap { $0.count == 4 ? $0 : nil } ?? [5, 2, 5, 2]
        return grid(widths, indent: left, align: align == .center ? "center" : align == .right ? "right" : nil, padding: (pad[0], pad[2], (pad[1] + pad[3]) / 2), rows)
    }

    // MARK: 正文

    private var region = PageSection()
    private var margins: [Double] { Self.margins(region, doc.page) }
    private var columnWidth: Double { Self.columnWidth(region, doc.page) }
    private static func margins(_ region: PageSection, _ page: PageSetup) -> [Double] { region.margins ?? [page.textLeft, page.top, page.right, page.bottom] }
    private static func columnWidth(_ region: PageSection, _ page: PageSetup) -> Double {
        let margins = margins(region, page), count = Double(max(region.columns ?? page.columns, 1)), gap = count > 1 ? region.columnGap ?? page.columnGap : 0
        return max((page.width - margins[0] - margins[2] - gap * (count - 1)) / count, 14) * 72 / 25.4
    }

    private func body() -> String {
        var list = doc.paragraphs.filter { edition.shows($0) }
        // Word 把段前算进第一行，垫在后面的图就会跟着高出去，挪到页顶时又不算。所以有装饰的段落把段前交给上一段的段后
        for i in list.indices.dropFirst() {
            let p = list[i], above = list[i - 1]
            guard let label = labels[p.id], !p.startsPage, !p.startsColumn, p.section == nil, above.question?.breaksAfter != true || above.question?.id == p.question?.id,
                  [p, above].allSatisfy({ $0.style.fill == nil && $0.style.frame == nil }), !above.content.contains(where: { if case .table = $0 { true } else { false } }) else { continue }
            list[i - 1].style.after = max(above.style.after, p.style.before + overhang(label, p.style).above)
            list[i].style.before = -overhang(label, p.style).above
        }
        var out: [String] = [], n = 0, breaksNext = false
        region = list.first?.section.flatMap { doc.sections[$0] } ?? PageSection()
        func sameBox(_ a: Paragraph, _ b: Paragraph) -> Bool { a.style.fill == b.style.fill && a.style.frame == b.style.frame && a.question?.id == b.question?.id }
        while n < list.count {
            let p = list[n], isBoxed = p.style.fill != nil || p.style.frame != nil
            var startsPage = (p.startsPage || breaksNext) && n > 0
            if n > 0, let name = p.section, let new = doc.sections[name] {
                // 上一节的设置写在它最后一段里
                out.append(Self.separator(section: section(region)))
                region = new
                startsPage = false
            } else if p.startsColumn, !startsPage, n > 0 {
                // 换栏符单独占一段，放在有编号的段里会把编号留在上一栏
                out.append(Self.separator(inner: Xml.tag("w:r", [:], Xml.tag("w:br", ["w:type": "column"]))))
            }
            if startsPage || p.section != nil || p.startsColumn { lastAfter = 0 }
            var end = n
            if isBoxed { while end + 1 < list.count, sameBox(list[end], list[end + 1]), !list[end + 1].startsPage, !list[end + 1].startsColumn, list[end + 1].section == nil { end += 1 } }
            let group = Array(list[n...end]), padding = p.style.padding
            let isPanel = group.count > 1 || isBoxed && group[0].content.contains { if case .table = $0 { true } else { false } }
            var blocks = ""
            for (i, q) in group.enumerated() {
                let at = n + i, next = at + 1 < list.count ? list[at + 1] : nil, isQuestionEnd = q.question != nil && next?.question?.id != q.question?.id
                var setting = Setting()
                let isWhole = q.question.map { parts.whole.contains($0.id) } ?? false, isTitle = q.kind.outlineRank != nil && (q.question == nil || q.kind == .questionTitle)
                setting.keepsNext = next != nil && (q.keepsNext || !isQuestionEnd && (isWhole || isTitle))
                setting.keepsLines = isWhole
                setting.startsPage = startsPage && i == 0 && !isPanel
                // 底框往版心外伸，文字的位置不变
                setting.room = columnWidth
                if isBoxed, !isPanel { setting.boxPadding = padding }
                if isQuestionEnd, edition.leavesRoom, let space = q.question?.answerSpace, space > 0 { setting.extraAfter = space * 72 / 25.4 }
                blocks += block(q, setting)
                breaksNext = isQuestionEnd && q.question?.breaksAfter == true
            }
            if isPanel {
                // 同一题几段共用一个底框，用一格的表格装起来，各段缩进不同也不会断开
                var look = Xml.tag("w:tcW", ["w:w": Xml.twips(points: columnWidth + padding * 2), "w:type": "dxa"])
                if let frame = p.style.frame { look += Xml.tag("w:tcBorders", [:], ["w:top", "w:left", "w:bottom", "w:right"].map { border($0, frame) }.joined()) }
                if let fill = p.style.fill { look += Xml.tag("w:shd", ["w:val": "clear", "w:color": "auto", "w:fill": Self.hex(fill)]) }
                let cell = Xml.tag("w:tr", [:], Xml.tag("w:tc", [:], Xml.tag("w:tcPr", [:], look) + blocks + (blocks.hasSuffix("</w:tbl>") ? Self.separator() : "")))
                out.append((startsPage ? Self.separator(breaksPage: true) : "") + grid([columnWidth + padding * 2], indent: -padding, padding: (padding, padding, padding), cell) + Self.separator())
            } else { out.append(blocks) }
            n = end + 1
        }
        if out.last?.hasSuffix("</w:tbl>") ?? true { out.append(Self.separator()) }
        return out.joined() + section(region)
    }

    // MARK: 分节和页眉页脚

    private var hasEvenPages: Bool {
        doc.sections.values.contains { $0.isMirrored == true || $0.even != nil || $0.header?.even != nil || $0.footer?.even != nil || $0.number.map { $0.side == .outer || $0.side == .inner } == true }
    }

    /// 接着前一节用的页眉页脚；nil 为还没有哪一节单独设过，用整份文档的
    private var running: (header: PageSection.Running?, footer: PageSection.Running?)

    private func section(_ s: PageSection) -> String {
        running.header = s.header ?? running.header
        running.footer = s.footer ?? running.footer
        // 首页不显示只管设置它的那一节
        if s.header == nil, running.header?.hidesFirst == true { running.header!.first = nil }
        if s.footer == nil, running.footer?.hidesFirst == true { running.footer!.first = nil }
        let m = margins, hasFirst = s.first != nil || running.header?.first != nil || running.footer?.first != nil || s.number?.hidesFirst == true
        if s.isMirrored == nil || s.isMirrored == false, m[0] != m[2], doc.sections.values.contains(where: { $0.isMirrored == true }) { note("Word 只能整份文档一起设左右对称的页边距") }
        var references = "", header = 0.0, footer = 0.0
        for kind in ["default"] + (hasEvenPages ? ["even"] : []) + (hasFirst ? ["first"] : []) {
            func pick<T>(_ every: T?, _ first: T?, _ even: T?) -> T? { kind == "first" ? first ?? every : kind == "even" ? even ?? every : every }
            let tables = (pick(running.header?.every, running.header?.first, running.header?.even), pick(running.footer?.every, running.footer?.first, running.footer?.even))
            for (isTop, text, own, found) in [(true, doc.page.header, running.header, tables.0), (false, doc.page.footer, running.footer, tables.1)] {
                // 有自己的页眉页脚的节不再写整份文档的
                let isOwn = own != nil && own!.usesDocument != true, line = isOwn ? "" : text, table = isOwn ? found : nil
                let room = (isTop ? m[1] : m[3]) * 72 / 25.4, height = line.isEmpty ? table?.heights.reduce(0, +) ?? 0 : 14
                // 整份文档的一行字在页边距正中，每节自己的离正文一定的距离；Word 里都写成离纸边的距离
                let gap = (s.runningGaps ?? PageSection.defaultGaps)[isTop ? 0 : 1] * 72 / 25.4
                let distance = max(line.isEmpty && table != nil ? room - gap - max(height, 14) : (room - height) / 2, 4)
                if isTop { header = max(header, distance) } else { footer = max(footer, distance) }
                let xml = margin(s, line: line, table: table, isTop: isTop, kind: kind, names: pick(s.every, s.first, s.even) ?? [])
                references += Xml.tag(isTop ? "w:headerReference" : "w:footerReference", ["w:type": kind, "r:id": addMargin(xml, isTop: isTop)])
            }
        }
        func mm(_ v: Double) -> Int { Xml.twips(mm: v) }
        let page = doc.page, count = max(s.columns ?? page.columns, 1)
        let size = Xml.tag("w:pgSz", ["w:w": mm(page.width), "w:h": mm(page.height), "w:orient": page.width > page.height ? "landscape" : "portrait"])
        let gutter = s.margins == nil ? doc.page.gutter : 0
        let edges = Xml.tag("w:pgMar", ["w:top": mm(m[1]), "w:right": mm(m[2]), "w:bottom": mm(m[3]), "w:left": mm(m[0] - gutter), "w:header": Xml.twips(points: header), "w:footer": Xml.twips(points: footer), "w:gutter": mm(gutter)])
        let gap = count > 1 ? mm(s.columnGap ?? page.columnGap) : 425
        let columns = Xml.tag("w:cols", s.divider == nil ? ["w:num": count, "w:space": gap] : ["w:num": count, "w:space": gap, "w:sep": 1])
        let fmt = s.number?.numerals.flatMap { WordMap.numerals[$0] }
        let number: String
        if let start = s.startNumber {
            number = Xml.tag("w:pgNumType", fmt.map { ["w:start": start, "w:fmt": $0] } ?? ["w:start": start])
        } else { number = fmt.map { Xml.tag("w:pgNumType", ["w:fmt": $0]) } ?? "" }
        let type = switch s.startsOn { case .odd: "oddPage"; case .even: "evenPage"; case nil: "nextPage" }
        return Xml.tag("w:sectPr", [:], references + Xml.value("w:type", type) + size + edges + number + columns + (hasFirst ? Xml.tag("w:titlePg") : ""))
    }

    private func addMargin(_ content: String, isTop: Bool) -> String {
        let tag = isTop ? "w:hdr" : "w:ftr", name = (isTop ? "header" : "footer") + "\(files.count + 1).xml", inner = part
        files.append((name, Self.head + "<\(tag) \(Self.namespaces)>\(content)</\(tag)>", inner))
        part = main
        return relation(isTop ? "header" : "footer", name)
    }

    private var main = Part()

    /// 页眉或页脚：居中的一行文字、表格、单独放的页码，页眉里还有整页的背景。
    private func margin(_ s: PageSection, line: String, table: Table?, isTop: Bool, kind: String, names: [String]) -> String {
        part = Part()
        isInMargin = true
        defer { isInMargin = false }
        var out = "", drawings = ""
        let k = 72 / 25.4
        let width = max(doc.page.width - margins[0] - margins[2], 14) * k, height = max(doc.page.height - margins[1] - margins[3], 14) * k
        func plain(_ size: Double, _ color: String) -> Scope {
            var style = ParagraphStyle()
            (style.size, style.color) = (size, color)
            // 没有对应的样式，外观全部写明
            var none = ParagraphStyle()
            (none.size, none.color, none.cjkFont, none.latinFont) = (0, "", "", "")
            return Scope(style: style, base: none)
        }
        func frame(x: Double, y: Double, width: Double) -> String {
            Xml.tag("w:framePr", ["w:w": Xml.twips(points: width), "w:wrap": "around", "w:vAnchor": "margin", "w:hAnchor": "margin", "w:x": Xml.twips(points: x), "w:y": Xml.twips(points: y)])
        }
        if isTop {
            for name in names {
                // 有页码的背景文字拆出来写成文本，其余画成一张整页的图
                for box in doc.figures[name]?.texts ?? [] where box.paragraphs.contains(where: { $0.plainText.contains("{") }) {
                    let pin = box.pin ?? [0, 0], room = box.pin == nil ? max(box.frame[2], 20) : 240
                    let y = box.frame[1] - pin[1] * (box.paragraphs.first.map { $0.style.size * $0.style.pitch } ?? 0)
                    for var p in box.paragraphs {
                        if box.pin != nil { p.style.align = pin[0] > 0.7 ? .right : pin[0] > 0.3 ? .center : .left }
                        out += block(p, Setting(frame: frame(x: box.frame[0] - room * pin[0], y: y, width: room), room: room))
                    }
                }
                // 左右对称时，偶数页的版心从另一边的页边距开始
                var edges = margins
                if kind == "even", s.isMirrored == true { edges.swapAt(0, 2) }
                guard let picture = parts.picture(name, .backdrop(page: doc.page, margins: edges)) else { continue }
                drawings += anchor(picture, name: name, horizontal: ("margin", -edges[0] * k), vertical: ("margin", -margins[1] * k), wrap: "<wp:wrapNone/>", isBehind: true)
            }
        }
        if let n = s.number, n.isTop == isTop, !(n.hidesFirst && kind == "first") {
            let isLeft = n.side == .left || n.side == (kind == "even" ? .outer : .inner), room = min(width - n.inset * k, 240)
            let x = n.side == .center ? (width - room) / 2 : isLeft ? n.inset * k : width - n.inset * k - room
            let y = isTop ? -n.gap * k - n.size * 1.2 : height + n.gap * k
            out += Xml.tag("w:p", [:], Xml.tag("w:pPr", [:], frame(x: x, y: y, width: room) + Xml.value("w:jc", n.side == .center ? "center" : isLeft ? "left" : "right")) + text(n.text, TextFormat(), plain(n.size, n.color ?? "#000000")))
        }
        if let table { out += self.table(table, ParagraphStyle(), room: width) }
        let words = line.isEmpty ? "" : text(line, TextFormat(), plain(9, "#4A4E58"))
        return out + (words.isEmpty && drawings.isEmpty ? Self.separator() : Xml.tag("w:p", [:], Xml.tag("w:pPr", [:], Xml.value("w:jc", "center")) + drawings + words))
    }

    // MARK: 打包

    private static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/"
    private static let namespaces = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"\(office)relationships\" xmlns:m=\"\(office)math\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\""

    private func stylesXml() -> String {
        let plain = ParagraphStyle(), latin = map.font(plain.latinFont)
        let defaults = Xml.tag("w:docDefaults", [:], Xml.tag("w:rPrDefault", [:], Xml.tag("w:rPr", [:], Xml.tag("w:rFonts", ["w:ascii": latin, "w:eastAsia": map.font(plain.cjkFont), "w:hAnsi": latin, "w:cs": latin])
            + "<w:sz w:val=\"21\"/><w:szCs w:val=\"21\"/><w:lang w:val=\"en-US\" w:eastAsia=\"zh-CN\" w:bidi=\"ar-SA\"/>")) + "<w:pPrDefault/>")
        let list = styleOrder.map { key -> String in
            let (id, style) = styles[key]!, kind = ParagraphKind(rawValue: String(key.prefix { !$0.isNumber || key == "heading1" || key == "heading2" || key == "heading3" })) ?? .body
            let category = key == kind.rawValue ? nil : key.last?.wholeNumberValue.flatMap(QuestionClass.init)
            let name = ["Heading1": "heading 1", "Heading2": "heading 2", "Heading3": "heading 3", "Title": "Title", "Subtitle": "Subtitle"][id] ?? "EE " + (category.map { $0.title + " " } ?? "") + kind.title
            // 标题进 Word 的导航窗格；题目文字长，不进
            let level = category == nil && kind != .questionTitle ? kind.outlineRank.map { Xml.value("w:outlineLvl", max(0, $0 - 2)) } ?? "" : ""
            return Xml.tag("w:style", (id.hasPrefix("Edu_") ? ["w:type": "paragraph", "w:customStyle": 1, "w:styleId": id] : ["w:type": "paragraph", "w:styleId": id]),
                           Xml.value("w:name", name) + "<w:basedOn w:val=\"Normal\"/><w:qFormat/>" + Xml.tag("w:pPr", [:], joined(paragraphLook(style)) + level) + Xml.tag("w:rPr", [:], joined(textLook(style))))
        }.joined()
        return Self.head + "<w:styles \(Self.namespaces)>" + defaults + "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>" + list + "</w:styles>"
    }

    private func numberingXml() -> String {
        Self.head + "<w:numbering \(Self.namespaces)>"
            + abstracts.enumerated().map { Xml.tag("w:abstractNum", ["w:abstractNumId": $0], Xml.value("w:multiLevelType", "singleLevel") + $1) }.joined()
            + instances.enumerated().map { n, item in
                Xml.tag("w:num", ["w:numId": n + 1], Xml.value("w:abstractNumId", item.abstract) + (item.start.map { Xml.tag("w:lvlOverride", ["w:ilvl": 0], Xml.value("w:startOverride", $0)) } ?? ""))
            }.joined() + "</w:numbering>"
    }

    private func settingsXml() -> String {
        let isMirrored = doc.sections.values.contains { $0.isMirrored == true }
        let math = Xml.value("m:mathFont", map.mathFont) + "<m:brkBin m:val=\"before\"/><m:smallFrac m:val=\"0\"/><m:dispDef/>"
        let list = [isMirrored ? "<w:mirrorMargins/>" : "", Xml.value("w:defaultTabStop", Xml.twips(mm: TabStop.step)), hasEvenPages ? "<w:evenAndOddHeaders/>" : "",
                    "<w:characterSpacingControl w:val=\"compressPunctuation\"/>",
                    footnotes.isEmpty ? "" : notesSetting("footnote", NoteLook.current.foot), endnotes.isEmpty ? "" : notesSetting("endnote", NoteLook.current.end),
                    "<w:compat><w:ulTrailSpace/><w:compatSetting w:name=\"compatibilityMode\" w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat>",
                    Xml.tag("m:mathPr", [:], math), "<w:themeFontLang w:val=\"en-US\" w:eastAsia=\"zh-CN\"/>"]
        return Self.head + "<w:settings \(Self.namespaces)>" + list.joined() + "</w:settings>"
    }

    private func notesSetting(_ kind: String, _ numerals: NumberFormat.Numerals) -> String {
        let format = numerals == .circled ? "decimalEnclosedCircleChinese" : WordMap.numerals[numerals] ?? "decimal"
        return Xml.tag("w:\(kind)Pr", [:], Xml.value("w:numFmt", format) + [-1, 0].map { Xml.tag("w:" + kind, ["w:id": $0]) }.joined())
    }

    /// 有装饰的段落第一行从行顶到基线多远
    private func baseline(_ label: WordParts.Label, _ style: ParagraphStyle) -> Double { max(style.size * map.baseline(style), label.ascent) }

    /// 装饰比第一行高出、低下多少
    private func overhang(_ label: WordParts.Label, _ style: ParagraphStyle) -> (above: Double, below: Double) {
        let base = baseline(label, style)
        return (max(-label.y - base, 0), max(label.y + label.picture.height - (style.size * style.pitch - base), 0))
    }

    private static func relations(_ part: Part) -> String {
        head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + part.relations.map { Xml.tag("Relationship", ["Id": $0.id, "Type": office + "relationships/" + $0.type, "Target": $0.target]) }.joined() + "</Relationships>"
    }

    func package() -> Data {
        collectStyles()
        part = main
        let body = body()
        _ = relation("styles", "styles.xml")
        _ = relation("settings", "settings.xml")
        if !abstracts.isEmpty { _ = relation("numbering", "numbering.xml") }
        for (kind, list, own) in [("footnotes", footnotes, notePart[0]), ("endnotes", endnotes, notePart[1])] where !list.isEmpty {
            files.append((kind + ".xml", notesXml(String(kind.dropLast()), list), own))
            _ = relation(kind, kind + ".xml")
        }
        var zip = Zip()
        func add(_ name: String, _ xml: String) { zip.add(name, Data(xml.utf8)) }
        let word = "application/vnd.openxmlformats-officedocument.wordprocessingml.", package = "application/vnd.openxmlformats-package."
        var kinds = [("document", "document.main"), ("styles", "styles"), ("settings", "settings")]
        if !abstracts.isEmpty { kinds.append(("numbering", "numbering")) }
        for file in files { kinds.append((String(file.name.dropLast(4)), ["header", "footer", "footnotes"].first { file.name.hasPrefix($0) } ?? "endnotes")) }
        var types = Xml.tag("Default", ["Extension": "rels", "ContentType": package + "relationships+xml"])
        types += Xml.tag("Default", ["Extension": "xml", "ContentType": "application/xml"]) + Xml.tag("Default", ["Extension": "png", "ContentType": "image/png"])
        for (name, kind) in kinds { types += Xml.tag("Override", ["PartName": "/word/\(name).xml", "ContentType": word + kind + "+xml"]) }
        types += Xml.tag("Override", ["PartName": "/docProps/core.xml", "ContentType": package + "core-properties+xml"])
        add("[Content_Types].xml", Self.head + Xml.tag("Types", ["xmlns": "http://schemas.openxmlformats.org/package/2006/content-types"], types))
        let open = "http://schemas.openxmlformats.org/package/2006/relationships"
        let roots = Xml.tag("Relationship", ["Id": "rId1", "Type": Self.office + "relationships/officeDocument", "Target": "word/document.xml"])
            + Xml.tag("Relationship", ["Id": "rId2", "Type": open + "/metadata/core-properties", "Target": "docProps/core.xml"])
        add("_rels/.rels", Self.head + Xml.tag("Relationships", ["xmlns": open], roots))
        add("docProps/core.xml", Self.head + "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\">" + Xml.tag("dc:title", [:], Xml.escape(doc.name)) + "</cp:coreProperties>")
        add("word/document.xml", Self.head + "<w:document \(Self.namespaces)>" + Xml.tag("w:body", [:], body) + "</w:document>")
        add("word/styles.xml", stylesXml())
        add("word/settings.xml", settingsXml())
        if !abstracts.isEmpty { add("word/numbering.xml", numberingXml()) }
        add("word/_rels/document.xml.rels", Self.relations(main))
        for file in files {
            add("word/" + file.name, file.xml)
            if !file.relations.relations.isEmpty { add("word/_rels/\(file.name).rels", Self.relations(file.relations)) }
        }
        for item in media { zip.add("word/media/" + item.name, item.data) }
        return zip.data
    }
}

private extension Inline {
    var isBoxedMath: Bool { if case .boxed(let rows, _) = self { rows.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isMath) } } else { false } }
}
