import CoreBase
import EduCore
import EduLayout

/// 界面交来的规则和默认值，程序启动时设好
final class Settings {
    nonisolated(unsafe) static let shared = Settings()
    var engine = LayoutEngine()
    var map = WsdMap(), word = WordMap()
    var styles = ParagraphStyleTable(), page: PageSetup?
    /// 编辑提示用的颜色，纸面上总用浅色那一套
    private var colors: [String: Color] = [:]
    func color(_ name: String) -> Color { colors[name] ?? .gray }

    private struct Fonts: Decodable { struct Math: Decodable { var name: String, variable: String, upright: String, symbol: String }; var mathFamilies: [Math] }
    private struct Page: Decodable { var setup: PageSetup }
    /// 主题里除了颜色还有说明文字，只取成对的
    private struct Pair: Decodable {
        var light: String?
        init(from decoder: Decoder) throws { light = try? decoder.singleValueContainer().decode([String].self).first }
    }

    func load(_ name: String, _ json: Data) -> Bool {
        func read<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: json) }
        do {
            switch name {
            case "wsd": map = try read(WsdMap.self); engine.pictureFonts = map
            case "symbols": engine.markup = Markup(symbols: try read([String: String].self))
            case "figures": engine.figures = try read([String: Figure].self)
            case "word": word = try read(WordMap.self)
            case "page": page = try read(Page.self).setup
            case "styles": styles = try read(ParagraphStyleTable.self); ParagraphStyleTable.factory = styles.definitions
            case "theme": colors = try read([String: Pair].self).compactMapValues { $0.light.map { Color(hex: $0) } }
            case "fonts":
                for f in try read(Fonts.self).mathFamilies {
                    var fonts = MathFonts()
                    (fonts.variable, fonts.upright, fonts.symbol) = (f.variable, f.upright, f.symbol)
                    engine.mathFamilies[f.name] = fonts
                }
            default: return false
            }
            return true
        } catch { return false }
    }
}

/// 一份打开的文档，连同选区、撤销记录和排版。界面的每个动作都落到这里
public final class Editor {
    struct State { var document: Document, text: CaretSelection }
    /// 输入法正在组的字。只参与排版，确认后才写进文档
    struct Composition: Equatable { var text: String, caret: Int }

    private(set) var document: Document
    private(set) var text = CaretSelection(Caret(paragraph: 0))
    var mode = TextMode.normal { didSet { autoMath = false } }
    /// 光标移进公式而自动切到数学时为 true，移出来后恢复常规
    private var autoMath = false
    private(set) var undos: [State] = [], redos: [State] = []
    private(set) var layout: DocumentLayout
    private(set) var revision: Int64 = 1
    private(set) var composition: Composition?
    private var saved: Document?
    /// 连续打字并成一次撤销；移动光标或做别的操作后断开
    private var typing = false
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
        var document = Document(name: "", paragraphs: [Paragraph(kind: .body, content: [], style: settings.styles.resolve(StyleFeature(kind: .body)))], styles: settings.styles)
        if let page = settings.page { document.page = page }
        self.init(document)
    }

    static func open(_ data: Data) throws -> Editor {
        let settings = Settings.shared
        if Document.isDocx(data) { return Editor(try Document.docx(data, name: "", styles: settings.styles, map: settings.word, symbols: settings.map).document) }
        return Editor(try Document.isWsd(data) ? Document.wsd(data, name: "", map: settings.map) : DocumentFile.read(data, markup: settings.engine.markup, map: settings.map))
    }

    enum Format: Int32 { case wsd, word, native }
    func data(_ format: Format) throws -> Data {
        switch format {
        case .word: return engine.docx(document, map: settings.word).data
        case .native: return try DocumentFile(document, markup: engine.markup, figures: engine.figures).data()
        case .wsd:
            var document = document
            // 内置配图还没有随文档保存，图中的标注换成文字
            document.figures = engine.figures.merging(document.figures) { $1 }.mapValues { $0.labels.isEmpty ? $0 : $0.settlingLabels(engine.markup) }
            let whole = document.page.keepsQuestions ? engine.layout(document, edition: .all).shortQuestions(document) : []
            return try document.wsdData(map: settings.map, whole: whole, numberWidth: { [engine] in Double(engine.numberWidth(of: $0, $1)) })
        }
    }

    var isModified: Bool { document != saved }
    func markSaved() { saved = document }

    // MARK: 显示

    /// 打印和导出用的排版，按文档的版本隐藏答案等
    var outputLayout: DocumentLayout {
        if let output { return output }
        let new = engine.layout(document, edition: document.edition)
        output = new
        return new
    }

    /// 编辑时画一页；提示可以分别开关
    func draw(page: Int, aid: Bool, marks: Bool, guides: Bool) -> [DrawCommand] {
        var options = RenderOptions()
        options.mathAid = aid ? settings.color("mathAid") : nil
        options.marks = marks ? settings.color("mark") : nil
        options.guides = guides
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

    func select(_ new: CaretSelection) { typing = false; place(new) }

    private func place(_ new: CaretSelection) {
        var head = document.clamped(new.head)
        head.upstream = new.head.upstream
        text = CaretSelection(anchor: document.clamped(new.anchor), head: head)
        // 移进公式自动用数学，移出来恢复原来的模式
        if !head.path.isEmpty, mode != .math, !autoMath { mode = .math; autoMath = true } else if head.path.isEmpty, autoMath { mode = .normal }
    }

    enum Click: Int32 { case place, extend, word, paragraph }
    func click(page: Int, at point: CGPoint, _ kind: Click) {
        finishComposition()
        goalX = nil
        guard layout.pages.indices.contains(page), let caret = layout.caret(at: point, page: page) else { return }
        switch kind {
        case .place: select(CaretSelection(caret))
        case .extend: select(CaretSelection(anchor: text.anchor, head: caret))
        case .word:
            // 双击处往前退到词头，再到词尾
            let end = document.movedByWord(caret, forward: true), start = document.movedByWord(end, forward: false)
            select(CaretSelection(anchor: start.isBefore(caret) || start.isSamePlace(caret) ? start : caret, head: end))
        case .paragraph: select(CaretSelection(anchor: document.start(of: caret.paragraph), head: document.end(of: caret.paragraph)))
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
        return move(caret, extend: extend)
    }
    func lineEdge(end: Bool) -> Caret? { layout.lineEdge(of: text.head, end: end) }
    func forgetColumn() { goalX = nil }

    // MARK: 修改

    /// 改文字并移动光标，一次调用对应一次撤销。isTyping 的连续修改并成一次
    func edit(isTyping: Bool = false, _ change: (inout Document, CaretSelection) -> CaretSelection) {
        let before = State(document: document, text: text), joins = isTyping && typing
        var copy = document
        let after = change(&copy, text)
        copy.calculateTables()
        document = copy
        place(after)
        typing = isTyping
        guard document != before.document else { return }
        if !joins { undos.append(before) }
        redos = []
        relayout()
    }

    func undo() -> Bool { travel(&undos, &redos) }
    func redo() -> Bool { travel(&redos, &undos) }
    private func travel(_ from: inout [State], _ to: inout [State]) -> Bool {
        guard let state = from.popLast() else { return false }
        to.append(State(document: document, text: text))
        (document, text, typing) = (state.document, state.text, false)
        place(text)
        relayout()
        return true
    }

    private func relayout() {
        var shown = document
        if let composition { shown.insert([.run(composition.text, mode, document.typingFormat(at: text.head, mode: mode))], at: text.head) }
        layout = engine.layout(shown, editing: true)
        output = nil
        revision += 1
    }

    /// 打字。选中内容会被替换
    func type(_ string: String) {
        compose("", caret: 0)
        goalX = nil
        let lines = string.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard !string.isEmpty else { return }
        if mode == .math, typeMath(string) { return }
        edit(isTyping: lines.count == 1 && text.isEmpty) { document, selection in
            var caret = document.clear(selection)
            for (i, line) in lines.enumerated() {
                if i > 0 { caret = document.insertNewline(at: caret) ?? caret }
                if !line.isEmpty { caret = document.insert([.run(line, mode, document.typingFormat(at: caret, mode: mode))], at: caret) }
            }
            return CaretSelection(caret)
        }
    }

    // MARK: 用键盘写上下标

    /// 打 ^、_ 开出来、还没写完的上标或下标。isBraced 表示用了花括号，写到右花括号才算完
    private struct OpenScript { var paragraph: Int, path: [CaretStep], isBraced: Bool }
    private var openScript: OpenScript?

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
        finishComposition()
        goalX = nil
        let template = engine.markup.parse(source), hasSlot = template.firstSlot(in: 0..<template.length) != nil
        edit { document, selection in
            let range = selection.range
            let selected = hasSlot && range.start.paragraph == range.end.paragraph ? document.content(in: range) : []
            return CaretSelection(document.insertTemplate(template, at: document.clear(selection), wrapping: selected))
        }
        if hasSlot { mode = .math }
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
