import CoreBase
/// Windows 和 Mac 之间的字体、符号对照，来自 wsd.json。
public struct WsdMap: Codable, Sendable {
    /// 只写其中一项时，另一项用 fallback 的
    public struct Face: Codable, Sendable { public var cjk: String?, latin: String? }
    public var fonts: [String: Face] = [:]
    public var fallback = Face(cjk: "Songti SC", latin: "STIX Two Text")
    /// 写回时用的 Windows 字体：Mac 字体名 → 系统自带的字体。EE 找不到字体或字体里没有这个字时只画方框，不会换别的字体
    public var windows: [String: String]?
    /// 用这些字体的文字按数学排
    public var mathFonts: [String] = []
    /// 写公式时用的字体：字母和数字用一种，其余符号用另一种。EE 的字母字体里没有 ≥、∩ 这些符号，用错了会显示不出来
    public var mathLetterFont = "FS Math Type", mathSymbolFont = "PM Extra"
    /// 符号字体里的专用字符：字体名 → 十六进制字符码 → 普通字符
    public var symbols: [String: [String: String]] = [:]
    /// 符号字体里没有的字写成哪个专用字符：普通字符 → 十六进制字符码
    public var written: [String: String]?

    public init() {}

    func cjk(_ name: String) -> String { fonts[name]?.cjk ?? fallback.cjk ?? "Songti SC" }
    func latin(_ name: String) -> String { fonts[name]?.latin ?? fallback.latin ?? "STIX Two Text" }
    func character(_ code: UInt16, font: String) -> String? { symbols[font]?[hexText(Int(code), 4)] }

    /// 新打的公式符号写成什么字符码
    func code(for c: UInt16) -> UInt16 { UnicodeScalar(c).flatMap { written?[String($0)] }.flatMap { UInt16($0, radix: 16) } ?? c }

    /// 写回时把 Mac 字体换成 Windows 字体；有几个可选时取名字靠前的，结果才稳定。
    func windowsName(_ name: String, cjk: Bool) -> String {
        // 同名的优先
        if let same = fonts[name], (cjk ? same.cjk : same.latin) == name { return name }
        if let known = windows?[name] { return known }
        return fonts.filter { (cjk ? $0.value.cjk : $0.value.latin) == name && !mathFonts.contains($0.key) }.keys.min() ?? name
    }

    /// 存成 .wsd 再打开后的字体名：Windows 没有的字体会变成相近的另一种，比较时不算改动
    func kept(_ name: String) -> String {
        guard let face = windows?[name].flatMap({ fonts[$0] }), face.cjk != name, face.latin != name else { return name }
        return face.latin ?? face.cjk ?? name
    }

    /// 只有西文的字体
    func isLatinOnly(_ name: String) -> Bool { fonts[name].map { $0.cjk == nil } ?? false }
}

/// 从 .wsd 打开的文档带着原文件。没改过的内容写回时照抄原字节。
public final class WsdSource: Hashable, Sendable {
    struct Origin: Sendable {
        var line: WsdLine
        /// 刚打开时的样子，用来判断改没改
        var paragraph: Paragraph
        /// 在正文的第几个单元格，表格里的段落为 nil
        var cell: Int?
        /// 所在页的配色
        var scheme: [UInt32]
    }

    public let data: Data
    public let map: WsdMap
    let bytes: [UInt8]
    let file: WsdFile
    let origins: [UUID: Origin]
    /// 表格、配图和占位对应的原对象
    let objects: [String: WsdObject]
    let tables: [String: Table]
    let grids: [String: WsdTable]
    let figures: [String: Figure]
    /// 含公式标注（0xA002）的浮动画布：非公式部分的边界和公式标注的下标，供排版层用真实字度重算占的地方。
    public struct CanvasFormulaInfo: Equatable, Sendable {
        /// 非 0xA002 元素在归一化 Figure 坐标系中的边界；若画布仅含 0xA002 则为 nil
        public var nonFormulaBounds: CGRect?
        /// `figure.texts` 里来自公式标注（0xA002）的下标
        public var formulaTextIndices: [Int]
        public init(nonFormulaBounds: CGRect?, formulaTextIndices: [Int]) {
            self.nonFormulaBounds = nonFormulaBounds
            self.formulaTextIndices = formulaTextIndices
        }
    }

    private let canvasInsets: [String: CGPoint]
    private let canvasFormulaInfos: [String: CanvasFormulaInfo]

    /// 浮动画布（0x81）统一按画布原点吸附到整毫米，和 EE 一致。
    /// 原画布保留读入时的内容左上角偏移；若图经编辑/缩放，改用当前元素边界的左上角。
    public func canvasInset(for name: String, figure: Figure) -> CGPoint? {
        guard figure.offset != nil else { return nil }
        if figures[name] == figure, let pad = canvasInsets[name] { return pad }
        if let b = Figure.bounds(of: figure.elements) { return CGPoint(x: b[0], y: b[1]) }
        return .zero
    }

    /// 未被编辑过的 0x81 浮动画布若含 0xA002 公式标注，返回其非公式边界与公式标注下标。
    public func canvasFormulaInfo(for name: String, figure: Figure) -> CanvasFormulaInfo? {
        guard figure.offset != nil, figures[name] == figure else { return nil }
        return canvasFormulaInfos[name]
    }
    /// 正文的各个单元格，按先后顺序
    let cells: [WsdBox]
    /// 每个单元格在第几个页面记录里；每个页面记录的第一段（没有内容的不列）
    let cellPages: [Int], pageStarts: [(id: UUID, page: Int)]
    let page: PageSetup
    let master: UInt16?
    /// 整页的图形和整页的表格转成的段落，只能原位保留
    let fixed: [UUID: Paragraph]
    /// 刚打开时的全部段落和分节
    let paragraphs: [Paragraph]
    let sections: [String: PageSection]
    let edition: Edition
    /// 刚打开时的样式表
    public let styles: ParagraphStyleTable
    /// 打开时不能显示、但会保留的内容
    public let notes: [String]

    init(data: Data, map: WsdMap, bytes: [UInt8], file: WsdFile, result: WsdImport.Result, document: Document) {
        (self.data, self.map, self.bytes, self.file) = (data, map, bytes, file)
        canvasInsets = result.canvasInsets
        canvasFormulaInfos = result.canvasFormulaInfos
        (origins, objects, tables, figures, cells) = (result.origins, result.objects, result.tables, result.figures, result.cells)
        (page, master, notes, grids) = (result.page, result.master, result.notes, result.grids)
        edition = document.edition
        (cellPages, pageStarts) = (result.cellPages, result.pageStarts)
        (paragraphs, sections, fixed, styles) = (document.paragraphs, document.sections, result.fixed, document.styles)
    }

    public static func == (a: WsdSource, b: WsdSource) -> Bool { a === b }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    public var halvesPunctuation: Bool { file.styles.halvesPunctuation }
    /// 多级编号各级之间的字符，1.2 或 1-2
    public var numberSeparator: String { file.styles.numberSeparator }
    public var scriptScale: Double { file.styles.scriptScale }
    public var integralScale: Double { file.styles.integralScale }
    public var sumScale: Double { file.styles.sumScale }
    public var nestedIntegralScale: Double { file.styles.nestedIntegralScale }
    public var nestedSumScale: Double { file.styles.nestedSumScale }
    public var subScriptScale: Double { file.styles.subScriptScale }
    public var smallFractionScale: Double { file.styles.smallFractionScale }
    public var nestedSmallFractionScale: Double { file.styles.nestedSmallFractionScale }
    public var fontSheetFlags: UInt32 { file.styles.fontSheetFlags }
    /// 选项基准字体的字高（磅），选项的右边预留和列间最小空都按它算
    public var optionChoiceFontSize: Double {
        let hundredths = (file.styles.fonts[file.styles.choiceFont] ?? file.styles.fonts[0])?.size ?? 1050
        let heightUnits = Int(Double(hundredths) * 1.41111111)
        return Double(heightUnits) / WsdStyles.unitsPerPoint
    }
    /// 选项行右边预留的宽度（磅）：基准字高 × optionReserve ÷ 10，按 EE 的整数单位取整
    public var optionReserve: Double {
        let hundredths = (file.styles.fonts[file.styles.choiceFont] ?? file.styles.fonts[0])?.size ?? 1050
        let heightUnits = Int(Double(hundredths) * 1.41111111)
        return Double(Int(file.styles.optionReserve) * heightUnits / 10) / WsdStyles.unitsPerPoint
    }
    /// 正文上下两格之间的空，磅
    var cellGap: Double { cellPadding.top + cellPadding.bottom }
    /// 正文每一格的上下内边距，磅
    public var cellPadding: (top: Double, bottom: Double) {
        // 整页的表自己带内边距
        let padding = file.pages.compactMap(\.body).first { $0.padding.count == 4 && $0.columns <= 1 }?.padding ?? [0, 0, 0, 0]
        return (Double(padding[1]) / WsdStyles.unitsPerPoint, Double(padding[3]) / WsdStyles.unitsPerPoint)
    }
    /// 段落里的公式对象在原文件里还记着、模型里没有的两项：对象自己的字体（算行高时也算上），多行括号各行之间的空（磅）。
    /// 按出现的先后对应；段落里增减过对象、对不上时不给
    /// 2.0 以前写的简单上下标占宽不同，另外标出来。
    /// 方框另给它自己的字号和基线以下占几个字高：只有一行字时，框的高低按这个算，不看里面的字
    /// 浮动图也给出字体：一行里只有浮动图时，行高按它的字体算
    public func formulas(in p: Paragraph) -> [(offset: Int, font: String, rowGap: Double?, isFigure: Bool, isSimpleScript: Bool, box: (size: Double, descent: Double)?)] {
        guard let line = origins[p.id]?.line else { return [] }
        let objects = line.atoms.compactMap { if case .object(let o) = $0 { o } else { nil } }
        var offset = 0, found: [(Int, Inline)] = []
        for inline in p.content {
            switch inline {
            case .text, .styled, .tab, .softBreak, .slot: break
            default: found.append((offset, inline))
            }
            offset += inline.length
        }
        guard found.count == objects.count else { return [] }
        return zip(found, objects).compactMap { item, o in
            switch item.1 {
            case .table, .foreign, .option, .blank, .fill: return nil
            default: break
            }
            guard let font = file.styles.fonts[o.font] else { return nil }
            let unit: Double? = o.kind == WsdKind.brace || o.kind == WsdKind.box ? 200 : o.kind == WsdKind.classBox ? 400 : nil, tail = o.boxes.first?.tail ?? []
            let gap = unit.flatMap { tail.count == 4 ? Double(Int(tail[2]) | Int(tail[3]) << 8) / $0 * 72 / 25.4 : nil }
            return (item.0, map.latin(file.styles.names(font, map: map).latin), gap, { if case .figure = item.1 { true } else { false } }(), o.kind == WsdKind.smallScript,
                    o.kind == WsdKind.box ? (Double(font.size) / 100, file.styles.fontName(font.family) == map.mathSymbolFont ? 0.28 : 0.22) : nil)
        }
    }
    /// 用符号字体写、但没有“公式”标志的符号在段落里的位置。EE 把它们当普通字符，两边不留间距
    public func plainSymbols(in p: Paragraph) -> Set<Int> {
        guard let line = origins[p.id]?.line else { return [] }
        var offset = 0, out: Set<Int> = []
        let units: [(at: Int, char: Character?)] = p.content.flatMap { inline -> [(Int, Character?)] in
            defer { offset += inline.length }
            guard let run = inline.run else { return [(offset, nil)] }
            return run.text.enumerated().map { (offset + $0.offset, $0.element) }
        }
        guard units.count == line.atoms.count else { return [] }
        for (unit, atom) in zip(units, line.atoms) {
            guard let c = unit.char, !c.isLetter && !c.isNumber && !c.isWhitespace || c == "∅", case .char(_, let id) = atom, let font = file.styles.fonts[id],
                  font.effects & 0x40000 == 0, map.mathFonts.contains(file.styles.fontName(font.family)) else { continue }
            out.insert(unit.at)
        }
        return out
    }
    /// 文件里记的栏宽，毫米。常和按版心平分的差 0.1 毫米，EE 按记的排
    public func columnWidth(columns: Int, gap: Double) -> Double? {
        file.pages.lazy.compactMap(\.body).flatMap(\.cells)
            .first { $0.columns == columns && $0.columnWidths.count == 1 && $0.gaps.first.map { Double($0) / 10 } == gap }
            .map { Double($0.columnWidths[0]) / 10 }
    }

    public var optionMargin: Double { Double(file.styles.optionMargin) / 10 * 72 / 25.4 }

    /// 样式表的改动能不能写进段落模板；更早的特征码没有弄清
    public var keepsStyles: Bool { file.version >= 0x2000432 && file.styles.slots["段落模板"] != nil }

    /// 比这更早的格式或 2.0 文件尾校验异常/含未识别额外数据时只能看，不能写回（避免静默截断）
    public var canWrite: Bool { file.version >= WsdWriter.oldestVersion && file.ending == .lengthMarker }

    var writeRejection: WsdWriteError {
        if file.version < WsdWriter.oldestVersion { return .tooOld }
        return .unwritable(["文件末尾校验异常或含未识别数据（剩余 \(file.leftover) 字节），为避免截断已设为只读"])
    }
}

extension Document {
    /// 打开 .wsd 或 .tpl。
    public static func wsd(_ data: Data, name: String, map: WsdMap) throws -> Document {
        try WsdImport.document(data, name: name, map: map)
    }
    public static func isWsd(_ data: Data) -> Bool { WsdFile.matches(data) }
}
