import CoreBase
import GeoKernel

/// 曲线取点和拟合成贝塞尔曲线。坐标是 GeoSketch 的屏幕点（y 向上），box 为看得见的范围。
enum SketchCurve {
    /// 沿曲线取点，弯得厉害的地方多取，在没有定义、跳跃和渐近线处断开。
    static func sample(from a: Double, to b: Double, steps: Int, in box: CGRect, _ point: (Double) -> CGPoint?) -> [[CGPoint]] {
        var runs: [[CGPoint]] = [], run: [CGPoint] = []
        func flush() { if run.count > 1 { runs.append(run) }; run = [] }
        let wide = box.insetBy(dx: -box.width / 4, dy: -box.height / 4)
        func at(_ t: Double) -> CGPoint? { point(t).flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil } }
        /// 整段在画面同一侧的外面
        func isOutside(_ p: [CGPoint]) -> Bool {
            p.allSatisfy { $0.x < wide.minX } || p.allSatisfy { $0.x > wide.maxX } || p.allSatisfy { $0.y < wide.minY } || p.allSatisfy { $0.y > wide.maxY }
        }
        func go(_ ta: Double, _ pa: CGPoint?, _ tb: Double, _ pb: CGPoint?, _ depth: Int) {
            let tm = (ta + tb) / 2, pm = at(tm)
            guard let p = pa, let q = pb, let m = pm else {
                // 一头有一头没有：对半找定义域的边
                if depth > 0, pa != nil || pb != nil || pm != nil { go(ta, pa, tm, pm, depth - 1); go(tm, pm, tb, pb, depth - 1) } else { flush(); if let pb { run = [pb] } }
                return
            }
            if !isOutside([p, m, q]), distance(m, p, q) > 0.05 || hypot(q.x - p.x, q.y - p.y) > 30 {
                if depth > 0 { go(ta, pa, tm, pm, depth - 1); go(tm, pm, tb, pb, depth - 1); return }
                // 分到头还连不上，是跳跃或渐近线
                if hypot(q.x - p.x, q.y - p.y) > 1.5 { flush(); run = [q]; return }
            }
            run.append(q)
        }
        let n = max(steps, 2)
        var ta = a, pa = at(a)
        if let pa { run = [pa] }
        for i in 1...n {
            let tb = a + (b - a) * Double(i) / Double(n), pb = at(tb)
            go(ta, pa, tb, pb, 14)
            (ta, pa) = (tb, pb)
        }
        flush()
        return runs
    }

    private static func distance(_ m: CGPoint, _ p: CGPoint, _ q: CGPoint) -> CGFloat {
        let d = CGPoint(x: q.x - p.x, y: q.y - p.y), l = d.x * d.x + d.y * d.y
        let k = l < 1e-18 ? 0 : max(0, min(1, ((m.x - p.x) * d.x + (m.y - p.y) * d.y) / l))
        return hypot(p.x + d.x * k - m.x, p.y + d.y * k - m.y)
    }

    /// 只留 box 里面的部分。
    static func clip(_ runs: [[CGPoint]], to box: CGRect) -> [[CGPoint]] {
        var out: [[CGPoint]] = []
        for run in runs {
            var piece: [CGPoint] = []
            for (p, q) in zip(run, run.dropFirst()) {
                guard let (a, b) = clip(p, q, to: box) else { if piece.count > 1 { out.append(piece) }; piece = []; continue }
                if piece.last != a { if piece.count > 1 { out.append(piece) }; piece = [a] }
                if a != b { piece.append(b) }
                if b != q { if piece.count > 1 { out.append(piece) }; piece = [] }
            }
            if piece.count > 1 { out.append(piece) }
        }
        return out
    }

    static func clip(_ p: CGPoint, _ q: CGPoint, to box: CGRect) -> (CGPoint, CGPoint)? {
        var (u, v) = (0.0, 1.0)
        let d = CGPoint(x: q.x - p.x, y: q.y - p.y)
        for (k, room) in [(-d.x, p.x - box.minX), (d.x, box.maxX - p.x), (-d.y, p.y - box.minY), (d.y, box.maxY - p.y)] {
            if k == 0 { if room < 0 { return nil } } else if k < 0 { u = max(u, room / k) } else { v = min(v, room / k) }
        }
        guard u <= v else { return nil }
        func at(_ t: Double) -> CGPoint { t == 0 ? p : t == 1 ? q : CGPoint(x: p.x + d.x * t, y: p.y + d.y * t) }
        return (at(u), at(v))
    }

    /// 用尽量少的三次贝塞尔曲线穿过这些点（Schneider 的做法），每段依次为起点、两个控制点、终点。急转弯处保持尖角。
    static func fit(_ points: [CGPoint], slack: CGFloat = 0.12) -> [[CGPoint]] {
        var p: [CGPoint] = []
        for q in points where p.last.map({ hypot($0.x - q.x, $0.y - q.y) > 1e-6 }) ?? true { p.append(q) }
        guard p.count > 1 else { return [] }
        let isClosed = p.count > 3 && hypot(p[0].x - p.last!.x, p[0].y - p.last!.y) < 1e-3
        func unit(_ v: CGPoint) -> CGPoint { let l = hypot(v.x, v.y); return l < 1e-12 ? .zero : CGPoint(x: v.x / l, y: v.y / l) }
        func dot(_ a: CGPoint, _ b: CGPoint) -> CGFloat { a.x * b.x + a.y * b.y }
        func way(_ a: Int, _ b: Int) -> CGPoint { unit(CGPoint(x: p[b].x - p[a].x, y: p[b].y - p[a].y)) }
        /// 过相邻三点的圆在中间一点的切线方向
        func tangent(_ i: Int) -> CGPoint {
            let last = p.count - 1
            if i == 0 || i == last {
                if isClosed, dot(way(last - 1, last), way(0, 1)) > 0.8 { return blend(way(last - 1, last), way(0, 1), hypot(p[last].x - p[last - 1].x, p[last].y - p[last - 1].y), hypot(p[1].x - p[0].x, p[1].y - p[0].y)) }
                guard last > 1 else { return way(0, 1) }
                // 端点：把下一点的切线对着弦翻过去
                let (chord, next) = i == 0 ? (way(0, 1), inner(1)) : (way(last - 1, last), inner(last - 1))
                let k = 2 * dot(next, chord), t = unit(CGPoint(x: chord.x * k - next.x, y: chord.y * k - next.y))
                return dot(next, chord) > 0.8 ? t : chord
            }
            return inner(i)
        }
        func blend(_ a: CGPoint, _ b: CGPoint, _ u: CGFloat, _ v: CGFloat) -> CGPoint { unit(CGPoint(x: a.x * v + b.x * u, y: a.y * v + b.y * u)) }
        func inner(_ i: Int) -> CGPoint { blend(way(i - 1, i), way(i, i + 1), hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y), hypot(p[i + 1].x - p[i].x, p[i + 1].y - p[i].y)) }

        func curve(_ c: [CGPoint], _ t: CGFloat) -> CGPoint {
            let s = 1 - t, w = [s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t]
            return CGPoint(x: w[0] * c[0].x + w[1] * c[1].x + w[2] * c[2].x + w[3] * c[3].x, y: w[0] * c[0].y + w[1] * c[1].y + w[2] * c[2].y + w[3] * c[3].y)
        }
        func solve(_ i: Int, _ j: Int, _ u: [CGFloat], _ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
            // b 指向曲线里面
            var (c00, c01, c11, x0, x1) = (0.0, 0.0, 0.0, 0.0, 0.0)
            for (n, t) in u.enumerated() {
                let s = 1 - t, b1 = 3 * s * s * t, b2 = 3 * s * t * t, b0 = s * s * s + b1, b3 = t * t * t + b2
                let r = CGPoint(x: p[i + n].x - p[i].x * b0 - p[j].x * b3, y: p[i + n].y - p[i].y * b0 - p[j].y * b3)
                c00 += b1 * b1; c01 += b1 * b2 * dot(a, b); c11 += b2 * b2
                x0 += dot(a, r) * b1; x1 += dot(b, r) * b2
            }
            let det = c00 * c11 - c01 * c01, chord = hypot(p[j].x - p[i].x, p[j].y - p[i].y)
            var (l, m) = det > 1e-12 ? ((x0 * c11 - x1 * c01) / det, (c00 * x1 - c01 * x0) / det) : (0, 0)
            if l < chord * 1e-3 || m < chord * 1e-3 || l > chord * 5 || m > chord * 5 { (l, m) = (chord / 3, chord / 3) }
            return [p[i], CGPoint(x: p[i].x + a.x * l, y: p[i].y + a.y * l), CGPoint(x: p[j].x + b.x * m, y: p[j].y + b.y * m), p[j]]
        }
        var out: [[CGPoint]] = []
        func go(_ i: Int, _ j: Int, _ a: CGPoint, _ b: CGPoint) {
            guard j - i > 1 else {
                let l = hypot(p[j].x - p[i].x, p[j].y - p[i].y) / 3
                return out.append([p[i], CGPoint(x: p[i].x + a.x * l, y: p[i].y + a.y * l), CGPoint(x: p[j].x + b.x * l, y: p[j].y + b.y * l), p[j]])
            }
            var u: [CGFloat] = [0]
            for n in i + 1...j { u.append(u.last! + hypot(p[n].x - p[n - 1].x, p[n].y - p[n - 1].y)) }
            u = u.map { $0 / u.last! }
            var worst = (at: (i + j) / 2, by: CGFloat.infinity), best: [CGPoint] = []
            for _ in 0..<5 {
                best = solve(i, j, u, a, b)
                worst = (i, 0)
                for n in 1..<(j - i) {
                    let q = curve(best, u[n]), d = hypot(q.x - p[i + n].x, q.y - p[i + n].y)
                    if d > worst.by { worst = (i + n, d) }
                }
                if worst.by <= slack { return out.append(best) }
                if worst.by > slack * 20 { break }
                // 牛顿法把每个点对到曲线上最近的位置
                for n in 1..<(j - i) {
                    let t = u[n], s = 1 - t, q = curve(best, t), e = CGPoint(x: q.x - p[i + n].x, y: q.y - p[i + n].y)
                    func d(_ k: Int, _ x: Int) -> CGPoint { CGPoint(x: best[k].x - best[x].x, y: best[k].y - best[x].y) }
                    let (d1, d2, d3) = (d(1, 0), d(2, 1), d(3, 2))
                    let v = CGPoint(x: 3 * (s * s * d1.x + 2 * s * t * d2.x + t * t * d3.x), y: 3 * (s * s * d1.y + 2 * s * t * d2.y + t * t * d3.y))
                    let w = CGPoint(x: 6 * (s * (d2.x - d1.x) + t * (d3.x - d2.x)), y: 6 * (s * (d2.y - d1.y) + t * (d3.y - d2.y)))
                    let slope = dot(v, v) + dot(e, w)
                    if abs(slope) > 1e-12 { u[n] = min(max(t - dot(e, v) / slope, 0), 1) }
                }
            }
            let at = min(max(worst.at, i + 1), j - 1), t = tangent(at)
            go(i, at, a, CGPoint(x: -t.x, y: -t.y))
            go(at, j, t, b)
        }
        // 先在尖角处分开
        let corners = [0] + (1..<max(p.count - 1, 1)).filter { $0 < p.count - 1 && dot(way($0 - 1, $0), way($0, $0 + 1)) < 0.8 } + [p.count - 1]
        for (i, j) in zip(corners, corners.dropFirst()) {
            let a = i == 0 ? tangent(0) : endTangent(i, 1), t = j == p.count - 1 ? tangent(j) : endTangent(j, -1)
            go(i, j, a, CGPoint(x: -t.x, y: -t.y))
        }
        func endTangent(_ i: Int, _ step: Int) -> CGPoint { step > 0 ? way(i, i + 1) : way(i - 1, i) }
        return out
    }
}
