import CoreBase
/// 新建的表格和配图写成 .wsd 的对象。含义未解的字节照抄真实文件里的取值。
extension WsdExport {
    // MARK: 表格

    mutating func newTable(_ table: Table, _ style: ParagraphStyle) -> WsdObject? {
        let unit = WsdStyles.unitsPerPoint, version = source.file.version, total = table.widths.reduce(0, +)
        guard total > 0, !table.cells.isEmpty else { issue("空的表格"); return nil }
        let scale = table.fillsWidth == true || total > room ? room / total : 1
        let widths = table.widths.map { Int(($0 * scale * unit).rounded()) }
        var w = WsdWriter(version: version)
        write(table, widths: widths, scale: scale, into: &w)
        // 表格左边到对齐位置的距离，最低两位：1 左，2 中，3 右
        let align = table.align ?? style.align, whole = widths.reduce(0, +)
        w.i32(align == .center ? -whole / 2 & ~3 | 2 : align == .right ? -whole & ~3 | 3 : 1)
        w.raw([0, 0, 0, 0, 0])
        w.u32((table.fillsWidth == true ? 0x28000 : 0x8000) | (table.repeatsHeader == true ? WsdTable.repeatsHeader : 0))
        (table.margins ?? Table.defaultMargins).forEach { w.i16(Int(($0 * unit).rounded())) }
        w.u16(0xffff)
        return WsdObject(kind: WsdKind.table, marker: 6, tail: w.bytes)
    }

    /// 页眉、页脚的一张表：类型号 0x180 平常，0x380 偶数页（见样本）；首页的样本里没有，也写 0x380
    mutating func runningTable(_ table: Table, kind: UInt16) -> [UInt8] {
        var w = WsdWriter(version: source.file.version)
        w.u16(kind)
        let total = table.widths.reduce(0, +)
        guard total > 0, !table.cells.isEmpty else { issue("空的页眉页脚"); return [] }
        let scale = room / total
        write(table, widths: table.widths.map { Int(($0 * scale * WsdStyles.unitsPerPoint).rounded()) }, scale: scale, isWide: true, into: &w)
        return w.bytes
    }

    /// 单元格、行高和列宽
    private mutating func write(_ table: Table, widths: [Int], scale: Double, isWide: Bool = false, into w: inout WsdWriter) {
        let unit = WsdStyles.unitsPerPoint, version = source.file.version
        w.i32(table.cells.count)
        w.u16(UInt16(table.widths.count))
        w.u16(UInt16(table.heights.count))
        let outer = room
        defer { room = outer }
        for cell in table.cells {
            let padding = table.padding ?? Table.defaultPadding
            room = table.widths[cell.column..<cell.columnEnd].reduce(0, +) * scale - padding[0] - padding[2]
            // 内容上下居中
            w.u16(0x10)
            w.raw(paragraphs(cell.paragraphs.enumerated().map { ($0.offset, $0.element) }))
            w.u16(0xffff)
            if version >= 0x2000331 { w.u8(0) }
            for v in [0, cell.column, cell.row, cell.columnEnd, cell.rowEnd] { w.u16(UInt16(v)) }
            w.u16(cellStyle(cell))
            // 和正文一样的单元格后面还有分栏设置
            if isWide { w.raw([0xb8, 0x0b, 0]) }
        }
        w.i32(0)
        for v in table.padding ?? Table.defaultPadding { w.i16(Int((v * unit).rounded())) }
        w.u16(0)
        widths.forEach { w.i32($0) }
        table.heights.forEach { w.i32(Int(($0 * unit).rounded())) }
    }

    private mutating func cellStyle(_ cell: Table.Cell) -> UInt16 {
        var style = WsdStyles.CellStyle()
        for side in style.lines.indices {
            guard let line = cell.line(side) else { continue }
            let isPlain = line == .standard, width = (line.width * WsdStyles.unitsPerPoint / 40).rounded()
            style.lines[side] = .init(kind: 1, width: isPlain ? 2 : UInt8(min(max(width, 1), 255)), color: isPlain ? 0xff01 : WsdStyles.value(line.color))
        }
        style.fill = cell.fill.map { WsdStyles.value($0) }
        return Self.id(style, &reader.file.styles.cells, &newCells)
    }

    // MARK: 配图

    /// 随文的写成行内画布，指定了位置的写成浮动画布。
    mutating func newFigure(_ key: String) -> WsdObject? {
        guard var figure = document.figures[key] else { issue("找不到配图“\(key)”"); return nil }
        if figure.isPartial == true { issue("有内容没能显示的配图") }
        for link in figure.links ?? [] {
            guard let (picture, png) = WsdLink.stamp(link, in: figure) else { continue }
            figure.pictures = (figure.pictures ?? []) + [picture]
            stamps[picture.name] = png
        }
        if let media = figure.media, let png = WsdLink.png(media, Figure.Media.keyword) {
            let name = "\(Figure.Media.keyword)-\(UUID().uuidString)"
            figure.pictures = (figure.pictures ?? []) + [.init(name: name, frame: [figure.width / 2, figure.height / 2, 0.3, 0.3])]
            stamps[name] = png
        }
        let unit = WsdStyles.unitsPerPoint, scale = figure.width > room ? room / figure.width : 1
        var canvas = Canvas(version: source.file.version, scale: unit * scale)
        write(figure, into: &canvas)
        if figure.offset == nil, !figure.shapes.isEmpty || figure.texts?.isEmpty == false {
            // EE 的行内画布总是图形的范围四周各加 1 毫米，整个图挪到那个位置再写一遍
            let shift = [canvas.low.x, canvas.low.y].map { (400 - $0) / (unit * scale) }
            if canvas.count > 0 {
                var moved = figure
                moved.move(shift[0], shift[1])
                figure.grid = moved.grid
                canvas = Canvas(version: source.file.version, scale: unit * scale)
                write(moved, into: &canvas)
            }
        }
        guard canvas.count > 0 else { issue("空的配图"); return nil }

        var w = WsdWriter(version: source.file.version)
        // 只有照片的行内画布不设 0x1000，否则 EE 会在四周各加 1 毫米；有图形的必须留出这 1 毫米
        let isPicture = figure.offset == nil && figure.shapes.isEmpty && (figure.texts ?? []).isEmpty
        if let offset = figure.offset {
            // EE 从图形实际的左上角量，画的时候往右让 1 毫米；最低两位指明以哪边为准。
            // offset 是页面空间坐标，不应随超栏宽时的图内 scale 缩放。
            let side = figure.side == .center ? 2 : figure.side == .right ? 3 : 1
            w.i32(Int(offset[0] * unit + canvas.low.x - 400) & ~3 | side)
            w.i32(Int(offset[1] * unit + canvas.low.y) & ~3)
        } else {
            w.u16(0)
            w.u16(0)
        }
        w.raw([0x20, 0x20, 0xff, 0xff])
        (figure.grid ?? .standard).write(&w, scale: unit * scale)
        w.u32(isPicture ? 0 : figure.offset == nil ? 0x1000 : figure.wraps == true ? Self.wrap(figure.beside) : figure.isInFront == true ? 0x100d : 0x100e)
        w.i32(0)
        w.i32(canvas.count)
        w.raw(canvas.shapes.bytes)
        if isPicture {
            w.raw([UInt8](repeating: 0, count: 8))
        } else {
            let center = [canvas.low.x + canvas.high.x, canvas.low.y + canvas.high.y].map { Int(($0 / 2).rounded()) }
            for _ in 0..<2 { center.forEach { w.i32($0) } }
        }
        w.u8(0)
        guard figure.offset == nil else { return WsdObject(kind: WsdKind.canvas, marker: 5, tail: w.bytes) }
        w.i32(0)
        return WsdObject(kind: WsdKind.embedder, marker: 8, tail: Array(w.bytes.dropFirst(4)))
    }

    private static func wrap(_ beside: Figure.Beside?) -> UInt32 {
        switch beside { case nil: 0x100c; case Figure.Beside.none?: 0x1009; case .left?: 0x100a; case .right?: 0x100b }
    }

    /// 正在写的画布：图形的字节，以及图形的左上角（算法和读入时相同）
    struct Canvas {
        var shapes: WsdWriter, count = 0, scale: Double
        var low = WsdPoint(x: .infinity, y: .infinity), high = WsdPoint(x: -.infinity, y: -.infinity)
        init(version: UInt32, scale: Double) { (shapes, self.scale) = (WsdWriter(version: version), scale) }

        mutating func point(_ x: Double, _ y: Double, covers: Bool = true) {
            shapes.i32(Int((x * scale).rounded()))
            shapes.i32(Int((y * scale).rounded()))
            if covers { cover(x, y) }
        }
        mutating func cover(_ x: Double, _ y: Double) {
            low = WsdPoint(x: min(low.x, x * scale), y: min(low.y, y * scale))
            high = WsdPoint(x: max(high.x, x * scale), y: max(high.y, y * scale))
        }
        /// 图片、文本框的变形和两个对角。points 为后面点的个数，多出来的由调用者写
        mutating func frame(_ f: [Double], _ transform: [Double]?, points: UInt16 = 2) {
            guard let t = transform else {
                shapes.u8(0)
                shapes.u16(points)
                point(f[0], f[1])
                point(f[0] + f[2], f[1] + f[3])
                return
            }
            shapes.matrix(WsdMatrix(a: t[0], b: t[1], c: t[2], d: t[3], x: f[0] * scale, y: f[1] * scale))
            for p in [[0, 0], [f[2], 0], [0, f[3]], [f[2], f[3]]] { cover(f[0] + t[0] * p[0] + t[2] * p[1], f[1] + t[1] * p[0] + t[3] * p[1]) }
            shapes.u16(points)
            point(0, 0, covers: false)
            point(f[2], f[3], covers: false)
        }
        /// 矩形类图形记着的宽高比
        mutating func ratio(_ p: [[Double]]) {
            shapes.u8(0)
            shapes.float(abs(p[1][0] - p[0][0]) / max(abs(p[1][1] - p[0][1]), 0.01))
        }
        /// 图形类型、标志，和后面固定的 ffff
        mutating func begin(_ kind: UInt16, _ flags: UInt32) {
            count += 1
            shapes.u16(kind)
            shapes.u32(flags)
            shapes.u16(0xffff)
        }
        mutating func line(_ color: UInt32, dash: UInt32 = 0, width: Int = 80) {
            shapes.u32(color)
            shapes.u32(dash)
            shapes.i32(width)
        }
    }

    mutating func write(_ figure: Figure, into canvas: inout Canvas) {
        let elements = figure.elements
        var i = 0
        while i < elements.count {
            // 相邻的同组元素写成一个组合；中间夹着别的东西时各写各的，次序不能乱
            let group = elements[i].group, end = group == nil ? i + 1 : elements[i...].firstIndex { $0.group != group } ?? elements.count
            if end - i > 1 {
                let count = canvas.count, b = Figure.bounds(of: Array(elements[i..<end])) ?? [0, 0, 0, 0], box = [[b[0], b[1]], [b[2], b[3]]]
                canvas.begin(0x3008, 0x0407_0407)
                canvas.shapes.u16(0xb001)
                canvas.shapes.u8(0)
                canvas.shapes.u16(2)
                box.forEach { canvas.point($0[0], $0[1], covers: false) }
                canvas.ratio(box)
                canvas.shapes.raw([UInt8](repeating: 0, count: 8))
                canvas.line(0xff01)
                canvas.shapes.u16(UInt16(clamping: end - i))
                for element in elements[i..<end] { write(element, into: &canvas) }
                canvas.shapes.u8(0)
                canvas.shapes.u16(0)
                canvas.count = count + 1
            } else {
                write(elements[i], into: &canvas)
            }
            i = end
        }
        if !figure.labels.isEmpty { issue("没有换成文字的图中标注") }
    }

    private mutating func write(_ element: Figure.Element, into canvas: inout Canvas) {
        switch element {
        case .shape(let s): write(s, into: &canvas)
        case .picture(let p): write(p, into: &canvas)
        case .text(let t): write(t, into: &canvas)
        }
    }

    private mutating func write(_ shape: Figure.Shape, into canvas: inout Canvas) {
        guard shape.gradient == nil else { return issue("图形的渐变填充") }
        let tracks = Self.tracks(shape), width = shape.width ?? 0.8
        guard !tracks.isEmpty else { return }
        let isClosed = tracks.contains(where: \.isClosed) || shape.fill != nil || shape.kind == .circle
        canvas.begin(0x330f, isClosed ? 0x0407_10cf : 0x0407_00ff)
        // 0x2200 为两端圆头，虚线不用
        let dash = shape.dash.flatMap { d in WsdStyles.dashes.first { $0.value == d }?.key } ?? (shape.dashed == true || shape.dash != nil ? 3 : 0)
        canvas.line(width > 0 ? WsdStyles.value(shape.color ?? "#1A1A1A") : 0, dash: UInt32(dash) | (isClosed || dash != 0 ? 0 : 0x2200), width: Int((width * canvas.scale).rounded()))
        if !isClosed {
            // 高字节 4 为没有特别的线帽，低字节 4 为箭头
            canvas.shapes.u16(shape.kind == .arrow && shape.startsWithArrow == true ? 0x404 : 0x400)
            canvas.shapes.u16(shape.kind == .arrow ? 0x404 : 0x400)
        }
        canvas.shapes.u8(shape.fill != nil ? 0x10 : 0)
        canvas.shapes.u16(UInt16(tracks.count))
        for track in tracks {
            canvas.shapes.i32(track.segments.count)
            for segment in track.segments {
                canvas.shapes.u16(segment.kind)
                canvas.shapes.u8(0)
                canvas.shapes.u16(UInt16(clamping: segment.points.count))
                for p in segment.points { canvas.point(p[0], p[1], covers: segment.kind != 0x4703) }
                if segment.kind == 0x4281 { canvas.ratio(segment.points) }
                if segment.kind == 0x4703 { WsdPoint.onCurve(segment.points.map { WsdPoint(x: $0[0], y: $0[1]) }).forEach { canvas.cover($0.x, $0.y) } }
            }
        }
        if let fill = shape.fill {
            let opacity = UInt8((min(max(shape.opacity ?? 1, 0), 1) * 255).rounded())
            if let pattern = shape.pattern {
                canvas.shapes.raw([0x14, opacity, 0, pattern == .hatch ? 0 : pattern == .backHatch ? 1 : 10, 0])
                canvas.shapes.u32(WsdStyles.value(fill))
                canvas.shapes.u32(shape.back.map { WsdStyles.value($0) } ?? 0)
                let step = (shape.spacing ?? 4) * 25.4 / 72 * canvas.scale / WsdStyles.unitsPerPoint
                canvas.shapes.u8((0...255).min { abs(WsdStyles.spacing($0) - step) < abs(WsdStyles.spacing($1) - step) } ?? 0)
            } else {
                canvas.shapes.raw([1, opacity])
                canvas.shapes.u32(WsdStyles.value(fill))
            }
        }
        canvas.shapes.u8(0x64)
    }

    struct Track { var segments: [(kind: UInt16, points: [[Double]])], isClosed = false }

    /// 图形拆成几条轨迹：0x4701 折线，0x4702 多边形，0x4703 贝塞尔曲线，0x4285 椭圆，0x4281 矩形。
    static func tracks(_ shape: Figure.Shape) -> [Track] {
        let p = shape.points
        switch shape.kind {
        case .circle:
            guard let c = p.first else { return [] }
            let r = shape.radius ?? 10
            return [Track(segments: [(0x4285, [[c[0] - r, c[1] - r], [c[0] + r, c[1] + r]])], isClosed: true)]
        case .ellipse: return p.count == 2 ? [Track(segments: [(0x4285, p)], isClosed: true)] : []
        case .rect: return p.count == 2 ? [Track(segments: [(0x4281, p)], isClosed: true)] : []
        case .quad:
            guard p.count == 3 else { return [] }
            func toward(_ a: [Double]) -> [Double] { [a[0] + (p[1][0] - a[0]) * 2 / 3, a[1] + (p[1][1] - a[1]) * 2 / 3] }
            return [Track(segments: [(0x4703, [p[0], toward(p[0]), toward(p[2]), p[2]])])]
        case .polygon: return p.count > 2 ? [Track(segments: [(0x4702, p)], isClosed: true)] : []
        case .line, .arrow: return p.count > 1 ? [Track(segments: [(0x4701, p)])] : []
        case .path: break
        }
        var out: [Track] = [], command = "", numbers: [Double] = [], start = [0.0, 0.0], at = [0.0, 0.0]
        func add(_ kind: UInt16, _ points: [[Double]]) {
            guard !out.isEmpty else { return }
            let n = out.count - 1
            if let last = out[n].segments.last, last.kind == kind { out[n].segments[out[n].segments.count - 1].points += points } else { out[n].segments.append((kind, [at] + points)) }
            at = points[points.count - 1]
        }
        for var word in (shape.path ?? "").split(whereSeparator: { " ,\n".contains($0) }).map(String.init) {
            if let c = word.first, "MLCZ".contains(c) {
                (command, numbers) = (String(c), [])
                word.removeFirst()
                if c == "Z", !out.isEmpty {
                    if at != start { add(0x4701, [start]) }
                    out[out.count - 1].isClosed = true
                }
            }
            guard let v = Double(word) else { continue }
            numbers.append(v)
            guard numbers.count == (command == "C" ? 6 : 2) else { continue }
            let points = stride(from: 0, to: numbers.count, by: 2).map { [numbers[$0], numbers[$0 + 1]] }
            numbers = []
            switch command {
            case "M": out.append(Track(segments: [])); (start, at, command) = (points[0], points[0], "L")
            case "L": add(0x4701, points)
            case "C": add(0x4703, points)
            default: break
            }
        }
        // 只有直线的封闭轨迹写成多边形，在 EE 里可以拖动顶点
        for n in out.indices where out[n].isClosed && out[n].segments.count == 1 && out[n].segments[0].kind == 0x4701 && out[n].segments[0].points.count > 3 {
            out[n].segments[0] = (0x4702, Array(out[n].segments[0].points.dropLast()))
        }
        return out.filter { !$0.segments.isEmpty }
    }

    private mutating func write(_ text: Figure.TextBox, into canvas: inout Canvas) {
        guard let pin = text.pin else { return write(box: text, into: &canvas) }
        canvas.begin(0x3908, 0x0400_1007)
        canvas.shapes.u16(0xa002)
        // 低 4 位：九个对齐点；4 加上高 4 位的 1、1 表示按后面两个比例
        let ninth = pin.map { $0 * 2 }, isNinth = ninth.allSatisfy { $0 == $0.rounded() && (0...2).contains($0) }
        // 标注指着的点离文字的边有多远：离右（下）边写 2，离左（上）边写 3，对齐时写 1 和比例
        let hang = Self.hang(text, pin)
        canvas.shapes.u8(hang.map { 4 | UInt8($0[0].mode) << 4 | UInt8($0[1].mode) << 6 } ?? (isNinth ? UInt8(ninth[1] * 3 + ninth[0]) : 0x54))
        canvas.shapes.i32(0)
        let scale = canvas.scale / WsdStyles.unitsPerPoint, t = text.transform ?? [1, 0, 0, 1]
        let isPlain = text.transform == nil && scale == 1
        let point = hang == nil ? text.frame : text.anchor!
        if isPlain { canvas.point(point[0], point[1], covers: false) } else { canvas.shapes.i32(0); canvas.shapes.i32(0) }
        for v in hang.map({ $0.map { $0.mode == 1 ? $0.value : $0.value * canvas.scale } }) ?? (isNinth ? [0, 0] : pin) { canvas.shapes.float(v) }
        let half = Figure.halfSize(of: text.paragraphs)
        // 公式框外四周各扩 100 单位（1/400 毫米），缩放、旋转时跟着变换矩阵走
        let boxPad = 100.0 / WsdStyles.unitsPerPoint
        for sx in [0.0, 1.0] {
            for sy in [0.0, 1.0] {
                let lx = (sx - pin[0]) * 2 * half[0] + (sx == 0 ? -boxPad : boxPad)
                let ly = (sy - pin[1]) * 2 * half[1] + (sy == 0 ? -boxPad : boxPad)
                canvas.cover(text.frame[0] + t[0] * lx + t[2] * ly, text.frame[1] + t[1] * lx + t[3] * ly)
            }
        }
        canvas.shapes.matrix(isPlain ? WsdMatrix() : WsdMatrix(a: t[0] * scale, b: t[1] * scale, c: t[2] * scale, d: t[3] * scale, x: text.frame[0] * canvas.scale, y: text.frame[1] * canvas.scale))
        var box = WsdBox()
        box.flags = 8
        box.tail = [0xff, 0xff, 0, 0]
        box.lines = text.paragraphs.map { p in
            var line = WsdLine()
            line.font = font(0x4e00, WsdLook(0x4e00, .normal, p.style, TextFormat()), base: base(.normal, near: []))
            line.atoms = atoms(p.content, p.style, old: nil, font: line.font)
            return line
        }
        canvas.shapes.box(box)
        canvas.line(0)
        canvas.shapes.u32(0)
    }

    private static func hang(_ text: Figure.TextBox, _ pin: [Double]) -> [(mode: Int, value: Double)]? {
        guard text.transform == nil, let anchor = text.anchor, anchor != Array(text.frame.prefix(2)) else { return nil }
        let sides = (0..<2).compactMap { i -> (mode: Int, value: Double)? in
            let gap = text.frame[i] - anchor[i]
            return abs(gap) < 0.01 ? (1, pin[i]) : pin[i] == 1 ? (2, -gap) : pin[i] == 0 ? (3, gap) : nil
        }
        return sides.count == 2 ? sides : nil
    }

    /// 会折行的文本框，字节的次序照真实文件（出书模板）
    private mutating func write(box text: Figure.TextBox, into canvas: inout Canvas) {
        let f = text.frame, t = text.transform
        guard f.count == 4 else { return issue("图中的文本框") }
        canvas.begin(0x3908, 0x0400_1007)
        canvas.shapes.u16(0xa004)
        canvas.frame(f, t)
        canvas.ratio([[0, 0], [f[2], f[3]]])
        canvas.shapes.u16(0)
        canvas.shapes.u16(7)
        canvas.shapes.u16(0)
        let outer = room
        room = max(f[2] - (text.padding?[0] ?? 0) * 2, 8)
        canvas.shapes.raw(paragraphs(text.paragraphs.enumerated().map { ($0.offset, $0.element) }))
        room = outer
        canvas.shapes.u16(0xffff)
        if source.file.version >= 0x2000331 { canvas.shapes.u8(0) }
        canvas.shapes.u8(0)
        for v in text.padding ?? [0, 0] { canvas.shapes.i16(Int((v * WsdStyles.unitsPerPoint).rounded())) }
        canvas.line(0)
        canvas.shapes.u32(0)
    }

    private mutating func write(_ picture: Figure.Picture, into canvas: inout Canvas) {
        guard let data = document.pictures[picture.name] ?? stamps[picture.name], let usable = Self.storable(data, map: source.map, crop: picture.crop) else { return issue("找不到或读不出的图片") }
        let id = Self.id(WsdStyles.Image(data: usable), &reader.file.styles.images, &newImages)
        let f = picture.frame
        canvas.begin(0x3908, 0x0400_1007)
        canvas.shapes.u16(0xa010)
        canvas.frame(f, picture.transform, points: 3)
        canvas.shapes.i32(0)
        canvas.shapes.i32(0)
        // 锁定的长宽比
        canvas.shapes.u8(0x18)
        canvas.shapes.float(f[2] / max(f[3], 0.01))
        canvas.shapes.u16(0)
        canvas.shapes.u8(0xff)
        canvas.shapes.u16(id)
        canvas.shapes.raw([0, 0x80, 0x80, 0, 0, 0, 0, 0])
        canvas.line(0)
        canvas.shapes.u32(0)
    }

    /// 完整 EMF 保留原始字节。WMF 和带 Word 裁剪的图片用 PNG。
    static func storable(_ data: Data, map: WsdMap, crop: [Double]?) -> Data? {
        if crop == nil && Metafile.isEMF(data) { return data }
        if Metafile.recognizes(data) { return Metafile.decode(data, map: map)?.png(crop: crop) }
        if data.starts(with: [0x89, 0x50, 0x4e, 0x47]) || data.starts(with: [0xff, 0xd8, 0xff]) { return data }
        return Host.services.png(data, crop: nil)
    }
}

extension WsdPoint {
    /// 贝塞尔曲线上的点，算范围用。控制点常在图形外面，不能算进去
    static func onCurve(_ p: [WsdPoint]) -> [WsdPoint] {
        guard p.count > 3 else { return p }
        return [p[0]] + stride(from: 0, to: p.count - 3, by: 3).flatMap { i in
            (1...16).map { n in
                let t = Double(n) / 16, s = 1 - t, k = [s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t]
                return WsdPoint(x: (0..<4).reduce(0) { $0 + k[$1] * p[i + $1].x }, y: (0..<4).reduce(0) { $0 + k[$1] * p[i + $1].y })
            }
        }
    }
}

extension WsdWriter {
    mutating func float(_ v: Double) { u32(Float(v).bitPattern) }

    mutating func matrix(_ m: WsdMatrix) {
        let plain = WsdMatrix(), values = [m.a, m.b, m.c, m.d, m.x, m.y], same = [plain.a, plain.b, plain.c, plain.d, plain.x, plain.y]
        u8(values.indices.reduce(0) { values[$1] == same[$1] ? $0 : $0 | 1 << UInt8($1) })
        for i in values.indices where values[i] != same[i] { float(values[i]) }
    }

    mutating func cellStyle(_ style: WsdStyles.CellStyle) {
        var bits: UInt16 = style.fill == nil ? 0 : 0x4000
        for side in style.lines.indices where style.lines[side] != nil { bits |= 1 << UInt16(side == 0 ? 0 : side < 3 ? side * 2 - 1 : side * 3 - 4) }
        u16(bits)
        if let fill = style.fill { u32(fill) }
        for case let line? in style.lines { u8(line.kind); u8(line.width); u32(line.color) }
    }

    mutating func image(_ image: WsdStyles.Image) {
        // 前 4 字节像是横竖分辨率，PNG 里常为 0
        u32(0)
        i32(image.data.count)
        raw(image.data)
        u32(0xffff_ffff)
    }
}

extension Figure {
    /// 图中的字从中心到边大约有多远，算图形范围用。上下 0.44 字高由出书模板第 8 页量得；
    /// 横向 EE 按字的实际宽度再加约 0.07 个字，这里按字母种类估（自造文件试过 14 种写法，差不到 0.6 磅）
    public static func halfSize(of paragraphs: [Paragraph]) -> [Double] {
        let size = paragraphs.first?.style.size ?? 10.5, extents = paragraphs.map { extent(of: $0.content) }
        let height = extents.reduce(0) { $0 + $1.height } + Double(max(paragraphs.count, 1) - 1) * 0.32
        return [((extents.map(\.width).max() ?? 0) + 0.07) * size / 2, size * max(height, 0.88) / 2]
    }

    /// 一行内容的宽和高，单位为字
    private static func extent(of content: [Inline]) -> (width: Double, height: Double) {
        content.reduce((0.0, 0.88)) { sum, inline in
            var one = (width: 0.0, height: 0.88)
            let inner = inline.groups.map { extent(of: $0) }
            switch inline {
            case .fraction: one = ((inner.map(\.width).max() ?? 0) + 0.6, inner.reduce(0.3) { $0 + $1.height })
            case .script: one = ((inner.map(\.width).max() ?? 0) * 0.7, 1.1)
            default:
                if inner.isEmpty { one.width = inline.plainText.unicodeScalars.reduce(0) { $0 + width(of: $1) } } else {
                    // 分段函数等各行叠起来，其余的并排
                    var stacks = false
                    if case .fence(_, _, let rows) = inline { stacks = rows.count > 1 }
                    one = (stacks ? inner.map(\.width).max()! + 0.5 : inner.reduce(0.3) { $0 + $1.width }, stacks ? inner.reduce(0) { $0 + $1.height + 0.2 } : inner.map(\.height).max()!)
                }
            }
            return (sum.0 + one.width, max(sum.1, one.height))
        }
    }

    private static func width(of c: Unicode.Scalar) -> Double {
        switch c {
        case _ where c.value > 0x2e80: 1
        case "i", "j", "l", "f", "t", "r", "I", "J": 0.37
        case "A"..."Z": 0.72
        case "°": 0.4
        case "m", "w": 0.8
        case ",", ".", ":", ";", "'", "|", "!", "′": 0.28
        case "+", "-", "−", "=", "<", ">", "×", "±": 0.9
        default: 0.5
        }
    }

    /// 标注换成图中的文字，写进 .wsd 时用。字号和屏幕上一样。
    public func settlingLabels(_ markup: Markup, size: Double = 9.5) -> Figure {
        var copy = self
        copy.texts = (texts ?? []) + labels.map { label in
            var style = ParagraphStyle()
            style.size = size
            return TextBox(frame: [label.anchor[0] + label.offset[0], label.anchor[1] + label.offset[1]], paragraphs: [Paragraph(kind: .body, content: markup.parse(label.text), style: style)], pin: [0.5, 0.5])
        }
        copy.labels = []
        return copy
    }
}
