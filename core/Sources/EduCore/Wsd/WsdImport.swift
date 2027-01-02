import CoreBase
/// 把解析好的 .wsd 转成可以编辑的文档。
///
/// 每个字符或对象正好对应行内内容的一个单位，写回时靠这个对应关系找到原来的字体和对象。
struct WsdImport {
    struct Result {
        var origins: [UUID: WsdSource.Origin] = [:]
        var objects: [String: WsdObject] = [:]
        var tables: [String: Table] = [:]
        var figures: [String: Figure] = [:]
        var canvasInsets: [String: CGPoint] = [:]
        var canvasFormulaInfos: [String: WsdSource.CanvasFormulaInfo] = [:]
        var cells: [WsdBox] = []
        var cellPages: [Int] = [], pageStarts: [(id: UUID, page: Int)] = []
        var page = PageSetup()
        var master: UInt16?
        var grids: [String: WsdTable] = [:]
        var fixed: [UUID: Paragraph] = [:]
        var sections = 0
        var notes: [String] = []
    }

    var file: WsdFile
    let map: WsdMap
    /// 同一份文件每次打开都得到同样的段落编号，崩溃恢复后才能和原文件对上
    let stamp: UInt64
    var scheme: [UInt32] = []
    /// 换好的标题装饰，用同一个的段落共用一份
    private struct OrnamentKey: Hashable { var edge: UInt16, scheme: [UInt32] }
    private var ornaments: [OrnamentKey: Ornament?] = [:]
    var result = Result()
    var pictures: [String: Data] = [:]
    private var lines: [UUID: (line: WsdLine, cell: Int?, scheme: [UInt32])] = [:]
    /// 不能显示的内容和次数
    var issues: [String: Int] = [:]
    /// 正在读背景，里面的页码可以直接换成数字
    private var isBackdrop = false

    var styles: WsdStyles { file.styles }

    static func document(_ data: Data, name: String, map: WsdMap) throws -> Document {
        let bytes = [UInt8](data), file = try WsdFile(data), stamp = stamp(of: bytes)
        var work = WsdImport(file: file, map: map, stamp: stamp)
        var document = try work.build(name: name)
        for p in document.paragraphs {
            work.remember(p)
            if work.result.fixed[p.id] != nil { work.result.fixed[p.id] = p }
        }
        work.result.notes = work.issues.sorted { $0.key < $1.key }.map { $0.value > 1 ? "\($0.key)（\($0.value) 处）" : $0.key }
        work.result.figures = document.figures
        work.result.page = document.page
        document.source = WsdSource(data: data, map: map, bytes: bytes, file: file, result: work.result, document: document)
        return document
    }

    static func stamp(of bytes: [UInt8]) -> UInt64 { bytes.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } }

    init(file: WsdFile, map: WsdMap, stamp: UInt64) { (self.file, self.map, self.stamp) = (file, map, stamp) }

    mutating func note(_ text: String) { issues[text, default: 0] += 1 }

    /// 全部内容定下来以后，记住每段打开时的样子。
    private mutating func remember(_ p: Paragraph) {
        if let place = lines[p.id] { result.origins[p.id] = .init(line: place.line, paragraph: p, cell: place.cell, scheme: place.scheme) }
        for case .table(let table) in p.content { table.cells.flatMap(\.paragraphs).forEach { remember($0) } }
    }

    func id(at offset: Int) -> UUID {
        let a = withUnsafeBytes(of: stamp.bigEndian, Array.init), b = withUnsafeBytes(of: UInt64(offset).bigEndian, Array.init)
        return UUID(uuid: (a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]))
    }

    private mutating func keep(_ o: WsdObject) -> String {
        let key = String(stamp, radix: 36) + "-" + String(o.range.lowerBound)
        result.objects[key] = o
        return key
    }

    // MARK: 整篇

    mutating func build(name: String) throws -> Document {
        var document = Document(name: name, styles: ParagraphStyleTable())
        var texts = 0
        for (n, page) in file.pages.enumerated() {
            let master = styles.formats[page.format]?.master ?? styles.masters.keys.min()
            let setup = master.flatMap { styles.masters[$0] }
            scheme = setup.flatMap { styles.schemes[$0.scheme] } ?? styles.schemes.min { $0.key < $1.key }?.value ?? []
            let first = document.paragraphs.count
            if n == 0 {
                if let setup {
                    document.page = Self.page(setup.numbers)
                    document.page.gutter = Double(setup.gutter) / 400
                }
                document.page.keepsQuestions = false
                result.master = master
            } else if let setup {
                let page = Self.page(setup.numbers), used = document.page
                if (page.width, page.height) != (used.width, used.height) { note("后面的页面用了另一种纸张，按第一页的显示") }
            }
            if page.kind == .drawing || page.canvases.contains(where: { !$0.shapes.isEmpty }) {
                drawing(page, into: &document, setup: document.page)
            }
            if let body = page.body {
                texts += 1
                if let columns = body.cells.first?.columns, texts == 1 {
                    document.page.columns = columns
                    if let gap = body.cells.first?.gaps.first { document.page.columnGap = Double(gap) / 10 }
                }
                if Set(body.cells.map(\.columns)).count > 1 { note("同一页里各部分的栏数不同，按第一部分的栏数显示") }
                add(body, page: n, to: &document)
            }
            guard first < document.paragraphs.count else { continue }
            result.pageStarts.append((document.paragraphs[first].id, n))
            if n > 0 { document.paragraphs[first].startsPage = true }
            document.paragraphs[first].section = section(page, isFirst: n == 0, into: &document)
        }
        if document.paragraphs.isEmpty { document.paragraphs = [Paragraph(kind: .body, content: [], style: ParagraphStyle())] }
        markQuestions(&document.paragraphs)
        WsdLink.restore(&result.figures, &pictures)
        document.pictures = pictures
        document.figures = result.figures
        document.styles = templates(document.paragraphs)
        document.playback = styles.play.playback
        document.mathLook = styles.mathLook
        // 每一页的换页效果都一样时算整份文档的，否则写在各节里
        let turns = result.pageStarts.map { file.pages[$0.page].turn }
        if let first = turns.first, let turn = first, turns.allSatisfy({ $0 == turn }) { document.playback!.turn = PageTurn(wsd: turn) }
        document.edition = Edition(exam: styles.examFlags, space: styles.spaceFlags, table: styles.hidden)
        if file.version < WsdWriter.oldestVersion {
            note("文件来自较早的版本，只能打开，不能写回 .wsd")
        } else if file.ending != .lengthMarker {
            note("文件末尾校验异常或含未识别数据，只能打开，不能写回 .wsd")
        }
        return document
    }

    static func page(_ numbers: [Int]) -> PageSetup {
        var page = PageSetup()
        let mm = numbers.map { Double($0) / 400 }
        (page.width, page.height, page.left, page.top, page.right, page.bottom) = (mm[0], mm[1], mm[2], mm[3], mm[4], mm[5])
        page.name = switch (mm[0].rounded(), mm[1].rounded()) {
        case (210, 297): "A4 纵向"
        case (297, 210): "A4 横向"
        case (420, 297): "A3 横向"
        case (297, 420): "A3 纵向"
        case (182, 257): "B5 纵向"
        default: "自定义"
        }
        return page
    }

    private mutating func add(_ body: WsdTable, page: Int, to document: inout Document) {
        if body.columns <= 1 {
            for cell in body.cells {
                for whole in cell.box.lines {
                    let (line, play) = stripped(whole, PlayRule.self, PlayRule.keyword)
                    var p = paragraph(line)
                    p.play = play
                    lines[p.id] = (line, result.cells.count, scheme)
                    document.paragraphs.append(p)
                }
                result.cells.append(cell.box)
                result.cellPages.append(page)
            }
            return
        }
        // 整页是一张多列的表，例如教案
        let key = String(stamp, radix: 36) + "-body-" + String(result.tables.count)
        var whole = table(body, origin: key)
        whole.fillsPage = true
        result.tables[key] = whole
        var p = Paragraph(kind: .body, content: [.table(whole)], style: ParagraphStyle())
        p.id = id(at: body.cells.first?.box.countAt ?? 0)
        p.style.lineSpacing = 1
        result.fixed[p.id] = p
        document.paragraphs.append(p)
    }

    /// 从带类别的题目开始，到题干、答案、解析、留白以外的段落为止算一道题。
    private func markQuestions(_ paragraphs: inout [Paragraph]) {
        var current: QuestionRef?
        for i in paragraphs.indices {
            if paragraphs[i].question != nil {
                current = paragraphs[i].question
            } else if paragraphs[i].kind.isQuestionPart {
                paragraphs[i].question = current
            } else {
                current = nil
            }
        }
    }

    /// 先取文件里的段落模板，没有的特征用文中第一次出现的外观。
    mutating func templates(_ paragraphs: [Paragraph]) -> ParagraphStyleTable {
        var table = ParagraphStyleTable()
        // 模板没有用到正文里，不计入提示
        let known = issues
        defer { issues = known }
        for t in styles.templates where styles.paragraphs[t.paragraph] != nil && styles.fonts[t.font] != nil {
            var line = WsdLine()
            (line.font, line.style, line.leading, line.minimumHeight) = (t.font, t.paragraph, t.leading, t.minimumHeight)
            var p = paragraph(line)
            lines[p.id] = nil
            p.style.emptyFont = nil
            let feature = feature(of: t, p)
            if table.definition(for: feature) == nil { table.register(p.style, for: feature) }
        }
        for p in paragraphs where table.definition(for: p.feature) == nil { table.register(p.style, for: p.feature) }
        return table
    }

    /// 模板用在哪种段落上。类型、级别和编号看段落样式；属于哪类试题、是不是选项只写在特征码里。
    func feature(of t: WsdStyles.Template, _ p: Paragraph) -> StyleFeature {
        var feature = p.feature
        guard file.version >= 0x2000230, feature.kind.isQuestionPart else { return feature }
        feature.category = QuestionClass(rawValue: Int(t.feature >> 21 & 7) - 1)
        if feature.kind == .stem, file.version >= Self.roleVersion ? t.feature >> 28 == 0xc : t.feature & 0x80000 != 0 { feature.kind = .options }
        return feature
    }

    /// 从这一版起，特征码的最高 4 位是段落的角色（样本只有 2.0.7.35 和 2.0.8.37，中间的版本按较新的算）
    static let roleVersion: UInt32 = 0x2000736

    /// 特征码，由五份样本归纳：低 13 位是段落属性，位 21 起是所在区域（1 标题，2–4 三类试题，5 目录），位 24 起是编号的种类。
    static func featureCode(_ feature: StyleFeature, _ style: WsdStyles.Paragraph, _ bullet: WsdStyles.Bullet?, version: UInt32) -> UInt32 {
        let kind = kindCode(feature.kind), category = feature.category.map { UInt32($0.rawValue) }
        let region: UInt32 = category.map { $0 + 1 } ?? (1...7 ~= kind ? 1 : feature.kind == .contents ? 5 : 0)
        let item: UInt32 = switch feature.item {
        case .none: 0
        case .bullet: 1
        case .number, .multiNumber: bullet.map { $0.isMulti } ?? false ? 3 : 2
        case .label: 4
        }
        var code = style.attributes & 0x1f7f | 0x80 | (style.attributes >> 16 & 3) << 16 | region << 21 | item << 24
        if version >= roleVersion {
            let role: UInt32 = feature.kind == .questionTitle ? 0xf : feature.kind == .options ? 0xc : kind
            code |= role << 28 | (category == nil ? 0 : 8 << 24)
        } else if feature.kind == .options {
            code |= 0x80000
        }
        return code
    }

    // MARK: 段落

    private static let kinds: [ParagraphKind] = [
        .body, .bigTitle, .heading1, .heading2, .heading3, .smallTitle, .subtitle, .appendix, .stem, .answer, .analysis, .space, .other, .contents, .special,
    ]
    static func kindCode(_ kind: ParagraphKind) -> UInt32 {
        switch kind {
        case .questionTitle, .options: 8
        default: UInt32(kinds.firstIndex(of: kind) ?? 0)
        }
    }

    mutating func paragraph(_ line: WsdLine) -> Paragraph {
        let source = styles.paragraphs[line.style] ?? .init(), attributes = source.attributes
        var p = Paragraph(kind: Self.kinds.indices.contains(Int(attributes & 0xf)) ? Self.kinds[Int(attributes & 0xf)] : .other, content: [], style: ParagraphStyle())
        p.id = id(at: line.range.lowerBound)
        p.level = min(Int(attributes >> 4 & 0xf), Paragraph.levelRange.upperBound)
        look(&p.style, of: line)
        layout(&p, source, line)
        p.content = content(line.atoms, style: p.style)
        // 制表符自己的设置：0x8000 为跳到行末，低位为中间画什么线。0x4000 含义未解
        for case .char(9, let id) in line.atoms {
            let mode = id >= 0x8000 ? id : styles.fonts[id]?.parts.word(0x40) ?? 0
            guard mode & 0x8000 != 0 else { continue }
            let leaders = TabStop.Leader.allCases, n = Int(mode & 0xff)
            p.style.endTab = leaders.indices.contains(n) ? leaders[n] : TabStop.Leader.none
        }
        if p.kind == .stem {
            if let category = QuestionClass(rawValue: Int(attributes >> 16 & 3)) {
                p.kind = .questionTitle
                p.question = QuestionRef(id: p.id, category: category)
            } else if p.content.first == .option {
                p.kind = .options
            }
        }
        let columns = Int(attributes >> 13 & 7)
        if columns > 0 { p.optionColumns = columns }
        p.startsPage = source.flags & 0x3000 == 0x1000
        p.startsColumn = source.flags & 0x2000 != 0
        p.keepsNext = attributes & 0x100000 != 0
        lines[p.id] = (line, nil, scheme)
        return p
    }

    /// 段落的主要字体：普通文字里用得最多的那种。
    private func look(_ style: inout ParagraphStyle, of line: WsdLine) {
        struct Unit: Hashable { var font: UInt16, isCJK: Bool }
        var counts: [UInt16: Int] = [:], units: [Unit: Int] = [:]
        for case .char(let c, let id) in line.atoms where c > 32 { counts[id, default: 0] += 1; units[Unit(font: id, isCJK: WsdLook.isCJK(c)), default: 0] += 1 }
        func most(_ ids: [UInt16: Int]) -> UInt16? { ids.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
        // 只有公式的选项段，看选项字母的字体
        var letters: [UInt16: Int] = [:]
        for case .object(let o) in line.atoms where o.kind == WsdKind.choice { letters[o.font, default: 0] += 1 }
        func isPlain(_ item: (key: UInt16, value: Int)) -> Bool { mode(styles.fonts[item.key]) != .math }
        let id = most(counts.filter(isPlain)) ?? most(letters.filter(isPlain)) ?? line.font
        guard let font = styles.fonts[id] else { return }
        // 中文和西文各看自己用得最多的字体；没有西文时，取接着打西文会用的那种
        func common(cjk: Bool) -> WsdStyles.Font? { most(Dictionary(uniqueKeysWithValues: units.filter { $0.key.isCJK == cjk }.map { ($0.key.font, $0.value) }).filter(isPlain)).flatMap { styles.fonts[$0] } }
        style.cjkFont = map.cjk(styles.names(common(cjk: true) ?? font, map: map).cjk)
        style.latinFont = map.latin(common(cjk: false).map { styles.names($0, map: map).latin } ?? styles.fontName(font.latinFamily ?? font.family))
        style.size = Double(font.size) / 100
        if line.atoms.isEmpty, map.isLatinOnly(styles.fontName(font.family)) { style.emptyFont = style.latinFont }
        style.color = font.color.map { styles.color($0, scheme: scheme) ?? "#FFFFFF" } ?? "#000000"
        style.bold = font.isBold
        style.italic = mode(font) != .math && font.isItalic
    }

    /// 一个字是不是公式里的。空格只看标志：公式字体里没有标志的空格，EE 按普通空格排
    func mode(_ c: UInt16, _ font: WsdStyles.Font?) -> TextMode {
        c == 0x20 && (font?.effects ?? 0) & 0x40000 == 0 ? .normal : mode(font)
    }
    func mode(_ font: WsdStyles.Font?) -> TextMode {
        guard let font else { return .normal }
        return font.effects & 0x40000 != 0 || map.mathFonts.contains(styles.fontName(font.family)) ? .math : .normal
    }

    private mutating func layout(_ p: inout Paragraph, _ source: WsdStyles.Paragraph, _ line: WsdLine) {
        let size = p.style.size, unit = WsdStyles.unitsPerPoint
        /// 负数为字高的百分之几，正数为 0.1 毫米。结果为字符数
        func characters(_ v: Int) -> Double { v < 0 ? Double(-v) / 100 : Double(v) / 10 * 72 / 25.4 / size }

        p.style.lineSpacing = 1 + (line.leading >= 0 ? Double(line.leading) / 100 : Double(-line.leading) / unit / size)
        p.style.isCompact = source.flags & 0x100 != 0
        p.style.optionGap = Double(styles.optionGap) / 10
        if Double(line.minimumHeight) / 100 > p.style.lineSpacing { p.style.minimumSpacing = Double(line.minimumHeight) / 100 }
        if line.minimumHeight < 0 { p.style.minimumHeight = Double(-line.minimumHeight) / unit }

        let hasNumber = source.bullet != 0 && (styles.bullets[source.bullet]?.mark ?? 0x20) != 0x20
        if let v = styles.indents[source.indent] {
            let special = characters(v[0])
            p.style.leftIndent = characters(v[1])
            p.style.rightIndent = characters(v[2])
            func spacing(_ v: Int) -> Double { v < 0 ? WsdStyles.spacing(percent: -v, size: size) : Double(v) / 10 * 72 / 25.4 }
            (p.style.before, p.style.after) = (spacing(v[3]), spacing(v[4]))
            if source.flags & 2 != 0 {
                p.style.leftIndent += special
                if hasNumber { p.style.firstLineIndent = -special }
            } else {
                p.style.firstLineIndent = special
            }
        }
        p.style.tabs = (styles.tabs[source.tab] ?? []).map { v in
            let kinds = TabStop.Kind.allCases, leaders = TabStop.Leader.allCases, kind = Int(v >> 28 & 7), leader = Int(v >> 24 & 0xf)
            return TabStop(Double(v & 0xffffff) / 400, kinds.indices.contains(kind) ? kinds[kind] : .left, leader: leaders.indices.contains(leader) ? leaders[leader] : .none)
        }
        p.style.align = switch source.attributes >> 10 & 7 {
        case 0: .left
        case 2: .center
        case 3: .right
        default: .justify
        }

        if let block = styles.blocks[source.block] {
            (p.style.padding, p.style.paddingY) = (Double(block.padding) / unit, Double(block.paddingY) / unit)
            p.style.fill = styles.color(block.fillColor, scheme: scheme)
            p.style.rowLine = block.rowLineColor.flatMap { styles.color($0, scheme: scheme) }.map { RowLine(color: $0, dash: WsdStyles.Block.rowLineDashes[block.parts[0x800]?.first ?? 0] ?? []) }
            if block.kind & 3 != 0, let color = styles.color(block.lineColor, scheme: scheme) {
                var frame = Frame()
                (frame.color, frame.width) = (color, Double(block.lineWidth) / unit)
                if block.kind & 0x20 != 0 { frame.radius = WsdStyles.Block.roundedRadius }
                frame.startsInLine = block.kind & 4 != 0 ? true : nil
                frame.endsInLine = block.kind & 8 != 0 ? true : nil
                frame.hasShadow = block.kind & 0x10 != 0 ? true : nil
                p.style.frame = frame
            }
        }
        if source.dropcap != 0 { note("首字下沉按普通文字显示") }
        // 没有编号的段落可以另带一个花边标签
        let label = styles.bullets[source.extraBullet].flatMap { !hasNumber && source.extraBullet != 0 && $0.mark == 0x7f ? $0 : nil }
        guard let bullet = hasNumber ? styles.bullets[source.bullet] : label else { return }
        p.style.numberFormat = NumberFormat(prefix: bullet.prefix, suffix: bullet.suffix)
        (p.style.numberFormat.align, p.style.numberFormat.gap) = (bullet.align, Double(bullet.extra ?? 20) / 100)
        // 文字标签有自己的位置：在最左边，正文从缩进处开始（EE 插入的答案就是这样）
        if !hasNumber, bullet.extraWord == nil, p.style.leftIndent > 0 { (p.style.firstLineIndent, p.style.hangsNumber) = (-p.style.leftIndent, false) }
        let edge = bullet.extraWord.flatMap { styles.edges[$0] }
        let numberFont = edge.flatMap { $0.flags & 4 != 0 && $0.numberFont != 0 ? $0.numberFont : nil } ?? bullet.font
        styles.applyNumberFont(numberFont, to: &p.style, map: map, scheme: scheme)
        if let id = bullet.extraWord, let ornament = ornament(id) {
            // 颜色始终取花边的编号字体，字体只在花边标志有 0x4 时才换
            p.style.ornament = ornament
            p.style.numberColor = ornament.numberFont?.color ?? "#000000"
        }
        switch bullet.mark {
        case 0x1f, 0x7f:
            p.item = .label
            p.style.numberFormat.prefix += bullet.suffix
            if bullet.prefix.isEmpty, bullet.suffix.isEmpty, bullet.extraWord.flatMap({ styles.edges[$0] }) == nil { note("段落标签缺少图形") }
        case 0x21...:
            p.item = .bullet
            let font = styles.fonts[bullet.font].map { styles.fontName($0.family) } ?? ""
            p.style.numberFormat.prefix = map.character(bullet.mark, font: font) ?? Self.bulletCharacter(bullet.mark)
        default:
            p.item = bullet.isMulti ? .multiNumber : .number
            if bullet.isMulti { (p.style.numberFormat.role, p.style.numberFormat.depth) = (bullet.role, bullet.depth) }
            let continues = bullet.flags & 0x80 != 0, isTitle = p.kind == .stem && source.attributes >> 16 & 3 != 0
            p.style.numberFormat.continues = continues == isTitle ? nil : continues
            if let numerals = Self.numerals[bullet.mark] { p.style.numberFormat.numerals = numerals } else { note("希腊字母或天干地支编号按 1、2、3 显示") }
            // 用到这种编号的每一段都从这个数开始，写 1 也算（在 EE 里看过）
            if bullet.start > 0 { p.startNumber = bullet.start }
        }
    }

    mutating func ornament(_ id: UInt16) -> Ornament? {
        let key = OrnamentKey(edge: id, scheme: scheme)
        if let known = ornaments[key] { return known }
        let new = styles.edges[id]?.ornament(styles, map: map, scheme: scheme)
        ornaments[key] = .some(new)
        return new
    }

    private static func bulletCharacter(_ code: UInt16) -> String {
        // 专用区的字符这台电脑没有字形，用圆点代替
        (0xe000..<0xf900).contains(code) ? "" : String(decoding: [code], as: UTF16.self)
    }

    /// 罗马数字有两套：6、7 用字母拼，8、9 用现成的字符，本软件看作同一种
    static let numerals: [UInt16: NumberFormat.Numerals] = [
        0: .arabic, 1: .wideArabic, 2: .smallLetter, 3: .letter, 4: .chinese, 5: .financial, 6: .roman, 7: .smallRoman, 8: .roman, 9: .smallRoman, 10: .stem, 11: .branch,
        12: .stemBranch, 13: .dotted, 14: .parenthesized, 15: .circled, 16: .parenthesizedChinese,
    ]

    // MARK: 文字和公式

    /// 字母按惯例斜体，数字、运算符和大写希腊字母直立。
    static func isItalicByDefault(_ c: UInt16) -> Bool? {
        guard let scalar = Unicode.Scalar(c), scalar.properties.isAlphabetic, c < 0x2000 else { return nil }
        return !(0x391...0x3a9).contains(c)
    }

    func format(_ c: UInt16, _ font: WsdStyles.Font, _ mode: TextMode, _ style: ParagraphStyle) -> TextFormat {
        var f = TextFormat()
        let size = Double(font.size) / 100, color = font.color.map { styles.color($0, scheme: scheme) ?? "#FFFFFF" } ?? "#000000"
        if size != style.size { f.size = size }
        if color != style.color { f.color = color }
        if font.isBold != style.bold { f.bold = font.isBold }
        if font.isUnderlined {
            f.underline = true
            f.underlineStyle = font.underlineStyle == 0 ? nil : font.underlineStyle
            f.underlineColor = font.underlineColor.flatMap { styles.color($0, scheme: scheme) }
        }
        if font.raise != 0 { f.raise = Double(font.raise) / WsdStyles.unitsPerPoint }
        if mode == .math {
            if let usual = Self.isItalicByDefault(c), usual != font.isItalic { f.italic = font.isItalic }
            // 公式里的字母、数字没用公式字体，用的是 Times New Roman 这类西文字体：字形、宽度和行高都跟着变
            let name = styles.fontName(font.family)
            if c < 0x2010, map.isLatinOnly(name), map.symbols[name] == nil, map.latin(name) != map.latin(map.mathLetterFont) { f.latinFont = map.latin(name) }
            return f
        }
        let names = styles.names(font, map: map), cjk = map.cjk(names.cjk), latin = map.latin(names.latin)
        // 只记和这个字有关的字体，避免汉字和字母被拆成两段
        if (0x2010...0xffef).contains(c) { if cjk != style.cjkFont { f.cjkFont = cjk } } else if latin != style.latinFont { f.latinFont = latin }
        if font.isItalic != style.italic { f.italic = font.isItalic }
        return f
    }

    mutating func content(_ atoms: [WsdAtom], style: ParagraphStyle) -> [Inline] {
        var out: [Inline] = [], units: [UInt16] = [], current: (mode: TextMode, format: TextFormat)?
        func flush() {
            guard let (mode, format) = current, !units.isEmpty else { return }
            out.append(.run(String(decoding: units, as: UTF16.self), mode, format))
            units = []
        }
        for atom in atoms {
            switch atom {
            case .object(let o):
                flush()
                current = nil
                out.append(object(o, style: style))
            case .char(let c, let id):
                let special: Inline? = switch c {
                case 9: .tab
                case 10: .softBreak
                case 0..<31: .foreign("", "控制字符")
                default: nil
                }
                if let special {
                    flush()
                    current = nil
                    out.append(special)
                    continue
                }
                let font = styles.fonts[id] ?? .init(), mode = mode(c == 31 ? 32 : c, font)
                var code = c == 31 ? 32 : c
                if let known = map.character(c, font: styles.fontName(font.family))?.utf16, known.count == 1 { code = known.first! } else if (0xe000..<0xf900).contains(c) { note("有专用符号没有对应的普通字符") }
                let format = format(code, font, mode, style)
                if current?.mode != mode || current?.format != format {
                    flush()
                    current = (mode, format)
                }
                units.append(code)
            }
        }
        flush()
        return out
    }

    private mutating func content(_ box: WsdBox, style: ParagraphStyle) -> [Inline] {
        let rows = box.lines.map { content($0.atoms, style: style) }
        return rows.allSatisfy(\.isEmpty) ? [.slot] : Array(rows.joined(separator: [.softBreak]))
    }

    /// 注释对象的标志里，表示尾注的一位。EE 没有用到，自己定的
    static let endNote: UInt16 = 1

    private mutating func rows(_ box: WsdBox, style: ParagraphStyle) -> [[Inline]] {
        box.lines.map { line in
            let row = content(line.atoms, style: style)
            return row.isEmpty ? [.slot] : row
        }
    }

    private mutating func object(_ o: WsdObject, style: ParagraphStyle) -> Inline {
        if let known = formula(o, style: style) { return known }
        switch o.kind {
        case WsdKind.table, WsdKind.dataTable:
            guard let t = o.table else { break }
            return .table(table(t, origin: keep(o)))
        case WsdKind.embedder, WsdKind.canvas:
            guard let canvas = o.canvas else { break }
            let key = keep(o)
            result.figures[key] = figure(canvas, name: key, isAnchored: o.kind == WsdKind.canvas)
            return .figure(key)
        case WsdKind.bookmark:
            guard let name = styles.strings[o.value] else { break }
            return .bookmark(name)
        case WsdKind.note:
            guard let box = o.boxes.first else { break }
            // 注文每段的样子按注释的样式走，段里个别改过的字照样留着
            return .note(Note(isEnd: o.flags & Self.endNote != 0, rows: box.lines.map { content($0.atoms, style: paragraph($0).style) }))
        default: break
        }
        if o.kind == WsdKind.autoText, isBackdrop, let token = Self.autoTokens[o.flags] { return .text(token, .normal) }
        // 特殊符号就是公式符号字体里的一个字，没有收进对照表的才提示
        if o.kind == WsdKind.special, let known = map.character(o.value, font: map.mathSymbolFont) { return .foreign(keep(o), known) }
        let title = Self.titles[o.kind] ?? "未知对象"
        if o.kind != WsdKind.bookmark { note("\(title)暂时不能显示，写回时原样保留") }
        let text = o.boxes.flatMap(\.lines).flatMap { content($0.atoms, style: style) }.map(\.plainText).joined()
        return .foreign(keep(o), o.kind == WsdKind.bookmark ? "" : [title, text + o.strings.joined()].filter { !$0.isEmpty }.joined(separator: "："))
    }

    /// 自动文字：1 当前页，4 总页数（2 是下一页）。在 EE 里插入后看文件得到
    static let autoTokens: [UInt16: String] = [1: "{页码}", 4: "{总页数}"]

    private static let titles: [UInt16: String] = [
        WsdKind.bigParen: "花括号", WsdKind.arithmetic: "竖式", WsdKind.chemistry: "化学式", WsdKind.pinyin: "拼音", WsdKind.circled: "带圈字", WsdKind.bookmark: "书签",
        WsdKind.note: "注释", WsdKind.autoText: "自动文字", WsdKind.special: "特殊符号", WsdKind.integral: "积分或求和", WsdKind.function: "函数", WsdKind.arrow: "箭头",
        WsdKind.script: "上下标", WsdKind.smallScript: "上下标", WsdKind.vector: "字母上的符号", WsdKind.upper: "字母上的符号", WsdKind.matrix: "矩阵", WsdKind.word: "词",
    ]

    /// 能对应到本软件公式的对象。框数和标志对不上时返回 nil，当作不认识的内容保留。
    private mutating func formula(_ o: WsdObject, style: ParagraphStyle) -> Inline? {
        guard let shape = WsdFormula(o) else { return nil }
        let boxes = o.boxes
        func box(_ i: Int) -> [Inline] { content(boxes[i], style: style) }
        switch shape {
        case .fill:
            // 线长看标志；本软件早先误写在末尾，标志留着默认的 30。末尾是 0 的也看标志（学科网出的卷子）
            return .fill(Double(o.flags == 30 && o.value > 0 ? o.value : o.flags) / 10, box(0))
        case .fraction(let style): return .fraction(box(0), box(1), style)
        case .root(let hasIndex): return hasIndex ? .root(index: box(0), body: box(1)) : .root(index: nil, body: box(0))
        case .fence(let left, let right):
            let rows = rows(boxes[0], style: style)
            switch WsdFormula.rows(o) {
            // 括号里只有一个矩阵，合成一个
            case .fenced: if case .fence(_, _, let cells)? = rows[0].first { return .fence(left: left, right: right, rows: cells) }
            default: break
            }
            return .fence(left: left, right: right, rows: rows)
        case .accent(let kind): return .accent(kind, box(0))
        case .letter(let kind, let letter): return .accent(kind, content([.char(letter, font: o.font)], style: style))
        case .arrow(let mark, let over, let under):
            return .limits(base: [.text(mark, .math)], over: over ? box(0) : nil, under: under ? box(over ? 1 : 0) : nil, stacked: true)
        case .script(let sup, let sub): return .script(sup: sup ? box(0) : nil, sub: sub ? box(sup ? 1 : 0) : nil)
        case .digits(let sup, let text): return .script(sup: sup ? [.text(text, .math)] : nil, sub: sup ? nil : [.text(text, .math)])
        case .limits(let over, let under, let stacked):
            return .limits(base: box(0), over: over ? box(1) : nil, under: under ? box(over ? 2 : 1) : nil, stacked: stacked)
        case .brace(let isOver):
            let body = Inline.accent(isOver ? .overBrace : .underBrace, box(0)), note = box(1)
            if note.isPlaceholder { return body }
            return .limits(base: [body], over: isOver ? note : nil, under: isOver ? nil : note, stacked: true)
        case .operation(let symbol, let over, let under, false, let stacked):
            let base: Inline = o.kind == WsdKind.function ? .function(symbol) : .text(symbol, .math)
            guard over || under else { return base }
            return .limits(base: [base], over: over ? box(0) : nil, under: under ? box(over ? 1 : 0) : nil, stacked: stacked)
        case .operation(let symbol, let over, let under, true, let stacked):
            return .operation(symbol, over: over ? box(0) : nil, under: under ? box(over ? 1 : 0) : nil, body: box(boxes.count - 1), stacked: stacked)
        case .matrix(let columns):
            var cells = boxes.indices.map(box)
            if case .aligned? = WsdFormula.rows(o) {
                // 有一行对不齐，就都不对齐
                let split = cells.compactMap(WsdFormula.splitAtRelation)
                if split.count == cells.count { return .fence(left: "", right: "", rows: split) }
            }
            // 填过一些的矩阵里，空格子就是空的，不放方框
            if cells.contains(where: { !$0.isPlaceholder }) { cells = cells.map { $0.isPlaceholder ? [] : $0 } }
            let rows = stride(from: 0, to: cells.count, by: columns).map { Array(cells[$0..<min($0 + columns, cells.count)].joined(separator: [.tab])) }
            return .fence(left: "", right: "", rows: rows)
        case .word(let name): return .function(name)
        case .choice: return .choice(o.strings[1])
        case .option: return .option
        case .boxed: return .boxed(rows(boxes[0], style: style), look(of: o))
        }
    }

    /// 方框引用的边框样式
    private func look(of o: WsdObject) -> BoxLook? {
        guard let border = o.border ?? styles.borders[o.value] else { return nil }
        let unit = WsdStyles.unitsPerPoint
        var look = BoxLook()
        look.shape = BoxLook.Shape(rawValue: Int(border.shape)) ?? .rect
        look.width = Double(border.width) / unit
        look.color = styles.color(border.line, scheme: scheme)
        look.fill = styles.color(border.fill, scheme: scheme)
        (look.paddingX, look.marginX) = (Double(border.paddingX) / unit, Double(border.marginX) / unit)
        (look.paddingY, look.marginY) = (Double(border.paddingY) / unit, Double(border.marginY) / unit)
        look.align = switch o.boxes[0].flags & WsdFormula.Align.mask { case WsdFormula.Align.center: .center; case WsdFormula.Align.right: .right; default: .left }
        return look
    }

    // MARK: 表格

    /// 取下本软件记公式、动画的小标记
    private func stripped<T: Decodable>(_ line: WsdLine, _ type: T.Type, _ keyword: String) -> (line: WsdLine, mark: T?) {
        var line = line, found: T?
        line.atoms.removeAll { atom in
            guard case .object(let o) = atom, let shapes = o.canvas?.shapes, shapes.count == 1, let own = Self.mark(type, keyword, in: shapes[0], styles) else { return false }
            found = own
            return true
        }
        return (line, found)
    }

    mutating func table(_ t: WsdTable, origin: String?) -> Table {
        let unit = WsdStyles.unitsPerPoint
        var table = Table(widths: t.widths.map { $0 / unit }, heights: t.heights.map { $0 / unit }, cells: t.cells.map { cell in
            var new = Table.Cell(column: cell.column, row: cell.row, columnEnd: cell.columnEnd, rowEnd: cell.rowEnd, paragraphs: [])
            for line in cell.box.lines {
                let own = stripped(line, Table.Formula.self, Table.Formula.keyword)
                new.paragraphs.append(paragraph(own.line))
                if let formula = own.mark { (new.formula, self.lines[new.paragraphs.last!.id]) = (formula, nil) }
            }
            let look = styles.cells[cell.style] ?? .init()
            let used = look.lines[5] != nil ? 6 : look.lines[4] != nil ? 5 : 4
            new.borders = look.lines.prefix(used).map { $0 != nil }
            // 粗细以 0.1 毫米为单位；默认的 0.2 毫米黑线不另记
            let lines = look.lines.prefix(used).map { line -> Table.Cell.Line? in
                guard let line, line.width != 2 || line.color != 0xff01 else { return nil }
                return .init(color: styles.color(line.color, scheme: scheme) ?? Table.Cell.Line.standard.color, width: Double(line.width) * 40 / unit)
            }
            if lines.contains(where: { $0 != nil }) { new.lines = Array(lines) }
            new.fill = look.fill.flatMap { styles.color($0, scheme: scheme) }
            return new
        })
        table.padding = t.padding.map { Double($0) / unit }
        if !t.margins.isEmpty {
            table.margins = t.margins.map { Double($0) / unit }
            if t.flags & 0x20000 != 0 { table.fillsWidth = true }
            if t.flags & WsdTable.repeatsHeader != 0 { table.repeatsHeader = true }
            // 标志第 12、13 位：1 左，2 中，3 右；为 0 时看偏移的最低两位，含义相同（自造文件逐个试过）
            let side = t.flags >> 12 & 3, code = side == 0 ? UInt32(truncatingIfNeeded: t.offset) & 3 : side
            table.align = table.fillsWidth == true ? .left : code == 2 ? .center : code == 3 ? .right : .left
        }
        table.origin = origin
        if let origin { (result.tables[origin], result.grids[origin]) = (table, t) }
        return table
    }

    /// 一页自己的背景、页边距和栏数，和第一页相同的部分不写。
    private mutating func section(_ page: WsdPage, isFirst: Bool, into document: inout Document) -> String? {
        guard let format = styles.formats[page.format], let master = styles.masters[format.master] else { return nil }
        let cell = page.body?.cells.first, setup = Self.page(master.numbers)
        var name = String(stamp, radix: 36) + "-format-\(page.format)-\(page.hasFirst ? 1 : 0)\(page.hasEven ? 1 : 0)"
        if let cell {
            if cell.columns != document.page.columns { name += "-\(cell.columns)" }
            if let gap = cell.gaps.first, Double(gap) / 10 != document.page.columnGap { name += "-gap-\(gap)" }
            if cell.dividerKind & 0x20 != 0 { name += "-line-\(cell.dividerWidth)-\(cell.dividerKind)-\(cell.dividerColor)" }
        }
        // 页眉页脚、起始页码是每一页自己的
        if page.header.mode != .inherits || page.footer.mode != .inherits || page.startNumber > 0 || page.type != 0 { name += "-\(result.sections)"; result.sections += 1 }
        let turn = file.pages.contains { $0.turn != page.turn } ? page.turn.map { PageTurn(wsd: $0) } : nil
        if let turn { name += "-turn-\(turn.wsd.prefix(4).map(String.init).joined(separator: "."))" }
        guard document.sections[name] == nil else { return name }
        func names(_ canvases: [WsdCanvas], _ part: String) -> [String] {
            isBackdrop = true
            defer { isBackdrop = false }
            return canvases.enumerated().map { n, canvas in
                // 本软件画的密封线取下来，仍当作页面设置
                var rest = canvas
                rest.shapes.removeAll { shape in
                    if let seal = Self.stamp(PageSeal.self, in: shape, styles) { document.page.seal = seal; return true }
                    guard var backdrop = Self.stamp(PageBackdrop.self, in: shape, styles) else { return false }
                    if backdrop.photo != nil {
                        // 图片在这个组里，除了小标记就是它
                        var one = canvas
                        one.shapes = [shape]
                        let photo = figure(one, name: PageBackdrop.name, isAnchored: false).pictures?.max { $0.frame[2] < $1.frame[2] }
                        if let photo { backdrop.photo!.name = photo.name } else { backdrop.photo = nil }
                    }
                    document.page.backdrop = backdrop
                    return true
                }
                return (n, rest)
            }.filter { !$0.1.shapes.isEmpty }.map { n, canvas in
                let key = "\(name)-\(part)\(n)"
                result.figures[key] = figure(canvas, name: key, isAnchored: false)
                return key
            }
        }
        var section = PageSection()
        let own = names(format.background, "版面")
        section.every = names(master.background, "每页") + own
        section.first = page.hasFirst ? master.first.map { names($0, "首页") + own } : nil
        section.even = page.hasEven ? master.even.map { names($0, "偶数页") + own } : nil
        // 装订线加在左边，单双页对称时双页加在右边
        let margins = [setup.left + Double(master.gutter) / 400, setup.top, setup.right, setup.bottom], used = document.page
        if margins != [used.textLeft, used.top, used.right, used.bottom] { section.margins = margins }
        let gaps = [Double(master.numbers[6] & 0xffff) / 400, Double(master.numbers[6] >> 16 & 0xffff) / 400]
        if gaps != PageSection.defaultGaps { section.runningGaps = gaps }
        if let cell {
            if cell.columns != used.columns { section.columns = cell.columns }
            if let gap = cell.gaps.first, Double(gap) / 10 != used.columnGap { section.columnGap = Double(gap) / 10 }
            if cell.columns > 1, cell.dividerKind & 0x20 != 0, let color = styles.color(cell.dividerColor, scheme: scheme) {
                section.divider = .init(width: Double(cell.dividerWidth) / WsdStyles.unitsPerPoint, kind: cell.dividerKind & 15, color: color)
            }
        }
        if master.isMirrored { section.isMirrored = true }
        // 配色的第二种颜色是纸的底色
        if let paper = styles.color(0xff02, scheme: scheme), paper != "#FFFFFF" { section.color = paper }
        func running(_ r: WsdRunning) -> PageSection.Running? {
            switch r.mode {
            case .inherits: nil
            case .hidden: PageSection.Running()
            case .own: PageSection.Running(every: r.every.map { table($0, origin: nil) }, first: r.hidesFirst ? PageSection.RunningText().running(isHeader: true).every : r.first.map { table($0, origin: nil) },
                                           even: r.even.map { table($0, origin: nil) })
            }
        }
        isBackdrop = true
        section.header = running(page.header)
        section.footer = running(page.footer)
        isBackdrop = false
        if let number = format.pageNumber ?? master.pageNumber { section.number = pageNumber(number) }
        if page.startNumber > 0 { section.startNumber = Int(page.startNumber) }
        section.startsOn = page.type == 1 ? .odd : page.type == 2 ? .even : nil
        section.turn = turn
        if isFirst, section == PageSection() { return nil }
        document.sections[name] = section
        return name
    }

    /// 这个图形是不是本软件画的密封线、页面背景，小标记夹在组里。
    static func stamp<T: PageStamp>(_ type: T.Type, in shape: WsdShape, _ styles: WsdStyles) -> T? { mark(type, T.keyword, in: shape, styles) }

    /// 图形里藏着的小标记
    private static func mark<T: Decodable>(_ type: T.Type, _ keyword: String, in shape: WsdShape, _ styles: WsdStyles) -> T? {
        shape.paths.joined().lazy.compactMap { $0.image.flatMap { styles.images[$0]?.data }.flatMap { WsdLink.read(type, $0, keyword) } }.first
            ?? shape.children.lazy.compactMap { mark(type, keyword, in: $0, styles) }.first
    }

    private func pageNumber(_ number: WsdStyles.PageNumber) -> PageSection.PageNumber? {
        let bits = number.words[0], font = styles.fonts[number.words[1]]
        guard bits & 1 == 0, !number.text.isEmpty else { return nil }
        let sides: [PageSection.PageNumber.Side] = [.left, .center, .right, .inner, .outer]
        return .init(text: number.text.swapping("#n", for: "{页码}").swapping("#c", for: "{总页数}"),
                     side: sides[min(Int(bits >> 5 & 7), 4)], isTop: bits >> 2 & 7 == 0, hidesFirst: bits & 2 == 0,
                     gap: Double(number.words[2]) / 10, inset: Double(number.words[3]) / 10, size: font.map { Double($0.size) / 100 } ?? 10.5, color: font?.color.flatMap { styles.color($0, scheme: scheme) },
                     numerals: Self.numerals[bits >> 8].flatMap { $0 == .arabic ? nil : $0 })
    }

    /// 图形页和画在页面上的图形，当作一段里的一张大图。
    private mutating func drawing(_ page: WsdPage, into document: inout Document, setup: PageSetup) {
        let k = 72 / 25.4
        for (n, canvas) in page.canvases.enumerated() where !canvas.shapes.isEmpty {
            let key = String(stamp, radix: 36) + "-page-" + String(document.paragraphs.count) + "-" + String(n)
            var figure = figure(canvas, name: key, isAnchored: false)
            figure.width = (setup.width - setup.left - setup.right) * k
            figure.height = (setup.height - setup.top - setup.bottom) * k
            if page.kind == .text { (figure.offset, figure.side) = ([0, 0], .left) }
            result.figures[key] = figure
            var p = Paragraph(kind: .other, content: [.figure(key)], style: ParagraphStyle())
            p.style.lineSpacing = 1
            p.id = id(at: (document.paragraphs.count + 1) << 32)
            result.fixed[p.id] = p
            document.paragraphs.append(p)
            note("整页的图形只能查看")
        }
    }
}

extension WsdStyles {
    func applyNumberFont(_ id: UInt16, to style: inout ParagraphStyle, map: WsdMap, scheme: [UInt32]) {
        guard id != 0, let font = fonts[id] else { return }
        let face = names(font, map: map)
        let latin = font.latinFamily.map(fontName) ?? face.latin
        var format = TextFormat()
        (format.cjkFont, format.latinFont) = (map.cjk(face.cjk), map.latin(latin))
        (format.size, format.bold, format.italic) = (Double(font.size) / 100, font.isBold, font.isItalic)
        style.numberFont = format
        // 透明色和正文一样当作白色
        let ink = font.color.map { color($0, scheme: scheme) ?? "#FFFFFF" } ?? "#000000"
        style.numberColor = ink == style.color ? nil : ink
    }
}

extension Document {
    /// 标签随段落顺序、类型变化，不把自动生成的文字写进正文或编号表。
    public func applyingWsdLayout() -> Document {
        guard let source else { return self }
        let styles = source.file.styles
        var copy = self, previous: UInt16?
        var spaceLines = 1.0
        for (i, p) in paragraphs.enumerated() {
            if p.kind == .questionTitle {
                if let id = source.origins[p.id]?.line.exam, let exam = styles.exams[id] {
                    // 试题表位 1 对应的数是百分之一行。改成 0、100 都留一行。
                    spaceLines = max(1, Double(exam.words[1]) / 100)
                } else {
                    spaceLines = 1
                }
            } else if p.kind == .space, p.question != nil, p.content.isEmpty, spaceLines > 1 {
                // EE 先把一行的上下两半各按 0.16 毫米一格取整，再乘行数（1 到 4 行量过）。多给一格，排版再取整时正好回到这个数
                let step = 0.16 * 72 / 25.4, half = max(p.style.size * p.style.pitch, p.style.minimumHeight) / 2, rise = 0.374 * p.style.size
                let above = ((half + rise) / step + 0.001).rounded(.down), line = above + ((half - rise) / step + 0.001).rounded(.down)
                copy.paragraphs[i].style.firstRowRise = above * step
                copy.paragraphs[i].style.minimumHeight = ((line * spaceLines).rounded(.down) + 1) * step
            } else if p.question == nil {
                spaceLines = 1
            }
            // 正文分成几格，格与格之间空出上下内边距；同一格里题与题之间空出试题间距，和段前取大的（改 EE 的数值量过四种）。另起一页时都不空
            if i > 0, !p.startsPage {
                if let a = source.origins[paragraphs[i - 1].id]?.cell, let b = source.origins[p.id]?.cell, a != b {
                    copy.paragraphs[i].style.before += source.cellGap
                } else if p.kind == .questionTitle, paragraphs[i - 1].question != nil {
                    copy.paragraphs[i].style.before = max(p.style.before, Double(styles.questionGap) / 10 * 72 / 25.4)
                }
            }
            let key = p.wsdLabelKey
            defer { previous = key }
            // 自带编号时优先保留原编号。两者并存的优先级尚待更多样本核实。
            guard p.item == .none, key != previous || p.section != nil,
                  let id = styles.labels[key], let bullet = styles.bullets[id] else { continue }
            let text = bullet.prefix + bullet.suffix
            guard !text.isEmpty else { continue }
            var row = copy.paragraphs[i]
            row.item = .label
            row.style.numberFormat = NumberFormat(prefix: text, suffix: "")
            row.style.numberFormat.gap = Double(bullet.extra ?? 20) / 100
            let edge = bullet.extraWord.flatMap { styles.edges[$0] }
            let artFont = edge.flatMap { $0.flags & 4 != 0 && $0.numberFont != 0 ? $0.numberFont : nil } ?? 0
            let scheme = source.origins[p.id]?.scheme ?? []
            styles.applyNumberFont(artFont == 0 ? bullet.font : artFont, to: &row.style, map: source.map, scheme: scheme)
            if let ornament = bullet.extraWord.flatMap({ styles.edges[$0]?.ornament(styles, map: source.map, scheme: scheme) }) {
                row.style.ornament = ornament
                row.style.numberColor = ornament.numberFont?.color ?? "#000000"
            }
            copy.paragraphs[i] = row
        }
        return copy
    }
}
