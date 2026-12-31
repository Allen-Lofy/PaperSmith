/// 图形的轨迹：直线、二次和三次曲线。各系统用同一份，画的时候再换成系统自己的
public final class DrawPath {
    public enum Step { case move(CGPoint), line(CGPoint), quad(CGPoint, CGPoint), curve(CGPoint, CGPoint, CGPoint), close }
    public private(set) var steps: [Step] = []
    public private(set) var currentPoint = CGPoint.zero
    private var start = CGPoint.zero

    public init() {}
    public init(rect: CGRect) { addRect(rect) }
    public init(ellipseIn rect: CGRect) { addEllipse(in: rect) }
    public init(roundedRect rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat) { addRoundedRect(in: rect, cornerWidth: cornerWidth, cornerHeight: cornerHeight) }

    public var isEmpty: Bool { steps.isEmpty }

    private func add(_ step: Step, to p: CGPoint) { steps.append(step); currentPoint = p }
    public func move(to p: CGPoint, transform t: CGAffineTransform = .identity) { let p = p.applying(t); add(.move(p), to: p); start = p }
    public func addLine(to p: CGPoint, transform t: CGAffineTransform = .identity) { let p = p.applying(t); add(.line(p), to: p) }
    public func addQuadCurve(to p: CGPoint, control: CGPoint, transform t: CGAffineTransform = .identity) { let p = p.applying(t); add(.quad(control.applying(t), p), to: p) }
    public func addCurve(to p: CGPoint, control1: CGPoint, control2: CGPoint, transform t: CGAffineTransform = .identity) {
        let p = p.applying(t)
        add(.curve(control1.applying(t), control2.applying(t), p), to: p)
    }
    public func closeSubpath() { guard !steps.isEmpty else { return }; add(.close, to: start) }

    public func addLines(between points: [CGPoint]) {
        guard let first = points.first else { return }
        move(to: first)
        for p in points.dropFirst() { addLine(to: p) }
    }
    public func addRect(_ r: CGRect) {
        let r = r.standardized
        move(to: CGPoint(x: r.minX, y: r.minY))
        for p in [CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)] { addLine(to: p) }
        closeSubpath()
    }
    /// 四段曲线拼一圈时控制点的长度
    private static let round: CGFloat = 0.5522847498307936
    public func addEllipse(in r: CGRect) {
        let r = r.standardized, x = r.midX, y = r.midY, w = r.width / 2, h = r.height / 2, k = Self.round
        move(to: CGPoint(x: x + w, y: y))
        for (p, a, b) in [((0, 1), (1, k), (k, 1)), ((-1, 0), (-k, 1), (-1, k)), ((0, -1), (-1, -k), (-k, -1)), ((1, 0), (k, -1), (1, -k))] as [((CGFloat, CGFloat), (CGFloat, CGFloat), (CGFloat, CGFloat))] {
            addCurve(to: CGPoint(x: x + p.0 * w, y: y + p.1 * h), control1: CGPoint(x: x + a.0 * w, y: y + a.1 * h), control2: CGPoint(x: x + b.0 * w, y: y + b.1 * h))
        }
        closeSubpath()
    }
    public func addRoundedRect(in r: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat) {
        let r = r.standardized, w = min(cornerWidth, r.width / 2), h = min(cornerHeight, r.height / 2), a = w * (1 - Self.round), b = h * (1 - Self.round)
        guard w > 0, h > 0 else { return addRect(r) }
        move(to: CGPoint(x: r.maxX, y: r.midY))
        addLine(to: CGPoint(x: r.maxX, y: r.maxY - h))
        addCurve(to: CGPoint(x: r.maxX - w, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.maxY - b), control2: CGPoint(x: r.maxX - a, y: r.maxY))
        addLine(to: CGPoint(x: r.minX + w, y: r.maxY))
        addCurve(to: CGPoint(x: r.minX, y: r.maxY - h), control1: CGPoint(x: r.minX + a, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - b))
        addLine(to: CGPoint(x: r.minX, y: r.minY + h))
        addCurve(to: CGPoint(x: r.minX + w, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + b), control2: CGPoint(x: r.minX + a, y: r.minY))
        addLine(to: CGPoint(x: r.maxX - w, y: r.minY))
        addCurve(to: CGPoint(x: r.maxX, y: r.minY + h), control1: CGPoint(x: r.maxX - a, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + b))
        closeSubpath()
    }
    /// 圆弧。角度沿 x 轴转向 y 轴增大；clockwise 时朝角度变小的方向画，和 CoreGraphics 一样
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool, transform t: CGAffineTransform = .identity) {
        let turn = 2 * CGFloat.pi
        var sweep = endAngle - startAngle
        if clockwise { if sweep <= -turn { sweep = -turn } else { while sweep > 0 { sweep -= turn } } } else if sweep >= turn { sweep = turn } else { while sweep < 0 { sweep += turn } }
        func at(_ a: CGFloat) -> CGPoint { CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a)) }
        let first = at(startAngle)
        if isEmpty { move(to: first, transform: t) } else { addLine(to: first, transform: t) }
        let count = max(Int((abs(sweep) / (.pi / 2) - 1e-9).rounded(.up)), 1), step = sweep / CGFloat(count), k = radius * 4 / 3 * tan(step / 4)
        guard sweep != 0 else { return }
        for i in 0..<count {
            let a = startAngle + step * CGFloat(i), b = a + step, p = at(a), q = at(b)
            addCurve(to: q, control1: CGPoint(x: p.x - k * sin(a), y: p.y + k * cos(a)), control2: CGPoint(x: q.x + k * sin(b), y: q.y - k * cos(b)), transform: t)
        }
    }
    /// 从当前点朝 a 画，再转向 b，拐角处用半径 radius 的圆弧连起来，停在圆弧末尾
    public func addArc(tangent1End a: CGPoint, tangent2End b: CGPoint, radius: CGFloat) {
        let p = currentPoint, d = hypot(p.x - a.x, p.y - a.y), e = hypot(b.x - a.x, b.y - a.y)
        guard d > 0, e > 0, radius > 0 else { return addLine(to: a) }
        let u = CGPoint(x: (p.x - a.x) / d, y: (p.y - a.y) / d), v = CGPoint(x: (b.x - a.x) / e, y: (b.y - a.y) / e)
        let cross = u.x * v.y - u.y * v.x, dot = u.x * v.x + u.y * v.y
        guard abs(cross) > 1e-9 else { return addLine(to: a) }
        // 两条线夹角的一半
        let half = atan2(abs(cross), dot) / 2, far = radius / tan(half)
        let from = CGPoint(x: a.x + u.x * far, y: a.y + u.y * far), to = CGPoint(x: a.x + v.x * far, y: a.y + v.y * far)
        let k = radius * 4 / 3 * tan((CGFloat.pi - 2 * half) / 4)
        addLine(to: from)
        addCurve(to: to, control1: CGPoint(x: from.x - u.x * k, y: from.y - u.y * k), control2: CGPoint(x: to.x - v.x * k, y: to.y - v.y * k))
    }
    public func addPath(_ other: DrawPath, transform t: CGAffineTransform = .identity) {
        for step in other.steps {
            switch step {
            case .move(let p): move(to: p, transform: t)
            case .line(let p): addLine(to: p, transform: t)
            case .quad(let c, let p): addQuadCurve(to: p, control: c, transform: t)
            case .curve(let a, let b, let p): addCurve(to: p, control1: a, control2: b, transform: t)
            case .close: closeSubpath()
            }
        }
    }
    public func transformed(_ t: CGAffineTransform) -> DrawPath {
        if t.isIdentity { return self }
        let out = DrawPath()
        out.addPath(self, transform: t)
        return out
    }

    // MARK: 范围

    private func box(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var (a, b, c, d) = (first.x, first.y, first.x, first.y)
        for p in points { (a, b, c, d) = (min(a, p.x), min(b, p.y), max(c, p.x), max(d, p.y)) }
        return CGRect(x: a, y: b, width: c - a, height: d - b)
    }
    /// 连控制点一起算
    public var boundingBox: CGRect {
        box(steps.flatMap { step -> [CGPoint] in
            switch step {
            case .move(let p), .line(let p): [p]
            case .quad(let c, let p): [c, p]
            case .curve(let a, let b, let p): [a, b, p]
            case .close: []
            }
        })
    }
    /// 只算画得到的地方
    public var boundingBoxOfPath: CGRect {
        var points: [CGPoint] = [], last = CGPoint.zero, first = CGPoint.zero
        /// 曲线在一个方向上的极值点
        func peaks(_ p: [CGFloat]) -> [CGFloat] {
            if p.count == 3 { let k = p[0] - 2 * p[1] + p[2]; return k == 0 ? [] : [(p[0] - p[1]) / k] }
            let a = -p[0] + 3 * p[1] - 3 * p[2] + p[3], b = 2 * (p[0] - 2 * p[1] + p[2]), c = p[1] - p[0]
            if abs(a) < 1e-12 { return b == 0 ? [] : [-c / b] }
            let k = b * b - 4 * a * c
            return k < 0 ? [] : [(-b + k.squareRoot()) / (2 * a), (-b - k.squareRoot()) / (2 * a)]
        }
        func curve(_ p: [CGPoint]) {
            for t in peaks(p.map(\.x)) + peaks(p.map(\.y)) where t > 0 && t < 1 {
                let s = 1 - t, k = p.count == 3 ? [s * s, 2 * s * t, t * t] : [s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t]
                points.append(CGPoint(x: zip(k, p).reduce(CGFloat(0)) { $0 + $1.0 * $1.1.x }, y: zip(k, p).reduce(CGFloat(0)) { $0 + $1.0 * $1.1.y }))
            }
            points.append(p.last!)
        }
        for step in steps {
            switch step {
            case .move(let p): points.append(p); (first, last) = (p, p)
            case .line(let p): points.append(p); last = p
            case .quad(let c, let p): curve([last, c, p]); last = p
            case .curve(let a, let b, let p): curve([last, a, b, p]); last = p
            case .close: last = first
            }
        }
        return box(points)
    }
    /// 路径长度的上限：曲线按控制点连线算
    public var roughLength: CGFloat {
        var sum: CGFloat = 0, last = CGPoint.zero, first = CGPoint.zero
        for step in steps {
            let points: [CGPoint]
            switch step {
            case .move(let p): (first, last) = (p, p); continue
            case .line(let p): points = [p]
            case .quad(let c, let p): points = [c, p]
            case .curve(let a, let b, let p): points = [a, b, p]
            case .close: points = [first]
            }
            for q in points { sum += hypot(q.x - last.x, q.y - last.y); last = q }
        }
        return sum
    }
}
