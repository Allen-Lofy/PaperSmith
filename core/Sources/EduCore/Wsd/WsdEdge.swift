import CoreBase
/// 编号花边。路径已经在标签的局部坐标里，只有编号锚点还要乘变换矩阵。
struct WsdEdge: Equatable, Sendable {
    struct Path: Equatable, Sendable {
        var points: [WsdPoint], types: [UInt8]
        var stroke: UInt32?, fill: WsdPaint?, width: UInt16
        var dashed: Bool
    }
    var paths: [Path] = []
    var flags: UInt16 = 0, textEnd = 0
    var cuts: [Int] = []
    var numberFont: UInt16 = 0, textFont: UInt16 = 0
    /// 占位范围：左、上、右、下
    var box = [0, 0, 0, 0]
    var size = 0, baseline = 0, textX = 0
    /// 编号的中点和基线；numberRoom 是花边给编号留的宽度，以字宽计
    var numberX = 0.0, numberY = 0.0, numberRoom = 0.0
}

extension WsdReader {
    mutating func edge() throws -> WsdEdge {
        var edge = WsdEdge()
        try skip(1)
        try edgeGroup(&edge)
        let m = try matrix()
        edge.flags = try u16()
        edge.size = try i32()
        edge.numberRoom = Double(try u16()) / 100
        let x = Double(try i32()), y = Double(try i32())
        edge.numberX = m.a * x + m.c * y + m.x
        edge.numberY = m.b * x + m.d * y + m.y
        edge.baseline = try i32()
        edge.textX = try i32()
        edge.textEnd = try i32()
        edge.box = try (0..<4).map { _ in try i32() }
        edge.numberFont = try u16()
        edge.textFont = try u16()
        edge.cuts = try (0..<(try u16())).map { _ in try i32() }
        return edge
    }

    private mutating func edgeGroup(_ edge: inout WsdEdge) throws {
        try within("花边") { r in
            for _ in 0..<(try r.count16()) {
                switch try r.u8() {
                case 1: try r.edgeGroup(&edge)
                case 2:
                    let bits = try r.u16()
                    let stroke = bits & 0x1000 != 0 ? try r.u32() : nil
                    let width = try r.u16()
                    let fill = bits & 0x2000 != 0 ? try r.brush(r.u8()) : nil
                    let n = try r.i16()
                    guard n > 0 else { continue }
                    let points = try (0..<n).map { _ in WsdPoint(x: Double(try r.i32()), y: Double(try r.i32())) }
                    let types = Array(try r.take(n))
                    edge.paths.append(.init(points: points, types: types, stroke: stroke, fill: fill, width: width, dashed: bits & 15 != 0))
                default: throw r.damaged()
                }
            }
        }
    }
}

extension Paragraph {
    var wsdLabelKey: UInt16 {
        let category = question.map { $0.category.rawValue + 1 } ?? 0
        return UInt16(WsdImport.kindCode(kind)) | UInt16(clamping: level) << 8 | UInt16(category) << 12
    }
}

extension WsdSource {
    /// 两段的底框是不是同一个：底框样式的编号相同，又在正文的同一格里。改过底框的段落返回 nil
    public func sharesFrame(_ p: Paragraph, _ q: Paragraph) -> Bool? {
        guard let a = origins[p.id], let b = origins[q.id] else { return nil }
        for (origin, now) in [(a, p), (b, q)] where origin.paragraph.style.fill != now.style.fill || origin.paragraph.style.frame != now.style.frame { return nil }
        return a.cell == b.cell && file.styles.paragraphs[a.line.style]?.block == file.styles.paragraphs[b.line.style]?.block
    }

    /// 自动标签不受段落缩进影响
    public func isAutomaticLabel(_ p: Paragraph) -> Bool { p.item == .label && origins[p.id]?.paragraph.item == ItemKind.none }
}

extension WsdEdge {
    static let options: [(Ornament.Option, UInt16)] = [
        (.cutsAtNumber, 0x10), (.cutsTextLeft, 0x20), (.cutsTextRight, 0x40), (.usesExtraCuts, 0x80), (.widensNumber, 0x100),
        (.widensText, 0x200), (.fillsWidth, 0x400), (.hidesAffixes, 0x1000), (.sharesBaseline, 0x2000),
    ]
    /// 1 为分散对齐，按左对齐处理
    static let aligns: [TextAlign] = [.left, .left, .center, .right]

    /// 换成文档自己的装饰，颜色按配色方案定下来
    func ornament(_ styles: WsdStyles, map: WsdMap, scheme: [UInt32]) -> Ornament? {
        guard size > 0, box[2] > box[0], box[3] > box[1] else { return nil }
        let unit = WsdStyles.unitsPerPoint
        func points(_ v: Int) -> Double { Double(v) / unit }
        var o = Ornament()
        (o.size, o.numberRoom, o.number) = (Double(size) / 100, numberRoom, [numberX / unit, numberY / unit])
        (o.text, o.baseline, o.frame, o.cuts) = ([points(textX), points(textEnd)], points(baseline), box.map(points), cuts.map(points))
        (o.align, o.options) = (Self.aligns[Int(flags & 3)], Set(Self.options.filter { flags & $0.1 != 0 }.map(\.0)))
        o.numberFont = format(numberFont, styles, map: map, scheme: scheme)
        if flags & 8 != 0 { o.textFont = format(textFont, styles, map: map, scheme: scheme) }
        for path in paths {
            let stroke = path.stroke.flatMap { styles.color($0, scheme: scheme) }
            let fill = path.fill?.color.flatMap { styles.color($0, scheme: scheme) }
            guard stroke != nil || fill != nil || path.fill?.colors.isEmpty == false else { continue }
            var trace = FigureTrace("")
            for (point, kind) in zip(path.points, path.types) {
                let at = [point.x / unit, point.y / unit]
                switch kind & 7 {
                case 0: trace.steps.append(("M", [at]))
                case 1: trace.steps.append(("L", [at]))
                case 3:
                    if let last = trace.steps.last, last.command == "C", last.points.count < 3 { trace.steps[trace.steps.count - 1].points.append(at) } else { trace.steps.append(("C", [at])) }
                default: continue
                }
                if kind & 0x80 != 0 { trace.steps.append(("Z", [])) }
            }
            var shape = Figure.Shape(kind: .path, dashed: path.dashed ? true : nil, path: trace.text, width: stroke == nil ? 0 : Double(path.width) / unit, color: stroke, fill: fill)
            if let paint = path.fill { styles.shade(&shape, paint, scheme: scheme, scale: 1) }
            o.shapes.append(shape)
        }
        return o.shapes.isEmpty ? nil : o
    }

    private func format(_ id: UInt16, _ styles: WsdStyles, map: WsdMap, scheme: [UInt32]) -> TextFormat? {
        guard let font = styles.fonts[id] else { return nil }
        let face = styles.names(font, map: map)
        var format = TextFormat()
        (format.cjkFont, format.latinFont, format.bold, format.italic) = (map.cjk(face.cjk), map.latin(face.latin), font.isBold, font.isItalic)
        format.color = font.color.flatMap { styles.color($0, scheme: scheme) } ?? "#000000"
        return format
    }
}

extension WsdWriter {
    /// 写一条自己做的花边：全部路径放在一层，变形写成不变
    mutating func edge(_ e: WsdEdge) {
        u8(1)
        u16(UInt16(e.paths.count))
        for path in e.paths {
            u8(2)
            u16((path.dashed ? 1 : 0) | (path.stroke == nil ? 0 : 0x1000) | (path.fill == nil ? 0 : 0x2000))
            if let stroke = path.stroke { u32(stroke) }
            u16(path.width)
            if let fill = path.fill { paint(fill, over: path.points) }
            i16(path.points.count)
            for p in path.points { i32(Int(p.x)); i32(Int(p.y)) }
            raw(path.types)
        }
        matrix(WsdMatrix())
        u16(e.flags)
        i32(e.size)
        u16(UInt16((e.numberRoom * 100).rounded()))
        for v in [Int(e.numberX), Int(e.numberY), e.baseline, e.textX, e.textEnd] + e.box { i32(v) }
        u16(e.numberFont)
        u16(e.textFont)
        u16(UInt16(e.cuts.count))
        e.cuts.forEach { i32($0) }
    }

    /// 纯色、图案、渐变。渐变的标志、中心和范围照样本的写法
    private mutating func paint(_ p: WsdPaint, over points: [WsdPoint]) {
        raw([p.kind, p.opacity])
        switch p.kind {
        case 0x14:
            raw([0, p.pattern, 0])
            u32(p.color ?? 0)
            u32(p.back)
            u8(p.spacing)
        case 0x13:
            u8(0)
            u32(0x0101_0020)
            i32(p.colors.count)
            p.colors.forEach { u32($0) }
            p.stops.forEach { float($0) }
            float(0.5)
            float(0.5)
            u16(UInt16(clamping: Int(p.angle)))
            for v in [points.map(\.x).min(), points.map(\.y).min(), points.map(\.x).max(), points.map(\.y).max()] { i32(Int(v ?? 0)) }
        default: u32(p.color ?? 0)
        }
    }
}

extension WsdEdge {
    /// 由文档的装饰换来，两种字体由调用者先定好。路径点数超过文件格式的上限时返回 nil
    init?(_ o: Ornament, numberFont: UInt16, textFont: UInt16) {
        let unit = WsdStyles.unitsPerPoint
        func whole(_ v: Double) -> Int { Int((v * unit).rounded()) }
        (size, numberRoom) = (Int((o.size * 100).rounded()), min(max(o.numberRoom, 0), 600))
        (numberX, numberY, baseline) = (Double(whole(o.number[0])), Double(whole(o.number[1])), whole(o.baseline))
        (textX, textEnd, box, cuts) = (whole(o.text[0]), whole(o.text[1]), o.frame.map(whole), o.cuts.map(whole))
        flags = Self.options.reduce(4) { o.options.contains($1.0) ? $0 | $1.1 : $0 } | (o.align == .center ? 2 : o.align == .right ? 3 : 0) | (o.textFont == nil ? 0 : 8)
        (self.numberFont, self.textFont) = (numberFont, textFont)
        for shape in o.shapes {
            var points: [WsdPoint] = [], types: [UInt8] = []
            for step in FigureTrace(shape.path ?? "").steps {
                if step.command == "Z" { if !types.isEmpty { types[types.count - 1] |= 0x80 }; continue }
                for p in step.points {
                    points.append(WsdPoint(x: Double(whole(p[0])), y: Double(whole(p[1]))))
                    types.append(step.command == "M" ? 0 : step.command == "C" ? 3 : 1)
                }
            }
            guard !points.isEmpty else { continue }
            guard points.count <= Int(Int16.max) else { return nil }
            var paint: WsdPaint?
            let opacity = UInt8((min(max(shape.opacity ?? 1, 0), 1) * 255).rounded())
            if let gradient = shape.gradient, gradient.colors.count > 1 {
                paint = WsdPaint(kind: 0x13, opacity: opacity, colors: gradient.colors.map(WsdStyles.shadedValue), stops: gradient.stops, angle: gradient.angle)
            } else if let fill = shape.fill {
                paint = WsdPaint(kind: 1, color: WsdStyles.value(fill), opacity: opacity)
                if let pattern = shape.pattern {
                    (paint!.kind, paint!.pattern) = (0x14, pattern == .hatch ? 0 : pattern == .backHatch ? 1 : 10)
                    paint!.back = shape.back.map { WsdStyles.value($0) } ?? 0
                    let step = (shape.spacing ?? 4) * 25.4 / 72
                    paint!.spacing = (0...255).min { abs(WsdStyles.spacing($0) - step) < abs(WsdStyles.spacing($1) - step) } ?? 0
                }
            }
            let width = shape.width ?? 0.8
            paths.append(.init(points: points, types: types, stroke: width > 0 ? WsdStyles.value(shape.color ?? "#1A1A1A") : nil, fill: paint, width: UInt16(clamping: whole(width)), dashed: shape.dashed == true || shape.dash != nil))
        }
        guard !paths.isEmpty, paths.count <= Int(Int16.max) else { return nil }
    }
}
