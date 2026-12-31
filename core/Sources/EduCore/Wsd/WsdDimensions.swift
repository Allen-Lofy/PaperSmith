import CoreBase
/// 尺寸标注在文件里的内容：横竖标注和角度标注是一棵树，其余的只有几个点和文字。
struct WsdDimension: Sendable {
    struct Item: Sendable {
        var box: WsdBox
        /// 手动挪过的文字放在哪里，没挪过为 0
        var place: WsdPoint
        /// 标到哪一点；角度标注是（角度，离圆心多远）
        var end: WsdPoint
        /// 角度标注：从起角顺时针到终角
        var isForward = false
        /// 从终点再往外标的，各在自己的一层
        var children: [Item] = []
        /// 标注线在哪一层：第一项是位置，其余相对第一项
        var level = 0.0
        /// 同一层接着往后标的
        var next: [Item] = []
    }
    var style: UInt16 = 0
    /// 横竖标注是转过的度数（逆时针），角度标注是起角（弧度，从正上方顺时针）
    var angle = 0.0
    /// 角度标注的起点离圆心多远
    var radius = 0.0
    var items: [Item] = []
    /// 其他标注的文字
    var boxes: [WsdBox] = []
}

/// 标注画出来的样子，长度单位 1/400 毫米，坐标还没有按图形自己的矩阵变形。
/// 算法和 EE 2.0.8 一致，放进 EE 导出 PDF 逐点核对过。
struct WsdDimensionDrawing {
    struct Label { var box: WsdBox, at: WsdPoint, turn: Double }
    /// 标注线；三次曲线（起点，然后每段三个点）
    var lines: [[WsdPoint]] = [], curves: [[WsdPoint]] = []
    /// 界线
    var sides: [[WsdPoint]] = []
    /// 涂满的箭头和圆点
    var heads: [[WsdPoint]] = [], dots: [WsdPoint] = []
    /// 三倍粗的线
    var bars: [[WsdPoint]] = []
    var labels: [Label] = []
    var dotRadius: Double { 2 * style.width }

    private let style: WsdStyles.Dimension
    /// 文字的宽、高、字号
    private let measure: (WsdBox) -> (width: Double, height: Double, size: Double)

    // 画法里的固定数。gap、stub 等是字号的几分之几
    private static let arrowRoom = 1200.0, gapRatio = 0.4, slackRatio = 0.2, padRatio = 0.125, stubRatio = 0.25, usualHeight = 0.88

    init?(_ s: WsdSegment, style: WsdStyles.Dimension, measure: @escaping (WsdBox) -> (width: Double, height: Double, size: Double)) {
        guard let d = s.dimension else { return nil }
        (self.style, self.measure) = (style, measure)
        let p = s.points, n = s.numbers
        switch s.kind {
        case 0x8001:
            guard let start = p.first, let first = d.items.first else { return nil }
            let base = first.level
            side(start.x, start.y, d.items.enumerated().map { $0.offset == 0 ? base : level($0.element.level, base) }, isFirst: true)
            for (i, item) in d.items.enumerated() { row(item, from: start.x, at: i == 0 ? base : level(item.level, base), base: base, angle: d.angle) }
        case 0x8002:
            guard let center = p.first, let first = d.items.first else { return nil }
            let base = first.level, levels = d.items.enumerated().map { $0.offset == 0 ? base : max(level($0.element.level, base), 400) }
            guard levels.allSatisfy({ $0 > 1 }) else { return nil }
            spoke(center, d.angle, d.radius, levels, isFirst: true)
            for (item, r) in zip(d.items, levels) { arcRow(item, center, from: d.angle, radius: r, base: base) }
        case 0x8003, 0x8103:
            let k = Int(n.first ?? 0)
            guard p.count > 1, let box = d.boxes.first, k + 1 < p.count else { return nil }
            stroke(p, startHead: true, endHead: hasSecondHead, cut: broken(box, from: p[k], to: p[k + 1], index: k))
        case 0x8004: number(p, d, Int(n.first ?? 0))
        case 0x8006, 0x8007: round(d, n, isDiameter: s.kind == 0x8006)
        case 0x8008, 0x8009: leader(p, d)
        case 0x800a, 0x800d: relation(d, n, hasBar: s.kind == 0x800d)
        case 0x800b: brace(p, d, n)
        default: return nil
        }
    }

    // MARK: 样式

    private var isAlong: Bool { style.options & 0xc0 != 0 }
    /// 文字断开标注线，放在线的中间
    private var isInline: Bool { style.options & 0x30 == 0 }
    private var isBelow: Bool { style.options & 0x30 == 0x20 }
    private var hasHead: Bool { style.endArrow & 0xff != 0 }
    private var hasSecondHead: Bool { hasHead && style.startArrow != 0 }
    /// 箭头长、半宽随线宽变
    private var headLength: Double { Double(style.endArrow >> 8) * 6.5 * style.width }
    private var headHalf: Double { Double(style.endArrow >> 8) * 1.5 * style.width }
    /// 标注线离文字中心多远。usual 为一行普通文字时的距离，更高的文字再往外让
    private func away(_ m: (width: Double, height: Double, size: Double), _ usual: Double) -> Double { usual * m.size / 1481.7 + (m.height - Self.usualHeight * m.size) / 2 }
    private func lineAway(_ m: (width: Double, height: Double, size: Double)) -> Double { away(m, 740) + style.width / 2 }
    private func leaderAway(_ m: (width: Double, height: Double, size: Double)) -> Double { away(m, 908) + style.width / 2 }

    /// 除第一项外，层高按样式里的间隔取整，再从第一项数起
    private func level(_ value: Double, _ base: Double) -> Double {
        guard style.spacing >= 2 else { return base + value }
        let steps = (abs(value) / style.spacing).rounded() * style.spacing
        return value < 0 ? base - steps : base + steps
    }

    private func pt(_ x: Double, _ y: Double) -> WsdPoint { WsdPoint(x: x, y: y) }
    private func mix(_ a: WsdPoint, _ b: WsdPoint, _ v: Double) -> WsdPoint { pt(a.x + (b.x - a.x) * v, a.y + (b.y - a.y) * v) }
    private func isFlipped(_ degrees: Double) -> Bool {
        let d = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return d >= 90 - 1e-3 && d < 270 - 1e-3
    }

    // MARK: 线和箭头

    /// 尖在 tip、从 from 指过来的箭头
    private mutating func head(_ tip: WsdPoint, from: WsdPoint) {
        let d = hypot(tip.x - from.x, tip.y - from.y)
        guard d > 0, headLength > 0 else { return }
        let u = pt((tip.x - from.x) / d, (tip.y - from.y) / d), back = pt(tip.x - u.x * headLength, tip.y - u.y * headLength)
        heads.append([tip, pt(back.x - u.y * headHalf, back.y + u.x * headHalf), pt(back.x + u.y * headHalf, back.y - u.x * headHalf)])
    }

    /// 一条折线，两头可以有箭头，线只画到箭头里面一点；cut 是断开放文字的一段：第几条边、从哪里到哪里
    private mutating func stroke(_ points: [WsdPoint], startHead: Bool = false, endHead: Bool = false, cut: (index: Int, from: WsdPoint, to: WsdPoint)? = nil) {
        guard points.count > 1 else { return }
        var p = points
        let last = p.count - 1
        func trimmed(_ a: WsdPoint, _ b: WsdPoint) -> WsdPoint { let d = hypot(b.x - a.x, b.y - a.y); return d > 0 ? mix(a, b, min(0.946 * headLength / d, 1)) : a }
        if startHead, hasHead { head(points[0], from: points[1]); p[0] = trimmed(points[0], points[1]) }
        if endHead, hasHead { head(points[last], from: points[last - 1]); p[last] = trimmed(points[last], points[last - 1]) }
        guard let cut else { lines.append(p); return }
        lines.append(Array(p[...cut.index]) + [cut.from])
        lines.append([cut.to] + p[(cut.index + 1)...])
    }

    private mutating func label(_ box: WsdBox, _ at: WsdPoint, _ turn: Double) {
        if box.lines.contains(where: { !$0.atoms.isEmpty }) { labels.append(Label(box: box, at: at, turn: turn)) }
    }

    /// 界线从标注的点外一点画到最远一层标注线外一点；点就在标注线旁边时两头都画出去
    private func span(_ point: Double, _ levels: [Double]) -> (Double, Double) {
        var low = (levels.min() ?? point) - style.overhang, high = (levels.max() ?? point) + style.overhang
        if point > high { high = point - style.gap } else if point < low { low = point + style.gap }
        return (low, high)
    }

    private mutating func side(_ x: Double, _ y: Double, _ levels: [Double], isFirst: Bool) {
        guard style.options & (isFirst ? 0x100 : 0x200) == 0 else { return }
        let (low, high) = span(y, levels)
        sides.append([pt(x, low), pt(x, high)])
    }

    private mutating func spoke(_ c: WsdPoint, _ angle: Double, _ r: Double, _ levels: [Double], isFirst: Bool) {
        guard style.options & (isFirst ? 0x100 : 0x200) == 0 else { return }
        let (low, high) = span(r, levels)
        sides.append([polar(c, angle, max(low, 0)), polar(c, angle, high)])
    }

    // MARK: 横竖标注

    /// 放不下时，箭头和文字哪个移到外面去
    private func overflow(text: Double, arrows: Double, room: Double) -> (text: Bool, arrows: Bool) {
        guard text + arrows > room else { return (false, false) }
        switch style.options >> 16 & 7 {
        case 0:
            if text > room || arrows > room { return (text > room, arrows > room) }
            return arrows >= text ? (true, false) : (false, true)
        case 1: return (text > room, true)
        case 2: return (true, arrows > room)
        case 3: return (true, true)
        default: return (false, true)
        }
    }

    private mutating func row(_ item: WsdDimension.Item, from x0: Double, at y: Double, base: Double, angle: Double) {
        let chain = [item] + item.next
        var x = x0
        for (i, one) in chain.enumerated() {
            let levels = one.children.map { level($0.level, base) }
            side(one.end.x, one.end.y, [y] + levels, isFirst: false)
            span(one, from: x, at: y, isFirst: i == 0, isLast: i == chain.count - 1, angle: angle)
            for (child, at) in zip(one.children, levels) { row(child, from: one.end.x, at: at, base: base, angle: angle) }
            x = one.end.x
        }
    }

    private mutating func span(_ item: WsdDimension.Item, from x0: Double, at y: Double, isFirst: Bool, isLast: Bool, angle: Double) {
        let m = measure(item.box), h = m.size, x1 = item.end.x, dir: Double = x1 < x0 ? -1 : 1, room = Self.arrowRoom, gap = Self.gapRatio * h
        let text = m.width + (isInline ? 2 * Self.padRatio * h : 0), mid = (x0 + x1) / 2, isAbove = y < item.end.y
        let (isTextOut, isArrowOut) = overflow(text: text, arrows: 2 * room, room: abs(x1 - x0) - Self.slackRatio * h), fits = !isTextOut && !isArrowOut
        // 接在中间的一段两边都没有空位，文字用引线拉出去
        let isPulled = isTextOut && (style.options & 0x100000 != 0 || !isFirst && !isLast)
        var at = pt(mid, y), tail = room + gap
        let isLevel = !isAlong && angle != 0, flips = isAlong && angle > 90 && angle < 270
        let shift = isInline || isLevel ? 0 : isBelow ? (isAbove ? -1 : 1) * lineAway(m) : (flips ? 1 : -1) * lineAway(m)
        if isPulled {
            let isMoved = item.place.x != 0 || item.place.y != 0, pull = style.options & 0x200000 != 0
            at = isMoved ? item.place : pt(mid + (pull ? text / 2 + h : 0), y + (isAbove ? -1.5 : 1.5) * h)
            if pull {
                let near: Double = at.x < mid ? 1 : -1, edge = at.x + near * text / 2
                lines.append([pt(mid, y), pt(edge + near * h / 2, at.y), pt(edge, at.y)])
            }
        } else if isTextOut {
            let far = text / 2 + gap + (isArrowOut ? room : 0)
            at = pt(isLast ? x1 + dir * far : x0 - dir * far, y + shift)
            if isArrowOut, !isInline { tail += text }
        } else {
            if fits, style.options & 0xf == 1 { at.x = x0 + dir * (room + gap + text / 2) }
            if fits, style.options & 0xf == 2 { at.x = x1 - dir * (room + gap + text / 2) }
            at.y += shift
        }
        label(item.box, at, isLevel ? angle * .pi / 180 : flips ? .pi : 0)
        let hides = (style.options & 0x400 != 0, style.options & 0x800 != 0), breaks = isInline && !isTextOut
        let near = breaks ? at.x - dir * text / 2 : mid, far = breaks ? at.x + dir * text / 2 : mid
        if isArrowOut {
            // 接着标的地方两边的箭头会挤在一起，按样式换成圆点
            let usesDots = style.options & 0x80000 != 0
            func end(_ x: Double, _ way: Double, _ isFree: Bool, _ length: Double, _ on: Bool, _ me: inout Self) {
                if usesDots, !isFree { me.dots.append(me.pt(x, y)) } else { me.stroke([me.pt(x, y), me.pt(x + way * length, y)], startHead: on) }
            }
            if !hides.0 { end(x0, -dir, isFirst, isTextOut && !isPulled && !isLast ? tail : room + gap, true, &self) }
            if !hides.1 { end(x1, dir, isLast, isTextOut && !isPulled && isLast ? tail : room + gap, hasSecondHead, &self) }
        }
        if !breaks, !hides.0, !hides.1 { stroke([pt(x0, y), pt(x1, y)], startHead: !isArrowOut, endHead: !isArrowOut && hasSecondHead); return }
        if !hides.0 { stroke([pt(x0, y), pt(near, y)], startHead: !isArrowOut) }
        if !hides.1 { stroke([pt(x1, y), pt(far, y)], startHead: !isArrowOut && hasSecondHead) }
    }

    // MARK: 角度标注

    private func polar(_ c: WsdPoint, _ a: Double, _ r: Double) -> WsdPoint { pt(c.x + r * sin(a), c.y - r * cos(a)) }

    private mutating func arcRow(_ item: WsdDimension.Item, _ c: WsdPoint, from start: Double, radius r: Double, base: Double) {
        let chain = [item] + item.next
        var a = start
        for (i, one) in chain.enumerated() {
            let levels = one.children.map { max(level($0.level, base), 400) }
            spoke(c, one.end.x, one.end.y, [r] + levels, isFirst: false)
            arcSpan(one, c, from: a, radius: r, isFirst: i == 0, isLast: i == chain.count - 1)
            for (child, at) in zip(one.children, levels) { arcRow(child, c, from: one.end.x, radius: at, base: base) }
            a = one.end.x
        }
    }

    private mutating func arcSpan(_ item: WsdDimension.Item, _ c: WsdPoint, from a0: Double, radius r: Double, isFirst: Bool, isLast: Bool) {
        let m = measure(item.box), a1 = item.end.x, room = Self.arrowRoom, text = m.width + (isInline ? 2 * Self.padRatio * m.size : 0)
        // 总是顺时针从 low 画到 high
        var low = item.isForward ? a0 : a1
        let high = item.isForward ? a1 : a0
        guard abs(low) < 1000, abs(high) < 1000 else { return }
        while low > high { low -= 2 * .pi }
        let chord = 2 * asin(min(text / 2 / r, 1)), turn: Double = item.isForward ? 1 : -1
        let (isTextOut, isArrowOut) = overflow(text: chord + 0.6 * room / r, arrows: 2 * room / r, room: high - low)
        var center = (low + high) / 2
        if !isTextOut, !isArrowOut, style.options & 0xf != 0 {
            let inset = (room + Self.gapRatio * m.size + text / 2) / r, isStart = (style.options & 0xf == 1) == item.isForward
            center = isStart ? low + inset : high - inset
        }
        func rotation(_ a: Double) -> Double { isAlong ? isFlipped(a * 180 / .pi) ? a + .pi : a : 0 }
        /// 弧的一头沿切线往外多远
        func beyond(_ a: Double, _ way: Double, _ d: Double) -> WsdPoint { let p = polar(c, a, r); return pt(p.x + way * d * cos(a), p.y + way * d * sin(a)) }
        if isTextOut, isFirst || isLast {
            let a = isLast ? a1 : a0, way = isLast ? turn : -turn, reach = isArrowOut ? room * 4 / 3 : room / 2
            if !isArrowOut { lines.append([polar(c, a, r), beyond(a, way, reach)]) }
            label(item.box, beyond(a, way, reach + text / 2 + 40), rotation(a))
        } else {
            // 竖着写容易倒过来的那一侧，文字转半圈放到弧的里面
            let flips = isAlong && isFlipped(center * 180 / .pi) && center >= 0, out = isInline || !isAlong && isTextOut ? 0 : flips || isBelow ? -lineAway(m) : lineAway(m)
            label(item.box, polar(c, center, isTextOut ? r + 1.5 * m.size : r + out), flips ? center + .pi : isAlong ? center : 0)
        }
        func piece(_ from: Double, _ to: Double) { if to > from { curves.append(WsdMarks.arc(c, r, from: from, sweep: to - from)) } }
        let inset = headLength / r, isFull = isArrowOut || !hasHead
        let begin = isFull || (!item.isForward && !hasSecondHead) ? low : low + 0.946 * inset, end = isFull || (item.isForward && !hasSecondHead) ? high : high - 0.946 * inset
        if isInline, !isTextOut { piece(begin, center - chord / 2); piece(center + chord / 2, end) } else { piece(begin, end) }
        guard hasHead else { return }
        for (a, way, isFree, on) in [(a0, -turn, isFirst, true), (a1, turn, isLast, hasSecondHead)] {
            if !isArrowOut { if on { head(polar(c, a, r), from: polar(c, a - way * inset, r)) }; continue }
            if style.options & 0x80000 != 0, !isFree { dots.append(polar(c, a, r)) } else { stroke([polar(c, a, r), beyond(a, way, room * 4 / 3)], startHead: on) }
        }
    }

    // MARK: 直径和半径

    private mutating func round(_ d: WsdDimension, _ n: [Double], isDiameter: Bool) {
        guard n.count == 5, let box = d.boxes.first else { return }
        let c = pt(n[0], n[1]), r = n[2], reach = n[3], a = n[4], m = measure(box), h = m.size, stub = Self.stubRatio * h, pad = isInline ? Self.padRatio * h : 0
        let width = m.width + 2 * pad, need = Self.arrowRoom + stub, flips = isFlipped(a * 180 / .pi), way: Double = cos(a) < -1e-9 ? -1 : 1
        /// 沿着线离圆心多远、往右手边偏多少
        func at(_ x: Double, _ y: Double = 0) -> WsdPoint { pt(c.x + x * cos(a) - y * sin(a), c.y + x * sin(a) + y * cos(a)) }
        let rise = isInline ? 0 : (flips ? 1 : -1) * leaderAway(m), turn = isAlong ? flips ? a + .pi : a : 0
        guard reach < r else {
            // 文字在圆外：线从圆心（直径从另一头）画出去；圆太小时箭头从外面指进来
            let isTight = need > r, tail = isTight ? max(reach, r + need) : reach
            var path = isDiameter ? [at(isTight ? -r - need : -r)] : [at(0)]
            if isDiameter, isTight { head(at(-r), from: at(-r - 1)) }
            if isAlong {
                path.append(at(tail + (isInline ? 0 : width)))
                label(box, at(tail + width / 2, rise), turn)
            } else {
                let elbow = at(tail), end = pt(elbow.x + way * (stub + (isInline ? 0 : width)), elbow.y)
                path += [elbow, end]
                label(box, pt(elbow.x + way * (stub + width / 2), elbow.y - (isInline ? 0 : leaderAway(m))), 0)
            }
            if hasHead { head(at(r), from: at(isTight ? r + 1 : r - 1)) }
            stroke(path, startHead: isDiameter && !isTight)
            return
        }
        let isOutside = r - reach < need, tail = isOutside ? r + need : r, far = isDiameter ? isOutside ? -r - need : -r : min(isInline ? 0 : reach - width, 0)
        let inner = isAlong ? reach - width : reach - (isInline ? min(width / max(abs(cos(a)), 0.05), (m.height + 2 * pad) / max(abs(sin(a)), 0.05)) : width)
        label(box, at((reach + inner) / 2, isAlong ? rise : 0), turn)
        if hasHead, isOutside {
            head(at(r), from: at(r + 1))
            if isDiameter { head(at(-r), from: at(-r - 1)) }
        }
        if isInline {
            stroke([at(tail), at(reach)], startHead: !isOutside)
            if inner > far { stroke([at(far), at(inner)], startHead: !isOutside && isDiameter) }
        } else {
            stroke([at(tail), at(far)], startHead: !isOutside, endHead: !isOutside && isDiameter)
        }
    }

    // MARK: 引线、序号、括号

    /// 写在折线某一段上的文字；文字断开线时返回断开的一段
    private mutating func broken(_ box: WsdBox, from a: WsdPoint, to b: WsdPoint, index: Int) -> (index: Int, from: WsdPoint, to: WsdPoint)? {
        let m = measure(box), d = hypot(b.x - a.x, b.y - a.y), angle = atan2(b.y - a.y, b.x - a.x), flips = isFlipped(angle * 180 / .pi), pad = isInline ? Self.padRatio * m.size : 0
        guard d > 0 else { return nil }
        let width = m.width + 2 * pad, fits = width + 2 * Self.arrowRoom < d, u = pt((b.x - a.x) / d, (b.y - a.y) / d)
        // 只有一头有箭头时往另一头让一点
        let head = hasHead ? Self.arrowRoom : 0, tail = hasSecondHead ? Self.arrowRoom : 0
        let x = fits && style.options & 0xf == 1 ? head + width / 2 : fits && style.options & 0xf == 2 ? d - tail - width / 2 : (d + head - tail) / 2
        let y = isInline ? 0 : (flips == isBelow ? -1 : 1) * leaderAway(m)
        label(box, pt(a.x + u.x * x - u.y * y, a.y + u.y * x + u.x * y), isAlong ? flips ? angle + .pi : angle : 0)
        guard isInline, width < d else { return nil }
        return (index, mix(a, b, (x - width / 2) / d), mix(a, b, (x + width / 2) / d))
    }

    /// 尖、拐点、末端。拐点以后横着或竖着写，线不够长就加长
    private mutating func leader(_ p: [WsdPoint], _ d: WsdDimension) {
        guard p.count > 2 else { stroke(p, startHead: true); return }
        let elbow = p[p.count - 2], end = p[p.count - 1], dx = end.x - elbow.x, dy = end.y - elbow.y, isFlat = abs(dx) >= abs(dy)
        let u = isFlat ? pt(dx < 0 ? -1 : 1, 0) : pt(0, dy < 0 ? -1 : 1), length = max(abs(dx), abs(dy)), flips = u.x < 0 || u.y > 0
        var reach = d.boxes.isEmpty ? length : 0
        for (i, box) in d.boxes.prefix(2).enumerated() {
            let m = measure(box), stub = Self.stubRatio * m.size, isBetween = isInline && d.boxes.count == 1, pad = isBetween ? Self.padRatio * m.size : 0
            let room = m.width + 2 * pad + stub, x = max(room / 2 + stub, length - room / 2), isUnder = d.boxes.count > 1 ? i == 1 : isBelow
            let y = isBetween ? 0 : (flips == isUnder ? -1 : 1) * leaderAway(m)
            label(box, pt(elbow.x + u.x * x - u.y * y, elbow.y + u.y * x + u.x * y), atan2(u.y, u.x) + (flips ? .pi : 0))
            reach = max(reach, isBetween ? x - m.width / 2 - pad : x + room / 2)
        }
        stroke(Array(p.dropLast()) + [pt(elbow.x + u.x * reach, elbow.y + u.y * reach)], startHead: true)
    }

    /// 序号：0 短横线、1 长横线，2 大圆圈、3 小圆圈
    private mutating func number(_ p: [WsdPoint], _ d: WsdDimension, _ kind: Int) {
        guard p.count > 1, let box = d.boxes.first else { return }
        let m = measure(box), h = m.size, elbow = p[p.count - 1], before = p[p.count - 2], way: Double = elbow.x < before.x ? -1 : 1
        if kind & 2 == 0 {
            label(box, pt(elbow.x + way * (Self.stubRatio * h + m.width / 2), elbow.y - leaderAway(m)), 0)
            stroke(p + [pt(elbow.x + way * (m.width + (kind & 1 == 0 ? h / 12 : h / 2)), elbow.y)], startHead: true)
            return
        }
        let tall = kind & 1 == 0 ? max(0.811 * h, m.width / 2 + h / 16) : h / 2, wide = max(tall, m.width / 2 + h / 16), length = hypot(before.x - elbow.x, before.y - elbow.y)
        label(box, elbow, 0)
        curves.append(WsdMarks.arc(pt(0, 0), 1, from: 0, sweep: 2 * .pi).map { pt(elbow.x + wide * $0.x, elbow.y + tall * $0.y) })
        if length > tall { stroke(Array(p.dropLast()) + [mix(elbow, before, tall / length)], startHead: true) }
    }

    /// 圆圈里写着接触关系，下面一条线指着接触的地方
    private mutating func relation(_ d: WsdDimension, _ n: [Double], hasBar: Bool) {
        guard n.count == 3, let box = d.boxes.first else { return }
        let m = measure(box), tip = pt(n[1], n[2]), r = max(0.706 * m.size, hypot(m.width / 2, 0.572 * m.size))
        func at(_ x: Double, _ y: Double) -> WsdPoint { pt(tip.x + x * cos(n[0]) - y * sin(n[0]), tip.y + x * sin(n[0]) + y * cos(n[0])) }
        let c = at(0, -2.8 * r)
        label(box, c, 0)
        curves.append(WsdMarks.arc(c, r, from: 0, sweep: 2 * .pi))
        stroke([at(0, hasBar ? -0.4 * r : 0), at(0, -1.8 * r)], startHead: !hasBar)
        if hasBar { bars.append([at(-r, -0.4 * r), at(r, -0.4 * r)]) }
    }

    /// 花括号朝 n[0] 那一侧凸出去
    private mutating func brace(_ p: [WsdPoint], _ d: WsdDimension, _ n: [Double]) {
        guard p.count > 1, n.count == 2 else { return }
        let a = p[0], length = p[1].x - a.x, h = n[0], mid = a.x + length / 2, sign: Double = h < 0 ? -1 : 1
        guard length != 0 else { return }
        // 离点五分之二，肩五分之二，尖五分之一；太窄时肩和尖一起变窄
        var shoulder = abs(h) * 0.4, point = abs(h) * 0.2
        if abs(length) < abs(h) { shoulder = 0; point = 0 } else if abs(length) < 2 * abs(h) { let k = abs(length) / (2 * abs(h)); shoulder *= k; point *= k }
        let near = a.y + 0.4 * h, far = near + 0.4 * h, way: Double = length < 0 ? -1 : 1, bend = 0.5523
        func half(_ x0: Double, _ way: Double) -> [WsdPoint] {
            let k = shoulder * bend, x1 = x0 + way * shoulder, y0 = far - sign * shoulder
            func flat(_ a: WsdPoint, _ b: WsdPoint) -> [WsdPoint] { [mix(a, b, 1 / 3), mix(a, b, 2 / 3), b] }
            let start = pt(x0, near), turn = pt(x0, y0), top = pt(x1, far), edge = pt(mid - way * point, far)
            return [start] + flat(start, turn) + [pt(x0, y0 + sign * k), pt(x1 - way * k, far), top] + flat(top, edge) + flat(edge, pt(mid, a.y + h))
        }
        curves += [half(a.x, way), half(p[1].x, -way)]
        guard let box = d.boxes.first else { return }
        let m = measure(box)
        label(box, pt(mid, a.y + h + sign * away(m, 740)), isFlipped(n[1] * 180 / .pi) ? .pi : 0)
    }
}
