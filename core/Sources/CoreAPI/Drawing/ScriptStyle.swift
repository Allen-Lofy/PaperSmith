import CoreBase
import GeoKernel

/// 脚本画的图印在卷子上的样子，规则照 GeoSketch 的课本样式：黑线、小点、字母下标、看不见的棱用虚线、坐标轴只画需要的一段。
/// 写了颜色、线型的不动。网格、刻度、数字只有脚本里明写了才画（这里比 GeoSketch 严：照原卷重画，不该多出东西）
enum ScriptStyle {
    static func apply(to s: inout Sketch, script: String) {
        let keep = ConstructionScript.writtenAxisParts(script), filled = filledNames(script)
        let space = Solver.solve(s).space
        for i in s.objects.indices {
            let o = s.objects[i], base = Style.default(for: o.definition)
            if o.kind == .point {
                if o.label.visible, o.label.offset == LabelSpec().offset { s.objects[i].label.auto = true }
                if o.label.text == nil, let t = subscripted(o.name) { s.objects[i].label.text = t }
                if o.style.color == base.color { s.objects[i].style.color = .ink }
                if o.style.pointSize == base.pointSize { s.objects[i].style.pointSize = 2.8 }
                continue
            }
            if o.style.color == base.color { s.objects[i].style.color = .ink }
            switch o.definition {
            // 多边形只画边，写了 fill 的才涂
            case .polygon where !filled.contains(o.name): s.objects[i].style.fillOpacity = 0
            case .angleMark: if o.style.color == base.color { s.objects[i].style.fillOpacity = 0 }
            case .lineThrough(let a, let b, .segment) where o.style.dash == .solid:
                if let p = space[a], let q = space[b], p.solid == q.solid, case .solid(let spec)? = s[p.solid]?.definition, SolidBuilder.isVisible(spec, from: p.p, to: q.p) == false { s.objects[i].style.dash = .dashed }
            case .axes(var a):
                a.showGrid = a.showGrid && (keep.contains("grid") || !a.showXAxis && !a.showYAxis)
                if keep.isDisjoint(with: ["ticks", "numbers"]), a.tickStep == 0, a.showXAxis, a.showYAxis { (a.showNumbers, a.showTicks) = (false, false) }
                // 课本上 x 写在轴的下面，y 写在轴的左边；GeoSketch 画布上在另一侧
                if a.xLabelStyle.offset == .zero { a.xLabelStyle.offset = Vec2(3, -26) }
                if a.yLabelStyle.offset == .zero { a.yLabelStyle.offset = Vec2(-27, 0) }
                s.objects[i].definition = .axes(a)
            default: break
            }
        }
        turnAngles(&s)
    }

    /// 脚本里写了 fill 的对象
    private static func filledNames(_ script: String) -> Set<String> {
        var out = Set<String>()
        for line in script.pieces(between: "\n") {
            guard let equal = line.firstIndex(of: "="), let open = line.lastIndex(of: "["), open > equal else { continue }
            let attributes = line[open...].dropFirst().split(whereSeparator: { ",] ".contains($0) })
            if attributes.contains(where: { $0.hasPrefix("fill=") || $0 == "fill" }) { out.insert(String(line[..<equal]).trimmedSpaces()) }
        }
        return out
    }

    /// F1 → F_1，A12′ → A_{12}′
    private static func subscripted(_ name: String) -> String? {
        guard let f = name.first, f.isASCII, f.isLetter else { return nil }
        let digits = name.dropFirst().prefix { $0.isASCII && $0.isNumber }, rest = name.dropFirst(1 + digits.count)
        guard !digits.isEmpty, rest.allSatisfy({ $0 == "'" || $0 == "′" }) else { return nil }
        return "\(f)_" + (digits.count == 1 ? "\(digits)" : "{\(digits)}") + rest
    }

    /// 两条边的次序写反了会画成大于 180° 的角，换过来
    private static func turnAngles(_ s: inout Sketch) {
        guard s.objects.contains(where: { $0.kind == .angle }) else { return }
        let g = Solver.solve(s).geometry
        for i in s.objects.indices {
            guard case .angleMark(let a, let v, let c, let r) = s.objects[i].definition, let p = g[a]?.asPoint, let q = g[v]?.asPoint, let t = g[c]?.asPoint else { continue }
            if (p - q).cross(t - q) < -1e-9 { s.objects[i].definition = .angleMark(a: c, vertex: v, c: a, radius: r) }
        }
    }

    /// 函数图象占的地方。往上冲的（渐近线、指数）只算主要的一段，两头各去掉二十分之一的点看高度，再各放宽一倍
    private static func covered(_ f: FunctionGeom, _ a: Double, _ b: Double) -> [Vec2] {
        let points = (0...240).compactMap { f.point(at: a + (b - a) * Double($0) / 240) }.filter { $0.x.isFinite && $0.y.isFinite }, ys = points.map(\.y).sorted()
        guard let first = ys.first, let last = ys.last else { return [] }
        let lo = ys[ys.count / 20], hi = ys[ys.count - 1 - ys.count / 20], room = hi - lo
        guard last - first > room * 3 else { return points }
        return points.filter { $0.y >= lo - room && $0.y <= hi + room }
    }

    /// 看得见的内容占多大；有一直画到边上的东西（没写范围的函数、抛物线、直线）时 isEndless
    private static func extent(_ s: Sketch) -> (lo: Vec2, hi: Vec2, isEndless: Bool)? {
        let geo = Solver.solve(s).geometry
        var lo = Vec2(.infinity, .infinity), hi = Vec2(-.infinity, -.infinity), isEndless = false
        func add(_ p: Vec2) { guard p.x.isFinite, p.y.isFinite else { return }; lo = Vec2(min(lo.x, p.x), min(lo.y, p.y)); hi = Vec2(max(hi.x, p.x), max(hi.y, p.y)) }
        func visit(_ g: Geometry) {
            switch g {
            case .point(let p), .text(let p): add(p)
            case .circle(let c, let r): add(c - Vec2(r, r)); add(c + Vec2(r, r))
            case .polygon(let p), .ink(let p): p.forEach(add)
            case .fill(let f): f.loops.forEach { $0.forEach(add) }
            case .line(let l): add(l.p); if l.kind.isFinite { add(l.q) } else { isEndless = true }
            case .arc(let a): for i in 0...24 { add(a.point(at: a.start + a.sweep * Double(i) / 24)) }
            case .polyline(let runs): PolylineExtent.core(runs).forEach(add)
            case .conic(let k): if k.kind == .ellipse { k.samples(in: .zero, .zero, count: 72).forEach { $0.forEach(add) } } else { add(k.center); k.foci.forEach(add); isEndless = true }
            case .function(let f): if let a = f.tMin, let b = f.tMax, b > a { covered(f, a, b).forEach(add) } else { isEndless = true }
            case .solid(let s): (s.outlinePoints + s.fill).forEach(add)
            case .sequence(let q): for t in q.terms { add(Vec2(Double(t.n), t.value)) }
            case .iterationCopies(let g): for c in g.visibleCopies { for item in c.items { visit(item.geometry) } }
            case .implicit: isEndless = true
            default: break
            }
        }
        for o in s.objects where !o.hidden { if case .axisLine = o.definition { continue }; if let g = geo[o.id] { visit(g) } }
        return lo.x.isFinite ? (lo, hi, isEndless) : nil
    }

    private static func axes(_ s: Sketch) -> (index: Int, spec: AxesSpec)? {
        for (i, o) in s.objects.enumerated() where !o.hidden { if case .axes(let a) = o.definition, !a.polar { return (i, a) } }
        return nil
    }

    /// 没写范围的坐标轴缩到刚好够用；画面也照内容来定，一直画到边上的线只伸出去一点。
    /// 几张图是一组时（选择题的选项），坐标轴取同样的范围，写了范围的也放宽到一样。返回几张图的原点能不能对齐
    static func fit(_ all: inout [Sketch]) -> Bool {
        let extents = all.map { extent($0) }, boards = all.map { axes($0) }
        guard all.count > 1, boards.allSatisfy({ $0 != nil }), extents.allSatisfy({ $0.map { !$0.isEndless } ?? false }) else {
            for i in all.indices { fit(&all[i], extents[i]) }
            return all.count > 1 && boards.allSatisfy { $0 != nil }
        }
        // 先各自取刚好够用的范围，再取最大的
        for i in all.indices { fit(&all[i], extents[i]) }
        let specs = all.compactMap { axes($0)?.spec }
        let x = (specs.map(\.xMin).min()!, specs.map(\.xMax).max()!), y = (specs.map(\.yMin).min()!, specs.map(\.yMax).max()!)
        for i in all.indices {
            guard let (at, spec) = axes(all[i]) else { continue }
            var a = spec
            (a.xFinite, a.yFinite, a.xMin, a.xMax, a.yMin, a.yMax) = (true, true, x.0, x.1, y.0, y.1)
            all[i].objects[at].definition = .axes(a)
        }
        return true
    }

    private static func fit(_ s: inout Sketch, _ extent: (lo: Vec2, hi: Vec2, isEndless: Bool)?) {
        guard let e = extent, !(e.hi == e.lo) || !e.isEndless else { return }
        let size = max(e.hi.x - e.lo.x, e.hi.y - e.lo.y)
        guard size > 1e-6, size.isFinite else { return }
        if !e.isEndless, let (i, spec) = axes(s) {
            var a = spec
            let m = 0.12 * size
            if !a.xFinite { (a.xFinite, a.xMin, a.xMax) = (true, min(e.lo.x, 0) - m, max(e.hi.x, 0) + m * 1.4) }
            if !a.yFinite { (a.yFinite, a.yMin, a.yMax) = (true, min(e.lo.y, 0) - m, max(e.hi.y, 0) + m * 1.4) }
            // 写了范围但箭头快压到图上的，伸出去一点
            if a.showArrows { (a.xMax, a.yMax) = (max(a.xMax, e.hi.x + m), max(a.yMax, e.hi.y + m)) }
            s.objects[i].definition = .axes(a)
        }
        // 内容很少的函数图（只有一两个点）还按原来的画面，免得放得太大
        if e.isEndless, s.objects.contains(where: { $0.kind == .axes }) { return }
        let w = max(e.hi.x - e.lo.x, size * 0.3) * 1.3, h = max(e.hi.y - e.lo.y, size * 0.3) * 1.3
        s.view = ViewState(center: (e.lo + e.hi) / 2, scale: max(min(720 / w, 480 / h), 1))
    }
}
