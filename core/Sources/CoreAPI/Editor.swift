import CoreBase
import EduCore
import EduLayout

/// 一份打开的文档，连同选区、撤销记录和排版。界面的每个动作都落到这里
public final class Editor {
    struct State { var document: Document, text: CaretSelection }
    /// 输入法正在组的字。只参与排版，确认后才写进文档
    struct Composition: Equatable { var text: String, caret: Int }

    private(set) var document: Document
    private(set) var text = CaretSelection(Caret(paragraph: 0))
    var mode = TextMode.normal { didSet { autoMath = false; wordHits = nil } }
    /// 助记符的候选，见 Words.swift；逐字修正改到哪了，见 Letters.swift
    var wordHits: WordHits?, letterFix: LetterFix?
    /// 光标移进公式而自动切到数学时为 true，移出来后恢复常规
    private var autoMath = false
    private(set) var undos: [State] = [], redos: [State] = []
    private(set) var layout: DocumentLayout
    private(set) var revision: Int64 = 1
    private(set) var composition: Composition?
    private var saved: Document?
    /// 连续打字、连点加减并成一次撤销；移动光标或做别的操作后断开
    private var joining: String?
    /// 要告诉用户的一句话，由界面取走
    var message: String?
    func say(_ text: String) { message = text }
    /// 右侧栏改样式的范围，正在起的模板名字
    var styleScope = StyleScope.similar, templateName: String?
    /// 点标尺时放哪种制表位
    var tabKind = TabStop.Kind.left
    /// 打开着的窗口，后开的盖住先开的。设成 nil 关掉最上面的一个
    private var sheets: [Sheet] = []
    /// 入库时整份识别出来的题
    var recognized: [Recognized] = []
    /// 改题库里的题时，各段是题目的哪一项，见 Bank.swift
    var bankPaths: [UUID: BankPaper.Path]?, bankBody: BankPaper.Body?, bankPictures: [String: Figure] = [:]
    var sheet: Sheet? {
        get { sheets.last }
        set { shownForms = [:]; if let newValue { sheets.append(newValue) } else { _ = sheets.popLast(); exportEdition = nil } }
    }
    /// 界面正显示着的表单。窗口关掉、文档改了以后不能再用
    var shownForms: [String: Form] = [:]
    var search = SearchState()
    /// 拿着格式刷时，取来的样子
    var painter: Painter?
    /// 导航里显示哪几类试题
    var outlineCategories = Set(QuestionClass.allCases)
    /// 打开时没能照样读进来的内容
    private(set) var notes: [String] = []
    /// 上一次导出 Word 时，Word 里做不到、没有照原样写的地方
    private(set) var wordNotes: [String] = []
    /// 导出时选的版本；nil 用文档自己的
    var exportEdition: Edition? { didSet { if exportEdition != oldValue { output = nil } } }
    /// 左侧空白处按下时的那一段，接着拖就按行选
    private var lineAnchor: CaretRange?
    /// 要交给界面存成文件的内容
    var exported: Data?
    /// 画布、画笔、工具，见 Drawing/Board.swift
    var session = DrawSession()
    /// 这次套用的模板从哪一段到哪一段，Tab 只在里面走
    var lessonRanges: [UUID: UUID] = [:]
    /// 接下来画的表格线
    var tableLine = Table.Cell.Line.standard
    /// 上下移动时保持的横向位置
    private var goalX: CGFloat?
    private var output: DocumentLayout?
    private let settings = Settings.shared
    private var engine: LayoutEngine

    init(_ document: Document) {
        self.document = document
        saved = document
        engine = settings.engine
        layout = engine.layout(document, editing: true)
        text = CaretSelection(document.start(of: 0))
    }

    convenience init() {
        let settings = Settings.shared
        var document = Document(name: "", paragraphs: [Paragraph(kind: .body, content: [], style: settings.startStyles.resolve(StyleFeature(kind: .body)))], styles: settings.startStyles)
        if let page = settings.page { document.page = page }
        document.mathLook = settings.startMath
        self.init(document)
    }

    static func open(_ data: Data) throws -> Editor {
        let settings = Settings.shared
        if Document.isDocx(data) { 
            let (document, notes) = try Document.docx(data, name: "", styles: settings.styles, map: settings.word, symbols: settings.map), editor = Editor({ var new = document; new.mathLook = settings.startMath; return new }())
            editor.notes = notes
            // 普通试卷直接进到识别的预览，取消就保持原样
            if let rules = settings.recognize, !QuestionScan(document, rules: rules).questions.isEmpty { editor.sheet = RecognizeSheet(editor, rules) }
            return editor
        }
        let editor = Editor(try Document.isWsd(data) ? Document.wsd(data, name: "", map: settings.map) : DocumentFile.read(data, markup: settings.engine.markup, map: settings.map))
        editor.notes = editor.document.source?.notes ?? []
        return editor
    }

    enum Format: Int32 { case wsd, word, native }
    func data(_ format: Format) throws -> Data {
        let document = settledDocument
        switch format {
        case .word:
            let made = engine.docx(document, edition: exportEdition, map: settings.word)
            wordNotes = made.notes
            return made.data
        case .native: return try DocumentFile(document, markup: engine.markup, figures: engine.figures).data(markup: engine.markup)
        case .wsd:
            let document = wsdReady(document)
            let whole = document.page.keepsQuestions ? engine.layout(document, edition: .all).shortQuestions(document) : []
            return try document.wsdData(map: settings.map, whole: whole, numberWidth: { [engine] in Double(engine.numberWidth(of: $0, $1)) })
        }
    }

    /// 内置配图还没有随文档保存，图中的标注换成文字
    func wsdReady(_ document: Document) -> Document {
        var document = document
        document.figures = engine.figures.merging(document.figures) { $1 }.mapValues { $0.labels.isEmpty ? $0 : $0.settlingLabels(engine.markup) }
        return document
    }

    var isModified: Bool { document != saved }
    func markSaved() { saved = document }
    /// 从自动备份恢复的，内容还没有存过
    func markUnsaved() { saved = nil }

    // MARK: 显示

    /// 打印和导出用的排版，按文档的版本隐藏答案等
    var outputLayout: DocumentLayout {
        if let output { return output }
        let new = engine.layout(settledDocument, edition: exportEdition ?? document.edition)
        output = new
        return new
    }

    /// 导出前检查，直接复用已有排版结果不重排
    var exportCheck: [ExportIssue] {
        let doc = settledDocument, edition = exportEdition ?? doc.edition
        let usedLayout = output ?? layout, usedEdition: Edition = output != nil ? edition : .all
        return ExportCheck.check(
            document: doc,
            layout: usedLayout,
            edition: edition,
            layoutEdition: usedEdition,
            builtinFigures: engine.figures,
            pictureFonts: engine.pictureFonts,
            writingHints: Set(settings.lessonFields(in: doc).hints.keys)
        )
    }

    /// 编辑时画一页；提示可以分别开关
    func draw(page: Int, aid: Bool, marks: Bool, guides: Bool) -> [DrawCommand] {
        var options = RenderOptions()
        options.mathAid = aid ? settings.color("mathAid") : nil
        options.marks = marks ? settings.color("mark") : nil
        options.guides = guides
        options.prompts = guides ? settings.prompts : [:]
        if guides { options.writingHints = settings.lessonFields(in: layout.document).hints }
        options.categoryColors = [.one: settings.color("class1"), .two: settings.color("class2"), .three: settings.color("class3")]
        options.answerGuide = settings.color("class1")
        options.analysisGuide = settings.color("redPen")
        return draw(page, layout, options)
    }
    func drawOutput(page: Int) -> [DrawCommand] { draw(page, outputLayout, .output) }
    private func draw(_ page: Int, _ layout: DocumentLayout, _ options: RenderOptions) -> [DrawCommand] {
        guard layout.pages.indices.contains(page) else { return [] }
        let canvas = Canvas()
        Renderer(options: options).draw(page: page, of: layout, in: canvas)
        return canvas.finish()
    }

    /// 屏幕上画的光标；组字时在组字内容里面
    var visibleCaret: Caret { composition.map { compositionStart.at(compositionStart.offset + $0.caret) } ?? text.head }
    /// 组字内容占的范围，画下划线用
    var compositionRange: CaretRange? { composition.map { CaretRange(compositionStart, compositionStart.at(compositionStart.offset + $0.text.count)) } }
    /// 与插入的规则一致：前面紧挨空方框时，内容从方框的位置开始
    private var compositionStart: Caret {
        let caret = text.head, list = document.list(at: caret)
        return caret.at(caret.offset - (list.unit(at: caret.offset) != .slot && list.unit(at: caret.offset - 1) == .slot ? 1 : 0))
    }

    func selectionRects(page: Int) -> [CGRect] {
        guard composition == nil, !text.isEmpty else { return [] }
        return document.cellSelection(text).map { layout.rects(of: $0.cells, in: $0.place, page: page) } ?? layout.rects(of: text.range, page: page)
    }
    /// 组字内容下面的横线
    func compositionRects(page: Int) -> [CGRect] {
        guard let range = compositionRange else { return [] }
        let bottom = layout.rect(of: range.start)?.rect.maxY
        return layout.rects(of: range, page: page).map { r in
            // 正文的选区框是整行高，横线要贴着字
            let y = range.start.path.isEmpty && r.minY < (bottom ?? 0) ? min(r.maxY, bottom ?? r.maxY) : r.maxY - 2
            return CGRect(x: r.minX, y: y, width: r.width, height: 0.8)
        }
    }

    // MARK: 选区

    func select(_ new: CaretSelection) { joining = nil; place(new) }

    private func place(_ new: CaretSelection) {
        (wordHits, letterFix) = (nil, nil)
        var head = document.clamped(new.head)
        head.upstream = new.head.upstream
        text = CaretSelection(anchor: document.clamped(new.anchor), head: head)
        // 移进公式自动用数学，移出来恢复原来的模式
        // 表格的格子、注文里照常打字，进了里面的公式才算
        let isInside = head.path.count > document.paragraphDepth(at: head)
        if isInside, mode != .math, !autoMath { mode = .math; autoMath = true } else if !isInside, autoMath { mode = .normal }
    }

    enum Click: Int32 { case place, extend, word, paragraph, line, question, lines, follow }
    func click(page: Int, at point: CGPoint, _ kind: Click) {
        finishComposition()
        finishDrawing()
        goalX = nil
        guard layout.pages.indices.contains(page), let caret = layout.caret(at: point, page: page) else { return }
        let paragraph = caret.paragraph
        func pick(_ range: CaretRange) { lineAnchor = range; select(CaretSelection(anchor: range.start, head: range.end)) }
        func line() -> CaretRange { CaretRange(layout.lineEdge(of: caret, end: false) ?? caret, layout.lineEdge(of: caret, end: true) ?? caret) }
        switch kind {
        // 左侧空白：单击选行，双击选段，三击选整题（A04 09:31–10:14），接着拖按行扩大
        case .line: pick(line())
        case .question:
            let whole = document.questionRange(at: paragraph) ?? paragraph...paragraph
            pick(CaretRange(document.start(of: whole.lowerBound), document.end(of: whole.upperBound)))
        case .lines:
            guard let from = lineAnchor else { return }
            let to = line(), isBackward = to.start.isBefore(from.start)
            select(CaretSelection(anchor: isBackward ? from.end : from.start, head: isBackward ? to.start : to.end))
        case .place: select(CaretSelection(document.settled(caret)))
        case .follow: if !follow(caret) { select(CaretSelection(caret)) }
        case .extend: select(CaretSelection(anchor: text.anchor, head: caret))
        case .word:
            // 双击处往前退到词头，再到词尾
            let end = document.movedByWord(caret, forward: true), start = document.movedByWord(end, forward: false)
            select(CaretSelection(anchor: start.isBefore(caret) || start.isSamePlace(caret) ? start : caret, head: end))
        case .paragraph: pick(CaretRange(document.start(of: paragraph), document.end(of: paragraph)))
        }
    }

    /// 移动光标。下面几个返回 false 表示动不了
    func move(_ to: Caret?, extend: Bool) -> Bool {
        guard let to else { return false }
        select(extend ? CaretSelection(anchor: text.anchor, head: to) : CaretSelection(to))
        return true
    }
    func moveVertically(down: Bool, lines: Int, extend: Bool) -> Bool {
        guard let x = goalX ?? layout.rect(of: text.head)?.rect.minX else { return false }
        var caret = text.head
        for _ in 0..<lines { caret = layout.vertical(from: caret, down: down, x: x) ?? caret }
        defer { goalX = x }
        return move(extend ? caret : document.settled(caret), extend: extend)
    }
    func lineEdge(end: Bool) -> Caret? { layout.lineEdge(of: text.head, end: end) }
    func forgetColumn() { goalX = nil }

    // MARK: 修改

    /// 改文字并移动光标，一次调用对应一次撤销。isTyping 的连续修改并成一次，merging 相同的也是
    func edit(isTyping: Bool = false, merging key: String? = nil, _ change: (inout Document, CaretSelection) -> CaretSelection) {
        let key = isTyping ? "typing" : key, before = State(document: document, text: text), joins = key != nil && key == joining
        var copy = document
        let after = change(&copy, text)
        copy.calculateTables()
        document = copy
        place(after)
        joining = key
        guard document != before.document else { return }
        if !joins { undos.append(before) }
        redos = []
        relayout()
    }

    /// 接着上一次修改再调整，不另算一次撤销，例如离开画布时收紧画布
    func amend(_ change: (inout Document) -> Void) {
        var copy = document
        change(&copy)
        guard copy != document else { return }
        document = copy
        place(text)
        relayout()
    }
    /// 收下一张图片，跟着接下来的修改一起生效
    func keep(_ name: String, _ data: Data) { document.pictures[name] = data }

    func undo() -> Bool { travel(&undos, &redos) }
    func redo() -> Bool { travel(&redos, &undos) }
    private func travel(_ from: inout [State], _ to: inout [State]) -> Bool {
        guard let state = from.popLast() else { return false }
        to.append(State(document: document, text: text))
        (document, text, joining) = (state.document, state.text, nil)
        place(text)
        relayout()
        checkDrawing()
        return true
    }

    private func relayout() {
        var shown = document
        if let composition { shown.insert([.run(composition.text, mode, document.typingFormat(at: text.head, mode: mode))], at: text.head) }
        layout = engine.layout(shown, editing: true)
        output = nil
        shownForms = [:]
        revision += 1
        refreshSearch()
    }

    /// 打字。选中内容会被替换
    func type(_ string: String) {
        defer { findWords() }
        compose("", caret: 0)
        if isDrawing { finishDrawing() }
        goalX = nil
        let lines = string.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard !string.isEmpty else { return }
        if mode == .math, string.count == 1 { settleWord(before: string.first!) }
        if mode == .math, typeMath(string) || shape(string) { return }
        defer { if mode == .math, string.count == 1 { joinSymbols() } }
        edit(isTyping: lines.count == 1 && text.isEmpty) { document, selection in
            var caret = document.clear(selection)
            for (i, line) in lines.enumerated() {
                if i > 0 { caret = document.insertNewline(at: caret) ?? caret }
                // 别处粘贴来的制表符换成真正的制表位
                for (k, part) in line.split(separator: "\t", omittingEmptySubsequences: false).enumerated() {
                    if k > 0 { caret = document.insert([.tab], at: caret) }
                    if !part.isEmpty { caret = document.insert([.run(String(part), mode, document.typingFormat(at: caret, mode: mode))], at: caret) }
                }
            }
            return CaretSelection(caret)
        }
    }

    // MARK: 用键盘写上下标

    /// 打 ^、_ 开出来、还没写完的上标或下标。isBraced 表示用了花括号，写到右花括号才算完
    struct OpenScript { var paragraph: Int, path: [CaretStep], isBraced: Bool }
    var openScript: OpenScript?

    /// 选中的文字里写着 x^2、a_1 时，变成数学的同时排成上下标，和粘贴进数学里一样（自定规则）。别的情况返回 false，只换字体
    func convertScripts() -> Bool {
        let picked = text.range
        guard picked.start.paragraph == picked.end.paragraph, picked.start.path == picked.end.path else { return false }
        let content = document.list(at: picked.start).slice(picked.start.offset..<picked.end.offset)
        guard content.allSatisfy({ $0.run?.format == TextFormat() }) else { return false }
        let source = content.compactMap(\.run?.text).joined(), all = Array(source)
        guard !source.contains("\\"), all.indices.dropFirst().dropLast().contains(where: { "^_".contains(all[$0]) && (all[$0 + 1].isLetter || all[$0 + 1].isNumber || "{(".contains(all[$0 + 1])) }) else { return false }
        let made = engine.markup.parse(source, mode: .math)
        edit { document, selection in
            let start = document.clear(selection), end = document.insert(made, at: start)
            return CaretSelection(anchor: start, head: end)
        }
        return true
    }

    /// 数学里打字时先看是不是上下标的写法，返回 true 表示已经处理。
    /// 自定规则，照 LaTeX：^、_ 后面管一个字母或一个数，写完自动出来，x^2+1 就是 x²+1；写一串用花括号，或者用圆括号括起来
    private func typeMath(_ string: String) -> Bool {
        let caret = text.head
        if openScript.map({ $0.paragraph != caret.paragraph || $0.path != caret.path }) == true { openScript = nil }
        guard string.count == 1, let c = string.first else {
            // 粘贴进来的整串
            guard string.contains(where: { "^_\\".contains($0) }), !string.contains(where: \.isNewline) else { return false }
            let content = engine.markup.parse(string, mode: .math)
            edit { document, selection in CaretSelection(document.insert(content, at: document.clear(selection))) }
            return true
        }
        if let open = openScript, text.isEmpty {
            let list = document.list(at: caret), written = list.isPlaceholder ? "" : list.map(\.plainText).joined()
            if c == "{", written.isEmpty { openScript?.isBraced = true; return true }
            if open.isBraced ? c == "}" : caret.offset == list.length && Self.isWhole(written, before: c) {
                openScript = nil
                place(CaretSelection(caret.leaving(after: true)))
                if c == "}" { return true }
            }
        }
        guard c == "^" || c == "_" else { return false }
        edit(isTyping: text.isEmpty) { document, selection in
            let caret = document.clear(selection)
            // 已经有下标再打上标，或者反过来，写在同一个字上
            if caret.offset > 0, case .script(let sup, let sub)? = document.list(at: caret).unit(at: caret.offset - 1), (c == "^" ? sup : sub) == nil {
                let both = Inline.script(sup: sup ?? [.slot], sub: sub ?? [.slot]), at = caret.offset - 1
                document.paragraphs[caret.paragraph].content.updateList(at: caret.path) { $0 = $0.replacing(at..<(at + 1), with: [both]) }
                return CaretSelection(Caret(paragraph: caret.paragraph, path: caret.path + [CaretStep(offset: at, slot: c == "^" ? 0 : 1)], offset: 0))
            }
            return CaretSelection(document.insertTemplate([c == "^" ? .script(sup: [.slot], sub: nil) : .script(sup: nil, sub: [.slot])], at: caret))
        }
        openScript = OpenScript(paragraph: text.head.paragraph, path: text.head.path, isBraced: false)
        return true
    }
    /// 不带花括号的上下标写到这里，接着打 next 时是不是已经写完
    private static func isWhole(_ written: String, before next: Character) -> Bool {
        let body = written.drop { "+-−±∓".contains($0) }
        guard let first = body.first else { return false }
        if first == "(" { return body.count { $0 == "(" } == body.count { $0 == ")" } }
        return !(first.isNumber && body.last != "." && (next.isNumber || next == ".") || body.last == "." && next.isNumber || next == "′" || next == "'")
    }

    /// 插入一段标记，如 $\frac{\slot}{\slot}$。选中的内容放进第一个空位，光标停在下一个空位
    func insert(markup source: String) {
        // \vecbox 一类是给几个字用的，不加到前一个字上
        insert(content: engine.markup.parse(source), wraps: !source.contains("box{"))
    }
    /// wraps：箭头、横线这类修饰，前面刚好是数学里的一个字时加在它上面，可以叠几层（EE-03-16）。
    /// isKey：选中的是打的键码，换掉就行，不放进空位
    func insert(content template: [Inline], wraps: Bool = false, isKey: Bool = false) {
        finishComposition()
        guard !isDrawing else { return say("正在画图。要写公式，用“公式框”在图里放一个，或者先点一下正文") }
        goalX = nil
        let hasSlot = template.firstSlot(in: 0..<template.length) != nil
        if wraps, isKey || text.isEmpty, template.count == 1, case .accent(let mark, [.slot]) = template[0], accent(mark) { return }
        edit { document, selection in
            let range = selection.range
            let selected = !isKey && hasSlot && range.start.paragraph == range.end.paragraph ? document.content(in: range) : []
            return CaretSelection(document.insertTemplate(template, at: document.clear(selection), wrapping: selected))
        }
        if hasSlot { mode = .math }
    }

    private func accent(_ mark: Inline.Accent) -> Bool {
        let start = text.range.start
        guard start.offset > 0, let unit = document.list(at: start).unit(at: start.offset - 1) else { return false }
        switch unit {
        case .accent: break
        default: guard let run = unit.run, run.mode == .math, run.text.first!.isLetter || run.text.first!.isNumber else { return false }
        }
        edit { document, selection in
            let caret = document.clear(selection), at = caret.offset - 1
            document.paragraphs[caret.paragraph].content.updateList(at: caret.path) { $0 = $0.replacing(at..<(at + 1), with: [.accent(mark, [unit])]) }
            return CaretSelection(caret)
        }
        return true
    }

    func compose(_ string: String, caret: Int) {
        let new = string.isEmpty ? nil : Composition(text: string, caret: caret)
        guard composition != new else { return }
        goalX = nil
        if new != nil, !text.isEmpty { edit { document, selection in CaretSelection(document.clear(selection)) } }
        composition = new
        relayout()
    }
    /// 把正在组的字原样写进文档，例如组字时点了别处
    func finishComposition() { if let composition { type(composition.text) } }

    func replaceSelection(with content: [Inline]) {
        edit { document, selection in CaretSelection(document.insert(content, at: document.clear(selection))) }
    }

    /// 输入法看到的上下文：光标所在的那一层，公式结构各占一个替代符
    var surrounding: (text: String, caret: Int, anchor: Int) {
        let all = document.list(at: text.head).unitText
        func place(_ offset: Int) -> Int { all.prefix(offset).utf16.count }
        let isInside = text.anchor.paragraph == text.head.paragraph && text.anchor.path == text.head.path
        return (all, place(text.head.offset), place(isInside ? text.anchor.offset : text.head.offset))
    }
    var plainSelection: String { text.isEmpty ? "" : document.fragment(text.range).paragraphs.map(\.plainText).joined(separator: "\n") }
}
