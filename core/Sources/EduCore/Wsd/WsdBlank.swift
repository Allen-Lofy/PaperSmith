import CoreBase
/// 从零写一份只有一个空段的 .wsd，新建的文档在它上面写内容。
///
/// 字段的先后见 wsd-format.md。含义不明的设置取 EE 自己写出的文件里最常见的值；没有在 Windows 的 EE 里打开验证过。
struct WsdBlank {
    /// 2.0.7.53。2.0.8 也能读，且不带那几个含义未解的新字段
    static let version: UInt32 = 0x2000735

    var version = Self.version
    var page = PageSetup()
    /// 页码的文字，写法和 PageSetup 相同；空的不显示
    var number = "", isNumberOnTop = false
    /// 正文，测试时可以直接写成编码好的行；默认一个空段
    var lines = [Self.emptyLine]
    var fonts: [UInt16: WsdStyles.Font] = [0: Self.plainFont]
    var paragraphs: [UInt16: WsdStyles.Paragraph] = [1: .init(attributes: 0x400)]
    /// 文件最后另外多出来的字节
    var ending: [UInt8] = []

    static let fontNames = ["宋体", "Times New Roman", "FS Math Type"]
    static var plainFont: WsdStyles.Font {
        var font = WsdStyles.Font(family: 1)
        font.latinFamily = 2
        return font
    }
    static var emptyLine: WsdLine {
        var line = WsdLine()
        (line.font, line.style, line.leading, line.minimumHeight) = (0, 1, 50, 150)
        return line
    }

    func data() -> Data {
        var w = WsdWriter(version: version)
        w.raw([0] + Array("WSTUDIO".utf8))
        w.u32(version)
        w.raw([0, 1, 0, 0])
        w.u32(0)
        for _ in 0..<8 { w.string("") }
        w.raw([0, 0, 0, 0] + [0, 0, 0, 0, 0x19])
        settings(&w)
        styles(&w)
        w.raw(Self.bytes("ffff007f 0000"))
        body(&w)
        // 文档末尾：绘图的默认值和页码
        w.raw(Self.bytes("14000400 09000000 34089a0b 3200 3200 9600 9600 c800 c800"))
        self.number(&w, "")
        // 填空线方案，只有这两个版本写
        if version == 0x2000836 || version == 0x2000837 { w.i32(0) }
        w.u32(UInt32(w.bytes.count + 8))
        w.u32(0xffff_ffff)
        w.raw(ending)
        return Data(w.bytes)
    }

    private static func bytes(_ hex: String) -> [UInt8] {
        let digits = hex.filter(\.isHexDigit).map { UInt8($0.hexDigitValue!) }
        return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
    }

    /// 各类字符的默认字体、公式间距和禁则
    private func settings(_ w: inout WsdWriter) {
        let text = "Times New Roman", math = "FS Math Type"
        for (name, kind) in [(text, 0), ("宋体", 0), (math, 0), (math, 2), (math, 2), (math, 0), ("PM Extra", 0), (math, 0), (text, 1), (text, 0), (math, 2)] as [(String, UInt16)] {
            w.u8(UInt8(name.utf16.count))
            w.characters(name)
            w.u16(kind)
        }
        w.raw(Self.bytes("e600 9600 3c00 3c00 3c00 5000 2800 c800 6400 3200 c800 9600 4b00 4b00 4b00 5a00 3c00 6400"))
        w.raw(Self.bytes("65050000 1400" + "00000000 00000000"))
        // 这一项从 2.0.7.53 起才有
        if version >= 0x2000735 { w.raw([0, 0, 0, 0]) }
        w.raw(Self.bytes("06000000" + "3800 f401" + "00"))
        w.raw([UInt8](repeating: 0, count: 8))
    }

    private func list<T>(_ w: inout WsdWriter, _ items: [UInt16: T], _ write: (inout WsdWriter, T) -> Void) {
        w.u16(UInt16(items.count))
        guard let last = items.keys.max() else { return }
        w.u16(last)
        for (id, item) in items.sorted(by: { $0.key < $1.key }) { w.u16(id); write(&w, item) }
    }

    private func styles(_ w: inout WsdWriter) {
        // 字体、配色、单元格、缩进、制表位、底框、编号、段落样式、填充、首字下沉、母版、文档样式、段落模板。2.0.8 起多一位
        let flags: UInt32 = 0x3300_33fc | (version >= 0x2000800 ? 0x10000 : 0)
        w.u32(flags)
        w.u32(flags)

        w.u16(UInt16(fonts.count))
        w.u16(UInt16(Self.fontNames.count))
        // 编号的上限，不是最大编号：EE 遇到编号不小于它的字体就拒绝打开
        w.u16(UInt16(Self.fontNames.count + 1))
        for (i, name) in Self.fontNames.enumerated() { w.u16(UInt16(i + 1)); w.string(name); w.string("") }
        w.u16(fonts.keys.max() ?? 0)
        for (id, font) in fonts.sorted(by: { $0.key < $1.key }) { w.u16(id); w.font(font) }

        // Office 的 12 种主题色
        list(&w, [0: "000000ff ffffffff e1eceeff 7d491fff bd814fff 4d50c0ff 59bb9bff a26480ff c6ac4bff 4696f7ff ff0000ff 800080ff"]) { w, colors in
            w.u32(0)
            w.raw(Self.bytes(colors))
        }
        list(&w, [0: [0, 0]]) { $0.raw($1) }
        list(&w, [0: [Int](repeating: 0, count: 6)]) { $0.indent($1) }
        list(&w, [0: [0]]) { $0.raw($1) }
        list(&w, [0: Self.bytes("3000 0000 c800")]) { $0.raw($1) }
        list(&w, [0: WsdStyles.Block()]) { $0.block($1) }
        list(&w, [0: WsdStyles.Bullet()]) { $0.bullet($1) }
        list(&w, paragraphs) { $0.paragraphStyle($1) }
        list(&w, [0: [0]]) { $0.raw($1) }
        w.u16(0)

        list(&w, [0: page]) { w, page in
            w.u16(0x2080)
            for mm in [page.width, page.height, page.left, page.top, page.right, page.bottom] { w.i32(Int((mm * 400).rounded())) }
            w.raw(Self.bytes("b004 b004"))
            background(&w)
            // 配色方案、左右页排法、装订线
            w.raw([0, 0, 0, 0] + [0, 0, 0, 0])
            w.i32(Int((page.gutter * 400).rounded()))
            w.raw(Self.bytes("70170000 0003 01ff0000" + "00"))
            w.u16(1)
            w.u16(0)
            background(&w)
            w.u32(0)
            self.number(&w, number)
        }
        // 正文的段落模板，单位和段落相同
        w.u16(1)
        w.raw(Self.bytes("0100 0000 3200 9600 0000 80040000"))
        // 文档样式：试题的颜色、括号和间距。中间 5 个数为 1 时选项字母等变粗，真实文件里都是 0。题与题之间不另外加空（EE 新建时为 2 毫米），和屏幕上一样只看段前距
        w.raw(Self.bytes("000a4301 050a0a0a 1e002000 00000000" + "00000000 00000000 0000" + "0000ffff ff0000ff 01ff0000 01ff0000" + "54004600"))
        for text in [" (", ") ", "", ".", "", ""] { w.string(text) }
        w.raw(Self.bytes("c8009600"))
        if flags & 0x10000 != 0 { w.raw([UInt8](repeating: 0, count: 32)) }
    }

    /// 空画布
    static func canvas(_ w: inout WsdWriter) {
        w.raw(Self.bytes("2020 ffff 10000100 00000000 00000000 00000000"))
        w.raw(Self.bytes("00100000 00000000" + "00000000"))
        w.raw([UInt8](repeating: 0, count: 16 + 1))
    }

    private func background(_ w: inout WsdWriter) {
        w.u16(1)
        Self.canvas(&w)
        w.u16(0)
    }

    private func number(_ w: inout WsdWriter, _ text: String) {
        // 位 0 不显示，位 1 首页也显示，位 2 起为上下，位 5 起为左中右
        w.u16(text.isEmpty ? 0x27 : 0x22 | (isNumberOnTop ? 0 : 4))
        w.raw(Self.bytes("0000 3200 3200"))
        w.string(text.isEmpty ? "·#n·" : text.swapping("{页码}", for: "#n").swapping("{总页数}", for: "#c"))
    }

    private func body(_ w: inout WsdWriter) {
        w.u16(0)
        w.u16(1)
        w.u16(0x2001)
        w.u32(0x18)
        // 版面、配色、保留、分组、名称、页眉页脚
        w.raw(Self.bytes("0000 0000 0000 0100 00 00 0000"))
        Self.canvas(&w)
        w.raw([UInt8](repeating: 0, count: 20))
        w.u16(0x380)
        w.i32(1)
        w.u16(1)
        w.u16(1)
        w.box(WsdBox(), lines)
        w.raw(Self.bytes("01 0000" + "0000 0000 0100 0100 0000" + "b80b"))
        let width = page.textWidth
        if page.columns > 1 {
            let gap = Int((page.columnGap * 10).rounded()), whole = Int((width * 10).rounded())
            w.u8(UInt8(page.columns))
            w.i32(whole)
            w.raw(Self.bytes("00000000 03 00000000" + "01"))
            w.i32((whole - gap * (page.columns - 1)) / page.columns)
            w.i32(gap)
        } else {
            w.u8(0)
        }
        // 正文的内边距左、上、右、下。EE 新建时上下各 1 毫米，这里不加，和屏幕上一样
        w.raw(Self.bytes("00000000 0000 00000000 00000000"))
        w.i32(Int((width * 400).rounded()))
        w.i32(0)
    }
}

private extension WsdWriter {
    /// 正文单元格：标志、段数、各段和结尾
    mutating func box(_ box: WsdBox, _ lines: [WsdLine]) {
        u16(box.flags)
        i32(lines.count)
        for line in lines { paragraph(line) }
        u16(0xffff)
    }
}

extension WsdSource {
    /// 新文档用的空白底稿，和它要显示的页码
    static func blank(_ page: PageSetup, map: WsdMap) throws -> (source: WsdSource, document: Document) {
        var blank = WsdBlank(page: page)
        // .wsd 只有一处页码，上下只能选一个
        (blank.number, blank.isNumberOnTop) = page.footer.isEmpty ? (page.header, true) : (page.footer, false)
        let document = try Document.wsd(blank.data(), name: "", map: map)
        return (document.source!, document)
    }
}
