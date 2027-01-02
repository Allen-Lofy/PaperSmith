import CoreBase
import EduCore
import EduLayout

/// 收藏的查找写法
struct SearchPreset: Codable, Equatable {
    var title: String, pattern: String, replacement: String, isRegex: Bool
    /// 一次找几个词
    var isWordList: Bool?
    /// 菜单里放在哪一组，nil 为不分组
    var group: String?
}

/// 查找面板的状态
struct SearchState {
    var isOpen = false, query = TextSearch()
    /// 只在这一块里找；nil 为全文
    var scope: CaretRange?
    var matches: [TextSearch.Match] = [], problem: String?
    /// 刚跳到的一处，在配图里时用来认出是第几处
    var shown: TextSearch.Match?
}

/// 查找、替换、格式刷、复制粘贴
extension Editor {
    // MARK: 查找

    func openSearch() {
        // 选中一小段字时直接找它；选中了几段就只在里面找（和 EE 一样按选区限定）
        if !text.isEmpty {
            let picked = document.content(in: text.range)
            if text.range.paragraphs.count > 1 { search.scope = text.range } else if !search.isOpen || search.scope == nil, picked.allSatisfy({ $0.run != nil }), picked.length <= 40 {
                let plain = picked.map(\.plainText).joined()
                search.query.pattern = search.query.isRegex ? String(plain.flatMap { "\\^$.|?*+()[]{}".contains($0) ? ["\\", $0] : [$0] }) : plain
            }
        }
        search.isOpen = true
        refreshSearch()
    }
    func closeSearch() { (search.isOpen, search.matches, search.scope, search.shown) = (false, [], nil, nil) }

    func toggleSearchScope() {
        defer { refreshSearch() }
        guard search.scope == nil else { search.scope = nil; return }
        // 没有选中内容时，在题里就限定这道题
        if !text.isEmpty { search.scope = text.range } else if let range = document.questionRange(at: selection.lowerBound) {
            search.scope = CaretRange(document.start(of: range.lowerBound), document.end(of: range.upperBound))
        } else { say("先选中要查找的范围") }
    }

    /// 文档或查找内容变了以后重新找
    func refreshSearch() {
        guard search.isOpen else { return }
        if let scope = search.scope { search.scope = CaretRange(document.clamped(scope.start), document.clamped(scope.end)) }
        do { (search.matches, search.problem) = (try search.query.matches(in: document, scope: search.scope, figures: searchFigures), nil) }
        catch { (search.matches, search.problem) = ([], (error as? LocalizedError)?.errorDescription ?? "正则表达式写得不对") }
    }
    /// 内置的配图，和标注还没换成文字的图
    private var searchFigures: [String: Figure] {
        let engine = Settings.shared.engine
        return document.usedFigures.reduce(into: [:]) { out, name in
            guard let figure = document.figures[name] ?? engine.figures[name], document.figures[name] == nil || !figure.labels.isEmpty else { return }
            out[name] = figure.labels.isEmpty ? figure : figure.settlingLabels(engine.markup)
        }
    }

    /// 选中的正好是第几处
    private var currentMatch: Int? {
        if let shown = search.shown { return session.board?.name != shown.inner?.figure ? nil : search.matches.firstIndex { $0 == shown } }
        return search.matches.firstIndex { $0.range == text.range && !$0.range.isEmpty || $0.range.isEmpty && text.isEmpty && $0.range.start.isSamePlace(text.head) }
    }
    /// 配图里的字：进入那幅图，选中那段文字
    private func show(_ match: TextSearch.Match) {
        finishDrawing()
        select(match.inner == nil ? CaretSelection(anchor: match.range.start, head: match.range.end) : CaretSelection(match.range.start))
        search.shown = nil
        guard let inner = match.inner, let place = place(of: match) else { return }
        beginDrawing(place)
        search.shown = match
        if let i = textElement(inner) { pick([i]) }
    }
    /// 同一幅图用了几次时，取离命中的位置最近的那一处
    private func place(of match: TextSearch.Match) -> FigurePlace? {
        let caret = layout.rect(of: match.range.start)
        func distance(_ p: FigurePlace) -> CGFloat { caret.map { CGFloat(abs(p.page - $0.page)) * 10_000 + abs(p.frame.midY - $0.rect.midY) } ?? 0 }
        return places.filter { $0.name == match.inner?.figure }.min { distance($0) < distance($1) }
    }
    private func settled(_ name: String) -> Figure? { figure(named: name).map { $0.labels.isEmpty ? $0 : $0.settlingLabels(Settings.shared.engine.markup) } }
    /// 图里的第几段文字是第几样东西
    private func textElement(_ inner: TextSearch.Match.Inner) -> Int? {
        guard let figure = figure(named: inner.figure), let elements = settled(inner.figure)?.elements else { return nil }
        let texts = elements.indices.filter { if case .text = elements[$0] { true } else { false } }
        // elements 按图层排，图层相同的保持原来的次序
        let count = elements.count - texts.count, layers = (figure.texts ?? []).map { min($0.layer ?? count, figure.shapes.count) }
        guard figure.labels.isEmpty, layers.indices.contains(inner.text) else { return texts.indices.contains(inner.text) ? texts[inner.text] : nil }
        let order = layers.indices.sorted { (layers[$0], $0) < (layers[$1], $1) }
        return order.firstIndex(of: inner.text).flatMap { texts.indices.contains($0) ? texts[$0] : nil }
    }
    /// 配图里命中的文字在页面上的位置
    private func innerRect(of match: TextSearch.Match) -> (page: Int, rect: CGRect)? {
        guard let inner = match.inner, let place = place(of: match), let figure = settled(inner.figure), let i = textElement(inner) else { return nil }
        let b = figure.elements[i].bounds, k = place.frame.width / max(figure.width, 1)
        return (place.page, CGRect(x: place.frame.minX + b[0] * k, y: place.frame.minY + b[1] * k, width: (b[2] - b[0]) * k, height: (b[3] - b[1]) * k))
    }

    /// 从光标往后（往前）找下一处，到头了从另一头接着找
    func findNext(backward: Bool = false) {
        if !search.isOpen { return openSearch() }
        guard !search.matches.isEmpty else { return say(search.problem ?? (search.query.pattern.isEmpty ? "先写要查找的内容" : "没有找到")) }
        let count = search.matches.count
        let next = if let here = currentMatch { (here + (backward ? count - 1 : 1)) % count }
            else if backward { search.matches.lastIndex { $0.range.start.isBefore(text.range.start) } ?? count - 1 }
            else { search.matches.firstIndex { !$0.range.start.isBefore(text.range.end) } ?? 0 }
        show(search.matches[next])
    }

    /// 换掉选中的这一处再跳到下一处；还没有跳到哪一处时先跳过去
    func replaceOne() {
        guard let here = currentMatch else { return findNext() }
        let match = search.matches[here], query = search.query, markup = Settings.shared.engine.markup
        if let problem = query.replacementProblem { return say(problem) }
        if match.isFixed {
            findNext()
            return say("这几个字是图形算出来的，或者图还不能改，跳过了")
        }
        let count = search.matches.count, figures = searchFigures
        var end = match.range.start
        edit { document, selection in
            if match.inner == nil { end = end.at(end.offset + query.result(for: match, in: document, markup: markup).length) }
            document.replace([match], with: query, markup: markup, figures: figures)
            return match.inner == nil ? CaretSelection(end) : selection
        }
        guard !search.matches.isEmpty else { return say("已经全部换完") }
        // 换进去的字里如果又有要找的，越过它们。空的位置（如段首）换完还会找到，也要越过
        let next = match.inner != nil ? (here + max(search.matches.count - count + 1, 0)) % search.matches.count
            : search.matches.firstIndex { !$0.range.start.isBefore(end) && !($0.range.isEmpty && $0.range.start.isSamePlace(end)) } ?? 0
        show(search.matches[next])
    }

    func replaceAll() {
        let matches = search.matches, query = search.query, figures = searchFigures, fixed = matches.count { $0.isFixed }
        guard !matches.isEmpty else { return say(search.problem ?? "没有找到") }
        if let problem = query.replacementProblem { return say(problem) }
        var count = 0
        edit { document, selection in
            count = document.replace(matches, with: query, markup: Settings.shared.engine.markup, figures: figures)
            return CaretSelection(document.clamped(selection.range.start))
        }
        say((count == 0 ? "没有换" : "已替换 \(count) 处，可以撤销") + (fixed == 0 ? "" : "；图里有 \(fixed) 处是算出来的字，或者图还不能改，没有换"))
    }

    func matchRects(page: Int) -> [CGRect] {
        guard search.isOpen else { return [] }
        // 只看这一页上的段落
        guard let lines = layout.pages.indices.contains(page) ? layout.pages[page].lines : nil, let first = lines.map(\.paragraph).min(), let last = lines.map(\.paragraph).max() else { return [] }
        return search.matches.filter { $0.range.paragraphs.overlaps(first...last) }.flatMap { match in
            match.inner == nil ? layout.rects(of: match.range, page: page) : innerRect(of: match).flatMap { $0.page == page ? [$0.rect] : nil } ?? []
        }
    }

    // MARK: 收藏的写法

    var ownPresets: [SearchPreset] {
        get { Settings.shared.read("查找", "收藏", as: [SearchPreset].self) ?? [] }
        set { Settings.shared.store("查找", "收藏", newValue) }
    }
    private func keepPreset() {
        let q = search.query, title = q.pattern + (q.replacement.isEmpty ? "" : " → " + q.replacement)
        guard !q.pattern.isEmpty else { return say("先写要查找的内容") }
        ownPresets = ownPresets.filter { $0.title != title || $0.group != nil } + [SearchPreset(title: title, pattern: q.pattern, replacement: q.replacement, isRegex: q.isRegex, isWordList: q.isWordList && !q.isRegex ? true : nil)]
        say("已收藏")
    }

    /// 查找面板要显示的东西。列表太长时只给前面一部分
    private struct SearchView: Encodable {
        struct Item: Encodable { var paragraph: Int, before: String, text: String, after: String, new: String?, isInner: Bool, isFixed: Bool }
        var query: TextSearch, isScoped: Bool, count: Int, current: Int?, problem: String?, items: [Item], presets: [SearchPreset], own: [SearchPreset]
    }
    var searchView: Data? {
        let query = search.query, markup = Settings.shared.engine.markup
        return json(SearchView(query: query, isScoped: search.scope != nil, count: search.matches.count, current: currentMatch, problem: search.problem ?? query.replacementProblem, items: search.matches.prefix(500).map { m in
            .init(paragraph: m.range.start.paragraph + 1, before: m.before, text: m.text, after: m.after, new: m.isFixed || query.replacementProblem != nil ? nil : query.result(for: m, in: document, markup: markup).map(\.plainText).joined(), isInner: m.inner != nil, isFixed: m.isFixed)
        }, presets: Settings.shared.presets, own: ownPresets))
    }
    /// 界面交来的动作，做不了时返回 false
    func setSearch(_ name: String, _ value: String) -> Bool {
        switch name {
        case "query":
            guard let new = try? JSONDecoder().decode(TextSearch.self, from: Data(value.utf8)) else { return false }
            search.query = new
            refreshSearch()
        case "show": if let i = Int(value), search.matches.indices.contains(i) { show(search.matches[i]) }
        case "scope": toggleSearchScope()
        case "keep": keepPreset()
        default: return false
        }
        return true
    }

    // MARK: 格式刷

    /// 选中了字就刷文字的外观，否则刷整段的样式（和 EE 一样）
    enum Painter { case text(TextFormat, mode: TextMode), paragraph(ParagraphStyle, StyleFeature) }

    func pickFormat() {
        guard painter == nil else { painter = nil; return }
        guard !text.isEmpty else {
            painter = .paragraph(innerParagraph.style, innerParagraph.feature)
            return say("点要改的段落，可以连着点；双击、右击或按 Esc 结束")
        }
        let style = document.innerParagraph(at: text.range.start).style
        guard let run = document.ranges(of: text).lazy.flatMap({ self.document.content(in: $0) }).compactMap(\.run).first else { return say("选中的内容里没有文字") }
        var f = run.format
        (f.color, f.bold, f.size, f.underline, f.raise) = (f.color ?? style.color, f.bold ?? style.bold, f.size ?? style.size, f.underline ?? false, f.raise ?? 0)
        // 数学里没有指定斜体和字体时照数学的规矩来，不能搬成正文的
        if run.mode != .math { (f.italic, f.cjkFont, f.latinFont) = (f.italic ?? style.italic, f.cjkFont ?? style.cjkFont, f.latinFont ?? style.latinFont) }
        painter = .text(f, mode: run.mode)
        say("拖选要改的文字，可以连着刷；右击或按 Esc 结束")
    }

    /// 刷到选中的地方
    func paint() {
        let selected = text
        switch painter {
        case .text(let format, let mode):
            guard !selected.isEmpty else { return }
            let ranges = document.ranges(of: selected)
            change { document, _ in
                for range in ranges {
                    document.format(range) { f, own in
                        f.underlineStyle = format.underlineStyle
                        (f.color, f.bold, f.size, f.underline, f.underlineColor, f.raise) = (format.color, format.bold, format.size, format.underline, format.underlineColor, format.raise)
                        // 正文和数学之间只搬颜色、大小这些两边都有的
                        if (own == .math) == (mode == .math) { (f.italic, f.cjkFont, f.latinFont) = (format.italic, format.cjkFont, format.latinFont) }
                    }
                }
            }
        case .paragraph(let style, let feature):
            change { document, _ in
                document.updateParagraphs(in: selected) { p in
                    var new = style
                    // 类型和级别相同的连编号一起刷，不同的保留自己的编号
                    if p.kind == feature.kind, p.level == feature.level { if p.kind != .questionTitle { p.item = feature.item } } else {
                        (new.numberFormat, new.numberColor, new.numberFont) = (p.style.numberFormat, p.style.numberColor, p.style.numberFont)
                    }
                    p.style = new
                }
            }
        case nil: break
        }
    }

    // MARK: 复制粘贴。剪贴板由界面管，这里只给内容和收内容

    /// 选中的内容，连同浮动图形，粘贴到别的文档里样子不变
    private var copiedFragment: Document.Fragment? { isDrawing || text.isEmpty ? nil : document.fragment(document.includingFloats(text.range)) }
    var copied: Data? { copiedFragment.flatMap(json) }
    private var questionFragment: Document.Fragment? {
        guard var fragment = copiedFragment, let first = fragment.paragraphs.firstIndex(where: { $0.question != nil }) else { return nil }
        fragment.paragraphs.removeFirst(first)
        for i in fragment.paragraphs.indices { fragment.paragraphs[i].startNumber = nil }
        fragment.isBankCopy = true
        return fragment
    }
    var copiedQuestions: Data? { questionFragment.flatMap(json) }
    var copiedRtf: Data? {
        guard let doc = copiedFragment.map(standalone) else { return nil }
        let settings = Settings.shared
        return try? Rtf.fromDocx(settings.engine.docx(doc, edition: document.edition, map: settings.word).data, map: settings.word)
    }
    /// 片段单独成一篇，样式和公式的样子跟着原文
    private func standalone(_ fragment: Document.Fragment) -> Document {
        var doc = Document(name: "", styles: document.styles)
        (doc.paragraphs, doc.figures, doc.pictures) = (fragment.paragraphs, fragment.figures, fragment.pictures)
        (doc.page, doc.mathLook) = (document.page, document.mathLook)
        return doc
    }
    /// EduEditer 能粘贴的写法。有写不进去的内容时不给，它那边就粘贴文字
    private func wsd(_ fragment: Document.Fragment, isInline: Bool) -> Data? {
        var fragment = fragment
        // EduEditer 粘贴时首段并进光标那一段，样式跟着那一段，题干就不算题了。以题目开头的前面垫一个空段，并进去的是它
        if !isInline, let first = fragment.paragraphs.first, first.kind == .questionTitle {
            fragment.paragraphs.insert(Paragraph(kind: .body, content: [], style: ParagraphStyle()), at: 0)
        }
        let doc = wsdReady(standalone(fragment)), settings = Settings.shared
        return try? doc.wsdClip(map: settings.map, isInline: isInline) { Double(settings.engine.numberWidth(of: $0, $1)) }
    }
    var copiedWsd: Data? {
        guard let fragment = copiedFragment else { return nil }
        let range = text.range, last = range.end.paragraph
        // 最后一段整段都选上了，粘过去才单独成一段
        let isWhole = range.end.path.isEmpty && range.end == document.end(of: last) && (range.start.paragraph < last || range.start == document.start(of: last))
        return wsd(fragment, isInline: !isWhole)
    }
    var copiedQuestionsWsd: Data? { questionFragment.flatMap { wsd($0, isInline: false) } }
    var copiedLatex: Data? { isDrawing || text.isEmpty ? nil : Data(document.copy(text.range).map { Settings.shared.engine.markup.latex(of: $0.content) }.joined(separator: "\n").utf8) }
    /// 有可以剪切、复制的内容：画布里是图形，正文里是文字
    var hasSelection: Bool { session.board.map { !$0.selection.isEmpty } ?? !text.isEmpty }
    func cut() {
        if isDrawing { return removeSelected() }
        let range = document.includingFloats(text.range)
        edit { document, selection in CaretSelection(range == selection.range ? document.clear(selection) : document.delete(range)) }
    }
    func paste(fragment json: String, keepingStyle: Bool) -> Bool {
        guard let fragment = try? JSONDecoder().decode(Document.Fragment.self, from: Data(json.utf8)) else { return false }
        if fragment.isBankCopy == true {
            guard !isDrawing, fragment.paragraphs.first?.question != nil else { return false }
            insert(fragment)
        } else { paste(fragment, keepingStyle: keepingStyle) }
        return true
    }
    /// 有没有当文字粘贴就会丢掉的东西。网页、备忘录复制的文字也带 RTF，那些照文字粘贴，里面的 LaTeX 还能转成公式
    private static func isRich(_ paragraphs: [Paragraph]) -> Bool {
        var hasStress = false
        for item in paragraphs.flatMap(\.content) {
            switch item {
            case .tab, .softBreak: continue
            case .text(_, let mode): if mode == .math { return true }
            case .styled(_, let mode, let look):
                if mode == .math { return true }
                hasStress = hasStress || look.bold == true || look.italic == true || look.underline == true
            default: return true
            }
        }
        return hasStress && !Markup.looksLikeLatex(paragraphs.map(\.plainText).joined(separator: "\n"))
    }
    func paste(rtf value: String, keepingStyle: Bool) -> Bool {
        guard !isDrawing, value.utf8.count <= Rtf.limit / 3 * 4 + 7 else { return false }
        let data = value.hasPrefix("base64:") ? Data(base64Encoded: String(value.dropFirst(7))) : Data(value.utf8)
        let settings = Settings.shared
        guard let data, let doc = try? Document.rtf(data, name: "", styles: settings.styles, map: settings.word, symbols: settings.map, keepsLook: keepingStyle).document else { return false }
        guard doc.paragraphs.contains(where: { !$0.content.isEmpty }), keepingStyle || Self.isRich(doc.paragraphs) else { return false }
        var fragment = Document.Fragment(doc.paragraphs)
        (fragment.figures, fragment.pictures) = (doc.figures, doc.pictures)
        paste(fragment, keepingStyle: keepingStyle)
        return true
    }
    /// EduEditer 复制的内容
    func paste(wsd value: String, keepingStyle: Bool) -> Bool {
        guard !isDrawing, let data = Data(base64Encoded: value), let doc = try? Document.wsdClip(data, map: Settings.shared.map) else { return false }
        var fragment = Document.Fragment(doc.paragraphs)
        (fragment.figures, fragment.pictures) = (doc.figures, doc.pictures)
        paste(fragment, keepingStyle: keepingStyle)
        return true
    }
    private func paste(_ fragment: Document.Fragment, keepingStyle: Bool) {
        edit { document, selection in
            let caret = document.clear(selection)
            return CaretSelection(document.paste(document.adopt(fragment), at: caret, keepingStyle: keepingStyle))
        }
    }
    /// 从 GeoSketch、网页等处复制来的 LaTeX 转成可以编辑的公式；数学状态下不写 $ 也认。其余照打字处理
    func paste(plain string: String) {
        let markup = Settings.shared.engine.markup, isBare = mode == .math && string.contains("\\")
        guard isBare || Markup.looksLikeLatex(string) else { return type(string.swapping("\r\n", for: "\n")) }
        let lines = isBare && !string.contains("$") ? [string.swapping("\n", for: " ")] : Markup.paragraphs(in: string)
        let content = lines.map { markup.parse($0, mode: isBare && !$0.contains("$") ? .math : .normal) }
        let unknown = content.flatMap(Markup.unknownCommands), style = paragraph.style
        if !unknown.isEmpty { say("不认识的写法已按原文保留：" + unknown.prefix(3).map { "\\" + $0 }.joined(separator: "、")) }
        edit { document, selection in
            let caret = document.clear(selection)
            return CaretSelection(document.paste(content.map { Paragraph(kind: .body, content: $0, style: style) }, at: caret, keepingStyle: false))
        }
    }
    /// 有 Markdown 表格的文字（多半是 AI 的回复）整段转换；没有表格，或光标在公式、表格里时返回 false，照普通文字粘贴
    func paste(tables string: String) -> Bool {
        guard canPasteTables, MarkedText.hasTable(in: string) else { return false }
        paste(marked: string)
        say("里面的表格已经转好；要原来的文字，撤销后用“只粘贴文字”")
        return true
    }
    private var canPasteTables: Bool {
        mode != .math && !isDrawing && text.range.start.path.isEmpty && text.range.end.path.isEmpty
    }
    func paste(html string: String) -> Bool {
        guard canPasteTables, string.utf8.count <= 24 << 20 else { return false }
        let blocks = HtmlText.blocks(in: string, Settings.shared.engine.markup)
        guard blocks.contains(where: { if case .grid = $0 { true } else { false } }) else { return false }
        finishComposition()
        paste(blocks: blocks)
        say("里面的表格已经转好；要原来的文字，撤销后用“只粘贴文字”")
        return true
    }
    /// 各列按内容分宽窄：放得下时每列都不折行，放不下时窄的列先满足，剩下的由宽的列平分
    private func columnWidths(_ table: Table, least: Double, room: Double) -> [Double] {
        var widths = Array(repeating: 0.0, count: table.widths.count)
        for cell in table.cells {
            for p in cell.paragraphs {
                for line in p.content.split(separator: .softBreak) {
                    let width = (Settings.shared.engine.width(of: Array(line), p.style) + 14) / Double(cell.columnEnd - cell.column)
                    for c in cell.column..<cell.columnEnd { widths[c] = max(widths[c], width) }
                }
            }
        }
        if widths.reduce(0, { $0 + max($1, least) }) <= room { return widths.map { max($0, least) } }
        var left = room, count = Double(widths.count)
        for n in widths.indices.sorted(by: { widths[$0] < widths[$1] }) {
            widths[n] = min(max(widths[n], 24), left / count)
            (left, count) = (left - widths[n], count - 1)
        }
        return widths
    }
    /// 转换粘贴：LaTeX、Markdown、AI 的回复里的标题、列表、表格、公式都转成能编辑的
    func paste(marked string: String) {
        let blocks = MarkedText.blocks(in: string, Settings.shared.engine.markup)
        guard !blocks.isEmpty else { return say("剪贴板里没有文字") }
        paste(blocks: blocks)
    }
    private func paste(blocks: [MarkedText.Block]) {
        let size = Settings.shared.table, room = columnRoom
        var body = Paragraph(kind: .body, content: [], style: paragraph.style)
        body.style = document.styles.resolve(body.feature)
        func makeTable(_ rows: Int, _ columns: Int, _ cells: [MarkedText.Cell]) -> Table {
            var style = body.style
            (style.firstLineIndent, style.leftIndent, style.rightIndent, style.align, style.before, style.after) = (0, 0, 0, .center, 0, 0)
            let made = cells.map { cell in
                var cellStyle = style
                if let align = cell.align { cellStyle.align = align }
                let p = Paragraph(kind: .body, content: cell.content, style: cellStyle)
                return Table.Cell(column: cell.columns.lowerBound, row: cell.rows.lowerBound,
                                  columnEnd: cell.columns.upperBound, rowEnd: cell.rows.upperBound, paragraphs: [p])
            }
            var table = Table(widths: Array(repeating: 0, count: columns), heights: Array(repeating: size.height, count: rows), cells: made)
            table.widths = columnWidths(table, least: size.width, room: room)
            return table
        }
        var numbers = 0
        let made = blocks.map { block -> Paragraph in
            var p = body
            func item(_ kind: ItemKind, _ content: [Inline]) { p.item = kind; p.style = document.styles.resolve(p.feature); p.content = content }
            if case .number = block { numbers += 1 } else if case .formula = block {} else { numbers = 0 }
            switch block {
            case .text(let content): p.content = content
            case .heading(let level, let content):
                p.kind = [.heading1, .heading2, .heading3][level - 1]
                item(.none, content)
            case .bullet(let content): item(.bullet, content)
            case .number(let content):
                item(.number, content)
                if numbers == 1 { p.startNumber = 1 }
            case .formula(let content):
                p.content = content
                (p.style.align, p.style.firstLineIndent) = (.center, 0)
            case .table(let rows, let aligns):
                let columns = rows.map(\.count).max() ?? 1
                let cells = rows.enumerated().flatMap { r, row in
                    (0..<columns).map { c in
                        MarkedText.Cell(rows: r..<(r + 1), columns: c..<(c + 1),
                                        content: c < row.count ? row[c] : [], align: c < aligns.count ? aligns[c] : nil)
                    }
                }
                p.content = [.table(makeTable(rows.count, columns, cells))]
                p.style.firstLineIndent = 0
            case .grid(let rows, let columns, let cells):
                p.content = [.table(makeTable(rows, columns, cells))]
                p.style.firstLineIndent = 0
            }
            return p
        }
        let unknown = made.flatMap { Markup.unknownCommands(in: $0.content) }
        if !unknown.isEmpty { say("不认识的写法已按原文保留：" + unknown.prefix(3).map { "\\" + $0 }.joined(separator: "、")) }
        edit { document, selection in
            let caret = document.clear(selection)
            return CaretSelection(document.paste(made, at: caret, keepingStyle: true))
        }
    }
}

/// 整理收藏的查找写法：分组、删除
final class PresetSheet: Sheet {
    override func build(_ form: Form, _ e: Editor) {
        let own = e.ownPresets
        (form.title, form.width) = ("收藏的查找写法", 420)
        if own.isEmpty { form.group("") { form.caption("还没有收藏。在查找面板里写好以后，点星号选“收藏现在的写法”。") } }
        for (i, preset) in own.enumerated() {
            form.group(preset.title) {
                form.text("分组", preset.group ?? "", prompt: "不分组") { e.ownPresets[i].group = $0.trimmed().isEmpty ? nil : $0.trimmed() }
                form.buttons([.init("删除") { e.ownPresets.remove(at: i) }])
            }
        }
        form.footer([.init("完成", isMain: true) { e.sheet = nil }])
    }
}
