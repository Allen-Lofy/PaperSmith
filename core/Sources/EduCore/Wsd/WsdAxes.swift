import CoreBase
/// EE 自带的坐标轴（线段 0x5006）。画法对照 EE 2.0.8 导出的 PDF 逐条量过。
struct WsdAxes: Sendable {
    /// 一根轴。flags：0 反向，1–3 单位（1 为 π），4–5 数字（1 上、右，2 下、左），6–7 网格级数，
    /// 8–9 刻度（1 上、右，2 下、左，3 两边），10–12 细刻度，13–15 小数位数
    struct Half: Sendable {
        var flags: UInt16 = 0, step: UInt16 = 0
        /// 一格分成几份；原点处的数，单位千分之一
        var parts = 0, start = 0
        /// 一格是几：正数为万分之几，最高位为 1 时是分数，高低 16 位为分子、分母
        var increment: UInt32 = 10000

        private func bits(_ at: Int, _ count: Int) -> Int { Int(flags) >> at & (1 << count - 1) }
        var isReversed: Bool { flags & 1 != 0 }
        var isPi: Bool { bits(1, 3) == 1 }
        var numbers: Int { bits(4, 2) }
        var grid: Int { bits(6, 2) }
        var ticks: Int { bits(8, 2) }
        var minor: Int { bits(10, 3) }
        /// 相邻两个刻度的距离。小于 400 的以 0.25 毫米为单位，这时 π 和分数另外乘上，小数不乘
        var spacing: Double {
            let n = Double(step), more = (isPi ? .pi : 1) * (isFraction ? Double(ratio.0) / Double(ratio.1) : 1)
            return n >= 400 ? n : (n == 0 ? 4000 : n * 100) * more
        }
        /// 一格的数，写成分数（不含 π）
        var ratio: (Int, Int) {
            let (p, q) = increment >> 31 == 1 ? (Int(increment >> 16 & 0x7fff), max(Int(increment & 0xffff), 1)) : (Int(increment), 10000)
            guard p > 0 else { return (1, 1) }
            func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }
            let d = divisor(p, q)
            return (p / d, q / d)
        }
        var isFraction: Bool { increment >> 31 == 1 }
        /// 一格在画板上是多少
        var value: Double { Double(ratio.0) / Double(ratio.1) * (isPi ? .pi : 1) }
    }
    var x = Half(), y = Half()
    /// 主刻度的长度，主刻度、细刻度的线宽和颜色
    var tick = 400.0, tickWidths = [80, 40], tickColors: [UInt32] = [0xff01, 0xff01]
    /// 主、中、细三级网格的线宽、线型和颜色
    var gridWidths = [40, 40, 40], gridDashes: [UInt8] = [0, 0, 0], gridColors: [UInt32] = [0, 0, 0]
    /// 数字的字体
    var font: UInt16 = 0
    /// O、x、y 离原点和两个箭头尖的距离
    var offsets = [-400.0, 400, 0, 100, -400, 0]
    var names: [WsdBox?] = [nil, nil, nil]
    /// 另有还没弄清的内容
    var hasMore = false
}

extension WsdImport {
    /// 画出坐标轴，并接上 GeoSketch 的数据，能按坐标轴再改。
    mutating func axes(_ a: WsdAxes, _ points: [WsdPoint], of shape: WsdShape, group: Int, isAlone: Bool, scale: Double, cover: (WsdPoint) -> Void, into figure: inout Figure) {
        guard points.count == 3 else { return }
        let unit = WsdStyles.unitsPerPoint, o = points[0], low = points[1], high = points[2], width = Double(shape.width) * scale
        let (left, right, top, bottom) = (min(low.x, high.x), max(low.x, high.x), min(low.y, high.y), max(low.y, high.y))
        func pt(_ x: Double, _ y: Double) -> [Double] { [x / unit, y / unit] }

        // 刻度：离起点不到 2.5 毫米、离箭头不到 5 毫米的不画；细刻度只比最外面的主刻度多伸半格。第几份，正方向为正
        func marks(_ h: WsdAxes.Half, toward end: Double, from start: Double, parts n: Int) -> [Int] {
            let step = h.spacing * scale
            guard step > 1, (end + start) / step * Double(n) < 2000 else { return [] }
            func reach(_ room: Double) -> Int {
                let halves = max(Int((room / step * 2).rounded(.up)) - 1, 0), whole = max(Int((room / step).rounded(.up)) - 1, 0)
                return halves > 2 * whole ? (2 * whole + 1) * n / 2 : whole * n
            }
            let i = n == 1 ? max(Int(((end - 2000 * scale) / step).rounded(.up)) - 1, 0) : reach(end - 2000 * scale)
            let j = n == 1 ? max(Int(((start - 1000 * scale) / step).rounded(.up)) - 1, 0) : reach(start - 1000 * scale)
            return Array(-j...i).filter { $0 != 0 }
        }
        /// 主刻度、中间一级、最细一级的位置
        func levels(_ h: WsdAxes.Half, vertical: Bool, depth: Int) -> [[Double]] {
            let sign: Double = (vertical ? -1 : 1) * (h.isReversed ? -1 : 1), ends = vertical ? [o.y - top, bottom - o.y] : [right - o.x, o.x - left]
            let (end, start) = h.isReversed ? (ends[1], ends[0]) : (ends[0], ends[1])
            func place(_ list: [Int], _ n: Int) -> [Double] { list.map { (vertical ? o.y : o.x) + sign * Double($0) * h.spacing * scale / Double(n) } }
            let major = place(marks(h, toward: end, from: start, parts: 1), 1)
            guard depth > 1 else { return [major, [], []] }
            if depth == 2 { return [major, place(marks(h, toward: end, from: start, parts: 2).filter { $0 % 2 != 0 }, 2), []] }
            // 分成 10 份时中间那条高一些，4、8 份时隔一条高一些
            let n = max(h.parts, 1), middle = n % 5 == 0 ? 5 : 2, all = marks(h, toward: end, from: start, parts: n).filter { $0 % n != 0 }
            return [major, place(all.filter { n > 5 || n == 4 ? $0 % middle == 0 : false }, n), place(all.filter { !(n > 5 || n == 4) || $0 % middle != 0 }, n)]
        }
        func add(_ lines: [[[Double]]], _ color: String?, _ width: Double, dash: UInt8 = 0) {
            guard !lines.isEmpty, let color else { return }
            let path = lines.map { l in l.enumerated().map { ($0.offset == 0 ? "M " : "L ") + $0.element.map { fixedText($0, 3) }.joined(separator: " ") }.joined(separator: " ") }.joined(separator: " ")
            var s = Figure.Shape(kind: .path, path: path, width: max(width / unit, 0.1), color: color)
            if dash != 0 { s.dashed = true; s.dash = WsdStyles.dashes[Int(dash & 0xf)] }
            s.group = group
            figure.shapes.append(s)
        }

        // 网格：铺满有刻度的范围
        let gx = levels(a.x, vertical: false, depth: a.x.grid), gy = levels(a.y, vertical: true, depth: a.y.grid)
        func extent(_ found: [[Double]], _ h: WsdAxes.Half, _ at: Double, _ a: Double, _ b: Double, arrowAtMax: Bool) -> (Double, Double) {
            // 一边没有刻度时伸出半格
            let all = found.joined(), half = h.spacing * scale / 2, fits = { (room: Double, end: Bool) in half < room - (end ? 2000 : 1000) * scale ? half : 0 }
            return (min(all.min() ?? at, at) < at ? all.min()! : at - fits(at - a, !arrowAtMax), max(all.max() ?? at, at) > at ? all.max()! : at + fits(b - at, arrowAtMax))
        }
        let spanX = extent(gx, a.x, o.x, left, right, arrowAtMax: !a.x.isReversed), spanY = extent(gy, a.y, o.y, top, bottom, arrowAtMax: a.y.isReversed)
        for i in [2, 1, 0] {
            let lines = (a.x.grid > 0 ? gx[i].map { [pt($0, spanY.0), pt($0, spanY.1)] } : []) + (a.y.grid > 0 ? gy[i].map { [pt(spanX.0, $0), pt(spanX.1, $0)] } : [])
            add(lines, styles.color(a.gridColors[i], scheme: scheme), Double(a.gridWidths[i]) * scale, dash: a.gridDashes[i])
        }

        // 刻度：细刻度是主刻度的一半长，中间那条四分之三
        let sideX: Double = a.y.isReversed ? -1 : 1, sideY: Double = a.x.isReversed ? -1 : 1
        func ticks(_ h: WsdAxes.Half, vertical: Bool) -> [[[[Double]]]] {
            guard h.ticks != 0 else { return [[], []] }
            let depth = h.minor == 0 ? 1 : h.minor == 1 ? 2 : 3, found = levels(h, vertical: vertical, depth: depth)
            func mark(_ v: Double, _ part: Double) -> [[Double]] {
                let up = h.ticks & 1 != 0 ? a.tick * part * scale : 0, down = h.ticks & 2 != 0 ? a.tick * part * scale : 0
                return vertical ? [pt(o.x - down * sideY, v), pt(o.x + up * sideY, v)] : [pt(v, o.y + down * sideX), pt(v, o.y - up * sideX)]
            }
            return [found[0].map { mark($0, 1) }, found[1].map { mark($0, h.minor == 3 || h.minor == 4 ? 0.75 : 0.5) } + found[2].map { mark($0, 0.5) }]
        }
        let tx = ticks(a.x, vertical: false), ty = ticks(a.y, vertical: true)
        for i in 0..<2 { add(tx[i] + ty[i], styles.color(a.tickColors[i], scheme: scheme), Double(a.tickWidths[i]) * scale) }

        // 轴
        let ink = styles.color(shape.stroke, scheme: scheme)
        let tipX = WsdPoint(x: a.x.isReversed ? left : right, y: o.y), tipY = WsdPoint(x: o.x, y: a.y.isReversed ? bottom : top)
        for (from, tip) in [(WsdPoint(x: o.x, y: a.y.isReversed ? top : bottom), tipY), (WsdPoint(x: a.x.isReversed ? right : left, y: o.y), tipX)] {
            var s = Figure.Shape(kind: shape.endArrow & 0xff != 0 ? .arrow : .line, points: [pt(from.x, from.y), pt(tip.x, tip.y)], width: ink == nil ? 0 : max(width / unit, 0.25), color: ink)
            if shape.startArrow & 0xff != 0, s.kind == .arrow { s.startsWithArrow = true }
            if shape.dash & 0xff != 0 { s.dashed = true; s.dash = WsdStyles.dashes[shape.dash & 0xf] }
            s.group = group
            figure.shapes.append(s)
            cover(from)
            cover(tip)
        }

        // 数字和名字
        func write(_ p: Paragraph, _ at: WsdPoint, pin: [Double]) {
            let half = Figure.halfSize(of: [p]).map { $0 * unit }
            for side in [0.0, 1] { cover(WsdPoint(x: at.x + (side - pin[0]) * 2 * half[0], y: at.y + (side - pin[1]) * 2 * half[1])) }
            figure.texts = (figure.texts ?? []) + [.init(frame: [at.x / unit, at.y / unit], paragraphs: [p], pin: pin, transform: scale == 1 ? nil : [scale, 0, 0, scale], layer: figure.shapes.count, group: group)]
        }
        func numbers(_ h: WsdAxes.Half, vertical: Bool) {
            guard h.numbers != 0 else { return }
            let sign: Double = (vertical ? -1 : 1) * (h.isReversed ? -1 : 1), step = h.spacing * scale, at = vertical ? o.y : o.x, side = vertical ? sideY : sideX
            // 数字和刻度在同一边时让开刻度
            let isBeyond = h.numbers == 1, clash = h.ticks & (isBeyond ? 1 : 2) != 0 ? a.tick : 0, isAfter = isBeyond == (side > 0)
            for v in levels(h, vertical: vertical, depth: 1)[0] {
                let p = number(h, Int((sign * (v - at) / step).rounded()), font: a.font)
                if vertical {
                    let gap = ((isAfter ? 370 : 123) + clash) * scale
                    write(p, WsdPoint(x: isAfter ? o.x + gap : o.x - gap, y: v + 124 * scale), pin: [isAfter ? 0 : 1, 0.5])
                } else {
                    let gap = (clash == 0 ? 321 : 99 + clash) * scale
                    write(p, WsdPoint(x: v + 124 * scale, y: isAfter ? o.y - (gap - 273 * scale) : o.y + gap), pin: [0.5, isAfter ? 1 : 0])
                }
            }
        }
        numbers(a.x, vertical: false)
        numbers(a.y, vertical: true)
        for (i, at) in [o, tipX, tipY].enumerated() {
            guard let box = a.names[i], let line = box.lines.first else { continue }
            let isUp = i == 2 && a.y.isReversed, isLeft = i == 1 && a.x.isReversed
            write(paragraph(line), WsdPoint(x: at.x + (isLeft ? 384 - a.offsets[2 * i] : a.offsets[2 * i]) * scale, y: at.y + (isUp ? -1 : 1) * a.offsets[2 * i + 1] * scale), pin: [isLeft ? 0 : 1, isUp ? 1 : 0])
        }
        if a.hasMore { note("坐标轴上有些内容没有显示") }

        // 横纵单位一样长、都是正向、从 0 数起时，GeoSketch 画得出一样的
        let size = a.x.spacing / a.x.value * scale / unit, other = a.y.spacing / a.y.value * scale / unit
        guard isAlone, abs(size - other) < 0.01 * size, !a.x.isReversed, !a.y.isReversed, a.x.start == 0, a.y.start == 0 else { return }
        let range = [(left - o.x) / unit / size, (right - o.x) / unit / size, (o.y - bottom) / unit / size, (o.y - top) / unit / size]
        let sketch = Self.sketch(a, range: range, names: a.names.map { $0?.lines.first.map { paragraph($0).plainText } ?? "" }, color: ink ?? "#000000", id: id(at: shape.range.lowerBound))
        figure.links = (figure.links ?? []) + [.init(group: group, sketch: sketch, origin: pt(o.x, o.y), unit: size)]
    }

    /// 第 n 个刻度的数
    private mutating func number(_ h: WsdAxes.Half, _ n: Int, font: UInt16) -> Paragraph {
        func atoms(_ s: String) -> [WsdAtom] { s.utf16.map { .char($0, font: font) } }
        let (p, q) = h.ratio, value = Double(n * p) / Double(q) + Double(h.start) / 1000, sign = value < 0 ? "−" : "", pi = h.isPi ? "π" : ""
        var line = WsdLine()
        line.font = font
        if h.isFraction, h.start == 0, (n * p) % q != 0 {
            func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }
            let d = divisor(abs(n * p), q), top = abs(n * p) / d
            line.atoms = atoms(sign)
            var out = paragraph(line)
            out.content.append(.fraction(content(atoms(top == 1 && h.isPi ? pi : "\(top)\(pi)"), style: out.style), content(atoms("\(q / d)"), style: out.style)))
            return out
        }
        var text = fixedText(abs(value), 4)
        while text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
        line.atoms = atoms(sign + (text == "1" && h.isPi ? pi : text + (text == "0" ? "" : pi)))
        return paragraph(line)
    }

    /// 坐标轴的 GeoSketch 画板数据，写法同 .geosketch 文件
    private static func sketch(_ a: WsdAxes, range: [Double], names: [String], color: String, id: UUID) -> String {
        func number(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
        /// 间距写成的式子，小数不用写
        func formula(_ h: WsdAxes.Half) -> String {
            let (p, q) = h.ratio, top = h.isPi ? (p == 1 ? "\\pi" : "\(p)\\pi") : "\(p)"
            return !h.isPi && !h.isFraction ? "" : q == 1 ? (h.isPi ? top : "") : "\\frac{\(top)}{\(q)}"
        }
        func offset(_ x: Double, _ y: Double) -> [String: Any] { ["offset": ["x": x, "y": y], "size": 0] }
        let digits = Array(color.dropFirst()), rgb = stride(from: 0, to: 6, by: 2).map { i in digits.count >= 6 ? Double(UInt8(String(digits[i..<i + 2]), radix: 16) ?? 0) / 255 : 0 }
        let spec: [String: Any] = [
            "showGrid": a.x.grid + a.y.grid > 0, "showTicks": a.x.ticks + a.y.ticks > 0, "showNumbers": a.x.numbers + a.y.numbers > 0, "showArrows": true,
            "tickStep": a.x.value, "yTickStep": a.y.value, "tickText": formula(a.x), "yTickText": formula(a.y), "ownSteps": true,
            "xLabel": names[1], "yLabel": names[2], "showOrigin": !names[0].isEmpty, "originLabel": names[0].isEmpty ? "O" : names[0],
            // 轴名在下方和左侧，同本软件新画的坐标轴
            "originStyle": offset(0, 0), "xLabelStyle": offset(3, -28), "yLabelStyle": offset(-23, 3),
            "polar": false, "showXAxis": true, "showYAxis": true, "xFinite": true, "yFinite": true,
            "xMin": number(range[0]), "xMax": number(range[1]), "yMin": number(range[2]), "yMax": number(range[3]),
        ]
        let style: [String: Any] = ["color": ["r": rgb[0], "g": rgb[1], "b": rgb[2], "a": 1], "lineWidth": 1, "dash": "solid", "pointSize": 4, "fillOpacity": 0, "marks": 0, "showDot": true, "arrowSize": 1, "pattern": "solid"]
        let object: [String: Any] = ["id": id.uuidString, "name": "axes", "definition": ["axes": ["_0": spec]], "style": style, "label": ["visible": false, "offset": ["x": 6, "y": 6], "fontSize": 16, "auto": false], "hidden": false, "locked": false]
        let sketch: [String: Any] = ["formatVersion": 1, "objects": [object], "view": ["center": ["x": 0, "y": 0], "scale": 50], "background": ["r": 1, "g": 1, "b": 1, "a": 1]]
        return jsonText(sketch)
    }
}
