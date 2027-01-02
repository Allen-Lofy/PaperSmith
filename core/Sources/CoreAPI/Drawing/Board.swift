import CoreBase
import EduCore
import EduLayout

// 绘图：正在编辑的画布、画笔、工具，以及改图的动作。做法从旧版 EditorModel+Drawing 搬来。
// 图里的坐标以画布左上角为 0，单位磅，y 向下

/// 绘图和栅格的默认值，来自 drawing.json
struct DrawingConfig: Decodable {
    struct Dash: Decodable { var title: String, dash: [Double]? }
    var canvas = [120.0, 60.0], color = "#1A1A1A", width = 0.2, colors: [String] = [], dashes: [Dash] = []
    var label = "A", labelSize = 9.5, point = 0.4, snap = 7.0
    /// 坐标轴 1 个单位、GeoSketch 图形 1 个单位各多长，毫米
    var axesUnit = 5.0, sketchUnit = 10.0
    /// 新画布的栅格，和 .wsd 里的值相同
    var grid = 1
}

/// 绘图工具。操作方式照 EE 自带的说明；EE 的 Ctrl 在 Mac 上是 ⌘
enum DrawTool: String, CaseIterable {
    case line, polyline, rect, circle, diameter, ellipse, arc, polygon, curve, axes, point, label, formula, snap, part

    var hint: String {
        switch self {
        case .line: "按住拖出线段，或分别点两端。按住 Ctrl（Mac 是 ⌘）以起点为中心向两边画"
        case .polyline: "依次点各个顶点，回到起点自动封闭，右击结束"
        case .rect: "拖出矩形，按住 Ctrl（Mac 是 ⌘）画正方形"
        case .circle: "从圆心拖到圆上"
        case .diameter: "沿直径从一端拖到另一端"
        case .ellipse: "拖出外框，按住 Ctrl（Mac 是 ⌘）画圆"
        case .arc: "点圆心，点圆弧的起点，再点终点"
        case .polygon: "从中心拖到一个顶点"
        case .curve: "点各个节点，按住拖动可以调弯曲方向，右击结束"
        case .axes: "从左下角拖到右上角"
        case .point: "点要画点的地方，右击结束"
        case .label: "在标注的点上按下，拖到放字的地方松手；接着打字可以改字。右击结束"
        case .formula: "在标注的点上按下，拖到放字的地方松手，然后输入内容"
        case .part: ""
        case .snap: "点选中图形上的一点，再点要对齐到的点。按住 Ctrl（Mac 是 ⌘）复制一份"
        }
    }
    /// 画完一个以后接着画下一个
    var repeats: Bool { self == .label || self == .point }
}

/// 画笔：没有选中图形时选的线条、填充用于接下来画的图形
struct Brush: Equatable {
    enum Arrows: String, CaseIterable { case none = "无箭头", end = "终点箭头", both = "两端箭头" }
    var color = "#1A1A1A", width = 0.2 * pointsPerMM, dash: [Double]?, fill: String?, pattern: Figure.Shape.Pattern?, arrows = Arrows.none, sides = 3

    func paint(_ s: inout Figure.Shape) {
        guard s.kind != .line, s.kind != .arrow else { return }
        (s.fill, s.pattern, s.gradient, s.opacity) = (fill, fill == nil ? nil : pattern, nil, nil)
        // 斜线的间距用 EE 的一档：2 毫米
        (s.spacing, s.back) = (s.pattern == nil ? nil : 2 * 72 / 25.4, nil)
    }
    func point(_ s: inout Figure.Shape) {
        guard s.kind == .line || s.kind == .arrow else { return }
        s.kind = arrows == .none ? .line : .arrow
        s.startsWithArrow = arrows == .both ? true : nil
    }
}

/// 正在编辑的配图
struct Board {
    var name: String
    /// 同名的图里的第几处
    var index = 0
    /// 改之前用的名字和位置，撤销后认回来
    var origin: (name: String, index: Int)
    /// 选中的是第几个元素，次序同 Figure.elements
    var selection: Set<Int> = []
    /// 显示几何变换的框
    var isTransforming = false
    var isLocked = false
    var hasChanged = false
}

/// 和绘图有关的、不写进文档的东西
struct DrawSession {
    var board: Board?
    var tool: DrawTool?
    /// 手里拿着的部件
    var part: PartLibrary.Item?
    var brush = Brush(), nextLabel = "A"
    var mouse = BoardMouse()
    /// 正在改的图里的文字；at 为空是新放的
    var field: (box: Figure.TextBox, at: Int?)?
    /// 接下来新画布的栅格
    var newGrid = FigureGrid.standard
    var showsGridAlways = false, snapsToGrid = true
    /// 屏幕上 1 磅占几个点，由界面交来
    var zoom = 1.25
    /// 交给 GeoSketch 的那一组
    var sent: SentSketch?
    fileprivate var places: (revision: Int64, all: [FigurePlace]) = (-1, [])

    init() {
        let config = Settings.shared.drawing
        (brush.color, brush.width, nextLabel) = (config.color, config.width * pointsPerMM, config.label)
        newGrid.style = .init(rawValue: config.grid) ?? .lines
    }
}

extension Editor {
    private var config: DrawingConfig { Settings.shared.drawing }
    var isDrawing: Bool { session.board != nil }

    // MARK: 进出

    /// 排好的各处配图
    var places: [FigurePlace] {
        if session.places.revision != revision { session.places = (revision, layout.figurePlaces) }
        return session.places.all
    }
    func figure(named name: String) -> Figure? { document.figures[name] ?? Settings.shared.engine.figures[name] }

    /// 正在编辑的图。内置配图的标注先换成文字，和别的文字一样选、一样改
    var activeFigure: Figure? {
        guard let figure = session.board.flatMap({ figure(named: $0.name) }) else { return nil }
        return figure.labels.isEmpty ? figure : figure.settlingLabels(Settings.shared.engine.markup)
    }
    var activePlace: FigurePlace? {
        guard let board = session.board else { return nil }
        return places.first { $0.name == board.name && $0.index == board.index }
    }

    func beginDrawing(_ place: FigurePlace) {
        if session.board?.name == place.name, session.board?.index == place.index { return }
        finishDrawing()
        session.board = Board(name: place.name, index: place.index, origin: (place.name, place.index))
    }

    /// 离开画布：把画布收到图形四周 1 毫米，空的画布去掉。不另算一次撤销
    func finishDrawing() {
        endField()
        (session.tool, session.mouse) = (nil, BoardMouse())
        guard let board = session.board else { return }
        let settled = settledDocument
        session.board = nil
        if board.hasChanged { amend { $0 = settled } }
    }
    /// 正在画的画布收好以后的文档，存盘、打印、导出都用它
    var settledDocument: Document {
        guard let board = session.board, board.hasChanged, var figure = document.figures[board.name] else { return document }
        // 收画布时图会挪动，格子要跟着图形，下次打开还对得上
        figure.grid = activeGrid
        let fitted = figure.fitted()
        guard fitted != figure else { return document }
        var copy = document
        if let fitted { copy.figures[board.name] = fitted } else { copy.removeFigure(board.name) }
        return copy
    }

    /// 撤销、重做之后，正在编辑的图可能换了名字或不见了
    func checkDrawing() {
        guard let board = session.board else { return }
        session.field = nil
        session.mouse = BoardMouse()
        let used = document.usedFigures
        if !used.contains(board.name) {
            guard used.contains(board.origin.name) else { (session.board, session.tool) = (nil, nil); return }
            (session.board!.name, session.board!.index) = board.origin
        }
        let count = activeFigure?.elements.count ?? 0
        session.board!.selection.formIntersection(0..<count)
    }

    // MARK: 修改

    /// 改正在编辑的图。文件里原来的图、内置的图、用了几次的图先另存一份再改，别处不受影响
    func editFigure(merging key: String? = nil, _ change: (inout [Figure.Element]) -> Void) {
        editFigure(merging: key, updating: []) { elements, _ in change(&elements) }
    }
    /// updating 里的组由调用者自己改好 GeoSketch 数据；其余的组整体平移时跟着走，单独改过的就成了普通图形
    func editFigure(merging key: String? = nil, updating: Set<Int>, _ change: (inout [Figure.Element], inout [Figure.Link]) -> Void) {
        guard var figure = editableFigure else { return }
        var elements = figure.elements, links = figure.links ?? []
        change(&elements, &links)
        links = kept(links, from: figure.elements, to: elements, except: updating)
        follow(&elements, &links)
        figure.elements = elements
        figure.links = links.isEmpty ? nil : links
        figure.labels = []
        replaceFigure(figure, merging: key)
    }
    /// 不能改的图说明原因
    private var editableFigure: Figure? {
        guard let board = session.board, let figure = activeFigure else { return nil }
        if figure.isPartial == true { say("这幅图里有还不能显示的内容，改了会丢，所以先不能改"); return nil }
        if document.isFixedFigure(board.name) { say("整页的图形页还不能改"); return nil }
        return figure
    }

    /// 换上改好的图，more 里再改文档的其他地方
    private func replaceFigure(_ figure: Figure, merging key: String? = nil, _ more: @escaping (inout Document, String) -> Void = { _, _ in }) {
        guard let board = session.board else { return }
        let isOwn = document.ownsFigure(board.name), name = isOwn ? board.name : freeFigureName
        // 先换名字，改完文档后还能认出是同一幅图
        if !isOwn { (session.board!.name, session.board!.index) = (name, 0) }
        session.board!.hasChanged = true
        change(merging: key) { document, _ in
            document.figures[name] = figure
            if !isOwn { document.renameFigure(board.name, at: board.index, to: name) }
            more(&document, name)
        }
    }
    /// 图和图片都还没有用过的名字
    var freeFigureName: String {
        var n = 1
        while document.figures["图\(n)"] != nil || document.pictures["图片-\(n)"] != nil || Settings.shared.engine.figures["图\(n)"] != nil { n += 1 }
        return "图\(n)"
    }

    // MARK: 栅格

    /// 正在编辑的画布的栅格；没有打开画布时是接下来新画布用的
    var grid: FigureGrid { isDrawing ? activeFigure?.grid ?? .standard : session.newGrid }

    /// 这张图的格子从图里的哪一点铺起。EE 默认从版心左上角铺，图在页面上的位置不同，格子也不同
    func placedGrid(_ figure: Figure, at place: FigurePlace) -> FigureGrid {
        guard layout.pages.indices.contains(place.page) else { return figure.grid ?? .standard }
        let area = layout.pages[place.page].content, scale = place.frame.width / max(figure.width, 0.1)
        return (figure.grid ?? .standard).placed(on: [area.minX - place.frame.minX, area.minY - place.frame.minY, area.maxX - place.frame.minX, area.maxY - place.frame.minY].map { $0 / scale })
    }
    /// 正在编辑的图的格子
    var activeGrid: FigureGrid? { activePlace.flatMap { place in activeFigure.map { placedGrid($0, at: place) } } }

    func setGrid(_ change: (inout FigureGrid) -> Void) {
        var new = grid
        change(&new)
        guard isDrawing else {
            session.newGrid = new
            return say("接下来的新画布这样显示。要改已有的图，先点进那张图")
        }
        guard var figure = editableFigure else { return }
        figure.grid = new == .standard ? nil : new
        replaceFigure(figure)
    }

    // MARK: 摆放

    /// 图和文字怎么排。band 是上下型：图挂在原处，两边不排字。其余除了 free 和 EE 的“浮动环绕”“嵌入居中”对应
    enum FigureLayout: String, CaseIterable { case right, left, band, center, inline, free }

    var figureLayout: FigureLayout? {
        guard let figure = activeFigure, let name = session.board?.name else { return nil }
        if figure.offset != nil { return figure.wraps != true ? .free : figure.beside == Figure.Beside.none ? .band : figure.side == .left ? .left : .right }
        return document.paragraphs.contains { $0.style.align == .center && $0.content == [.figure(name)] } ? .center : .inline
    }

    /// 选中的全部挪这么远，算不算挪整幅图：浮动的图总是算；排在文字里的，挪出画布才算，在画布里只是挪图形
    func movesFigure(by dx: Double, _ dy: Double) -> Bool {
        guard let board = session.board, !board.isLocked, let figure = activeFigure, !board.selection.isEmpty, board.selection.count == figure.elements.count else { return false }
        guard figure.offset == nil, let b = Figure.bounds(of: figure.elements) else { return true }
        return b[0] + dx < 0 || b[1] + dy < 0 || b[2] + dx > figure.width || b[3] + dy > figure.height
    }

    /// 按方向键挪
    func nudge(_ dx: Double, _ dy: Double) {
        if movesFigure(by: dx, dy), let place = activePlace {
            moveFigure(to: CGPoint(x: place.frame.minX + dx, y: place.frame.minY + dy), page: place.page, snaps: false)
        } else { transformSelected(.move(dx, dy)) }
    }

    /// 把整幅图放到页面上，origin 是画布左上角的页面坐标。排在文字里的图从此变成浮动的，文字给它让开；
    /// wraps 为 false 时浮在文字上面。图跟着旁边的那一段走
    func moveFigure(to origin: CGPoint, page: Int, wraps: Bool? = nil, beside: Figure.Beside? = nil, snaps: Bool = true, merging key: String? = nil) {
        guard let board = session.board, var figure = editableFigure else { return }
        if let wraps = wraps ?? (figure.offset == nil ? true : nil) { (figure.wraps, figure.isInFront) = wraps ? (true, nil) : (nil, true) }
        if let beside { figure.beside = beside } else if figure.wraps != true || wraps != nil { figure.beside = nil }
        // 画布先收到图形四周 1 毫米，图形在页面上的位置不变
        figure.offset = [0, 0]
        figure.grid = activeGrid
        figure = figure.fitted() ?? figure
        var goal = CGRect(x: origin.x + figure.offset![0], y: origin.y + figure.offset![1], width: figure.width, height: figure.height), page = page
        let paper = layout.pageSize, room = columnRoom

        let owner = document.paragraph(holding: board.name)
        let isInTable = owner.map { document.paragraphs[$0].hasTable && document.paragraphs[$0].figure != board.name && !document.paragraphs[$0].content.contains(.figure(board.name)) } ?? false
        /// 按排好的位置定下从哪一边量
        func hang() -> Caret? {
            let owner = document.paragraph(holding: session.board?.name ?? board.name)
            if isInTable, let owner, let (caret, cell) = layout.cellAnchor(for: goal, page: page, table: owner) {
                let isLeft = goal.midX < cell.midX
                figure.side = isLeft ? .left : .right
                figure.offset = [goal.minX - (isLeft ? cell.minX : cell.maxX), goal.minY - cell.minY]
                return caret
            }
            guard let (caret, line) = layout.figureAnchor(for: goal, page: page, owner: owner) else { return nil }
            let left = line.origin, right = left + room
            // 靠近栏的两边时对齐
            if snaps { if abs(goal.maxX - right) < 6 { goal.origin.x = right - goal.width } else if abs(goal.minX - left) < 6 { goal.origin.x = left } }
            goal.origin.x = max(min(goal.minX, paper.width - goal.width), 0)
            // 版心下边以外放不住，排版时会被推上去
            goal.origin.y = max(min(goal.minY, layout.bodyBottom(page) - goal.height), 0)
            let isLeft = goal.midX < (left + right) / 2
            figure.side = isLeft ? .left : .right
            figure.offset = [goal.minX - (isLeft ? left : right), goal.minY - line.frame.minY]
            return caret
        }
        guard let caret = hang() else { return say("这里没有可以跟着走的文字，放不了") }
        replaceFigure(figure, merging: key) { $0.moveFigure($1, to: caret) }
        // 图挪走以后文字会重排，量一量实际落在哪里，再补上差的
        for _ in 0..<(isInTable ? 12 : 5) {
            guard let name = session.board?.name, let place = activePlace else { return }
            var next: Caret?
            if place.page != page {
                page = min(page, layout.pages.count - 1)
                next = hang()
            } else {
                let d = [goal.minX - place.frame.minX, goal.minY - place.frame.minY]
                if hypot(d[0], d[1]) < 0.3 { return }
                figure.offset = [figure.offset![0] + d[0], figure.offset![1] + d[1]]
            }
            amend { document in
                document.figures[name] = figure
                if let next { document.moveFigure(name, to: document.clamped(next)) }
            }
        }
    }

    func arrangeFigure(_ kind: FigureLayout) {
        guard let place = activePlace, kind != figureLayout, var figure = editableFigure else { return }
        let left = layout.figureAnchor(for: place.frame, page: place.page)?.line.origin ?? layout.content.minX
        var y = place.frame.minY
        switch kind {
        case .free: moveFigure(to: place.frame.origin, page: place.page, wraps: false)
        case .band: moveFigure(to: place.frame.origin, page: place.page, wraps: true, beside: Figure.Beside.none)
        case .left, .right:
            // 单独占一行的，挪到上一段旁边
            if figureLayout == .center, let i = document.paragraphs.firstIndex(where: { $0.content == [.figure(place.name)] }), i > 0, let above = layout.firstLine(of: i - 1), above.page == place.page { y = above.line.frame.minY }
            let width = (figure.fitted() ?? figure).width
            moveFigure(to: CGPoint(x: kind == .left ? left : left + columnRoom - width, y: y), page: place.page, wraps: true)
        case .inline, .center:
            (figure.offset, figure.side, figure.wraps, figure.beside, figure.isInFront) = (nil, nil, nil, nil, nil)
            replaceFigure(figure) { document, name in
                guard let i = document.paragraphs.firstIndex(where: { $0.figure == name || $0.content.contains(.figure(name)) }) else { return }
                if kind == .center { document.centerFigure(name, at: i) } else if document.paragraphs[i].figure == name { document.moveFigure(name, to: document.start(of: i)) }
                else if document.paragraphs[i].content == [.figure(name)] { document.paragraphs[i].style.align = .left }
            }
        }
    }

    // MARK: 选中的图形

    /// 加上新画的东西，并选中它
    func add(_ new: [Figure.Element], links: [Figure.Link] = [], selecting: Bool = true) {
        editFigure(updating: Set(links.map(\.group))) { $0 += new; $1 += links }
        guard let count = activeFigure?.elements.count, selecting else { return }
        pick(Set((count - new.count)..<count))
        session.board?.isTransforming = false
    }

    /// 参数先算好再写进去：写成 session.board?.selection = … 时，右边又读 draw 会冲突
    func pick(_ elements: Set<Int>) { session.board?.selection = elements }

    /// 同组的一起选中
    func expanded(_ picked: Set<Int>) -> Set<Int> {
        guard let elements = activeFigure?.elements else { return picked }
        let groups = Set(picked.compactMap { elements.indices.contains($0) ? elements[$0].group : nil })
        return picked.union(elements.indices.filter { elements[$0].group.map(groups.contains) ?? false })
    }
    var selectedElements: [Figure.Element] {
        guard let board = session.board, let elements = activeFigure?.elements else { return [] }
        return board.selection.sorted().filter(elements.indices.contains).map { elements[$0] }
    }
    func changeSelected(merging key: String? = nil, _ change: (inout Figure.Element) -> Void) {
        let picked = session.board?.selection ?? []
        editFigure(merging: key) { elements in for i in picked where elements.indices.contains(i) { change(&elements[i]) } }
    }

    func transformSelected(_ t: FigureTransform, copying: Bool = false) {
        guard !selectedElements.isEmpty else { return }
        if copying {
            var new = selectedElements
            for i in new.indices { new[i].apply(t) }
            let (elements, links) = regrouped(new, selectedLinks)
            add(elements, links: t.isMove ? links.map { var l = $0; l.origin = t(l.origin); return l } : [])
        } else if let k = t.growth, !selectedLinks.isEmpty {
            // 坐标轴、函数等比放大：单位长度变，字和线的粗细不变
            updateLinks { _, link in (link.unit, link.origin) = (link.unit * k, t(link.origin)) } others: { $0.apply(t) }
        } else if !selectedLinks.isEmpty, selectedLinks.allSatisfy({ $0.part?.canTurn == true }) {
            // 部件转、翻以后重新算，字还是正的
            updateLinks { _, link in
                let (origin, unit) = (link.origin, link.unit), to = t(origin)
                link.part!.apply({ q in let p = t([origin[0] + q[0] * unit, origin[1] + q[1] * unit]); return [(p[0] - to[0]) / unit, (p[1] - to[1]) / unit] }, isFlipped: t.a * t.d < t.b * t.c)
                link.origin = to
            } others: { $0.apply(t) }
        } else {
            changeSelected { $0.apply(t) }
        }
    }

    /// 复制出来的组换新的组号，不和原来的连在一起
    func regrouped(_ elements: [Figure.Element], _ links: [Figure.Link] = []) -> ([Figure.Element], [Figure.Link]) {
        var map: [Int: Int] = [:], next = activeFigure?.freeGroup ?? 1
        let new = elements.map { element in
            var new = element
            if let old = element.group {
                if map[old] == nil { map[old] = next; next += 1 }
                new.group = map[old]
            }
            return new
        }
        return (new, links.compactMap { l in
            guard let group = map[l.group] else { return nil }
            var l = l
            l.group = group
            let ends = l.part?.ends
            l.part?.ends = ends?.map { end in end.flatMap { e in map[e.group].map { .init(group: $0, index: e.index) } } }
            return l
        })
    }

    func removeSelected() {
        let picked = session.board?.selection ?? []
        guard !picked.isEmpty else { return }
        pick([])
        session.mouse.nodes = []
        editFigure { elements in for i in picked.sorted(by: >) where elements.indices.contains(i) { elements.remove(at: i) } }
    }

    func groupSelected() {
        guard let picked = session.board?.selection, picked.count > 1, let group = activeFigure?.freeGroup else { return }
        // 组里的东西挨在一起，放到最上面那个的位置，和 EE 一样
        editFigure { elements in
            let own = picked.sorted().map { i in var e = elements[i]; e.group = group; return e }, top = picked.max()! + 1 - picked.count
            elements = elements.indices.filter { !picked.contains($0) }.map { elements[$0] }
            elements.insert(contentsOf: own, at: top)
        }
        if let elements = activeFigure?.elements { pick(Set(elements.indices.filter { elements[$0].group == group })) }
    }
    func ungroupSelected() { changeSelected { $0.group = nil } }

    /// 爆破成普通线段和曲线；组也拆开
    func explodeSelected() {
        changeSelected { element in
            element.group = nil
            if case .shape(var s) = element { s.loosen(); element = .shape(s) }
        }
    }

    enum Order: String, CaseIterable { case forward, backward, front, back }
    func reorderSelected(_ order: Order) {
        guard let picked = session.board?.selection, !picked.isEmpty, let elements = activeFigure?.elements else { return }
        let own = picked.sorted(), others = elements.indices.filter { !picked.contains($0) }
        let below = others.filter { $0 < own[0] }.count, under = others.filter { $0 < own.last! }.count
        let at = switch order { case .front: others.count; case .back: 0; case .forward: min(under + 1, others.count); case .backward: max(below - 1, 0) }
        let new = Array(others[..<at]) + own + Array(others[at...])
        guard new != Array(elements.indices) else { return }
        pick(Set(at..<(at + own.count)))
        editFigure { $0 = new.map { elements[$0] } }
    }

    enum Alignment: String, CaseIterable { case left, center, right, top, middle, bottom }
    /// 对齐到选中图形的外框，组当作一个整体
    func alignSelected(_ kind: Alignment) {
        guard let picked = session.board?.selection, let elements = activeFigure?.elements, let whole = Figure.bounds(of: selectedElements) else { return }
        editFigure { all in
            var done: Set<Int> = []
            for i in picked.sorted() where !done.contains(i) {
                let unit = elements[i].group.map { g in picked.filter { elements[$0].group == g } } ?? [i]
                done.formUnion(unit)
                guard let b = Figure.bounds(of: unit.map { elements[$0] }) else { continue }
                let shift: (Double, Double) = switch kind {
                case .left: (whole[0] - b[0], 0)
                case .center: ((whole[0] + whole[2] - b[0] - b[2]) / 2, 0)
                case .right: (whole[2] - b[2], 0)
                case .top: (0, whole[1] - b[1])
                case .middle: (0, (whole[1] + whole[3] - b[1] - b[3]) / 2)
                case .bottom: (0, whole[3] - b[3])
                }
                for n in unit { all[n].apply(.move(shift.0, shift.1)) }
            }
        }
    }

    /// 绕选中图形的中心变换
    func turnSelected(copying: Bool = false, _ make: ([Double]) -> FigureTransform) {
        guard let b = Figure.bounds(of: selectedElements) else { return }
        transformSelected(make([(b[0] + b[2]) / 2, (b[1] + b[3]) / 2]), copying: copying)
    }

    // MARK: 线条和填充

    /// 画笔当前的样子；选中了图形时是第一个图形的
    var shownBrush: Brush {
        guard let shape = selectedElements.lazy.compactMap({ if case .shape(let s) = $0 { s } else { nil } }).first else { return session.brush }
        var b = session.brush
        (b.color, b.width, b.fill, b.pattern) = (shape.color ?? b.color, shape.width ?? 0.8, shape.fill, shape.pattern)
        b.dash = shape.dash ?? (shape.dashed == true ? [4, 3] : nil)
        b.arrows = shape.kind != .arrow ? .none : shape.startsWithArrow == true ? .both : .end
        return b
    }

    /// 有选中的图形就改它们，没有就改画笔
    func setBrush(_ change: (inout Brush) -> Void) {
        let old = shownBrush
        var new = old
        change(&new)
        guard session.board?.selection.isEmpty == false else { change(&session.brush); return }
        let restyle = { (element: inout Figure.Element) in
            switch element {
            case .shape(var s):
                if new.color != old.color {
                    // 实心的箭头头部、点跟着线条变色
                    if s.fill != nil, s.fill == s.color { s.fill = new.color }
                    s.color = new.color
                }
                if new.width != old.width { s.width = new.width }
                if new.dash != old.dash { (s.dash, s.dashed) = (new.dash, nil) }
                if new.fill != old.fill || new.pattern != old.pattern { new.paint(&s) }
                if new.arrows != old.arrows { new.point(&s) }
                element = .shape(s)
            case .text(var t):
                guard new.color != old.color else { return }
                for i in t.paragraphs.indices { t.paragraphs[i].style.color = new.color }
                element = .text(t)
            case .picture: break
            }
        }
        if selectedLinks.isEmpty { changeSelected(restyle) } else { updateLinks { sketch, link in
            guard link.part != nil else { return self.restyle(&sketch, new, old) }
            if new.color != old.color { link.part!.color = new.color }
            if new.width != old.width { link.part!.width = new.width }
            if new.dash != old.dash { link.part!.dash = new.dash }
        } others: { restyle(&$0) } }
    }
    /// brush. 后面的一项，值的写法见 edu.h
    func setBrush(_ name: String, _ value: String) -> Bool {
        switch name {
        case "color": setBrush { $0.color = value }
        case "width": guard let mm = Double(value), mm > 0 else { return false }; setBrush { $0.width = mm * pointsPerMM }
        case "dash": guard let i = Int(value), config.dashes.indices.contains(i) else { return false }; setBrush { $0.dash = config.dashes[i].dash }
        case "arrows": guard let i = Int(value), Brush.Arrows.allCases.indices.contains(i) else { return false }; setBrush { $0.arrows = Brush.Arrows.allCases[i] }
        case "fill":
            let part = value.split(separator: " ").map(String.init)
            setBrush { ($0.fill, $0.pattern) = (part.first, part.count > 1 ? Figure.Shape.Pattern(rawValue: part[1]) : nil) }
        default: return false
        }
        return true
    }

    func styled(_ shape: Figure.Shape) -> Figure.Shape {
        var s = shape
        (s.color, s.width, s.dash) = (session.brush.color, session.brush.width, session.brush.dash)
        session.brush.paint(&s)
        if s.kind == .line { session.brush.point(&s) }
        return s
    }

    // MARK: 新画布和工具

    /// 在光标处放一个空画布并开始画
    func insertCanvas() {
        finishDrawing()
        let size = config.canvas.map { $0 * pointsPerMM }, name = freeFigureName, room = columnRoom
        edit { document, selection in
            document.figures[name] = Figure(width: min(size[0], room), height: size[1])
            document.figures[name]?.grid = self.session.newGrid == .standard ? nil : self.session.newGrid
            return CaretSelection(document.insert([.figure(name)], at: document.clear(selection)))
        }
        session.board = Board(name: name, origin: (name, 0), hasChanged: true)
    }

    /// 在页面上拖出来的浮动画布，文字给它让开
    func insertCanvas(_ rect: CGRect, page: Int) {
        var figure = Figure(width: rect.width, height: rect.height)
        figure.grid = session.newGrid == .standard ? nil : session.newGrid
        place(figure, in: rect, page: page, wraps: true)
    }

    /// 把一幅图放到页面上的这个地方，变成浮动的，接着编辑它。more 是同时要改的
    func place(_ figure: Figure, in rect: CGRect, page: Int, wraps: Bool = false, _ more: @escaping (inout Document) -> Void = { _ in }) {
        guard let (caret, _) = layout.figureAnchor(for: rect, page: page) else { return say("这里没有可以跟着走的文字，放不了") }
        finishDrawing()
        // 放上去、挪到位算一次撤销，和上一个画布分开
        select(text)
        let name = freeFigureName, key = "新画布"
        edit(merging: key) { document, _ in
            document.figures[name] = figure
            more(&document)
            return CaretSelection(document.insert([.figure(name)], at: caret))
        }
        session.board = Board(name: name, origin: (name, 0), hasChanged: true)
        moveFigure(to: rect.origin, page: page, wraps: wraps, snaps: false, merging: key)
    }

    func choose(_ new: DrawTool) {
        endField()
        if session.tool == new { (session.tool, session.mouse) = (nil, BoardMouse()); return }
        if new == .snap, session.board?.selection.isEmpty != false { return say("先选中要移动的图形") }
        // EE 要求图形都画在画布里；没有打开画布时先在光标处放一个
        if !isDrawing { insertCanvas() }
        if new != .snap { pick([]) }
        (session.tool, session.mouse) = (new, BoardMouse())
        if !new.hint.isEmpty { say(new.hint) }
    }

    // MARK: 图里的文字

    /// 图里的一段文字写成可以输入的样子，整段都是公式时不带 $
    func source(of text: Figure.TextBox) -> String {
        let latex = text.paragraphs.map { Settings.shared.engine.markup.latex(of: $0.content) }.joined(separator: "\n"), inner = latex.dropFirst().dropLast()
        return latex.count > 2 && latex.hasPrefix("$") && latex.hasSuffix("$") && !inner.contains("$") ? String(inner) : latex
    }

    /// 没有写 $ 时：含汉字按普通文字，否则按公式（EE 的公式框默认就是数学）
    func figureText(_ text: String, like old: Paragraph? = nil) -> Paragraph {
        let hasHan = text.unicodeScalars.contains { $0.value > 0x2e80 }
        var p = old ?? Paragraph(kind: .body, content: [], style: ParagraphStyle())
        if old == nil { (p.style.size, p.style.color) = (config.labelSize, session.brush.color) }
        p.content = Settings.shared.engine.markup.parse(text, mode: text.contains("$") || hasHan ? .normal : .math)
        return p
    }

    /// A → B，Z 之后不再变；数字加一
    static func label(after text: String) -> String {
        guard let last = text.unicodeScalars.last else { return text }
        if let n = Int(text) { return "\(n + 1)" }
        guard ("A"..."Y").contains(last) || ("a"..."y").contains(last), let next = Unicode.Scalar(last.value + 1) else { return text }
        return String(text.dropLast()) + String(Character(next))
    }

    // MARK: 剪贴板

    private struct Clip: Codable { var elements: [Figure.Element], links: [Figure.Link], pictures: [String: Data]? }

    /// 选中的图形，粘贴时原样交回。带着里面的图片，贴到别的文档也不会丢
    var copiedShapes: Data? {
        let own = selectedElements
        guard !own.isEmpty else { return nil }
        let names = Set(own.compactMap { if case .picture(let p) = $0 { p.name } else { nil } })
        return json(Clip(elements: own, links: selectedLinks, pictures: document.pictures.filter { names.contains($0.key) }))
    }
    func paste(shapes text: String) -> Bool {
        guard let clip = try? JSONDecoder().decode(Clip.self, from: Data(text.utf8)), !clip.elements.isEmpty else { return false }
        if !isDrawing { insertCanvas() }
        var (new, links) = regrouped(clip.elements, clip.links)
        for i in new.indices { new[i].apply(.move(10, 10)) }
        for i in links.indices { links[i].origin = links[i].origin.map { $0 + 10 } }
        adopt(clip.pictures ?? [:], for: &new)
        add(new, links: links)
        return true
    }
    /// 收下图片，名字被别的图片占了就换一个
    private func adopt(_ pictures: [String: Data], for elements: inout [Figure.Element]) {
        var names: [String: String] = [:]
        for (name, data) in pictures.sorted(by: { $0.key < $1.key }) where document.pictures[name] != data {
            var new = name, n = 2
            while document.pictures[new] != nil { new = "\(name)-\(n)"; n += 1 }
            names[name] = new
            keep(new, data)
        }
        for i in elements.indices { if case .picture(var p) = elements[i], let new = names[p.name] { p.name = new; elements[i] = .picture(p) } }
    }
}
