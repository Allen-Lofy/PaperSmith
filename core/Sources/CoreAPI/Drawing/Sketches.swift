import CoreBase
import EduCore
import EduLayout
import EduSketch
import GeoKernel

// 坐标轴、函数图象，以及和 GeoSketch 互通。这些图形是一组普通图形，背后带着 GeoSketch 的画板数据，改数据再重算

/// 交给 GeoSketch 去改的一组，sketch 是上次见到的内容
struct SentSketch: Codable, Equatable { var figure: String, group: Int, sketch: String }

/// 粘贴 GeoSketch 画板与脚本作图共用的默认线宽、字号、点径
func sketchLook(unit: Double) -> SketchDrawing.Look {
    let config = Settings.shared.drawing
    return .init(unit: unit, line: config.width * pointsPerMM, label: config.labelSize, point: config.point * pointsPerMM)
}

/// GeoSketch 的标注：整段是 LaTeX；夹着汉字时汉字以外的部分是公式
func sketchTypeset(_ latex: String, _ size: Double, _ color: String) -> (Paragraph, CGSize) {
    func isHan(_ c: Character) -> Bool { c.unicodeScalars.first.map { $0.value > 0x2e80 } ?? false }
    var text = latex
    if latex.contains(where: isHan), !latex.contains("$"), !latex.contains("\\") {
        text = ""
        var run = ""
        func flush() { let t = run.trimmedSpaces(); text += t.isEmpty ? run : t.contains(where: { $0.isLetter || $0.isNumber }) ? "$\(t)$" : run; run = "" }
        for c in latex { if isHan(c) { flush(); text.append(c) } else { run.append(c) } }
        flush()
    }
    let hasHan = text.unicodeScalars.contains { $0.value > 0x2e80 }
    var p = Paragraph(kind: .body, content: Settings.shared.engine.markup.parse(text, mode: text.contains("$") || hasHan ? .normal : .math), style: ParagraphStyle())
    p.style.size = (size * 100).rounded() / 100
    p.style.color = color.isEmpty ? Settings.shared.drawing.color : color
    let half = Figure.halfSize(of: [p])
    return (p, CGSize(width: half[0] * 2, height: half[1] * 2))
}

extension Editor {
    private var config: DrawingConfig { Settings.shared.drawing }
    private func look(unit: Double) -> SketchDrawing.Look { sketchLook(unit: unit) }
    private func typeset(_ latex: String, _ size: Double, _ color: String) -> (Paragraph, CGSize) { sketchTypeset(latex, size, color) }

    /// 按 GeoSketch 数据算出这一组图形
    func render(_ link: Figure.Link, solved: SolveResult? = nil) -> (elements: [Figure.Element], pictures: [String: Data], skipped: [String])? {
        if let part = link.part {
            let made = part.elements(scale: link.unit) { text, size in var p = self.figureText(text); p.style.size = size; return p }
            return made.isEmpty ? nil : (placed(made, link), [:], [])
        }
        guard let sketch = try? Sketch(json: link.sketch) else { return nil }
        let drawing = SketchDrawing(sketch, look: look(unit: link.unit), solved: solved, typeset: typeset)
        return (placed(drawing.elements, link), drawing.pictures, drawing.skipped)
    }
    private func placed(_ elements: [Figure.Element], _ link: Figure.Link) -> [Figure.Element] {
        elements.map { var e = $0; e.apply(.move(link.origin[0], link.origin[1])); e.group = link.group; return e }
    }

    // MARK: 选中的组

    var selectedLinks: [Figure.Link] {
        guard let picked = session.board?.selection, let figure = activeFigure, let links = figure.links, !links.isEmpty else { return [] }
        let elements = figure.elements, groups = Set(picked.compactMap { elements.indices.contains($0) ? elements[$0].group : nil })
        return links.filter { groups.contains($0.group) }
    }
    /// 只选中了一组坐标轴、函数或 GeoSketch 图形
    var onlyLink: Figure.Link? {
        let links = selectedLinks
        return links.count == 1 && selectedElements.allSatisfy { $0.group == links[0].group } ? links[0] : nil
    }

    /// 没有被动过，或者整组平移过的，仍然连着 GeoSketch 数据
    func kept(_ links: [Figure.Link], from old: [Figure.Element], to new: [Figure.Element], except: Set<Int>) -> [Figure.Link] {
        links.compactMap { link in
            if except.contains(link.group) { return link }
            let a = old.filter { $0.group == link.group }, b = new.filter { $0.group == link.group }
            if a == b { return link }
            guard !b.isEmpty else { return nil }
            if a.count == b.count, let p = a.first?.bounds, let q = b.first?.bounds {
                let d = [q[0] - p[0], q[1] - p[1]]
                let isMoved = zip(a, b).allSatisfy { x, y in
                    var x = x
                    x.apply(.move(d[0], d[1]))
                    return zip(x.bounds, y.bounds).allSatisfy { abs($0 - $1) < 0.01 } && x.isLike(y)
                }
                if isMoved { var l = link; l.origin = [l.origin[0] + d[0], l.origin[1] + d[1]]; return l }
            }
            say("这组图形已经变成普通图形，不能再按原来的参数修改；撤销可以恢复")
            return nil
        }
    }

    /// 改选中各组的 GeoSketch 数据并重新算出图形；others 处理一起选中的普通图形
    func updateLinks(_ change: (inout Sketch, inout Figure.Link) -> Void, others: (inout Figure.Element) -> Void = { _ in }) {
        let picked = session.board?.selection ?? [], links = selectedLinks, groups = Set(links.map(\.group))
        guard let old = activeFigure?.elements else { return }
        var made: [Int: [Figure.Element]] = [:], changed: [Figure.Link] = [], pictures: [String: Data] = [:]
        for var link in links {
            guard var sketch = link.part == nil ? try? Sketch(json: link.sketch) : Sketch() else { return }
            change(&sketch, &link)
            if link.part == nil { link.sketch = sketch.json }
            guard let (elements, photos, _) = render(link), !elements.isEmpty else { return say("这样改以后图里就没有东西了") }
            made[link.group] = elements
            pictures.merge(photos) { a, _ in a }
            changed.append(link)
        }
        for (name, png) in pictures { keep(name, png) }
        var selection: Set<Int> = [], count = 0
        editFigure(updating: groups) { elements, all in
            var new: [Figure.Element] = [], done: Set<Int> = []
            for (i, element) in old.enumerated() {
                if let g = element.group, let own = made[g] {
                    if done.insert(g).inserted { selection.formUnion(new.count..<new.count + own.count); new += own }
                } else {
                    var e = element
                    if picked.contains(i) { others(&e); selection.insert(new.count) }
                    new.append(e)
                }
            }
            elements = new
            count = new.count
            all = all.map { l in changed.first { $0.group == l.group } ?? l }
        }
        if activeFigure?.elements.count == count { pick(selection) }
    }

    func restyle(_ sketch: inout Sketch, _ new: Brush, _ old: Brush) {
        let line = config.width * pointsPerMM
        for i in sketch.objects.indices where !sketch.objects[i].hidden {
            let usual = Style.default(for: sketch.objects[i].definition).lineWidth
            if new.color != old.color { (sketch.objects[i].style.color, sketch.objects[i].label.color) = (RGBA(hex: new.color), RGBA(hex: new.color)) }
            if new.width != old.width, sketch.objects[i].style.lineWidth > 0 { sketch.objects[i].style.lineWidth = usual * new.width / line }
            if new.dash != old.dash, sketch.objects[i].kind != .axes { sketch.objects[i].style.dash = new.dash.map { ($0.first ?? 4) <= 1.5 ? .dotted : .dashed } ?? .solid }
        }
    }

    // MARK: 放进来

    /// 在光标处（正在画图时在画布中间）放一张 GeoSketch 图。放不下时缩小单位长度
    @discardableResult
    func insert(_ sketch: Sketch, unit: Double? = nil) -> Bool {
        let unit = unit ?? config.sketchUnit * pointsPerMM
        let inside = isDrawing ? activeFigure.map { [$0.width, $0.height] } : nil, room = inside ?? [columnRoom * 0.95, Double(layout.content.height) * 0.6]
        let solved = Solver.solve(sketch), (lo, hi) = SketchDrawing.range(of: sketch, geometry: solved.geometry)
        guard lo.x.isFinite, hi.x.isFinite else { say("这张 GeoSketch 图里没有能画出来的东西"); return false }
        let fit = min(unit, room[0] / max(hi.x - lo.x, 0.01), room[1] / max(hi.y - lo.y, 0.01))
        var link = Figure.Link(group: isDrawing ? activeFigure?.freeGroup ?? 1 : 1, sketch: sketch.json, origin: [0, 0], unit: fit)
        guard let made = render(link, solved: solved), let b = Figure.bounds(of: made.elements) else { say("这张 GeoSketch 图里没有能画出来的东西"); return false }
        // 画布里放在正中，新画布收到图形四周
        let size = inside ?? [b[2] - b[0], b[3] - b[1]], shift = [(size[0] - b[0] - b[2]) / 2, (size[1] - b[1] - b[3]) / 2]
        link.origin = shift
        let elements = made.elements.map { var e = $0; e.apply(.move(shift[0], shift[1])); return e }
        if inside != nil {
            for (name, png) in made.pictures { keep(name, png) }
            add(elements, links: [link])
        } else {
            var figure = Figure(width: size[0], height: size[1])
            (figure.elements, figure.links) = (elements, [link])
            let name = freeFigureName, fitted = figure.fitted() ?? figure
            edit { document, selection in
                document.pictures.merge(made.pictures) { a, _ in a }
                document.figures[name] = fitted
                return CaretSelection(document.insert([.figure(name)], at: document.clear(selection)))
            }
        }
        let lost = made.skipped
        say(lost.isEmpty ? "已放进 GeoSketch 图形，双击可以修改" : "已放进 GeoSketch 图形。没能带过来的：" + lost.joined(separator: "、"))
        return true
    }
    /// .geosketch 文件的内容，或者 GeoSketch 剪贴板里的一组对象
    func insert(sketch text: String) -> Bool {
        guard let sketch = Sketch(fragment: text) ?? (try? Sketch(json: text)) else { say("读不懂这份 GeoSketch 图形"); return false }
        return insert(sketch)
    }

    // MARK: 坐标轴和函数的窗口

    /// 选中了坐标轴就改它；没有选中时先放一个再打开窗口
    func editAxes(addingCurve: Bool = false) {
        if onlyLink == nil {
            if !isDrawing { insertCanvas() }
            guard insert(Sketch.axes(x: -4...4, y: -3...3), unit: config.axesUnit * pointsPerMM) else { return }
            message = nil
        }
        guard let link = onlyLink, let sketch = try? Sketch(json: link.sketch) else { return }
        session.tool = nil
        sheet = SketchSheet(link, sketch, addsCurve: addingCurve || !sketch.objects.contains { $0.kind == .function })
    }

    // MARK: 送回 GeoSketch

    /// 把这些图形变成 GeoSketch 画板。只有一组 GeoSketch 图形时原样交出
    private func geoSketch(of elements: [Figure.Element]) -> (sketch: Sketch, skipped: [String])? {
        guard let figure = activeFigure, !elements.isEmpty else { return nil }
        let links = (figure.links ?? []).filter { l in l.part == nil && elements.contains { $0.group == l.group } }
        if links.count == 1, elements.allSatisfy({ $0.group == links[0].group }), let sketch = try? Sketch(json: links[0].sketch) { return (sketch, []) }
        let b = Figure.bounds(of: elements) ?? [0, 0, 0, 0]
        let unit = links.first?.unit ?? config.sketchUnit * pointsPerMM, origin = links.first?.origin ?? [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2]
        let out = SketchExport(elements, pictures: document.pictures, look: look(unit: unit), origin: origin, links: links) { Settings.shared.engine.markup.latex(of: $0.content).swapping("$", for: "") }
        var sketch = Sketch(objects: out.objects)
        // 打开时正好看见整张图；字和图形的比例同这里一样
        let (lo, hi) = SketchDrawing.range(of: sketch)
        if lo.x.isFinite { sketch.view = ViewState(center: (lo + hi) / 2, scale: min(unit * 16 / config.labelSize, 900 / max(hi.x - lo.x, 0.1), 600 / max(hi.y - lo.y, 0.1))) }
        return (sketch, out.skipped)
    }

    /// 拷贝时给 GeoSketch 的一份，粘到它的画板上接着作图
    var copiedSketch: Data? {
        guard let (sketch, _) = geoSketch(of: selectedElements), !sketch.objects.isEmpty else { return nil }
        return Data(sketch.fragment.utf8)
    }
    /// 存成画板文件。没有选中图形时是整张图
    func exportSketch() {
        let picked = selectedElements
        guard let (sketch, skipped) = geoSketch(of: picked.isEmpty ? activeFigure?.elements ?? [] : picked) else { return }
        exported = Data(sketch.json.utf8)
        if !skipped.isEmpty { say("存成画板后有变化的：" + skipped.joined(separator: "、")) }
    }

    /// 准备好交给 GeoSketch 的一组：普通图形先变成连着 GeoSketch 数据的一组。界面把 sent 写成文件、打开，存过新的再从 set 的 draw.sketch 交回
    func sendSketch() {
        session.sent = nil
        if selectedElements.isEmpty { pick(Set((activeFigure?.elements ?? []).indices)) }
        guard let picked = session.board?.selection, let figure = activeFigure, let (sketch, skipped) = geoSketch(of: selectedElements) else { return }
        if onlyLink == nil || onlyLink?.part != nil {
            let own = selectedLinks.filter { $0.part == nil }, b = Figure.bounds(of: selectedElements)!
            let link = Figure.Link(group: figure.freeGroup, sketch: sketch.json, origin: own.first?.origin ?? [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2], unit: own.first?.unit ?? config.sketchUnit * pointsPerMM)
            guard let made = render(link) else { return }
            for (name, png) in made.pictures { keep(name, png) }
            var at = 0
            editFigure(updating: Set(own.map(\.group) + [link.group])) { elements, links in
                let rest = elements.indices.filter { !picked.contains($0) }
                at = rest.filter { $0 < picked.max()! }.count
                elements = rest.map { elements[$0] }
                elements.insert(contentsOf: made.elements, at: at)
                links = links.filter { l in elements.contains { $0.group == l.group } } + [link]
            }
            pick(Set(at..<at + made.elements.count))
            if !skipped.isEmpty { say("交给 GeoSketch 时有变化的：" + skipped.joined(separator: "、")) }
        }
        guard let link = onlyLink, let name = session.board?.name else { return }
        session.sent = SentSketch(figure: name, group: link.group, sketch: link.sketch)
    }
    var sentSketch: Data? { session.sent.flatMap { json($0) } }

    /// GeoSketch 那边存过新的。那张图已经没有了就返回 false，界面不用再看
    func receive(sketch value: String) -> Bool {
        guard let new = try? JSONDecoder().decode(SentSketch.self, from: Data(value.utf8)), let sketch = try? Sketch(json: new.sketch),
              let place = places.first(where: { $0.name == new.figure }), let link = document.figures[new.figure]?.links?.first(where: { $0.group == new.group }) else { return false }
        guard sketch.json != link.sketch else { return true }
        let wasOpen = session.board?.name == new.figure
        beginDrawing(place)
        let elements = activeFigure?.elements ?? []
        pick(Set(elements.indices.filter { elements[$0].group == link.group }))
        updateLinks { s, _ in s = sketch }
        if !wasOpen { finishDrawing() }
        say("已按 GeoSketch 里的修改更新")
        return true
    }
}

private extension Figure.Element {
    /// 除了位置以外都一样
    func isLike(_ other: Figure.Element) -> Bool {
        switch (self, other) {
        case (.shape(let a), .shape(let b)): a.kind == b.kind && a.color == b.color && a.fill == b.fill && a.width == b.width && a.dash == b.dash && a.pattern == b.pattern && a.nodes.count == b.nodes.count
            && zip(a.nodes, b.nodes).allSatisfy { abs($0.point[0] - $1.point[0]) < 0.02 && abs($0.point[1] - $1.point[1]) < 0.02 }
        case (.text(let a), .text(let b)): a.paragraphs == b.paragraphs && a.transform == b.transform
        case (.picture(let a), .picture(let b)): a.name == b.name && a.transform == b.transform
        default: false
        }
    }
}

extension RGBA {
    init(hex: String) { let c = Color(hex: hex); self.init(c.red, c.green, c.blue) }
    var hex: String { "#" + [r, g, b].map { hexText(Int((min(max($0, 0), 1) * 255).rounded()), 2) }.joined() }
}
