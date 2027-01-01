import CoreBase
import EduCore
import EduLayout

/// 一页设置：有哪些行、现在的值、改了以后做什么。面板和窗口都用它描述，界面只管照着画，不知道每一行是什么意思。
/// 每次要显示或者要改时重新生成一遍，所以不会和文档对不上
final class Form {
    struct Button: Encodable { var id: String, title: String, isEnabled: Bool, isOn: Bool?, help: String?, isMain: Bool? }
    /// 菜单里的一项，或者表格里的一格
    struct Cell: Encodable { var title: String, row: Int, column: Int, rows: Int, columns: Int, isPicked: Bool }
    struct Guide: Encodable { var x: Double, title: String, color: String }
    struct Picture: Encodable { var index: Int, width: Double, height: Double }

    /// 一行。kind 决定用哪几项，见下面各个函数
    struct Row: Encodable {
        var id: String, kind: String, title: String?
        var value: String?, unit: String?, step: Double?, lower: Double?, upper: Double?
        var options: [String]?, buttons: [Button]?, help: String?, detail: String?, warning: String?, dot: String?
        var isEnabled: Bool?, isOn: Bool?, isPicked: Bool?
        var picture: Picture?, cells: [Cell]?, guides: [Guide]?
    }
    struct Group: Encodable { var title: String, rows: [Row], columns: Int?, isSide: Bool? }
    private struct Content: Encodable {
        var title: String?, note: String?, width: Double?, height: Double?
        var groups: [Group], footer: [Button]
        var pages: Pages?
    }
    /// 窗口里要预览、打印的几面纸
    struct Pages: Encodable { var count: Int, width: Double, height: Double, captions: [String] }

    /// 窗口的标题、标题旁的说明、宽和高；面板不用写
    var title: String?, note: String?, width: Double?, height: Double?
    var pages: Pages?, drawPage: ((Int, Canvas) -> Void)?
    private var groups: [Group] = [], footer: [Button] = []
    private var actions: [String: (String) -> Void] = [:]
    private var pictures: [(Canvas) -> Void] = []
    private var used: [String: Int] = [:]

    var data: Data? { json(Content(title: title, note: note, width: width, height: height, groups: groups, footer: footer, pages: pages)) }
    func perform(_ id: String, _ value: String) -> Bool {
        guard let action = actions[id] else { return false }
        action(value)
        return true
    }
    func picture(_ index: Int) -> (size: CGSize, draw: (Canvas) -> Void)? {
        guard pictures.indices.contains(index), let p = groups.lazy.flatMap(\.rows).compactMap(\.picture).first(where: { $0.index == index }) else { return nil }
        return (CGSize(width: p.width, height: p.height), pictures[index])
    }

    // MARK: 写一页表单

    /// columns 为一排放几个；isSide 为放在窗口左边的那一栏
    func group(_ title: String, columns: Int? = nil, isSide: Bool = false, _ body: () -> Void) {
        groups.append(Group(title: title, rows: [], columns: columns, isSide: isSide ? true : nil))
        body()
        if groups[groups.count - 1].rows.isEmpty { groups.removeLast() }
    }

    /// 编号由分组和名字组成，重名的加序号
    private func name(_ title: String, in group: String? = nil, _ action: ((String) -> Void)?) -> String {
        let base = (group ?? groups.last?.title ?? "") + "/" + title, n = used[base, default: 0]
        used[base] = n + 1
        let id = n == 0 ? base : "\(base)#\(n + 1)"
        actions[id] = action
        return id
    }
    private func add(_ kind: String, _ title: String, action: ((String) -> Void)? = nil, _ fill: (inout Row) -> Void = { _ in }) {
        var row = Row(id: name(title.isEmpty ? kind : title, action), kind: kind, title: title.isEmpty ? nil : title)
        fill(&row)
        groups[groups.count - 1].rows.append(row)
    }

    #if os(macOS)
    static let commandKey = "⌘"
    #else
    static let commandKey = "Ctrl"
    #endif

    static func text(_ v: Double) -> String {
        var s = Substring(fixedText((v * 100).rounded() / 100, 2))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : String(s)
    }

    func number(_ title: String, _ value: Double, unit: String = "", step: Double, _ range: ClosedRange<Double>, help: String? = nil, _ set: @escaping (Double) -> Void) {
        add("number", title, action: { text in
            // 限制在范围内，并去掉连续加减带来的小数误差
            guard let v = Double(text), v.isFinite else { return }
            let new = (min(max(v, range.lowerBound), range.upperBound) * 100).rounded() / 100
            if new != value { set(new) }
        }) { ($0.value, $0.unit, $0.step, $0.lower, $0.upper, $0.help) = (Self.text(value), unit, step, range.lowerBound, range.upperBound, help) }
    }
    func text(_ title: String, _ value: String, prompt: String = "", _ set: @escaping (String) -> Void) {
        add("text", title, action: { if $0 != value { set($0) } }) { ($0.value, $0.detail) = (value, prompt) }
    }
    /// 等宽字体的多行框，各行的列能对齐
    func lines(_ value: String, prompt: String = "", _ set: @escaping (String) -> Void) {
        add("lines", "内容", action: { if $0 != value { set($0) } }) { ($0.value, $0.detail) = (value, prompt) }
    }
    func toggle(_ title: String, _ isOn: Bool, isEnabled: Bool = true, help: String? = nil, _ set: @escaping (Bool) -> Void) {
        add("toggle", title, action: { set($0 == "1") }) { ($0.isOn, $0.isEnabled, $0.help) = (isOn, isEnabled ? nil : false, help) }
    }
    /// 几个里选一个。isInline 时并排列出来，否则是下拉菜单。现在的值不在里面时传 nil，用 detail 写明是什么
    func choice<T: Equatable>(_ title: String, _ options: [(T, String)], _ value: T?, isInline: Bool = false, isEnabled: Bool = true, detail: String? = nil, help: String? = nil, _ set: @escaping (T) -> Void) {
        add(isInline ? "segments" : "choice", title, action: { text in
            if let i = Int(text), options.indices.contains(i), options[i].0 != value { set(options[i].0) }
        }) { row in
            row.options = options.map(\.1)
            row.value = value.flatMap { v in options.firstIndex { $0.0 == v } }.map(String.init)
            (row.isEnabled, row.detail, row.help) = (isEnabled ? nil : false, detail, help)
        }
    }
    /// 颜色。canClear 时可以去掉，去掉时 set 得到 nil；clearTitle 是去掉的按钮叫什么
    func color(_ title: String, _ value: String?, clearTitle: String? = nil, _ set: @escaping (String?) -> Void) {
        add("color", title, action: { let new = $0.isEmpty ? nil : $0; if new != value { set(new) } }) { ($0.value, $0.detail) = (value, clearTitle) }
    }
    func caption(_ text: String) { add("caption", "") { $0.detail = text } }
    func label(_ text: String) { add("label", "") { $0.detail = text } }
    func notice(_ text: String, _ action: (() -> Void)? = nil) { add("notice", "", action: action.map { run in { _ in run() } }) { $0.detail = text } }

    struct Press {
        var title: String, isEnabled = true, isOn: Bool?, help: String?, isMain = false, run: () -> Void
        init(_ title: String, isEnabled: Bool = true, isOn: Bool? = nil, help: String? = nil, isMain: Bool = false, _ run: @escaping () -> Void) {
            (self.title, self.isEnabled, self.isOn, self.help, self.isMain, self.run) = (title, isEnabled, isOn, help, isMain, run)
        }
    }
    private func button(_ p: Press, _ prefix: String = "", in group: String? = nil) -> Button {
        Button(id: name(prefix + p.title, in: group) { _ in p.run() }, title: p.title, isEnabled: p.isEnabled, isOn: p.isOn, help: p.help, isMain: p.isMain ? true : nil)
    }
    func buttons(_ list: [Press]) { let made = list.map { button($0) }; add("buttons", "") { $0.buttons = made } }
    /// 由界面去做的事，如选文件、打印。id 用界面的命令名，做完后用 perform 交回结果
    func system(_ title: String, command: String, isEnabled: Bool = true, isMain: Bool = false, _ done: @escaping (String) -> Void = { _ in }) -> Button {
        actions[command] = done
        return Button(id: command, title: title, isEnabled: isEnabled, isOn: nil, help: nil, isMain: isMain ? true : nil)
    }
    func systemButtons(_ list: [Button]) { add("buttons", "") { $0.buttons = list } }
    func footer(_ list: [Press]) { footer += list.map { button($0, in: "底部") } }
    func footer(_ system: Button) { footer.append(system) }

    private func picture(_ size: CGSize, _ draw: @escaping (Canvas) -> Void) -> Picture {
        pictures.append(draw)
        return Picture(index: pictures.count - 1, width: size.width, height: size.height)
    }
    /// 一张卡片：勾选框、标题、样子、说明、几个小按钮，都可以没有
    func card(_ title: String, detail: String? = nil, warning: String? = nil, dot: String? = nil, isPicked: Bool = false, isChecked: Bool? = nil, sample: (size: CGSize, draw: (Canvas) -> Void)? = nil,
              buttons list: [Press] = [], check: ((Bool) -> Void)? = nil, _ pick: (() -> Void)? = nil) {
        let made = list.map { button($0, title) }
        add("card", title, action: { $0 == "0" || $0 == "1" ? check?($0 == "1") : pick?() }) { row in
            (row.detail, row.warning, row.dot, row.isPicked, row.isOn) = (detail, warning, dot, isPicked ? true : nil, isChecked)
            row.isEnabled = pick == nil ? false : nil
            if !made.isEmpty { row.buttons = made }
            row.picture = sample.map { picture($0.size, $0.draw) }
        }
    }
    /// 左边一个下拉菜单，右边一段内容
    func line<T: Equatable>(_ options: [(T, String)], _ value: T, color: String?, sample: (size: CGSize, draw: (Canvas) -> Void), _ set: @escaping (T) -> Void) {
        choice("", options, value, set)
        let g = groups.count - 1, i = groups[g].rows.count - 1
        (groups[g].rows[i].kind, groups[g].rows[i].dot, groups[g].rows[i].picture) = ("line", color, picture(sample.size, sample.draw))
    }
    /// 点格子选。hasHead 时第一行、第一列是行号列号，不能点
    func cells(_ cells: [Cell], hasHead: Bool = true, _ pick: @escaping (Int) -> Void) { add("cells", "", action: { if let i = Int($0) { pick(i) } }) { ($0.cells, $0.isOn) = (cells, hasHead) } }
    /// 大图，上面有几条可以左右拖的线。拖动时得到第几条、拖到哪里
    func board(_ size: CGSize, guides: [Guide], _ draw: @escaping (Canvas) -> Void, _ drag: @escaping (Int, Double) -> Void) {
        add("board", "", action: { text in
            let part = text.split(separator: " ")
            if part.count == 2, let i = Int(part[0]), let x = Double(part[1]) { drag(i, x) }
        }) { ($0.picture, $0.guides) = (picture(size, draw), guides) }
    }
    func sample(_ sample: (size: CGSize, draw: (Canvas) -> Void)) { add("sample", "") { $0.picture = picture(sample.size, sample.draw) } }
}

/// 打开着的窗口。内容改在副本上，点确定才写进文档
class Sheet {
    func build(_ form: Form, _ editor: Editor) {}
}

extension Editor {
    /// 按名字找表单：paragraph、document、template 是右侧栏的几页，sheet 是打开着的窗口
    func form(_ name: String) -> Form? {
        let form = Form()
        switch name {
        case "paragraph": paragraphForm(form)
        case "document": documentForm(form)
        case "template": templateForm(form)
        case "words": wordForm(form)
        case "sheet":
            guard let sheet else { return nil }
            sheet.build(form, self)
        default: return nil
        }
        return form
    }

    /// 界面先取整页，再一张张取里面的小图，这时不用重新生成
    func shownForm(_ name: String) -> Form? {
        guard let form = form(name) else { shownForms[name] = nil; return nil }
        shownForms[name] = form
        return form
    }
    func picture(_ index: Int, in name: String) -> (size: CGSize, draw: (Canvas) -> Void)? { (shownForms[name] ?? form(name))?.picture(index) }
    /// 窗口里预览、打印的一面
    func drawSheet(page: Int) -> [DrawCommand] {
        let canvas = Canvas()
        (shownForms["sheet"] ?? form("sheet"))?.drawPage?(page, canvas)
        return canvas.finish()
    }

    /// 排几段文字给表单里的小图用。width 是磅
    func sample(_ paragraphs: [Paragraph], width: Double, sides: Double = 3, top: Double = 1.5, extra: Double = 4, look: MathLook? = nil) -> (size: CGSize, draw: (Canvas) -> Void) {
        var document = document
        document.source = nil
        document.sections = [:]
        document.paragraphs = paragraphs.map { var p = $0; (p.startsPage, p.startsColumn, p.section) = (false, false, nil); return p }
        document.page = PageSetup()
        if let look { document.mathLook = look }
        (document.page.width, document.page.height) = (width / pointsPerMM, 20000)
        (document.page.left, document.page.right, document.page.top, document.page.bottom) = (sides, sides, top, 1)
        (document.page.gutter, document.page.seal, document.page.backdrop, document.page.header, document.page.footer) = (0, nil, nil, "", "")
        let layout = Settings.shared.engine.layout(document)
        let bottom = layout.pages[0].lines.map(\.frame.maxY).max() ?? 20
        return (CGSize(width: width, height: bottom + extra), { Renderer(options: .output).draw(page: 0, of: layout, in: $0) })
    }
}
