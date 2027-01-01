import CoreBase
/// 把 Word 文件（.docx）读成可以编辑的文档。
///
/// 自定规则：
/// - 文件里用得最多的字号、字体和颜色当作正文，换成本软件的正文样式；只有和它不同的地方才记成局部格式。
/// - 保留对齐、缩进和制表位；行距和段间距用本软件的。
/// - 自动编号变成普通文字，留给“识别试题”统一处理。
/// - 直立的字按文字读，斜体的拉丁字母（少于 4 个相连）当作公式里的字母。
final class DocxImport {
    private struct Look: Hashable {
        var size = 10.0, cjk = "Times New Roman", latin = "Times New Roman", color: String?
        var bold = false, italic = false, isHidden = false, underline: UInt8?, underlineColor: String?
        var underlineFormat: TextFormat {
            var format = TextFormat()
            if let underline { (format.underline, format.underlineStyle, format.underlineColor) = (true, underline == 0 ? nil : underline, underlineColor) }
            return format
        }
        /// 1 为上标，-1 为下标
        var script = 0
        var raise = 0.0
    }
    private struct Field { var code: [Inline] = [], isResult = false, isEq = false, dropsResult = false, page: String? }
    /// 正在读的一段
    private struct Scope {
        var out = MathList(), look = Look()
        var isTitle = false, base = ParagraphStyle()
        /// 文本框等排在这一段后面的内容，和靠右的图
        var after: [Paragraph] = [], figure: String?
        /// 分页符前面已经读完的部分
        var pages: [[Inline]] = []
        /// pages 每一截后面是不是换栏符，否则是分页符
        var columnBreaks: [Bool] = []
    }

    private let file: (String) throws -> Data?, table: ParagraphStyleTable, map: WordMap, symbols: WsdMap
    private var relations: [String: String] = [:]
    private var styles: [String: XmlNode] = [:], defaults: XmlNode?, normal: String?
    private var numbers: [String: String] = [:], levels: [String: [Int: XmlNode]] = [:], starts: [String: [Int: Int]] = [:], counters: [String: [Int: Int]] = [:]
    private var themes: [String: String] = [:]
    private var usual = Look()
    /// 字号、字体、颜色全记下。平时全文用得最多的算默认，不记，这样能跟着本软件的样式走
    var keepsLook = false
    private var scope = Scope(), fields: [Field] = []
    private var isInMargin = false, isInTable = false
    private var page = PageSetup()
    private var figures: [String: Figure] = [:], pictures: [String: Data] = [:], pictureNames: [String: String] = [:]
    private var issues: [String: Int] = [:]

    static func document(_ data: Data, name: String, styles: ParagraphStyleTable, map: WordMap, symbols: WsdMap) throws -> (document: Document, notes: [String]) {
        let work = try DocxImport(Unzip(data).file, styles, map, symbols)
        return try work.document(name)
    }

    func document(_ name: String) throws -> (document: Document, notes: [String]) {
        let document = try build(name)
        return (document, issues.sorted { $0.key < $1.key }.map { $0.value > 1 ? "\($0.key)（\($0.value) 处）" : $0.key })
    }

    init(_ file: @escaping (String) throws -> Data?, _ styles: ParagraphStyleTable, _ map: WordMap, _ symbols: WsdMap) {
        self.file = file
        (table, self.map, self.symbols) = (styles, map, symbols)
    }

    private func note(_ text: String) { issues[text, default: 0] += 1 }
    private func xml(_ name: String) throws -> XmlNode? { try file(name).flatMap(XmlNode.parse) }

    // MARK: 整份文件

    private func build(_ name: String) throws -> Document {
        guard let body = try xml("word/document.xml")?["w:body"] else { throw Unzip.Failure.damaged("word/document.xml") }
        relations = try targets("word/_rels/document.xml.rels")
        try readTheme()
        try readStyles()
        try readNumbering()
        usual = mostUsed(in: body)
        var document = Document(name: name, styles: table)
        let nodes = blockNodes(body)
        let ends = nodes.indices.filter { nodes[$0].name == "w:p" && nodes[$0]["w:pPr"]?["w:sectPr"] != nil }
        let groups = sectionGroups(nodes, ends, last: body["w:sectPr"])
        if groups.count == 1 {
            // 单节仍用整卷设置，不给首段加节名。
            if let section = groups[0].layout {
                readPage(section)
                page.header = try marginText(groups[0].head ?? section, "w:headerReference")
                page.footer = try marginText(groups[0].head ?? section, "w:footerReference")
            }
            document.page = page
            document.paragraphs = blocks(nodes[...], inSection: !ends.isEmpty)
        } else {
            let settings = try xml("word/settings.xml")
            for (i, group) in groups.enumerated() {
                let section = try readSection(group.layout ?? XmlNode("w:sectPr"), head: group.head ?? XmlNode("w:sectPr"), group.number, settings, document.page)
                if i == 0 { document.page = page }
                // 先换版心再读表格、靠右的图。段落内的分页、文本框都算在本节里。
                var part = blocks(nodes[group.range], inSection: true)
                if part.isEmpty { part = [emptyParagraph()] }
                part[0].section = document.addSection(section)
                if i > 0 { part[0].startsPage = true }
                document.paragraphs += part
            }
        }
        if document.paragraphs.isEmpty { document.paragraphs = [emptyParagraph()] }
        (document.figures, document.pictures) = (figures, pictures)
        return document
    }

    /// 连续分节（试卷常见的“标题通栏、下面两栏”）排在同一页，这里做不到同页上下栏数不同。
    /// 自定规则：连着的几节并成一节，版面取文字最多的那节，页眉页脚和起始页码取开头那节。纸张不同时 Word 自己也会换页，不并。
    private func sectionGroups(_ nodes: [XmlNode], _ ends: [Int], last: XmlNode?) -> [(range: Range<Int>, layout: XmlNode?, head: XmlNode?, number: Int)] {
        func amount(_ node: XmlNode) -> Int { (node.name == "w:t" || node.name == "m:t" ? node.text.count : 0) + node.children.reduce(0) { $0 + amount($1) } }
        func paper(_ node: XmlNode?) -> [String?] { ["w:w", "w:h"].map { node?["w:pgSz"]?.attributes[$0] } }
        var out: [(range: Range<Int>, layout: XmlNode?, head: XmlNode?, number: Int)] = [], start = 0, most = 0, previous: XmlNode?
        for (i, end) in (ends + [nodes.count]).enumerated() {
            let properties = end == nodes.count ? last : nodes[end]["w:pPr"]?["w:sectPr"], range = start..<min(end + 1, nodes.count)
            let size = nodes[range].reduce(0) { $0 + amount($1) }
            if i > 0, properties?["w:type"]?.value == "continuous", properties?["w:pgSz"] == nil || paper(properties) == paper(previous) {
                let group = out[out.count - 1]
                func columns(_ node: XmlNode?) -> String { node?["w:cols"]?.attributes["w:num"] ?? "1" }
                if size > 0, most > 0, columns(properties) != columns(group.layout) { note("同一页里上下栏数不同的地方，按文字多的那部分统一了栏数") }
                out[out.count - 1] = (group.range.lowerBound..<range.upperBound, size > most ? properties : group.layout, group.head, group.number)
                most = max(most, size)
            } else {
                out.append((range, properties, properties, i + 1))
                most = size
            }
            (start, previous) = (range.upperBound, properties)
        }
        return out
    }

    private func emptyParagraph() -> Paragraph { Paragraph(kind: .body, content: [], style: table.resolve(StyleFeature(kind: .body))) }

    private func targets(_ file: String) throws -> [String: String] {
        guard let list = try xml(file)?.children else { return [:] }
        // 链接到外部文件的图片不去读
        return Dictionary(list.compactMap { r in
            guard r.attributes["TargetMode"] != "External", let id = r.attributes["Id"], let target = r.attributes["Target"] else { return nil }
            return (id, target.hasPrefix("/") ? String(target.dropFirst()) : "word/" + target)
        }, uniquingKeysWith: { a, _ in a })
    }

    private func readTheme() throws {
        guard let fonts = try xml("word/theme/theme1.xml")?.find("a:fontScheme") else { return }
        for (key, name) in [("major", "a:majorFont"), ("minor", "a:minorFont")] {
            guard let font = fonts[name] else { continue }
            func face(_ tag: String) -> String? { font[tag]?.attributes["typeface"].flatMap { $0.isEmpty ? nil : $0 } }
            for kind in ["Ascii", "HAnsi"] { themes[key + kind] = face("a:latin") }
            themes[key + "EastAsia"] = face("a:ea") ?? font.all("a:font").first { $0.attributes["script"] == "Hans" }?.attributes["typeface"]
        }
    }

    private func readStyles() throws {
        guard let root = try xml("word/styles.xml") else { return }
        defaults = root["w:docDefaults"]
        for style in root.all("w:style") {
            guard let id = style.attributes["w:styleId"] else { continue }
            styles[id] = style
            if style.attributes["w:default"] == "1", style.attributes["w:type"] == "paragraph" { normal = id }
        }
    }

    func readNumbering() throws {
        guard let root = try xml("word/numbering.xml") else { return }
        for abstract in root.all("w:abstractNum") {
            guard let id = abstract.attributes["w:abstractNumId"] else { continue }
            for level in abstract.all("w:lvl") { levels[id, default: [:]][Int(level.attributes["w:ilvl"] ?? "") ?? 0] = level }
        }
        for num in root.all("w:num") {
            guard let id = num.attributes["w:numId"], let abstract = num["w:abstractNumId"]?.value else { continue }
            numbers[id] = abstract
            for change in num.all("w:lvlOverride") {
                if let start = change["w:startOverride"]?.value.flatMap(Int.init) { starts[id, default: [:]][Int(change.attributes["w:ilvl"] ?? "") ?? 0] = start }
            }
        }
    }

    // MARK: 分节

    /// 限制损坏的长度，避免无穷大或异常大的版面流入排版和再次导出。
    private func mm(_ node: XmlNode?, _ key: String) -> Double? {
        guard let value = node?.attributes[key].flatMap(Double.init), abs(value) <= 100_000 else { return nil }
        return (value / 1440 * 25.4 * 10).rounded() / 10
    }

    private func readPage(_ section: XmlNode, sectionNumber: Int? = nil) {
        page = PageSetup()
        let size = section["w:pgSz"], margin = section["w:pgMar"], columns = section["w:cols"]
        let orientation = sectionNumber == nil ? nil : size?.attributes["w:orient"]
        var w = mm(size, "w:w") ?? (orientation == nil ? 0 : page.width)
        var h = mm(size, "w:h") ?? (orientation == nil ? 0 : page.height)
        if w > 20, h > 20 {
            if orientation == "landscape" && w < h || orientation == "portrait" && w > h { swap(&w, &h) }
            (page.width, page.height) = (w, h)
            let known = [("A4", 210.0, 297.0), ("A3", 297, 420), ("B5", 182, 257), ("16 开", 184, 260), ("8 开", 260, 368)].first { abs(min(w, h) - $0.1) < 1.5 && abs(max(w, h) - $0.2) < 1.5 }
            if let known { (page.width, page.height) = w < h ? (known.1, known.2) : (known.2, known.1) }
            page.name = (known?.0 ?? "自定义") + (w < h ? " 纵向" : " 横向")
        } else if let n = sectionNumber, size != nil { note("第 \(n) 节的纸张尺寸无效，按默认尺寸处理") }
        page.top = abs(mm(margin, "w:top") ?? page.top)
        page.bottom = abs(mm(margin, "w:bottom") ?? page.bottom)
        page.left = mm(margin, "w:left") ?? page.left
        page.right = mm(margin, "w:right") ?? page.right
        page.gutter = mm(margin, "w:gutter") ?? 0
        let parts = columns?.all("w:col") ?? [], unequal = ["0", "false", "off"].contains(columns?.attributes["w:equalWidth"] ?? "")
        let raw = columns?.attributes["w:num"], count = raw.flatMap(Int.init) ?? (sectionNumber != nil && unequal ? max(parts.count, 1) : 1)
        page.columns = min(max(count, 1), 4)
        if page.columns > 1 { page.columnGap = mm(columns, "w:space") ?? page.columnGap }
        if let n = sectionNumber {
            if count != page.columns || raw != nil && raw.flatMap(Int.init) == nil { note("第 \(n) 节的栏数超出范围，改成了 \(page.columns) 栏") }
            if unequal, parts.count > 1 {
                let gaps = parts.dropLast().compactMap { mm($0, "w:space") }
                if !gaps.isEmpty { page.columnGap = (gaps.reduce(0, +) / Double(gaps.count) * 10).rounded() / 10 }
                note("第 \(n) 节不能分别指定各栏宽度和栏距，改成了等宽等距分栏")
            }
        }
    }

    /// node 定版面，head 定页眉页脚、页码和从哪页开始
    private func readSection(_ node: XmlNode, head: XmlNode, _ n: Int, _ settings: XmlNode?, _ base: PageSetup) throws -> PageSection {
        readPage(node, sectionNumber: n)
        var s = PageSection()
        if n > 1 {
            if node["w:pgSz"] != nil, page.width != base.width || page.height != base.height {
                note("第 \(n) 节的纸张或方向（\(page.name)）不能单独设置，按第 1 节的\(base.name)排版")
            }
            (page.width, page.height, page.name) = (base.width, base.height, base.name)
            if page.gutter > 0, page.gutter != base.gutter { note("第 \(n) 节不能单设装订线，已将装订线宽度计入左边距") }
        }
        if page.left < 0 || page.right < 0 || page.gutter < 0 || page.textWidth <= 0 || page.height <= page.top + page.bottom {
            note("第 \(n) 节的边距无效，已按纸张大小调整")
            (page.left, page.right, page.top, page.bottom, page.gutter) = (page.width / 10, page.width / 10, page.height / 10, page.height / 10, 0)
        }
        if page.columnGap < 0 || page.columnGap * Double(page.columns - 1) >= page.textWidth {
            page.columnGap = 0
            note("第 \(n) 节的栏距超出版心，已取消栏距")
        }
        let margins = [page.textLeft, page.top, page.right, page.bottom]
        if n > 1, margins != [base.textLeft, base.top, base.right, base.bottom] { s.margins = margins }
        if settings?.isOn("w:mirrorMargins") == true { s.isMirrored = true }
        (s.columns, s.columnGap) = (page.columns, page.columnGap)
        if let sep = node["w:cols"]?.attributes["w:sep"], ["1", "true", "on"].contains(sep) {
            s.divider = .init(width: 0, kind: 0, color: "#000000")
        }
        switch head["w:type"]?.value ?? "nextPage" {
        case "oddPage": s.startsOn = .odd
        case "evenPage": s.startsOn = .even
        case "nextColumn": note("第 \(n) 节不能从下一栏分节，改从下一页开始")
        case "nextPage", "continuous": break
        default: note("第 \(n) 节的分节类型无法识别，改从下一页开始")
        }
        let number = head["w:pgNumType"]
        if let start = number?.attributes["w:start"] {
            if let value = Int(start), (0...65535).contains(value) { s.startNumber = value }
            else { note("第 \(n) 节的起始页码超出范围，改为接着编号") }
        }
        try readMargins(head, n, even: settings?.isOn("w:evenAndOddHeaders") == true, into: &s)
        if let fmt = number?.attributes["w:fmt"], fmt != "decimal" {
            if let kind = Self.numerals[fmt] {
                if s.number == nil { s.number = pageNumber(movedFrom: &s) }
                if s.number == nil { note("第 \(n) 节的页码格式只能用在单独的一行页码上，改用阿拉伯数字") } else { s.number?.numerals = kind }
            } else { note("第 \(n) 节的页码格式无法识别，改用阿拉伯数字") }
        }
        return s
    }

    /// EE 只有单独放的页码才能换数字格式，写在页眉页脚里的一律是 1、2、3（在 EE 2.0.8 里试过）。
    /// 页眉或页脚只有一行带页码的文字时，改成单独放的页码。
    private func pageNumber(movedFrom s: inout PageSection) -> PageSection.PageNumber? {
        for (path, isTop) in [(\PageSection.footer, false), (\.header, true)] {
            guard let line = s[keyPath: path].flatMap(PageSection.RunningText.init), line.text.contains("{页码}"), !line.hasRule, line.even == nil, line.first == nil || line.first == "" else { continue }
            s[keyPath: path] = PageSection.RunningText().running(isHeader: isTop)
            return .init(text: line.text, side: line.side, isTop: isTop, hidesFirst: line.first != nil, gap: (s.runningGaps ?? PageSection.defaultGaps)[isTop ? 0 : 1])
        }
        return nil
    }

    private static let numerals: [String: NumberFormat.Numerals] = {
        var result = Dictionary(WordMap.numerals.map { ($1, $0) }, uniquingKeysWith: { _, _ in .chinese })
        for key in ["chineseCounting", "japaneseCounting", "ideographDigital", "taiwaneseCountingThousand"] { result[key] = .chinese }
        result["decimalEnclosedCircleChinese"] = .circled
        return result
    }()

    // MARK: 页眉页脚

    private func marginBlocks(_ root: XmlNode, _ file: String) throws -> [Paragraph] {
        let own = relations, outer = fields
        relations = try targets("word/_rels/" + (file.split(separator: "/").last.map(String.init) ?? file) + ".rels")
        fields = []
        isInMargin = true
        defer { relations = own; fields = outer; isInMargin = false }
        return blocks(root)
    }

    /// 单节仍只取普通页的文字。
    private func marginText(_ section: XmlNode, _ tag: String) throws -> String {
        guard let id = section.all(tag).first(where: { $0.attributes["w:type"] ?? "default" == "default" })?.attributes["r:id"], let file = relations[id], let root = try xml(file) else { return "" }
        let content = try marginBlocks(root, file)
        if content.contains(where: { $0.content.contains { if case .figure = $0 { true } else { false } } }) { note("页眉页脚里的图片没有读入") }
        return content.map(\.plainText).joined(separator: " ").swapping("\n", for: " ").trimmedSpaces()
    }

    private struct Margin {
        var table: Table?
        var number: PageSection.PageNumber?
    }
    private var references: [String: String] = [:], marginParts: [String: Margin] = [:]

    private func readMargins(_ node: XmlNode, _ n: Int, even: Bool, into s: inout PageSection) throws {
        let first = node.isOn("w:titlePg") == true
        for top in [true, false] {
            let tag = top ? "w:headerReference" : "w:footerReference", label = top ? "页眉" : "页脚"
            // 六种引用各自继承。未启用时也记住引用，后面的节可能重新打开。
            for ref in node.all(tag) {
                let kind = ref.attributes["w:type"] ?? "default"
                if ["default", "first", "even"].contains(kind) { references[tag + kind] = ref.attributes["r:id"] ?? "" }
            }
            // 关闭只有首页才有的页眉时也要明确留空，免得模型继续沿用上一节的首页。
            guard references.keys.contains(where: { $0.hasPrefix(tag) }) else { continue }
            func part(_ kind: String) throws -> Margin {
                guard let id = references[tag + kind] else { return Margin() }
                let file = relations[id] ?? "", key = tag + file
                if let known = marginParts[key] { return known }
                guard !file.isEmpty, let root = try xml(file), root.name == (top ? "w:hdr" : "w:ftr") else {
                    note("第 \(n) 节的\(label)引用无效或文件损坏，已留空")
                    return Margin()
                }
                let result = try marginPart(root, file, top, "第 \(n) 节的\(label)")
                marginParts[key] = result
                return result
            }
            let normal = try part("default"), title = first ? try part("first") : Margin(), other = even ? try part("even") : Margin()
            // 模型只能单独放一处页码。各类页的文字不同时，把定位段留在各自的页眉页脚里。
            let separate = s.number == nil && normal.number != nil && (title.number == nil || title.number?.text == normal.number?.text)
                && (!even || other.number?.text == normal.number?.text)
            if separate, var number = normal.number {
                number.hidesFirst = first && title.number == nil
                if number.side == .right, other.number?.side == .left { number.side = .outer }
                if number.side == .left, other.number?.side == .right { number.side = .inner }
                s.number = number
            } else if normal.number != nil || title.number != nil || other.number != nil {
                note("第 \(n) 节的\(label)页码不能按原位置单独排放，已并入\(label)")
            }
            // Word 启用不同首页或偶数页却没有可继承的引用时留空。模型中的 nil 会回退到普通页。
            func table(_ part: Margin) -> Table? {
                var table = part.table ?? PageSection.RunningText().running(isHeader: top).every
                if !separate, let number = part.number, let line = PageSection.RunningText(number.text, side: number.side).running(isHeader: top).every?.cells.first?.paragraphs.first {
                    table?.cells[0].paragraphs.insert(line, at: 0)
                }
                return table
            }
            let running = PageSection.Running(every: table(normal), first: first ? table(title) : nil, even: even ? table(other) : nil)
            if top { s.header = running } else { s.footer = running }
            if let distance = mm(node["w:pgMar"], top ? "w:header" : "w:footer") {
                // Word 从纸边量，本软件从正文量。按导出时同样的最小行高折算。
                let height = max(normal.table?.heights.reduce(0, +) ?? 0, 14) * 25.4 / 72
                var gaps = s.runningGaps ?? PageSection.defaultGaps
                gaps[top ? 0 : 1] = max(0, (((top ? page.top : page.bottom) - distance - height) * 10).rounded() / 10)
                s.runningGaps = gaps
            }
        }
    }

    private func marginPart(_ root: XmlNode, _ file: String, _ top: Bool, _ label: String) throws -> Margin {
        var content = try marginBlocks(root, file), result = Margin()
        if root.find("pic:pic") != nil || root.find("v:imagedata") != nil { note("\(label)里的图片没有读入") }
        // 导出时单独放的页码在相对版心定位的段落中，后面还可能有表格和收尾空段。
        if let p = root.children.first, let frame = p["w:pPr"]?["w:framePr"], frame.attributes["w:vAnchor"] == "margin",
           let line = content.first, line.plainText.contains("{页码}"), let x = mm(frame, "w:x"), let y = mm(frame, "w:y"), let width = mm(frame, "w:w") {
            let size = (p.find("w:sz")?.value.flatMap(UInt16.init).map(Double.init) ?? 18) / 2
            let side: PageSection.PageNumber.Side = line.style.align == .left ? .left : line.style.align == .right ? .right : .center
            let inset = side == .center ? 0 : side == .left ? x : page.textWidth - x - width
            let gap = top ? -y - size * 1.2 * 25.4 / 72 : y - (page.height - page.top - page.bottom)
            let color = p.find("w:color")?.value.flatMap { $0.count == 6 && $0 != "000000" ? "#" + $0 : nil }
            result.number = .init(text: line.plainText, side: side, isTop: top, gap: (gap * 10).rounded() / 10, inset: (inset * 10).rounded() / 10, size: size, color: color)
            content.removeFirst()
        }
        while content.last?.content.isEmpty == true { content.removeLast() }
        if content.count == 1, content[0].content.count == 1, case .table(var grid) = content[0].content[0] {
            grid.fillsWidth = true
            result.table = grid
        } else {
            // 普通段落用一格无框表承载，保留页码域、换行和局部格式。
            result.table = PageSection.RunningText().running(isHeader: top).every
            if !content.isEmpty {
                for i in content.indices {
                    content[i].style.size = 9
                    content[i].style.lineSpacing = 1
                }
                result.table?.cells[0].paragraphs = content
            }
        }
        return result
    }

    // MARK: 外观

    /// 样式的继承链，从最底层开始
    private func chain(_ id: String?) -> [XmlNode] {
        var out: [XmlNode] = [], next = id
        while let id = next, let style = styles[id], out.count < 20 { out.insert(style, at: 0); next = style["w:basedOn"]?.value }
        return out
    }

    private func apply(_ node: XmlNode?, to look: inout Look) {
        guard let node else { return }
        for item in node.children {
            switch item.name {
            case "w:rFonts":
                func face(_ key: String) -> String? { item.attributes["w:\(key)Theme"].flatMap { themes[$0] } ?? item.attributes["w:\(key)"] }
                look.cjk = face("eastAsia") ?? look.cjk
                look.latin = face("ascii") ?? look.latin
            case "w:sz": look.size = item.value.flatMap(Double.init).map { $0 / 2 } ?? look.size
            case "w:color": look.color = item.value.flatMap { $0 == "auto" || $0.count != 6 ? nil : "#" + $0.uppercased() }
            case "w:b": look.bold = node.isOn("w:b") ?? false
            case "w:i": look.italic = node.isOn("w:i") ?? false
            case "w:vanish": look.isHidden = node.isOn("w:vanish") ?? false
            case "w:u":
                let type = item.value ?? "single"
                look.underline = type == "none" ? nil : UInt8(WordMap.underlines.firstIndex(of: type) ?? 0)
                look.underlineColor = item.attributes["w:color"].flatMap { look.underline != nil && $0.count == 6 && $0.allSatisfy(\.isHexDigit) ? "#" + $0.uppercased() : nil }
            case "w:vertAlign": look.script = item.value == "superscript" ? 1 : item.value == "subscript" ? -1 : 0
            case "w:position": look.raise = (item.value.flatMap(Double.init) ?? 0) / 2
            default: break
            }
        }
    }

    private func look(ofStyle id: String?) -> Look {
        var look = Look()
        apply(defaults?["w:rPrDefault"]?["w:rPr"], to: &look)
        for style in chain(id ?? normal) { apply(style["w:rPr"], to: &look) }
        return look
    }

    private func look(of run: XmlNode, _ base: Look) -> Look {
        var look = base
        guard let own = run["w:rPr"] else { return look }
        for style in chain(own["w:rStyle"]?.value) { apply(style["w:rPr"], to: &look) }
        apply(own, to: &look)
        return look
    }

    /// 全文用得最多的外观，字号、字体、颜色分开数。
    private func mostUsed(in body: XmlNode) -> Look {
        var sizes: [Double: Int] = [:], cjk: [String: Int] = [:], latin: [String: Int] = [:], colors: [String?: Int] = [:], known: [String?: Look] = [:]
        func visit(_ node: XmlNode, _ base: Look) {
            for child in node.children {
                switch child.name {
                case "w:p":
                    let id = child["w:pPr"]?["w:pStyle"]?.value, base = known[id] ?? look(ofStyle: id)
                    known[id] = base
                    visit(child, base)
                case "w:r":
                    let text = child.all("w:t").map(\.text).joined().filter { $0 != " " }
                    guard !text.isEmpty else { continue }
                    let look = look(of: child, base), wide = text.filter { $0.unicodeScalars.first!.isCJK }.count
                    sizes[look.size, default: 0] += text.count
                    colors[look.color, default: 0] += text.count
                    if wide > 0 { cjk[look.cjk, default: 0] += wide }
                    if text.count > wide { latin[look.latin, default: 0] += text.count - wide }
                case "mc:Fallback", "w:pPr": break
                default: visit(child, base)
                }
            }
        }
        visit(body, Look())
        var out = look(ofStyle: nil)
        out.size = sizes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? out.size
        out.cjk = cjk.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? out.cjk
        out.latin = latin.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? out.latin
        out.color = colors.max { ($0.value, $0.key ?? "~") < ($1.value, $1.key ?? "~") }?.key ?? nil
        return out
    }

    /// 和正文不同的地方。标题用本软件的标题样式，另保留下划线。
    private func format(_ look: Look, for text: String) -> TextFormat {
        var format = look.underlineFormat
        guard !scope.isTitle else { return format }
        let wide = text.contains { $0.unicodeScalars.first!.isCJK }
        if keepsLook || look.size != usual.size, look.size > 0 { format.size = look.size }
        if keepsLook { format.color = look.color } else if look.color != usual.color { format.color = look.color ?? "#000000" }
        if look.bold { format.bold = true }
        if look.italic { format.italic = true }
        if wide, keepsLook || look.cjk != usual.cjk { format.cjkFont = map.macFont(look.cjk) }
        if text.contains(where: { $0.isLetter && !$0.unicodeScalars.first!.isCJK }), keepsLook || look.latin != usual.latin { format.latinFont = map.macFont(look.latin) }
        if look.raise != 0 { format.raise = look.raise }
        format.drop(sameAs: scope.base, mode: .normal)
        return format
    }

    // MARK: 段落

    private func container(_ node: XmlNode, scanning: Bool = false) -> XmlNode? {
        switch node.name {
        case "w:sdt":
            if node["w:sdtPr"]?.find("w:docPartGallery")?.value == "Table of Contents" {
                if !scanning { note("目录没有读入，可以在本软件里重新生成") }
                return nil
            }
            return node["w:sdtContent"]
        case "w:ins", "w:moveTo", "w:customXml", "w:smartTag": return node
        case "mc:AlternateContent": return node["mc:Choice"] ?? node["mc:Fallback"]
        default: return nil
        }
    }

    /// 只展开块级容器，不把单元格、文本框里的段落当成正文分节。
    private func blockNodes(_ body: XmlNode) -> [XmlNode] {
        var out: [XmlNode] = []
        func visit(_ node: XmlNode) {
            for child in node.children {
                if let inner = container(child, scanning: true) { visit(inner) }
                else if child.name != "w:sectPr" { out.append(child) }
            }
        }
        visit(body)
        return out
    }

    private func blocks(_ node: XmlNode) -> [Paragraph] { blocks(node.children[...]) }

    private func blocks(_ nodes: ArraySlice<XmlNode>, inSection: Bool = false) -> [Paragraph] {
        var out: [Paragraph] = []
        var startsColumn = false
        for child in nodes {
            // 前一段只有一个换栏符时，换栏记在这一段上
            let count = out.count
            defer { if startsColumn, out.count > count { out[count].startsColumn = true; startsColumn = false } }
            if child.name == "w:tbl" {
                if let p = tableParagraph(child) { out.append(p) }
                continue
            }
            guard child.name == "w:p" else {
                if let inner = container(child) { out += blocks(inner) }
                continue
            }
            // 只挂节属性的空段和导出时在表格后面补的 1 磅占位段不占正文段落。
            if inSection, child.children.count == 1, let own = child["w:pPr"] {
                if own.children.count == 1, own["w:sectPr"] != nil { continue }
                if own["w:spacing"]?.attributes["w:line"] == "20", own["w:spacing"]?.attributes["w:lineRule"] == "exact",
                   own["w:rPr"]?["w:sz"]?.value == "2", own["w:pageBreakBefore"] == nil {
                    if own["w:sectPr"] != nil { continue }
                    if case .table? = out.last?.content.last { continue }
                }
            }
            let new = paragraph(child)
            if new.count == 1, new[0].startsColumn, new[0].content.isEmpty, new[0].figure == nil { startsColumn = true } else { out += new }
        }
        return out
    }

    private static let headings: [ParagraphKind] = [.heading1, .heading2, .heading3]

    private func kind(_ style: String?, _ properties: [XmlNode]) -> ParagraphKind {
        for style in chain(style).reversed() {
            let name = (style["w:name"]?.value ?? "").lowercased().swapping("标题", for: "heading").swapping(" ", for: "")
            if name == "title" || name == "heading" { return .bigTitle }
            if name == "subtitle" || name == "副heading" { return .subtitle }
            if name.hasPrefix("heading"), let n = Int(name.dropFirst(7)) { return n >= 1 && n <= 3 ? Self.headings[n - 1] : .smallTitle }
        }
        if let level = properties.last(where: { $0["w:outlineLvl"] != nil })?["w:outlineLvl"]?.value.flatMap(Int.init), (0..<9).contains(level) { return level < 3 ? Self.headings[level] : .smallTitle }
        return .body
    }

    private func paragraph(_ node: XmlNode) -> [Paragraph] {
        let own = node["w:pPr"], styleId = own?["w:pStyle"]?.value
        let properties = [defaults?["w:pPrDefault"]?["w:pPr"]].compactMap { $0 } + chain(styleId ?? normal).compactMap { $0["w:pPr"] } + [own].compactMap { $0 }
        if own?["w:rPr"]?["w:del"] != nil, node.all("w:r").isEmpty { return [] }
        let kind = isInMargin ? .body : kind(styleId, properties)
        var style = table.resolve(StyleFeature(kind: kind))
        if kind == .body { indent(&style, properties) }
        if let align = properties.last(where: { $0["w:jc"] != nil })?["w:jc"]?.value { style.align = ["center": .center, "right": .right, "end": .right, "left": .left, "start": .left][align] ?? .justify }

        let outer = scope, isInContents = fields.contains { $0.dropsResult && !$0.isEq }
        scope = Scope(look: look(ofStyle: styleId), isTitle: kind.isTitleLike, base: style)
        defer { scope = outer }
        let label = listLabel(properties)
        if let label, !label.bullet {
            issues["自动编号已经变成普通文字"] = 1
            emit([.text(label.text, .normal)])
        }
        let bullet = label?.bullet == true
        inlines(node)
        let after = scope.after, hasFigure = scope.figure != nil
        let pages = (scope.pages + [scope.out.items]).map(Self.tidied)
        if pages.count == 1, pages[0].isEmpty, !after.isEmpty || isInContents, !hasFigure { return after }
        var out: [Paragraph] = []
        for (n, content) in pages.enumerated() {
            // 单独一个分页符占一段时，不留空段
            if content.isEmpty, pages.count > 1, n < pages.count - 1 { continue }
            var p = Paragraph(kind: kind, content: content, style: style)
            if n == 0, bullet { p.item = .bullet }
            let isColumn = n > 0 && scope.columnBreaks[n - 1]
            p.startsColumn = isColumn
            p.startsPage = n > 0 && !isColumn || node["w:pPr"]?.isOn("w:pageBreakBefore") == true
            p.keepsNext = n == pages.count - 1 && node["w:pPr"]?.isOn("w:keepNext") == true
            out.append(p)
        }
        out[out.count - 1].figure = scope.figure
        return out + after
    }

    /// 去掉段末看不见的空格，以及 Word 为了让公式跟着文字走而放的零宽空格
    private static func tidied(_ content: [Inline]) -> [Inline] {
        var out = content
        while let run = out.last?.run, run.format.underline != true, let last = run.text.last, " \u{200B}".contains(last) {
            out.removeLast()
            if run.text.count > 1 { out.append(.run(String(run.text.dropLast()), run.mode, run.format)) }
        }
        return out
    }

    private func indent(_ style: inout ParagraphStyle, _ properties: [XmlNode]) {
        var values: [String: Double] = [:]
        for case let ind? in properties.map({ $0["w:ind"] }) {
            for (key, value) in ind.attributes { if let v = Double(value) { values[key] = v } }
            // 后写的按磅算的首行缩进不受前面按字数写的影响
            if ind.attributes["w:firstLine"] != nil, ind.attributes["w:firstLineChars"] == nil { values["w:firstLineChars"] = nil; values["w:hanging"] = nil; values["w:hangingChars"] = nil }
            if ind.attributes["w:hanging"] != nil { values["w:firstLine"] = nil; values["w:firstLineChars"] = nil }
        }
        func length(_ names: [String]) -> Double {
            for name in names {
                if let chars = values[name + "Chars"], chars != 0 { return chars / 100 }
                if let twips = values[name] { return twips / 20 / usual.size }
            }
            return 0
        }
        func tidy(_ v: Double) -> Double { (min(max(v, 0), 20) * 10).rounded() / 10 }
        // 悬挂缩进改成从悬挂的位置起，整段左对齐
        style.leftIndent = tidy(length(["w:left", "w:start"]) - length(["w:hanging"]))
        style.firstLineIndent = tidy(length(["w:firstLine"]))
        style.rightIndent = tidy(length(["w:right", "w:end"]))
        for tab in properties.flatMap({ $0["w:tabs"]?.all("w:tab") ?? [] }) {
            guard let position = tab.attributes["w:pos"].flatMap(Double.init).map({ ($0 / 1440 * 254).rounded() / 10 }), position > 0 else { continue }
            style.tabs.removeAll { abs($0.position - position) < 0.2 }
            if tab.value != "clear" { style.tabs.append(TabStop(position, ["center": .center, "right": .right, "end": .right, "decimal": .decimal, "bar": .bar][tab.value ?? ""] ?? .left)) }
        }
        style.tabs.sort { $0.position < $1.position }
    }

    /// 自动编号写成文字。返回是不是项目符号。
    func listLabel(_ properties: [XmlNode]) -> (text: String, bullet: Bool)? {
        guard !isInMargin, let list = properties.last(where: { $0["w:numPr"]?["w:numId"] != nil })?["w:numPr"], let id = list["w:numId"]?.value, let abstract = numbers[id] else { return nil }
        let level = properties.last { $0["w:numPr"]?["w:ilvl"] != nil }?["w:numPr"]?["w:ilvl"]?.value.flatMap(Int.init) ?? 0
        guard (0...8).contains(level), let definition = levels[abstract]?[level] else { return nil }
        func format(_ n: Int) -> String { levels[abstract]?[n]?["w:numFmt"]?.value ?? "decimal" }
        if format(level) == "bullet" { return (definition["w:lvlText"]?.value ?? "•", true) }
        // 同一个列表换了起始号的，第一次用到时重新数
        if let start = starts[id]?[level], (0...65535).contains(start) { counters[abstract, default: [:]][level] = start - 1; starts[id]?[level] = nil }
        func start(_ n: Int) -> Int { levels[abstract]?[n]?["w:start"]?.value.flatMap(UInt16.init).map(Int.init) ?? 1 }
        counters[abstract, default: [:]][level] = (counters[abstract]?[level] ?? start(level) - 1) + 1
        for deeper in (counters[abstract] ?? [:]).keys where deeper > level { counters[abstract]?[deeper] = nil }
        var text = definition["w:lvlText"]?.value ?? ""
        for n in 0...level where text.contains("%\(n + 1)") {
            text = text.swapping("%\(n + 1)", for: NumberFormat.numeral(counters[abstract]?[n] ?? start(n), Self.numerals[format(n)] ?? .arabic))
        }
        return text.isEmpty ? nil : (text, false)
    }

    // MARK: 行内内容

    /// 域的代码和结果、普通内容都从这里走。
    private func emit(_ content: [Inline]) {
        for n in fields.indices.reversed() {
            if !fields[n].isResult { fields[n].code += content; return }
            if fields[n].dropsResult { return }
        }
        scope.out.add(content)
    }

    private func inlines(_ node: XmlNode) {
        for child in node.children {
            switch child.name {
            case "w:r": run(child)
            case "m:oMathPara", "m:oMath":
                var reader = OfficeMathReader()
                reader.look = { [self] r in
                    let own = look(of: r, Look())
                    var format = own.underlineFormat
                    if !scope.isTitle, let color = own.color, color != usual.color, color != "#000000" { format.color = color }
                    return format
                }
                let content = reader.convert(child)
                reader.problems.forEach(note)
                emit(content)
            case "w:hyperlink", "w:ins", "w:moveTo", "w:smartTag", "w:customXml", "w:sdtContent", "w:dir", "w:bdo": inlines(child)
            case "w:sdt": if let inner = child["w:sdtContent"] { inlines(inner) }
            case "w:fldSimple":
                fields.append(Field(code: [.text(child.attributes["w:instr"] ?? "", .normal)]))
                startResult()
                inlines(child)
                endField()
            case "w:del", "w:moveFrom": note("修订中删除的内容没有读入")
            case "mc:AlternateContent": alternate(child)
            default: break
            }
        }
    }

    /// 脚注、尾注的内容在另一个文件里，按编号找
    private var noteFiles: [String: XmlNode] = [:]
    private func footnote(_ node: XmlNode) {
        let isEnd = node.name == "w:endnoteReference", tag = isEnd ? "endnote" : "footnote", file = "word/\(tag)s.xml"
        guard !isInMargin, let id = node.attributes["w:id"] else { return }
        if noteFiles[file] == nil { noteFiles[file] = (try? xml(file)) ?? XmlNode("w:\(tag)s") }
        guard let body = noteFiles[file]!.all("w:" + tag).first(where: { $0.attributes["w:id"] == id }) else { return }
        let outer = scope, own = relations, open = fields
        relations = (try? targets("word/_rels/\(tag)s.xml.rels")) ?? [:]
        (scope, fields) = (Scope(), [])
        var rows = blocks(body).map(\.content)
        (scope, relations, fields) = (outer, own, open)
        // 编号后面的空格是 Word 自己加的
        if case .text(let s, let mode)? = rows.first?.first { rows[0][0] = .text(String(s.drop { $0.isWhitespace }), mode) }
        if rows.first?.first?.run?.text.isEmpty == true || rows.first?.first == .tab { rows[0].removeFirst() }
        emit([.note(Note(isEnd: isEnd, rows: rows.isEmpty ? [[]] : rows))])
    }

    private func startResult() {
        guard let n = fields.indices.last else { return }
        let code = fields[n].code.map(\.plainText).joined().trimmedSpaces(), name = code.prefix { $0.isLetter }.uppercased()
        fields[n].isResult = true
        fields[n].isEq = name == "EQ"
        fields[n].page = isInMargin ? ["PAGE": "{页码}", "NUMPAGES": "{总页数}"][name] : nil
        fields[n].dropsResult = fields[n].isEq || fields[n].page != nil || name == "TOC"
        if name == "TOC" { note("目录没有读入，可以在本软件里重新生成") }
    }

    private func endField() {
        if fields.last?.isResult == false { startResult() }
        guard let field = fields.popLast() else { return }
        if field.isEq { emit(EqField.convert(field.code)) } else if let page = field.page { emit([.text(page, .normal)]) }
    }

    private func run(_ node: XmlNode) {
        let look = look(of: node, scope.look)
        guard !look.isHidden else { return }
        for child in node.children {
            switch child.name {
            case "w:t": text(child.text, look)
            case "w:instrText": instruction(child.text, look.script)
            case "w:fldChar":
                switch child.attributes["w:fldCharType"] {
                case "begin": fields.append(Field())
                case "separate": startResult()
                case "end": endField()
                default: break
                }
            case "w:tab", "w:ptab":
                if look.underline != nil { blank(4) } else { emit([.tab]) }
            case "w:br", "w:cr":
                switch child.attributes["w:type"] {
                case let type? where ["page", "column"].contains(type) && !isInTable && !isInMargin && fields.isEmpty:
                    scope.columnBreaks.append(type == "column")
                    scope.pages.append(scope.out.items)
                    scope.out = MathList()
                case "page", "column": break
                default: emit([.softBreak])
                }
            case "w:noBreakHyphen": text("-", look)
            case "w:sym":
                guard let code = child.attributes["w:char"].flatMap({ UInt32($0, radix: 16) }) else { continue }
                let font = child.attributes["w:font"] ?? "", unit = UInt16(truncatingIfNeeded: code < 0xf000 ? code | 0xf000 : code)
                if let known = symbols.character(unit, font: font) { emit([.text(known, .math)]) }
                else if code < 0xe000, let u = Unicode.Scalar(code) { text(String(u), look) }
                else { note("“\(font)”字体里的特殊符号没有读入") }
            case "w:object": object(child)
            case "w:pict": picture(child)
            case "w:drawing": drawing(child)
            case "mc:AlternateContent": alternate(child)
            case "w:ruby": child["w:rubyBase"].map(inlines)
            case "w:footnoteReference", "w:endnoteReference": footnote(child)
            case "w:rPr":
                if child["w:em"].map({ $0.value != "none" }) == true { note("着重号没有读入") }
                if child.isOn("w:strike") == true { note("删除线没有读入") }
            default: break
            }
        }
    }

    /// 域的代码。EQ 域里的平方、下标常常只靠字的上下标格式，要变成公式的上下标；命令和括号、逗号不能动
    private static let command = try! TextPattern("\\\\[A-Za-z]*[0-9]*$")
    private func instruction(_ text: String, _ script: Int) {
        let before = fields.last?.code.map(\.plainText).joined() ?? ""
        guard script != 0, !before.isEmpty, !text.contains("\\"), !Self.command.isFound(in: before) else { return emit([.text(text, .normal)]) }
        var inner = MathList()
        func flush() {
            if !inner.items.isEmpty { emit([script > 0 ? .script(sup: inner.items, sub: nil) : .script(sup: nil, sub: inner.items)]) }
            inner = MathList()
        }
        for c in text { if "(),; ".contains(c) { flush(); emit([.text(String(c), .normal)]) } else { inner.addText(String(c)) } }
        flush()
    }

    private func blank(_ width: Double) {
        if fields.isEmpty, case .blank(let old)? = scope.out.items.last { scope.out.replaceLast(.blank(old + width)) } else { emit([.blank(width)]) }
    }

    private func text(_ s: String, _ look: Look) {
        guard !s.isEmpty else { return }
        // 符号字体里的字存成了私有编码
        if s.unicodeScalars.contains(where: { (0xf000...0xf0ff).contains($0.value) }) {
            for u in s.unicodeScalars {
                if (0xf000...0xf0ff).contains(u.value) {
                    if let known = symbols.character(UInt16(u.value), font: look.latin) ?? symbols.character(UInt16(u.value), font: "Symbol") { emit([.text(known, .math)]) } else { note("“\(look.latin)”字体里的特殊符号没有读入") }
                } else { text(String(u), look) }
            }
            return
        }
        let hasWide = s.contains { $0.unicodeScalars.first!.isCJK }
        if look.underline != nil, s.allSatisfy(\.isWhitespace) {
            let width = s.reduce(0.0) { $0 + ($1 == "\u{3000}" ? 1 : 0.5) }
            if width >= 1 { return blank(width) }
        }
        if look.script != 0, !s.allSatisfy(\.isWhitespace) {
            var inner = MathList()
            inner.addText(s.filter { $0 != " " }, look.underlineFormat)
            return emit([look.script > 0 ? .script(sup: inner.items, sub: nil) : .script(sup: nil, sub: inner.items)])
        }
        var format = format(look, for: s)
        // 斜体字母是数学里的量，单词和句子不算
        if look.italic, !hasWide, s.contains(where: \.isLetter), s.split(whereSeparator: { !$0.isLetter }).allSatisfy({ $0.count < 4 }), s.split(separator: " ").count < 4 {
            format.italic = nil
            format.latinFont = nil
            var inner = MathList()
            inner.addText(s.filter { $0 != " " }, format)
            return emit(inner.items)
        }
        emit([.run(s, .normal, format)])
    }

    // MARK: 图片和对象

    private func alternate(_ node: XmlNode) {
        // 新式写法里有图片或文本框就用它，否则看旧式写法里有没有图片
        if let choice = node["mc:Choice"], choice.find("pic:pic") != nil || choice.find("w:txbxContent") != nil {
            for child in choice.children { if child.name == "w:drawing" { drawing(child) } else if child.name == "w:r" { run(child) } }
        } else if let old = node["mc:Fallback"], let pict = old.find("w:pict"), Self.image(in: pict) != nil { picture(pict) }
        else { note("Word 里画的图形没有读入") }
    }

    /// 文本框的内容排在这一段后面，用带框的特殊段落。
    private func textBox(_ node: XmlNode) {
        let outer = scope
        let content = blocks(node).filter { !$0.content.isEmpty }
        scope = outer
        scope.after += content.map { p in
            var p = p
            if p.kind == .body, !p.content.contains(where: { if case .table = $0 { true } else { false } }) {
                p.kind = .special
                p.item = .none
                p.style = p.style.adopting(table.resolve(p.feature))
            }
            return p
        }
        // 页眉页脚里的文本框多半只放页码
        if !isInMargin { note("文本框改成了带框的段落") }
    }

    private func drawing(_ node: XmlNode) {
        guard let place = node["wp:inline"] ?? node["wp:anchor"] else { return }
        func all(_ node: XmlNode, _ name: String) -> [XmlNode] { node.children.flatMap { $0.name == name ? [$0] : all($0, name) } }
        let texts = all(place, "w:txbxContent"), images = all(place, "pic:pic")
        texts.forEach(textBox)
        guard !images.isEmpty else {
            if texts.isEmpty { note(place.find("c:chart") != nil ? "Word 图表没有读入" : "Word 里画的图形没有读入") }
            return
        }
        for image in images {
            guard let blip = image.find("a:blip") else { continue }
            let extent = images.count == 1 ? place["wp:extent"] : image.find("a:ext")
            func points(_ key: String) -> Double { (extent?.attributes[key].flatMap(Double.init) ?? 0) / 12700 }
            var width = points("cx"), height = points("cy")
            if width < 1 || height < 1 { (width, height) = (100, 100) }
            let crop = image.find("a:srcRect").map { r in ["l", "t", "r", "b"].map { (r.attributes[$0].flatMap(Double.init) ?? 0) / 100_000 } }
            if let turn = image.find("a:xfrm")?.attributes["rot"], turn != "0" { note("旋转过的图片按没有旋转放") }
            guard let name = figure(blip.attributes["r:embed"], width, height, crop) else { continue }
            if place.name == "wp:anchor", images.count == 1, isBeside(place, width), scope.figure == nil, !isInTable { scope.figure = name } else { emit([.figure(name)]) }
        }
    }

    /// 文字绕着它排、靠右而且不到半页宽的图，本软件也放在右边；其余的和文字一起排。
    private func isBeside(_ anchor: XmlNode, _ width: Double) -> Bool {
        guard anchor["wp:wrapSquare"] ?? anchor["wp:wrapTight"] ?? anchor["wp:wrapThrough"] != nil else { return false }
        let room = page.textWidth / 25.4 * 72, place = anchor["wp:positionH"]
        let left = place?.find("wp:posOffset").flatMap { Double($0.text) }.map { $0 / 12700 } ?? 0
        return width < room / 2 && (place?.find("wp:align")?.text == "right" || left + width / 2 > room / 2)
    }

    private static func size(_ shape: XmlNode?) -> (width: Double, height: Double) {
        var out = (width: 0.0, height: 0.0)
        for item in (shape?.attributes["style"] ?? "").split(separator: ";") {
            let pair = item.split(separator: ":").map { $0.trimmedSpaces() }
            guard pair.count == 2, ["width", "height"].contains(pair[0]) else { continue }
            let units = ["pt": 1.0, "in": 72, "cm": 72 / 2.54, "mm": 72 / 25.4, "px": 0.75]
            let value = (Double(pair[1].prefix { $0.isNumber || $0 == "." }) ?? 0) * (units[String(pair[1].suffix(2))] ?? 1)
            if pair[0] == "width" { out.width = value } else { out.height = value }
        }
        return out.width > 1 && out.height > 1 ? out : (100, 100)
    }

    /// 旧式写法里图片的编号。画的图形也可能带一个空的 imagedata
    private static func image(in node: XmlNode) -> String? { node.find("v:imagedata").flatMap { $0.attributes["r:id"] ?? $0.attributes["r:pict"] } }

    private func picture(_ node: XmlNode) {
        if let text = node.find("w:txbxContent") { return textBox(text) }
        guard let id = Self.image(in: node) else { return note("Word 里画的图形没有读入") }
        let size = Self.size(node.find("v:shape") ?? node.find("v:rect"))
        if let name = figure(id, size.width, size.height, nil) { emit([.figure(name)]) }
    }

    private func object(_ node: XmlNode) {
        let ole = node.find("o:OLEObject"), kind = ole?.attributes["ProgID"] ?? ""
        if let file = ole?.attributes["r:id"].flatMap({ relations[$0] }), let data = try? self.file(file), let formula = MathType.formula(object: data) ?? (ole?.attributes["rtf:native"] == "1" ? MathType.formula(native: Array(data)) : nil) {
            formula.problems.forEach(note)
            return emit(formula.content)
        }
        if kind.hasPrefix("Equation") { note("有的 MathType 公式读不懂，换成了图片") }
        picture(node)
    }

    /// 登记一张图，返回它的名字。
    private func figure(_ id: String?, _ width: Double, _ height: Double, _ crop: [Double]?) -> String? {
        let name = "图\(figures.count + 1)"
        var figure = Figure(width: width, height: height)
        let isCropped = crop?.contains { $0 > 0.001 } == true
        if isInMargin { figures[name] = figure; return name }
        if let file = id.flatMap({ relations[$0] }), !isCropped, let known = pictureNames[file] {
            figure.pictures = [.init(name: known, frame: [0, 0, width, height])]
        } else if let file = id.flatMap({ relations[$0] }), let data = try? self.file(file), let usable = usable(data, crop: isCropped ? crop : nil) {
            let picture = "图片\(pictures.count + 1)"
            pictures[picture] = usable
            if !isCropped { pictureNames[file] = picture }
            figure.pictures = [.init(name: picture, frame: [0, 0, width, height])]
            if isCropped && Metafile.recognizes(data) { figure.pictures?[0].crop = crop }
        } else {
            // 留一个同样大小的框，提醒这里少一张图
            let ext = id.flatMap { relations[$0] }.map { ($0.split(separator: "/").last ?? "").split(separator: ".", omittingEmptySubsequences: false).dropFirst().last?.uppercased() ?? "" } ?? ""
            note(ext.isEmpty ? "链接到外部的图片没有读入" : "\(ext) 格式的图片不能显示，留了空框")
            figure.shapes = [.init(kind: .polygon, points: [[0, 0], [width, 0], [width, height], [0, height]], dashed: true, color: "#8A93A5")]
        }
        figures[name] = figure
        return name
    }

    private func usable(_ data: Data, crop: [Double]?) -> Data? {
        if Metafile.recognizes(data) {
            return Metafile.decode(data, map: symbols, note: note) == nil ? nil : data
        }
        guard Host.services.pixels(of: data) != nil else { return nil }
        return crop.map { Self.cropped(data, $0) } ?? data
    }

    private static func cropped(_ data: Data, _ crop: [Double]) -> Data {
        guard let size = Host.services.pixels(of: data) else { return data }
        let w = Double(size.width), h = Double(size.height)
        let part = CGRect(x: crop[0] * w, y: crop[1] * h, width: (1 - crop[0] - crop[2]) * w, height: (1 - crop[1] - crop[3]) * h)
        guard part.width >= 1, part.height >= 1 else { return data }
        return Host.services.png(data, crop: part) ?? data
    }

    // MARK: 表格

    private func tableParagraph(_ node: XmlNode) -> Paragraph? {
        let outer = isInTable
        isInTable = true
        defer { isInTable = outer }
        let rows = node.all("w:tr") + node.all("w:sdt").compactMap { $0["w:sdtContent"] }.flatMap { $0.all("w:tr") }
        var widths = node["w:tblGrid"]?.all("w:gridCol").map { ($0.attributes["w:w"].flatMap(Double.init) ?? 0) / 20 } ?? []
        var cells: [Table.Cell] = [], heights: [Double] = [], open: [Int: Int] = [:]
        let property = node["w:tblPr"], ownLines = property?["w:tblBorders"]
        let lines = ownLines ?? chain(property?["w:tblStyle"]?.value).last { $0["w:tblPr"]?["w:tblBorders"] != nil }?["w:tblPr"]?["w:tblBorders"]
        func isDrawn(_ node: XmlNode?) -> Bool { node.map { !["nil", "none"].contains($0.value ?? "none") } ?? false }

        for (r, row) in rows.enumerated() {
            var column = row["w:trPr"]?["w:gridBefore"]?.value.flatMap(Int.init) ?? 0
            if !(0..<4096).contains(column) { column = 0 }
            heights.append((row["w:trPr"]?["w:trHeight"]?.value.flatMap(Double.init) ?? 0) / 20)
            for cell in row.children.flatMap({ $0.name == "w:tc" ? [$0] : $0.name == "w:sdt" ? $0["w:sdtContent"]?.all("w:tc") ?? [] : [] }) {
                let own = cell["w:tcPr"]
                // 跨列数来自文件，不能直接拿来相加或扩充数组。
                let raw = own?["w:gridSpan"]?.value.flatMap(Int.init) ?? 1
                let span = raw > 0 && raw <= 4096 - column ? raw : 1, end = column + span
                defer { column = end }
                while widths.count < end { widths.append((own?["w:tcW"]?.attributes["w:w"].flatMap(Double.init) ?? 1000) / 20 / Double(span)) }
                if let merge = own?["w:vMerge"], merge.value ?? "continue" == "continue", let above = open[column] { cells[above].rowEnd = r + 1; continue }
                open[column] = nil
                var content = blocks(cell)
                if content.isEmpty {
                    content = [Paragraph(kind: .body, content: [], style: table.resolve(StyleFeature(kind: .body)))]
                    content[0].style.firstLineIndent = 0
                }
                var new = Table.Cell(column: column, row: r, columnEnd: end, rowEnd: r + 1, paragraphs: content)
                if own?["w:vMerge"]?.value == "restart" { open[column] = cells.count }
                if let fill = own?["w:shd"]?.attributes["w:fill"], fill.count == 6, fill.uppercased() != "FFFFFF" { new.fill = "#" + fill.uppercased() }
                let sides = own?["w:tcBorders"]
                new.borders = ["left", "top", "right", "bottom"].map { side in
                    if let line = sides?["w:" + side] { return isDrawn(line) }
                    let isOuter = side == "left" ? column == 0 : side == "right" ? end >= widths.count : side == "top" ? r == 0 : r == rows.count - 1
                    return isDrawn(lines?["w:" + (isOuter ? side : side == "left" || side == "right" ? "insideV" : "insideH")])
                }
                for (side, name) in [(4, "w:tl2br"), (5, "w:tr2bl")] where isDrawn(sides?[name]) { new.setLine(side, .standard) }
                cells.append(new)
            }
        }
        guard !cells.isEmpty else { return nil }
        // 比版心宽的整体缩小
        let room = page.textWidth / 25.4 * 72, total = widths.reduce(0, +)
        widths = widths.map { max($0, 6) * (total > room ? room / total : 1) }
        var style = table.resolve(StyleFeature(kind: .body))
        style.firstLineIndent = 0
        style.align = property?["w:jc"]?.value == "center" ? .center : .left
        var grid = Table(widths: widths, heights: heights, cells: cells)
        if let mark = rows.first?["w:trPr"]?["w:tblHeader"], !["0", "false", "off"].contains(mark.value ?? "") { grid.repeatsHeader = true }
        return Paragraph(kind: .body, content: [.table(grid)], style: style)
    }
}

public extension Document {
    /// 读 Word 文件。notes 列出没能照样读进来的内容。
    static func docx(_ data: Data, name: String, styles: ParagraphStyleTable, map: WordMap = WordMap(), symbols: WsdMap = WsdMap()) throws -> (document: Document, notes: [String]) {
        try DocxImport.document(data, name: name, styles: styles, map: map, symbols: symbols)
    }
    /// Word 文件是 zip 包
    static func isDocx(_ data: Data) -> Bool { data.prefix(4).elementsEqual([0x50, 0x4B, 3, 4]) }
}
