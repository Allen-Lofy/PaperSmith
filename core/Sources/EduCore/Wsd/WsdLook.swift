import CoreBase
/// 一个字实际的样子：段落样式加上局部格式。只记对这个字起作用的那部分，两处来源不同也能直接比较。
struct WsdLook: Hashable {
    var mode: TextMode
    /// 数学里一般由数学排版决定，为空；另外指定了西文字体的才记
    var family: String
    var size: Double
    var color: String
    var underlineStyle: UInt8
    var bold: Bool, underline: Bool, underlineColor: String?
    /// 数学里只有字母分正斜
    var italic: Bool?
    var raise: Double

    init(_ c: UInt16, _ mode: TextMode, _ style: ParagraphStyle, _ format: TextFormat) {
        self.mode = mode
        size = format.size ?? style.size
        color = format.color ?? style.color
        bold = format.bold ?? style.bold
        underline = format.underline ?? false
        underlineStyle = underline ? (format.underlineStyle ?? 0) & 15 : 0
        underlineColor = underline ? format.underlineColor : nil
        raise = ((format.raise ?? 0) * 10).rounded() / 10
        if mode == .math {
            family = Self.isCJK(c) ? "" : format.latinFont ?? ""
            italic = WsdImport.isItalicByDefault(c).map { format.italic ?? $0 }
        } else {
            family = Self.isCJK(c) ? format.cjkFont ?? style.cjkFont : format.latinFont ?? style.latinFont
            italic = format.italic ?? style.italic
        }
    }

    /// 用中文字体的字符，其余用西文字体
    static func isCJK(_ c: UInt16) -> Bool { (0x2010...0xffef).contains(c) }

    /// EE 的公式字体里没有的字：汉字、中文标点、带圈数字。写进公式时要用中文字体，否则 EE 画成小圆圈
    static func isMissingInMath(_ c: UInt16) -> Bool {
        (0x2012...0x201f).contains(c) && c != 0x2016 || (0x2460...0x24b5).contains(c) || (0x2e80...0xdfff).contains(c) || (0xf900...0xffef).contains(c)
    }
}

/// 行内内容拆成一个个单位，和 .wsd 里的字符、对象一一对应。
indirect enum WsdToken: Hashable {
    case unit(UInt16, WsdLook)
    /// 制表符和软换行
    case mark(UInt16)
    /// 去掉了内容的外壳，和各个槽里的内容
    case object(Inline, [[WsdToken]])

    static func list(_ content: [Inline], _ style: ParagraphStyle) -> [WsdToken] {
        content.flatMap { inline -> [WsdToken] in
            if let (text, mode, format) = inline.run { 
                // EE 的公式字体里没有宽窄不同的空格，会画成小圈，都写成普通空格
                return text.utf16.map { unit in
                    let c = mode == .math && (unit == 0xa0 || (0x2000...0x200a).contains(unit)) ? 0x20 : unit
                    return .unit(c, WsdLook(c, mode, style, format))
                }
            }
            switch inline {
            case .slot: return []
            case .tab: return [.mark(9)]
            case .softBreak: return [.mark(10)]
            case .table: return [.object(inline, [])]
            case .blank(let width): return [.object(.fill(width, []), [[]])]
            default:
                let groups = inline.groups
                let shell = groups.indices.reduce(inline) { $0.replacingGroup($1, with: []) }
                return [.object(shell, groups.map { list($0, style) })]
            }
        }
    }

    func withFonts(_ change: (String) -> String) -> WsdToken {
        switch self {
        case .unit(let c, var look): look.family = change(look.family); return .unit(c, look)
        case .mark: return self
        case .object(let shell, let groups): return .object(shell, groups.map { $0.map { $0.withFonts(change) } })
        }
    }

    /// 不看外观时是不是同一项：同一个字，或同一种结构
    func resembles(_ other: WsdToken) -> Bool {
        switch (self, other) {
        case (.unit(let a, _), .unit(let b, _)), (.mark(let a), .mark(let b)): return a == b
        case (.object(let a, _), .object(let b, _)):
            if case .table(let x) = a, case .table(let y) = b { return x.origin == y.origin }
            return Self.name(a) == Self.name(b)
        default: return false
        }
    }
    private static func name(_ inline: Inline) -> String { String("\(inline)".prefix { $0 != "(" }) }
}

extension WsdStyles {
    static let unitsPerPoint = 400 * 25.4 / 72
    /// 段前、段后写成字高的百分之几时是多少磅：按 1/400 毫米的整数字高算，再舍去小数，和 EE 一致
    static func spacing(percent: Int, size: Double) -> Double {
        Double(Int(Double(percent) * Double(Int((size * 100).rounded() * 1.41111111)) / 100)) / unitsPerPoint
    }
    /// 线型编号对应的虚线，单位为线宽。1、3 对照 EE 画面量得，其余按 Office 同一顺序的线型推断
    static let dashes: [Int: [Double]] = [1: [1, 2], 2: [2, 2], 3: [4, 3], 4: [4, 3, 1, 3], 5: [8, 3], 6: [8, 3, 1, 3], 7: [8, 3, 1, 3, 1, 3]]

    /// 颜色换成 #RRGGBB；透明为 nil。
    func color(_ value: UInt32, scheme: [UInt32]) -> String? {
        if value >> 24 != 0 { return "#" + hexText(Int(value & 0xffffff), 6) }
        let index = Int(value & 0xf)
        guard (1...12).contains(index), value >> 8 & 0xff != 0 else { return nil }
        let base = index <= scheme.count ? scheme[index - 1] : 0
        let depth = value >> 16 & 0xff, part = min(Double(depth & 0x7f), 100) / 100
        let mixed = [16, 8, 0].map { shift -> UInt32 in
            let v = Double(base >> UInt32(shift) & 0xff)
            return UInt32((depth & 0x80 != 0 ? v * (1 - part) : v + (255 - v) * part).rounded())
        }
        return "#" + mixed.map { hexText(Int($0), 2) }.joined()
    }
    /// 带不透明度的颜色，完全不透明时和 color 一样
    func shadedColor(_ value: UInt32, scheme: [UInt32]) -> String? {
        let alpha = value >> 24 != 0 ? value >> 24 : value >> 8 & 0xff
        return color(value, scheme: scheme).map { alpha < 255 ? $0 + hexText(Int(alpha), 2) : $0 }
    }
    /// 带不透明度的写法 #RRGGBBAA 换成文件里的数
    static func shadedValue(_ color: String) -> UInt32 {
        guard color.count == 9, let v = UInt32(color.dropFirst(), radix: 16) else { return value(color) }
        return v >> 8 | max(v & 0xff, 1) << 24
    }
    static func value(_ color: String) -> UInt32 { 0xff00_0000 | (UInt32(color.drop { $0 == "#" }, radix: 16) ?? 0) }

    func fontName(_ id: UInt16) -> String { fontNames[id] ?? "" }
    /// EE 画每个字只看 family。另外两项是接着打另一种文字时换用的字体，只在 family 管不到时参考（14 种组合对照过画面）
    func names(_ font: Font, map: WsdMap) -> (cjk: String, latin: String) {
        let main = fontName(font.family)
        return (map.isLatinOnly(main) ? fontName(font.cjkFamily ?? font.family) : main, main)
    }
}
