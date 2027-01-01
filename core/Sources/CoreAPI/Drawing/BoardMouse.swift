import CoreBase
import EduCore
import EduLayout
import EduSketch
import GeoKernel

// 鼠标和键盘在画布里做的事，从旧版 PageCanvas+Drawing 搬来。界面只管把位置交过来，
// 点中了什么、怎么吸附、拖成什么样都在这里定

/// 松手才改文档，拖动时只画预览，所以一次拖动就是一次撤销
struct BoardMouse {
    enum Action {
        /// 拖整个画布
        case frame
        case move, marquee(nodes: Bool), node([Node]), scale(x: Int, y: Int), rotate, label, draw
        /// 拖坐标轴的一端
        case axis(Int, isUpper: Bool)
        /// 拖部件的一个点
        case part(Int)
    }
    /// 选中图形的某个点；一起走的重合点也在里面
    struct Node: Hashable { var element: Int, node: Int }

    var action: Action?
    /// 按下的位置和现在的位置，图里的坐标
    var start = [0.0, 0.0], now = [0.0, 0.0]
    var hasMoved = false
    /// 分几次点出来的图形：已经点下的位置
    var points: [[Double]] = []
    /// 曲线每个节点向前的控制点
    var handles: [[Double]] = []
    /// 圆弧转过的角度，过半圈也接着算
    var sweep = 0.0
    var usesCommand = false
    /// 单独选中的点（Shift 拖框）
    var nodes: Set<Node> = []
    /// 刚放下的标注，接着打字改它
    var typesLabel = false
}

extension Editor {
    private var tool: DrawTool? { session.tool }
    private var snapRoom: Double { Settings.shared.drawing.snap }

    // MARK: 坐标

    /// 图的左上角在页面上的位置，以及图里 1 磅在页面上多长
    var figureSpace: (frame: CGRect, scale: Double, page: Int)? {
        guard let place = activePlace, let figure = activeFigure else { return nil }
        return (place.frame, place.frame.width / max(figure.width, 0.1), place.page)
    }
    private func figurePoint(_ p: CGPoint) -> [Double]? {
        guard let s = figureSpace else { return nil }
        // 留两位小数就够，数据也整齐
        func tidy(_ v: CGFloat) -> Double { (Double(v / s.scale) * 100).rounded() / 100 }
        return [tidy(p.x - s.frame.minX), tidy(p.y - s.frame.minY)]
    }
    func pagePoint(_ p: [Double]) -> CGPoint {
        guard let s = figureSpace else { return .zero }
        return CGPoint(x: s.frame.minX + p[0] * s.scale, y: s.frame.minY + p[1] * s.scale)
    }
    /// 屏幕上隔多远
    private func distance(_ a: [Double], _ b: [Double]) -> Double { hypot(a[0] - b[0], a[1] - b[1]) * screen }
    /// 图里 1 磅在屏幕上几个点
    private var screen: Double { (figureSpace?.scale ?? 1) * session.zoom }

    /// 吸附到已有的点，附近没有时落到栅格的格点上。except 里的元素不算
    private func snapped(_ p: [Double], except: Set<Int> = []) -> [Double] {
        var nodes = (activeFigure?.elements ?? []).enumerated().filter { !except.contains($0.offset) }.flatMap { _, element -> [[Double]] in
            if case .shape(let s) = element { return s.nodes.filter { !$0.isHandle }.map(\.point) }
            if case .text(let t) = element, let a = t.anchor { return [a] }
            return []
        }
        nodes += session.mouse.points
        // 部件画出来的线常常不到点上，点单独算
        for link in activeFigure?.links ?? [] where !(session.mouse.action.map { if case .part = $0 { true } else { false } } ?? false && onlyLink?.group == link.group) {
            nodes += place(link)
        }
        // 连接线先找连接点
        if isConnecting || onlyLink?.part?.kind == .connector && tool == nil, let port = port(near: p, within: 1.5 * snapRoom / screen) { return port.point }
        return nodes.min { distance($0, p) < distance($1, p) }.flatMap { distance($0, p) < snapRoom ? $0 : nil } ?? onGrid(p)
    }
    /// 栅格显示着才吸附；写字和拼点要的是原来的位置
    private func onGrid(_ p: [Double]) -> [Double] {
        guard session.snapsToGrid, let grid = activeGrid, grid.style != .none, ![.label, .formula, .snap].contains(tool) else { return p }
        return grid.nearest(p).map { ($0 * 1000).rounded() / 1000 }
    }

    // MARK: 点中了什么

    private func hit(_ p: [Double], _ element: Figure.Element, screen: Double) -> Bool {
        let slack: Double = 4 / screen, b: [Double] = element.bounds
        guard p[0] > b[0] - slack, p[0] < b[2] + slack, p[1] > b[1] - slack, p[1] < b[3] + slack else { return false }
        guard case .shape(let s) = element else { return true }
        return s.outline?.isHit(at: CGPoint(x: p[0], y: p[1]), filled: s.fill != nil, within: max((s.width ?? 0.8) / 2, slack)) ?? false
    }
    /// 从上往下找点中的元素；已经选中的优先，免得拖动时换成别的
    private func element(at p: [Double]) -> Int? {
        guard let elements = activeFigure?.elements else { return nil }
        let k = screen, found = elements.indices.reversed().filter { hit(p, elements[$0], screen: k) }
        return found.first { session.board?.selection.contains($0) == true } ?? found.first
    }

    /// 当前能拖的点：选中的单个图形的，或者 Shift 拖框选出来的
    var shownNodes: [(node: BoardMouse.Node, point: [Double], isHandle: Bool)] {
        guard let board = session.board, !board.isTransforming, tool == nil, let elements = activeFigure?.elements else { return [] }
        let own = session.mouse.nodes.isEmpty ? (board.selection.count == 1 ? board.selection : []) : Set(session.mouse.nodes.map(\.element))
        return own.sorted().filter(elements.indices.contains).flatMap { i -> [(BoardMouse.Node, [Double], Bool)] in
            // 算出来的图形不逐点改，部件有自己的点
            guard case .shape(let s) = elements[i], !(s.group.map { g in activeFigure?.links?.contains { $0.group == g && $0.part != nil } ?? false } ?? false) else { return [] }
            return s.nodes.enumerated().map { (.init(element: i, node: $0.offset), $0.element.point, $0.element.isHandle) }
        }
    }

    enum Grip { case scale(Int, Int), rotate }
    /// 位置是页面坐标
    var gripPoints: [(grip: Grip, point: CGPoint)] {
        guard showsGrips, let b = Figure.bounds(of: selectedElements) else { return [] }
        let a = pagePoint([b[0], b[1]]), c = pagePoint([b[2], b[3]])
        var out: [(Grip, CGPoint)] = []
        for x in -1...1 { for y in -1...1 where (x, y) != (0, 0) {
            out.append((.scale(x, y), CGPoint(x: a.x + (c.x - a.x) * CGFloat(x + 1) / 2, y: a.y + (c.y - a.y) * CGFloat(y + 1) / 2)))
        } }
        let gap: Double = 20 / session.zoom, middle: CGFloat = (a.x + c.x) / 2
        out.append((.rotate, CGPoint(x: middle, y: a.y - gap)))
        return out
    }
    /// 按过 F，或者只选了一张图片时，显示缩放和旋转的方块
    var showsGrips: Bool {
        guard let board = session.board, !board.selection.isEmpty, tool == nil else { return false }
        if board.isTransforming { return true }
        guard board.selection.count == 1, case .picture? = selectedElements.first else { return false }
        return true
    }

    // MARK: 鼠标

    /// 界面交来的一次鼠标动作：page x y 页间距 键 次数。页码不是图所在的那一页时换算过去。键：1 是 Shift，2 是 Ctrl（Mac 是 ⌘）
    struct Touch {
        var page: Int, point: CGPoint, gap: Double, shift: Bool, command: Bool, clicks: Int
        init?(_ value: String) {
            let n = value.split(separator: " ").compactMap { Double($0) }
            guard n.count == 6, n.allSatisfy({ $0.isFinite && abs($0) < 1e9 }) else { return nil }
            (page, point, gap, shift, command, clicks) = (Int(n[0]), CGPoint(x: n[1], y: n[2]), n[3], Int(n[4]) & 1 != 0, Int(n[4]) & 2 != 0, Int(n[5]))
        }
        func on(_ page: Int, height: Double) -> CGPoint { CGPoint(x: point.x, y: point.y + Double(self.page - page) * (height + gap)) }
    }
    private func local(_ t: Touch) -> CGPoint { t.on(figureSpace?.page ?? t.page, height: layout.pageSize.height) }

    /// 返回 false 表示这次点击不归画布管，界面接着按普通的点击处理
    func press(_ t: Touch) -> Bool {
        endField()
        let point = local(t)
        guard isDrawing, let space = figureSpace, let p = figurePoint(point) else { return enterFigure(t) }
        session.mouse.usesCommand = t.command
        session.mouse.typesLabel = false
        if tool != nil { toolDown(p, clicks: t.clicks); return true }

        func grab(_ at: [Double], _ action: BoardMouse.Action) { (session.mouse.start, session.mouse.now, session.mouse.hasMoved, session.mouse.action) = (at, at, false, action) }
        let near = 5.0
        if let grip = gripPoints.first(where: { hypot($0.point.x - point.x, $0.point.y - point.y) * session.zoom < near + 2 }) {
            switch grip.grip { case .scale(let x, let y): grab(p, .scale(x: x, y: y)); case .rotate: grab(p, .rotate) }
            return true
        }
        if let end = axisEnds.first(where: { distance($0.point, p) < near + 2 }) { grab(end.point, .axis(end.axis, isUpper: end.isUpper)); return true }
        if let i = partPoints.lastIndex(where: { distance($0, p) < near + 2 }) { grab(partPoints[i], .part(i)); return true }
        if let node = shownNodes.reversed().first(where: { distance($0.point, p) < near + 1 }) {
            // 重合的点一起走；曲线的控制点只动自己
            let all = session.mouse.nodes.contains(node.node) ? Array(session.mouse.nodes) : node.isHandle ? [node.node] : sameNodes(as: node.point)
            grab(node.point, .node(all.isEmpty ? [node.node] : all))
            return true
        }
        session.mouse.nodes = []
        let found = element(at: p), out = 8 / session.zoom
        // 边框外面：离开画布。锁定时不离开
        guard found != nil || space.frame.insetBy(dx: -out, dy: -out).contains(point) || session.board?.isLocked == true else {
            finishDrawing()
            return enterFigure(t)
        }
        guard let found else {
            if !t.shift { pick([]) }
            grab(p, isOnFrame(point) ? .frame : .marquee(nodes: t.shift))
            return true
        }
        let picked = expanded([found]), old = session.board?.selection ?? []
        if t.shift {
            pick(old.isSuperset(of: picked) ? old.subtracting(picked) : old.union(picked))
            session.mouse.action = nil
        } else {
            if !old.contains(found) { pick(picked) }
            if t.clicks == 2 {
                session.mouse.action = nil
                if onlyLink?.part != nil { editPart(); return true }
                if onlyLink != nil { editAxes(); return true }
                if editField(found) { return true }
            }
            grab(p, .move)
        }
        return true
    }

    /// 右击：拿着工具时结束它，返回 true，不出菜单；否则先选中点到的图形
    func rightPress(_ t: Touch) -> Bool {
        endField()
        if tool != nil { endTool(); return true }
        if isDrawing, let p = figurePoint(local(t)), let found = element(at: p), session.board?.selection.contains(found) == false { pick(expanded([found])) }
        return false
    }

    /// 点到一幅图就开始编辑它
    private func enterFigure(_ t: Touch) -> Bool {
        let place = places.last { place in
            guard place.page == t.page, place.frame.contains(t.point) else { return false }
            guard let figure = figure(named: place.name), figure.offset != nil else { return true }
            // 浮动图盖在文字上时，点到图形才算点图，点空白处是点文字
            let k = place.frame.width / max(figure.width, 0.1), p = [Double((t.point.x - place.frame.minX) / k), Double((t.point.y - place.frame.minY) / k)]
            return figure.settlingLabels(Settings.shared.engine.markup).elements.contains { hit(p, $0, screen: k * session.zoom) } || !layout.pages[place.page].lines.contains { $0.frame.contains(t.point) }
        }
        guard let place, !t.shift else { return false }
        beginDrawing(place)
        guard let p = figurePoint(t.point) else { return false }
        (session.mouse.start, session.mouse.now, session.mouse.hasMoved, session.mouse.usesCommand) = (p, p, false, t.command)
        if let found = element(at: p) {
            pick(expanded([found]))
            session.mouse.action = .move
        } else { session.mouse.action = .frame }
        return true
    }

    /// 在画布的虚线框上，按住可以拖走整幅图
    private func isOnFrame(_ point: CGPoint) -> Bool {
        guard tool == nil, session.board?.isLocked == false, let frame = figureSpace?.frame else { return false }
        let out = 6 / session.zoom, inside = 3 / session.zoom
        return frame.insetBy(dx: -out, dy: -out).contains(point) && !frame.insetBy(dx: inside, dy: inside).contains(point)
    }
    private func movesFigure(_ action: BoardMouse.Action) -> Bool {
        switch action {
        case .frame: true
        case .move: !session.mouse.usesCommand && movesFigure(by: session.mouse.now[0] - session.mouse.start[0], session.mouse.now[1] - session.mouse.start[1])
        default: false
        }
    }
    /// 拖整幅图时画布到了哪里
    var movedFrame: CGRect? {
        guard let action = session.mouse.action, session.mouse.hasMoved, movesFigure(action), let s = figureSpace else { return nil }
        return s.frame.offsetBy(dx: (session.mouse.now[0] - session.mouse.start[0]) * s.scale, dy: (session.mouse.now[1] - session.mouse.start[1]) * s.scale)
    }

    /// 鼠标的样子，名字由界面对应到系统的光标
    func cursor(at t: Touch) -> String {
        if tool != nil { return "cross" }
        let point = local(t)
        if gripPoints.contains(where: { hypot($0.point.x - point.x, $0.point.y - point.y) * session.zoom < 7 }) { return "size" }
        guard let p = figurePoint(point) else { return "arrow" }
        if axisEnds.contains(where: { distance($0.point, p) < 7 }) || partPoints.contains(where: { distance($0, p) < 7 }) || shownNodes.contains(where: { distance($0.point, p) < 6 }) { return "point" }
        if element(at: p) != nil { return "move" }
        return isOnFrame(point) ? "hand" : "arrow"
    }

    /// 坐标轴、函数是算出来的，不跟着别的图形的点走
    private func sameNodes(as p: [Double]) -> [BoardMouse.Node] {
        let figure = activeFigure, linked = Set(figure?.links?.map(\.group) ?? [])
        return (figure?.elements ?? []).enumerated().flatMap { i, element -> [BoardMouse.Node] in
            guard case .shape(let s) = element, !(s.group.map(linked.contains) ?? false) else { return [] }
            return s.nodes.enumerated().filter { !$0.element.isHandle && hypot($0.element.point[0] - p[0], $0.element.point[1] - p[1]) < 0.3 }.map { .init(element: i, node: $0.offset) }
        }
    }

    /// 移动鼠标。按着的时候是拖；分几次点的图形不按着也跟着走。返回 false 表示画面不用变
    func track(_ t: Touch, isPressed: Bool) -> Bool {
        guard isDrawing, isPressed ? session.mouse.action != nil : tool != nil && (!session.mouse.points.isEmpty || isConnecting), let p = figurePoint(local(t)) else { return false }
        session.mouse.usesCommand = t.command
        if distance(p, session.mouse.start) > 3 { session.mouse.hasMoved = true }
        let old = session.mouse.now
        switch session.mouse.action {
        case .node(let nodes): session.mouse.now = snapped(p, except: Set(nodes.map(\.element)))
        case .move:
            // 移动时让抓住的点对上别的点
            session.mouse.now = p
            let dx = p[0] - session.mouse.start[0], dy = p[1] - session.mouse.start[1], picked = session.board?.selection ?? []
            // 挪的是整幅图：想放哪里就放哪里，不落到格点上
            if !t.command, movesFigure(by: dx, dy) { break }
            search: for case .shape(let s) in selectedElements {
                for n in s.nodes where !n.isHandle {
                    let q = [n.point[0] + dx, n.point[1] + dy], to = snapped(q, except: picked)
                    if q != to { session.mouse.now = [p[0] + to[0] - q[0], p[1] + to[1] - q[1]]; break search }
                }
            }
        case .part: session.mouse.now = snapped(p)
        case .scale, .rotate, .marquee, .label, .axis, .frame: session.mouse.now = p
        default: session.mouse.now = level(snapped(p))
        }
        if tool == .arc, session.mouse.points.count == 2 {
            let c = session.mouse.points[0]
            func angle(_ q: [Double]) -> Double { atan2(q[1] - c[1], q[0] - c[0]) }
            var step = angle(session.mouse.now) - angle(old)
            while step > .pi { step -= 2 * .pi }
            while step < -.pi { step += 2 * .pi }
            session.mouse.sweep = min(max(session.mouse.sweep + step, -2 * .pi), 2 * .pi)
        }
        return true
    }
    /// 画线时差一点就水平或竖直的，拉平
    private func level(_ p: [Double]) -> [Double] {
        if tool == .part, session.part?.kind == .bond, session.part?.ring == nil, let a = session.mouse.points.last, snapped(p) == p {
            // 化学键靠近 15 度的倍数时停在上面
            let r = hypot(p[0] - a[0], p[1] - a[1]), t = atan2(p[1] - a[1], p[0] - a[0]), step = (t / (.pi / 12)).rounded() * .pi / 12
            return abs(t - step) < 0.07 ? [a[0] + r * cos(step), a[1] + r * sin(step)] : p
        }
        guard tool == .line || tool == .polyline, let from = session.mouse.points.last else { return p }
        let near = 3 / screen
        return [abs(p[0] - from[0]) < near ? from[0] : p[0], abs(p[1] - from[1]) < near ? from[1] : p[1]]
    }

    func release(_ t: Touch) -> Bool {
        guard isDrawing else { return false }
        if tool != nil { toolUp(); return true }
        guard let action = session.mouse.action else { return true }
        if let moved = movedFrame, let space = figureSpace {
            session.mouse.action = nil
            // 拖到了哪一页，按图的中间算
            let height = layout.pageSize.height + t.gap, step = Int(((moved.midY + t.gap / 2) / height).rounded(.down))
            let page = min(max(space.page + step, 0), layout.pages.count - 1)
            moveFigure(to: CGPoint(x: moved.minX, y: moved.minY - Double(page - space.page) * height), page: page)
            return true
        }
        guard session.mouse.hasMoved else { session.mouse.action = nil; return true }
        defer { session.mouse.action = nil }
        switch action {
        case .marquee(let nodes):
            let box = marquee
            guard let elements = activeFigure?.elements else { break }
            if nodes {
                session.mouse.nodes = Set(elements.enumerated().flatMap { i, element -> [BoardMouse.Node] in
                    guard case .shape(let s) = element else { return [] }
                    return s.nodes.enumerated().filter { box.contains(CGPoint(x: $0.element.point[0], y: $0.element.point[1])) }.map { .init(element: i, node: $0.offset) }
                })
                pick(Set(session.mouse.nodes.map(\.element)))
            } else {
                let found = elements.indices.filter { let b = elements[$0].bounds; return b[0] >= box.minX && b[1] >= box.minY && b[2] <= box.maxX && b[3] <= box.maxY }
                pick(expanded((session.board?.selection ?? []).union(found)))
            }
        case .move where session.mouse.usesCommand:
            transformSelected(.move(session.mouse.now[0] - session.mouse.start[0], session.mouse.now[1] - session.mouse.start[1]), copying: true)
        case .part(let i): changeParts(pulled(i))
        case .axis:
            if let link = stretched(action), let new = try? Sketch(json: link.sketch) { updateLinks { sketch, own in (sketch, own.origin) = (new, link.origin) } }
        default:
            // 坐标轴和函数按倍数重算，其余图形逐点变
            if !selectedLinks.isEmpty, let t = transform(action) { transformSelected(t) } else if let new = changed(action) { editFigure { $0 = new } }
        }
        return true
    }

    var marquee: CGRect {
        let (a, b) = (session.mouse.start, session.mouse.now)
        return CGRect(x: min(a[0], b[0]), y: min(a[1], b[1]), width: abs(b[0] - a[0]), height: abs(b[1] - a[1]))
    }

    /// 拖到现在的位置时，图会变成什么样
    func changed(_ action: BoardMouse.Action) -> [Figure.Element]? {
        guard var elements = activeFigure?.elements, let picked = session.board?.selection else { return nil }
        let (a, b) = (session.mouse.start, session.mouse.now), shift = FigureTransform.move(b[0] - a[0], b[1] - a[1])
        switch action {
        case .frame: for i in elements.indices { elements[i].apply(shift) }
        case .node(let nodes):
            for (i, own) in Dictionary(grouping: nodes, by: \.element) {
                guard elements.indices.contains(i), case .shape(var s) = elements[i] else { continue }
                let all = s.nodes, own = own.filter { all.indices.contains($0.node) }
                // 圆和整条选中的图形按整体移动，其余逐点移
                if own.count == all.count { s.apply(shift) } else {
                    for n in own { s.moveNode(n.node, to: [all[n.node].point[0] + b[0] - a[0], all[n.node].point[1] + b[1] - a[1]]) }
                }
                if session.mouse.usesCommand, s.kind == .line || s.kind == .arrow, s.points.count == 2, own.count == 1 { s.points[own[0].node] = Self.along(all[1 - own[0].node].point, all[own[0].node].point, b) }
                elements[i] = .shape(s)
            }
            // 指着这个点的标注跟着走
            for i in elements.indices {
                if case .text(let t) = elements[i], let anchor = t.anchor, hypot(anchor[0] - a[0], anchor[1] - a[1]) < 0.5 { elements[i].apply(shift) }
            }
        case .part(let i): preview(pulled(i), in: &elements)
        case .axis:
            guard let link = stretched(action), let made = render(link)?.elements else { return nil }
            let at = elements.firstIndex { $0.group == link.group } ?? elements.count
            elements.removeAll { $0.group == link.group }
            elements.insert(contentsOf: made, at: at)
        default:
            guard let t = transform(action) else { return nil }
            for i in picked where elements.indices.contains(i) { elements[i].apply(t) }
        }
        return elements
    }

    /// 拖到现在的位置时，选中的图形要作的变换
    private func transform(_ action: BoardMouse.Action) -> FigureTransform? {
        let (a, b, both) = (session.mouse.start, session.mouse.now, session.mouse.usesCommand)
        switch action {
        case .move: return .move(b[0] - a[0], b[1] - a[1])
        case .scale(let x, let y):
            guard let box = Figure.bounds(of: selectedElements) else { return nil }
            let size = [box[2] - box[0], box[3] - box[1]]
            // 对面的边不动；按 Ctrl 时中心不动
            func ratio(_ side: Int, _ axis: Int) -> Double {
                guard side != 0, size[axis] > 0.01 else { return 1 }
                return max((size[axis] + (b[axis] - a[axis]) * Double(side) * (both ? 2 : 1)) / size[axis], 0.02)
            }
            var (sx, sy) = (ratio(x, 0), ratio(y, 1))
            // 角上的方块等比缩放（自定规则）
            if x != 0, y != 0 { let k = size[0] >= size[1] ? sx : sy; (sx, sy) = (k, k) }
            func fixed(_ side: Int, _ axis: Int) -> Double { both || side == 0 ? (box[axis] + box[axis + 2]) / 2 : side > 0 ? box[axis] : box[axis + 2] }
            return .scale(sx, sy, around: [fixed(x, 0), fixed(y, 1)])
        case .rotate:
            guard let box = Figure.bounds(of: selectedElements) else { return nil }
            let c = [(box[0] + box[2]) / 2, (box[1] + box[3]) / 2]
            var degrees = atan2(b[0] - c[0], c[1] - b[1]) * 180 / .pi
            // 靠近 15 度的倍数时停在上面
            let step = (degrees / 15).rounded() * 15
            if abs(degrees - step) < 2 { degrees = step }
            return .rotate(degrees, around: c)
        default: return nil
        }
    }

    // MARK: 坐标轴

    /// 选中坐标轴时，四个端点可以拖，改变画多长
    var axisEnds: [(axis: Int, isUpper: Bool, point: [Double])] {
        guard isDrawing, tool == nil, !showsGrips, let link = onlyLink, let s = Self.axes(in: link) else { return [] }
        func at(_ x: Double, _ y: Double) -> [Double] { [link.origin[0] + x * link.unit, link.origin[1] - y * link.unit] }
        return (s.showXAxis ? [(0, false, at(s.xMin, 0)), (0, true, at(s.xMax, 0))] : []) + (s.showYAxis ? [(1, false, at(0, s.yMin)), (1, true, at(0, s.yMax))] : [])
    }
    private static func axes(in link: Figure.Link) -> AxesSpec? {
        (try? Sketch(json: link.sketch))?.objects.lazy.compactMap { o -> AxesSpec? in if case .axes(let s) = o.definition, s.xFinite, s.yFinite, !s.polar { s } else { nil } }.first
    }

    /// 坐标轴的一端拖到现在的位置，停在半个单位上，按住 Ctrl 不停。负半轴可以一直缩到原点（EE 也是这样得到单向的轴）
    private func stretched(_ action: BoardMouse.Action) -> Figure.Link? {
        guard case .axis(let axis, let isUpper) = action, var link = onlyLink, var sketch = try? Sketch(json: link.sketch),
              let i = sketch.objects.firstIndex(where: { if case .axes = $0.definition { true } else { false } }), case .axes(var s) = sketch.objects[i].definition else { return nil }
        var v = (axis == 0 ? session.mouse.now[0] - link.origin[0] : link.origin[1] - session.mouse.now[1]) / link.unit
        if !session.mouse.usesCommand { v = (v * 2).rounded() / 2 }
        switch (axis, isUpper) {
        case (0, true): s.xMax = max(v, s.xMin + 1)
        case (0, false): s.xMin = min(v, s.xMax - 1)
        case (_, true): s.yMax = max(v, s.yMin + 1)
        default: s.yMin = min(v, s.yMax - 1)
        }
        sketch.objects[i].definition = .axes(s)
        link.sketch = sketch.json
        return link
    }

    /// p 在 a、b 所在直线上的投影：拉长线段时方向不变
    private static func along(_ a: [Double], _ b: [Double], _ p: [Double]) -> [Double] {
        let d = [b[0] - a[0], b[1] - a[1]], k = ((p[0] - a[0]) * d[0] + (p[1] - a[1]) * d[1]) / max(d[0] * d[0] + d[1] * d[1], 0.01)
        return [a[0] + d[0] * k, a[1] + d[1] * k]
    }

    // MARK: 画新图形

    private func toolDown(_ raw: [Double], clicks: Int) {
        let p = level(snapped(raw))
        (session.mouse.now, session.mouse.hasMoved, session.mouse.action) = (p, false, .draw)
        switch tool {
        case .polyline:
            if let first = session.mouse.points.first, session.mouse.points.count > 2, distance(first, p) < snapRoom {
                add([.shape(styled(.init(kind: .polygon, points: session.mouse.points)))])
                return resetTool()
            }
            if session.mouse.points.last != p { session.mouse.points.append(p) }
            if clicks == 2 { endTool() }
        case .curve:
            if clicks == 2 { return endTool() }
            session.mouse.points.append(p)
            session.mouse.handles.append(p)
        case .arc:
            session.mouse.points.append(p)
            if session.mouse.points.count == 2 { session.mouse.sweep = 0 }
        case .snap:
            session.mouse.points.append(p)
            if session.mouse.points.count == 2 {
                let (a, b) = (session.mouse.points[0], session.mouse.points[1])
                transformSelected(.move(b[0] - a[0], b[1] - a[1]), copying: session.mouse.usesCommand)
                resetTool()
            }
        case .label, .formula:
            session.mouse.points = [p]
            session.mouse.action = .label
        case .part:
            if addPartPoint(p) { commitPart(); resetTool() }
        case .point:
            add([.shape(.init(kind: .circle, points: [p], radius: Settings.shared.drawing.point * pointsPerMM, width: 0, color: session.brush.color, fill: session.brush.color))], selecting: false)
        default:
            // 两点画成的图形：第二次按下时结束
            if session.mouse.points.isEmpty { session.mouse.points = [p] }
        }
        if session.mouse.points.count == 1 { session.mouse.start = session.mouse.points[0] }
    }

    private func toolUp() {
        guard let tool else { return }
        let hasMoved = session.mouse.hasMoved
        session.mouse.action = nil
        switch tool {
        case .polyline, .snap, .point: break
        case .part: if endPartDrag() { commitPart(); resetTool() }
        case .curve:
            // 按住拖过的节点，拖到哪里控制点就在哪里
            if hasMoved, !session.mouse.handles.isEmpty { session.mouse.handles[session.mouse.handles.count - 1] = session.mouse.now }
            session.mouse.start = session.mouse.now
        case .arc:
            if session.mouse.points.count == 3 { commit() }
        case .label: placeText(isLabel: true)
        case .formula: placeText(isLabel: false)
        default:
            guard let first = session.mouse.points.first, distance(first, session.mouse.now) > 3 else { return }
            commit()
        }
    }

    private func commit() {
        let new = sketching
        guard !new.isEmpty else { return resetTool() }
        add(new, links: tool == .axes ? [axes(session.mouse.points[0], session.mouse.now)].compactMap { $0 } : [])
        resetTool()
    }
    /// 结束分几次点的图形；没有在画时放下工具
    func endTool() {
        if tool == .curve || tool == .polyline, session.mouse.points.count > 1 { session.mouse.now = session.mouse.points.last!; session.mouse.action = nil; commit() } else { (session.mouse, session.tool) = (BoardMouse(), nil) }
    }
    private func resetTool() {
        session.mouse = BoardMouse()
        if tool?.repeats != true, !(tool == .part && partRepeats) { session.tool = nil }
    }

    /// 正在画的图形，照鼠标现在的位置
    var sketching: [Figure.Element] {
        guard let tool, let a = session.mouse.points.first else { return [] }
        let b = session.mouse.now, d = [b[0] - a[0], b[1] - a[1]], both = session.mouse.usesCommand
        func square() -> [Double] { let s = max(abs(d[0]), abs(d[1])); return [a[0] + (d[0] < 0 ? -s : s), a[1] + (d[1] < 0 ? -s : s)] }
        func make(_ kind: Figure.Shape.Kind, _ points: [[Double]], radius: Double? = nil) -> [Figure.Element] { [.shape(styled(.init(kind: kind, points: points, radius: radius)))] }
        func path(_ numbers: [[Double]], _ rest: [[[Double]]]) -> [Figure.Element] {
            func text(_ p: [Double]) -> String { fixedText(p[0], 3) + " " + fixedText(p[1], 3) }
            return [.shape(styled(.init(kind: .path, path: "M " + text(numbers[0]) + rest.map { " C " + $0.map(text).joined(separator: " ") }.joined())))]
        }
        switch tool {
        case .line: return make(.line, [both ? [a[0] - d[0], a[1] - d[1]] : a, b])
        case .polyline:
            let points = session.mouse.points + (session.mouse.points.last == b ? [] : [b])
            return points.count > 1 ? make(.line, points) : []
        case .rect: return make(.rect, [a, both ? square() : b])
        case .ellipse: return make(.ellipse, [a, both ? square() : b])
        case .circle: return make(.circle, [a], radius: hypot(d[0], d[1]))
        case .diameter: return make(.circle, [[(a[0] + b[0]) / 2, (a[1] + b[1]) / 2]], radius: hypot(d[0], d[1]) / 2)
        case .polygon:
            let n = max(session.brush.sides, 3)
            return make(.polygon, (0..<n).map { FigureTransform.rotate(Double($0) * 360 / Double(n), around: a)(b) })
        case .axes: return axes(a, b).flatMap { render($0)?.elements } ?? []
        case .arc:
            guard session.mouse.points.count > 1 else { return hypot(d[0], d[1]) > 0.5 ? make(.line, [a, b]) : [] }
            let s = session.mouse.points[1], r = hypot(s[0] - a[0], s[1] - a[1]), from = atan2(s[1] - a[1], s[0] - a[0]), sweep = session.mouse.sweep
            guard abs(sweep) > 0.01 else { return [] }
            let count = max(Int((abs(sweep) / (.pi / 2)).rounded(.up)), 1), step = sweep / Double(count), k = 4.0 / 3 * tan(step / 4) * r
            return path([s], (0..<count).map { (i: Int) -> [[Double]] in
                let u: Double = from + Double(i) * step, v: Double = u + step
                let p: [Double] = [a[0] + r * cos(u), a[1] + r * sin(u)], q: [Double] = [a[0] + r * cos(v), a[1] + r * sin(v)]
                let c: [Double] = [p[0] - k * sin(u), p[1] + k * cos(u)], d: [Double] = [q[0] + k * sin(v), q[1] - k * cos(v)]
                return [c, d, q]
            })
        case .curve:
            var points = session.mouse.points, handles = session.mouse.handles
            if session.mouse.action != nil, session.mouse.hasMoved { handles[handles.count - 1] = b } else if points.last != b { points.append(b); handles.append(b) }
            guard points.count > 1 else { return [] }
            // 节点两边的控制点对称，连接处才光滑
            return path([points[0]], (1..<points.count).map { (i: Int) -> [[Double]] in
                let back: [Double] = [2 * points[i][0] - handles[i][0], 2 * points[i][1] - handles[i][1]]
                return [handles[i - 1], back, points[i]]
            })
        case .label, .formula: return [.text(textBox(tool == .label ? session.nextLabel : "?"))]
        case .point, .snap: return []
        case .part: return partSketch
        }
    }

    /// 拖出来的坐标轴。横竖都取整格，原点在左下角往里四分之一处（自定）；范围、刻度画完再改
    private func axes(_ a: [Double], _ b: [Double]) -> Figure.Link? {
        let unit = Settings.shared.drawing.axesUnit * pointsPerMM, left = min(a[0], b[0]), bottom = max(a[1], b[1])
        let columns = (abs(b[0] - a[0]) / unit).rounded(), rows = (abs(b[1] - a[1]) / unit).rounded()
        guard columns >= 2, rows >= 2 else { return nil }
        let x = (columns / 4).rounded(), y = (rows / 4).rounded()
        var sketch = Sketch.axes(x: -x...columns - x, y: -y...rows - y)
        sketch.objects[0].style.color = RGBA(hex: session.brush.color)
        return .init(group: activeFigure?.freeGroup ?? 1, sketch: sketch.json, origin: [left + x * unit, bottom - y * unit], unit: unit)
    }

    // MARK: 标注和公式框

    /// 标注的文字：按下处是指着的点，松手处是文字中心。离得近的方向对中，离开的方向按文字的边算，和 EE 存的一样
    private func textBox(_ text: String) -> Figure.TextBox {
        let now = session.mouse.now, anchor = session.mouse.points.first ?? now, p = figureText(text), half = Figure.halfSize(of: [p])
        var pin = [0.5, 0.5], at = anchor
        for i in 0..<2 {
            let gap = now[i] - anchor[i]
            guard session.mouse.hasMoved, abs(gap) > half[i] * 0.6 else { continue }
            pin[i] = gap > 0 ? 0 : 1
            at[i] = now[i] + (gap > 0 ? -half[i] : half[i])
        }
        return .init(frame: at, paragraphs: [p], pin: pin, anchor: anchor)
    }

    private func placeText(isLabel: Bool) {
        guard session.mouse.points.first != nil else { return }
        let box = textBox(isLabel ? session.nextLabel : "")
        session.mouse.points = []
        if isLabel {
            add([.text(box)])
            session.nextLabel = Self.label(after: session.nextLabel)
            session.mouse.typesLabel = true
        } else {
            session.tool = nil
            session.field = (box, nil)
        }
    }

    /// 刚放下标注时打字：字母换成打的字，数字接在后面作下标（A → R → R₁），和 EE 一样
    private func retypeLabel(_ key: String) -> Bool {
        guard session.mouse.typesLabel, let i = session.board?.selection.first, case .text(var t)? = selectedElements.first, let c = key.first, c.isLetter || c.isNumber else { return false }
        let old = t.paragraphs[0].plainText, isUpper = old.first?.isUppercase == true
        let new = c.isNumber && old.first?.isLetter == true ? String(old.prefix(1)) + "_{" + old.dropFirst() + key + "}" : isUpper ? key.uppercased() : key.lowercased()
        t.paragraphs = [figureText(new, like: t.paragraphs[0])]
        let changed = t
        editFigure(merging: "标注") { $0[i] = .text(changed) }
        if c.isLetter { session.nextLabel = Self.label(after: new) }
        return true
    }

    /// 双击或按空格改图里的字。返回 false 表示这不是能改的文字
    func editField(_ index: Int) -> Bool {
        guard let elements = activeFigure?.elements, elements.indices.contains(index), case .text(let t) = elements[index] else { return false }
        guard t.paragraphs.count == 1 else { say("多行的文本框还不能在这里改"); return true }
        session.field = (t, index)
        return true
    }
    /// 输入框放在哪里，界面照着放一个
    private struct Field: Encodable { var text: String, page: Int, x: Double, y: Double, size: Double }
    var shownField: Data? {
        guard let (box, _) = session.field, let space = figureSpace else { return nil }
        let half = Figure.halfSize(of: box.paragraphs), pin = box.pin ?? [0, 0]
        let middle = pagePoint([box.frame[0] + (0.5 - pin[0]) * 2 * half[0], box.frame[1] + (0.5 - pin[1]) * 2 * half[1]])
        return json(Field(text: source(of: box), page: space.page, x: middle.x, y: middle.y, size: (box.paragraphs.first?.style.size ?? 9.5) * space.scale))
    }
    /// 收下输入框里的字，清空等于删掉。不给字就是取消
    func endField(_ value: String? = nil) {
        guard var (box, index) = session.field else { return }
        session.field = nil
        guard let text = value?.trimmed(), isDrawing else { return }
        guard !text.isEmpty else {
            if let index { pick([index]); removeSelected() }
            return
        }
        guard text != source(of: box) else { return }
        box.paragraphs = [figureText(text, like: index == nil ? nil : box.paragraphs.first)]
        let done = box
        if let index { editFigure { $0[index] = .text(done) } } else { add([.text(done)]) }
    }

    // MARK: 键盘

    /// 画布打开时的按键：escape、return、delete、left…、space，前面加 alt- 是挪得细一些；text- 后面是打的字。返回 false 表示没用上
    func press(key: String) -> Bool {
        guard isDrawing else { return false }
        if key.hasPrefix("text-") { return tool == .label && retypeLabel(String(key.dropFirst(5))) }
        let isFine = key.hasPrefix("alt-"), step = pointsPerMM / (isFine ? 10 : 2)
        switch isFine ? String(key.dropFirst(4)) : key {
        case "escape": // 一层一层退：正在画的、工具、选区、画布
            if !session.mouse.points.isEmpty { session.mouse = BoardMouse() } else if tool != nil { session.tool = nil; session.mouse = BoardMouse() } else if session.board?.isTransforming == true { session.board?.isTransforming = false }
            else if session.board?.selection.isEmpty == false { pick([]); session.mouse.nodes = [] } else { finishDrawing() }
        case "return": if tool != nil { endTool() }
        case "delete":
            if !session.mouse.points.isEmpty { session.mouse.points.removeLast(); if !session.mouse.handles.isEmpty { session.mouse.handles.removeLast() } } else { removeSelected() }
        case "left": nudge(-step, 0)
        case "right": nudge(step, 0)
        case "down": nudge(0, step)
        case "up": nudge(0, -step)
        case "space":
            if session.board?.isTransforming == true { sheet = RotationSheet() } else if onlyLink?.part != nil { editPart() } else if onlyLink != nil { editAxes() } else if let only = session.board?.selection, only.count == 1 { _ = editField(only.first!) }
        default: return false
        }
        return true
    }
}

extension DrawPath {
    /// 点在线上（离开不超过 slack），或者在填了色的里面
    func isHit(at p: CGPoint, filled: Bool, within slack: Double) -> Bool {
        var start = CGPoint.zero, last = CGPoint.zero, winding = 0, isNear = false
        func line(_ q: CGPoint) {
            let d = CGPoint(x: q.x - last.x, y: q.y - last.y), l = d.x * d.x + d.y * d.y
            let k = l < 1e-12 ? 0 : max(0, min(1, ((p.x - last.x) * d.x + (p.y - last.y) * d.y) / l))
            if hypot(last.x + d.x * k - p.x, last.y + d.y * k - p.y) <= slack { isNear = true }
            // 从 p 往右的射线，按绕向数
            if (last.y <= p.y) != (q.y <= p.y), last.x + (p.y - last.y) / (q.y - last.y) * d.x > p.x { winding += q.y > last.y ? 1 : -1 }
            last = q
        }
        for step in steps {
            switch step {
            case .move(let a): (start, last) = (a, a)
            case .line(let a): line(a)
            case .quad(let c, let b):
                let a = last
                for i in 1...16 { let t = Double(i) / 16, s = 1 - t; line(CGPoint(x: s * s * a.x + 2 * s * t * c.x + t * t * b.x, y: s * s * a.y + 2 * s * t * c.y + t * t * b.y)) }
            case .curve(let c, let d, let b):
                let a = last
                for i in 1...24 {
                    let t = Double(i) / 24, s = 1 - t, w = [s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t]
                    line(CGPoint(x: w[0] * a.x + w[1] * c.x + w[2] * d.x + w[3] * b.x, y: w[0] * a.y + w[1] * c.y + w[2] * d.y + w[3] * b.y))
                }
            case .close: line(start)
            }
        }
        return isNear || filled && winding != 0
    }
}
