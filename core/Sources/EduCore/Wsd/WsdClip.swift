import CoreBase
/// EduEditer 复制文字时放上剪贴板的 `SDE Text`：模式、版本，用到的样式（和样式表文件里的写法相同），再是内容。
/// 读的是 2.0.8 复制出来的，写的在它里面粘贴过。末尾可能有多出来的字节，不理会。
extension Document {
    /// 选中几段、跨页、选中表格里的几格，三种都读成普通的段落
    public static func wsdClip(_ data: Data, map: WsdMap) throws -> Document {
        var r = WsdReader(data)
        let mode = try r.u8()
        guard let mode = WsdClip.Mode(rawValue: mode) else { throw r.unsupported("剪贴板内容的种类 \(mode)") }
        r.version = try r.u32()
        guard r.version >= WsdWriter.oldestVersion else { throw WsdError.tooOld(r.version) }
        guard r.version < 0x2000938 else { throw WsdError.tooNew(r.version) }
        var styles = try r.within("样式表") { try $0.styles(hasSettings: false) }
        // 颜色可以引用配色，剪贴板上不带配色，照默认的那套
        if styles.schemes.isEmpty { styles.schemes[1] = WsdClip.scheme }
        var body = WsdTable()
        body.columns = 1
        body.cells = [WsdTable.Cell(box: try r.within("剪贴板") { try $0.clip(mode) })]
        guard !body.cells[0].box.lines.isEmpty else { throw r.damaged() }
        var page = WsdPage(kind: .text)
        page.body = body
        var file = WsdFile(version: r.version, styles: styles)
        file.pages = [page]
        var work = WsdImport(file: file, map: map, stamp: WsdImport.stamp(of: r.bytes))
        var document = try work.build(name: "")
        document.sections = [:]
        for i in document.paragraphs.indices { document.paragraphs[i].section = nil }
        return document
    }

    /// 整篇写成 EduEditer 能粘贴的样子。isInline 表示最后一段没有选到段尾，粘过去接在光标那一段里
    public func wsdClip(map: WsdMap, isInline: Bool, numberWidth: ((Paragraph, String) -> Double)? = nil) throws -> Data {
        var plain = self
        (plain.source, plain.sections, plain.playback, plain.edition) = (nil, [:], nil, .all)
        (plain.page.header, plain.page.footer, plain.page.columns, plain.page.seal, plain.page.backdrop) = ("", "", 1, nil, nil)
        plain.page.keepsQuestions = false
        for i in plain.paragraphs.indices { (plain.paragraphs[i].section, plain.paragraphs[i].play) = (nil, nil) }
        let data = try plain.wsdData(map: map, numberWidth: numberWidth), file = try WsdFile(data)
        guard let lines = file.pages.first?.body?.cells.first?.box.lines, let flagsAt = file.styles.flagsAt else { throw WsdWriteError.unwritable(["剪贴板"]) }
        var r = WsdReader(data), w = WsdWriter(version: file.version)
        r.version = file.version
        w.u8(WsdClip.Mode.lines.rawValue)
        w.u32(file.version)
        // 母版、动画、段落模板这些不带
        try r.move(to: flagsAt)
        let flags = try r.u32() & 0xffff
        w.u32(flags)
        w.u32(flags)
        w.raw(r.bytes[flagsAt + 8..<file.styles.tablesEnd])
        w.u16(WsdClip.paragraphBox)
        w.i32(WsdClip.width)
        w.i32(lines.count)
        for (i, line) in lines.enumerated() {
            try r.move(to: line.range.lowerBound)
            _ = try r.text()
            w.u16(WsdClip.Line.paragraph.rawValue)
            w.raw(r.bytes[line.range.lowerBound..<r.position])
            w.u16(line.style)
            // 1 有段首，2 没有选到段尾
            w.u8(isInline && i == lines.count - 1 ? 3 : 1)
            w.paragraphRest(line)
        }
        return Data(w.bytes)
    }
}

enum WsdClip {
    enum Mode: UInt8 { case lines = 5, cells = 0x15, pages = 0x25 }
    enum Line: UInt16 { case formula = 3, paragraph = 4 }
    static let paragraphBox: UInt16 = 0x106
    /// 原来那一栏的宽度，1/400 毫米；不知道时 EduEditer 写这个数
    static let width = 64000
    /// 跨页时两页之间的分隔，后面没有别的
    static let pageBreak: UInt16 = 0x380
    /// EduEditer 新文档用的配色
    static let scheme: [UInt32] = [0xff000000, 0xffffffff, 0xffeeece1, 0xff1f497d, 0xff4f81bd, 0xffc0504d, 0xff9bbb59, 0xff8064a2, 0xff4bacc6, 0xfff79646, 0xff0000ff, 0xff800080]
}

private extension WsdReader {
    mutating func clip(_ mode: WsdClip.Mode) throws -> WsdBox {
        var box = WsdBox()
        switch mode {
        case .lines:
            try skip(2 + 4)
            for _ in 0..<(try count32()) { box.lines.append(try clipLine(try lineKind())) }
        case .cells:
            box.lines = [try clipCells()]
        case .pages:
            while true {
                switch try u16() {
                case 0: return box
                case WsdClip.pageBreak: continue
                case WsdClip.Line.formula.rawValue: box.lines.append(try clipLine(.formula))
                case WsdClip.Line.paragraph.rawValue: box.lines.append(try clipLine(.paragraph))
                case WsdClip.paragraphBox:
                    // 换到下一格：单元格样式和分栏，粘过来用不上
                    try skip(6)
                    try cellSplit()
                case let kind where (0x2001...0x200f).contains(kind):
                    box.lines += try page(kind).body?.cells.flatMap(\.box.lines) ?? []
                default: throw unsupported("剪贴板里的这种内容")
                }
            }
        }
        return box
    }

    /// 更早的版本不写这一项
    mutating func lineKind() throws -> WsdClip.Line {
        guard version >= 0x2000634 else { return .paragraph }
        guard let kind = WsdClip.Line(rawValue: try u16()) else { throw damaged() }
        return kind
    }

    mutating func clipLine(_ kind: WsdClip.Line) throws -> WsdLine {
        let start = position
        var line = try text()
        if kind == .formula { try skip(2) } else {
            line.style = try u16()
            try skip(1)
            try paragraphRest(&line)
        }
        line.range = start..<position
        return line
    }

    /// 选中的几格：开头是选中的范围，各列、各行的位置，每格再写自己的行、列
    mutating func clipCells() throws -> WsdLine {
        let start = position
        var table = WsdTable()
        try skip(8)
        let column = Int(try u16()), row = Int(try u16())
        (table.columns, table.rows) = (Int(try u16()), Int(try u16()))
        let count = try count32()
        func sizes(_ n: Int) throws -> [Double] {
            let at = try (0...n).map { _ in try i32() }
            return zip(at, at.dropFirst()).map { Double($1 - $0) }
        }
        (table.widths, table.heights) = (try sizes(table.columns), try sizes(table.rows))
        for _ in 0..<count {
            var cell = WsdTable.Cell()
            (cell.row, cell.rowEnd, cell.column, cell.columnEnd) = (Int(try u16()), Int(try u16()), Int(try u16()), Int(try u16()))
            try skip(2)
            cell.style = try u16()
            try skip(2)
            for _ in 0..<(try count32()) { cell.box.lines.append(try clipLine(try lineKind())) }
            table.cells.append(cell)
        }
        // 位置按整张表数的，换成从选中的左上角数
        let isShifted = table.cells.contains { $0.columnEnd > table.columns || $0.rowEnd > table.rows }
        for i in table.cells.indices where isShifted {
            table.cells[i].column -= column
            table.cells[i].columnEnd -= column
            table.cells[i].row -= row
            table.cells[i].rowEnd -= row
        }
        guard table.cells.allSatisfy({ 0 <= $0.column && $0.column < $0.columnEnd && $0.columnEnd <= table.columns && 0 <= $0.row && $0.row < $0.rowEnd && $0.rowEnd <= table.rows }) else { throw damaged() }
        table.padding = [200, 0, 200, 0]
        var object = WsdObject(kind: WsdKind.table), line = WsdLine()
        (object.table, object.range) = (table, start..<position)
        line.atoms = [.object(object)]
        line.range = start..<position
        return line
    }
}
