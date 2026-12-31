import CoreBase
/// 原图仍在 Document.pictures，这里是解出来的绘图指令，排版和输出共用。只有写不进图片表时才变成 PNG。
public final class Metafile {
    /// 坐标原点在左上角，单位是磅
    public let commands: [DrawCommand]
    public let unsupported: Set<String>
    public let size: CGSize

    private init(_ commands: [DrawCommand], _ player: Player) {
        self.commands = commands
        size = player.size
        unsupported = player.missing
    }

    private final class Entry {
        let image: Metafile?, note: String?, fonts: [String: String]
        /// 最近一次用到的次序
        var used = 0
        init(_ image: Metafile?, _ note: String?, _ fonts: [String: String]) {
            (self.image, self.note, self.fonts) = (image, note, fonts)
        }
    }
    /// 解过的图最多留 128 张、原文件合计 64 MB，满了先扔最久没用的
    private final class Cache: @unchecked Sendable {
        private var entries: [Data: Entry] = [:], clock = 0, cost = 0
        private let lock = Lock()
        func find(_ key: Data) -> Entry? {
            lock.lock(); defer { lock.unlock() }
            clock += 1
            let e = entries[key]
            e?.used = clock
            return e
        }
        func keep(_ entry: Entry, for key: Data) {
            lock.lock(); defer { lock.unlock() }
            clock += 1
            entry.used = clock
            if entries.updateValue(entry, forKey: key) == nil { cost += key.count }
            while entries.count > 128 || cost > 64 << 20 && entries.count > 1, let old = entries.min(by: { $0.value.used < $1.value.used })?.key {
                entries[old] = nil
                cost -= old.count
            }
        }
    }
    private static let cache = Cache()

    public static func isEMF(_ data: Data) -> Bool {
        let r = Record(data)
        return r.u32(0) == 1 && r.u32(40) == 0x464d4520
    }

    public static func recognizes(_ data: Data) -> Bool {
        let r = Record(data)
        return isEMF(data) || r.u32(0) == bits32(0x9ac6cdd7) || ([1, 2].contains(r.u16(0)) && r.u16(2) == 9)
    }

    public static func decode(_ data: Data, map: WsdMap = WsdMap(), note: (String) -> Void = { _ in }) -> Metafile? {
        guard recognizes(data) else { return nil }
        guard data.count <= 64 << 20 else { note("Windows 矢量图片过大，不能显示"); return nil }
        var fonts = map.fonts.mapValues { $0.cjk ?? $0.latin ?? map.cjk("") }
        fonts[""] = map.cjk("")
        if let hit = cache.find(data), hit.fonts == fonts {
            if let message = hit.note { note(message) }
            return hit.image
        }
        var image: Metafile?, message: String?
        do {
            let player = try Player(data, map)
            image = Metafile(try player.render(), player)
            if !player.missing.isEmpty { message = "图片里有 \(player.missing.count) 种内容没有显示" }
        } catch Bad.plus { message = "仅含 EMF+ 的图片不能显示" }
        catch { message = "Windows 矢量图片损坏或过大，不能显示" }
        cache.keep(Entry(image, message, fonts), for: data)
        if let message { note(message) }
        return image
    }

    /// 调用处的纵轴朝下。Word 的裁剪量依次为左、上、右、下占原图的比例。
    public func draw(in c: Canvas, rect: CGRect, crop: [Double]? = nil) {
        let part = crop?.count == 4 ? crop! : [0, 0, 0, 0]
        let w = 1 - part[0] - part[2], h = 1 - part[1] - part[3]
        guard part.allSatisfy({ abs($0) < 100 }), w > 0.00001, h > 0.00001, !rect.isEmpty else { return }
        let x = rect.width / w, y = rect.height / h
        c.saveGState()
        c.clip(to: rect)
        c.translateBy(x: rect.minX - x * part[0], y: rect.minY - y * part[1])
        c.scaleBy(x: x / size.width, y: y / size.height)
        c.play(commands)
        c.restoreGState()
    }

    func png(crop: [Double]? = nil) -> Data? {
        var visible = size
        if let crop, crop.count == 4 {
            visible.width *= 1 - crop[0] - crop[2]
            visible.height *= 1 - crop[1] - crop[3]
        }
        guard visible.width > 0, visible.height > 0, max(visible.width, visible.height).isFinite else { return nil }
        let longest = max(visible.width, visible.height), scale = min(4096 / longest, max(4, 1200 / longest))
        let w = max(1, Int(ceil(visible.width * scale))), h = max(1, Int(ceil(visible.height * scale)))
        let c = Canvas()
        draw(in: c, rect: CGRect(x: 0, y: 0, width: w, height: h), crop: crop)
        return Host.services.png(c.finish(), width: w, height: h)
    }
}

private enum Bad: Error { case data, plus }

/// 偏移均相对本条记录。先验固定部分和数组总长，再读字段，记录切片不复制像素。
private struct Record {
    let data: Data
    init(_ data: Data) { self.data = data }
    var count: Int { data.count }
    func need(_ n: Int) throws { if n < 0 || n > count { throw Bad.data } }
    func slice(_ i: Int, _ n: Int) -> Data {
        let at = data.startIndex + i
        return data[at..<(at + n)]
    }
    func byte(_ i: Int) -> Int { i >= 0 && i < count ? Int(data[data.startIndex + i]) : 0 }
    func u16(_ i: Int) -> Int { byte(i) | byte(i + 1) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
    func s(_ i: Int) -> Int { Int(Int16(truncatingIfNeeded: u16(i))) }
    func l(_ i: Int) -> Int { Int(Int32(truncatingIfNeeded: u32(i))) }
    func float(_ i: Int) -> CGFloat { CGFloat(Float(bitPattern: UInt32(u32(i)))) }
    func point(_ i: Int, short: Bool = false) -> CGPoint {
        short ? CGPoint(x: s(i), y: s(i + 2)) : CGPoint(x: l(i), y: l(i + 4))
    }
    func reversed(_ i: Int) -> CGPoint { CGPoint(x: s(i + 2), y: s(i)) }
    func rect(_ i: Int, wmf: Bool = false) -> CGRect {
        let a = wmf ? reversed(i + 4) : point(i), b = wmf ? reversed(i) : point(i + 8)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
    }
}

private struct Pen {
    var color = 0, width: CGFloat = 0, style = 0, dash: [CGFloat] = []
}
private struct Brush { var color = 0xffffff, style = 0, hatch = 0 }
private struct Face {
    var name = "", height: CGFloat = -12, angle: CGFloat = 0, charset = 0
    var bold = false, italic = false, underline = false, strike = false
}
private enum Object {
    case pen(Pen), brush(Brush), font(Face), other
}
private struct DC {
    var pen = Pen(), brush = Brush(), font = Face()
    var bg = 0xffffff, text = 0, align = 0, opaque = true, clockwise = false
    var rule = FillRule.evenOdd
    var brushOrigin = CGPoint.zero, miter: CGFloat = 10
    var current = CGPoint.zero, window = CGPoint.zero, viewport = CGPoint.zero
    var extent = CGPoint(x: 1, y: 1), view = CGPoint(x: 1, y: 1)
    var mode = 1, world = CGAffineTransform.identity
}

private final class Player {
    let map: WsdMap, wmf: Bool
    var records: [Record] = [], missing = Set<String>()
    var bounds = CGRect.zero, size = CGSize.zero, dpi = CGPoint(x: 96, y: 96)
    var dc = DC(), saved: [DC] = [], objects: [Int: Object] = [:], next = 0
    var path: DrawPath?, building = false
    var c = Canvas()
    var transform = CGAffineTransform.identity
    var pointsLeft = 500_000, pixelsLeft = 24_000_000, charsLeft = 50_000, clipsLeft = 512
    var handleSteps = 500_000, dashesLeft: CGFloat = 40_000

    init(_ data: Data, _ map: WsdMap) throws {
        self.map = map
        wmf = !Metafile.isEMF(data)
        let r = Record(data), placeable = r.u32(0) == bits32(0x9ac6cdd7)
        var at = placeable ? 22 : 0
        if wmf {
            try r.need(at + 18)
            guard [1, 2].contains(r.u16(at)), r.u16(at + 2) == 9, r.u32(at + 6) * 2 <= r.count - at else { throw Bad.data }
            if placeable {
                let a = r.point(6, short: true), b = r.point(10, short: true)
                bounds = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
                if r.u16(14) > 0 { dpi = CGPoint(x: r.u16(14), y: r.u16(14)) }
            }
            at += 18
        } else {
            try r.need(88)
            guard r.u32(4) >= 88, r.u32(48) <= r.count else { throw Bad.data }
            bounds = r.rect(8)
            let frame = r.rect(24), px = r.point(72), mm = r.point(80)
            if mm.x > 0, mm.y > 0, px.x > 0, px.y > 0 {
                dpi = CGPoint(x: px.x * 25.4 / mm.x, y: px.y * 25.4 / mm.y)
                // 外框单位为 0.01 毫米，包含留白。rclBounds 只包围实际画过的像素。
                if !frame.isEmpty { bounds = frame.applying(CGAffineTransform(scaleX: dpi.x / 2540, y: dpi.y / 2540)) }
            } else if bounds.isEmpty { bounds = frame }
            at = r.u32(4)
        }
        var eof = false, origin = CGPoint.zero, extent: CGPoint?, view: CGPoint?, viewport = CGPoint.zero
        var plusOnly = false, fallback = CGRect.null, measured = 0
        while at < r.count {
            let header = wmf ? 6 : 8
            try r.need(at + header)
            let n = wmf ? r.u32(at) * 2 : r.u32(at + 4), id = wmf ? r.u16(at + 4) : r.u32(at)
            guard n >= header, n % (wmf ? 2 : 4) == 0, n <= r.count - at, records.count < 100_000 else { throw Bad.data }
            let item = Record(r.slice(at, n))
            if id == (wmf ? 0 : 14) { eof = true; break }
            if !wmf, id == 70, item.u32(12) == 0x2b464d45, item.u16(16) == 0x4001 {
                plusOnly = item.u16(18) & 1 == 0
            }
            if wmf {
                switch id {
                case 0x20b: if extent == nil { origin = item.reversed(6) }
                case 0x20c: if extent == nil { extent = item.reversed(6) }
                case 0x20d: if view == nil { viewport = item.reversed(6) }
                case 0x20e: if view == nil { view = item.reversed(6) }
                case 0x418, 0x41b, 0x61c, 0x817, 0x81a, 0x830:
                    fallback = fallback.union(item.rect(n - 8, wmf: true))
                case 0x213, 0x214: fallback = fallback.union(CGRect(origin: item.reversed(6), size: .zero))
                case 0x324, 0x325, 0x538:
                    if !bounds.isEmpty || extent != nil { break }
                    let groups = id == 0x538 ? item.u16(6) : 0, start = 8 + groups * 2
                    try item.need(start)
                    let count = groups == 0 ? item.u16(6) : (0..<groups).reduce(0) { $0 + item.u16(8 + $1 * 2) }
                    measured += count
                    guard measured <= pointsLeft else { throw Bad.data }
                    try item.need(start + count * 4)
                    for i in 0..<count { fallback = fallback.union(CGRect(origin: item.point(start + 4 * i, short: true), size: .zero)) }
                case 0x521, 0xa32:
                    // 只有文字又没有窗口的老图没有固定纸面，按字节数估计范围。
                    let n = id == 0x521 ? item.u16(6) : item.u16(10)
                    let p = item.reversed(id == 0x521 ? 8 + n + n % 2 : 6)
                    fallback = fallback.union(CGRect(x: p.x, y: p.y - 16, width: CGFloat(n * 12), height: 32))
                case 0xf43, 0xb41, 0x940:
                    let end = id == 0xf43 ? 28 : id == 0xb41 ? 26 : 22
                    let p = item.reversed(end - 4), s = item.reversed(end - 8)
                    fallback = fallback.union(CGRect(x: p.x, y: p.y, width: s.x, height: s.y).standardized)
                default: break
                }
            }
            records.append(item)
            at += n
        }
        guard eof else { throw Bad.data }
        if plusOnly { throw Bad.plus }
        if wmf {
            // 无外框的 WMF 常只给逻辑窗口。以首个窗口确定播放设备，保留范围的正负号。
            dc.mode = 8
            if let v = view, v.x != 0, v.y != 0 {
                bounds = CGRect(x: viewport.x, y: viewport.y, width: v.x, height: v.y).standardized
            } else if let e = extent, e.x != 0, e.y != 0 {
                if bounds.isEmpty { bounds = CGRect(x: 0, y: 0, width: abs(e.x), height: abs(e.y)) }
                dc.viewport = bounds.origin
                dc.view = CGPoint(x: bounds.width, y: bounds.height)
                dc.extent = e
                dc.window = origin
            } else if bounds.isEmpty && !fallback.isNull {
                // 只有一条水平线或竖线时，给笔画留出两个像素。
                bounds = fallback.insetBy(dx: fallback.width == 0 ? -1 : 0, dy: fallback.height == 0 ? -1 : 0)
            }
        }
        guard !bounds.isEmpty, bounds.width >= 0.001, bounds.height >= 0.001,
              max(abs(bounds.minX), abs(bounds.minY), abs(bounds.maxX), abs(bounds.maxY)) <= 1e7 else { throw Bad.data }
        size = CGSize(width: bounds.width * 72 / dpi.x, height: bounds.height * 72 / dpi.y)
    }

    func render() throws -> [DrawCommand] {
        c.scaleBy(x: size.width / bounds.width, y: size.height / bounds.height)
        c.translateBy(x: -bounds.minX, y: -bounds.minY)
        // 图外面的东西不画
        c.clip(to: bounds)
        for r in records {
            transform = try mapping()
            if wmf { try playWMF(r) } else { try playEMF(r) }
            if c.commands.count > 2_000_000 { throw Bad.data }
        }
        return c.finish()
    }

    func mapping() throws -> CGAffineTransform {
        var x: CGFloat = 1, y: CGFloat = 1
        switch dc.mode {
        case 2...6:
            let units: CGFloat = [254, 2540, 100, 1000, 1440][dc.mode - 2]
            x = dpi.x / units
            y = -dpi.y / units
        case 7, 8:
            x = dc.view.x / dc.extent.x
            y = dc.view.y / dc.extent.y
            if dc.mode == 7 {
                let scale = min(abs(x / dpi.x), abs(y / dpi.y))
                x = (x < 0 ? -1 : 1) * scale * dpi.x
                y = (y < 0 ? -1 : 1) * scale * dpi.y
            }
        default: break
        }
        let t = dc.world.concatenating(CGAffineTransform(a: x, b: 0, c: 0, d: y, tx: dc.viewport.x - x * dc.window.x, ty: dc.viewport.y - y * dc.window.y))
        guard [t.a,t.b,t.c,t.d].allSatisfy({ abs($0) <= 1e6 }), abs(t.tx) <= 1e9, abs(t.ty) <= 1e9,
              abs(t.a * t.d - t.b * t.c) > 1e-12 else { throw Bad.data }
        return t
    }


    // MARK: 设备状态和图形对象

    func save() throws {
        guard saved.count < 64 else { throw Bad.data }
        saved.append(dc)
        c.saveGState()
    }

    func restore(_ level: Int) {
        let i = level < 0 ? saved.count + level : level - 1
        guard saved.indices.contains(i) else { missing.insert("RestoreDC"); return }
        while saved.count > i { dc = saved.removeLast(); c.restoreGState() }
    }

    func create(_ object: Object, _ index: Int? = nil) throws {
        let id = index ?? next
        guard id >= 0, id < 65536, objects.count < 16384 else { throw Bad.data }
        objects[id] = object
        if wmf {
            while objects[next] != nil {
                handleSteps -= 1
                guard handleSteps >= 0 else { throw Bad.data }
                next += 1
            }
        }
    }

    func delete(_ id: Int) {
        if objects.removeValue(forKey: id) == nil { missing.insert("DeleteObject") }
        if wmf { next = min(next, id) }
    }

    func select(_ id: Int) {
        let flag = wmf ? 0x8000 : bits32(0x80000000)
        if id & flag != 0 {
            switch id - flag {
            case 0...4: dc.brush = Brush(color: [0xffffff, 0xc0c0c0, 0x808080, 0x404040, 0][id - flag])
            case 5: dc.brush = Brush(style: 1)
            case 6...8: dc.pen = Pen(color: id - flag == 6 ? 0xffffff : 0, style: id - flag == 8 ? 5 : 0)
            case 10...14, 16, 17: dc.font = Face()
            case 15: break
            case 18: dc.brush = Brush()
            case 19: dc.pen = Pen()
            default: missing.insert("SelectObject")
            }
            return
        }
        switch objects[id] {
        case .brush(let b): dc.brush = b
        case .pen(let p): dc.pen = p
        case .font(let f): dc.font = f
        case .other: break
        case nil: missing.insert("SelectObject")
        }
    }

    func extent(_ p: CGPoint, window: Bool, scale: Bool = false) throws {
        guard dc.mode == 7 || dc.mode == 8 else { return }
        let old = window ? dc.extent : dc.view
        let v = scale ? CGPoint(x: old.x * p.x, y: old.y * p.y) : p
        guard abs(v.x) > 1e-9, abs(v.y) > 1e-9, abs(v.x) < 1e12, abs(v.y) < 1e12 else { throw Bad.data }
        if window { dc.extent = v } else { dc.view = v }
    }

    func color(_ rgb: Int) -> Color {
        Color(red: CGFloat(rgb & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb >> 16 & 255) / 255, alpha: 1)
    }

    func clip(_ p: DrawPath, mode: Int, rule: FillRule = .winding) throws {
        clipsLeft -= 1
        guard clipsLeft >= 0 else { throw Bad.data }
        switch mode {
        case 5: c.resetClip(); c.clip(to: bounds)
        case 4: c.addRect(bounds.insetBy(dx: -1, dy: -1))
        case 1: break
        default: missing.insert("SelectClipPath"); return
        }
        c.addPath(p)
        c.clip(using: mode == 4 ? .evenOdd : rule)
    }

    func hatch(_ p: DrawPath) throws {
        let b = dc.brush, rect = p.boundingBoxOfPath.intersection(bounds)
        guard !rect.isEmpty else { return }
        guard (0...5).contains(b.hatch) else { missing.insert("Hatch"); return }
        c.saveGState()
        defer { c.restoreGState() }
        c.addPath(p)
        c.clip(using: dc.rule)
        if dc.opaque { c.setFillColor(color(dc.bg)); c.fill(rect) }
        c.setStrokeColor(color(b.color))
        c.setLineWidth(1)
        for k in (b.hatch == 4 ? [0, 1] : b.hatch == 5 ? [2, 3] : [b.hatch]) {
            let h = k < 2 ? 0 : rect.height, start = k == 0 ? rect.minY : rect.minX - h
            let end = k == 0 ? rect.maxY : rect.maxX + h
            pointsLeft -= Int((end - start) / 8 + 2) * 2
            guard pointsLeft >= 0 else { throw Bad.data }
            let o = dc.brushOrigin
            let phase = [o.y, o.x, o.x + rect.minY - o.y, o.x - rect.minY + o.y][k]
            for v in stride(from: floor((start - phase) / 8) * 8 + phase, through: end, by: 8) {
                c.move(to: k == 0 ? CGPoint(x: rect.minX, y: v) : CGPoint(x: v, y: rect.minY))
                c.addLine(to: k == 0 ? CGPoint(x: rect.maxX, y: v) : CGPoint(x: v + (k == 2 ? h : -h), y: rect.maxY))
            }
            c.strokePath()
        }
    }

    /// 路径保存在设备坐标中，允许在 BeginPath 和 EndPath 之间换变换矩阵。
    func paint(_ p: DrawPath, fill: Bool, stroke: Bool = true) throws {
        if p.isEmpty { return }
        let box = p.boundingBox
        guard max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY)) < 1e9 else { throw Bad.data }
        if fill {
            switch dc.brush.style {
            case 0: c.setFillColor(color(dc.brush.color)); c.addPath(p); c.fillPath(using: dc.rule)
            case 1: break
            case 2: try hatch(p)
            default: missing.insert("CreateBrushIndirect")
            }
        }
        let pen = dc.pen, style = pen.style & 15
        guard stroke, style != 5 else { return }
        c.saveGState()
        defer { c.restoreGState() }
        // 零宽笔和扩展装饰笔固定一个设备像素。几何笔随逻辑坐标一起拉伸、旋转。
        // GDI 至少画一个像素；旧图的设备单位可能细到 1/1440 英寸，按 0.4 磅保底（自定）。
        let least = max(1, 0.4 * dpi.x / 72), scale = sqrt(abs(transform.a * transform.d - transform.b * transform.c))
        let isHair = pen.width == 0 || abs(pen.width) * scale < least, w = isHair ? least : abs(pen.width)
        guard w <= 1e6 else { throw Bad.data }
        if isHair { c.addPath(p) } else {
            c.concatenate(transform)
            c.addPath(p.transformed(transform.inverted()))
        }
        c.setLineWidth(w)
        c.setMiterLimit(dc.miter)
        c.setStrokeColor(color(pen.color))
        c.setLineCap([.round, .square, .butt, .round][pen.style >> 8 & 3])
        c.setLineJoin([.round, .bevel, .miter, .round][pen.style >> 12 & 3])
        // GDI 的虚线：细笔按像素（线段 18、空 6），几何笔按线宽的倍数。普通笔比一个单位粗时一律画实线。
        let isGeometric = pen.style & 0x10000 != 0
        var dash: [CGFloat] = []
        switch style {
        case 1: dash = isGeometric ? [3, 1] : [18, 6]
        case 2: dash = isGeometric ? [1, 1] : [3, 3]
        case 3: dash = isGeometric ? [3, 1, 1, 1] : [9, 6, 3, 6]
        case 4: dash = isGeometric ? [3, 1, 1, 1, 1, 1] : [9, 3, 3, 3, 3, 3]
        case 7: dash = pen.dash.map { $0 / w }
        case 8: dash = [1, 1]
        default: break
        }
        if !isGeometric && abs(pen.width) > 1 { dash = [] }
        // 线段两端的圆头、方头会把空隙填满
        if !dash.isEmpty { c.setLineCap(isGeometric ? [.round, .square, .butt, .round][pen.style >> 8 & 3] : .butt) }
        dash = dash.map { $0 * w }
        if !dash.isEmpty {
            // 坐标坏掉的图会有上千万段小线，画的时候卡死。超出总数的画实线。
            dashesLeft -= p.roughLength / (isHair ? 1 : scale) / max(dash.reduce(0, +), 1e-6) * CGFloat(dash.count)
            if !(dashesLeft >= 0) { dash = [] }
        }
        if !dash.isEmpty { c.setLineDash(dash) }
        c.strokePath()
    }

    func shape(_ p: DrawPath, fill: Bool = true) throws {
        if building { path?.addPath(p, transform: transform) }
        else { try paint(p.transformed(transform), fill: fill) }
    }

    func move(_ p: CGPoint) {
        dc.current = p
        if building { path?.move(to: p, transform: transform) }
    }

    func line(_ p: CGPoint) throws {
        let q = building ? path! : DrawPath()
        if q.isEmpty || !building { q.move(to: dc.current, transform: transform) }
        q.addLine(to: p, transform: transform)
        if !building { try paint(q, fill: false) }
        dc.current = p
    }

    func poly(_ r: Record, _ id: Int, short: Bool) throws {
        let multi = id == 7 || id == 8, step = short ? 4 : 8
        let groups = multi ? (wmf ? r.u16(6) : r.u32(24)) : 1
        let offset = wmf ? 8 : multi ? 32 : 28, word = wmf ? 2 : 4
        try r.need(offset)
        guard groups <= 50000 else { throw Bad.data }
        var at = offset + (multi ? groups * word : 0)
        try r.need(at)
        let total = wmf ? nil : r.u32(multi ? 28 : 24)
        if let total { try r.need(at + total * step) }
        let closed = id == 3 || id == 8, curve = id == 2 || id == 5, continued = id == 5 || id == 6
        let p = building ? path! : DrawPath()
        var count = 0
        for i in 0..<groups {
            let n = multi ? (wmf ? r.u16(offset + i * word) : r.u32(offset + i * word)) : (total ?? r.u16(6))
            pointsLeft -= n
            count += n
            guard n > 0, pointsLeft >= 0 else { throw Bad.data }
            try r.need(at + n * step)
            let end = at + n * step
            func take() -> CGPoint {
                defer { at += step }
                return r.point(at, short: short)
            }
            if !continued { p.move(to: take(), transform: transform) }
            else if p.isEmpty { p.move(to: dc.current, transform: transform) }
            if curve && (end - at) % (3 * step) != 0 { throw Bad.data }
            while at < end {
                if curve {
                    let a = take(), b = take(), z = take()
                    p.addCurve(to: z, control1: a, control2: b, transform: transform)
                } else { p.addLine(to: take(), transform: transform) }
            }
            if continued { dc.current = r.point(at - step, short: short) }
            if closed { p.closeSubpath() }
        }
        if let total, total != count { throw Bad.data }
        if !building { try paint(p, fill: closed) }
    }

    func primitive(_ id: Int, _ rect: CGRect, _ a: CGPoint = .zero, _ b: CGPoint = .zero) throws {
        guard !rect.isEmpty else { return }
        switch id {
        case 42: try shape(DrawPath(ellipseIn: rect))
        case 43: try shape(DrawPath(rect: rect))
        case 44:
            try shape(DrawPath(roundedRect: rect, cornerWidth: min(abs(a.x), rect.width) / 2,
                             cornerHeight: min(abs(a.y), rect.height) / 2))
        default:
            let rx = rect.width / 2, ry = rect.height / 2, center = CGPoint(x: rect.midX, y: rect.midY)
            func angle(_ p: CGPoint) -> CGFloat { atan2((p.y - center.y) / ry, (p.x - center.x) / rx) }
            let t = CGAffineTransform(a: rx, b: 0, c: 0, d: ry, tx: center.x, ty: center.y)
            let p = DrawPath(), start = angle(a), end = angle(b)
            if id == 47 { p.move(to: center) }
            if id == 55 { p.move(to: dc.current) }
            p.addArc(center: .zero, radius: 1, startAngle: start, endAngle: start == end ? end + (dc.clockwise ? 2 : -2) * .pi : end,
                     clockwise: !dc.clockwise, transform: t)
            if id == 55 { dc.current = p.currentPoint }
            if id == 46 || id == 47 { p.closeSubpath() }
            try shape(p, fill: id == 46 || id == 47)
        }
    }


    // MARK: 两种记录表

    func playEMF(_ r: Record) throws {
        let id = r.u32(0), value = r.u32(8)
        switch id {
        case 2...8, 85...91: try poly(r, id >= 85 ? id - 83 : id, short: id >= 85)
        case 9...12:
            try r.need(16)
            let p = r.point(8)
            switch id {
            case 9, 11: try extent(p, window: id == 9)
            case 10: dc.window = p
            default: dc.viewport = p
            }
        case 13: try r.need(16); dc.brushOrigin = r.point(8)
        case 15:
            try r.need(20)
            c.setFillColor(color(r.u32(16)))
            c.fill(CGRect(origin: r.point(8).applying(transform), size: CGSize(width: 1, height: 1)))
        case 17...22, 24, 25, 57:
            try r.need(12)
            switch id {
            case 17: dc.mode = value
            case 18: dc.opaque = value == 2
            case 19: dc.rule = value == 2 ? .winding : .evenOdd
            case 20: if value != 13 { missing.insert("SetROP2") }
            case 21: c.setSmooth(value == 4)
            case 22: dc.align = value
            case 24: dc.text = value
            case 25: dc.bg = value
            default: dc.clockwise = value == 2
            }
        case 27, 54:
            try r.need(16)
            if id == 27 { move(r.point(8)) } else { try line(r.point(8)) }
        case 29, 30:
            try r.need(24)
            try clip(DrawPath(rect: r.rect(8)).transformed(transform), mode: id == 29 ? 4 : 1)
        case 31, 32:
            try r.need(24)
            try extent(CGPoint(x: CGFloat(r.l(8)) / CGFloat(r.l(12)), y: CGFloat(r.l(16)) / CGFloat(r.l(20))), window: id == 32, scale: true)
        case 33: try save()
        case 34: try r.need(12); restore(r.l(8))
        case 35, 36:
            try r.need(id == 35 ? 32 : 36)
            let t = CGAffineTransform(a: r.float(8), b: r.float(12), c: r.float(16), d: r.float(20), tx: r.float(24), ty: r.float(28))
            switch id == 35 ? 4 : r.u32(32) {
            case 1: dc.world = .identity
            case 2: dc.world = t.concatenating(dc.world)
            case 3: dc.world = dc.world.concatenating(t)
            case 4: dc.world = t
            default: missing.insert("ModifyWorldTransform")
            }
            _ = try mapping()
        case 37: try r.need(12); select(value)
        case 38:
            try r.need(28)
            try create(.pen(Pen(color: r.u32(24), width: CGFloat(r.l(16)), style: r.u32(12))), value)
        case 39:
            try r.need(24)
            try create(.brush(Brush(color: r.u32(16), style: r.u32(12), hatch: r.u32(20))), value)
        case 40: try r.need(12); delete(value)
        case 42...47, 55:
            try r.need(id < 44 ? 24 : id == 44 ? 32 : 40)
            try primitive(id, r.rect(8), r.point(24), r.point(32))
        case 58:
            try r.need(12)
            guard r.float(8) >= 1, r.float(8) <= 1e6 else { throw Bad.data }
            dc.miter = r.float(8)
        case 59: building = true; path = DrawPath()
        case 60: building = false
        case 61: path?.closeSubpath()
        case 62...64, 67, 68:
            if let p = path, id != 68 {
                if id == 67 { try r.need(12); try clip(p, mode: value, rule: dc.rule) }
                else { try paint(p, fill: id != 64, stroke: id != 62) }
            }
            path = nil
            building = false
        case 70:
            try r.need(12 + value)
            if r.u32(12) != 0x2b464d45 { missing.insert("GdiComment") }
        case 75:
            if value == 0 && r.u32(12) == 5 { c.resetClip() }
            else { missing.insert("ExtSelectClipRgn") }
        case 76, 77, 80, 81: try bitmap(r, id)
        case 82: try create(.font(font(r)), value)
        case 83, 84: try text(r, id)
        case 95:
            try r.need(52)
            let n = r.u32(48), style = r.u32(28)
            guard n <= 256 else { throw Bad.data }
            try r.need(52 + 4 * n)
            let dash = (0..<n).map { CGFloat(max(1, r.u32(52 + 4 * $0))) }
            if r.u32(36) > 1 { missing.insert("ExtCreatePen") }
            try create(.pen(Pen(color: r.u32(40), width: style & 0x10000 == 0 ? 0 : CGFloat(r.u32(32)),
                                style: r.u32(36) == 1 ? 5 : style, dash: dash)), value)
        default:
            let names = [16:"SetMapperFlags", 23:"SetColorAdjustment", 26:"OffsetClipRgn", 28:"SetMetaRgn",
                         41:"AngleArc", 48:"SelectPalette", 49:"CreatePalette", 50:"SetPaletteEntries", 51:"ResizePalette",
                         52:"RealizePalette", 53:"ExtFloodFill", 56:"PolyDraw", 65:"FlattenPath",
                         66:"WidenPath", 71:"FillRgn", 72:"FrameRgn", 73:"InvertRgn", 74:"PaintRgn", 78:"MaskBlt",
                         79:"PlgBlt", 92:"PolyDraw16", 93:"CreateMonoBrush", 94:"CreateDIBPatternBrushPt", 96:"PolyTextOutA",
                         97:"PolyTextOutW", 98:"SetICMMode", 108:"SmallTextOut", 114:"AlphaBlend", 115:"SetLayout",
                         116:"TransparentBlt", 118:"GradientFill"]
            missing.insert(names[id] ?? "EMR_\(id)")
        }
    }

    func playWMF(_ r: Record) throws {
        let id = r.u16(4), value = r.u16(6)
        // 只按已知定长记录的参数字数验长，未知记录按自己的长度跳过。
        switch id {
        case 0x102...0x107, 0x12e, 0x201, 0x209, 0x20b...0x20f, 0x211, 0x410, 0x412, 0x127, 0x12d, 0x1f0,
             0x214, 0x213, 0x415, 0x416, 0x418, 0x41b, 0x61c, 0x817, 0x830, 0x81a, 0x41f:
            try r.need(6 + (id >> 8) * 2)
        default: break
        }
        switch id {
        case 0x102: dc.opaque = value == 2
        case 0x103: dc.mode = value
        case 0x104: if value != 13 { missing.insert("SetROP2") }
        case 0x106: dc.rule = value == 2 ? .winding : .evenOdd
        case 0x107: c.setSmooth(value == 4)
        case 0x12e: dc.align = value
        case 0x201: dc.bg = r.u32(6)
        case 0x209: dc.text = r.u32(6)
        case 0x20b: dc.window = r.reversed(6)
        case 0x20d: dc.viewport = r.reversed(6)
        case 0x20c, 0x20e: try extent(r.reversed(6), window: id == 0x20c)
        case 0x20f: dc.window.x += CGFloat(r.s(8)); dc.window.y += CGFloat(r.s(6))
        case 0x211: dc.viewport.x += CGFloat(r.s(8)); dc.viewport.y += CGFloat(r.s(6))
        case 0x410, 0x412:
            try extent(CGPoint(x: CGFloat(r.s(12)) / CGFloat(r.s(10)), y: CGFloat(r.s(8)) / CGFloat(r.s(6))), window: id == 0x410, scale: true)
        case 0x1e: try save()
        case 0x127: restore(r.s(6))
        case 0x12d: select(value)
        case 0x1f0: delete(value)
        case 0x2fa:
            try r.need(16)
            try create(.pen(Pen(color: r.u32(12), width: CGFloat(r.s(8)), style: value)))
        case 0x2fb: try create(.font(font(r)))
        case 0x2fc:
            try r.need(14)
            try create(.brush(Brush(color: r.u32(8), style: value, hatch: r.u16(12))))
        case 0x214: move(r.reversed(6))
        case 0x213: try line(r.reversed(6))
        case 0x324, 0x325, 0x538: try poly(r, id == 0x324 ? 3 : id == 0x325 ? 4 : 8, short: true)
        case 0x415, 0x416:
            try clip(DrawPath(rect: r.rect(6, wmf: true)).transformed(transform), mode: id == 0x415 ? 4 : 1)
        case 0x418, 0x41b, 0x61c:
            try primitive(id == 0x418 ? 42 : id == 0x41b ? 43 : 44, r.rect(id == 0x61c ? 10 : 6, wmf: true), r.reversed(6))
        case 0x817, 0x830, 0x81a:
            try primitive(id == 0x817 ? 45 : id == 0x830 ? 46 : 47, r.rect(14, wmf: true), r.reversed(10), r.reversed(6))
        case 0x41f:
            c.setFillColor(color(r.u32(6)))
            c.fill(CGRect(origin: r.reversed(10).applying(transform), size: CGSize(width: 1, height: 1)))
        case 0x521, 0xa32: try text(r, id)
        case 0xf43, 0xb41, 0x940, 0xd33: try bitmap(r, id)
        default:
            // 不会画的对象同样占一个槽，否则后续选入的编号全错。
            if [0xf7, 0x142, 0x1f9, 0x6ff].contains(id) { try create(.other) }
            let names = [0xf7:"CreatePalette", 0x142:"DibCreatePatternBrush", 0x1f9:"CreatePatternBrush", 0x6ff:"CreateRegion",
                         0x626:"Escape", 0x619:"PatBlt", 0x922:"BitBlt", 0xb23:"StretchBlt", 0x419:"FloodFill"]
            missing.insert(names[id] ?? "META_" + hexText(id, 4))
        }
    }


    // MARK: 文字

    /// 西文编码，只有 0x80 到 0x9F 和 Unicode 不同
    static func western(_ bytes: Data) -> String {
        let special: [UInt32] = [0x20AC, 0x81, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0x8D, 0x17D, 0x8F,
                                 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0x9D, 0x17E, 0x178]
        var out = ""
        for b in bytes { out.unicodeScalars.append(Unicode.Scalar((0x80...0x9F).contains(b) ? special[Int(b) - 0x80] : UInt32(b))!) }
        return out
    }
    func ansi(_ bytes: Data, _ charset: Int) -> String {
        let code: UInt32 = [128: 932, 129: 949, 134: 936, 136: 950, 161: 1253, 162: 1254, 177: 1255,
                            178: 1256, 186: 1257, 204: 1251, 222: 874, 238: 1250][charset] ?? 1252
        let known = code == 1252 ? Self.western(bytes) : Host.services.decode(bytes, codepage: Int(code))
        return known ?? String(decoding: bytes, as: UTF8.self)
    }

    func font(_ r: Record) throws -> Face {
        let i = wmf ? 6 : 12, step = wmf ? 2 : 4, flags = i + 5 * step, start = flags + 8
        try r.need(start)
        let charset = r.byte(flags + 3), count = min(r.count - start, wmf ? 32 : 64)
        let name = wmf ? ansi(r.slice(start, count).prefix { $0 != 0 }, charset)
            : String(decoding: (0..<count / 2).map { UInt16(r.u16(start + 2 * $0)) }.prefix { $0 != 0 }, as: UTF16.self)
        func field(_ n: Int) -> Int { wmf ? r.s(i + n * step) : r.l(i + n * step) }
        let angle = field(2) == 0 ? field(3) : field(2)
        return Face(name: name, height: CGFloat(field(0)), angle: CGFloat(angle % 3600) * .pi / 1800,
                    charset: charset, bold: field(4) >= 600, italic: r.byte(flags) != 0,
                    underline: r.byte(flags + 1) != 0, strike: r.byte(flags + 2) != 0)
    }

    func text(_ r: Record, _ id: Int) throws {
        let wide = id == 84, f = dc.font
        let n: Int, start: Int, dx: Int, flags: Int, ref: CGPoint, box: CGRect
        if !wmf {
            try r.need(76)
            (n, start, dx, flags, ref, box) = (r.u32(44), r.u32(48), r.u32(72), r.u32(52), r.point(36), r.rect(56))
        } else if id == 0x521 {
            n = r.u16(6)
            let end = 8 + n + n % 2
            try r.need(end + 4)
            (start, dx, flags, ref, box) = (8, 0, 0, r.reversed(end), .zero)
        } else {
            try r.need(14)
            (n, flags, ref) = (r.u16(10), r.u16(12), r.reversed(6))
            start = flags & 6 == 0 ? 14 : 22
            let a = r.point(14, short: true), b = r.point(18, short: true)
            box = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
            let end = start + n + n % 2
            dx = end < r.count ? end : 0
        }
        charsLeft -= n
        guard charsLeft >= 0, abs(f.height) < 100000, wmf || n == 0 || start >= 76 else { throw Bad.data }
        try r.need(start + n * (wide ? 2 : 1))
        if flags & 16 != 0 { missing.insert("ETO_GLYPH_INDEX"); return }
        c.saveGState()
        defer { c.restoreGState() }
        c.concatenate(transform)
        if flags & 2 != 0 { c.setFillColor(color(dc.bg)); c.fill(box) }
        if flags & 4 != 0 { c.clip(to: box) }
        guard n > 0 else { return }
        let string = wide ? String(decoding: (0..<n).map { UInt16(r.u16(start + $0 * 2)) }, as: UTF16.self)
                          : ansi(r.slice(start, n), f.charset)
        let name = String(f.name.drop(while: { $0 == "@" })), face = map.fonts[name]
        let family = face?.cjk ?? face?.latin ?? (name.isEmpty ? map.cjk("") : name)
        let host = Host.services
        var font = TextFont(name: family, size: f.height == 0 ? 12 : abs(f.height))
        if !host.face(family, bold: false, italic: false).isExact { font.name = map.cjk("") }
        // 没有粗体、斜体的字体照原样
        let styled = host.face(font.name, bold: f.bold, italic: f.italic)
        (font.bold, font.italic, font.family) = (styled.isBold, styled.isItalic, styled.family)
        if f.height > 0 {
            let m = host.metrics(font)
            font.size = f.height * f.height / max(1, m.ascent + m.descent)
        }
        var line = TextLine(string, font)
        let metrics = host.metrics(font), ascent = metrics.ascent, descent = metrics.descent
        var width = host.width(line), advances: [CGPoint] = []
        if dx > 0 {
            let step = wmf ? 2 : 4, paired = flags & 0x2000 != 0
            try r.need(dx + step * n * (paired ? 2 : 1))
            var p = CGPoint.zero, trail = false
            for i in 0..<n {
                let j = dx + step * i * (paired ? 2 : 1)
                // A 记录的 Dx 按原字节排列。双字节汉字的两个增量合成一个字距。
                if !trail { advances.append(p) }
                let byte = r.byte(start + i)
                trail = !trail && !wide && ([129,134,136].contains(f.charset) && byte >= 0x81 ||
                    f.charset == 128 && ((0x81...0x9f).contains(byte) || byte >= 0xe0))
                p.x += CGFloat(wmf ? r.s(j) : r.l(j))
                if paired { p.y += CGFloat(wmf ? r.s(j + step) : r.l(j + step)) }
                guard abs(p.x) < 1e8, abs(p.y) < 1e8 else { throw Bad.data }
            }
            width = p.x
        }
        let origin = dc.align & 1 != 0 ? dc.current : ref
        let x = dc.align & 6 == 6 ? -width / 2 : dc.align & 2 != 0 ? -width : 0
        let y: CGFloat = dc.align & 24 == 24 ? 0 : dc.align & 8 != 0 ? descent : -ascent
        // 字的坐标向上。反向窗口里仍保持文字正立，正角度逆时针。
        let up: CGFloat = transform.a * transform.d - transform.b * transform.c < 0 ? 1 : -1
        var t = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: 1, y: up).rotated(by: f.angle)
        if dc.align & 1 != 0 { dc.current = CGPoint(x: width, y: 0).applying(t) }
        t = t.translatedBy(x: x, y: y)
        c.concatenate(t)
        if dc.opaque && flags & 2 == 0 && !building {
            c.setFillColor(color(dc.bg))
            c.fill(CGRect(x: 0, y: -descent, width: width, height: ascent + descent))
        }
        c.setFillColor(color(dc.text))
        // 记录里的字距按字符排，换成按 UTF-16 位置；字的坐标改成向下
        if !advances.isEmpty {
            line.positions = string.utf16.indices.enumerated().map { i, _ in advances.indices.contains(i) ? CGPoint(x: advances[i].x, y: -advances[i].y * up) : CGPoint(x: width, y: 0) }
        }
        if building {
            pointsLeft -= 128 * string.unicodeScalars.count
            guard pointsLeft >= 0 else { throw Bad.data }
            path?.addPath(host.outline(line), transform: CGAffineTransform(scaleX: 1, y: -1).concatenating(t).concatenating(transform))
        } else {
            c.saveGState()
            c.scaleBy(x: 1, y: -1)
            c.text(line)
            c.restoreGState()
        }
        if f.underline || f.strike {
            let h = max(0.5, metrics.underlineThickness)
            if f.underline { c.fill(CGRect(x: 0, y: metrics.underlinePosition, width: width, height: h)) }
            if f.strike { c.fill(CGRect(x: 0, y: ascent / 3, width: width, height: h)) }
        }
    }


    // MARK: 设备无关位图

    func bitmap(_ r: Record, _ id: Int) throws {
        let dest: CGPoint, size: CGPoint, src: CGPoint, area: CGPoint
        let info: Int, length: Int, bits: Int, bytes: Int, rop: Int, usage: Int
        if wmf {
            info = id == 0xf43 ? 28 : id == 0xb41 ? 26 : id == 0x940 ? 22 : 24
            if r.count <= info { missing.insert("DIBBitBlt"); return }
            dest = r.reversed(info - 4)
            size = r.reversed(info - 8)
            src = r.reversed(info - 12)
            area = id == 0x940 || id == 0xd33 ? size : r.reversed(info - 16)
            rop = id == 0xd33 ? 0xcc0020 : r.u32(6)
            usage = id == 0xd33 ? r.u16(6) : id == 0xf43 ? r.u16(10) : 0
            let depth = r.u16(info + 14), colors = r.u32(info + 32)
            let palette = colors > 0 ? colors : depth <= 8 ? 1 << depth : 0
            length = r.u32(info) + palette * 4 + (r.u32(info) == 40 && r.u32(info + 16) == 3 ? 12 : 0)
            bits = info + length
            bytes = r.count - bits
        } else {
            let dib = id == 80 || id == 81, i = dib ? 48 : 84
            try r.need(dib ? (id == 80 ? 76 : 80) : (id == 76 ? 100 : 108))
            (info, length, bits, bytes) = (r.u32(i), r.u32(i + 4), r.u32(i + 8), r.u32(i + 12))
            dest = r.point(24)
            size = r.point(dib ? (id == 81 ? 72 : 40) : 32)
            src = r.point(dib ? 32 : 44)
            area = id == 76 ? size : r.point(dib ? 40 : 100)
            rop = id == 80 ? 0xcc0020 : r.u32(dib ? 68 : 40)
            usage = r.u32(dib ? 64 : 80)
            if !dib && (r.float(56) != 0 || r.float(60) != 0 || r.float(68) != 0 || r.float(72) != 0 ||
                         ![0, 1].contains(r.float(52)) || ![0, 1].contains(r.float(64))) { missing.insert("XformSrc") }
        }
        let name = [76:"BitBlt", 77:"StretchBlt", 80:"SetDIBitsToDevice", 81:"StretchDIBits"][id] ?? "DIB"
        guard size.x != 0, size.y != 0, area.x != 0, area.y != 0 else { return }
        c.saveGState()
        defer { c.restoreGState() }
        c.concatenate(transform)
        let rect = CGRect(x: dest.x, y: dest.y, width: size.x, height: size.y).standardized
        if [0xf00021,0xff0062,0x42].contains(rop) {
            c.setFillColor(color(rop == 0xf00021 ? dc.brush.color : rop == 0x42 ? 0 : 0xffffff))
            c.fill(rect)
            return
        }
        guard usage == 0, length >= 40, bytes > 0 else { missing.insert(name); return }
        try r.need(info + length)
        try r.need(bits + bytes)
        let head = r.u32(info), depth = r.u16(info + 14), compression = r.u32(info + 16)
        let w = r.l(info + 4), signed = r.l(info + 8), h = abs(signed)
        guard [40,52,56,108,124].contains(head), head <= length, [1,4,8,16,24,32].contains(depth),
              compression == 0 || compression == 3 else { missing.insert(name); return }
        guard w > 0, h > 0, w <= 32768, h <= 32768, w * h <= pixelsLeft,
              ((w * depth + 31) / 32) * 4 * h <= bytes, r.u32(info + 32) <= 65536 else { throw Bad.data }
        pixelsLeft -= w * h
        // EMF 的颜色表和像素可分开存放。补文件头，让读图片的程序处理调色板、行对齐和倒序扫描线。
        var bmp = Data([0x42, 0x4d])
        for n in [14 + length + bytes, 0, 14 + length] {
            for i in 0..<4 { bmp.append(UInt8(truncatingIfNeeded: n >> (8 * i))) }
        }
        bmp.append(r.slice(info, length))
        bmp.append(r.slice(bits, bytes))
        guard let image = Picture(bmp) else { missing.insert(name); return }
        if rop != 0xcc0020 { missing.insert(name) }
        let x = size.x / area.x, y = size.y / area.y
        c.clip(to: rect)
        c.translateBy(x: dest.x - src.x * x, y: dest.y - src.y * y)
        c.scaleBy(x: x, y: y)
        c.image(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
}
