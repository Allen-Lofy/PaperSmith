import CoreBase
/// 画图时垫在画布下面的栅格（EE“视图 → 栅格”）。只在屏幕上看得到，不打印、不进 PDF；格子大小按纸算，不随图放大缩小。
/// 规则见 wsd-format.md §栅格、坐标轴和参考线。
public struct FigureGrid: Codable, Hashable, Sendable {
    /// 次序和 .wsd 里的值相同
    public enum Style: Int, Codable, Sendable, CaseIterable { case none, lines, mesh, dots }
    /// 画图的视角：正视，正等测的三个面，二等测的两个面
    public enum View: Int, Codable, Sendable, CaseIterable {
        case front = 0, isoTop = 1, isoTopBack = 2, isoRight = 4, isoLeft = 8, cabinetTop = 16, cabinetSide = 32
        /// 横、竖两个方向走 1 毫米各到哪里，和 EE 2.0.8 一致
        public var axes: (x: [Double], y: [Double]) {
            switch self {
            case .front: ([1, 0], [0, 1])
            case .isoTop: ([1, 0.5], [-1, 0.5])
            case .isoTopBack: ([1, -0.5], [1, 0.5])
            case .isoRight: ([1, -0.5], [0, 1])
            case .isoLeft: ([1, 0.5], [0, 1])
            case .cabinetTop: ([1, 0], [-0.25, 0.25])
            case .cabinetSide: ([0.25, -0.25], [0, 1])
            }
        }
    }
    public static let millimeter = 72 / 25.4

    public var style: Style
    public var view: View
    /// 从图里的哪一点铺起，磅；nil 为从版心的一角铺起，和图在页面上的位置有关，见 placed(on:)
    public var origin: [Double]?
    /// origin 为 nil 时是版心的哪里：0 或 nil 左上，1 右上，2 左下，3 右下，4 正中
    public var corner: Int?
    /// EE 的参考线：横线的 y、竖线的 x，磅。本软件只保留，不画
    public var rows: [Double], columns: [Double]

    public init(style: Style = .lines, view: View = .front, origin: [Double]? = nil, rows: [Double] = [], columns: [Double] = []) {
        (self.style, self.view, self.origin, self.rows, self.columns) = (style, view, origin, rows, columns)
    }

    /// EE 新画布的样子
    public static let standard = FigureGrid()

    /// 从版心铺起的换成从图里的一点铺起。area 是版心在图里的左、上、右、下。
    public func placed(on area: [Double]) -> FigureGrid {
        guard origin == nil else { return self }
        var new = self
        (new.origin, new.corner) = ([0, 0], nil)
        let at = corner ?? 0, middle = [(area[0] + area[2]) / 2, (area[1] + area[3]) / 2]
        new.slide(at == 4 ? middle[0] : area[at & 1 == 0 ? 0 : 2], at == 4 ? middle[1] : area[at & 2 == 0 ? 1 : 3])
        return new
    }

    /// 图形整体挪动时格子跟着走，从版心铺起的不跟
    mutating func move(_ dx: Double, _ dy: Double) {
        slide(dx, dy)
        rows = rows.map { $0 + dy }
        columns = columns.map { $0 + dx }
    }

    /// 起点只记到第一条粗线以内；各种视角的粗线每 20 毫米都重复一次
    private mutating func slide(_ dx: Double, _ dy: Double) {
        guard let old = origin else { return }
        let period = 20 * Self.millimeter
        origin = [old[0] + dx, old[1] + dy].map { v -> Double in
            let r = v - (v / period).rounded(.down) * period
            return min(r, period - r) < 0.03 ? 0 : (r * 1000).rounded() / 1000
        }
    }

    /// 离 p 最近的 1 毫米格点
    public func nearest(_ p: [Double]) -> [Double] {
        let c = cell(p, 1), a = c[0].rounded(), b = c[1].rounded()
        // 斜格里逐个比较周围几个，四舍五入到的不一定最近
        var best = p, least = Double.infinity
        for i in [a - 1, a, a + 1] {
            for j in [b - 1, b, b + 1] {
                let q = point(i, j, 1), d = hypot(q[0] - p[0], q[1] - p[1])
                if d < least { (best, least) = (q, d) }
            }
        }
        return best
    }

    /// 图里的一点在格子上是第几横、第几竖，step 为一格几毫米；point 反过来
    private func cell(_ p: [Double], _ step: Double) -> [Double] {
        let o = origin ?? [0, 0], (u, v) = view.axes, k = step * Self.millimeter * (u[0] * v[1] - u[1] * v[0])
        let x = p[0] - o[0], y = p[1] - o[1]
        return [(x * v[1] - y * v[0]) / k, (u[0] * y - u[1] * x) / k]
    }

    private func point(_ i: Double, _ j: Double, _ step: Double) -> [Double] {
        let o = origin ?? [0, 0], (u, v) = view.axes, k = step * Self.millimeter
        return [o[0] + (i * u[0] + j * v[0]) * k, o[1] + (i * u[1] + j * v[1]) * k]
    }

    /// 盖住 width × height 要用到第几到第几格
    private func span(_ step: Double, _ width: Double, _ height: Double) -> [ClosedRange<Int>] {
        let corners = [[0, 0], [width, 0], [0, height], [width, height]].map { cell($0, step) }
        return [0, 1].map { i in
            let at = corners.map { $0[i] }, low = Int((at.min()! - 1e-6).rounded(.up))
            return low...max(low, Int((at.max()! + 1e-6).rounded(.down)))
        }
    }

    /// 一组平行线：方向，往 next 方向每走 step 毫米一条，粗细（屏幕点）和深浅；第 skip 的倍数条留给更深的那组画
    public struct Rule: Hashable, Sendable { public var direction: [Double], next: [Double], step: Double, width: Double, alpha: Double, skip: Int? }

    /// 放大到 zoom 倍时画哪些线。规则和 EE 2.0.8 一致，并和它的画面比较过：
    /// 小于一半不画，不到原大时间距加倍；斜的视角除了两个轴的方向，还有第三组浅一些的线。
    public func rules(zoom: Double) -> [Rule] {
        guard style != .none, zoom >= 0.5 else { return [] }
        let k = zoom < 1 ? 2.0 : 1, parts = style != .mesh ? 2 : zoom < 2 ? 5 : 10
        let major = 0x40 / 255.0, middle = 0x20 / 255.0, light = 0x13 / 255.0
        typealias Way = (direction: [Double], next: [Double])
        let across: Way = ([1, 0], [0, 1]), upright: Way = ([0, 1], [1, 0])
        let down: Way = ([1, 0.5], [0, 1]), up: Way = ([1, -0.5], [0, 1]), slant: Way = ([-1, 1], [1, 0])
        func lines(_ w: Way, _ step: Double, _ alpha: Double, skip: Int? = nil) -> Rule {
            Rule(direction: w.direction, next: w.next, step: step * k, width: alpha == major ? 1 : 0.5, alpha: alpha, skip: skip)
        }
        // 10 毫米里分成几份；每毫米一条时，第 5 条深一些
        func fine(_ w: Way, _ count: Int = parts, fifth: Double = middle) -> [Rule] {
            guard count > 1 else { return [] }
            return [lines(w, 10 / Double(count), light, skip: count == 10 ? 5 : count)] + (count == 10 ? [lines(w, 5, fifth, skip: 2)] : [])
        }
        func thick(_ w: Way) -> Rule { lines(w, 10, major) }
        func pale(_ w: Way, _ step: Double = 10) -> Rule { lines(w, step, middle) }
        switch view {
        case .front: return fine(across) + fine(upright) + [thick(across), thick(upright)]
        case .isoTop, .isoTopBack: return fine(down) + fine(up) + [pale(upright), thick(down), thick(up)]
        case .isoRight: return fine(down) + fine(up) + [pale(down), thick(upright), thick(up)]
        case .isoLeft: return fine(down) + fine(up) + [pale(up), thick(upright), thick(down)]
        case .cabinetTop: return fine(slant, parts / 2) + fine(across, fifth: major) + [pale(upright, 5), thick(slant), thick(across)]
        case .cabinetSide: return fine(slant, parts / 2) + fine(upright, fifth: major) + [pale(across, 5), thick(slant), thick(upright)]
        }
    }

    /// 网点的间距（毫米）和深浅；nil 为不画。EE 不到原大时不画点，放大后点深一些
    public func dots(zoom: Double) -> (step: Double, alpha: Double)? {
        style == .dots && zoom >= 1 ? (1, min(48 + zoom * 100 * 207 / 925, 255) / 255) : nil
    }

    /// 盖满 width × height 的格线，每条两个端点。
    public func lines(_ rule: Rule, width: Double, height: Double) -> [[[Double]]] {
        let o = origin ?? [0, 0], d = rule.direction, n = rule.next.map { $0 * rule.step * Self.millimeter }, whole = n[0] * d[1] - n[1] * d[0]
        let at = [[0, 0], [width, 0], [0, height], [width, height]].map { (($0[0] - o[0]) * d[1] - ($0[1] - o[1]) * d[0]) / whole }
        let first = Int((at.min()! - 1e-6).rounded(.up)), last = Int((at.max()! + 1e-6).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).compactMap { i in
            if let skip = rule.skip, i % skip == 0 { return nil }
            return Self.clip([o[0] + Double(i) * n[0], o[1] + Double(i) * n[1]], d, width, height)
        }
    }

    /// 盖满 width × height 的网点。正等测的点在斜格的交点上，其余视角都是方的
    public func points(every step: Double, width: Double, height: Double) -> [[Double]] {
        var grid = self
        if view == .cabinetTop || view == .cabinetSide { grid.view = .front }
        let s = grid.span(step, width, height)
        var out: [[Double]] = []
        for i in s[0] {
            for j in s[1] {
                let p = grid.point(Double(i), Double(j), step)
                if p[0] >= 0, p[0] <= width, p[1] >= 0, p[1] <= height { out.append(p) }
            }
        }
        return out
    }

    /// 过 p、方向为 d 的直线在框里的一段
    private static func clip(_ p: [Double], _ d: [Double], _ width: Double, _ height: Double) -> [[Double]]? {
        var low = -Double.infinity, high = Double.infinity
        for (i, size) in [width, height].enumerated() {
            if d[i] == 0 { if p[i] < -1e-6 || p[i] > size + 1e-6 { return nil }; continue }
            let a = -p[i] / d[i], b = (size - p[i]) / d[i]
            (low, high) = (max(low, min(a, b)), min(high, max(a, b)))
        }
        return high - low > 1e-6 ? [low, high].map { [p[0] + d[0] * $0, p[1] + d[1] * $0] } : nil
    }
}

extension FigureGrid {
    /// 画布标志：低 4 位为原点（0–4 是版心的左上、右上、左下、右下、正中，5 为自定），再 4 位为样子，第二个字节为视角，0x10000 为显示坐标轴（EE 新画布都带）
    static let standardFlags: UInt32 = 0x10010

    init(_ c: WsdCanvas) {
        let unit = WsdStyles.unitsPerPoint, o = c.gridOrigin, start = Int(c.gridFlags & 0xf)
        self.init(style: Style(rawValue: Int(c.gridFlags >> 4 & 3)) ?? .lines, view: View(rawValue: Int(c.gridFlags >> 8 & 0xff)) ?? .front,
                  origin: start == 5 ? [o.x / unit, o.y / unit] : nil, rows: c.rows.map { $0 / unit }, columns: c.columns.map { $0 / unit })
        if 1...4 ~= start { corner = start }
    }

    /// 写成画布开头的那一段，scale 为 1 磅几个单位
    func write(_ w: inout WsdWriter, scale: Double) {
        w.u32(UInt32(origin == nil ? corner ?? 0 : 5) | UInt32(style.rawValue) << 4 | UInt32(view.rawValue) << 8 | 0x10000)
        for v in origin ?? [0, 0] { w.float(v * scale) }
        w.u16(UInt16(clamping: rows.count))
        w.u16(UInt16(clamping: columns.count))
        for v in rows + columns { w.i32(Int((v * scale).rounded())) }
    }
}
