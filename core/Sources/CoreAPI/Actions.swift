import CoreBase
import EduCore
import EduLayout

// 功能区里的动作：外观、段落、试题、样式、出卷、表格。做法从旧版 EditorModel 和 CommandCenter 搬来

extension Editor {
    /// 光标或选区涉及的段落，段落命令都作用于它们
    var selection: ClosedRange<Int> { text.range.paragraphs }
    var paragraph: Paragraph { document.paragraphs[selection.lowerBound] }
    /// 光标所在的段落；在表格里就是格里的那一段
    var innerParagraph: Paragraph { document.innerParagraph(at: text.range.start) }

    /// 改段落、整份文档的设置，光标留在原处。merging 相同的连续修改并成一次撤销，例如连点加减
    func change(merging key: String? = nil, _ body: (inout Document, ClosedRange<Int>) -> Void) {
        edit(merging: key) { document, selection in body(&document, selection.range.paragraphs); return selection }
    }

    // MARK: 文字外观

    /// 外观的一项：选中一部分文字时改这些字，没有选区或选中整段时改段落样式（自定规则）
    /// 混着选时，受保护的几类字不动，见 Protection.swift
    func setLook<Value: Equatable>(_ style: WritableKeyPath<ParagraphStyle, Value>, _ format: WritableKeyPath<TextFormat, Value?>,
                                   merging key: String? = nil, to new: (Value) -> Value) {
        let selected = text
        // 表格里没有选字时改格里的那一段
        // 注文没有自己的段落样式：没选字时改光标所在的那一行注文
        let row = selected.isEmpty ? document.notePlace(at: selected.head).map { note -> CaretRange in
            let path = note.caret.path + [CaretStep(offset: note.caret.offset, slot: note.row)], start = Caret(paragraph: note.caret.paragraph, path: path)
            return CaretRange(start, start.at(note.note.rows[note.row].length))
        } : nil
        let isWhole = row == nil && (selected.isEmpty || document.coversWholeParagraphs(selected.range)), ranges = row.map { [$0] } ?? document.ranges(of: selected)
        func modes(_ list: [Inline]) -> Set<TextMode> { var all: Set<TextMode> = []; _ = list.formatted { _, mode in all.insert(mode) }; return all }
        let protection = Settings.shared.protection
        let kept = protection.kept(format, among: isWhole ? modes(document.innerParagraphs(in: selected).flatMap(\.content)) : ranges.reduce(into: []) { $0.formUnion(modes(document.copy($1).flatMap(\.content))) })
        change(merging: key) { document, _ in
            guard isWhole else {
                for range in ranges {
                    let own = document.innerParagraph(at: range.start).style[keyPath: style]
                    document.format(range) { f, mode in if !kept.contains(mode) { f[keyPath: format] = new(f[keyPath: format] ?? own) } }
                }
                return
            }
            document.updateParagraphs(in: selected) { p in
                let old = p.style[keyPath: style]
                p.style[keyPath: style] = new(old)
                // 受保护的字记下原来的样子；数学的字体和正斜不看段落，不用记
                let isOwn = format != \TextFormat.italic && format != \TextFormat.cjkFont && format != \TextFormat.latinFont
                // 其余单独设过的字跟着段落走
                p.content = p.content.formatted { f, mode in
                    if kept.contains(mode) { if isOwn || mode != .math, f[keyPath: format] == nil { f[keyPath: format] = old } } else if !selected.isEmpty { f[keyPath: format] = nil }
                }
            }
        }
    }

    /// 选中文字或本段当前的样子；选中的字不一致时为 nil
    func look<Value: Hashable>(_ style: KeyPath<ParagraphStyle, Value>, _ format: KeyPath<TextFormat, Value?>) -> Value? {
        let runs = text.isEmpty ? [] : document.ranges(of: text).flatMap { document.runs(in: $0) }
        guard !runs.isEmpty else { return innerParagraph.style[keyPath: style] }
        let values = Set(runs.map { $0.format[keyPath: format] ?? $0.style[keyPath: style] })
        return values.count == 1 ? values.first : nil
    }
    func toggleLook(_ style: WritableKeyPath<ParagraphStyle, Bool>, _ format: WritableKeyPath<TextFormat, Bool?>) {
        let on = look(style, format) != true
        setLook(style, format) { _ in on }
    }

    /// 下划线没有段落样式，只对选中的文字起作用
    var isUnderlined: Bool { !text.isEmpty && document.ranges(of: text).flatMap { document.runs(in: $0) }.allSatisfy { $0.format.underline == true } }
    func toggleUnderline() {
        let on = !isUnderlined, ranges = document.ranges(of: text)
        change { document, _ in for range in ranges { document.format(range) { $0.underline = on } } }
    }

    // MARK: 修正

    /// 有选中内容时只改选中的，否则改全文
    func repair(_ what: String, _ body: (inout Document, CaretRange?) -> Int) {
        let range = text.isEmpty ? nil : text.range
        var count = 0
        edit { document, selection in
            count = body(&document, range)
            return count == 0 ? selection : CaretSelection(document.clamped(selection.range.start))
        }
        say(count == 0 ? "没有要改的地方" : "\(what) \(count) 处" + (range == nil ? "（全文）" : "") + "，可以撤销")
    }

    /// 分出光标处或选中的手打选择题
    func splitChoices(_ rules: RecognizeRules) {
        var copy = document
        guard let done = copy.splitChoices(in: selection, rules: rules) else { return say(paragraph.question != nil ? "这道题里没有手打的选项" : "没有找到带 A、B、C 选项的题") }
        edit { document, _ in document = copy; return CaretSelection(copy.start(of: done.range.lowerBound)) }
        let options = document.paragraphs[done.range].filter { $0.kind == .options }.flatMap(\.content).count { $0 == .option }
        say(done.questions > 1 ? "已分成 \(done.questions) 道试题，可以撤销" : "已分出 \(options) 个选项，可以撤销")
    }

    /// 一步完成等号对齐：按最宽的左边放一个等号制表位，每行开头补上制表符（自定功能）
    func alignEquals() {
        guard let position = Settings.shared.engine.equalsPosition(for: selection, in: document) else { return say("选中的段落里没有等号") }
        var count = 0
        change { document, range in
            for i in range where document.paragraphs[i].content.hasRelation {
                document.paragraphs[i].content = document.paragraphs[i].content.tabbedAtRelations
                document.paragraphs[i].style.tabs.removeAll { $0.kind == .equals }
                document.paragraphs[i].style.tabs.append(TabStop(position, .equals))
                document.paragraphs[i].style.tabs.sort { $0.position < $1.position }
                count += document.paragraphs[i].content.split(separator: .softBreak).count { Array($0).hasRelation }
            }
        }
        say("已对齐 \(count) 行")
    }

    // MARK: 出卷

    /// 改输出时显示哪些内容
    func show(_ body: (inout Edition) -> Void) { change { document, _ in body(&document.edition) } }

    /// 隐藏和光标所在段落同类型、同级别的全部段落
    func hideSimilar() {
        let kind = Edition.Kind(paragraph), count = document.paragraphs.filter { Edition.Kind($0) == kind }.count
        show { $0.kinds.insert(kind) }
        say("隐藏了 \(count) 段\(kind.title)")
    }

    /// 从光标所在的段落起另起一节；在题里时从这道题开始，不把题拆开
    func breakSection() {
        let at = document.questionRange(at: selection.lowerBound)?.lowerBound ?? selection.lowerBound
        guard at > 0 else { return say("文档开头本来就是第一节") }
        guard document.paragraphs[at].section == nil else { return say("这里已经是一节的开头") }
        change { document, _ in document.breakSection(at: at) }
        say("从这里另起一节")
    }

    // MARK: 表格

    /// 命令作用于选中的格，没有选区时作用于光标所在的格
    var isInTable: Bool { !isDrawing && document.tablePlace(at: text.head) != nil }
    var cellCount: Int { document.cellSelection(text)?.cells.count ?? (isInTable ? 1 : 0) }
    var formulaTarget: (table: Table, cells: [Int])? { isDrawing ? nil : document.cells(for: text).flatMap { at in document.table(at: at.place).map { ($0, at.cells.sorted()) } } }

    /// 一栏有多宽，磅
    var columnRoom: Double {
        let page = document.page, n = Double(max(page.columns, 1))
        return (page.textWidth - (n - 1) * page.columnGap) / n * 72 / 25.4
    }

    /// fills 为 true 时占满整行，否则各列用默认宽度（“小表格”）
    func insertTable(rows: Int, columns: Int, fills: Bool) {
        let size = Settings.shared.table
        var style = innerParagraph.style
        (style.firstLineIndent, style.leftIndent, style.rightIndent, style.align, style.before, style.after) = (0, 0, 0, .center, 0, 0)
        let room = columnRoom
        var table = Table(rows: rows, columns: columns, width: fills ? room : min(size.width * Double(columns), room), height: size.height, style: style)
        if fills { table.fillsWidth = true }
        edit { document, selection in CaretSelection(document.insert(table, at: document.clear(selection))) }
    }

    /// 改表格，光标回到 body 返回的那一格；返回 nil 就留在原来的格附近
    private func editTable(_ body: (inout Table, Set<Int>) -> Int?) {
        guard let (place, cells) = document.cells(for: text) else { return }
        edit { document, selection in
            var caret: Caret?
            document.updateTable(at: place) { table in
                let first = body(&table, cells) ?? min(cells.min() ?? 0, table.cells.count - 1)
                caret = place.caret(table.slot(cell: max(first, 0), paragraph: 0))
            }
            return caret.map { CaretSelection($0) } ?? selection
        }
    }
    /// 改格子的样子，选区不动
    func updateCells(_ body: (inout Table, Set<Int>) -> Void) {
        guard let (place, cells) = document.cells(for: text) else { return }
        change { document, _ in document.updateTable(at: place) { body(&$0, cells) } }
    }

    private typealias Block = (top: Int, bottom: Int, left: Int, right: Int)
    /// 这些格占的行列，bottom、right 不含
    private static func block(_ table: Table, _ cells: Set<Int>) -> Block? {
        let own = cells.map { table.cells[$0] }
        guard let top = own.map(\.row).min(), let bottom = own.map(\.rowEnd).max(), let left = own.map(\.column).min(), let right = own.map(\.columnEnd).max() else { return nil }
        return (top, bottom, left, right)
    }
    private static func cell(_ table: Table, row: Int, column: Int) -> Int? { table.cells.firstIndex { $0.row <= row && $0.rowEnd > row && $0.column <= column && $0.columnEnd > column } }

    enum Side: String, CaseIterable { case above = "Above", below = "Below", left = "Left", right = "Right" }
    func insertCells(_ side: Side) {
        let room = columnRoom
        editTable { table, cells in
            guard let b = Self.block(table, cells) else { return nil }
            switch side {
            case .above: table.insertRow(at: b.top)
            case .below: table.insertRow(at: b.bottom)
            case .left: table.insertColumn(at: b.left, room: room)
            case .right: table.insertColumn(at: b.right, room: room)
            }
            return Self.cell(table, row: side == .below ? b.bottom : b.top, column: side == .right ? b.right : b.left)
        }
    }
    func deleteCells(rows: Bool) {
        guard let (table, cells) = formulaTarget, let b = Self.block(table, Set(cells)) else { return }
        // 删到一行（列）不剩就是删整张表
        if rows ? b.bottom - b.top == table.heights.count : b.right - b.left == table.widths.count { return deleteTable() }
        editTable { table, _ in
            if rows { table.removeRows(b.top...(b.bottom - 1)) } else { table.removeColumns(b.left...(b.right - 1)) }
            return Self.cell(table, row: min(b.top, table.heights.count - 1), column: min(b.left, table.widths.count - 1))
        }
    }
    func deleteTable() {
        guard let place = document.cells(for: text)?.place else { return }
        edit { document, _ in
            let at = Caret(paragraph: place.paragraph, path: place.path, offset: place.offset)
            return CaretSelection(document.delete(CaretRange(at, at.at(place.offset + 1))))
        }
    }
    func mergeCells() { editTable { $0.merge($1) } }
    func splitCell(intoRows: Bool) { editTable { table, cells in cells.min().map { table.split($0, intoRows: intoRows); return $0 } } }
    func toggleDiagonal(_ kind: Table.Diagonal) { let line = tableLine; editTable { table, cells in table.toggleDiagonal(kind, line, in: cells); return cells.min() } }
    func setBorders(_ kind: Table.Borders) { let line = tableLine; updateCells { table, cells in table.setBorders(kind, line, in: cells) } }
    var repeatsHeader: Bool { formulaTarget?.table.repeatsHeader == true }
    func toggleHeader() { updateCells { table, _ in (table.repeatsHeader, table.origin) = (table.repeatsHeader == true ? nil : true, nil) } }
    func alignTable(_ align: TextAlign) { updateCells { table, _ in (table.align, table.fillsWidth, table.origin) = (align, nil, nil) } }
    /// 每列一样宽、每行一样高
    func evenTable(rows: Bool) {
        func even(_ sizes: [Double]) -> [Double] { sizes.map { _ in sizes.reduce(0, +) / Double(sizes.count) } }
        updateCells { table, _ in
            if rows { table.heights = even(table.heights) } else { table.widths = even(table.widths) }
            table.origin = nil
        }
    }

    /// 求和、平均等：上面有数就算上面的，否则算左边的；选了一列时算左边，选了一行时算上面
    func applyQuickFormula(_ formula: String) {
        guard let (table, cells) = formulaTarget else { return }
        let own = cells.map { table.cells[$0] }
        func works(_ side: String) -> Bool { cells.contains { (try? table.value(of: "COUNT(\(side))", in: $0))?.number ?? 0 > 0 } }
        let side = Set(own.map(\.row)).count > 1 && Set(own.map(\.column)).count == 1 ? "LEFT" : Set(own.map(\.column)).count > 1 ? "ABOVE" : works("ABOVE") ? "ABOVE" : "LEFT"
        guard works(side) else { return say(side == "LEFT" ? "左边没有可以计算的数" : "上面没有可以计算的数") }
        setFormula(formula.swapping("{}", for: side), digits: Settings.shared.calculate.tableDigits)
    }
    /// 给选中的格设公式。选了几格时，公式里的地址依次挪动，带 $ 的不动，和电子表格一样
    func setFormula(_ formula: String?, digits: Int) {
        updateCells { table, cells in
            guard let formula, let first = cells.min().map({ table.cells[$0] }) else { return table.setFormula(nil, in: cells) }
            for i in cells.sorted() {
                let cell = table.cells[i]
                table.setFormula(.init(Table.filled(formula, rows: cell.row - first.row, columns: cell.column - first.column), digits: digits), in: [i])
            }
        }
    }
    /// 状态栏里的一句：第几格，有没有公式
    private var cellNote: String? {
        guard let (table, cells) = formulaTarget, let first = cells.first else { return nil }
        return "表格 " + table.address(of: first) + (cells.count == 1 ? table.cells[first].formula.map { " = " + $0.text } ?? "" : " 等 \(cells.count) 格")
    }

    // MARK: 带值的设置和查询

    /// 名字和值的写法见 edu.h
    func set(_ name: String, _ value: String) -> Bool {
        // 缩放只是告诉一声，正在组的字不受影响
        if name == "draw.zoom" { return setDrawing("zoom", value) }
        if name == "paste.html" { return paste(html: value) }
        finishComposition()
        // 表单里的一行：form.哪一页.编号
        if name.hasPrefix("form.") {
            let part = name.split(separator: ".", maxSplits: 2).map(String.init)
            return part.count == 3 && form(part[1])?.perform(part[2], value) == true
        }
        if name.hasPrefix("draw.") { return setDrawing(String(name.dropFirst(5)), value) }
        if name.hasPrefix("brush.") { return setBrush(String(name.dropFirst(6)), value) }
        if name.hasPrefix("search.") { return setSearch(String(name.dropFirst(7)), value) }
        switch name {
        case let name where name.hasPrefix("ruler."): return setRuler(String(name.dropFirst(6)), value)
        case let name where name.hasPrefix("outline."): return setOutline(String(name.dropFirst(8)), value)
        case "column.move": return moveColumn(value)
        // 入库用：整份识别成试题，不看预览。本来就有标好的试题时不动
        case "question.recognize": recognizeAll()
        case "words": return setWords(value)
        case "answer": return setAnswer(value)
        case "insert.picture": return insertPicture(value)
        case "questions.insert": return insert(questions: value)
        case "question.fill":
            let parts = value.split(separator: "\n", maxSplits: 1)
            return parts.count == 2 && UUID(uuidString: String(parts[0])).map { fill(question: $0, with: String(parts[1])) } ?? false
        case "questions.replace":
            let parts = value.split(separator: "\n", maxSplits: 1)
            return parts.count == 2 && Int(parts[0]).map { replace(question: $0, with: String(parts[1])) } ?? false
        case "questions.settle":
            let parts = value.split(separator: "\n", maxSplits: 1)
            return parts.count == 2 && Int(parts[0]).map { settle(question: $0, source: String(parts[1])) } ?? false
        case "questions.score":
            let parts = value.split(separator: " "), list = parts.dropFirst().compactMap { Int($0) }
            return list.count == parts.count - 1 && Double(parts.first ?? "").map { score(questions: list, $0) } ?? false
        case "questions.move", "questions.remove":
            let n = value.split(separator: " ").compactMap { Int($0) }
            return name == "questions.move" ? n.count == 2 && move(question: n[0], to: n[1]) : n.count == 1 && remove(question: n[0])
        case "insert.media": return insertMedia(value)
        // 导出前选版本，value 是 pdf 或 docx
        case "export": sheet = ExportSheet(self, value)
        case "paste.fragment": return paste(fragment: value, keepingStyle: false)
        case "paste.rtf": return paste(rtf: value, keepingStyle: false)
        case "paste.rtf.original": return paste(rtf: value, keepingStyle: true)
        case "paste.original": return paste(fragment: value, keepingStyle: true)
        case "paste.wsd": return paste(wsd: value, keepingStyle: false)
        case "paste.wsd.original": return paste(wsd: value, keepingStyle: true)
        case "paste.text": paste(plain: value)
        case "paste.marked": paste(marked: value)
        case "paste.tables": return paste(tables: value)
        case "paste.shapes": return paste(shapes: value)
        case "insert.sketch": return insert(sketch: value)
        case "text.font": setLook(\.cjkFont, \.cjkFont) { _ in value }
        case "text.size":
            guard let size = Double(value), size >= 1, size <= 400 else { return false }
            setLook(\.size, \.size) { _ in size }
        case "text.color": setLook(\.color, \.color) { _ in value }
        case "table.insert":
            let part = value.split(separator: " ")
            guard part.count >= 2, let rows = Int(part[0]), let columns = Int(part[1]), (1...200).contains(rows), (1...60).contains(columns) else { return false }
            insertTable(rows: rows, columns: columns, fills: part.last != "small")
        case "table.fill":
            guard isInTable else { return false }
            updateCells { table, cells in for i in cells { table.cells[i].fill = value.isEmpty ? nil : value } }
        case "table.line":
            let part = value.split(separator: " ")
            guard part.count == 2, let width = Double(part[1]) else { tableLine = .standard; break }
            tableLine = .init(color: String(part[0]), width: width * 72 / 25.4)
        default: return false
        }
        return true
    }

    /// 界面要显示的当前样子
    struct Look: Encodable {
        /// 选中的字不一致时没有这几项
        var font: String?, size: Double?, color: String?
        /// 表格里第几格
        var cell: String?
        /// 输出时有内容不显示
        var hides: Bool
    }
    func query(_ name: String) -> Data? {
        switch name {
        case "look":
            return json(Look(font: look(\.cjkFont, \.cjkFont), size: look(\.size, \.size), color: look(\.color, \.color), cell: cellNote, hides: document.edition != .all))
        case "search": return searchView
        case "ruler": return ruler
        case "outline": return outline(showing: outlineCategories)
        case "paper": return outline(showing: Set(QuestionClass.allCases), hasScores: true)
        case "bookmarks": return bookmarks
        case "exportCheck": return json(exportCheck)
        case "wordNotes": return json(wordNotes)
        case let name where name.hasPrefix("play "): return Int(name.dropFirst(5)).flatMap(playPage)
        case "status": return status
        case let name where name.hasPrefix("spot "): return spot(String(name.dropFirst(5)))
        case "copy.fragment": return copied
        case "copy.questions": return copiedQuestions
        case "copy.rtf": return copiedRtf
        case "copy.wsd": return copiedWsd
        case "copy.questions.wsd": return copiedQuestionsWsd
        case "copy.latex": return copiedLatex
        case "copy.shapes": return copiedShapes
        case "copy.sketch": return copiedSketch
        case "drawing": return boardState
        case "words": return wordState
        case "field": return shownField
        case "sent": defer { session.sent = nil }; return sentSketch
        case let name where name.hasPrefix("cursor "): return Touch(String(name.dropFirst(7))).map { Data(cursor(at: $0).utf8) }
        // 表单里点了“存成文件”以后，界面来取内容
        case "question": return bankChanges
        case "places": return questionPlaces
        case "recognized": return json(recognized)
        case "questions": return harvest
        case "question.asked": return asked(selection)
        case let name where name.hasPrefix("question.asked "):
            guard let id = UUID(uuidString: String(name.dropFirst(15))), let i = document.paragraphs.firstIndex(where: { $0.question?.id == id }) else { return nil }
            return asked(i...i)
        // 正在画图或组字，这时先别往文档里补东西
        case "busy": return isDrawing || composition != nil ? Data("1".utf8) : nil
        case "tip": return tip.flatMap(json)
        // 还是一张白纸：只有一个空段
        case "blank":
            let p = document.paragraphs[0]
            return document.paragraphs.count == 1 && p.content.isEmpty && p.kind == .body && p.question == nil && p.figure == nil && !isDrawing && composition == nil ? Data("1".utf8) : nil
        // 全文的字，资料里搜文件用
        case "plain": return Data(document.paragraphs.map(\.plainText).joined(separator: "\n").utf8)
        case "exported": defer { exported = nil }; return exported
        // 用户存的模板、收藏等，要写回磁盘的
        case "writes":
            guard !Settings.shared.writes.isEmpty else { return nil }
            defer { Settings.shared.writes = [] }
            return json(Settings.shared.writes)
        case let name where name.hasPrefix("form."): return shownForm(String(name.dropFirst(5)))?.data
        // 上一条命令要说的话，取走就没有了
        case "message": defer { message = nil }; return message.map { Data($0.utf8) }
        default: return nil
        }
    }
}

extension Commands {
    /// 能亮起、能变灰的命令
    nonisolated(unsafe) static let actions: [String: Command] = {
        var all: [String: Command] = [:]
        func add(_ id: String, isOn: @escaping (Editor) -> Bool = { _ in false }, isEnabled: @escaping (Editor) -> Bool = { _ in true }, _ run: @escaping (Editor) -> Void) {
            all[id] = Command(run: { e, _ in run(e); return true }, isOn: isOn, isEnabled: isEnabled)
        }
        let settings = Settings.shared

        // 文字外观
        add("text.bold", isOn: { $0.look(\.bold, \.bold) == true }) { $0.toggleLook(\.bold, \.bold) }
        add("text.italic", isOn: { $0.look(\.italic, \.italic) == true }) { $0.toggleLook(\.italic, \.italic) }
        add("text.underline", isOn: { $0.isUnderlined }, isEnabled: { !$0.text.isEmpty }) { $0.toggleUnderline() }
        add("text.larger") { $0.setLook(\.size, \.size, merging: "text.size") { $0 + 1 } }
        add("text.smaller") { $0.setLook(\.size, \.size, merging: "text.size") { max(5, $0 - 1) } }

        add("text.protect", isOn: { _ in settings.protection.isOn }) { _ in settings.protection.isOn.toggle() }
        for mode in TextMode.allCases {
            for part in Protection.Part.allCases {
                add("text.protect.\(mode.rawValue)\(part.rawValue)", isOn: { _ in settings.protection[part].contains(mode) }, isEnabled: { _ in settings.protection.isOn }) { _ in settings.protection[part].formSymmetricDifference([mode]) }
            }
        }
        addLetters { add($0, isEnabled: $1, $2) }
        add("dict.manager") { $0.sheet = WordBooksSheet() }
        add("dict.pane") { $0.sheet = WordListSheet(nil) }
        add("dict.add", isEnabled: { !$0.text.isEmpty && !$0.isDrawing }) { $0.addWord() }
        add("insert.specialSymbol", isEnabled: { !$0.isDrawing }) { $0.sheet = CharactersSheet() }
        add("formula.column", isEnabled: { !$0.isDrawing }) { $0.sheet = ColumnArithmeticSheet() }
        add("formula.chemistry", isEnabled: { !$0.isDrawing }) { $0.sheet = ChemicalStructureSheet() }
        add("edit.vector") { $0.sheet = VectorSheet() }

        // 修正
        if let rules = settings.repair {
            add("edit.fixPunctuation") { e in e.repair("已纠正标点") { $0.fixPunctuation(in: $1, rules: rules) } }
            add("edit.fixMath") { e in e.repair("已改成数学") { $0.mathize(in: $1, rules: rules, markup: settings.engine.markup) } }
            add("edit.joinLines") { e in e.repair("已清除换行") { $0.joinLines(in: $1, rules: rules) } }
        }
        add("edit.removeSpaces") { e in e.repair("已删除空格") { $0.removeSpaces(in: $1) } }
        add("edit.vectorArrow") { e in e.repair("已改成箭头") { $0.convertVectors(VectorRule(task: .arrow), in: $1) } }
        add("edit.vectorBold") { e in e.repair("已改成粗体") { $0.convertVectors(VectorRule(task: .bold), in: $1) } }

        // 段落
        for kind in ParagraphKind.allCases where !kind.isQuestionPart { add("para.\(kind.rawValue)", isOn: { $0.paragraph.kind == kind }) { e in e.change { $0.setKind(kind, in: $1) } } }
        for item in ItemKind.allCases { add("item.\(item.rawValue)", isOn: { $0.paragraph.item == item }) { e in e.change { $0.setItem(item, in: $1) } } }
        add("level.up", isEnabled: { $0.paragraph.level < Paragraph.levelRange.upperBound }) { e in e.change { $0.shiftLevel(1, in: $1) } }
        add("level.down", isEnabled: { $0.paragraph.level > 0 }) { e in e.change { $0.shiftLevel(-1, in: $1) } }
        for align in TextAlign.allCases {
            add("align.\(align.rawValue)", isOn: { $0.innerParagraph.style.align == align }) { e in
                let selected = e.text
                e.change { document, _ in document.updateParagraphs(in: selected) { $0.style.align = align } }
            }
        }
        add("align.equals", isOn: { $0.paragraph.style.tabs.contains { $0.kind == .equals } }) { $0.alignEquals() }
        add("page.seal", isOn: { $0.document.page.seal != nil }) { e in e.change { document, _ in document.page.seal = document.page.seal == nil ? PageSeal() : nil } }
        add("page.background", isOn: { $0.document.page.backdrop != nil }) { $0.sheet = BackdropSheet() }
        add("anim.default", isOn: { $0.document.playback?.isOn ?? true }) { $0.sheet = PlaySheet() }
        add("anim.paragraph", isOn: { $0.paragraph.play != nil }, isEnabled: { !$0.isDrawing }) { $0.sheet = ParagraphPlaySheet() }
        add("play.media", isEnabled: { $0.mediaFigure != nil }) { $0.sheet = MediaSheet() }
        add("anim.transition") { $0.sheet = TurnSheet() }
        add("page.master") { $0.sheet = MasterSheet() }
        add("page.colors") { $0.sheet = ThemeSheet() }
        for (id, kind) in [("insert.textPage", InsertPageSheet.Kind.text), ("insert.tablePage", .table), ("insert.drawPage", .drawing)] { add(id) { $0.sheet = InsertPageSheet(kind) } }
        for count in 1...3 { add("layout.columns.\(count)", isOn: { $0.document.page.columns == count }) { e in e.change { document, _ in document.page.columns = count } } }
        add("insert.pageBreak", isOn: { $0.paragraph.startsPage }) { e in e.change { $0.paragraphs[$1.lowerBound].startsPage.toggle() } }
        add("insert.columnBreak", isOn: { $0.paragraph.startsColumn }) { e in
            e.change { document, range in
                document.paragraphs[range.lowerBound].startsColumn.toggle()
                if document.paragraphs[range.lowerBound].startsColumn { document.paragraphs[range.lowerBound].startsPage = false }
            }
        }
        add("paragraph.keepsNext", isOn: { $0.paragraph.keepsNext }) { e in
            let on = !e.paragraph.keepsNext
            e.change { for i in $1 { $0.paragraphs[i].keepsNext = on } }
        }

        // 试题
        add("question.toggle", isOn: { $0.paragraph.question != nil }) { e in
            let action = e.document.questionAction(at: e.selection.lowerBound)
            e.change { $0.toggleQuestion(in: $1) }
            e.say(action == .create ? "已设为试题" : action == .dissolve ? "已解除试题标记" : "已从本段起拆成新题")
        }
        for category in QuestionClass.allCases { add("question.class\(category.rawValue)", isOn: { $0.paragraph.question?.category == category }) { e in e.change { $0.setCategory(category, in: $1) } } }
        for (id, role) in [("question.answer", ParagraphKind.answer), ("question.analysis", .analysis)] {
            add(id, isOn: { $0.paragraph.kind == role }, isEnabled: { $0.paragraph.question != nil && $0.paragraph.kind != .questionTitle }) { e in e.change { $0.toggleRole(role, in: $1) } }
        }
        for columns in [nil, 1, 2, 3, 4, 5, 6] as [Int?] {
            add("columns.\(columns.map(String.init) ?? "default")", isOn: { $0.paragraph.kind == .options && $0.paragraph.optionColumns == columns }, isEnabled: { $0.paragraph.kind == .options }) { e in
                e.change { $0.setOptionColumns(columns, at: $1.lowerBound) }
            }
        }
        add("columns.similar", isEnabled: { $0.paragraph.kind == .options }) { e in e.change { $0.setOptionColumns($0.paragraphs[$1.lowerBound].optionColumns, at: $1.lowerBound, similar: true) } }
        add("question.pageBreak", isOn: { $0.paragraph.question?.breaksAfter == true }, isEnabled: { $0.paragraph.question != nil }) { e in
            let on = e.paragraph.question?.breaksAfter != true
            e.change { $0.changeQuestions(in: .question, from: $1) { $0.breaksAfter = on } }
        }
        if let rules = settings.recognize { add("question.split") { $0.splitChoices(rules) } }

        // 样式
        add("style.spread") { e in
            var count = 0
            e.change { count = $0.spreadStyle(from: $1) }
            e.say("已登记样式，并应用到 \(count) 个类似段落")
        }
        add("style.refresh") { e in e.change { $0.refreshStyle(in: $1) }; e.say("已按样式表刷新选中的 \(e.selection.count) 段") }
        add("style.register") { e in
            e.change { document, range in for i in range { document.styles.register(document.paragraphs[i].style, for: document.paragraphs[i].feature) } }
            e.say("已添加到样式表")
        }

        add("text.style") { $0.sheet = MathLookSheet($0) }
        add("style.manager") { $0.sheet = StyleManagerSheet($0) }
        add("style.ornament", isOn: { e in e.labelled.map { e.document.paragraphs[$0].style.ornament != nil } ?? false }, isEnabled: { $0.labelled != nil }) { $0.editLabel() }

        // 窗口
        add("layout.tabs", isOn: { !$0.paragraph.style.tabs.isEmpty }) { $0.sheet = TabStopsSheet() }
        add("question.next", isEnabled: { $0.paragraph.question != nil }) { e in
            e.edit { document, selection in document.nextQuestion(from: selection.head.paragraph).map { CaretSelection($0) } ?? selection }
        }
        for start in settings.starts { add("question.new.\(start.id)") { $0.begin(start) } }
        add("question.forward", isEnabled: { $0.paragraph.question != nil }) { $0.nextQuestion() }
        add("question.cancel", isEnabled: { $0.paragraph.question != nil }) { e in
            let i = e.document.questionRange(at: e.selection.lowerBound)!.lowerBound
            e.change { document, _ in document.toggleQuestion(in: i...i) }
            e.say("已取消试题标记，文字还在")
        }
        add("question.remove", isEnabled: { $0.paragraph.question != nil }) { e in if e.removeQuestion() { e.say("已删掉这道题，可以撤销") } }
        add("question.boxes") { $0.sheet = AnswerBoxesSheet() }
        add("insert.answers") { $0.sheet = AnswerSheetSheet() }
        add("show.hidden") { $0.sheet = HiddenKindsSheet() }
        add("file.lesson", isEnabled: { !$0.isDrawing }) { $0.sheet = LessonSheet() }
        add("file.lesson.save", isEnabled: { !$0.isDrawing && $0.query("blank") == nil }) { $0.sheet = SaveLessonSheet($0) }
        add("file.print") { $0.sheet = ImpositionSheet($0) }
        add("search.organize") { $0.sheet = PresetSheet() }
        if let rules = settings.recognize { add("question.batch") { $0.sheet = RecognizeSheet($0, rules) } }

        // 查找和格式刷
        add("edit.find", isOn: { $0.search.isOpen }) { $0.openSearch() }
        add("edit.replace") { $0.openSearch() }
        add("edit.findNext") { $0.findNext() }
        add("edit.findPrevious") { $0.findNext(backward: true) }
        add("search.close") { $0.closeSearch() }
        add("search.replaceOne") { $0.replaceOne() }
        add("search.replaceAll") { $0.replaceAll() }
        add("edit.formatPainter", isOn: { $0.painter != nil }) { $0.pickFormat() }
        add("painter.apply", isEnabled: { $0.painter != nil }) { $0.paint() }
        add("painter.stop", isEnabled: { $0.painter != nil }) { $0.painter = nil }
        add("sheet.close") { $0.sheet = nil }
        add("file.recovered") { $0.markUnsaved() }
        add("edit.cut", isEnabled: { $0.hasSelection }) { $0.cut() }

        // 插入
        add("insert.blank") { $0.insert(markup: "\\blank{6}") }
        add("insert.judgeBox") { $0.replaceSelection(with: [.choice("√")]) }
        add("insert.choiceBox") { $0.insert(markup: "（　　）") }
        add("insert.section") { $0.breakSection() }
        add("insert.toc", isOn: { $0.document.isContentsEntry($0.selection.lowerBound) }) { $0.sheet = ContentsSheet($0) }
        add("insert.toc.update", isEnabled: { $0.hasContents }) { e in
            if let range = e.document.contentsRange(near: e.selection.lowerBound) { e.placeContents(e.document.contentsOptions(of: range)) }
        }
        add("insert.bookmark", isEnabled: { !$0.isDrawing }) { $0.sheet = BookmarksSheet() }
        add("insert.footnote", isEnabled: { !$0.isDrawing }) { $0.insertNote(isEnd: false) }
        add("insert.endnote", isEnabled: { !$0.isDrawing }) { $0.insertNote(isEnd: true) }

        // 出卷。按钮本身在显示和完全隐藏之间切换
        for (name, path) in [("answers", \Edition.answers), ("analysis", \.analysis), ("space", \.space)] {
            for part in Edition.Part.allCases { add("show.\(name).\(part.rawValue)", isOn: { $0.document.edition[keyPath: path] == part }) { e in e.show { $0[keyPath: path] = part } } }
            add("show.\(name)", isOn: { $0.document.edition[keyPath: path] != .shown }) { e in e.show { $0[keyPath: path] = $0[keyPath: path] == .shown ? .hidden : .shown } }
        }
        add("show.similar") { $0.hideSimilar() }
        add("show.all", isEnabled: { $0.document.edition != .all }) { e in e.show { $0 = .all }; e.say("全部内容都显示了") }
        for (name, preset) in [("teacher", Edition.teacher), ("student", .student)] {
            add("edition.\(name)", isOn: { $0.document.edition == $0.document.edition.switched(to: preset) }) { e in e.show { $0 = $0.switched(to: preset) } }
        }

        add("insert.calculate", isEnabled: { !$0.text.isEmpty }) { $0.calculateSelection() }
        add("parts.crop", isEnabled: { $0.targetPicture != nil }) { $0.openPictureSheet() }
        add("parts.adjust", isEnabled: { $0.targetPicture != nil }) { $0.openPictureSheet() }
        addDrawing { add($0, isOn: $1, isEnabled: $2, $3) }

        // 表格
        func table(_ id: String, isOn: @escaping (Editor) -> Bool = { _ in false }, isEnabled: @escaping (Editor) -> Bool = { $0.isInTable }, _ run: @escaping (Editor) -> Void) { add(id, isOn: isOn, isEnabled: isEnabled, run) }
        for side in Editor.Side.allCases { table("table.insert\(side.rawValue)") { $0.insertCells(side) } }
        table("table.deleteRow") { $0.deleteCells(rows: true) }
        table("table.deleteColumn") { $0.deleteCells(rows: false) }
        table("table.delete") { $0.deleteTable() }
        table("table.merge", isEnabled: { $0.cellCount > 1 }) { $0.mergeCells() }
        table("table.split") { $0.splitCell(intoRows: false) }
        table("table.splitRows") { $0.splitCell(intoRows: true) }
        table("table.evenRows") { $0.evenTable(rows: true) }
        table("table.evenColumns") { $0.evenTable(rows: false) }
        table("table.header", isOn: { $0.repeatsHeader }) { $0.toggleHeader() }
        for kind in Table.Borders.allCases { table("table.borders.\(kind.rawValue)") { $0.setBorders(kind) } }
        for kind in Table.Diagonal.allCases { table("table.diagonal.\(kind.rawValue)") { $0.toggleDiagonal(kind) } }
        for align in [TextAlign.left, .center, .right] { table("table.align.\(align.rawValue)") { $0.alignTable(align) } }
        table("table.formula") { $0.sheet = FormulaSheet($0) }
        for item in settings.calculate.quick { table("table.formula.\(item.id ?? item.title)") { $0.applyQuickFormula(item.text) } }
        return all
    }()
}
