import CoreBase
import EduCore
import EduLayout

// 部件：选一种，点几下放好；双击或按空格改参数。画法见 EduCore/Part.swift，有哪些部件、叫什么、默认多大都在 parts.json

/// parts.json
struct PartLibrary: Decodable {
    /// 库里的一项。command 是打开别的窗口；ring 是一圈化学键，依次是各条边的样子；label 是元素字母
    struct Item: Decodable, Equatable {
        var title: String
        var kind: Part.Kind?, values: [String: Double]?, text: String?, ring: [Int]?, label: String?, command: String?
    }
    struct Section: Decodable { var id: String, title: String, detail: String?, items: [Item] }
    /// 能改的一项参数。有 options 的是几选一，isOn 的是开关，其余是数
    struct Field: Decodable {
        var key: String, title: String, unit: String?, step: Double?, range: [Double]?, options: [String]?, isOn: Bool?, help: String?
    }
    var sections: [Section] = [], fields: [String: [Field]] = [:], hints: [String: String] = [:]
    /// 尺寸和刻度的字号，元素字母的字号
    var size = 9.5, labelSize = 10.5
}

extension Editor {
    private var library: PartLibrary { Settings.shared.parts }

    /// 照库里的一项做一个部件，还没有点
    func part(_ item: PartLibrary.Item, form: Int? = nil) -> Part? {
        guard let kind = item.ring == nil ? item.kind : .bond else { return nil }
        var p = Part(kind: kind, values: item.values ?? [:])
        if let form { p.values["form"] = Double(form) }
        (p.text, p.size, p.color, p.width, p.dash) = (item.text ?? "", library.size, session.brush.color, session.brush.width, session.brush.dash)
        return p
    }

    func choosePart(_ item: PartLibrary.Item) {
        sheet = nil
        if let command = item.command { _ = Commands.run(command, in: self, extend: false); return }
        session.tool = nil
        choose(.part)
        session.part = item
        say(library.hints[item.label != nil ? "label" : item.ring != nil ? "ring" : item.kind?.rawValue ?? ""] ?? "从一端拖到另一端。画好以后双击可以改参数")
    }
    var isConnecting: Bool { session.tool == .part && session.part?.kind == .connector }
    private var pointCount: Int { session.part?.label != nil ? 1 : session.part.flatMap { part($0) }?.pointCount ?? 2 }
    /// 接着放下一个，右击结束
    var partRepeats: Bool { session.part.map { $0.label != nil || $0.kind == .bond || $0.kind == .connector } ?? false }

    // MARK: 连接点

    struct Port { var elements: [Int], group: Int?, index: Int, point: [Double] }
    /// 能接线的东西各自的 16 个点。一组算一个，没有编组的图形自己算一个；连接线、尺寸和化学键不算
    private var outlets: [(elements: [Int], group: Int?, box: [Double])] {
        guard let figure = activeFigure else { return [] }
        let skipped = Set((figure.links ?? []).filter { l in l.part.map { [.connector, .linear, .aligned, .angle, .diameter, .radius, .leader, .brace, .bond].contains($0.kind) } ?? false }.map(\.group))
        var out: [(elements: [Int], group: Int?, box: [Double])] = [], done: Set<Int> = []
        let elements = figure.elements
        for (i, e) in elements.enumerated() {
            if let g = e.group {
                guard !skipped.contains(g), done.insert(g).inserted else { continue }
                let own = elements.indices.filter { elements[$0].group == g }
                if let b = Figure.bounds(of: own.map { elements[$0] }) { out.append((own, g, b)) }
            } else { out.append(([i], nil, e.bounds)) }
        }
        return out
    }
    func port(near p: [Double], within room: Double) -> Port? {
        outlets.flatMap { unit in Part.ports(of: unit.box).enumerated().map { Port(elements: unit.elements, group: unit.group, index: $0, point: $1) } }
            .map { ($0, hypot($0.point[0] - p[0], $0.point[1] - p[1])) }.filter { $0.1 < room }.min { $0.1 < $1.1 }?.0
    }
    /// 鼠标附近的那个东西的 16 个点，画线时显示出来
    var shownPorts: [[Double]] {
        guard isConnecting else { return [] }
        let p = session.mouse.now, room = Settings.shared.drawing.snap / max(session.zoom, 0.01)
        return outlets.filter { $0.box[0] - room < p[0] && p[0] < $0.box[2] + room && $0.box[1] - room < p[1] && p[1] < $0.box[3] + room }.last.map { Part.ports(of: $0.box) } ?? []
    }

    // MARK: 放

    /// 点一下。返回 true 表示点够了
    func addPartPoint(_ p: [Double]) -> Bool {
        if session.part?.label != nil { placeElement(at: p); return false }
        if session.mouse.points.isEmpty, session.part?.kind == .bond, session.part?.ring == nil, replaceBond(at: p) { return false }
        if session.mouse.points.last.map({ hypot($0[0] - p[0], $0[1] - p[1]) > 0.5 }) ?? true { session.mouse.points.append(p) }
        return session.mouse.points.count >= pointCount
    }
    /// 按住拖出来的，松手处算第二个点
    func endPartDrag() -> Bool {
        if session.mouse.points.count == 1, session.mouse.hasMoved { session.mouse.points.append(session.mouse.now) }
        return session.mouse.points.count >= pointCount
    }

    /// 点出来的部件；环是几条化学键，各自成一组，可以单独换
    private func made(_ points: [[Double]]) -> [Figure.Link] {
        guard let item = session.part, let first = points.first, let base = part(item) else { return [] }
        let group = activeFigure?.freeGroup ?? 1
        if let ring = item.ring, points.count > 1 {
            let n = ring.count, v = (0..<n).map { FigureTransform.rotate(-Double($0) * 360 / Double(n), around: first)(points[1]) }
            return (0..<n).compactMap { i in
                part(item, form: ring[i]).map { p in
                    var p = p
                    p.points = [[0, 0], [v[(i + 1) % n][0] - v[i][0], v[(i + 1) % n][1] - v[i][1]]]
                    return .init(group: group + i, part: p, origin: v[i])
                }
            }
        }
        var p = base
        p.points = points.map { [$0[0] - first[0], $0[1] - first[1]] }
        // 数轴的原点先放在中间的大格上
        if p.kind == .axis, p.values["zero"] == nil, points.count > 1 { p.values["zero"] = (abs(points[1][0] - first[0]) / ((p.values["big"] ?? 10) * pointsPerMM) / 2).rounded(.down) }
        if p.kind == .connector { p.ends = points.prefix(2).map { q in port(near: q, within: 0.5).flatMap { port in port.group.map { .init(group: $0, index: port.index) } } } }
        return [.init(group: group, part: p, origin: first)]
    }
    /// 照鼠标现在的位置画出来看
    var partSketch: [Figure.Element] {
        var points = session.mouse.points
        guard !points.isEmpty else { return [] }
        let missing = pointCount - points.count
        if missing > 0 { points += Array(repeating: session.mouse.now, count: missing) }
        if missing > 1 { return [.shape(styled(.init(kind: .line, points: [points[0], session.mouse.now])))] }
        return made(points).flatMap { render($0)?.elements ?? [] }
    }
    func commitPart() {
        // 接在没有编组的图形上：先给它一个组号，以后才认得出来
        if session.part?.kind == .connector {
            let single = session.mouse.points.prefix(2).compactMap { port(near: $0, within: 0.5) }.filter { $0.group == nil }.map { $0.elements[0] }
            if !single.isEmpty { editFigure(merging: "连接线") { elements in for i in Set(single).sorted() { let g = (elements.compactMap(\.group).max() ?? 0) + 1; elements[i].group = g } } }
        }
        let links = made(session.mouse.points), new = links.flatMap { render($0)?.elements ?? [] }
        guard !new.isEmpty else { return }
        editFigure(merging: session.part?.kind == .connector ? "连接线" : nil, updating: Set(links.map(\.group))) { $0 += new; $1 += links }
        if let elements = activeFigure?.elements { pick(Set(elements.indices.filter { i in links.contains { $0.group == elements[i].group } })) }
        session.board?.isTransforming = false
    }

    // MARK: 化学键和元素

    /// 点在已有的键中间：换成手里这一种。点在哪一半，有方向的键就朝哪一头
    private func replaceBond(at p: [Double]) -> Bool {
        guard let item = session.part, let figure = activeFigure else { return false }
        for var link in (figure.links ?? []).reversed() {
            guard var part = link.part, part.kind == .bond else { continue }
            let q = place(link), d = [q[1][0] - q[0][0], q[1][1] - q[0][1]], long = hypot(d[0], d[1])
            guard long > 1 else { continue }
            let t = ((p[0] - q[0][0]) * d[0] + (p[1] - q[0][1]) * d[1]) / (long * long), side = abs((p[0] - q[0][0]) * d[1] - (p[1] - q[0][1]) * d[0]) / long
            guard t > 0.2, t < 0.8, side < Settings.shared.drawing.snap / session.zoom else { continue }
            for (key, value) in item.values ?? [:] { part.values[key] = value }
            part.values["back"] = t > 0.5 ? 1 : 0
            link.part = part
            changeParts([link])
            return true
        }
        return false
    }

    /// 元素字母：对准这一点的是第一个字母，键从左边来的时候也是；键在右边、字往左写的（如 HO）对准最后一个
    private func elementText(_ label: String) -> Paragraph { figureText("$\\mathrm{" + label + "}$") }
    private func placeElement(at p: [Double]) {
        guard let label = session.part?.label else { return }
        var text = elementText(label)
        (text.style.size, text.style.color) = (library.labelSize, session.brush.color)
        let ends = (activeFigure?.links ?? []).filter { $0.part?.kind == .bond }.flatMap { l -> [[Double]] in
            let q = place(l)
            return hypot(q[0][0] - p[0], q[0][1] - p[1]) < 0.5 ? [q[1]] : hypot(q[1][0] - p[0], q[1][1] - p[1]) < 0.5 ? [q[0]] : []
        }
        let whole = Figure.halfSize(of: [text])[0], letters = label.filter(\.isLetter), isRight = !ends.isEmpty && ends.allSatisfy { $0[0] > p[0] + 0.5 }
        var pin = 0.5
        if letters.count > 1, let c = isRight ? letters.last : letters.first {
            var one = elementText(String(c))
            one.style.size = library.labelSize
            pin = min(Figure.halfSize(of: [one])[0] / max(whole * 2, 0.1), 0.5)
            if isRight { pin = 1 - pin }
        }
        // 原来写在这里的换掉
        editFigure { elements in
            elements.removeAll { if case .text(let t) = $0, let a = t.anchor { hypot(a[0] - p[0], a[1] - p[1]) < 0.5 && t.frame.prefix(2).elementsEqual(a) } else { false } }
            elements.append(.text(.init(frame: p, paragraphs: [text], pin: [pin, 0.5], anchor: p)))
        }
    }

    // MARK: 改

    /// 换上改过的部件，重新算出图形，仍然选中它们
    func changeParts(_ new: [Figure.Link], merging key: String? = nil) {
        guard new.allSatisfy({ render($0) != nil }) else { return say("这样改以后图里就没有东西了") }
        let groups = Set(new.map(\.group))
        editFigure(merging: key, updating: groups) { elements, links in self.put(new, into: &elements, &links) }
        if session.tool == nil, let elements = activeFigure?.elements { pick(Set(elements.indices.filter { elements[$0].group.map(groups.contains) ?? false })) }
    }
    private func put(_ new: [Figure.Link], into elements: inout [Figure.Element], _ links: inout [Figure.Link]) {
        for link in new {
            guard let made = render(link)?.elements, let i = links.firstIndex(where: { $0.group == link.group }) else { continue }
            links[i] = link
            let old = elements.indices.filter { elements[$0].group == link.group }
            if old.count == made.count { for (at, e) in zip(old, made) { elements[at] = e }; continue }
            let at = old.first ?? elements.count
            elements.removeAll { $0.group == link.group }
            elements.insert(contentsOf: made, at: min(at, elements.count))
        }
    }

    /// 图改过以后：连接线跟着两头的东西走，写了元素的地方键缩短一些
    func follow(_ elements: inout [Figure.Element], _ links: inout [Figure.Link], bonds: Bool = true) {
        var new: [Figure.Link] = []
        for link in links {
            guard var part = link.part else { continue }
            if part.kind == .connector, let ends = part.ends {
                for (i, end) in ends.enumerated() {
                    guard let end, part.points.indices.contains(i) else { continue }
                    guard let b = Figure.bounds(of: elements.filter { $0.group == end.group }) else { part.ends![i] = nil; continue }
                    let p = Part.ports(of: b)[min(max(end.index, 0), 15)], q = [(p[0] - link.origin[0]) / link.unit, (p[1] - link.origin[1]) / link.unit]
                    if hypot(q[0] - part.points[i][0], q[1] - part.points[i][1]) > 1e-6 { part.points[i] = q }
                }
            } else if bonds, part.kind == .bond, part.points.count == 2 {
                let q = place(link)
                for (key, a, b) in [("trimA", q[0], q[1]), ("trimB", q[1], q[0])] {
                    let trim = elements.lazy.compactMap { Self.room(of: $0, at: a, toward: b) }.max() ?? 0
                    if abs((part.values[key] ?? 0) - trim) > 1e-6 { part.values[key] = trim == 0 ? nil : trim }
                }
            }
            if part != link.part { var l = link; l.part = part; new.append(l) }
        }
        if !new.isEmpty { put(new, into: &elements, &links) }
    }

    /// 部件的各个点在图里的位置
    func place(_ link: Figure.Link) -> [[Double]] {
        (link.part?.points ?? []).map { (p: [Double]) -> [Double] in [link.origin[0] + p[0] * link.unit, link.origin[1] + p[1] * link.unit] }
    }
    /// 这一点上写着字时，朝 b 走多远才出得了字；没有字为空
    private static func room(of element: Figure.Element, at a: [Double], toward b: [Double]) -> Double? {
        guard case .text(let t) = element, t.anchor != nil, let pin = t.pin else { return nil }
        // 只算字本身的高，上下的空白不算
        let half = Figure.halfSize(of: t.paragraphs), tall = min((t.paragraphs.first?.style.size ?? 10) * 0.42, half[1])
        let left: Double = t.frame[0] - pin[0] * 2 * half[0]
        let low = [left, t.frame[1] - tall], high = [left + 2 * half[0], t.frame[1] + tall]
        for i in 0...1 where a[i] < low[i] - 0.1 || a[i] > high[i] + 0.1 { return nil }
        let d = [b[0] - a[0], b[1] - a[1]], long = max(hypot(d[0], d[1]), 1e-6)
        var out = Double.infinity
        for i in 0...1 where abs(d[i]) > 1e-9 { out = min(out, ((d[i] > 0 ? high[i] : low[i]) - a[i]) / d[i] * long) }
        return max(out, 0) + 1
    }

    /// 选中的部件各个点在图里的位置，可以拖
    var partPoints: [[Double]] {
        guard isDrawing, session.tool == nil, !showsGrips, let link = onlyLink, link.part != nil else { return [] }
        return place(link)
    }
    /// 一个点拖到现在的位置。几条键接在一起的，一起动
    func pulled(_ index: Int) -> [Figure.Link] {
        guard var link = onlyLink, link.part?.points.indices.contains(index) == true else { return [] }
        let to = session.mouse.now, from = session.mouse.start
        func local(_ l: Figure.Link) -> [Double] { [(to[0] - l.origin[0]) / l.unit, (to[1] - l.origin[1]) / l.unit] }
        link.part!.points[index] = local(link)
        if link.part!.kind == .connector, index < 2 {
            var ends = link.part!.ends ?? [nil, nil]
            ends[index] = port(near: to, within: 0.5).flatMap { port in port.group.map { .init(group: $0, index: port.index) } }
            link.part!.ends = ends
        }
        guard link.part!.kind == .bond else { return [link] }
        return [link] + (activeFigure?.links ?? []).compactMap { l in
            guard l.group != link.group, var part = l.part, part.kind == .bond else { return nil }
            var l = l
            for (i, q) in part.points.enumerated() {
                let x: Double = l.origin[0] + q[0] * l.unit - from[0], y: Double = l.origin[1] + q[1] * l.unit - from[1]
                if hypot(x, y) < 0.3 { part.points[i] = local(l) }
            }
            guard part != l.part else { return nil }
            l.part = part
            return l
        }
    }
    func preview(_ new: [Figure.Link], in elements: inout [Figure.Element]) {
        var links = activeFigure?.links ?? []
        put(new, into: &elements, &links)
    }

    func editPart() { if let link = onlyLink, link.part != nil { session.tool = nil; sheet = PartSheet(link) } }

    // MARK: 样子

    /// 库里的一项画成小图
    func partSample(_ item: PartLibrary.Item, in room: CGSize = CGSize(width: 92, height: 44)) -> (size: CGSize, draw: (Canvas) -> Void)? {
        if let label = item.label {
            var p = elementText(label)
            p.style.size = 13
            var f = Figure(width: room.width, height: 24)
            f.texts = [.init(frame: [room.width / 2, 12], paragraphs: [p], pin: [0.5, 0.5])]
            return sample(f, in: room)
        }
        let (w, h) = (70.0, 34.0)
        let points: [[Double]] = switch item.ring != nil ? .radius : item.kind {
        case .light: [[6, 2], [64, 32]]
        case .radiate, .rings, .star: [[35, 17], [35, 0]]
        case .mesh, .halfEllipse: [[4, 2], [66, 32]]
        case .person: [[35, 40], [35, 0]]
        case .arcRuler: [[8, 28], [35, 6], [62, 28]]
        case .connector: [[4, 28], [66, 6]]
        case .linear: [[6, 34], [64, 34], [35, 14]]
        case .aligned: [[6, 40], [60, 24], [26, 16]]
        case .angle: [[10, 36], [64, 36], [44, 4], [38, 24]]
        case .diameter, .radius: item.ring != nil ? [[35, 17], [35, 0]] : [[35, 17], [62, 17], [35, 17]]
        case .leader: [[6, 32], [24, 14]]
        case .brace: [[4, 30], [66, 30], [35, 20]]
        default: [[2, h / 2], [w - 2, h / 2]]
        }
        let old = session.part
        session.part = item
        defer { session.part = old }
        let elements = made(points).flatMap { render($0)?.elements ?? [] }
        guard let b = Figure.bounds(of: elements) else { return nil }
        return sample(Self.framed(elements, b), in: room)
    }
    static func framed(_ elements: [Figure.Element], _ b: [Double]) -> Figure {
        var f = Figure(width: b[2] - b[0] + 8, height: b[3] - b[1] + 8)
        f.elements = elements.map { var e = $0; e.apply(.move(4 - b[0], 4 - b[1])); return e }
        return f
    }
    func sample(_ figure: Figure, in room: CGSize, upTo most: Double = 1) -> (size: CGSize, draw: (Canvas) -> Void) {
        let k = min(most, room.width / figure.width, room.height / figure.height), document = document
        return (CGSize(width: figure.width * k, height: figure.height * k), { canvas in
            canvas.saveGState()
            canvas.scaleBy(x: k, y: k)
            Settings.shared.engine.draw(figure, of: document, in: canvas)
            canvas.restoreGState()
        })
    }
}

/// 一类部件的库，点一个就开始画
final class PartsSheet: Sheet {
    private let id: String
    private var label = ""
    init(_ id: String) { self.id = id }

    override func build(_ form: Form, _ e: Editor) {
        guard let section = Settings.shared.parts.sections.first(where: { $0.id == id }) else { return }
        let rows = (section.items.count + 3) / 4
        (form.title, form.width, form.height) = (section.title, 520, min(Double((id == "element" ? 200 : 140) + rows * (id == "element" ? 58 : id == "bond" ? 46 : 72)), 620))
        if let detail = section.detail { form.group("") { form.caption(detail) } }
        form.group("点一个开始画", columns: 4) {
            for item in section.items { form.card(item.title, sample: e.partSample(item)) { e.choosePart(item) } }
        }
        if id == "element" {
            form.group("自己写") { form.text("字母", label, prompt: "如 CH_3、NO_2、Cl^-") { self.label = $0.trimmed() } }
            form.footer([.init("关闭") { e.sheet = nil }, .init("使用", isEnabled: !label.isEmpty, isMain: true) { e.choosePart(.init(title: self.label, label: self.label)) }])
        } else { form.footer([.init("关闭") { e.sheet = nil }]) }
    }
}

/// 改一个部件的参数
final class PartSheet: Sheet {
    private var link: Figure.Link, part: Part
    init(_ link: Figure.Link) { (self.link, part) = (link, link.part!) }

    override func build(_ form: Form, _ e: Editor) {
        let library = Settings.shared.parts, fields = library.fields[part.kind.rawValue] ?? []
        // 名称取库里最像的一项
        let title = library.sections.flatMap(\.items).filter { $0.kind == part.kind }.max { a, b in likeness(a) < likeness(b) }?.title ?? "部件"
        (form.title, form.width, form.height) = (title, 380, min(Double(300 + fields.count * 30), 640))
        link.part = part
        let made = e.render(link)?.elements
        form.group("预览") {
            if let made, let b = Figure.bounds(of: made) { form.sample(e.sample(Editor.framed(made, b), in: CGSize(width: 330, height: 170), upTo: 1.5)) } else { form.notice("这样的参数画不出来") }
        }
        form.group("参数") {
            for f in fields {
                let now = part.values[f.key] ?? 0, set: (Double) -> Void = { self.part.values[f.key] = $0 }
                if let options = f.options { form.choice(f.title, options.indices.map { ($0, options[$0]) }, Int(now), help: f.help) { set(Double($0)) } }
                else if f.isOn == true { form.toggle(f.title, now != 0, help: f.help) { set($0 ? 1 : 0) } }
                else { let r = f.range ?? [0, 1000]; form.number(f.title, now, unit: f.unit ?? "", step: f.step ?? 1, r[0]...r[1], help: f.help, set) }
            }
            if library.sections.first(where: { $0.id == "dimension" })?.items.contains(where: { $0.kind == part.kind }) == true {
                form.text("写什么", part.text, prompt: part.kind == .leader ? "说明" : "空着写量出来的大小") { self.part.text = $0.trimmed() }
                form.number("字号", part.size, unit: "磅", step: 0.5, 4...72) { self.part.size = $0 }
            }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("完成", isEnabled: made != nil, isMain: true) { e.sheet = nil; e.changeParts([self.link]) }])
    }
    private func likeness(_ item: PartLibrary.Item) -> Int { (item.values ?? [:]).filter { part.values[$0.key] == $0.value }.count }
}
