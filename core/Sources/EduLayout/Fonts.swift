import CoreBase
import EduCore

/// 数学字体。换字体只改这里的默认值，或在外部赋值。
public struct MathFonts: Hashable, Sendable {
    public var variable = "STIXTwoText-Italic"
    public var upright = "STIXTwoText"
    public var symbol = "STIXTwoMath-Regular"
    /// 斜体字母右上角伸出字格多少，千分之一字号。占宽要加上它，下标往回收同样多
    public var corrections: [Character: CGFloat] = [:]
    /// 逗号、分号紧跟前面，只在后面留空，LaTeX 是这样；EE 的字体两边各空一半
    public var hugsComma = false
    public init() {}
}

/// 量字。字体文件由界面那一层读，这里只管按 EE 的规则选字体、定宽度和高低
final class FontCache {
    static let shared = FontCache()
    private struct Key: Hashable { var name: String; var size: CGFloat; var bold: Bool; var italic: Bool }
    private var fonts: [Key: TextFont] = [:], widths: [TextLine: CGFloat] = [:]
    private let lock = Lock()
    /// 没有粗体的字体（仿宋等）加粗时，照 EE 的样子把笔画描粗。值是描多粗，字号的几分之几（按 EE 里笔画多出的面积量得）
    private static let boldening: CGFloat = 0.018

    func font(_ name: String, _ size: CGFloat, bold: Bool = false, italic: Bool = false) -> TextFont {
        lock.lock(); defer { lock.unlock() }
        let key = Key(name: name, size: size, bold: bold, italic: italic)
        if let font = fonts[key] { return font }
        let face = Host.services.face(name, bold: bold, italic: italic)
        var font = TextFont(name: name, size: size, bold: face.isBold, italic: face.isItalic)
        font.family = face.family
        if bold, !face.isBold { font.thickness = Self.boldening }
        // 中文字体没有斜体，把字形推斜
        if italic, !face.isItalic { font.slant = 0.2 }
        fonts[key] = font
        return font
    }

    func line(_ text: String, _ font: TextFont) -> TextLine { TextLine(text, font) }

    func width(_ line: TextLine) -> CGFloat {
        lock.lock(); defer { lock.unlock() }
        if let known = widths[line] { return known }
        let width = Host.services.width(line)
        if widths.count > 20_000 { widths = [:] }
        widths[line] = width
        return width
    }

    /// 对应 Windows 的宋体、黑体、楷体、仿宋：基线位置相同，里面的字母和数字每个都占半格，不分胖瘦
    private static let standardFamilies: Set = ["Songti SC", "STSong", "Heiti SC", "Kaiti SC", "STFangsong"]
    private func isStandard(_ font: TextFont) -> Bool { Self.standardFamilies.contains(font.family) }
    func rise(of font: TextFont) -> Rise {
        if isStandard(font) { return .standard }
        // 微软雅黑的字母、数字用 Helvetica Neue 代替
        let family = font.family
        return family.hasPrefix("STIX") || family == "PaperSmith Math" ? .math : family == "Times New Roman" ? .times : family == "PingFang SC" || family == Self.yahei ? .yahei : .latin
    }
    private static let yahei = "Helvetica Neue"
    /// 微软雅黑从空格到 ~ 的字宽，千分之一字高（6.30 版）
    private static let yaheiWidths: [CGFloat] = [
        296, 312, 436, 638, 586, 890, 870, 256, 334, 334, 455, 742, 241, 433, 241, 427, 586, 586, 586, 586, 586, 586, 586, 586, 586, 586, 241, 241, 742, 742, 742, 483,
        1031, 704, 627, 669, 762, 550, 531, 744, 773, 294, 396, 635, 513, 977, 813, 815, 612, 815, 653, 577, 573, 747, 676, 1018, 645, 604, 620, 334, 416, 334, 742, 448,
        295, 553, 639, 501, 640, 567, 347, 640, 616, 266, 267, 544, 266, 937, 616, 636, 639, 640, 382, 463, 373, 616, 525, 790, 507, 529, 492, 334, 269, 334, 742,
    ]
    /// 每个字符固定占多宽：宋体、黑体等的字母数字占半格，微软雅黑查表。其他字体和汉字按字体自己的，返回 nil
    func cells(_ text: String, _ font: TextFont) -> [CGFloat]? {
        guard text.utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
        let size = font.size
        if isStandard(font) { return text.map { _ in size / 2 } }
        guard font.family == Self.yahei, text.utf8.allSatisfy({ 0x20..<0x7f ~= $0 }) else { return nil }
        return text.utf8.map { Self.yaheiWidths[Int($0) - 0x20] * size / 1000 }
    }

    func box(_ text: String, _ font: TextFont, _ ink: Ink) -> Box {
        if let cells = cells(text, font) { return fixedBox(text, cells, font, ink) }
        let line = line(text, font)
        let width = width(line)
        // 各字体自报的行高差异很大，统一按字号取，行距才稳定
        let size = font.size, rise = rise(of: font)
        return Box(width: width, ascent: size * rise.ascent, descent: size * rise.descent, ops: [.glyphs(line, .zero, ink)], rise: rise)
    }

    /// 每个字符在自己的格子里居中；比格子宽的压窄
    private func fixedBox(_ text: String, _ cells: [CGFloat], _ font: TextFont, _ ink: Ink) -> Box {
        let size = font.size, rise = rise(of: font)
        var out = Box(ascent: size * rise.ascent, descent: size * rise.descent, rise: rise)
        for (c, cell) in zip(text, cells) {
            var line = line(String(c), font), width = width(line)
            if width > cell {
                line.font.squeeze = cell / width
                width = cell
            }
            out.ops.append(.glyphs(line, CGPoint(x: out.width + (cell - width) / 2, y: 0), ink))
            out.width += cell
        }
        return out
    }

    /// 字形的真实墨迹高度，用于上标、括号的定位。
    func inkBox(_ text: String, _ font: TextFont, _ color: Ink) -> Box {
        var box = box(text, font, color)
        let ink = Host.services.ink(line(text, font))
        box.ascent = max(0, -ink.minY)
        box.descent = max(0, ink.maxY)
        return box
    }
}
