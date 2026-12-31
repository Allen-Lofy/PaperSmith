import CoreBase
/// EE 的样式表文件 `.ssf`：标记字符串、版本 u32，后面就是 .wsd 里的样式表，只是不带母版、动画等和段落无关的部分。
/// 结构由 EE 的存取函数读出，并用它自己的函数来回存取过。
extension ParagraphStyleTable {
    static let wsdMark = "EduerParaSyles"

    public static func ssf(_ data: Data, map: WsdMap) throws -> ParagraphStyleTable {
        var r = WsdReader(data)
        guard (try? r.string()) == wsdMark else { throw WsdError.notWsd }
        r.version = try r.u32()
        guard r.version >= 0x107020f else { throw WsdError.tooOld(r.version) }
        guard r.version < 0x2000938 else { throw WsdError.tooNew(r.version) }
        let file = WsdFile(version: r.version, styles: try r.within("样式表") { try $0.styles(hasSettings: false) })
        var work = WsdImport(file: file, map: map, stamp: 0)
        return work.templates([])
    }

    /// 不分类别的题内样式在 EE 里没有对应的项，不写。
    public func ssf(map: WsdMap) throws -> Data {
        let blank = Document(name: "", paragraphs: [Paragraph(kind: .body, content: [], style: resolve(StyleFeature(kind: .body)))], styles: self)
        let data = try blank.wsdData(map: map), file = try WsdFile(data), bytes = [UInt8](data)
        var w = WsdWriter(version: file.version)
        w.string(Self.wsdMark)
        w.u32(file.version)
        let range = file.styles.range, extras = file.styles.extras.sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard let at = file.styles.flagsAt else { throw WsdWriteError.unwritable(["样式表"]) }
        let flags = extras.reduce(WsdReader.word(bytes, at)) { $0 & ~$1.bit }
        w.u32(flags)
        w.u32(flags)
        var from = at + 8
        for extra in extras {
            w.raw(Array(bytes[from..<extra.range.lowerBound]))
            from = extra.range.upperBound
        }
        w.raw(Array(bytes[from..<range.upperBound]))
        return Data(w.bytes)
    }
}

private extension WsdReader {
    static func word(_ b: [UInt8], _ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[at + $1]) << UInt32($1 * 8) } }
}
