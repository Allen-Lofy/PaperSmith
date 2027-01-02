import CoreBase
/// 画布 → 配图。坐标从 1/400 毫米换成磅。
extension WsdImport {
    private struct Transform {
        var m = WsdMatrix()
        func callAsFunction(_ p: WsdPoint) -> WsdPoint { WsdPoint(x: m.a * p.x + m.c * p.y + m.x, y: m.b * p.x + m.d * p.y + m.y) }
        /// 先做 inner 再做自己
        func after(_ i: WsdMatrix) -> Transform {
            Transform(m: WsdMatrix(a: m.a * i.a + m.c * i.b, b: m.b * i.a + m.d * i.b, c: m.a * i.c + m.c * i.d, d: m.b * i.c + m.d * i.d,
                                   x: m.a * i.x + m.c * i.y + m.x, y: m.b * i.x + m.d * i.y + m.y))
        }
    }

    /// 边画边记图形占的范围
    private struct Drawing {
        var figure = Figure(width: 0, height: 0)
        /// 正在读的组合
        var group: Int?, groups = 0
        var low = WsdPoint(x: .infinity, y: .infinity), high = WsdPoint(x: -.infinity, y: -.infinity)
        var nonFormulaLow = WsdPoint(x: .infinity, y: .infinity), nonFormulaHigh = WsdPoint(x: -.infinity, y: -.infinity)
        var formulaTextIndices: [Int] = []
        mutating func cover(_ p: WsdPoint, isFormula: Bool = false) {
            low = WsdPoint(x: min(low.x, p.x), y: min(low.y, p.y))
            high = WsdPoint(x: max(high.x, p.x), y: max(high.y, p.y))
            if !isFormula {
                nonFormulaLow = WsdPoint(x: min(nonFormulaLow.x, p.x), y: min(nonFormulaLow.y, p.y))
                nonFormulaHigh = WsdPoint(x: max(nonFormulaHigh.x, p.x), y: max(nonFormulaHigh.y, p.y))
            }
        }
    }

    mutating func figure(_ canvas: WsdCanvas, name: String, isAnchored: Bool) -> Figure {
        var drawing = Drawing()
        let known = issues.values.reduce(0, +)
        for shape in canvas.shapes { draw(shape, Transform(), into: &drawing) }
        // 有没显示出来的内容，或者写不回去的渐变，改了会丢
        if issues.values.reduce(0, +) > known || drawing.figure.shapes.contains(where: { $0.gradient != nil }) { drawing.figure.isPartial = true }
        let unit = WsdStyles.unitsPerPoint
        // 行内画布从原点算起，大小是中心坐标的两倍；浮动的按图形实际范围
        let isSized = !isAnchored && canvas.frame.x > 0 && canvas.frame.y > 0
        let empty = drawing.low.x > drawing.high.x
        var low = isAnchored && !empty ? drawing.low : WsdPoint()
        var high = isSized ? WsdPoint(x: canvas.frame.x * 2, y: canvas.frame.y * 2) : empty ? WsdPoint(x: unit * 20, y: unit * 10) : drawing.high
        // EE 不看文件里记的大小，打开时按图形的范围四周各加 1 毫米重算（学科网出的卷子里记的常是错的）。标志 0x1000 没设的不算，只有照片的画布常这样
        if isSized, !empty, canvas.flags & 0x1000 != 0 {
            low = WsdPoint(x: drawing.low.x - 400, y: drawing.low.y - 400)
            high = WsdPoint(x: drawing.high.x + 400, y: drawing.high.y + 400)
        }
        var figure = drawing.figure
        figure.width = max((high.x - low.x) / unit, 1)
        figure.height = max((high.y - low.y) / unit, 1)
        figure.grid = FigureGrid(canvas)
        figure.move(-low.x / unit, -low.y / unit)
        if figure.grid == .standard { figure.grid = nil }
        if isAnchored {
            // 横向偏移的最低两位指明以哪条边界为准：1 左，2 中，3 右
            let x = Int(canvas.offset.y), y = Int(canvas.offset.x)
            figure.side = x & 3 == 2 ? .center : x & 3 == 3 ? .right : .left
            // 浮动图归一化后保留画布原点到内容的距离。整毫米对齐只在绘制时做。
            // 画布自己带的平移也算在内：它不是整毫米时，对齐的结果差半格（《出书模板》的电路图平移 27.5 毫米）
            result.canvasInsets[name] = CGPoint(x: (low.x + canvas.matrix.x) / unit, y: (low.y + canvas.matrix.y) / unit)
            if !drawing.formulaTextIndices.isEmpty {
                let nonFormula: CGRect? = drawing.nonFormulaLow.x <= drawing.nonFormulaHigh.x ? CGRect(
                    x: (drawing.nonFormulaLow.x - low.x) / unit,
                    y: (drawing.nonFormulaLow.y - low.y) / unit,
                    width: (drawing.nonFormulaHigh.x - drawing.nonFormulaLow.x) / unit,
                    height: (drawing.nonFormulaHigh.y - drawing.nonFormulaLow.y) / unit
                ) : nil
                result.canvasFormulaInfos[name] = .init(nonFormulaBounds: nonFormula, formulaTextIndices: drawing.formulaTextIndices)
            }
            figure.offset = [(Double(x & ~3) + 400) / unit, Double(y & ~3) / unit]
            // 旧版本的居中、靠右拿图（四周多留 1 毫米）的中线、右边去对，新版本都从图的左边量（改 1.9.9.45 的文件在 EE 里看过，分界在哪一版是推断）
            if file.version < 0x2000100, figure.side != .left {
                figure.offset?[0] -= (figure.width + 800 / unit) / (figure.side == .center ? 2 : 1)
            }
            // 画布标志的最低 4 位：8、9 文字只排在上下，a 只排在左边，b、f 只排在右边，c 两边都排，d 在文字上面，e 在文字下面（自造文件逐个试过）
            switch canvas.flags & 0xf {
            case 8, 9: (figure.wraps, figure.beside) = (true, Figure.Beside.none)
            case 0xa: (figure.wraps, figure.beside) = (true, .left)
            case 0xb, 0xf: (figure.wraps, figure.beside) = (true, .right)
            case 0xc: figure.wraps = true
            case 0xd: figure.isInFront = true
            default: break
            }
        }
        return figure
    }

    private mutating func draw(_ shape: WsdShape, _ outer: Transform, into drawing: inout Drawing) {
        let unit = WsdStyles.unitsPerPoint
        if !shape.children.isEmpty {
            // 组合整体的移动、旋转记在外框那条线段上；写在最后的矩阵 EE 2.0.8 不用
            let frame = shape.paths.joined().first { $0.kind == 0xb001 }
            var inner = outer
            if let frame { inner = inner.after(frame.matrix) }
            // 组里套组时按最外面的算
            let isOutermost = drawing.group == nil
            if isOutermost { drawing.groups += 1; drawing.group = drawing.groups }
            for child in shape.children { draw(child, inner, into: &drawing) }
            if isOutermost { drawing.group = nil }
        }
        var path = "", isClosed = false
        // 路径封不封闭看图形的标志，EE 自动连上每组的最后一条
        let isLoop = shape.kind == 0x330f && shape.flags & 0x1000 != 0
        for segments in shape.paths {
            var count = 0, isOpen = false
            defer {
                if isLoop, count > 2, isOpen { path += "Z"; isClosed = true }
            }
            for segment in segments {
                // 读的时候按空格断开
                if path.last == "Z" { path += " " }
                let t = outer.after(segment.matrix)
                switch segment.kind {
                case 0xa002, 0xa004, 0x600d, 0x6006, 0xa010, 0xa100: text(segment, t, into: &drawing)
                case 0x6001:
                    guard let p = segment.points.first.map({ t($0) }) else { continue }
                    let r = 160.0
                    path += Self.ellipse(WsdPoint(x: p.x - r, y: p.y - r), WsdPoint(x: p.x + r, y: p.y + r), Transform())
                    drawing.cover(p)
                case 0x5006:
                    guard let a = segment.axes else { continue }
                    let isAlone = drawing.group == nil
                    if isAlone { drawing.groups += 1 }
                    // 斜着、转过的只取大小，和 GeoSketch 一样横平竖直地画
                    let scale = (abs(t.m.a * t.m.d - t.m.b * t.m.c)).squareRoot()
                    var covered: [WsdPoint] = []
                    axes(a, segment.points.map { t($0) }, of: shape, group: drawing.group ?? drawing.groups, isAlone: isAlone, scale: scale, cover: { covered.append($0) }, into: &drawing.figure)
                    covered.forEach { drawing.cover($0) }
                default:
                    if segment.dimension != nil {
                        dimension(segment, t, into: &drawing)
                        continue
                    }
                    if segment.kind != 0x5004 || shape.kind != 0x330f, let marks = WsdMarks(segment) { self.marks(marks, t, of: shape, font: segment.font, into: &drawing); continue }
                    guard case (var trace, let points)? = Self.trace(segment, t) else {
                        // 控制点和外框本来就不画
                        if !(0x7000..<0x8000).contains(segment.kind), segment.kind != 0xb001 { note("图中有几种少见的图形没有显示") }
                        continue
                    }
                    if segment.kind == 0x4702, shape.kind == 0x330f, trace.last == "Z" { trace.removeLast() }
                    // 一组连成一条：后一段的起点不算数，直接从前一段的终点画过去
                    let isLine = trace.last != "Z"
                    if isLine, count > 0, let next = trace.dropFirst().firstIndex(where: \.isLetter) {
                        path += trace[next...]
                    } else {
                        path += trace
                    }
                    (count, isOpen, isClosed) = (count + points.count, isLine, isClosed || !isLine)
                    points.forEach { drawing.cover($0) }
                }
            }
        }
        guard !path.isEmpty else { return }
        // 直线到箭头里面就停，不盖住箭头的尖
        if !isClosed, shape.paths.count == 1, let only = shape.paths[0].first, shape.paths[0].count == 1, only.kind == 0x4701, only.points.count > 1 {
            var p = only.points.map { outer.after(only.matrix)($0) }
            func trim(_ i: Int, toward j: Int) {
                let length = hypot(p[j].x - p[i].x, p[j].y - p[i].y), part = min(11.5 * Double(shape.width), length) / max(length, 1)
                p[i] = WsdPoint(x: p[i].x + (p[j].x - p[i].x) * part, y: p[i].y + (p[j].y - p[i].y) * part)
            }
            if shape.endArrow & 0xff != 0 { trim(p.count - 1, toward: p.count - 2) }
            if shape.startArrow & 0xff != 0 { trim(0, toward: 1) }
            path = Self.write("M", [p[0]]) + Self.write("L", Array(p.dropFirst()))
        }
        var new = Figure.Shape(kind: .path, path: path)
        let stroke = styles.color(shape.stroke, scheme: scheme)
        new.color = stroke
        new.width = stroke == nil ? 0 : max(Double(shape.width) / unit, 0.25)
        if shape.dash & 0xff != 0 {
            new.dashed = true
            new.dash = WsdStyles.dashes[shape.dash & 0xf]
        }
        fill(&new, of: shape, outer.after(shape.paths.first?.first?.matrix ?? WsdMatrix()))
        // 点总是实心的
        if shape.paths.first?.first?.kind == 0x6001 { new.fill = stroke }
        new.group = drawing.group
        drawing.figure.shapes.append(new)
        guard !isClosed, let last = shape.paths.last?.last, last.points.count >= 2 else { return }
        // 箭头：低 8 位为形状，0 表示没有
        let t = outer.after(last.matrix), ends = last.points.map { t($0) }
        for (code, tip, from) in [(shape.endArrow, ends[ends.count - 1], ends[ends.count - 2]), (shape.startArrow, ends[0], ends[1])] where code & 0xff != 0 {
            var arrow = Figure.Shape(kind: .arrow, points: [from, tip].map { [$0.x / unit, $0.y / unit] }, width: new.width, color: stroke)
            arrow.dashed = new.dashed
            // 线和它的箭头分成了两个图形，编成一组才会一起动
            if new.group == nil {
                drawing.groups += 1
                new.group = drawing.groups
                drawing.figure.shapes[drawing.figure.shapes.count - 1].group = new.group
            }
            arrow.group = new.group
            drawing.figure.shapes.append(arrow)
        }
    }

    private mutating func fill(_ new: inout Figure.Shape, of shape: WsdShape, _ t: Transform) {
        guard let paint = shape.fill else { return }
        new.fill = paint.color.flatMap { styles.color($0, scheme: scheme) }
        styles.shade(&new, paint, scheme: scheme, scale: hypot(t.m.a, t.m.b))
        if paint.image != nil { note("图形里的图片填充没有显示") }
    }

    /// 尺寸标注：线、界线、箭头各算一个图形，和文字编成一组。颜色、粗细在样式里
    private mutating func dimension(_ s: WsdSegment, _ t: Transform, into drawing: inout Drawing) {
        let unit = WsdStyles.unitsPerPoint, style = styles.dimensions[s.dimension?.style ?? 0] ?? .init()
        // 算法只要文字的大小，用一份副本去排
        let copy = self
        guard let d = WsdDimensionDrawing(s, style: style, measure: { box in
            var reader = copy
            let p = box.lines.map { reader.paragraph($0) }, half = Figure.halfSize(of: p), size = p.first?.style.size ?? 10.5
            // halfSize 两边共留了 0.07 个字
            return (max(2 * half[0] - 0.07 * size, 0) * unit, 2 * half[1] * unit, size * unit)
        }) else { return note("粗糙度、剖切线、形位公差这几种标注没有显示") }
        let texts = d.labels.map { $0.box.lines.map { paragraph($0) } }
        if drawing.group == nil { drawing.groups += 1 }
        let group = drawing.group ?? drawing.groups
        func add(_ path: String, _ value: UInt32, dash: UInt32 = 0, width: Double, isSolid: Bool = false) {
            guard !path.isEmpty, let color = styles.color(value, scheme: scheme) else { return }
            var new = Figure.Shape(kind: .path, path: path, width: isSolid ? 0 : max(width / unit, 0.25), color: color)
            if isSolid { new.fill = color }
            if !isSolid, dash & 0xff != 0 { new.dashed = true; new.dash = WsdStyles.dashes[Int(dash & 0xf)] }
            new.group = group
            drawing.figure.shapes.append(new)
        }
        func join(_ lines: [[WsdPoint]], _ end: String = "") -> String { lines.map { Self.write("M", [t($0[0])]) + Self.write("L", $0.dropFirst().map { t($0) }) + end }.joined(separator: " ") }
        add(join(d.sides), style.sideColor, dash: style.sideDash, width: style.sideWidth)
        add(join(d.lines) + d.curves.map { Self.curves($0.map { t($0) }) }.joined(), style.color, dash: style.dash, width: style.width)
        add(join(d.bars), style.color, width: 3 * style.width)
        let dots = d.dots.map { p in Self.ellipse(WsdPoint(x: p.x - d.dotRadius, y: p.y - d.dotRadius), WsdPoint(x: p.x + d.dotRadius, y: p.y + d.dotRadius), t) }
        add(([join(d.heads, "Z")] + dots).filter { !$0.isEmpty }.joined(separator: " "), style.color, width: 0, isSolid: true)
        for p in (d.sides + d.lines + d.heads + d.bars).joined() + d.dots { drawing.cover(t(p)) }
        d.curves.forEach { WsdPoint.onCurve($0).forEach { drawing.cover(t($0)) } }
        for (label, p) in zip(d.labels, texts) {
            let half = Figure.halfSize(of: p).map { $0 * unit }, turn = Transform(m: WsdMatrix(a: cos(label.turn), b: sin(label.turn), c: -sin(label.turn), d: cos(label.turn), x: label.at.x, y: label.at.y))
            let all = t.after(turn.m), m = [all.m.a, all.m.b, all.m.c, all.m.d], isPlain = zip(m, [1, 0, 0, 1]).allSatisfy { abs($0 - $1) < 1e-6 }
            for x in [-half[0], half[0]] { for y in [-half[1], half[1]] { drawing.cover(all(WsdPoint(x: x, y: y))) } }
            drawing.figure.texts = (drawing.figure.texts ?? []) + [.init(frame: [all.m.x / unit, all.m.y / unit], paragraphs: p, pin: [0.5, 0.5], transform: isPlain ? nil : m, layer: drawing.figure.shapes.count, group: group)]
        }
    }

    /// 数轴、刻度、弹簧：许多线算一个图形，和箭头、数字编成一组
    private mutating func marks(_ m: WsdMarks, _ t: Transform, of shape: WsdShape, font: UInt16, into drawing: inout Drawing) {
        let unit = WsdStyles.unitsPerPoint, color = styles.color(shape.stroke, scheme: scheme), width = color == nil ? 0 : max(Double(shape.width) / unit, 0.25)
        let hasArrow = shape.startArrow & 0xff != 0 || shape.endArrow & 0xff != 0, lines = m.lines + (hasArrow ? [] : m.arrows)
        if drawing.group == nil { drawing.groups += 1 }
        let group = drawing.group ?? drawing.groups
        func add(_ new: Figure.Shape, isSolid: Bool = false) {
            var new = new
            (new.width, new.color, new.group) = (width, color, group)
            if shape.dash & 0xff != 0, !isSolid { new.dashed = true; new.dash = WsdStyles.dashes[shape.dash & 0xf] }
            drawing.figure.shapes.append(new)
        }
        let path = lines.map { Self.write("M", [t($0[0])]) + Self.write("L", $0.dropFirst().map { t($0) }) } + m.curves.map { Self.curves($0.map { t($0) }) }
        (lines + m.arrows).joined().forEach { drawing.cover(t($0)) }
        for curve in m.curves + m.solids + m.region { WsdPoint.onCurve(curve).forEach { drawing.cover(t($0)) } }
        if !m.region.isEmpty, shape.fill != nil {
            let edge = m.region.enumerated().map { i, curve in let s = Self.curves(curve.map { t($0) }); return i == 0 ? s : "L" + s.dropFirst() }
            var area = Figure.Shape(kind: .path, path: edge.joined() + "Z", width: 0)
            fill(&area, of: shape, t)
            area.group = group
            drawing.figure.shapes.append(area)
        }
        if !m.solids.isEmpty { add(Figure.Shape(kind: .path, path: m.solids.map { Self.curves($0.map { t($0) }) }.joined()), isSolid: true) }
        if !path.isEmpty { add(Figure.Shape(kind: .path, path: path.joined())) }
        for dot in m.dots {
            let box = [-1.0, 1].map { WsdPoint(x: dot.at.x + $0 * dot.radius, y: dot.at.y + $0 * dot.radius) }
            var new = Figure.Shape(kind: .path, path: Self.ellipse(box[0], box[1], t), width: 0, color: color)
            (new.fill, new.group) = (color, group)
            drawing.figure.shapes.append(new)
            box.forEach { drawing.cover(t($0)) }
        }
        for line in hasArrow ? m.arrows : [] {
            let ends = line.map { t($0) }.map { [$0.x / unit, $0.y / unit] }, isBack = shape.endArrow & 0xff == 0
            var new = Figure.Shape(kind: .arrow, points: isBack ? ends.reversed() : ends)
            if !isBack, shape.startArrow & 0xff != 0 { new.startsWithArrow = true }
            add(new)
        }
        for label in m.labels {
            var line = WsdLine()
            (line.font, line.atoms) = (font, label.text.utf16.map { .char($0, font: font) })
            let p = paragraph(line), half = Figure.halfSize(of: [p]).map { $0 * unit }, at = t(label.at)
            let x = at.x + [150, half[0], 300 - half[0]][min(label.align, 2)], y = at.y + 300
            for side in [-1.0, 1] { drawing.cover(WsdPoint(x: x + side * half[0], y: y + side * half[1])) }
            drawing.figure.texts = (drawing.figure.texts ?? []) + [.init(frame: [x / unit, y / unit], paragraphs: [p], pin: [0.5, 0.5], layer: drawing.figure.shapes.count, group: group)]
        }
    }

    // MARK: 图中的文字和图片

    private mutating func text(_ s: WsdSegment, _ t: Transform, into drawing: inout Drawing) {
        let unit = WsdStyles.unitsPerPoint, points = s.points.map { t($0) }
        guard let first = points.first else { return }
        points.prefix(2).forEach { drawing.cover($0, isFormula: s.kind == 0xa002) }
        var frame = [first.x / unit, first.y / unit]
        let linear = [t.m.a, t.m.b, t.m.c, t.m.d], transform = linear == [1, 0, 0, 1] ? nil : linear, layer = drawing.figure.shapes.count
        if points.count > 1, s.kind != 0x600d {
            // 倾斜、旋转时大小按变形前的算，位置取变形后的左上角
            let a = s.points[0], b = s.points[1], corner = t(WsdPoint(x: min(a.x, b.x), y: min(a.y, b.y)))
            frame = [corner.x / unit, corner.y / unit, abs(b.x - a.x) / unit, abs(b.y - a.y) / unit]
        }
        switch s.kind {
        case 0xa010, 0xa100:
            guard let id = s.image, let data = styles.images[id]?.data else { return note("图中的图片没有找到") }
            if Metafile.recognizes(data) {
                var message: String?
                _ = Metafile.decode(data, map: map) { message = $0 }
                if let message { note(message) }
            }
            let name = "wsd-\(id)"
            pictures[name] = data
            drawing.figure.pictures = (drawing.figure.pictures ?? []) + [.init(name: name, frame: frame, transform: transform, layer: layer, group: drawing.group)]
        case 0xa004:
            guard let box = s.box else { return }
            drawing.figure.texts = (drawing.figure.texts ?? []) + [.init(frame: frame, paragraphs: box.lines.map { paragraph($0) }, transform: transform, layer: layer, padding: box.padding.map { Double($0) / unit }, group: drawing.group)]
        case 0xa002:
            guard let box = s.box else { return }
            // 0–8 依次为左上、中上、右上、左中、正中……右下；其余几种按某个字对齐，这里按左上角
            let code = Int(s.flag & 0xf), free = [0.5, 0, 1, 0]
            var pin = code == 0xf ? [free[Int(s.flag >> 4 & 3)], free[Int(s.flag >> 6 & 3)]] : code < 9 ? [Double(code % 3) / 2, Double(code / 3) / 2] : [0, 0]
            // 高 4 位横、纵各两位：1 按比例，2 离右（下）边、3 离左（上）边固定距离，数值在后面两个数里
            if code == 4, s.numbers.count == 2 {
                var point = [0.0, 0.0]
                for axis in 0..<2 {
                    switch s.flag >> (4 + 2 * axis) & 3 {
                    case 1: pin[axis] = s.numbers[axis]
                    case 2: (pin[axis], point[axis]) = (1, -s.numbers[axis])
                    case 3: (pin[axis], point[axis]) = (0, s.numbers[axis])
                    default: break
                    }
                }
                frame[0] += (point[0] * t.m.a + point[1] * t.m.c) / unit
                frame[1] += (point[0] * t.m.b + point[1] * t.m.d) / unit
            }
            let paragraphs = box.lines.map { paragraph($0) }
            let half = Figure.halfSize(of: paragraphs).map { $0 * unit }
            // 公式框四周各扩 100 单位（1/400 毫米）；缩放、旋转时一并计入边界
            let boxPad = 100.0
            for sx in [0.0, 1.0] {
                for sy in [0.0, 1.0] {
                    let lx = (sx - pin[0]) * 2 * half[0] + (sx == 0 ? -boxPad : boxPad)
                    let ly = (sy - pin[1]) * 2 * half[1] + (sy == 0 ? -boxPad : boxPad)
                    drawing.cover(WsdPoint(x: first.x + t.m.a * lx + t.m.c * ly, y: first.y + t.m.b * lx + t.m.d * ly), isFormula: true)
                }
            }
            drawing.formulaTextIndices.append((drawing.figure.texts ?? []).count)
            drawing.figure.texts = (drawing.figure.texts ?? []) + [.init(frame: frame, paragraphs: paragraphs, pin: pin, transform: transform, layer: layer, anchor: transform == nil ? [first.x / unit, first.y / unit] : nil, group: drawing.group)]
        default:
            // 标签依次是正文、上标、下标
            guard let label = s.text, !label.isEmpty else { return }
            let units = Array(label.utf16), counts = s.numbers.map(Int.init)
            func part(_ i: Int) -> [WsdAtom] {
                guard counts.count == 3 else { return i == 0 ? units.map { .char($0, font: s.font) } : [] }
                return units.dropFirst(counts[..<i].reduce(0, +)).prefix(counts[i]).map { .char($0, font: s.font) }
            }
            var line = WsdLine()
            (line.font, line.atoms) = (s.font, part(0))
            var p = paragraph(line)
            // 图的边界算到字的边上，不是字的中心
            let half = Figure.halfSize(of: [p]).map { $0 * unit }
            for side in [-1.0, 1] { drawing.cover(WsdPoint(x: first.x + side * half[0], y: first.y + side * half[1])) }
            let sup = content(part(1), style: p.style), sub = content(part(2), style: p.style)
            if !sup.isEmpty || !sub.isEmpty { p.content.append(.script(sup: sup.isEmpty ? nil : sup, sub: sub.isEmpty ? nil : sub)) }
            drawing.figure.texts = (drawing.figure.texts ?? []) + [.init(frame: Array(frame.prefix(2)), paragraphs: [p], pin: [0.5, 0.5], layer: layer, group: drawing.group)]
        }
    }

    // MARK: 轨迹

    private static func number(_ v: Double) -> String { fixedText(v / WsdStyles.unitsPerPoint, 3) }
    private static func write(_ mark: String, _ points: [WsdPoint]) -> String { mark + " " + points.map { number($0.x) + " " + number($0.y) }.joined(separator: " ") + " " }

    private static func ellipse(_ a: WsdPoint, _ b: WsdPoint, _ t: Transform) -> String {
        let c = WsdPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), rx = abs(b.x - a.x) / 2, ry = abs(b.y - a.y) / 2, k = 0.5523
        func p(_ x: Double, _ y: Double) -> WsdPoint { t(WsdPoint(x: c.x + x * rx, y: c.y + y * ry)) }
        return write("M", [p(1, 0)]) + write("C", [p(1, k), p(k, 1), p(0, 1)]) + write("C", [p(-k, 1), p(-1, k), p(-1, 0)])
            + write("C", [p(-1, -k), p(-k, -1), p(0, -1)]) + write("C", [p(k, -1), p(1, -k), p(1, 0)]) + "Z"
    }

    /// 圆弧从 from 顺时针到 to，角度从正上方算起。
    private static func arc(_ c: WsdPoint, _ r: Double, from: Double, to: Double, _ t: Transform) -> [WsdPoint] {
        let sweep = WsdMarks.turn(to - from, over: 0)
        let count = max(Int((sweep / (.pi / 2)).rounded(.up)), 1), step = sweep / Double(count), k = 4 / 3 * tan(step / 4)
        func at(_ a: Double) -> WsdPoint { WsdPoint(x: c.x + r * sin(a), y: c.y - r * cos(a)) }
        func along(_ a: Double, _ d: Double) -> WsdPoint { let p = at(a); return WsdPoint(x: p.x + d * r * cos(a), y: p.y + d * r * sin(a)) }
        var out = [t(at(from))]
        for i in 0..<count {
            let a = from + Double(i) * step, b = a + step
            out += [t(along(a, k)), t(along(b, -k)), t(at(b))]
        }
        return out
    }

    private static func curves(_ p: [WsdPoint]) -> String {
        write("M", [p[0]]) + stride(from: 1, to: p.count - 2, by: 3).map { write("C", Array(p[$0..<($0 + 3)])) }.joined()
    }

    /// 经过各点的平滑曲线。控制点沿相邻两点连线的方向，长短按两边距离分（系数为推断）。
    private static func smooth(_ p: [WsdPoint]) -> [WsdPoint] {
        guard p.count > 2 else { return p.count == 2 ? [p[0], p[0], p[1], p[1]] : [] }
        var out = [p[0], p[0]]
        for i in 1..<(p.count - 1) {
            let (a, b, c) = (p[i - 1], p[i], p[i + 1]), d1 = hypot(b.x - a.x, b.y - a.y), d2 = hypot(c.x - b.x, c.y - b.y), k = 0.5 / max(d1 + d2, 1)
            out += [WsdPoint(x: b.x - (c.x - a.x) * k * d1, y: b.y - (c.y - a.y) * k * d1), b, WsdPoint(x: b.x + (c.x - a.x) * k * d2, y: b.y + (c.y - a.y) * k * d2)]
        }
        return out + [p[p.count - 1], p[p.count - 1]]
    }

    private static func edges(_ p: [WsdPoint], _ half: Double) -> [WsdPoint] {
        zip(p, p.dropFirst()).flatMap { a, b in
            let d = max(hypot(b.x - a.x, b.y - a.y), 1), n = WsdPoint(x: (b.y - a.y) / d * half, y: (a.x - b.x) / d * half)
            return [a, b].flatMap { [WsdPoint(x: $0.x + n.x, y: $0.y + n.y), WsdPoint(x: $0.x - n.x, y: $0.y - n.y)] }
        }
    }

    /// 转角换成圆弧的折线；half 不为 0 时是两侧各偏这么多的一条带子（圆角线和导管）。
    /// 半径是夹角 90° 时的，别的角度按比例折算（导管折算的是内侧），和 EE 一致
    private static func ribbon(_ p: [WsdPoint], radius: Double, half: Double, _ t: Transform) -> String {
        typealias Corner = (at: WsdPoint, u: WsdPoint, v: WsdPoint, turn: Double, radius: Double?)
        func far(_ a: WsdPoint, _ b: WsdPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }
        func unit(_ a: WsdPoint, _ b: WsdPoint) -> WsdPoint { let d = max(far(a, b), 1e-6); return WsdPoint(x: (b.x - a.x) / d, y: (b.y - a.y) / d) }
        func move(_ a: WsdPoint, _ u: WsdPoint, _ along: Double, _ side: Double = 0) -> WsdPoint { WsdPoint(x: a.x + u.x * along - u.y * side, y: a.y + u.y * along + u.x * side) }
        let isRound = half == 0 && p.count > 3 && p.first == p.last, inner = max(radius - half, 0)
        var corners: [Corner] = [], from = p[0]
        for i in 1..<(isRound ? p.count : max(p.count - 1, 1)) {
            let c = p[i], next = p[i + 1 < p.count ? i + 1 : 1], u = unit(from, c), v = unit(c, next)
            let turn = atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y), r = half + inner * (.pi - abs(turn)) / (.pi / 2), reach = r * tan(abs(turn) / 2)
            guard far(from, c) > 0, far(c, next) > 0 else { continue }
            // 圆弧放不下时 EE 不弯：线直接略过这一点，带子在这里断成尖角
            if abs(turn) < 1e-3 || reach > far(from, c) || reach > far(from, next) {
                if half > 0 { corners.append((c, u, v, turn, nil)); from = c }
                continue
            }
            corners.append((c, u, v, turn, r))
            from = move(c, v, reach)
        }
        /// 沿着折线走一遍，往左手边偏 half。回头走的时候 isBack，断开的地方仍按去的方向偏
        func side(_ p: [WsdPoint], _ corners: [Corner], last: WsdPoint, isBack: Bool) -> String {
            var out: [String] = []
            func to(_ q: WsdPoint) { out.append(write(out.isEmpty ? "M" : "L", [t(q)])) }
            if !isRound { to(move(p[0], unit(p[0], p[1]), 0, -half)) }
            for c in corners {
                guard let r = c.radius else { to(move(c.at, isBack ? c.v : c.u, 0, -half)); continue }
                let reach = r * tan(abs(c.turn) / 2), k = 4 / 3 * tan(abs(c.turn) / 4) * (r + (c.turn > 0 ? half : -half))
                let a = move(c.at, c.u, -reach, -half), b = move(c.at, c.v, reach, -half)
                to(a)
                out.append(write("C", [t(move(a, c.u, k)), t(move(b, c.v, -k)), t(b)]))
            }
            if !isRound { to(move(p[p.count - 1], last, 0, -half)) }
            return out.joined()
        }
        let there = side(p, corners, last: unit(from, p[p.count - 1]), isBack: false)
        guard half > 0 else { return there + (isRound ? "Z" : "") }
        func minus(_ u: WsdPoint) -> WsdPoint { WsdPoint(x: -u.x, y: -u.y) }
        let back = side(p.reversed(), corners.reversed().map { ($0.at, minus($0.v), minus($0.u), -$0.turn, $0.radius) }, last: minus(unit(p[0], p[1])), isBack: true)
        return there + "L" + back.dropFirst() + "Z"
    }

    /// 墙的轮廓。每一段只算横的或竖的，转角往两个方向各让半个厚度，斜的墙两头也是平的；和前一段同方向的点略过
    private static func wall(_ p: [WsdPoint], half: Double) -> [WsdPoint] {
        func way(_ a: WsdPoint, _ b: WsdPoint) -> WsdPoint { abs(b.x - a.x) > abs(b.y - a.y) ? WsdPoint(x: b.x < a.x ? -1 : 1, y: 0) : WsdPoint(x: 0, y: b.y < a.y ? -1 : 1) }
        var one: [WsdPoint] = [], other: [WsdPoint] = []
        /// u 是左手边，w 是往前（往后）让的方向
        func add(_ c: WsdPoint, _ u: WsdPoint, _ w: WsdPoint) {
            one.append(WsdPoint(x: c.x + (u.y + w.x) * half, y: c.y + (-u.x + w.y) * half))
            other.append(WsdPoint(x: c.x + (-u.y + w.x) * half, y: c.y + (u.x + w.y) * half))
        }
        var d = way(p[0], p[1])
        add(p[0], d, WsdPoint(x: -d.x, y: -d.y))
        for i in 1..<max(p.count - 1, 1) {
            let next = way(p[i], p[i + 1])
            guard next != d, next != WsdPoint(x: -d.x, y: -d.y) else { continue }
            one.append(WsdPoint(x: p[i].x + (d.y + next.y) * half, y: p[i].y - (d.x + next.x) * half))
            other.append(WsdPoint(x: p[i].x - (d.y + next.y) * half, y: p[i].y + (d.x + next.x) * half))
            d = next
        }
        add(p[p.count - 1], d, d)
        return one + other.reversed()
    }

    /// 一条线段的轨迹，以及它经过的点。不认识的返回 nil。
    private static func trace(_ s: WsdSegment, _ t: Transform) -> (String, [WsdPoint])? {
        let p = s.points.map { t($0) }
        func box() -> [WsdPoint] {
            let a = s.points[0], b = s.points[1]
            return [a, WsdPoint(x: b.x, y: a.y), b, WsdPoint(x: a.x, y: b.y)].map { t($0) }
        }
        func lines(_ p: [WsdPoint], closed: Bool) -> (String, [WsdPoint]) { (write("M", [p[0]]) + write("L", Array(p.dropFirst())) + (closed ? "Z" : ""), p) }
        switch s.kind {
        case 0x4701, 0x4704: return p.count > 1 ? lines(p, closed: false) : nil
        case 0x4705:
            guard s.points.count > 1, let radius = s.numbers.first else { return nil }
            return (ribbon(s.points, radius: radius, half: 0, t), p)
        case 0x4489:
            guard s.points.count > 1, s.numbers.count == 2, s.numbers[1] > 0 else { return nil }
            return (ribbon(s.points, radius: s.numbers[0], half: s.numbers[1] / 2, t), edges(s.points, s.numbers[1] / 2).map { t($0) })
        case 0x4488:
            guard s.points.count > 1, let size = s.numbers.first, size > 0 else { return nil }
            return lines(wall(s.points, half: size / 2).map { t($0) }, closed: true)
        // 光线放在路径里时就是一条折线，箭头归整条路径管
        case 0x5004: return p.count > 1 ? lines(p, closed: false) : nil
        case 0x4702: return p.count > 1 ? lines(p, closed: p.count > 2) : nil
        case 0x4281, 0x4283:
            guard p.count > 1 else { return nil }
            let corners = box(), radius = s.kind == 0x4283 ? s.numbers.max() ?? 0 : 0
            guard radius > 0 else { return lines(corners, closed: true) }
            var path = ""
            // 四个角各有自己的半径，顺序和四个顶点一样；先在图形自己的坐标里算好再变形
            let (p0, p2) = (s.points[0], s.points[1]), plain = [p0, WsdPoint(x: p2.x, y: p0.y), p2, WsdPoint(x: p0.x, y: p2.y)]
            for (i, c) in plain.enumerated() {
                let r0 = i < s.numbers.count ? s.numbers[i] : 0
                func toward(_ q: WsdPoint, _ part: Double) -> WsdPoint {
                    let d = max(hypot(q.x - c.x, q.y - c.y), 1), r = min(r0, d / 2) / d * part
                    return t(WsdPoint(x: c.x + (q.x - c.x) * r, y: c.y + (q.y - c.y) * r))
                }
                let from = plain[(i + 3) % 4], to = plain[(i + 1) % 4], k = 1 - 0.5523
                path += write(i == 0 ? "M" : "L", [toward(from, 1)])
                if r0 > 0 { path += write("C", [toward(from, k), toward(to, k), toward(to, 1)]) }
            }
            return (path + "Z", corners)
        case 0x4285: return p.count > 1 ? (ellipse(s.points[0], s.points[1], t), box()) : nil
        case 0x4284:
            guard s.numbers.count > 2 else { return nil }
            let (r, x, y) = (s.numbers[0], s.numbers[1], s.numbers[2])
            let a = WsdPoint(x: x - r, y: y - r), b = WsdPoint(x: x + r, y: y + r)
            return (ellipse(a, b, t), [a, b].map { t($0) })
        case 0x4282, 0x42c1, 0x4306, 0x4307:
            guard let center = s.points.last, s.numbers.count > 2 else { return nil }
            guard s.numbers[0] > 0 else { return p.count > 2 ? lines(Array(p.dropLast()), closed: false) : nil }
            // 从第一个角度画到第二个，标志为 1 的顺时针
            let isForward = s.flag & 1 != 0
            let clockwise = arc(center, s.numbers[0], from: s.numbers[isForward ? 1 : 2], to: s.numbers[isForward ? 2 : 1], t), points = isForward ? clockwise : clockwise.reversed()
            let ends = WsdPoint.onCurve(points)
            return s.kind == 0x4282 ? (curves(points) + write("L", [t(center)]) + "Z", ends + [t(center)]) : (curves(points), ends)
        case 0x4286:
            // 个数里起点算了两次：记 6 的是五边形
            let n = Int(s.flag) - 1
            guard let c = s.points.first, s.numbers.count > 1, n > 2 else { return nil }
            return lines((0..<n).map { i in
                let a = s.numbers[0] + Double(i) * 2 * .pi / Double(n)
                return t(WsdPoint(x: c.x + s.numbers[1] * sin(a), y: c.y - s.numbers[1] * cos(a)))
            }, closed: true)
        case 0x4087:
            // 角的个数是（记的数 − 1）÷ 2，里外交替
            let n = (Int(s.flag) - 1) / 2
            guard let c = s.points.first, s.numbers.count > 3, n > 1 else { return nil }
            return lines((0..<2 * n).map { i in
                let a = s.numbers[i % 2 * 2] + Double(i / 2) * 2 * .pi / Double(n), r = s.numbers[i % 2 * 2 + 1]
                return t(WsdPoint(x: c.x + r * sin(a), y: c.y - r * cos(a)))
            }, closed: true)
        case 0x4703:
            guard p.count >= 4, p.count % 3 == 1 else { return p.count > 1 ? lines(p, closed: false) : nil }
            return (curves(p), WsdPoint.onCurve(p))
        case 0x4708:
            let points = smooth(p)
            return points.isEmpty ? nil : (curves(points), WsdPoint.onCurve(points))
        default: return nil
        }
    }
}

extension WsdStyles {
    /// 图案的间距编号换成毫米：0–6 每级 0.5 毫米，再往上每级 1 毫米（读自 EE 导出的 PDF，试了 20 个编号）
    static func spacing(_ code: UInt8) -> Double { code <= 6 ? 1 + Double(code) / 2 : Double(code) - 2 }

    /// 纯色以外的填充：不透明度、图案、渐变。scale 是图形放大的倍数，图案的间距跟着变
    func shade(_ shape: inout Figure.Shape, _ paint: WsdPaint, scheme: [UInt32], scale: Double) {
        if paint.opacity < 255 { shape.opacity = Double(paint.opacity) / 255 }
        // 颜色自己也带不透明度，两处记的是同一个数
        if paint.colors.isEmpty, let value = paint.color, let hex = shadedColor(value, scheme: scheme), hex.count == 9, let alpha = UInt8(hex.suffix(2), radix: 16) {
            shape.opacity = min(shape.opacity ?? 1, Double(alpha) / 255)
        }
        if paint.kind == 2 { shape.pattern = .hatch }
        if paint.kind == 0x14 {
            // 编号 0、1、10 对照 EE 画面确认，其余按斜线画
            shape.pattern = paint.pattern == 1 ? .backHatch : paint.pattern == 10 ? .cross : .hatch
            shape.back = color(paint.back, scheme: scheme)
            shape.spacing = Self.spacing(paint.spacing) * 72 / 25.4 * scale
        }
        if paint.colors.count > 1 {
            // Wine 里的 EE 不画渐变，方向按数据推断
            var colors = paint.colors.map { shadedColor($0, scheme: scheme) ?? "#FFFFFF" }
            if !paint.blends.isEmpty { colors = paint.blends.map { Self.mix(colors[0], colors[1], $0) } }
            shape.gradient = .init(colors: colors, stops: paint.stops, angle: paint.angle)
        }
    }
}

extension WsdStyles {
    private static func mix(_ a: String, _ b: String, _ part: Double) -> String {
        func bytes(_ hex: String) -> [Double] { let v = Array(hex.dropFirst()) + ["F", "F"]; return (0..<4).map { Double(UInt8(String(v[($0 * 2)...($0 * 2 + 1)]), radix: 16) ?? 0) } }
        return "#" + zip(bytes(a), bytes(b)).map { hexText(Int(($0 + ($1 - $0) * min(max(part, 0), 1)).rounded()), 2) }.joined()
    }
}

extension Figure {
    mutating func move(_ dx: Double, _ dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        grid?.move(dx, dy)
        for i in shapes.indices {
            shapes[i].points = shapes[i].points.map { [$0[0] + dx, $0[1] + dy] }
            if shapes[i].pattern != nil { shapes[i].phase = [(shapes[i].phase?[0] ?? 0) + dx, (shapes[i].phase?[1] ?? 0) + dy] }
            guard let path = shapes[i].path else { continue }
            var isX = true
            shapes[i].path = path.split(separator: " ").map { word in
                guard let v = Double(word) else { isX = true; return String(word) }
                defer { isX.toggle() }
                return fixedText(v + (isX ? dx : dy), 3)
            }.joined(separator: " ")
        }
        for i in (links ?? []).indices { links![i].origin[0] += dx; links![i].origin[1] += dy }
        for i in (pictures ?? []).indices { pictures![i].frame[0] += dx; pictures![i].frame[1] += dy }
        for i in (texts ?? []).indices { texts![i].frame[0] += dx; texts![i].frame[1] += dy; texts![i].anchor = texts![i].anchor.map { [$0[0] + dx, $0[1] + dy] } }
    }
}
