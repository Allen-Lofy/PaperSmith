import CoreBase
/// 文字里的一项：普通字符或内嵌对象。
indirect enum WsdAtom: Sendable {
    case char(UInt16, font: UInt16)
    case object(WsdObject)
}

struct WsdLine: Sendable {
    var font: UInt16 = 0
    var atoms: [WsdAtom] = []
    /// 公式框里的行末尾的一个数，含义未解
    var tail: UInt16 = 0
    // 以下只有段落才有
    var style: UInt16 = 0
    /// 行距：正数为字高的百分之几另加，负数为固定距离；最小行高：正数为百分比，其余为固定距离
    var leading = 0, minimumHeight = 0
    var exam: UInt16?
    var extra = Extra()
    /// 在文件里的位置
    var range = 0..<0

    /// 段落里含义未解的字段，照抄
    struct Extra: Sendable {
        var flag: UInt8?, spacing: [UInt8] = [], first: UInt16?, last: UInt16?
    }
}

/// 公式框、单元格、文本框共用：若干行，每行是文字和对象。
struct WsdBox: Sendable {
    var flags: UInt16 = 0
    var lines: [WsdLine] = []
    /// 文本框左右、上下的内边距
    var padding = [0, 0]
    /// 末尾含义未解的字节，照抄
    var tail: [UInt8] = [0, 0, 0, 0]
    /// 行数在文件里的位置，和全部行的起止
    var countAt = 0, linesRange = 0..<0
}

struct WsdObject: Sendable {
    /// 对象类型号，见 WsdKind
    var kind: UInt16
    /// 在文字里占位的字符，4–8
    var marker: UInt16 = 4
    var font: UInt16 = 0
    var flags: UInt16 = 0
    var boxes: [WsdBox] = []
    var strings: [String] = []
    var value: UInt16 = 0
    /// 公式框后面的字节，写回时照抄
    var tail: [UInt8] = []
    /// 整个对象（含类型号）在文件里的位置
    var range = 0..<0
    var table: WsdTable?
    var canvas: WsdCanvas?
    /// 旧版本文件里方框自带的样子，新版改成引用边框表
    var border: WsdStyles.Border?
}

enum WsdKind {
    static let blank: UInt16 = 0x10, fraction: UInt16 = 0x11, root: UInt16 = 0x12, brace: UInt16 = 0x13, vector: UInt16 = 0x14
    static let arrow: UInt16 = 0x15, script: UInt16 = 0x16, matrix: UInt16 = 0x17, function: UInt16 = 0x18, integral: UInt16 = 0x19
    static let bigParen: UInt16 = 0x1a, arithmetic: UInt16 = 0x1b, classBox: UInt16 = 0x1c, chemistry: UInt16 = 0x1d, pinyin: UInt16 = 0x1e
    static let circled: UInt16 = 0x1f, smallScript: UInt16 = 0x21, upper: UInt16 = 0x22, word: UInt16 = 0x23, autoText: UInt16 = 0x24
    static let special: UInt16 = 0x25, chooseBox: UInt16 = 0x26, choice: UInt16 = 0x27, box: UInt16 = 0x30, embedder: UInt16 = 0x40
    static let table: UInt16 = 0x50, dataTable: UInt16 = 0x80, canvas: UInt16 = 0x81, bookmark: UInt16 = 0x82, note: UInt16 = 0xc0

    /// 不解释内容、整块照抄的对象
    static let keptAsIs: Set<UInt16> = [table, dataTable, canvas, bookmark]
    static func hasBoxes(_ kind: UInt16) -> Bool { (0x10...0x1f).contains(kind) || kind == box }
}

struct WsdTable: Sendable {
    struct Cell: Sendable {
        var box = WsdBox()
        var column = 0, row = 0, columnEnd = 0, rowEnd = 0
        var style: UInt16 = 0
        /// 分栏：栏数、各栏宽度和间隔
        var dividerWidth: UInt32 = 0, dividerKind: UInt8 = 0, dividerColor: UInt32 = 0
        var columns = 1, columnWidths: [Int] = [], gaps: [Int] = []
        /// 分栏设置在文件里的位置
        var split: Range<Int>?
    }
    var columns = 0, rows = 0
    var cells: [Cell] = []
    var widths: [Double] = [], heights: [Double] = []
    /// 单元格内边距、整张表外边距：左、上、右、下
    var padding: [Int] = [], margins: [Int] = []
    /// 表格左边相对对齐位置的偏移；标志 0x20000 为占满整行
    var offset = 0, flags: UInt32 = 0
    /// 重复表头记在 EE 不用的一位里（自定）。EE 照常显示，另存后还在
    static let repeatsHeader: UInt32 = 0x0100_0000
}

struct WsdPoint: Equatable, Sendable { var x = 0.0, y = 0.0 }

struct WsdSegment: Sendable {
    var kind: UInt16
    var matrix = WsdMatrix()
    var points: [WsdPoint] = []
    var numbers: [Double] = []
    var flag: UInt16 = 0
    var text: String?
    var font: UInt16 = 0
    var box: WsdBox?
    var image: UInt16?
    var table: WsdTable?
    var axes: WsdAxes?
    var dimension: WsdDimension?
}

struct WsdPaint: Equatable, Sendable {
    var kind: UInt8 = 0
    var color: UInt32?
    var image: UInt16?
    /// 不透明度，0–255
    var opacity: UInt8 = 255
    /// 渐变的各个颜色和位置，角度单位为度
    var colors: [UInt32] = [], stops: [Double] = [], angle = 0.0
    /// 不为空时只有两种颜色，这里是各个位置上第二种占的比例
    var blends: [Double] = []
    /// 图案：编号、底色、间距
    var pattern: UInt8 = 0, back: UInt32 = 0, spacing: UInt8 = 0
}

struct WsdShape: Sendable {
    var kind: UInt16
    var flags: UInt32 = 0
    var stroke: UInt32 = 0, width = 0, dash = 0
    var startArrow: UInt16 = 0, endArrow: UInt16 = 0
    /// 一条路径由几组首尾相接的线段组成
    var paths: [[WsdSegment]] = []
    var fill: WsdPaint?
    var children: [WsdShape] = []
    var matrix = WsdMatrix()
    /// 在文件里的位置
    var range = 0..<0
}

struct WsdCanvas: Sendable {
    var flags: UInt32 = 0
    /// 栅格、视角，自定的原点，参考线（横线的 y、竖线的 x）
    var gridFlags = FigureGrid.standardFlags, gridOrigin = WsdPoint(), rows: [Double] = [], columns: [Double] = []
    var shapes: [WsdShape] = []
    /// 图形的个数和全部图形在文件里的位置
    var shapesRange = 0..<0
    var frame: (x: Double, y: Double, width: Double, height: Double) = (0, 0, 0, 0)
    var matrix = WsdMatrix()
    /// 锚点偏移
    var offset = WsdPoint()
}

/// 页眉或页脚：平常、偶数页、首页各一份
struct WsdRunning: Sendable {
    enum Mode: Sendable { case inherits, hidden, own }
    var mode = Mode.inherits
    var hidesFirst = false
    var every: WsdTable?, even: WsdTable?, first: WsdTable?
}

struct WsdPage: Sendable {
    enum Kind: Sendable { case text, drawing }
    var kind: Kind
    var name = ""
    var master: UInt16 = 0
    /// 用哪个版面
    var format: UInt16 = 0
    /// 首页、偶数页用不用单独的背景
    var hasFirst = false, hasEven = false
    /// 标志在文件里的位置；整页记录的范围，从类型算起；起始页码的位置
    var bitsAt = 0, range = 0..<0, startAt = 0
    /// 换页效果的 8 个字节，在标志后面
    var turn: [UInt8]?
    /// 版面编号的位置；名称起到画布前；页眉页脚连同前面标志的范围，和两者各自的范围；画布的范围
    var formatAt = 0, nameAt = 0, partsRange = 0..<0, headerRange = 0..<0, footerRange = 0..<0, canvasRange = 0..<0
    /// 从第几页数起，0 为接着前面；节的类型：1 始于奇数页，2 始于偶数页
    var startNumber: UInt16 = 0, type: UInt32 = 0
    var header = WsdRunning(), footer = WsdRunning()
    var canvases: [WsdCanvas] = []
    var body: WsdTable?
}

extension WsdReader {
    // MARK: 文字

    mutating func text() throws -> WsdLine {
        var line = WsdLine()
        line.font = try u16()
        let count = try count32()
        guard count > 0 else { return line }
        let characters = try words(count)
        // 更早的版本把 0x20 以下都当控制字符
        let limit: UInt16 = version >= 0x2000634 ? 9 : 0x20
        var fonts = [UInt16](repeating: 0, count: count)
        var left = 0, font: UInt16 = 0
        for i in 0..<count where characters[i] >= limit {
            if left == 0 {
                left = Int(try u16())
                font = try u16()
                guard left > 0, left <= count - i else { throw damaged() }
            }
            fonts[i] = font
            left -= 1
        }
        line.atoms.reserveCapacity(count)
        for i in 0..<count {
            let c = characters[i]
            if c >= limit {
                line.atoms.append(.char(c, font: fonts[i]))
            } else if (4...8).contains(c) {
                let start = position
                var o = try object(try u16())
                o.marker = c
                o.range = start..<position
                line.atoms.append(.object(o))
            } else {
                line.atoms.append(.char(c, font: try u16()))
            }
        }
        return line
    }

    /// 公式框里的一行
    private mutating func textLine() throws -> WsdLine {
        var line = try text()
        if version >= 0x1080621 { line.tail = try u16() }
        return line
    }

    private mutating func paragraphLine() throws -> WsdLine {
        var line = try text()
        line.style = try u16()
        line.leading = try i16()
        if line.style & 0x8000 != 0 {
            line.style &= 0x7fff
            if version >= 0x1070614 { line.extra.flag = try u8() }
        }
        if version >= 0x1080621 {
            line.minimumHeight = try i16()
            if version >= 0x2000432 { line.extra.spacing = Array(try take(4)) }
        }
        return line
    }

    private mutating func paragraphWords(_ line: inout WsdLine) throws {
        let bits = try u8()
        if bits & 1 != 0 { line.extra.first = try u16() }
        if bits & 2 != 0 { line.exam = try u16() }
        if bits & 4 != 0 { line.extra.last = try u16() }
    }

    /// 段落样式后面的部分，新格式的文件和剪贴板一样
    mutating func paragraphRest(_ line: inout WsdLine) throws {
        line.leading = try i16()
        line.minimumHeight = try i16()
        if version >= 0x2000432 { line.extra.spacing = Array(try take(4)) }
        try paragraphWords(&line)
    }

    private mutating func paragraph() throws -> WsdLine {
        let start = position
        var line = try paragraphLine()
        if version >= 0x200012f {
            try paragraphWords(&line)
        } else {
            try skip(2)
            if version >= 0x109082b {
                let exam = try u16()
                if exam != 0, exam & 0x8000 == 0 { line.exam = exam }
            }
        }
        line.range = start..<position
        return line
    }

    private mutating func lineBox(_ line: (inout WsdReader) throws -> WsdLine) throws -> WsdBox {
        var box = WsdBox()
        box.flags = try u16()
        box.countAt = position
        let count = try count32(), start = position
        for _ in 0..<count { box.lines.append(try line(&self)) }
        box.linesRange = start..<position
        box.tail = Array(try take(2))
        return box
    }

    mutating func equationBox() throws -> WsdBox {
        try within("公式") { r in
            var box = try r.lineBox { try $0.textLine() }
            box.tail += try r.take(2)
            return box
        }
    }

    mutating func paragraphBox() throws -> WsdBox {
        let box = try lineBox { try $0.paragraph() }
        if version >= 0x2000331, try u8() & 2 != 0 { try skip(4) }
        return box
    }

    mutating func textBox() throws -> WsdBox {
        try within("文本框") { r in
            var box = try r.paragraphBox()
            let bits = try r.u8()
            box.padding = [try r.i16(), try r.i16()]
            guard bits & 0x80 != 0 else { return box }
            if r.version >= 0x109082b {
                _ = try r.lineBox { r in
                    let line = try r.paragraphLine()
                    try r.skip(4)
                    return line
                }
            } else {
                try r.skip(Int(try r.u8()) * 4)
            }
            return box
        }
    }

    // MARK: 内嵌对象

    /// 旧版本的方框：标志的低 4 位是形状，0x10–0x80 是左、上、右、下四条边，0x8000 是四周留 0.5 毫米（逐个改字节在 EE 里看过）
    private mutating func oldBorder(_ flags: UInt16) throws -> WsdStyles.Border? {
        let width = try u16()
        try skip(2)
        let line = try u32(), fill = try u32(), shape = flags & 0xf, room: UInt16 = flags & 0x8000 != 0 ? 200 : 0
        // 只画几条边的还表示不了，照没有指定样子的画
        guard flags & 0xf0 == 0xf0 else { return nil }
        return .init(shape: [12: 0, 13: 2, 14: 1, 15: 0][shape] ?? shape, width: width, paddingX: room, marginX: 0, paddingY: room, marginY: 0, line: line, fill: fill)
    }

    private mutating func object(_ kind: UInt16) throws -> WsdObject {
        var o = WsdObject(kind: kind)
        // 公式框读完的位置，后面的字节原样留着
        var bodyEnd = position
        func characterObject(_ r: inout WsdReader) throws { o.font = try r.u16(); o.flags = try r.u16(); bodyEnd = r.position }
        func boxes(_ r: inout WsdReader) throws {
            try characterObject(&r)
            for _ in 0..<Int(try r.u8()) { o.boxes.append(try r.equationBox()) }
            bodyEnd = r.position
        }
        switch kind {
        case WsdKind.blank:
            try boxes(&self)
            o.value = try u16()
        case 0x11...0x16, 0x19, 0x1a, 0x1b, 0x1f:
            try boxes(&self)
        case WsdKind.pinyin:
            try boxes(&self)
            o.strings = [try characters(1)]
        case WsdKind.matrix:
            try boxes(&self)
            if o.flags & 0x8000 != 0 { try skip(Int(try u8())) }
        case WsdKind.function:
            try boxes(&self)
            try skip(4)
            o.strings = [try characters(Int(try u8()))]
        case WsdKind.classBox:
            try boxes(&self)
            if version >= 0x109092d { try skip(4) }
        case WsdKind.chemistry:
            try boxes(&self)
            o.strings = [try characters(max(try i16(), 0))]
        case WsdKind.smallScript, WsdKind.choice:
            try characterObject(&self)
        case WsdKind.upper:
            try characterObject(&self)
            o.value = try u16()
            o.strings = [try characters(Int(o.flags & 0xff))]
        case WsdKind.word, WsdKind.autoText:
            try characterObject(&self)
            try skip(4)
            o.strings = [try characters(Int(try u8()))]
        case WsdKind.special:
            try characterObject(&self)
            o.value = try u16()
        case WsdKind.chooseBox:
            try characterObject(&self)
            o.value = try u16()
            let a = Int(try u8()), b = Int(try u8())
            o.strings = [try characters(a), try characters(b)]
        case WsdKind.box:
            try boxes(&self)
            if version >= 0x200012f {
                o.value = try u16()
            } else if version >= 0x200002e {
                try skip(16)
            } else {
                o.border = try oldBorder(o.flags)
            }
        case WsdKind.embedder:
            try characterObject(&self)
            o.canvas = try markedCanvas()
            try skip(4)
        case WsdKind.table, WsdKind.dataTable:
            o.table = try dataTable()
        case WsdKind.canvas:
            let x = try i32(), y = try i32()
            o.canvas = try markedCanvas()
            o.canvas?.offset = WsdPoint(x: Double(y), y: Double(x))
        case WsdKind.bookmark:
            o.value = try u16()
        case WsdKind.note:
            try characterObject(&self)
            o.boxes = [try paragraphBox()]
        default:
            throw unsupported("内嵌对象 0x\(String(kind, radix: 16))")
        }
        o.tail = Array(bytes[bodyEnd..<position])
        return o
    }

    // MARK: 表格

    private mutating func table(wide: Bool) throws -> WsdTable {
        try within("表格") { r in
            var t = WsdTable()
            let count = try r.count32()
            t.columns = Int(try r.u16())
            t.rows = Int(try r.u16())
            for _ in 0..<count { t.cells.append(try r.cell(wide: wide)) }
            try r.skip(4)
            t.padding = try (0..<4).map { _ in Int(try r.i16()) }
            try r.skip(2)
            t.widths = try (0..<t.columns).map { _ in Double(try r.i32()) }
            t.heights = try (0..<t.rows).map { _ in Double(try r.i32()) }
            return t
        }
    }

    private mutating func cell(wide: Bool) throws -> WsdTable.Cell {
        var c = WsdTable.Cell()
        c.box = try paragraphBox()
        try skip(2)
        c.column = Int(try u16())
        c.row = Int(try u16())
        c.columnEnd = Int(try u16())
        c.rowEnd = Int(try u16())
        c.style = try u16()
        if wide { try split(of: &c) }
        return c
    }

    /// 跨页的剪贴板里，换到下一格时写的分栏
    mutating func cellSplit() throws {
        var c = WsdTable.Cell()
        try skip(2)
        try split(of: &c)
    }

    private mutating func split(of c: inout WsdTable.Cell) throws {
        try skip(2)
        let begin = position, columns = Int(try u8())
        c.split = begin..<position
        guard columns > 0 else { return }
        if version >= 0x1070210 { try skip(4) }
        (c.dividerWidth, c.dividerKind, c.dividerColor) = (try u32(), try u8(), try u32())
        let equal = try u8() & 1 != 0
        c.columns = columns
        c.columnWidths = try (0..<(equal ? 1 : columns)).map { _ in try i32() }
        c.gaps = try (0..<(equal ? min(columns - 1, 1) : columns - 1)).map { _ in try i32() }
        c.split = begin..<position
    }

    private mutating func dataTable() throws -> WsdTable {
        var t = try table(wide: false)
        t.offset = try i32()
        try skip(4 + 1)
        t.flags = try u32()
        t.margins = try (0..<4).map { _ in Int(try i16()) }
        try skip(2)
        return t
    }

    private mutating func mainTable() throws -> WsdTable {
        let kind = try u16()
        return try table(wide: kind & 0x1ff == 0x180)
    }

    private mutating func topTable() throws -> WsdTable {
        if version >= 0x107000d { try skip(4) }
        if version >= 0x1070210 { try skip(16) }
        return try mainTable()
    }

    // MARK: 页面

    mutating func pages() throws -> [WsdPage] {
        try within("页面") { r in
            try r.skip(2)
            var pages: [WsdPage] = []
            r.pageCountAt = r.position
            for _ in 0..<(try r.count16()) {
                pages.append(try r.page(try r.u16()))
            }
            return pages
        }
    }

    /// 一页，类型已经读过
    mutating func page(_ kind: UInt16) throws -> WsdPage {
        let begin = position - 2
        switch kind {
        case 0x2001:
            var page = try pageBase(.text)
            let canvasAt = position
            page.canvases = try canvasList()
            page.canvasRange = canvasAt..<position
            page.body = try topTable()
            page.range = begin..<position
            return page
        case 0x2002, 0x200f:
            var page = try pageBase(.drawing)
            try skip(2)
            page.canvases = try canvasList()
            page.range = begin..<position
            return page
        default: throw unsupported("页面类型 0x\(String(kind, radix: 16))")
        }
    }

    private mutating func pageBase(_ kind: WsdPage.Kind) throws -> WsdPage {
        var page = WsdPage(kind: kind)
        page.bitsAt = position
        let bits = try u32()
        page.type = bits & 3
        page.hasFirst = bits & 8 != 0
        page.hasEven = bits & 0x10 != 0
        if (bits >> 2) & 1 != 0 { page.turn = Array(try take(8)) }
        page.formatAt = position
        page.format = try u16()
        try skip(4)
        page.master = version > 0x107010e ? try u16() : UInt16(truncatingIfNeeded: try i32())
        page.nameAt = position
        page.name = try characters(Int(try u8()))
        let partsAt = position, parts = try u8(), headerAt = position
        if parts & 1 != 0 { page.header = try within("页眉") { try $0.running() } }
        let footerAt = position
        if parts & 2 != 0 { page.footer = try within("页脚") { try $0.running() } }
        (page.partsRange, page.headerRange, page.footerRange) = (partsAt..<position, headerAt..<footerAt, footerAt..<position)
        func mode(_ v: UInt32) -> WsdRunning.Mode { v & 3 == 0 ? .inherits : v & 3 == 1 ? .hidden : .own }
        // 标志是首页不显示；首页另有表格的不看它（在 EE 里试过）
        (page.header.hidesFirst, page.header.mode) = (bits & 0x40 != 0, mode(bits >> 7))
        (page.footer.hidesFirst, page.footer.mode) = (bits & 0x200 != 0, mode(bits >> 10))
        page.startAt = position
        page.startNumber = try u16()
        return page
    }

    private mutating func running() throws -> WsdRunning {
        let bits = try u8()
        var out = WsdRunning()
        for (n, key) in [\WsdRunning.every, \.even, \.first].enumerated() where bits & (1 << n) != 0 {
            out[keyPath: key] = try mainTable()
            if version < 0x1070210 { try skip(4) }
        }
        return out
    }

    mutating func masterPage() throws -> WsdStyles.Master {
        let kind = try u16()
        var master = WsdStyles.Master(numbers: try (0..<7).map { _ in try i32() })
        let begin = position
        master.background = try backgroundPage()
        master.backgroundRange = begin..<position
        try skip(Int(try u16()) * 2)
        master.scheme = try u16()
        if version < 0x109092d { master.pageNumber = try pageNumber() }
        guard kind != 0x2081 else { return master }
        master.layoutAt = position
        master.layout = try u32()
        master.gutterAt = position
        master.gutter = try i32()
        try skip(4 + 2 + 4)
        master.partsRange = position..<position + 1
        let parts = try u8()
        if parts & 1 != 0 { master.first = try backgroundPage() }
        master.partsRange = master.partsRange.lowerBound..<position
        if parts & 2 != 0 { master.even = try backgroundPage() }
        return master
    }

    private mutating func backgroundPage() throws -> [WsdCanvas] {
        let canvases = try canvasList()
        try skip(2)
        return canvases
    }

    mutating func formatPage(master: UInt16) throws -> WsdStyles.Format {
        let begin = position
        var format = WsdStyles.Format(master: master, background: try backgroundPage())
        try skip(4)
        format.numberRange = position..<position
        if version >= 0x109092d { format.pageNumber = try pageNumber() }
        format.numberRange = format.numberRange.lowerBound..<position
        format.range = begin..<position
        return format
    }

    @discardableResult
    mutating func pageNumber() throws -> WsdStyles.PageNumber {
        let words = try (0..<4).map { _ in try u16() }
        return .init(words: words, text: try string())
    }

    // MARK: 画布和图形

    /// 图形页和母版只有一块画布；文字页前面写画布个数。
    private mutating func canvasList() throws -> [WsdCanvas] {
        let first = try u16()
        if first == 0x2020 { return [try canvas()] }
        return try (0..<Int(first)).map { _ in try markedCanvas() }
    }

    private mutating func markedCanvas() throws -> WsdCanvas {
        guard try u16() == 0x2020 else { throw damaged() }
        return try canvas()
    }

    private mutating func canvas() throws -> WsdCanvas {
        try within("画布") { r in
            var c = WsdCanvas()
            try r.skip(2)
            guard r.version >= 0x107000d else { throw WsdError.tooOld(r.version) }
            // 栅格和参考线
            c.gridFlags = try r.u32()
            c.gridOrigin = WsdPoint(x: try r.float(), y: try r.float())
            let a = max(try r.i16(), 0), b = max(try r.i16(), 0)
            c.rows = try (0..<a).map { _ in Double(try r.i32()) }
            c.columns = try (0..<b).map { _ in Double(try r.i32()) }
            if r.version >= 0x1090629 {
                c.flags = try r.u32()
                try r.skip(4)
            } else {
                c.flags = UInt32(try r.u16())
                if c.flags & 0x8000 != 0 { try r.skip(4) }
                c.flags &= 0x73ff
            }
            let begin = r.position
            for _ in 0..<(try r.count32()) { c.shapes.append(try r.shape(try r.u16())) }
            c.shapesRange = begin..<r.position
            if c.flags & 0x1000 != 0 {
                let v = try (0..<4).map { _ in Double(try r.i32()) }
                c.frame = (v[0], v[1], v[2], v[3])
            } else if c.flags & 0x2000 != 0 {
                try r.skip(Int(try r.u16()) * 8)
            } else {
                let v = try (0..<4).map { _ in Double(try r.i16()) * 4 }
                c.frame = (v[0], v[1], v[2], v[3])
            }
            c.matrix = try r.matrix()
            return c
        }
    }

    struct SegmentOptions: OptionSet, Sendable {
        var rawValue: Int
        /// 路径里的线段共用一个矩阵，自己不再写
        static let sharedMatrix = SegmentOptions(rawValue: 1)
    }

    mutating func shape(_ kind: UInt16) throws -> WsdShape {
        try within("图形") { r in
            var s = WsdShape(kind: kind)
            let begin = r.position - 2
            switch kind {
            case 0x3109: try r.line(&s)
            case 0x320b, 0x3a03: try r.capped(&s)
            case 0x330f: try r.path(&s)
            case 0x3008: try r.group(&s)
            case 0x3908:
                try r.line(&s)
                let bits = try r.u32()
                if bits & 0x2000_0000 != 0 { try r.skip(2) }
                if bits & 0x8000_0000 != 0 { try r.skip(0x28) }
            case 0x3a08, 0x3e00: try r.shapeBase(&s)
            case 0x3700: throw r.unsupported("其他程序嵌入的对象（OLE）")
            default: throw r.unsupported("图形 0x\(String(kind, radix: 16))")
            }
            s.range = begin..<r.position
            return s
        }
    }

    private mutating func shapeBase(_ s: inout WsdShape) throws {
        s.flags = try u32()
        try skip(2)
        if s.kind != 0x330f { s.paths = [[try segment(try u16(), [])]] }
    }

    private mutating func line(_ s: inout WsdShape) throws {
        try shapeBase(&s)
        s.stroke = try u32()
        s.dash = try i32()
        s.width = try i32()
    }

    private mutating func capped(_ s: inout WsdShape) throws {
        try line(&s)
        guard s.flags & 0x30 != 0 else { return }
        s.startArrow = try u16()
        s.endArrow = try u16()
    }

    private mutating func path(_ s: inout WsdShape) throws {
        try capped(&s)
        let bits = try u8()
        let options: SegmentOptions = bits & 8 != 0 ? .sharedMatrix : []
        if bits & 2 != 0 {
            s.paths = [[try segment(try u16(), options)]]
        } else {
            let count = bits & 1 != 0 ? 1 : try count16()
            s.paths = try (0..<count).map { _ in try segments(options) }
        }
        if bits & 8 != 0 {
            let m = try matrix()
            for i in s.paths.indices { for j in s.paths[i].indices { s.paths[i][j].matrix = m } }
        }
        if bits & 0x10 != 0 { s.fill = try brush(try u8()) }
        if bits & 0x20 != 0 { try skip(14) }
        try skip(1)
    }

    private mutating func group(_ s: inout WsdShape) throws {
        if version < 0x109092d { try shapeBase(&s) } else { try line(&s) }
        if s.flags & 0x7000 != 0 { try skip((version >= 0x1070511 ? 8 : 0) + 8 + 8) }
        for _ in 0..<(try count16()) { s.children.append(try shape(try u16())) }
        s.matrix = try matrix()
        if version >= 0x1070615 { try skip(2) }
    }

    mutating func segments(_ options: SegmentOptions) throws -> [WsdSegment] {
        let result = try (0..<(try count32())).map { _ in try segment(try u16(), options) }
        if version < 0x1070612 { try skip(2) }
        return result
    }

    private mutating func point() throws -> WsdPoint { WsdPoint(x: Double(try i32()), y: Double(try i32())) }

    private mutating func segment(_ kind: UInt16, _ options: SegmentOptions) throws -> WsdSegment {
        try within("线段 0x\(String(kind, radix: 16))") { r in
            var s = WsdSegment(kind: kind)
            func readMatrix(_ r: inout WsdReader) throws { if !options.contains(.sharedMatrix) { s.matrix = try r.matrix() } }
            func base(_ r: inout WsdReader) throws {
                try readMatrix(&r)
                for _ in 0..<(try r.count16()) { s.points.append(try r.point()) }
            }
            func rect(_ r: inout WsdReader) throws { try base(&r); try r.skip(5) }
            func holder(_ r: inout WsdReader) throws {
                try rect(&r)
                if try r.u16() == 7 { s.box = try r.textBox() }
            }
            func image(_ r: inout WsdReader) throws {
                try holder(&r)
                try r.skip(1)
                if r.version < 0x106080c { throw WsdError.tooOld(r.version) }
                s.image = try r.u16()
                try r.skip(8)
            }
            func arc(_ r: inout WsdReader) throws {
                if r.version >= 0x107010e { try base(&r) } else { try readMatrix(&r) }
                s.flag = UInt16(truncatingIfNeeded: try r.i32())
                s.numbers = [try r.float(), try r.float(), try r.float()]
                s.points.append(try r.point())
            }
            func polygon(_ r: inout WsdReader) throws {
                try readMatrix(&r)
                s.flag = UInt16(try r.u8())
                s.points = [try r.point()]
                s.numbers = [try r.float(), Double(try r.i32())]
            }
            /// 刻度的高（文字刻度是字体）、一小格、标志
            func ruler(_ r: inout WsdReader) throws { try base(&r); s.numbers = [Double(try r.u16()), Double(try r.u16())]; s.flag = UInt16(try r.u8()) }
            /// 控制点：带动哪些图形
            func control(_ r: inout WsdReader) throws { try base(&r); try r.skip(Int(try r.u16()) * 8) }
            func label(_ r: inout WsdReader) throws { try base(&r); s.dimension = WsdDimension(style: try r.u16()) }
            /// 点、样式和若干公式框
            func labels(_ r: inout WsdReader) throws {
                try label(&r)
                s.dimension?.boxes = try (0..<Int(try r.u8())).map { _ in try r.equationBox() }
            }

            switch kind {
            case 0x4281, 0xd083: try rect(&r)
            case 0x4285, 0x4701...0x4704, 0x4708, 0x4a8a, 0x6001, 0xc081: try base(&r)
            // 带子的宽、朝哪边
            case 0x480f, 0x4c0e: try base(&r); s.numbers = [Double(try r.u16())]; s.flag = UInt16(try r.u8())
            // 外角的方向、外半径，然后是里面的角的方向、半径
            case 0x4087: try polygon(&r); s.numbers += [try r.float(), Double(try r.i32())]
            case 0x4286: try polygon(&r)
            // 弹簧：高、两头引线的长、圈数
            case 0x410b, 0x410c: try base(&r); s.numbers = [Double(try r.i32()), Double(try r.i32()), Double(try r.u8())]
            case 0x410d: try base(&r); s.numbers = [Double(try r.i32()), Double(try r.i32())]
            case 0x4282, 0x42c1, 0x4306, 0x4307: try arc(&r)
            case 0x4283: try base(&r); s.numbers = try (0..<4).map { _ in Double(try r.i32()) }
            case 0x4284: try base(&r); s.numbers = try (0..<4).map { _ in try r.float() }
            // 墙的厚、圆角的半径、分段线的高
            case 0x4488, 0x4705, 0x6004: try base(&r); s.numbers = [Double(try r.i32())]
            // 圆角的半径、管子的粗
            case 0x4489: try base(&r); s.numbers = [Double(try r.i32()), Double(try r.i32())]
            case 0x5001...0x5003, 0x6007, 0x6009: try ruler(&r)
            // 低 7 位是每段中间加几个箭头，最高位是每一小段都画；早先的版本总是都画
            case 0x5004: try base(&r); s.flag = UInt16(try r.u8()) | (r.version < 0x200002e ? 0x80 : 0)
            // 条数或间隔，另一头（里圈）的半径
            case 0x5005: try arc(&r); s.numbers += [Double(try r.u8()), try r.float()]
            case 0x6003: try arc(&r); s.numbers += [Double(try r.i32()), try r.float()]
            case 0x5006:
                try base(&r)
                var a = try r.axes()
                a.font = try r.u16()
                a.offsets = try (0..<6).map { _ in try r.float() }
                let bits = try r.u8()
                for i in 0..<3 where bits & 1 << UInt8(i) != 0 { a.names[i] = try r.equationBox() }
                s.axes = a
            case 0x6002: try rect(&r); s.flag = try r.u16()
            case 0x6005: try base(&r); s.numbers = [Double(try r.u16())]
            case 0x6006:
                try rect(&r)
                s.font = try r.u16()
                s.text = try r.string()
                try r.skip(4)
            case 0x600a, 0x600b:
                try ruler(&r)
                s.font = UInt16(s.numbers[0])
                // 原点处的数、一大格增加多少，单位百分之一
                if r.version < 0x1090326 { try r.skip(4); s.numbers += [0, 100] } else { s.numbers += [Double(try r.i32()), Double(try r.i32())] }
            case 0x600d:
                try base(&r)
                s.font = try r.u16()
                try r.skip(2)
                let a = Int(try r.u8()), b = Int(try r.u8()), c = Int(try r.u8())
                try r.skip(1 + 1 + 8)
                s.text = try r.characters(a + b + c)
                s.numbers = [Double(a), Double(b), Double(c)]
            // 四肢直的还是圆的、身高，13 个关节的角度和长度
            case 0x600e: try base(&r); s.numbers = [Double(try r.u32()), Double(try r.i32())] + (try (0..<13).map { _ in try r.float() }) + (try (0..<13).map { _ in Double(try r.u16()) })
            // 哪一种键、粗细
            case 0x6010: try base(&r); s.flag = UInt16(try r.u8()); s.numbers = [Double(try r.u16())]
            case 0x7001, 0x7002: try base(&r)
            case 0x7101...0x7105, 0x7107, 0x710d: try control(&r)
            case 0x7106: try control(&r); try r.skip(8)
            case 0x7108: try control(&r); try r.skip(12 + 8 + 4)
            case 0x7109: try control(&r); try r.skip(8)
            case 0x710a...0x710c: try control(&r); try r.skip(4)
            case 0x8001: try label(&r); s.dimension?.angle = try r.float(); s.dimension?.items = try r.dimensionItems(isArc: false)
            case 0x8002: try label(&r); s.dimension?.angle = try r.float(); s.dimension?.radius = Double(try r.i32()); s.dimension?.items = try r.dimensionItems(isArc: true)
            // 文字写在第几段上
            case 0x8003, 0x8103: try labels(&r); s.numbers = [Double(try r.u16())]
            case 0x800f: try labels(&r); try r.skip(2)
            // 横线还是圆圈
            case 0x8004: try labels(&r); s.numbers = [Double(try r.u8())]
            // 圆心、半径、文字离圆心多远、角度
            case 0x8006, 0x8007: try labels(&r); s.numbers = try (0..<4).map { _ in Double(try r.i32()) } + [try r.float()]
            case 0x8008: try labels(&r); try r.skip(4)
            case 0x8009: try labels(&r)
            // 角度、指着的点
            case 0x800a, 0x800d: try labels(&r); s.numbers = [try r.float(), Double(try r.i32()), Double(try r.i32())]
            // 括号的高、角度
            case 0x800b: try labels(&r); s.numbers = [Double(try r.i32()), try r.float()]
            case 0x800c: try labels(&r); try r.skip(6)
            case 0x800e:
                try label(&r)
                if try r.u8() & 0xc != 0 {
                    let count = Int(try r.u8())
                    s.font = try r.u16()
                    s.text = try r.characters(count)
                }
            case 0x9001, 0x9404: try base(&r); try r.skip(8)
            case 0x9002, 0x9003: try base(&r); try r.skip(8); try r.skip(Int(try r.u8() & 0xf) * 4)
            case 0xa001:
                try holder(&r)
                try r.skip(4)
                s.table = try r.mainTable()
            case 0xa002:
                // 低 4 位为对齐方式
                s.flag = UInt16(try r.u8())
                try r.skip(4)
                s.points = [try r.point()]
                s.numbers = [try r.float(), try r.float()]
                try readMatrix(&r)
                s.box = try r.equationBox()
            case 0xa004, 0xa008, 0xafff:
                try holder(&r)
                if try r.u16() == 7 { s.box = try r.textBox() }
            case 0xa010, 0xa100: try image(&r)
            case 0xa030: try image(&r); try r.skip(r.version >= 0x1080216 ? 4 : 1); _ = try r.string()
            case 0xa040:
                try base(&r)
                try r.skip(16)
                try r.skip(r.version >= 0x1080216 ? 4 : 1)
                _ = try r.string()
            case 0xb001: try rect(&r); if r.version >= 0x109092d { try r.skip(8) }
            default: throw r.unsupported("线段 0x\(String(kind, radix: 16))")
            }
            return s
        }
    }

    private mutating func dimensionItems(isArc: Bool) throws -> [WsdDimension.Item] { try (0..<Int(try u8())).map { _ in try dimensionItem(isArc: isArc, isMain: true) } }

    /// 一项标注。各层的第一项（isMain）后面还有层高和接着往后标的几项
    private mutating func dimensionItem(isArc: Bool, isMain: Bool) throws -> WsdDimension.Item {
        try within("尺寸标注") { r in
            var item = WsdDimension.Item(box: try r.equationBox(), place: try r.point(), end: isArc ? WsdPoint(x: try r.float(), y: Double(try r.i32())) : try r.point())
            let count = Int(try r.u8())
            if isArc { item.isForward = try r.u8() & 1 != 0 }
            item.children = try (0..<count).map { _ in try r.dimensionItem(isArc: isArc, isMain: true) }
            if isMain {
                item.level = Double(try r.i32())
                item.next = try (0..<Int(try r.u8())).map { _ in try r.dimensionItem(isArc: isArc, isMain: false) }
            }
            return item
        }
    }

    private mutating func axes() throws -> WsdAxes {
        func half(_ r: inout WsdReader) throws -> WsdAxes.Half {
            var h = WsdAxes.Half(flags: try r.u16(), step: try r.u16())
            let division = Int(try r.i32())
            (h.parts, h.start) = (division & 0xff, division >> 8)
            h.increment = try r.u32()
            return h
        }
        var a = WsdAxes(x: try half(&self), y: try half(&self))
        if version >= 0x200012f {
            let count = Int(try u8())
            a.hasMore = count > 0
            try skip(count * 9)
        }
        a.tick = Double(try u16())
        a.tickWidths = [Int(try u16()), Int(try u16())]
        a.tickColors = [try u32(), try u32()]
        a.gridWidths = try (0..<3).map { _ in Int(try u16()) }
        a.gridDashes = try (0..<3).map { _ in try u8() }
        a.gridColors = try (0..<3).map { _ in try u32() }
        try skip(4 + 1)
        if version >= 0x109082b { try skip(8) }
        return a
    }

    // MARK: 笔刷

    @discardableResult
    mutating func brush(_ kind: UInt8) throws -> WsdPaint {
        try within("填充 0x\(String(kind, radix: 16))") { r in
            var paint = WsdPaint(kind: kind)
            paint.opacity = try r.u8()
            switch kind {
            case 0x1: paint.color = try r.u32()
            case 0x2: try r.skip(2); paint.color = try r.u32(); try r.skip(4)
            case 0x13:
                _ = try r.matrix()
                let bits = try r.u32(), count = try r.count32()
                if r.version < 0x106080c { throw WsdError.tooOld(r.version) }
                if bits & 0x10 != 0 {
                    // 两种颜色，后面是各处的位置和混合的比例。Wine 里的 EE 不画渐变，两组数的先后按取值推断
                    let first = try r.u32(), last = try r.u32()
                    paint.color = first
                    paint.colors = [first, last]
                    paint.stops = try (0..<count).map { _ in try r.float() }
                    paint.blends = try (0..<count).map { _ in try r.float() }
                } else {
                    guard count > 0 else { throw r.damaged() }
                    paint.colors = try (0..<count).map { _ in try r.u32() }
                    paint.stops = try (0..<count).map { _ in try r.float() }
                    paint.color = paint.colors[0]
                }
                // 中心点，用途未核实
                try r.skip(4 + 4)
                paint.angle = Double(try r.u16())
                // 渐变铺开的范围
                try r.skip(16)
            case 0x14:
                _ = try r.matrix()
                paint.pattern = try r.u8()
                try r.skip(1)
                paint.color = try r.u32()
                paint.back = try r.u32()
                paint.spacing = try r.u8()
            case 0x15, 0x16:
                _ = try r.matrix()
                if r.version < 0x106080c { throw WsdError.tooOld(r.version) }
                paint.image = try r.u16()
                try r.skip(8)
                if kind == 0x15 { try r.skip(12) }
            default: throw r.unsupported("填充 0x\(String(kind, radix: 16))")
            }
            return paint
        }
    }
}
