import CoreBase
import EduCore
import GeoKernel

/// GeoSketch 图形 → 本软件的配图元素。几何全部由 GeoSketch 的内核算，这里只决定画成什么线、写成什么字；
/// 位置、刻度、标注避让照 GeoSketch 画布的规则，结果是 EE 里能编辑的普通图形。
public struct SketchDrawing {
    public struct Look {
        /// 画板上 1 个单位多长，磅
        public var unit: Double
        /// 普通粗细的线宽，磅；画板上加粗的线按比例加粗
        public var line: Double
        /// 画板上 16 号的字在这里多大，磅
        public var label: Double
        /// 普通大小的点的半径，磅
        public var point: Double
        public init(unit: Double, line: Double, label: Double, point: Double) { (self.unit, self.line, self.label, self.point) = (unit, line, label, point) }
    }
    /// 把 LaTeX 换成段落，并量出宽、高（磅）。参数依次为内容、字号、颜色
    public typealias Typeset = (String, Double, String) -> (Paragraph, CGSize)

    /// 坐标以画板原点为 0，向下为正，单位磅。没有编组
    public private(set) var elements: [Figure.Element] = []
    public private(set) var pictures: [String: Data] = [:]
    /// 没能带过来的内容
    public private(set) var skipped: [String] = []

    private let sketch: Sketch, look: Look, typeset: Typeset
    /// GeoSketch 的屏幕点 → 磅
    private let k: Double
    /// 1 个单位多少屏幕点
    private let scale: Double
    /// 看得见的范围，屏幕点，原点在画板原点，y 向上
    private let view: CGRect
    private let result: SolveResult
    private let context: EvalContext
    /// 四层：底下的图片和网格、面、线、点
    private var layers = [[Figure.Element]](repeating: [], count: 5)
    private var around: LabelLayout.Obstacles

    public init(_ sketch: Sketch, look: Look, solved: SolveResult? = nil, typeset: @escaping Typeset) {
        (self.sketch, self.look, self.typeset) = (sketch, look, typeset)
        k = look.label / 16
        scale = look.unit / k
        let solved = solved ?? Solver.solve(sketch)
        result = solved
        context = EvalContext.of(sketch, result: solved)
        let (lo, hi) = Self.range(of: sketch, geometry: solved.geometry)
        view = CGRect(x: lo.x * scale, y: lo.y * scale, width: (hi.x - lo.x) * scale, height: (hi.y - lo.y) * scale)
        around = .init(view: .init(x: view.minX - 40, y: view.minY - 40, w: view.width + 80, h: view.height + 80))
        run()
        elements = layers.flatMap { $0 }
    }

    // MARK: 范围

    /// 画板上要画出来的范围。有长短的图形全部画；坐标轴定了范围就按坐标轴；直线、函数没有尽头时取画板打开时看见的那一块。
    public static func range(of sketch: Sketch, geometry: [UUID: Geometry]? = nil) -> (lo: Vec2, hi: Vec2) {
        let geometry = geometry ?? Solver.solve(sketch).geometry
        var lo = Vec2(.infinity, .infinity), hi = Vec2(-.infinity, -.infinity), isEndless = false, frame: (Vec2, Vec2)?
        func add(_ p: Vec2) { guard p.x.isFinite, p.y.isFinite else { return }; lo = Vec2(min(lo.x, p.x), min(lo.y, p.y)); hi = Vec2(max(hi.x, p.x), max(hi.y, p.y)) }
        func visit(_ g: Geometry, _ o: GeoObject) {
            switch g {
            case .point(let p), .text(let p): add(p)
            case .line(let l): if case .axisLine = o.definition { break }; if l.kind.isFinite { add(l.p); add(l.q) } else { isEndless = true; add(l.p) }
            case .circle(let c, let r): add(c - Vec2(r, r)); add(c + Vec2(r, r))
            case .polygon(let p), .ink(let p): p.forEach(add)
            case .fill(let f): f.loops.forEach { $0.forEach(add) }
            case .solid(let s): (s.outlinePoints + s.fill).forEach(add)
            case .angle(let a): add(a.vertex)
            case .conic(let c) where c.kind == .ellipse: c.samples(in: .zero, .zero, count: 72).forEach { $0.forEach(add) }
            case .conic(let c): add(c.center); c.foci.forEach(add); isEndless = true
            case .arc(let a): for i in 0...24 { add(a.point(at: a.start + a.sweep * Double(i) / 24)) }
            case .polyline(let runs): PolylineExtent.core(runs).forEach(add)
            case .image(let g): g.corners.forEach(add)
            case .grid(let a, let b): add(a); add(b)
            case .function(let f):
                if !f.isBaseGraph, let a = f.tMin, let b = f.tMax { for i in 0...200 { if let p = f.point(at: a + (b - a) * Double(i) / 200), p.length < 1e3 { add(p) } } } else { isEndless = true }
            case .implicit: isEndless = true
            case .sequence(let s): for t in s.terms { add(Vec2(Double(t.n), t.value)); add(Vec2(Double(t.n), 0)) }
            case .iterationCopies(let i): for c in i.visibleCopies { for item in c.items { visit(item.geometry, o) } }
            case .axes:
                guard case .axes(let s) = o.definition else { break }
                if s.polar { let r = (s.xMax > 0 ? s.xMax : 5) * 1.15; add(Vec2(-r, -r)); add(Vec2(r, r)); break }
                if s.xFinite, s.yFinite { frame = (Vec2(s.xMin, s.yMin), Vec2(s.xMax, s.yMax)) } else { isEndless = true }
                if s.xFinite { add(Vec2(s.xMin, 0)); add(Vec2(s.xMax, 0)) }
                if s.yFinite { add(Vec2(0, s.yMin)); add(Vec2(0, s.yMax)) }
            case .slider, .button, .undefined: break
            }
        }
        for o in sketch.objects where !o.hidden { if let g = geometry[o.id] { visit(g, o) } }
        // 曲线只画到坐标轴的范围；别的图形超出坐标轴时放宽
        if let frame { add(frame.0); add(frame.1); return (lo, hi) }
        guard isEndless || !lo.x.isFinite else { return (lo, hi) }
        // GeoSketch 的文件里没有存窗口大小，按 720 × 480 点的画面算（自定）
        let half = Vec2(360, 240) / max(sketch.view.scale, 1), middle = lo.x.isFinite && sketch.view == ViewState() ? (lo + hi) / 2 : sketch.view.center
        add(middle - half)
        add(middle + half)
        return (lo, hi)
    }

    // MARK: 画

    private func screen(_ p: Vec2) -> CGPoint { CGPoint(x: p.x * scale, y: p.y * scale) }
    private func paper(_ p: CGPoint) -> [Double] { [Self.tidy(p.x * k), Self.tidy(-p.y * k)] }
    private static func tidy(_ v: Double) -> Double {
        guard v.isFinite else { return v }
        if abs(v) > 1e12 { return v }
        let r = (v * 1000).rounded() / 1000
        return r == 0 ? 0 : r
    }
    private static func safeSteps(_ raw: Double, max limit: Int = 3000) -> Int {
        guard raw.isFinite, raw > 1 else { return 1 }
        return min(Int(min(raw, Double(limit))), limit)
    }

    /// 画线用的笔：颜色、粗细、虚实
    private struct Pen { var color: RGBA, width: Double, dash: DashStyle = .solid, isThin = false }

    private func pen(_ o: GeoObject) -> Pen {
        let usual = Style.default(for: o.definition).lineWidth
        return Pen(color: o.style.color, width: o.style.lineWidth <= 0 ? 0 : look.line * (usual > 0 ? o.style.lineWidth / usual : 1), dash: o.style.dash)
    }

    /// 颜色的不透明度并进颜色里（纸是白的），EE 的线条没有不透明度
    private static func hex(_ c: RGBA) -> String {
        func part(_ v: Double) -> String { hexText(Int((min(max(1 - (1 - v) * c.a, 0), 1) * 255).rounded()), 2) }
        return "#" + part(c.r) + part(c.g) + part(c.b)
    }
    /// 深墨色按黑色印
    private static func ink(_ c: RGBA) -> String { max(c.r, c.g, c.b) < 0.4 && max(c.r, c.g, c.b) - min(c.r, c.g, c.b) < 0.13 && c.a == 1 ? "#1A1A1A" : hex(c) }

    private mutating func put(_ shape: Figure.Shape, _ pen: Pen, layer: Int = 3) {
        var s = shape
        (s.color, s.width) = (Self.ink(pen.color), Self.tidy(pen.width))
        s.dash = pen.dash == .dashed ? [4, 3] : pen.dash == .dotted ? [1, 2] : nil
        layers[layer].append(.shape(s))
    }

    private mutating func line(_ points: [CGPoint], _ pen: Pen, arrow: Bool = false, layer: Int = 3, blocks: Bool = true) {
        guard points.count > 1, pen.width > 0 else { return }
        if blocks { block(points) }
        put(.init(kind: arrow ? .arrow : .line, points: points.map(paper)), pen, layer: layer)
    }

    private mutating func block(_ points: [CGPoint], weight: Double = 1) {
        for (a, b) in zip(points, points.dropFirst()) { around.segments.append(.init(Vec2(a.x, a.y), Vec2(b.x, b.y), weight: weight)) }
    }

    private func path(_ pieces: [[CGPoint]], closed: Bool = false) -> String {
        guard let first = pieces.first?.first else { return "" }
        func text(_ p: CGPoint) -> String { let q = paper(p); return "\(q[0]) \(q[1])" }
        return "M \(text(first)) " + pieces.map { "C " + $0.dropFirst().map(text).joined(separator: " ") }.joined(separator: " ") + (closed ? " Z" : "")
    }

    private mutating func curve(_ runs: [[CGPoint]], _ pen: Pen) {
        guard pen.width > 0 else { return }
        for run in runs {
            let pieces = SketchCurve.fit(run)
            guard !pieces.isEmpty else { continue }
            // 避让用不着那么密
            block(stride(from: 0, to: run.count, by: max(run.count / 200, 1)).map { run[$0] })
            if run.count == 2 { line(run, pen, blocks: false) } else { put(.init(kind: .path, path: path(pieces)), pen) }
        }
    }

    /// 给封闭图形上填充
    private mutating func fill(_ shape: Figure.Shape, _ o: GeoObject) {
        guard o.style.fillOpacity > 0 else { return }
        var s = shape
        if o.style.pattern == .solid {
            (s.fill, s.opacity) = (Self.hex(o.style.color), o.style.fillOpacity < 0.999 ? o.style.fillOpacity : nil)
        } else {
            s.fill = Self.ink(o.style.color)
            s.pattern = switch o.style.pattern { case .backHatch: .backHatch; case .crossHatch, .dots: .cross; default: .hatch }
            s.spacing = 2 * 72 / 25.4
            if [.horizontal, .vertical, .dots].contains(o.style.pattern) { note("“\(o.style.pattern.title)”填充换成了相近的图案") }
        }
        (s.width, s.color) = (0, s.fill)
        layers[2].append(.shape(s))
    }

    private mutating func note(_ text: String) { if !skipped.contains(text) { skipped.append(text) } }

    private mutating func run() {
        let shown = sketch.objects.filter { !$0.hidden }
        for o in shown { if let g = result.geometry[o.id] { draw(g, o) } }
        if let board = sketch.space { for scene in board.scenes.prefix(1) { space(scene) } }
        labels(shown)
    }

    private func ring(_ n: Int, _ at: (Double) -> CGPoint) -> [CGPoint] { (0...n).map { at(Double($0) / Double(n)) } }

    private mutating func draw(_ g: Geometry, _ o: GeoObject) {
        let p = pen(o), all = CGRect(x: view.minX - 0.01, y: view.minY - 0.01, width: view.width + 0.02, height: view.height + 0.02)
        switch g {
        case .point(let at):
            guard o.style.showDot else { break }
            dot(screen(at), radius: o.style.pointSize / 4 * look.point,
                color: o.style.hollow ? o.style.pointOutline : o.style.color, isOpen: o.style.hollow)
        case .line(let l):
            if case .axisLine = o.definition { break }
            let a = screen(l.p), b = screen(l.q)
            if l.kind.isFinite { line([a, b], p, arrow: l.kind == .vector) } else {
                let d = CGPoint(x: b.x - a.x, y: b.y - a.y), n = hypot(d.x, d.y), far = 4 * (view.width + view.height) + hypot(a.x, a.y)
                guard n > 0 else { break }
                let end = CGPoint(x: a.x + d.x / n * far, y: a.y + d.y / n * far), start = l.kind == .ray ? a : CGPoint(x: a.x - d.x / n * far, y: a.y - d.y / n * far)
                if let (u, v) = SketchCurve.clip(start, end, to: all) { line([u, v], p) }
            }
            if l.kind.isFinite, o.style.marks > 0 { marks(a, b, o, p) }
        case .circle(let c, let r):
            let shape = Figure.Shape(kind: .circle, points: [paper(screen(c))], radius: Self.tidy(r * look.unit))
            fill(shape, o)
            block(ring(72) { screen(c + Vec2(cos(2 * .pi * $0), sin(2 * .pi * $0)) * r) })
            if p.width > 0 { put(shape, p) }
        case .polygon(let points):
            let q = points.map(screen), shape = Figure.Shape(kind: .polygon, points: q.map(paper))
            fill(shape, o)
            guard p.width > 0, q.count > 1 else { break }
            block(q + [q[0]])
            put(shape, p, layer: o.style.fillOpacity > 0 ? 2 : 3)
        case .fill(let f): region(f, o, p)
        case .function(let f): function(f, p)
        case .implicit(let f):
            let (lo, hi) = (Vec2(view.minX / scale, view.minY / scale), Vec2(view.maxX / scale, view.maxY / scale))
            curve(SketchCurve.clip(f.samples(in: lo, hi, pixel: 1 / scale).map { $0.map(screen) }, to: all), p)
        case .polyline(let runs): curve(runs.map { $0.map(screen) }, p)
        case .conic(let c):
            if c.kind == .ellipse {
                let shape = ellipse(c.center, c.axis * c.a, c.normal * c.b)
                fill(shape, o)
                block(ring(72) { screen(c.center + c.axis * (c.a * cos(2 * .pi * $0)) + c.normal * (c.b * sin(2 * .pi * $0))) })
                if p.width > 0 { put(shape, p) }
            } else {
                let (lo, hi) = (Vec2(view.minX / scale, view.minY / scale), Vec2(view.maxX / scale, view.maxY / scale))
                curve(SketchCurve.clip(c.samples(in: lo, hi, count: 500).map { $0.map(screen) }, to: all), p)
            }
        case .arc(let a):
            let pieces = Self.arc(screen(a.center), CGPoint(x: a.radius * scale, y: 0), CGPoint(x: 0, y: a.radius * scale), a.start, a.start + a.sweep)
            block(ring(48) { screen(a.point(at: a.start + a.sweep * $0)) })
            if a.sector {
                let c = paper(screen(a.center))
                let shape = Figure.Shape(kind: .path, path: path(pieces) + " L \(c[0]) \(c[1]) Z")
                fill(shape, o)
                if p.width > 0 { put(shape, p) }
            } else if p.width > 0 { put(.init(kind: .path, path: path(pieces)), p) }
        case .angle(let a): angle(a, o, p)
        case .solid(let s): solid(s, o, p)
        case .axes, .grid: axes(o)
        case .image(let g):
            let q = g.corners
            if case .image(let spec) = o.definition, let scene = spec.space {
                space(scene, in: (screen(q[0]), screen(q[2])))
                break
            }
            let w = g.u.length, h = g.v.length
            guard w > 0, h > 0 else { break }
            // 画纸原点在左上，纵轴向下。保留两个基向量，轴对称的像才不会翻回去。
            let turn = [g.u.x / w, -g.u.y / w, -g.v.x / h, g.v.y / h]
            let straight = zip(turn, [1, 0, 0, 1]).allSatisfy { abs($0 - $1) < 1e-9 }
            let name = "图片-" + UUID().uuidString.prefix(8)
            guard let data = Self.imageData(g) else { note("无法读取的图片"); break }
            pictures[name] = data
            let frame = paper(screen(q[3])) + [2 * w * look.unit, 2 * h * look.unit]
            layers[0].append(.picture(.init(name: name, frame: frame, transform: straight ? nil : turn)))
        case .ink(let points):
            if case .ink(let s) = o.definition, s.highlighter { note("荧光笔"); break }
            curve([points.map(screen)], p)
        case .iterationCopies(let copies):
            for copy in copies.visibleCopies { for item in copy.items { if var like = sketch.objects.first(where: { $0.id == item.sourceID }) { like.style.fillOpacity = like.kind == o.kind ? o.style.fillOpacity : like.style.fillOpacity; draw(item.geometry, like) } } }
        case .sequence(let s): sequence(s, o, p)
        // 滑块和按钮只在画板上操作用，不印在讲义里
        case .slider, .button, .text, .undefined: break
        }
    }

    // 配图没有单独的不透明度字段。仅在需要时把透明度合入 PNG。
    private static func imageData(_ g: ImageGeom) -> Data? {
        guard g.opacity < 1 else { return g.data }
        guard let picture = Picture(g.data) else { return nil }
        let c = Canvas()
        c.setAlpha(max(0, g.opacity))
        c.image(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        return Host.services.png(c.finish(), width: picture.width, height: picture.height)
    }

    private mutating func dot(_ at: CGPoint, radius: Double, color: RGBA, isOpen: Bool = false) {
        around.dots.append((Vec2(at.x, at.y), radius / k))
        var s = Figure.Shape(kind: .circle, points: [paper(at)], radius: Self.tidy(radius), fill: isOpen ? "#FFFFFF" : Self.ink(color))
        s.width = isOpen ? look.line : 0
        s.color = Self.ink(color)
        layers[4].append(.shape(s))
    }

    private mutating func function(_ f: FunctionGeom, _ pen: Pen) {
        let (lo, hi) = (Vec2(view.minX / scale, view.minY / scale), Vec2(view.maxX / scale, view.maxY / scale))
        var runs: [[CGPoint]] = []
        if case .piecewise(let parts) = f.form {
            guard let range = f.visibleRange(lo, hi) else { return }
            for part in parts.visibleSegments(in: range) {
                let a = max(part.lo ?? range.lowerBound, range.lowerBound), b = min(part.hi ?? range.upperBound, range.upperBound)
                guard b > a + 1e-12 else { continue }
                runs += SketchCurve.sample(from: a, to: b, steps: Self.safeSteps((b - a) * scale / 5), in: view) { f.piecewiseSegmentPoint(part, at: $0).map(screen) }
            }
            if parts.showEndpoints {
                for end in parts.visibleEndpoints(in: range, variables: f.variables, map: f.map) where view.insetBy(dx: -1, dy: -1).contains(screen(end.point)) { dot(screen(end.point), radius: look.point, color: pen.color, isOpen: !end.closed) }
            }
        } else {
            let range = f.isBaseGraph ? f.visibleRange(lo, hi) : f.tMin.flatMap { a in f.tMax.map { a...max(a, $0) } }
            guard let range, range.upperBound > range.lowerBound else { return }
            let length = range.upperBound - range.lowerBound
            runs = SketchCurve.sample(from: range.lowerBound, to: range.upperBound, steps: f.isBaseGraph ? Self.safeSteps(length * scale / 5) : 400, in: view) { f.point(at: $0).map(screen) }
        }
        // 函数图象画到范围的边上；参数曲线自己有范围，不裁
        curve(f.isBaseGraph ? SketchCurve.clip(runs, to: view) : runs, pen)
    }

    private func ellipse(_ c: Vec2, _ u: Vec2, _ v: Vec2) -> Figure.Shape {
        if abs(u.x * u.y) + abs(v.x * v.y) < 1e-9 * (u.lengthSquared + v.lengthSquared) {
            let half = Vec2(max(abs(u.x), abs(v.x)), max(abs(u.y), abs(v.y)))
            let a = screen(c - half), b = screen(c + half)
            if abs(half.x - half.y) < 1e-9 { return .init(kind: .circle, points: [paper(screen(c))], radius: Self.tidy(half.x * look.unit)) }
            return .init(kind: .ellipse, points: [paper(CGPoint(x: a.x, y: b.y)), paper(CGPoint(x: b.x, y: a.y))])
        }
        return .init(kind: .path, path: path(Self.arc(screen(c), CGPoint(x: u.x * scale, y: u.y * scale), CGPoint(x: v.x * scale, y: v.y * scale), 0, 2 * .pi), closed: true))
    }

    /// 椭圆弧 c + u·cos t + v·sin t，每段不超过 90 度
    private static func arc(_ c: CGPoint, _ u: CGPoint, _ v: CGPoint, _ from: Double, _ to: Double) -> [[CGPoint]] {
        let rawN = (abs(to - from) / (.pi / 2) - 1e-9).rounded(.up)
        guard rawN.isFinite else { return [] }
        let n = min(max(Int(min(rawN, 256)), 1), 256), step = (to - from) / Double(n), h = 4 / 3 * tan(step / 4)
        return (0..<n).map { i in
            let a = from + step * Double(i), b = a + step
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: c.x + u.x * x + v.x * y, y: c.y + u.y * x + v.y * y) }
            return [at(cos(a), sin(a)), at(cos(a) - h * sin(a), sin(a) + h * cos(a)), at(cos(b) + h * sin(b), sin(b) - h * cos(b)), at(cos(b), sin(b))]
        }
    }

    /// 线段中间的等长记号
    private mutating func marks(_ a: CGPoint, _ b: CGPoint, _ o: GeoObject, _ p: Pen) {
        let l = hypot(b.x - a.x, b.y - a.y), n = min(o.style.marks, 4)
        guard l > 1 else { return }
        let d = CGPoint(x: (b.x - a.x) / l, y: (b.y - a.y) / l)
        for i in 0..<n {
            let off = (Double(i) - Double(n - 1) / 2) * 4, c = CGPoint(x: (a.x + b.x) / 2 + d.x * off, y: (a.y + b.y) / 2 + d.y * off)
            line([CGPoint(x: c.x + d.y * 5, y: c.y - d.x * 5), CGPoint(x: c.x - d.y * 5, y: c.y + d.x * 5)], Pen(color: p.color, width: p.width))
        }
    }

    private mutating func angle(_ a: AngleGeom, _ o: GeoObject, _ p: Pen) {
        let c = screen(a.vertex), solid = Pen(color: p.color, width: p.width)
        func at(_ r: Double, _ t: Double) -> CGPoint { CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t)) }
        if a.isRight, o.style.rightAngle ?? true {
            let s = a.radius * 0.6, u = at(s, a.start), w = at(s, a.start + a.sweep), m = CGPoint(x: u.x + w.x - c.x, y: u.y + w.y - c.y)
            fill(.init(kind: .polygon, points: [c, u, m, w].map(paper)), o)
            return line([u, m, w], solid)
        }
        func pieces(_ r: Double) -> [[CGPoint]] { Self.arc(c, CGPoint(x: r, y: 0), CGPoint(x: 0, y: r), a.start, a.start + a.sweep) }
        let q = paper(c)
        fill(.init(kind: .path, path: path(pieces(a.radius)) + " L \(q[0]) \(q[1]) Z"), o)
        block(ring(12) { at(a.radius, a.start + a.sweep * $0) })
        for i in 0..<max(1, o.style.marks) { put(.init(kind: .path, path: path(pieces(a.radius + Double(i) * 3.5))), solid) }
    }

    /// 画板上的立体图形：看得见的棱实线，挡住的虚线
    private mutating func solid(_ g: SolidGeometry, _ o: GeoObject, _ p: Pen) {
        if !g.fill.isEmpty { fill(.init(kind: .polygon, points: g.fill.map { paper(screen($0)) }), o) }
        let dashes: Bool = { if case .solid(let s) = o.definition { return s.dashHidden }; return true }()
        for isVisible in [false, true] where isVisible || dashes {
            let pen = isVisible ? p : Pen(color: p.color, width: p.width * 0.85, dash: .dashed)
            // 首尾相接的小段连成一条，虚线才连贯
            var chain: [CGPoint] = []
            func flush(_ me: inout Self) { me.line(chain, pen); chain = [] }
            for s in g.segments where s.visible == isVisible {
                let (a, b) = (screen(s.a), screen(s.b))
                if s.ia == nil, let last = chain.last, hypot(last.x - a.x, last.y - a.y) < 1e-6 { chain.append(b) } else { flush(&self); chain = [a, b] }
            }
            flush(&self)
            for a in g.arcs where a.visible == isVisible {
                block(ring(32) { screen(a.point(a.t0 + (a.t1 - a.t0) * $0)) })
                put(.init(kind: .path, path: path(Self.arc(screen(a.center), CGPoint(x: a.u.x * scale, y: a.u.y * scale), CGPoint(x: a.v.x * scale, y: a.v.y * scale), a.t0, a.t1))), pen)
            }
        }
    }

    /// 几个图形围出的区域
    private mutating func region(_ f: FillGeom, _ o: GeoObject, _ p: Pen) {
        let loops = f.loops.filter { $0.count > 2 }
        guard let first = loops.first else { return }
        func outline(_ points: [Vec2]) -> DrawPath { let path = DrawPath(); path.addLines(between: points.map(screen)); path.closeSubpath(); return path }
        var shape = DrawPath()
        if f.op == .region {
            let all = DrawPath()
            loops.forEach { all.addPath(outline($0)) }
            shape = all
        } else {
            shape = loops.dropFirst().reduce(outline(first)) { Host.services.combine($0, outline($1), subtracts: f.op == .difference) }
        }
        var parts: [[CGPoint]] = []
        for step in shape.steps {
            switch step {
            case .move(let p): parts.append([p])
            case .line(let p): parts[parts.count - 1].append(p)
            default: break
            }
        }
        let text = parts.filter { $0.count > 2 }.map { path(SketchCurve.fit($0 + [$0[0]]), closed: true) }.joined(separator: " ")
        guard !text.isEmpty else { return }
        fill(.init(kind: .path, path: text), o)
        for l in loops where p.width > 0 { curve([(l + [l[0]]).map(screen)], p) }
    }

    private mutating func sequence(_ s: SequenceGeom, _ o: GeoObject, _ p: Pen) {
        switch s.plotStyle {
        case .points, .polyline, .bars:
            let points = s.terms.map { screen(Vec2(Double($0.n), $0.value)) }
            if s.plotStyle == .polyline { line(points, p) }
            if s.plotStyle == .bars { for q in points { line([CGPoint(x: q.x, y: 0), q], p) } }
            for q in points { dot(q, radius: o.style.pointSize / 4 * look.point,
                color: o.style.hollow ? o.style.pointOutline : o.style.color, isOpen: o.style.hollow) }
        default: note("数列的数轴、蛛网图")
        }
    }

    // MARK: 坐标轴

    private static let numberColor = RGBA(0.1, 0.1, 0.12)

    private mutating func axes(_ o: GeoObject) {
        let p = Pen(color: o.style.color, width: look.line * o.style.lineWidth / max(Style.default(for: o.definition).lineWidth, 0.1), dash: o.style.dash)
        switch o.definition {
        case .axes(let s):
            var s = s
            if s.polar { return polar(s, p) }
            // 没有尽头的轴画到看得见的边上
            if !s.xFinite { (s.xMin, s.xMax) = (view.minX / scale, view.maxX / scale) }
            if !s.yFinite { (s.yMin, s.yMax) = (view.minY / scale, view.maxY / scale) }
            axes(s, at: .zero, p)
        case .grid(let g):
            let thin = Pen(color: RGBA(p.color.r, p.color.g, p.color.b, g.hasAxes ? 0.45 : p.color.a), width: p.width * (g.hasAxes ? 0.6 : 1), dash: p.dash)
            for l in g.lines { line([screen(l.a), screen(l.b)], Pen(color: thin.color, width: thin.width * (l.major ? 2 : 1), dash: thin.dash), layer: 0, blocks: false) }
            if g.hasAxes { axes(g.axesSpec, at: g.origin, p) }
        default: break
        }
    }

    /// 刻度的间距和数字，规则同 GeoSketch 的画布：没设就取 1、2、5 的倍数，设得太密时隔几个写一个
    private struct Scale {
        let step: Double, exact: AxisStep?, times: Int
        init(_ v: Double, _ e: AxisStep?, _ scale: Double) {
            func nice(_ raw: Double) -> Double { let base = pow(10, floor(log10(raw))); return [1.0, 2, 5, 10].first { $0 * base >= raw }.map { $0 * base } ?? 10 * base }
            // 这里按印出来的大小算，比画布上密一些：1 个单位 5 毫米也能每格一个
            if v > 0, v * scale >= 9 { (step, exact, times) = (v, e, 1) }
            else if v > 0, let e, let n = AxisStep.skips(e.q).first(where: { v * Double($0) * scale >= 20 }) { (step, exact, times) = (v * Double(n), e, n) }
            else { (step, exact, times) = (nice(30 / scale), nil, 1) }
        }
        var size: Double { exact?.latex(times)?.contains("\\frac") == true ? 14 : 13 }
        func text(_ i: Int) -> String { exact?.latex(i * times) ?? AxesLayoutFormat.format(Double(i) * step, decimals: AxisStep.places(step)) }
        func skip(_ list: [Int], room: Double, _ extent: (String) -> Double) -> Int {
            func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
            let all = AxisStep.skips(exact.map { $0.q / gcd($0.q, times) } ?? 1)
            return all.first { n in list.allSatisfy { $0 == 0 || $0 % n != 0 || extent(text($0)) <= room * Double(n) } } ?? all.last ?? 1
        }
    }

    private func measured(_ latex: String, _ size: Double) -> CGSize { let s = typeset(latex, size * k, "").1; return CGSize(width: s.width / k, height: s.height / k) }

    /// at 为左下角
    @discardableResult
    private mutating func write(_ latex: String, _ size: Double, _ color: RGBA, at: (CGSize) -> CGPoint) -> CGRect {
        let (paragraph, s) = typeset(latex, size * k, Self.ink(color)), box = CGSize(width: s.width / k, height: s.height / k), o = at(box)
        around.boxes.append(.init(x: o.x, y: o.y, w: box.width, h: box.height))
        layers[4].append(.text(.init(frame: paper(CGPoint(x: o.x + box.width / 2, y: o.y + box.height / 2)), paragraphs: [paragraph], pin: [0.5, 0.5])))
        return CGRect(origin: o, size: box)
    }

    private mutating func axes(_ s: AxesSpec, at origin: Vec2, _ p: Pen) {
        let o = screen(origin), x = Scale(s.tickStep, s.xExact, scale), y = Scale(s.yTickStep, s.yExact, scale)
        func multiples(_ step: Double, _ a: Double, _ b: Double) -> [Int] {
            guard step.isFinite, step > 0, a.isFinite, b.isFinite else { return [] }
            let lo = (a / step - 1e-9).rounded(.up), hi = (b / step + 1e-9).rounded(.down)
            guard lo.isFinite, hi.isFinite, abs(lo) < 1e9, abs(hi) < 1e9, hi >= lo, hi - lo < 500 else { return [] }
            return Array(Int(lo)...Int(hi))
        }
        let ix = multiples(x.step, s.xMin, s.xMax), iy = multiples(y.step, s.yMin, s.yMax)
        let (x0, x1, y0, y1) = (o.x + s.xMin * scale, o.x + s.xMax * scale, o.y + s.yMin * scale, o.y + s.yMax * scale)
        let gray = Pen(color: RGBA(p.color.r, p.color.g, p.color.b, 0.35), width: p.width * 0.6), solid = Pen(color: p.color, width: p.width)
        if s.showGrid {
            for i in ix { let u = o.x + Double(i) * x.step * scale; line([CGPoint(x: u, y: y0), CGPoint(x: u, y: y1)], gray, layer: 0, blocks: false) }
            for i in iy { let v = o.y + Double(i) * y.step * scale; line([CGPoint(x: x0, y: v), CGPoint(x: x1, y: v)], gray, layer: 0, blocks: false) }
        }
        var corner = CGRect.null
        /// 原点和轴名：可以挪位置、改大小
        func name(_ t: AxisText, _ size: Double, _ at: (CGSize) -> CGPoint) {
            let text = s[text: t], own = s[style: t]
            guard !text.trimmedSpaces().isEmpty else { return }
            let r = write(text, own.size > 0 ? own.size : size, t == .origin ? Self.numberColor : p.color) { let q = at($0); return CGPoint(x: q.x + own.offset.x, y: q.y + own.offset.y) }
            if t == .origin { corner = r }
        }
        if s.showXAxis, s.showOrigin, s.xMin <= 0, s.xMax >= 0 {
            name(.origin, 15) { CGPoint(x: s.showYAxis ? o.x - 3 - $0.width : o.x - $0.width / 2, y: o.y - 3 - $0.height) }
        }
        func number(_ text: String, _ size: Double, _ at: (CGSize) -> CGPoint) {
            let box = measured(text, size)
            guard !CGRect(origin: at(box), size: box).insetBy(dx: 1, dy: 1).intersects(corner) else { return }
            write(text, size, Self.numberColor, at: at)
        }
        // 箭头附近不标刻度
        let tip = s.showArrows ? 10.0 : -0.5
        if s.showXAxis {
            line([CGPoint(x: x0, y: o.y), CGPoint(x: x1, y: o.y)], solid, arrow: s.showArrows, layer: 1)
            let skip = s.showNumbers ? x.skip(ix, room: x.step * scale - 4) { measured($0, x.size).width } : 1
            for i in ix where i != 0 {
                let u = o.x + Double(i) * x.step * scale
                guard u < x1 - tip else { continue }
                if s.showTicks { line([CGPoint(x: u, y: o.y), CGPoint(x: u, y: o.y + 3.5)], solid, layer: 1, blocks: false) }
                if s.showNumbers, i % skip == 0 { number(x.text(i), x.size) { CGPoint(x: u - $0.width / 2, y: o.y - 3 - $0.height) } }
            }
            name(.x, 16) { CGPoint(x: x1 - $0.width - 5, y: o.y + 8) }
        }
        if s.showYAxis {
            line([CGPoint(x: o.x, y: y0), CGPoint(x: o.x, y: y1)], solid, arrow: s.showArrows, layer: 1)
            let skip = s.showNumbers ? y.skip(iy, room: y.step * scale) { measured($0, y.size).height * 0.8 } : 1
            for i in iy where i != 0 {
                let v = o.y + Double(i) * y.step * scale
                guard v < y1 - tip else { continue }
                if s.showTicks { line([CGPoint(x: o.x, y: v), CGPoint(x: o.x + 3.5, y: v)], solid, layer: 1, blocks: false) }
                if s.showNumbers, i % skip == 0 { number(y.text(i), y.size) { CGPoint(x: o.x - 4 - $0.width, y: v - $0.height / 2) } }
            }
            name(.y, 16) { CGPoint(x: o.x + 8, y: y1 - $0.height - 5) }
        }
    }

    private mutating func polar(_ s: AxesSpec, _ p: Pen) {
        let r = s.xMax > 0 ? s.xMax : 5, t = Scale(s.tickStep, s.xExact, scale)
        let rawN = t.step > 0 ? (r / t.step + 1e-9).rounded(.down) : 0
        guard rawN.isFinite, rawN > 0, rawN < 100 else { return }
        let n = Int(rawN)
        let gray = Pen(color: RGBA(p.color.r, p.color.g, p.color.b, 0.35), width: p.width * 0.6), solid = Pen(color: p.color, width: p.width)
        if s.showGrid {
            for i in 1...n { put(.init(kind: .circle, points: [[0, 0]], radius: Double(i) * t.step * look.unit), gray, layer: 0) }
            for i in 0..<12 { let a = Double(i) * .pi / 12, d = CGPoint(x: cos(a) * r * scale, y: sin(a) * r * scale); line([CGPoint(x: -d.x, y: -d.y), d], gray, layer: 0, blocks: false) }
        }
        let far = r * scale + 18
        if s.showXAxis { line([CGPoint(x: s.showYAxis ? -r * scale : 0, y: 0), CGPoint(x: far, y: 0)], solid, arrow: s.showArrows, layer: 1); write(s.xLabel, 16, p.color) { CGPoint(x: far - $0.width, y: -5 - $0.height) } }
        if s.showYAxis { line([CGPoint(x: 0, y: -r * scale), CGPoint(x: 0, y: far)], solid, arrow: s.showArrows, layer: 1); write(s.yLabel, 16, p.color) { CGPoint(x: -5 - $0.width, y: far - $0.height) } }
        if s.showOrigin { write(s.originLabel, 15, Self.numberColor) { CGPoint(x: -3 - $0.width, y: -3 - $0.height) } }
        guard s.showNumbers else { return }
        for i in 1...n { let u = Double(i) * t.step * scale; write(t.text(i), t.size, Self.numberColor) { CGPoint(x: u - $0.width / 2, y: -3 - $0.height) } }
    }

    // MARK: 立体场景

    /// 三维画板的一个场景。into 为它在平面画板上占的外框，nil 时按原来的大小、中心放在原点。
    private mutating func space(_ scene: SpaceScene, in room: (CGPoint, CGPoint)? = nil) {
        let g = SpaceSolver.solve(scene), size = CGSize(width: 1000, height: 1000), plan = SpacePlan.build(scene, g, scene.view, size)
        let objects = Dictionary(scene.objects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var box = CGRect.null
        for l in plan.lines { for s in l.segments where [s.a.x, s.a.y, s.b.x, s.b.y].allSatisfy({ abs($0) < 1e5 }) { box = box.union(CGRect(x: min(s.a.x, s.b.x), y: min(s.a.y, s.b.y), width: abs(s.a.x - s.b.x), height: abs(s.a.y - s.b.y))) } }
        for p in plan.points { box = box.union(CGRect(origin: p.position, size: .zero)) }
        guard !box.isNull, box.width + box.height > 0 else { return }
        let ratio = room.map { min(($0.1.x - $0.0.x) / max(box.width, 1), ($0.1.y - $0.0.y) / max(box.height, 1)) } ?? scale / max(scene.view.scale, 1)
        let middle = room.map { CGPoint(x: ($0.0.x + $0.1.x) / 2, y: ($0.0.y + $0.1.y) / 2) } ?? .zero
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: middle.x + (p.x - box.midX) * ratio, y: middle.y + (p.y - box.midY) * ratio) }

        for f in plan.faces {
            guard let o = objects[f.id], o.style.fillOpacity > 0 else { continue }
            var s = Figure.Shape(kind: .polygon, points: f.points.map { paper(place($0)) }, width: 0, fill: Self.hex(o.style.color))
            s.opacity = min(o.style.fillOpacity, 0.9)
            layers[2].append(.shape(s))
        }
        for isVisible in [false, true] where isVisible || scene.axes.dashHidden {
            for (l, seen, behind) in plan.strokes(g) {
                let o = l.id.flatMap { objects[$0] }, usual = o.map { SpaceObject(definition: $0.definition).style.lineWidth } ?? 1
                let width = o.map { usual > 0 ? look.line * $0.style.lineWidth / usual : look.line } ?? look.line
                guard width > 0 else { continue }
                let pen = Pen(color: o?.style.color ?? .black, width: isVisible ? width : width * 0.85, dash: isVisible ? o?.style.dash ?? .solid : .dashed)
                for chain in isVisible ? seen : behind {
                    let q = chain.map(place)
                    if q.count == 2 { line(q, pen) } else { curve([q], pen) }
                }
            }
        }
        for p in plan.points { if let o = objects[p.id], o.style.showDot { dot(place(p.position), radius: o.style.pointSize / 4 * look.point, color: o.style.color, isOpen: !p.visible) } }
        for a in plan.arrows {
            // 向量的箭头：画在末端的一小截带箭头的线
            let tip = place(a.tip), o = a.id.flatMap { objects[$0] }
            line([CGPoint(x: tip.x - a.direction.x * 12, y: tip.y - a.direction.y * 12), tip], Pen(color: o?.style.color ?? .black, width: look.line), arrow: true)
        }
        if scene.axes.showAxes {
            let o = place(scene.view.project(.zero, in: size).point), black = Pen(color: .black, width: look.line)
            for (axis, end, name) in [(Vec3.unitX, plan.axes.max.x, "x"), (.unitY, plan.axes.max.y, "y"), (.unitZ, plan.axes.max.z, "z")] {
                let tip = place(scene.view.project(axis * end, in: size).point), l = hypot(tip.x - o.x, tip.y - o.y)
                guard l > 18 else { continue }
                let d = CGPoint(x: (tip.x - o.x) / l, y: (tip.y - o.y) / l)
                line([CGPoint(x: tip.x - d.x * 12, y: tip.y - d.y * 12), tip], black, arrow: true)
                write(name, 15, .black) { CGPoint(x: tip.x + (abs(d.y) > 0.8 ? -7 - $0.width : 0) + (d.x < -0.3 ? -$0.width : 0), y: tip.y - (abs(d.y) > 0.8 ? $0.height * 0.8 : $0.height + 4)) }
            }
            if !scene.objects.contains(where: { $0.label.visible && $0.name == "O" && !$0.hidden }) { write("O", 14, .black) { CGPoint(x: o.x - 4 - $0.width, y: o.y - 2 - $0.height * (scene.view.project(.unitX, in: size).point.y < scene.view.project(.zero, in: size).point.y ? 0.3 : 1)) } }
        }
        var asks: [LabelLayout.Request] = [], texts: [UUID: (String, Double, RGBA)] = [:]
        let context = EvalContext(variables: SpaceSolver.variables(of: scene))
        for o in scene.objects where o.label.visible && !o.hidden {
            guard let at = plan.labels[o.id].map(place) else { continue }
            let text = DynamicText.substitute(o.label.text.flatMap { $0.isEmpty ? nil : $0 } ?? o.name, context: context), color = o.label.color ?? Self.numberColor
            guard !text.isEmpty else { continue }
            if o.label.auto, o.definition.kind != .text {
                let s = measured(text, o.label.fontSize)
                var r = LabelLayout.Request(id: o.id, anchor: Vec2(at.x, at.y), size: Vec2(s.width, s.height), gap: o.definition.kind == .point ? (o.style.showDot ? look.point / k + 1 : 2) : 4)
                if o.definition.kind == .point { (r.clearance, r.margin) = (2, 2) }
                asks.append(r)
                texts[o.id] = (text, o.label.fontSize, color)
            } else {
                write(text, o.label.fontSize, color) { CGPoint(x: at.x, y: at.y - (o.definition.kind == .text ? $0.height : 0)) }
            }
        }
        for (id, at) in LabelLayout.place(asks, around: around).sorted(by: { $0.key.uuidString < $1.key.uuidString }) { if let t = texts[id] { write(t.0, t.1, t.2) { _ in CGPoint(x: at.x, y: at.y) } } }
    }

    // MARK: 标注

    /// 标注挂在图形的哪一点上
    private func anchor(_ g: Geometry) -> CGPoint? {
        switch g {
        case .point(let p), .text(let p): return screen(p)
        case .line(let l):
            if l.kind == .ray { let a = screen(l.p), d = l.direction.normalized; return CGPoint(x: a.x + d.x * 60, y: a.y + d.y * 60) }
            return screen((l.p + l.q) / 2)
        case .circle(let c, let r): return screen(c + Vec2(cos(.pi / 4), sin(.pi / 4)) * r)
        case .fill(let f): return f.loops.first.flatMap { $0.isEmpty ? nil : screen($0.reduce(.zero, +) / Double($0.count)) }
        case .polygon(let p): return p.isEmpty ? nil : screen(p.reduce(.zero, +) / Double(p.count))
        case .implicit(let f): return f.closestPoint(to: Vec2(3, 2), within: 12).map(screen)
        case .function(let f):
            // 曲线上离 (3, 2) 最近的一点，和 GeoSketch 相同
            let lo = f.isBaseGraph ? max(-6, f.isGraph ? f.tMin ?? -6 : -6) : f.tMin ?? 0, hi = f.isBaseGraph ? min(6, f.isGraph ? f.tMax ?? 6 : 6) : f.tMax ?? 1
            let near = (0...1200).compactMap { f.point(at: lo + (hi - lo) * Double($0) / 1200) }.filter { view.contains(screen($0)) }
            return near.min { ($0 - Vec2(3, 2)).lengthSquared < ($1 - Vec2(3, 2)).lengthSquared }.map(screen)
        case .angle(let a):
            let m = a.start + a.sweep / 2, r = (a.isRight ? a.radius * 0.84 : a.radius) + 6, c = screen(a.vertex)
            return CGPoint(x: c.x + r * cos(m), y: c.y + r * sin(m))
        case .conic(let c): return c.point(at: c.kind == .ellipse ? .pi / 4 : c.kind == .hyperbola ? 0.5 : 3 * c.a).map(screen)
        case .arc(let a): return screen(a.point(at: a.start + a.sweep / 2))
        case .polyline(let runs): return runs.first.flatMap { $0.isEmpty ? nil : screen($0[$0.count * 3 / 4]) }
        default: return nil
        }
    }

    /// 顶点的标注先试连着它的那些边之间最空的方向
    private func open(_ p: Vec2) -> Vec2 {
        var ways: [Vec2] = []
        func look(_ a: Vec2, _ b: Vec2) { if a.distance(to: p) < 1e-7 { ways.append(b - a) } else if b.distance(to: p) < 1e-7 { ways.append(a - b) } }
        for g in result.geometry.values {
            switch g {
            case .solid(let s): s.segments.forEach { look($0.a, $0.b) }
            case .line(let l) where l.kind != .line: look(l.p, l.q)
            default: break
            }
        }
        return LabelPlacement.freeDirection(ways)
    }

    private mutating func labels(_ objects: [GeoObject]) {
        var asks: [LabelLayout.Request] = [], texts: [UUID: (String, Double, RGBA)] = [:], order: [UUID] = []
        for o in objects where o.label.visible || o.kind == .text {
            guard ![.axes, .grid, .image, .ink, .button, .slider, .iteration].contains(o.kind), let g = result.geometry[o.id], g.isDefined, let at = anchor(g) else { continue }
            let text = DynamicText.substitute(o.labelLatex, context: context), color = o.kind == .text ? o.style.color : o.label.color ?? Self.numberColor
            guard !text.trimmedSpaces().isEmpty else { continue }
            guard o.label.auto, o.kind != .text else {
                write(text, o.label.fontSize, color) { _ in CGPoint(x: at.x + o.label.offset.x, y: at.y + o.label.offset.y) }
                continue
            }
            let s = measured(text, o.label.fontSize), radius = look.point / k * o.style.pointSize / 4
            var r = LabelLayout.Request(id: o.id, anchor: Vec2(at.x, at.y), size: Vec2(s.width, s.height), gap: o.kind == .point ? (o.style.showDot ? radius + 1 : 2) : 4)
            if o.kind == .point, o.style.showDot { r.clearance = 2 }
            if case .solidVertex = o.definition, case .point(let p) = g { r.prefer = open(p); r.margin = 2 }
            if case .angle(let a) = g { r.direction = Vec2(cos(a.start + a.sweep / 2), sin(a.start + a.sweep / 2)); r.gap = 0 }
            if case .arc(let a) = g { r.direction = Vec2(cos(a.start + a.sweep / 2), sin(a.start + a.sweep / 2)) }
            asks.append(r)
            texts[o.id] = (text, o.label.fontSize, color)
            order.append(o.id)
        }
        let places = LabelLayout.place(asks, around: around)
        for id in order { if let at = places[id], let t = texts[id] { write(t.0, t.1, t.2) { _ in CGPoint(x: at.x, y: at.y) } } }
    }
}
