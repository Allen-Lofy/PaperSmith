import CoreBase
/// 部件：弹簧、数轴、连接线、尺寸、化学键这类由几个点和几个参数算出来的一组图形。
/// 图里放的是算好的线条和文字，和普通图形一样画、一样存；这里记下点和参数，以后还能接着改。
/// 简图、刻度、化学键的画法和 .wsd 里的同一种图形共用（WsdMarks）；连接线、尺寸的画法是自定规则，字和线的距离照 EE。
public struct Part: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case zigzag, coil, wire, ground, light, radiate, rings, mesh, star, halfEllipse, person
        case axis, ruler, arcRuler
        case connector
        case linear, aligned, angle, diameter, radius, leader, brace
        case bond
    }
    /// 连接线的一头接在哪一组上：组号，外框上 16 个点里的第几个（从左上角起顺时针）
    public struct End: Codable, Hashable, Sendable {
        public var group: Int, index: Int
        public init(group: Int, index: Int) { (self.group, self.index) = (group, index) }
    }
    public var kind: Kind
    /// 依次点下的点，以所在组的原点为 0
    public var points: [[Double]]
    /// 参数，长度的单位是毫米；有哪些、叫什么见 parts.json
    public var values: [String: Double]
    /// 尺寸上写的字，空的时候写量出来的大小
    public var text = ""
    public var color = "#1A1A1A", width = 0.57, dash: [Double]?
    /// 尺寸和刻度的字号
    public var size = 9.5
    public var ends: [End?]?

    public init(kind: Kind, points: [[Double]] = [], values: [String: Double] = [:]) { (self.kind, self.points, self.values) = (kind, points, values) }

    /// 要点几个点
    public var pointCount: Int {
        switch kind {
        case .angle: 4
        case .linear, .aligned, .diameter, .radius, .brace, .arcRuler: 3
        default: 2
        }
    }
    /// 可以转成任意方向。其余的总是横平竖直，转了就成普通图形
    public var canTurn: Bool { ![.mesh, .halfEllipse, .person, .axis, .ruler, .linear].contains(kind) }
    /// 哪一边是反面，翻过来时两头要对调
    private var hasSide: Bool { [.ground, .wire, .coil, .bond].contains(kind) }
    public mutating func apply(_ change: ([Double]) -> [Double], isFlipped: Bool) {
        points = points.map(change)
        if isFlipped, hasSide { points.reverse() }
    }

    private func value(_ key: String, _ usual: Double = 0) -> Double { let v = values[key] ?? usual; return v.isFinite ? v : usual }
    private func count(_ key: String, _ usual: Int, _ range: ClosedRange<Int>) -> Int { min(max(Int(min(max(value(key, Double(usual)), -1e6), 1e6).rounded()), range.lowerBound), range.upperBound) }
    private func has(_ key: String) -> Bool { value(key) != 0 }

    // MARK: 画

    /// 算出图形。scale 是 1 个单位多少磅，typeset 把字排成一段；点不够或者太近时为空
    public func elements(scale: Double = 1, typeset: @escaping (String, Double) -> Paragraph) -> [Figure.Element] {
        let p = points.map { [$0[0] * scale, $0[1] * scale] }
        guard p.count >= pointCount, p.joined().allSatisfy({ $0.isFinite && abs($0) < 1e6 }) else { return [] }
        var pen = Pen(part: self, mm: Self.mm * scale, typeset: typeset)
        switch kind {
        case .connector: connect(p, &pen)
        case .linear, .aligned, .angle, .diameter, .radius, .leader, .brace: measure(p, scale, &pen)
        case .star:
            let n = count("count", 5, 3...60), inner = min(max(value("inner", 38), 5), 100) / 100
            pen.shape(.polygon, (0..<2 * n).map { i in let c = p[0], v = FigureTransform.rotate(Double(i) * 180 / Double(n), around: c)(p[1]), k = i % 2 == 0 ? 1 : inner; return [c[0] + (v[0] - c[0]) * k, c[1] + (v[1] - c[1]) * k] })
        default: marks(p, &pen)
        }
        return pen.out
    }

    /// 和 .wsd 里同一种图形的线段
    private func marks(_ p: [[Double]], _ pen: inout Pen) {
        let unit = WsdStyles.unitsPerPoint, mm = pen.mm * unit
        var q = p.map { WsdPoint(x: $0[0] * unit, y: $0[1] * unit) }
        let length = hypot(q[1].x - q[0].x, q[1].y - q[0].y)
        guard length > 40 else { return }
        var segments: [WsdSegment] = []
        func add(_ kind: UInt16, _ points: [WsdPoint], _ numbers: [Double], _ flag: Int = 0) { segments.append(.init(kind: kind, points: points, numbers: numbers, flag: UInt16(flag))) }
        /// 刻度的位置和粗细，低两位是哪一边，后两位是细刻度
        let ticks = count("side", 1, 0...3) | count("detail", 0, 0...3) << 2, tick = value("tick", 1.5) * mm
        switch kind {
        case .zigzag: add(0x410b, q, [value("height", 2) * mm, value("lead", 3) * mm, Double(count("count", 8, 1...200))])
        case .coil: add(0x410c, q, [value("height", 2) * mm, value("lead", 3) * mm, Double(count("count", 8, 1...200))])
        case .wire: add(0x410d, q, [max(value("height", 1.5) * mm, 40), value("lead", 3) * mm])
        case .ground: add(0x6005, q, [max(value("height", 1.5) * mm, length / 1000, 40)])
        case .light: add(0x5004, q, [], count("count", 1, 0...60) | (has("every") ? 0x80 : 0))
        case .radiate: add(0x5005, [q[0]], [length * min(max(value("inner", 50), 0), 95) / 100, 0, 0, Double(count("count", 12, 1...200)), length])
        case .rings: add(0x6003, [q[0]], [length, 0, 0, max(value("gap", 2) * mm, length / 100), length * min(max(value("inner", 0), 0), 100) / 100])
        case .mesh: add(0x6002, q, [], count("rows", 4, 1...100) << 8 | count("columns", 4, 1...100))
        case .halfEllipse: add(0x4a8a, q, [])
        case .person:
            // 点脚和头顶，胯在身高的 1200/2600 处
            let tall = abs(q[1].y - q[0].y), foot = max(q[0].y, q[1].y), pose = Self.poses[count("pose", 0, 0...(Self.poses.count - 1))]
            guard tall > 200 else { return }
            add(0x600e, [WsdPoint(x: q[0].x, y: foot - tall * 1200 / 2600)], [Double(count("bend", 0, 0...3) << 24), tall] + pose.map { $0 * .pi / 180 } + Self.limbs)
        case .axis, .ruler:
            let y = q[0].y, big = max(value("big", 10) * mm, 100)
            q = [q[0], q[1]].sorted { $0.x < $1.x }
            guard q[1].x - q[0].x > 100 else { return }
            // 大格数从左端算起，超出右端时落在最后一格上
            let origin = q[0].x + (kind == .axis ? min(Double(count("zero", 2, 0...1000)), ((q[1].x - q[0].x) / big).rounded(.down)) * big : 0)
            let ends = WsdPoint(x: q[0].x, y: q[1].x), o = WsdPoint(x: origin, y: y)
            if kind == .axis { add(0x5002, [o, ends], [tick, big / 10], ticks) } else {
                pen.path([[[q[0].x / unit, y / unit], [q[1].x / unit, y / unit]]], [])
                add(0x6007, [o, ends], [tick, big / 10], ticks)
            }
            if has("numbers") {
                // 数字写在刻度的另一边
                let below = 0.5 * size * unit + (count("side", 1, 0...3) & 2 != 0 ? tick : 0)
                add(0x600a, [WsdPoint(x: origin, y: y + below), kind == .axis ? WsdPoint(x: q[0].x + 2000, y: q[1].x - 2000) : ends], [0, big / 10, value("first") * 100, value("step", 1) * 100])
            }
        case .arcRuler:
            add(0x6009, q, [tick, max(value("big", 10), 0.5)], ticks)
            // 有刻度时记录里不带弧线，另画一条
            if ticks & 3 != 0 { add(0x6009, q, [0, 360]) }
        case .bond:
            let u = WsdPoint(x: (q[1].x - q[0].x) / length, y: (q[1].y - q[0].y) / length)
            // 两头写了元素的，键缩短一些
            let a = min(max(value("trimA"), 0) * unit, length * 0.45), b = min(max(value("trimB"), 0) * unit, length * 0.45)
            add(0x6010, [WsdPoint(x: q[0].x + u.x * a, y: q[0].y + u.y * a), WsdPoint(x: q[1].x - u.x * b, y: q[1].y - u.y * b)], [max(value("thick", 0.12) * mm, 4)], count("form", 0, 0...17) | (has("back") ? 0x20 : 0))
        default: return
        }
        func at(_ q: WsdPoint) -> [Double] { [q.x / unit, q.y / unit] }
        for segment in segments {
            guard let m = WsdMarks(segment) else { continue }
            // 楔形键、粗键涂实
            let solid = kind == .bond ? m.lines.filter { $0.count > 3 && $0.first == $0.last } : []
            for area in solid { pen.fill(area.dropLast().map(at)) }
            pen.path(m.lines.filter { !solid.contains($0) }.map { $0.map(at) }, m.curves.map { $0.map(at) }, isDashed: kind == .halfEllipse)
            pen.path([], m.solids.map { $0.map(at) })
            for d in m.dots { let c = at(d.at); pen.dot(c, d.radius / unit) }
            let isPlain = kind == .radiate && !has("arrow")
            if isPlain { pen.path(m.arrows.map { $0.map(at) }, []) } else { for a in m.arrows { pen.arrow(at(a[0]), at(a[1])) } }
            for l in m.labels { pen.text(l.text, at: at(l.at), pin: [0.5, 0.5]) }
        }
    }

    /// 火柴人各节的长短，和依次相对上一节的转角（度，自定的几个姿势）：
    /// 腰、肩、头，左臂两节，右臂两节，左腿两节，右腿两节，两只脚
    private static let limbs: [Double] = [400, 450, 450, 450, 420, 450, 420, 600, 600, 600, 600, 200, 200]
    public static let poseTitles = ["站立", "行走", "奔跑", "举手"]
    private static let poses: [[Double]] = [
        [0, 0, 0, 170, 0, -170, 0, 175, 0, -175, 0, -85, -95],
        [3, 0, 0, 155, -20, -155, -25, 155, 10, -155, 10, -80, -85],
        [12, 5, 0, 125, -85, -140, -80, 105, 60, -140, 60, -85, -85],
        [0, 0, 0, 30, -10, -170, 0, 175, 0, -175, 0, -85, -95],
    ]

    // MARK: 连接线

    /// 组的外框上 16 个连接点：四角和每边三个，从左上角起顺时针
    public static func ports(of b: [Double]) -> [[Double]] {
        let (w, h) = ((b[2] - b[0]) / 4, (b[3] - b[1]) / 4), n = [0.0, 1, 2, 3]
        return n.map { [b[0] + $0 * w, b[1]] } + n.map { [b[2], b[1] + $0 * h] } + n.map { [b[2] - $0 * w, b[3]] } + n.map { [b[0], b[3] - $0 * h] }
    }
    /// 从连接点往外走的方向；角上按横着走
    private func way(_ i: Int) -> [Double]? {
        guard let ends, ends.indices.contains(i), let end = ends[i] else { return nil }
        switch end.index { case 1...3: return [0, -1]; case 4...8: return [1, 0]; case 9...11: return [0, 1]; default: return [-1, 0] }
    }
    private func connect(_ p: [[Double]], _ pen: inout Pen) {
        let (a, b) = (p[0], p[1]), d = [b[0] - a[0], b[1] - a[1]], long = hypot(d[0], d[1])
        guard long > 0.5 else { return }
        let wide = abs(d[0]) >= abs(d[1]), (u, v) = (way(0), way(1)), isFlat = (u.map { $0[0] != 0 } ?? wide, v.map { $0[0] != 0 } ?? wide)
        let heads = (has("startArrow"), has("endArrow"))
        switch count("form", 0, 0...2) {
        case 1:
            let k = min(max(value("bend", 50), 0), 100) / 100, x = a[0] + d[0] * k, y = a[1] + d[1] * k
            let line: [[Double]] = switch isFlat {
            case (true, true): [a, [x, a[1]], [x, b[1]], b]
            case (false, false): [a, [a[0], y], [b[0], y], b]
            case (true, false): [a, [b[0], a[1]], b]
            default: [a, [a[0], b[1]], b]
            }
            // 正好对齐时中间的折点重在一起
            var clean = [a]
            for q in line.dropFirst() where hypot(q[0] - clean.last![0], q[1] - clean.last![1]) > 0.05 { clean.append(q) }
            pen.stroke(clean, start: heads.0, end: heads.1)
        case 2:
            let r = long * 0.4, s = u ?? (wide ? [d[0] < 0 ? -1 : 1, 0] : [0, d[1] < 0 ? -1 : 1]), t = v ?? s.map { -$0 }
            pen.curve([a, [a[0] + s[0] * r, a[1] + s[1] * r], [b[0] + t[0] * r, b[1] + t[1] * r], b], start: heads.0, end: heads.1)
        default: pen.stroke([a, b], start: heads.0, end: heads.1)
        }
    }

    // MARK: 尺寸

    /// 尺寸线离标注点 0.63 毫米开始，越过标注线 1.25 毫米，都照 EE 的默认样式
    private static let mm = 72 / 25.4
    private static let gap = 0.63 * Self.mm, over = 1.25 * Self.mm

    /// 量出来的大小写成字。unit 是一个图上单位，factor 是图上 1 毫米代表多少
    private func shown(_ points: Double, _ scale: Double, _ head: String = "") -> String {
        guard text.isEmpty else { return text }
        return head + Self.number(points / scale / Self.mm * value("factor", 1), count("digits", 0, 0...4))
    }
    private static func number(_ v: Double, _ digits: Int) -> String {
        var s = Substring(fixedText(v, digits))
        if s.contains(".") { while s.hasSuffix("0") { s.removeLast() }; if s.hasSuffix(".") { s.removeLast() } }
        return String(s)
    }

    private func measure(_ p: [[Double]], _ scale: Double, _ pen: inout Pen) {
        func add(_ a: [Double], _ d: [Double], _ k: Double) -> [Double] { [a[0] + d[0] * k, a[1] + d[1] * k] }
        func away(_ a: [Double], _ b: [Double]) -> Double { hypot(b[0] - a[0], b[1] - a[1]) }
        func unit(_ a: [Double], _ b: [Double]) -> [Double] { let r = max(away(a, b), 1e-9); return [(b[0] - a[0]) / r, (b[1] - a[1]) / r] }
        let (a, b) = (p[0], p[1])
        guard away(a, b) > 0.5 else { return }
        /// 两头有箭头的标注线，太短时箭头从外面指进来
        func span(_ from: [Double], _ to: [Double]) {
            let u = unit(from, to), room = away(from, to)
            if room > 2.6 * pen.headLength { return pen.stroke([from, to], start: true, end: true) }
            pen.path([[from, to]], [])
            for (tip, k) in [(from, -1.0), (to, 1.0)] { pen.stroke([add(tip, u, k * 2 * pen.headLength), tip], end: true) }
        }
        switch kind {
        case .linear, .aligned:
            let c = p[2]
            var u = unit(a, b)
            if kind == .linear {
                // 光标在上下方标横的，在左右边标竖的
                let outX = max(min(a[0], b[0]) - c[0], c[0] - max(a[0], b[0])), outY = max(min(a[1], b[1]) - c[1], c[1] - max(a[1], b[1]))
                u = outY >= outX ? [1, 0] : [0, 1]
            }
            let n = [-u[1], u[0]]
            func level(_ q: [Double]) -> Double { q[0] * n[0] + q[1] * n[1] }
            let base = level(c), from = add(a, n, base - level(a)), to = add(b, n, base - level(b)), long = away(from, to)
            guard long > 0.5 else { return }
            for (q, end) in [(a, from), (b, to)] where away(q, end) > Self.gap { let v = unit(q, end); pen.path([[add(q, v, Self.gap), add(end, v, Self.over)]], []) }
            span(from, to)
            // 字写在标注线上方，竖着的写在左边
            pen.text(shown(long, scale), beside: [(from[0] + to[0]) / 2, (from[1] + to[1]) / 2], along: unit(from, to))
        case .angle:
            let r = away(a, p[3])
            guard away(a, p[2]) > 0.5, r > 1 else { return }
            func turn(_ q: [Double]) -> Double { atan2(q[1] - a[1], q[0] - a[0]) }
            func around(_ x: Double) -> Double { let v = x.truncatingRemainder(dividingBy: 2 * .pi); return v < 0 ? v + 2 * .pi : v }
            var (start, sweep) = (turn(b), around(turn(p[2]) - turn(b)))
            // 标光标所在的那一边
            if around(turn(p[3]) - start) > sweep { (start, sweep) = (turn(p[2]), 2 * .pi - sweep) }
            func at(_ t: Double) -> [Double] { [a[0] + r * cos(t), a[1] + r * sin(t)] }
            for q in [b, p[2]] where away(a, q) + Self.gap < r { let v = unit(a, q); pen.path([[add(q, v, Self.gap), add(a, v, r + Self.over)]], []) }
            let n = max(Int((sweep / (.pi / 2)).rounded(.up)), 1), step = sweep / Double(n), k = 4.0 / 3 * tan(step / 4) * r
            pen.curve([at(start)] + (0..<n).flatMap { i -> [[Double]] in
                let s = start + Double(i) * step, e = s + step, (f, g) = (at(s), at(e))
                return [[f[0] - k * sin(s), f[1] + k * cos(s)], [g[0] + k * sin(e), g[1] - k * cos(e)], g]
            }, start: sweep * r > 2.6 * pen.headLength, end: sweep * r > 2.6 * pen.headLength)
            let m = start + sweep / 2
            pen.text(text.isEmpty ? "$" + Self.number(sweep * 180 / .pi, count("digits", 0, 0...4)) + "^{\\circ}$" : text, from: at(m), toward: [cos(m), sin(m)])
        case .diameter, .radius:
            // 圆心、圆上一点，文字放在第三点对着的地方
            let u = unit(a, b), r = away(a, b), t = (p[2][0] - a[0]) * u[0] + (p[2][1] - a[1]) * u[1], isWhole = kind == .diameter
            pen.stroke([isWhole ? add(a, u, -r) : a, b], start: isWhole, end: true)
            if t > r { pen.path([[b, add(a, u, t)]], []) } else if t < (isWhole ? -r : 0) { pen.path([[add(a, u, isWhole ? -r : 0), add(a, u, t)]], []) }
            pen.text(shown(isWhole ? 2 * r : r, scale, isWhole ? "∅" : "$R$"), beside: add(a, u, t), along: u)
        case .leader:
            // 箭头指着第一点，第二点往外是放字的横线
            let box = pen.size(of: text.isEmpty ? "说明" : text), side: Double = b[0] < a[0] ? -1 : 1, far = [b[0] + side * (box[0] + 2), b[1]]
            pen.stroke([a, b, far], start: true)
            pen.text(text.isEmpty ? "说明" : text, beside: [(b[0] + far[0]) / 2, b[1]], along: [1, 0])
        default:
            // 括号：高是第三点离两端连线多远
            let u = unit(a, b), long = away(a, b), n = [-u[1], u[0]], reach = (p[2][0] - a[0]) * n[0] + (p[2][1] - a[1]) * n[1]
            guard abs(reach) > 0.5 else { return }
            // 太高了不好看，最高到长的四分之一
            let h = min(abs(reach), long / 4) * (reach < 0 ? -1 : 1)
            func at(_ x: Double, _ y: Double) -> [Double] { [a[0] + u[0] * x + n[0] * y, a[1] + u[1] * x + n[1] * y] }
            let s = min(abs(h) / 2, long / 4), m = long / 2
            func flat(_ x: Double, _ z: Double) -> [[Double]] { [at(x + (z - x) / 3, h / 2), at(x + (z - x) * 2 / 3, h / 2), at(z, h / 2)] }
            pen.curve([at(0, 0), at(0, h * 0.28), at(s * 0.45, h / 2), at(s, h / 2)] + flat(s, m - s) + [at(m - s * 0.45, h / 2), at(m, h * 0.72), at(m, h)]
                + [at(m, h * 0.72), at(m + s * 0.45, h / 2), at(m + s, h / 2)] + flat(m + s, long - s) + [at(long - s * 0.45, h / 2), at(long, h * 0.28), at(long, 0)])
            pen.text(shown(long, scale), from: at(m, h), toward: h > 0 ? n : n.map { -$0 })
        }
    }

    // MARK: 笔

    private struct Pen {
        let part: Part, mm: Double, typeset: (String, Double) -> Paragraph
        var out: [Figure.Element] = []
        init(part: Part, mm: Double, typeset: @escaping (String, Double) -> Paragraph) { (self.part, self.mm, self.typeset) = (part, mm, typeset) }

        /// 箭头的长和半宽随线宽变，和 .wsd 的标注一样
        var headLength: Double { 11.5 * part.width }
        private var headHalf: Double { 2.65 * part.width }

        private func write(_ p: [Double]) -> String { fixedText(p[0], 3) + " " + fixedText(p[1], 3) }
        private mutating func add(_ shape: Figure.Shape, isSolid: Bool = false) {
            var s = shape
            (s.color, s.width) = (part.color, s.width ?? part.width)
            if !isSolid { s.dash = s.dash ?? part.dash }
            out.append(.shape(s))
        }
        mutating func shape(_ kind: Figure.Shape.Kind, _ points: [[Double]]) { add(.init(kind: kind, points: points)) }
        /// 几条折线、几条三次曲线合成一个图形
        mutating func path(_ lines: [[[Double]]], _ curves: [[[Double]]], isDashed: Bool = false) {
            let text = lines.map { "M " + $0.map(write).joined(separator: " L ") } + curves.map { c in
                "M " + write(c[0]) + stride(from: 1, to: c.count - 2, by: 3).map { i in " C " + c[i...(i + 2)].map(write).joined(separator: " ") }.joined()
            }
            guard !text.isEmpty else { return }
            var s = Figure.Shape(kind: .path, path: text.joined(separator: " "))
            if isDashed { s.dash = part.dash ?? [4, 3] }
            add(s)
        }
        mutating func fill(_ p: [[Double]]) { add(.init(kind: .polygon, points: p, fill: part.color), isSolid: true) }
        mutating func dot(_ c: [Double], _ r: Double) { add(.init(kind: .circle, points: [c], radius: r, width: 0, fill: part.color), isSolid: true) }
        mutating func arrow(_ a: [Double], _ b: [Double]) { add(.init(kind: .arrow, points: [a, b])) }

        private mutating func head(_ tip: [Double], from: [Double]) {
            let d = max(hypot(tip[0] - from[0], tip[1] - from[1]), 1e-9), u = [(tip[0] - from[0]) / d, (tip[1] - from[1]) / d]
            let back = [tip[0] - u[0] * headLength, tip[1] - u[1] * headLength]
            add(.init(kind: .polygon, points: [tip, [back[0] - u[1] * headHalf, back[1] + u[0] * headHalf], [back[0] + u[1] * headHalf, back[1] - u[0] * headHalf]], width: 0, fill: part.color), isSolid: true)
        }
        /// 线只画到箭头里面一点，免得盖住尖
        private func trimmed(_ a: [Double], _ b: [Double]) -> [Double] {
            let d = hypot(b[0] - a[0], b[1] - a[1]), k = min(0.946 * headLength / max(d, 1e-9), 1)
            return [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k]
        }
        mutating func stroke(_ points: [[Double]], start: Bool = false, end: Bool = false) {
            guard points.count > 1 else { return }
            var p = points
            let last = p.count - 1
            if start { p[0] = trimmed(points[0], points[1]) }
            if end { p[last] = trimmed(points[last], points[last - 1]) }
            path([p], [])
            if start { head(points[0], from: points[1]) }
            if end { head(points[last], from: points[last - 1]) }
        }
        /// 起点，然后每段三个点
        mutating func curve(_ points: [[Double]], start: Bool = false, end: Bool = false) {
            guard points.count > 3 else { return }
            /// 箭头朝着离尖一个箭头长的那一点，弯得厉害时也贴着线
            func inside(_ q: [[Double]]) -> [Double] {
                func at(_ t: Double) -> [Double] { (0...1).map { i in let s = 1 - t; return s * s * s * q[0][i] + 3 * s * s * t * q[1][i] + 3 * s * t * t * q[2][i] + t * t * t * q[3][i] } }
                return (1...40).lazy.map { at(Double($0) / 40) }.first { hypot($0[0] - q[0][0], $0[1] - q[0][1]) >= headLength } ?? q[3]
            }
            var p = points
            let n = p.count - 1, (a, b) = (inside(Array(points.prefix(4))), inside(Array(points.suffix(4).reversed())))
            if start { p[0] = trimmed(points[0], a) }
            if end { p[n] = trimmed(points[n], b) }
            path([], [p])
            if start { head(points[0], from: a) }
            if end { head(points[n], from: b) }
        }

        func size(of text: String) -> [Double] { Figure.halfSize(of: [typeset(text, part.size)]).map { $0 * 2 } }
        mutating func text(_ s: String, at p: [Double], pin: [Double], transform: [Double]? = nil) {
            var line = typeset(s, part.size)
            line.style.color = part.color
            out.append(.text(.init(frame: p, paragraphs: [line], pin: pin, transform: transform)))
        }
        /// 写在线的旁边，和线同一个方向，总是能从左或从下往上读。离线多远照 EE
        mutating func text(_ s: String, beside p: [Double], along u: [Double]) {
            let v = u[0] < -1e-6 || abs(u[0]) <= 1e-6 && u[1] > 0 ? [-u[0], -u[1]] : u, away = 0.5 * part.size + max(size(of: s)[1] - 1.4 * part.size, 0) / 2
            text(s, at: [p[0] + v[1] * away, p[1] - v[0] * away], pin: [0.5, 0.5], transform: abs(v[1]) < 1e-6 ? nil : [v[0], v[1], -v[1], v[0]])
        }
        /// 平着写在一点的外面，朝 u 的方向让开
        mutating func text(_ s: String, from p: [Double], toward u: [Double]) {
            let half = size(of: s).map { $0 / 2 }, k = abs(u[0]) * half[0] + abs(u[1]) * (0.35 * part.size + max(half[1] - 0.7 * part.size, 0)) + 1.5
            text(s, at: [p[0] + u[0] * k, p[1] + u[1] * k], pin: [0.5, 0.5])
        }
    }
}
