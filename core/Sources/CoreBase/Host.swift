// 核心要向外面要的东西：量字、图片、旧编码。由界面那一层实现，Mac 上比对用的一份在 HostMac

/// 一种字体。粗、斜是选到的字体本身就有的；没有粗体时描粗 thickness，没有斜体时推斜 slant
public struct TextFont: Hashable, Sendable {
    public var name: String, size: CGFloat, bold = false, italic = false
    /// 选到的字体属于哪一族，例如 Songti SC
    public var family = ""
    /// 往右推斜多少
    public var slant: CGFloat = 0
    /// 横向压到原来的几成
    public var squeeze: CGFloat = 1
    /// 笔画描粗多少，字号的几分之几
    public var thickness: CGFloat = 0
    public init(name: String, size: CGFloat, bold: Bool = false, italic: Bool = false) { (self.name, self.size, self.bold, self.italic) = (name, size, bold, italic) }
}

/// 一段同样字体的文字
public struct TextLine: Hashable, Sendable {
    public var text: String, font: TextFont
    /// 每个 UTF-16 字符从哪里画起，原点是这段文字的起点，y 向下。nil 为按字体自己的字宽
    public var positions: [CGPoint]?
    public init(_ text: String, _ font: TextFont, positions: [CGPoint]? = nil) { (self.text, self.font, self.positions) = (text, font, positions) }
}

public struct FontFace: Sendable {
    public var family: String, isBold: Bool, isItalic: Bool
    /// 要的就是这种字体，不是找不到时换来的
    public var isExact: Bool
    public init(family: String, isBold: Bool, isItalic: Bool, isExact: Bool) { (self.family, self.isBold, self.isItalic, self.isExact) = (family, isBold, isItalic, isExact) }
}

public struct FontMetrics: Sendable {
    /// 下划线的位置向上为正
    public var ascent: CGFloat, descent: CGFloat, underlinePosition: CGFloat, underlineThickness: CGFloat
    public init(ascent: CGFloat, descent: CGFloat, underlinePosition: CGFloat, underlineThickness: CGFloat) {
        (self.ascent, self.descent, self.underlinePosition, self.underlineThickness) = (ascent, descent, underlinePosition, underlineThickness)
    }
}

public protocol HostServices: AnyObject {
    func face(_ name: String, bold: Bool, italic: Bool) -> FontFace
    func metrics(_ font: TextFont) -> FontMetrics
    func width(_ line: TextLine) -> CGFloat
    /// 笔画实际占的范围，原点在基线左端，y 向下
    func ink(_ line: TextLine) -> CGRect
    /// 第几个 UTF-16 字符前面的位置
    func caret(_ line: TextLine, at index: Int) -> CGFloat
    /// 字的轮廓，原点在基线左端，y 向下
    func outline(_ line: TextLine) -> DrawPath
    /// 经当前字体和系统后备链后仍找不到字形的字符，按出现次序返回
    func missing(_ line: TextLine) -> String

    /// 图片的像素大小。读不出时返回 nil
    func pixels(of image: Data) -> (width: Int, height: Int)?
    /// 图片换成 PNG；crop 是只留下的一块，单位为像素，左上角是原点
    func png(_ image: Data, crop: CGRect?) -> Data?
    /// 把绘图指令画成 PNG，1 个单位是 1 个像素
    func png(_ commands: [DrawCommand], width: Int, height: Int) -> Data?
    /// 按 Windows 代码页解码
    func decode(_ bytes: Data, codepage: Int) -> String?

    /// 两块图形相交，或者从第一块里去掉第二块
    func combine(_ a: DrawPath, _ b: DrawPath, subtracts: Bool) -> DrawPath
}

public enum Host {
    /// 程序启动时设好，之后不再换
    nonisolated(unsafe) public static var services: HostServices = NoHost()
}

/// 还没接上界面时用：每个汉字占一个字高，其余占半个
final class NoHost: HostServices {
    func face(_ name: String, bold: Bool, italic: Bool) -> FontFace { FontFace(family: name, isBold: bold, isItalic: italic, isExact: true) }
    func metrics(_ font: TextFont) -> FontMetrics { FontMetrics(ascent: font.size * 0.85, descent: font.size * 0.15, underlinePosition: -font.size * 0.1, underlineThickness: font.size * 0.05) }
    func width(_ line: TextLine) -> CGFloat { line.text.unicodeScalars.reduce(CGFloat(0)) { $0 + ($1.value < 0x2000 ? 0.5 : 1) } * line.font.size * line.font.squeeze }
    func ink(_ line: TextLine) -> CGRect { CGRect(x: 0, y: -line.font.size * 0.7, width: width(line), height: line.font.size * 0.7) }
    func caret(_ line: TextLine, at index: Int) -> CGFloat { width(TextLine(String(decoding: Array(line.text.utf16.prefix(index)), as: UTF16.self), line.font)) }
    func outline(_ line: TextLine) -> DrawPath { DrawPath() }
    func missing(_ line: TextLine) -> String { "" }
    func pixels(of image: Data) -> (width: Int, height: Int)? { nil }
    func png(_ image: Data, crop: CGRect?) -> Data? { nil }
    func png(_ commands: [DrawCommand], width: Int, height: Int) -> Data? { nil }
    func decode(_ bytes: Data, codepage: Int) -> String? { nil }
    func combine(_ a: DrawPath, _ b: DrawPath, subtracts: Bool) -> DrawPath { a }
}
