import CoreBase
import EduCore
import GeoKernel

/// 本软件的配图元素 → GeoSketch 的对象。线段、圆、多边形、矩形、椭圆变成能继续作图的对象，顶点上的字母变成点的名字；
/// 曲线变成参数曲线（形状不变），段数太多的变成手写线。
public struct SketchExport {
    public private(set) var objects: [GeoObject] = []
    /// 没能带过去的内容
    public private(set) var skipped: [String] = []

    private var sketch = Sketch()
    private let unit: Double, origin: [Double], line: Double, label: Double, point: Double
    /// 每个位置只建一个点，相连的线段共用
    private var nodes: [(at: [Double], id: UUID)] = []

    /// origin 为画板原点在图里的位置，look 的含义同 SketchDrawing.Look
    public init(_ elements: [Figure.Element], pictures: [String: Data], look: SketchDrawing.Look, origin: [Double], links: [Figure.Link] = [], latex: (Paragraph) -> String) {
        (unit, self.origin, line, label, point) = (look.unit, origin, look.line, look.label, look.point)
        // 本来就是 GeoSketch 图形、单位又一样的组原样放进去
        var linked: Set<Int> = []
        for link in links where abs(link.unit - unit) < 1e-6 && hypot(link.origin[0] - origin[0], link.origin[1] - origin[1]) < 1e-3 {
            guard let own = try? Sketch(json: link.sketch), own.space == nil else { continue }
            linked.insert(link.group)
            sketch.objects += own.objects
        }
        var texts: [Figure.TextBox] = []
        for e in elements where !(e.group.map(linked.contains) ?? false) {
            switch e {
            case .shape(let s): add(s)
            case .text(let t): texts.append(t)
            case .picture(let p):
                guard let data = pictures[p.name], p.frame.count == 4 else { note("缺失的图片"); continue }
                let t = p.transform ?? [1, 0, 0, 1]
                guard t.count == 4 else { note("图片变换无效"); continue }
                let (a, b, c, d) = (t[0], t[1], t[2], t[3])
                let x = hypot(a, b), y = hypot(c, d)
                guard a * d - b * c > 0, abs(a * c + b * d) <= 1e-8 * x * y else {
                    note("镜像或斜切的图片"); continue
                }
                let w = p.frame[2], h = p.frame[3]
                let center = world([p.frame[0] + (a * w + c * h) / 2, p.frame[1] + (b * w + d * h) / 2])
                let angle = atan2(-b, a) * 180 / .pi
                sketch.add(.image(.init(center: center, width: w * x / unit, height: h * y / unit,
                                        data: data, angle: angle == 0 ? nil : angle)), label: LabelSpec(visible: false))
            }
        }
        for t in texts { add(t, latex) }
        objects = sketch.objects
    }

    private mutating func note(_ text: String) { if !skipped.contains(text) { skipped.append(text) } }
    private static func tidy(_ v: Double) -> Double { let r = (v * 1e6).rounded() / 1e6; return r == 0 ? 0 : r }
    private func world(_ p: [Double]) -> Vec2 { Vec2(Self.tidy((p[0] - origin[0]) / unit), Self.tidy((origin[1] - p[1]) / unit)) }

    private mutating func node(_ p: [Double]) -> UUID {
        if let old = nodes.first(where: { hypot($0.at[0] - p[0], $0.at[1] - p[1]) < 0.3 }) { return old.id }
        let w = world(p)
        var style = Style.default(for: .freePoint(x: 0, y: 0))
        style.showDot = false
        let id = sketch.add(.freePoint(x: w.x, y: w.y), style: style, label: LabelSpec(visible: false))
        nodes.append((p, id))
        return id
    }

    private static func color(_ hex: String?, _ alpha: Double = 1) -> RGBA {
        let v = Int((hex ?? "#1A1A1A").dropFirst(), radix: 16) ?? 0x1a1a1a
        return RGBA(Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255, alpha)
    }

    private func style(_ s: Figure.Shape, _ d: Definition) -> Style {
        var out = Style.default(for: d)
        let usual = out.lineWidth > 0 ? out.lineWidth : 1.5
        out.color = Self.color(s.color ?? s.fill)
        out.lineWidth = (s.width ?? 0.8) / line * usual
        if let d = s.dash ?? (s.dashed == true ? [4, 3] : nil) { out.dash = (d.first ?? 4) <= 1.5 ? .dotted : .dashed }
        out.fillOpacity = 0
        if s.fill != nil {
            out.fillOpacity = s.pattern == nil ? s.opacity ?? 1 : 0.25
            out.pattern = switch s.pattern { case .hatch: .hatch; case .backHatch: .backHatch; case .cross: .crossHatch; case nil: .solid }
            // GeoSketch 的填充和边线同色：有填充又有边线时拆成两个对象
            if s.pattern == nil { out.color = Self.color(s.fill) }
        }
        return out
    }

    /// 有填充的先放一个只有填充的，再放边线
    private mutating func put(_ s: Figure.Shape, _ make: (inout Self) -> Definition) {
        let d = make(&self), hidden = LabelSpec(visible: false)
        let hasEdge = (s.width ?? 0.8) > 0
        if s.gradient != nil { note("渐变填充") }
        if s.fill != nil {
            var face = style(s, d)
            face.lineWidth = 0
            sketch.add(d, style: face, label: hidden)
        }
        guard hasEdge || s.fill == nil else { return }
        var edge = s
        edge.fill = nil
        sketch.add(d, style: style(edge, d), label: hidden)
    }

    private mutating func add(_ s: Figure.Shape) {
        switch s.kind {
        case .line, .arrow:
            guard s.points.count > 1 else { return }
            for i in 1..<s.points.count {
                let isTip = s.kind == .arrow && i == s.points.count - 1
                var one = s
                one.fill = nil
                put(one) { .lineThrough(a: $0.node(s.points[i - 1]), b: $0.node(s.points[i]), kind: isTip ? .vector : .segment) }
            }
            if s.startsWithArrow == true { put(s) { .lineThrough(a: $0.node(s.points[1]), b: $0.node(s.points[0]), kind: .vector) } }
        case .polygon:
            guard s.points.count > 2 else { return }
            put(s) { me in .polygon(points: s.points.map { me.node($0) }) }
        case .rect:
            guard s.points.count == 2 else { return }
            let (a, b) = (s.points[0], s.points[1])
            put(s) { me in .polygon(points: [a, [b[0], a[1]], b, [a[0], b[1]]].map { me.node($0) }) }
        case .circle:
            guard let c = s.points.first else { return }
            let r = s.radius ?? 10
            if r <= point * 2.2, s.fill != nil {
                // 小圆点是画上去的点
                let id = node(c)
                guard let i = sketch.objects.firstIndex(where: { $0.id == id }) else { return }
                sketch.objects[i].style.showDot = true
                sketch.objects[i].style.pointSize = r / point * 4
                sketch.objects[i].style.color = Self.color(s.color ?? s.fill)
                return
            }
            put(s) { .circleRadius(center: $0.node(c), radius: Self.text(r / $0.unit)) }
        case .ellipse:
            guard s.points.count == 2 else { return }
            let c = world([(s.points[0][0] + s.points[1][0]) / 2, (s.points[0][1] + s.points[1][1]) / 2])
            let a = abs(s.points[1][0] - s.points[0][0]) / 2 / unit, b = abs(s.points[1][1] - s.points[0][1]) / 2 / unit
            put(s) { _ in .conicEquation(kind: .ellipse, a: Self.text(max(a, b)), b: Self.text(min(a, b)), h: Self.text(c.x), k: Self.text(c.y), vertical: b > a) }
        case .path, .quad: curve(s)
        }
    }

    /// 单个字母，后面可以带撇号、下标
    private static let name = try! TextPattern(#"^[A-Za-z]('|′|_\{?[0-9A-Za-z]+\}?)*$"#)
    private static func text(_ v: Double) -> String { let r = tidy(v); return r == r.rounded() ? String(Int(r)) : sixDigits(r) }

    private mutating func curve(_ s: Figure.Shape) {
        var copy = s
        copy.loosen()
        let trace = Figure.Shape.steps(of: copy.path ?? "")
        var pieces: [[[Double]]] = [], last: [Double]?, first: [Double]?
        for step in trace {
            switch step.command {
            case "M": (last, first) = (step.points.first, step.points.first)
            case "Z": if let l = last, let f = first, hypot(l[0] - f[0], l[1] - f[1]) > 0.05 { pieces.append([l, f]) }; last = first
            default: if let l = last { pieces.append([l] + step.points); last = step.points.last }
            }
        }
        func at(_ c: [[Double]], _ t: Double) -> [Double] {
            guard c.count == 4 else { return [c[0][0] + (c[1][0] - c[0][0]) * t, c[0][1] + (c[1][1] - c[0][1]) * t] }
            let u = 1 - t, w = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
            return (0..<2).map { i in (0..<4).reduce(0) { $0 + w[$1] * c[$1][i] } }
        }
        if s.fill != nil {
            // 填充：围着边取点的多边形，点是隐藏的
            let ring = pieces.flatMap { c in c.count == 4 ? (0..<8).map { at(c, Double($0) / 8) } : [c[0]] }
            if ring.count > 2, ring.count <= 200 {
                var face = s
                face.width = 0
                let ids = ring.map { p in let w = world(p); return sketch.add(.freePoint(x: w.x, y: w.y), label: LabelSpec(visible: false), hidden: true) }
                let d = Definition.polygon(points: ids)
                var look = style(face, d)
                look.lineWidth = 0
                sketch.add(d, style: look, label: LabelSpec(visible: false))
            } else { note("曲线围成的填充") }
            guard (s.width ?? 0.8) > 0 else { return }
        }
        var edge = s
        edge.fill = nil
        guard pieces.count <= 12 else {
            let points = pieces.flatMap { c in c.count == 4 ? (0..<10).map { at(c, Double($0) / 10) } : [c[0]] } + [pieces.last!.last!], d = Definition.ink(InkSpec(points: points.map(world)))
            sketch.add(d, style: style(edge, d), label: LabelSpec(visible: false))
            return note("段数多的曲线变成手写线")
        }
        for c in pieces {
            if c.count == 2 { put(edge) { .lineThrough(a: $0.node(c[0]), b: $0.node(c[1]), kind: .segment) }; continue }
            // 三次贝塞尔曲线展开成 t 的多项式
            func polynomial(_ v: [Double]) -> String {
                let k = [v[0], 3 * (v[1] - v[0]), 3 * (v[0] - 2 * v[1] + v[2]), v[3] - 3 * v[2] + 3 * v[1] - v[0]]
                return zip(k, ["", "*t", "*t^2", "*t^3"]).reduce("") { $0 + ($1.0 < 0 ? "-" : $0.isEmpty ? "" : "+") + Self.text(abs($1.0)) + $1.1 }
            }
            let w = c.map(world)
            put(edge) { _ in .parametric(x: polynomial(w.map(\.x)), y: polynomial(w.map(\.y)), tMin: 0, tMax: 1) }
        }
    }

    private mutating func add(_ t: Figure.TextBox, _ latex: (Paragraph) -> String) {
        let k = label / 16
        let b = Figure.Element.text(t).bounds, text = t.paragraphs.map(latex).joined(separator: " ")
        guard !text.isEmpty else { return }
        let size = (t.paragraphs.first?.style.size ?? label) / k, color = t.paragraphs.first.map { Self.color($0.style.color) }
        // GeoSketch 的字按左下角放，偏移单位是屏幕点
        func offset(from p: [Double]) -> Vec2 { Vec2((b[0] - p[0]) / k, (p[1] - b[3]) / k) }
        // 顶点旁边的字母变成这个点的名字
        let middle = [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2], isName = Self.name.isFound(in: text)
        let near = nodes.filter { n in
            if let a = t.anchor, a != t.frame.prefix(2).map({ $0 }) || t.pin != [0.5, 0.5] { return hypot(n.at[0] - a[0], n.at[1] - a[1]) < 0.5 }
            return hypot(n.at[0] - middle[0], n.at[1] - middle[1]) < size * k * 1.6
        }.min { hypot($0.at[0] - middle[0], $0.at[1] - middle[1]) < hypot($1.at[0] - middle[0], $1.at[1] - middle[1]) }
        if isName, let near, let i = sketch.objects.firstIndex(where: { $0.id == near.id }), !sketch.objects[i].label.visible {
            if !sketch.objects.contains(where: { $0.name == text }) { sketch.objects[i].name = text }
            sketch.objects[i].label = LabelSpec(text: text, visible: true, offset: offset(from: near.at), fontSize: size, color: color)
            return
        }
        let corner = world([b[0], b[3]])
        sketch.add(.text(x: corner.x, y: corner.y), label: LabelSpec(text: text, offset: .zero, fontSize: size, color: color))
    }
}

public extension Sketch {
    init(json: String) throws { self = try JSONDecoder().decode(Sketch.self, from: Data(json.utf8)) }
    /// 次序固定，内容没变时文字也不变
    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// GeoSketch 剪贴板、图片里带的一组对象
    init?(fragment text: String) {
        struct Fragment: Codable { var objects: [GeoObject] }
        guard let f = try? JSONDecoder().decode(Fragment.self, from: Data(text.utf8)), !f.objects.isEmpty else { return nil }
        self.init(objects: f.objects)
        guard isWellFormed else { return nil }
    }
    var fragment: String {
        struct Fragment: Codable { var objects: [GeoObject] }
        return (try? JSONEncoder().encode(Fragment(objects: objects))).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// 新画的坐标轴。轴名放在下方和左侧，和课本、EE 一样；GeoSketch 默认在上方和右侧
    static func axes(x: ClosedRange<Double>, y: ClosedRange<Double>) -> Sketch {
        var s = AxesSpec(showGrid: false, showTicks: false, showNumbers: false)
        (s.xFinite, s.yFinite) = (true, true)
        (s.xMin, s.xMax, s.yMin, s.yMax) = (x.lowerBound, x.upperBound, y.lowerBound, y.upperBound)
        s.setStep(axis: 0, 1, "")
        s.setStep(axis: 1, 1, "")
        s.xLabelStyle.offset = Vec2(3, -28)
        s.yLabelStyle.offset = Vec2(-23, 3)
        var sketch = Sketch()
        sketch.add(.axes(s), style: Style(color: .black, lineWidth: 1))
        return sketch
    }
}
