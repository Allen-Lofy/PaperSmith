import CoreBase
import EduCore

/// 比例参数，单位为字号的倍数。对应原版“文字样式 → 大小”里的可调项。
public struct MathMetrics: Codable, Hashable {
    // 尺寸和间距与 EE 对齐，单位为字号
    /// 用户能改的那些：上下标和大符号的大小、矩阵间距、括号的对齐等，跟着文档
    public var look = MathLook()
    public var nestedFraction = 1.0
    public var axis = 0.29
    public var rule = 0.03
    public var fractionGap = 0.23
    /// 分数线比分子分母每边长出多少，以及最短的长度
    public var fractionSide = 0.25
    public var fractionWidth = 1.1
    /// 关系符、运算符、逗号和比号两边的空。分式、根号、括号里面减半
    public var relationGap = 0.18
    public var operatorGap = 0.18
    public var commaGap = 0.18
    /// 上下标（上下不叠在一起的）右边的空
    public var scriptGap = 0.15
    /// 函数名后面的空：斜体和正体小写字母交界处，0.18 的四分之一
    public var functionGap = 0.045
    /// 汉字和公式、字母、数字之间的空
    public var mixedGap = 0.18
    /// 汉字和普通西文之间的空
    public var wordGap = 0.18
    /// 多行公式行与行之间的空。花括号是固定的 1 毫米（单位磅），和字号无关；分类框、矩阵按字号
    public var rowGap = 72 / 25.4
    /// 方框里各行之间的空，2 毫米
    public var boxRowGap = 144 / 25.4
    public var classRowGap = 0.333
    /// 选项行右边预留的宽度、选项段上下的空，磅。打开 .wsd 时按文件里的设置
    public var optionReserve = 10.0
    public var optionMargin = 2.83
    /// 选项列间最小空的基准字高（磅）。打开 .wsd 时取选项基准字体；新建文档为 nil（跟随段字号）
    public var optionFontSize: Double? = nil
    /// 标点压缩：逗号、顿号、括号、引号等只占约半格。打开 .wsd 时按文件里的设置
    public var halfPunctuation = false
    public init() {}
}

struct MathTypesetter {
    var fonts = MathFonts()
    var metrics = MathMetrics()
    var style: ParagraphStyle
    var hex: String
    /// 数学字母是否斜体；nil 为按惯例
    var mathItalic: Bool?
    /// 公式里的字母、数字另外指定的西文字体
    private var mathFace: String?
    /// 正文一行里直接写的公式字，行高只看字体；分式、上下标里面按字形的高低
    private var sitsOnFont = true
    /// 最外层里当普通字符排的符号的位置，见 WsdSource.plainSymbols
    var plainSymbols: Set<Int> = []
    /// 字母上有符号时，伸出字格的笔画不另外留空
    private var isBare = false
    /// 正在排的方框自己的字号和基线以下占几个字高
    private var boxFont: (size: Double, descent: Double)?
    private var isTimes: Bool { mathFace == "Times New Roman" }
    var edition = Edition.all
    /// 设置里的数学字体，按名字找
    var families: [String: MathFonts] = [:]
    /// 配图和表格的盒子，由排版引擎提供
    var object: ((Inline) -> Box)?
    /// 符号两边的空乘多少：最外层为 1，结构里面减半，上下限不留
    private var spread: CGFloat = 1
    /// 正在分式、根号、填空里面，用来决定分数线间距和自动缩小
    private var inFraction = false
    private var inRoot = false
    private var inFill = false
    /// 正在方程组一类分行写的内容里，中间没有隔着分式、根号
    private var inLines = false
    /// 正在带箭头的字母里，用向量的字体
    private var isVector = false
    /// 最外层各个公式在原文件里另记的字体高低和行距，按位置查。只有打开的 .wsd 有
    var objects: [Int: (rise: Rise, rowGap: CGFloat?, isSimpleScript: Bool, box: (size: Double, descent: Double)?, font: String)] = [:]
    /// 花括号里分行写的内容：分式排得紧一点，占的高低不变
    private var inRows = false
    /// 分式、根号里的结构，占高比在外面少 0.05 个字
    private var isTight: Bool { inFraction || inRoot }

    init(fonts: MathFonts = MathFonts(), metrics: MathMetrics = MathMetrics(), style: ParagraphStyle, hex: String,
         mathItalic: Bool? = nil, edition: Edition = .all, object: ((Inline) -> Box)? = nil) {
        (self.fonts, self.metrics, self.style, self.hex) = (fonts, metrics, style, hex)
        (self.mathItalic, self.edition, self.object) = (mathItalic, edition, object)
    }

    private func spread(_ value: CGFloat) -> MathTypesetter {
        var copy = self
        copy.spread = value
        return copy
    }

    /// 排上下标、上下限用的：不再算作在分式、根号里
    private func script(spread value: CGFloat) -> MathTypesetter {
        var copy = spread(value)
        (copy.inFraction, copy.inRoot, copy.inRows, copy.inLines) = (false, false, false, false)
        return copy
    }

    enum Class { case ordinary, binary, relation, open, close, punctuation, cjk, latin, space }
    /// 文字块的边上是汉字还是字母、数字，两者相邻时留一点空。stop 是句点、逗号一类，紧跟前面的字
    enum Edge { case ideograph, word, stop, opening, other }
    struct Atom {
        var box: Box; var kind: Class; var isMath: Bool; var lead: CGFloat = 0; var isScript = false
        var head = Edge.other, tail = Edge.other
        /// 在行首时左边补的空：压缩过的左括号在行首恢复成一整格
        var indent: CGFloat = 0
        /// 句末标点只有紧接右引号等闭合符号时才减半
        var halvesBeforePunctuation = false
        /// 压缩过的右引号或右括号紧接数学标点时，原有的字格要恢复。
        var closingSpare: CGFloat = 0
        /// 文字中间的配图
        var isFigure = false
        /// 和汉字挨着时，这一边不留空
        var hugsPrevious = false, hugsNext = false
        /// 字母左右伸出格子的部分，挨着括号和竖线时要补上
        var overhangs: (left: CGFloat, right: CGFloat) = (0, 0)
        var isDigit = false, isSlash = false, isBar = false
        /// 填空线
        var isBlank = false
        /// 句点，紧跟填空线
        var isPoint = false
        var isComma = false
        /// 后面接左括号时和右括号一样留空：′ 和 ∅
        var opensGap = false
        /// 默认公式字体的斜体字母，相连时有字距
        var letter: Character?
        var isOperator: Bool { kind == .relation || kind == .binary }
        /// 中点 U+00B7 两边不留空，区别于数学点乘号
        var isTight = false
        /// 运算符后面的正负号；根号
        var isSign = false, isRoot = false
        /// 写在公式里的中文标点，两边都留空；公式外面的标点紧贴它前面的公式
        var isInFormula = false
        /// 文字下划线元数据，由行级合段后统一绘制（和 EE 一致）
        var underline: Box.Underline? = nil
        /// 标点右边的空白可以伸到行外多少：在行尾最多半格
        func overhang(_ size: CGFloat) -> CGFloat {
            !isMath && (kind == .punctuation || kind == .close) ? max(0, box.width - size / 2) : 0
        }
    }

    /// 画的时候换一个字形：减号用真正的减号，大于等于、小于等于用斜线的，和 EE 一样
    static let drawn: [Character: Character] = ["-": "−", "≤": "⩽", "≥": "⩾"]
    static let relations = Inline.relations
    static let binaries = Set("*+−±∓×÷·∙⋅∪∩∧∨∘∖⊕⊗∗⋆")
    /// 间隔和关系符一样的其他符号
    static let relationLike = Set("∀∃∵∴⊙⋯↑↓⋮⋱⇌⇠⊿⌒≱≰")
    /// 像左括号那样紧贴后面汉字的符号，和像右括号那样紧贴前面汉字的符号（在 EE 里逐个量过，见 audit/ee-symbols）
    static let leading = Set("∝∞∅∁⫽∠△∂∇□∢∡√∟▱"), trailing = Set("°…′>•″‴⁗!%℃‰")
    static let openers = Set("([{（【《“‘")
    static let closers = Set(")]}）】》”’")
    static let stops = Set("，。．、；：？！,;.")

    /// 压缩后占几分之几格，EE 实测
    static let halfWidths: [Character: CGFloat] = {
        var out: [Character: CGFloat] = [:]
        for c in "，、；：（）〈〉「」『』〔〕‘’" { out[c] = 0.5 }
        for c in "《》【】" { out[c] = 0.53 }
        for c in "“”" { out[c] = 0.56 }
        return out
    }()

    /// EE 的双引号在不同字体里压缩宽度不同。比例取自 10 磅“甲引号乙”的前后字距。
    private func compressedWidth(_ c: Character) -> CGFloat? {
        if c == "“" || c == "”" {
            switch style.cjkFont {
            case "STFangsong", "Kaiti SC": return c == "“" ? 0.575 : 0.56
            case "Songti SC", "STSong": return c == "“" ? 0.56 : 0.548
            case "Heiti SC": return c == "“" ? 0.513 : 0.521
            default: break
            }
        }
        // 四种字体、10–16 磅书名号的两侧留白，按实际字距归一化。
        if c == "《" || c == "》" {
            switch style.cjkFont {
            case "STFangsong", "Songti SC", "STSong": return c == "《" ? 0.525 : 0.533
            case "Kaiti SC", "Heiti SC": return c == "《" ? 0.599 : 0.596
            default: break
            }
        }
        return Self.halfWidths[c]
    }

    private var mathInk: Ink { Ink(hex, isMath: true) }

    // MARK: 横向列表

    static func spot(_ offset: Int, x: CGFloat, size: CGFloat) -> Spot {
        Spot(offset: offset, x: x, top: -size * 0.86, bottom: size * 0.24)
    }

    /// base 是这段内容在所在列表里的起始位置，光标落点按它编号。
    func atoms(_ content: [Inline], size: CGFloat, depth: Int = 0, base: Int = 0) -> [Atom] {
        var out: [Atom] = []
        var offset = base, before: Inline?
        // 位置是按最外层数的，里面不能再查
        var outer = self
        outer.objects = [:]
        outer.plainSymbols = []
        outer.sitsOnFont = false
        for inline in content {
            defer { offset += inline.length; before = inline }
            switch inline {
            case .text(let s, .math): out += mathAtoms(s, size, offset)
            case .text(let s, _): out += textAtoms(s, size, offset)
            case .styled(let s, let mode, let format): out += styledAtoms(s, mode, format, size, offset)
            case .script(let sup, let sub):
                // 上下标紧贴前一个字符，类别也跟随它，log₂8、sin²α 的后续间距才对
                let base = out.last
                out.append(Atom(box: marked(outer.script(spread: sub == nil ? 0.5 : 0).script(sup, sub, after: before, base?.box.grip, isTight, size, depth, offset), offset, size),
                                kind: base?.isMath == true ? base!.kind : .ordinary, isMath: true, isScript: true))
                // 老式的简单上下标（0x21）：上标窄 0.15 个字，下标宽 0.17 个字（真实文档里二十多处量得）
                if objects[offset]?.isSimpleScript == true { out[out.count - 1].box.width += size * (sub == nil ? -0.15 : 0.168) }
            default:
                let isText = switch inline { case .fill, .blank, .choice, .boxed, .figure, .table, .foreign, .note, .bookmark: true; default: false }
                var own = outer
                own.boxFont = objects[offset]?.box
                // 答案括号有自己的字体，和段落的不一定相同
                if case .choice = inline, let font = objects[offset]?.font { own.style.latinFont = font }
                if let gap = objects[offset]?.rowGap { (own.metrics.rowGap, own.metrics.classRowGap, own.metrics.boxRowGap) = (gap, gap / size, gap) }
                out.append(Atom(box: marked(own.structure(inline, size, depth, offset), offset, size), kind: isFunction(inline) ? .latin : isText ? .cjk : .ordinary, isMath: !isText))
                if case .root = inline { out[out.count - 1].isRoot = true }
                switch inline { case .blank, .fill: out[out.count - 1].isBlank = true; default: break }
                // 汉字上加符号还当汉字排，两边不留空
                if case .accent(let kind, let body) = inline, LetterMark(kind) != nil, let c = body.singleLetter, c.unicodeScalars.first!.isCJK {
                    (out[out.count - 1].kind, out[out.count - 1].head, out[out.count - 1].tail) = (.cjk, .ideograph, .ideograph)
                    out[out.count - 1].isMath = false
                }
            }
            if inline.run == nil, out.last?.isScript == false, !inline.isLineOverLetters, let own = objects[offset] { out[out.count - 1].box.rise = Rise.union(out[out.count - 1].box.rise, own.rise) }
        }
        applySpacing(&out, size)
        if !isBare { padOverhangs(&out) }
        return out
    }

    private func marked(_ box: Box, _ offset: Int, _ size: CGFloat) -> Box {
        var box = box
        box.spots.insert(Self.spot(offset, x: 0, size: size), at: 0)
        return box
    }

    func box(_ content: [Inline], size: CGFloat, depth: Int = 0, base: Int = 0) -> Box {
        var result = Box(), x: CGFloat = 0
        let atoms = atoms(content, size: size, depth: depth, base: base)
        var placed: [(Atom, CGFloat)] = []
        for atom in atoms {
            x += atom.lead
            result.add(atom.box, x: x)
            placed.append((atom, x))
            x += atom.box.width
        }
        result.appendUnderlines(placed)
        result.width = x
        if content.isPlaceholder, base == 0 {
            // 空槽只有一个位置，光标放在方框中间
            result.spots = [Self.spot(0, x: x / 2, size: size)]
        } else {
            result.spots.append(Self.spot(base + content.length, x: x, size: size))
        }
        return result
    }

    /// 带局部格式的文字：换一套样式排，再加下划线和升降。
    private func styledAtoms(_ s: String, _ mode: TextMode, _ format: TextFormat, _ size: CGFloat, _ base: Int) -> [Atom] {
        var inner = self
        if let v = format.color { inner.hex = v }
        if let v = format.bold { inner.style.bold = v }
        if let v = format.cjkFont { inner.style.cjkFont = v }
        if let v = format.latinFont { inner.style.latinFont = v }
        if mode == .math { inner.mathFace = format.latinFont }
        if let v = format.italic { if mode == .math { inner.mathItalic = v } else { inner.style.italic = v } }
        let own = format.size.map { size * $0 / max(style.size, 1) } ?? size
        var out = mode == .math ? inner.mathAtoms(s, own, base) : inner.textAtoms(s, own, base)
        for i in out.indices {
            if format.underline == true {
                out[i].underline = Box.Underline(style: format.underlineStyle ?? 0, size: own, ink: Ink(format.underlineColor ?? inner.hex), raise: format.raise ?? 0)
            }
            if let raise = format.raise, raise != 0 {
                var moved = Box()
                moved.add(out[i].box, x: 0, y: -raise)
                moved.width = out[i].box.width
                out[i].box = moved
            }
        }
        return out
    }

    private func isFunction(_ inline: Inline) -> Bool { if case .function = inline { true } else { false } }

    /// 这一类字符另外指定了字体时，换上它的一套。文字自己指定过字体的以自己的为准
    private func faced(_ letters: MathLook.Letters) -> MathTypesetter {
        guard mathFace == nil, mathItalic == nil, let face = metrics.look.faces[letters] else { return self }
        var out = self
        out.metrics.look.faces = [:]
        if let family = face.font.flatMap({ families[$0] }) { out.fonts = family } else { out.mathFace = face.font }
        out.mathItalic = face.italic
        if let bold = face.bold { out.style.bold = bold }
        return out
    }
    private func letters(of c: Character) -> MathLook.Letters? {
        guard let v = c.unicodeScalars.first?.value else { return nil }
        if c.isASCII, c.isNumber || c == "." { return .number }
        let isGreek = (0x370...0x3FF).contains(v), isLetter = c.isLetter && !(0x2E80...).contains(v)
        guard isLetter else { return nil }
        return isVector ? .vector : isGreek ? (c.isUppercase ? .capitalGreek : .smallGreek) : .variable
    }

    private func mathAtoms(_ s: String, _ size: CGFloat, _ base: Int) -> [Atom] {
        guard !metrics.look.faces.isEmpty, mathFace == nil, mathItalic == nil else { return plainAtoms(s, size, base) }
        var out: [Atom] = [], part = "", kind: MathLook.Letters?, from = 0
        func flush() { if !part.isEmpty { out += (kind.map(faced) ?? self).plainAtoms(part, size, base + from) } }
        for (n, c) in s.enumerated() {
            let new = letters(of: c)
            if new != kind || part.isEmpty { flush(); (part, kind, from) = ("", new, n) }
            part.append(c)
        }
        flush()
        return out
    }

    private func plainAtoms(_ s: String, _ size: CGFloat, _ base: Int) -> [Atom] {
        var out: [Atom] = [], digits = "", offset = base
        func flush() {
            guard !digits.isEmpty else { return }
            var atom = Atom(box: word(digits, fonts.upright, size, spotsFrom: offset - digits.count), kind: .ordinary, isMath: true)
            atom.isDigit = true
            out.append(atom)
            digits = ""
        }
        for raw in s {
            if raw.isASCII, raw.isNumber || (raw == "." && s != ".") { digits.append(raw); offset += 1; continue }
            flush()
            defer { offset += 1 }
            if raw == " " { out.append(Atom(box: marked(Box(width: size * MathWidths.space), offset, size), kind: .space, isMath: true)); continue }
            let c: Character = raw == "-" ? "−" : raw
            if c.unicodeScalars.first!.isCJK, c != "…" {
                out += textAtoms(String(c), size, offset).map { var atom = $0; atom.isInFormula = true; return atom }
                continue
            }
            let isLetter = c.isLetter && c != "∅"
            let upright = c.unicodeScalars.first!.value >= 0x391 && c.unicodeScalars.first!.value <= 0x3A9
            let name = isLetter ? ((mathItalic.map { !$0 } ?? upright) ? fonts.upright : fonts.variable) : (c.isASCII ? fonts.upright : fonts.symbol)
            let kind: Class = c != "∝" && Self.relations.contains(c) || Self.relationLike.contains(c) ? .relation : Self.binaries.contains(c) ? .binary
                : Self.openers.contains(c) ? .open : Self.closers.contains(c) ? .close
                : Self.stops.contains(c) || c == ":" ? .punctuation : .ordinary
            var atom = Atom(box: marked(glyph(raw, name, size), offset, size), kind: kind, isMath: true)
            atom.isTight = c == "·"
            atom.isPoint = c == "."
            atom.isComma = c == "," || c == ";"
            atom.opensGap = (c == "′" || c == "∅") && fonts.corrections.isEmpty
            (atom.hugsPrevious, atom.hugsNext, atom.isSlash, atom.isBar) = (Self.trailing.contains(c), Self.leading.contains(c), c == "/", c == "|")
            if name == fonts.variable, fonts == MathFonts(), mathFace == nil, c.isASCII { atom.letter = c }
            if plainSymbols.contains(offset) { atom = Atom(box: atom.box, kind: .ordinary, isMath: false) }
            if isTimes, name == fonts.variable { atom.overhangs = (size * (MathWidths.timesLeft[c] ?? 0), size * (MathWidths.timesRight[c] ?? 0)) }
            out.append(atom)
        }
        flush()
        return out
    }

    /// 一个公式字符。默认的数学字体按 EE 的字宽占位，字形居中。
    private func glyph(_ c: Character, _ font: String, _ size: CGFloat) -> Box {
        let cache = FontCache.shared
        if let mathFace, c.isASCII || c.isLetter {
            var box = cache.inkBox(String(Self.drawn[c] ?? c), cache.font(mathFace, size, bold: style.bold, italic: font == fonts.variable), mathInk)
            if isTimes, font == fonts.variable, let left = MathWidths.timesLeft[c] {
                box.ops = box.ops.map { $0.moved(size * left, 0) }
                box.width += size * left
            }
            return onRise(box, size)
        }
        // 数学中的连字符仍画成减号，但 EE 对 U+002D 和 U+2212 分别量宽。
        var box = cache.inkBox(String(Self.drawn[c] ?? c), cache.font(font, size, bold: style.bold), mathInk)
        if font == fonts.variable, let more = fonts.corrections[c] { box.width += size * more }
        guard fonts == MathFonts(), let width = MathWidths.width(c, italic: font == fonts.variable) else { return box }
        let shift = (size * width - box.width) / 2
        box.ops = box.ops.map { $0.moved(shift, 0) }
        box.width = size * width
        if !sitsOnFont, c.isLetter {
            // 结构里的字母不管后面有没有上下标，伸出多少都按 EE 量得的表，不按本机字体的笔画（22 个字母逐个量过）
            let high = extent(c)
            (box.ascent, box.descent) = (min(box.ascent, size * high.ascent), min(box.descent, size * (high.descent + 0.05)))
        }
        return onRise(box, size)
    }

    /// EE 算行高只看字体，不看 y、p 这些字母实际伸出多少
    private func onRise(_ box: Box, _ size: CGFloat) -> Box {
        var box = box
        if sitsOnFont, let rise = box.rise { (box.ascent, box.descent) = (size * rise.ascent, size * rise.descent) }
        return box
    }

    /// 连在一起的数字或函数名。给了起始位置时，每个字符前都能停光标。
    private func functionName(_ name: String, _ size: CGFloat) -> Box {
        let me = faced(.function)
        return me.word(name, me.mathItalic == true ? me.fonts.variable : me.fonts.upright, size)
    }

    private func word(_ text: String, _ font: String, _ size: CGFloat, spotsFrom base: Int? = nil) -> Box {
        var out = Box()
        for (n, c) in text.enumerated() {
            if let base { out.spots.append(Self.spot(base + n, x: out.width, size: size)) }
            out.add(glyph(c, font, size), x: out.width)
        }
        return out
    }

    /// 普通文字：汉字逐字成块，西文按单词成块。
    private func textAtoms(_ s: String, _ size: CGFloat, _ base: Int) -> [Atom] {
        var out: [Atom] = [], word = "", offset = base
        let cache = FontCache.shared, ink = Ink(hex)
        func flush() {
            guard !word.isEmpty else { return }
            let font = cache.font(style.latinFont, size, bold: style.bold, italic: style.italic)
            func edge(_ c: Character) -> Edge { c.isLetter || c.isNumber ? .word : ".,;:!?)]}%".contains(c) ? .stop : "([{".contains(c) ? .opening : .other }
            out.append(Atom(box: spotted(cache.box(word, font, ink), word, font, offset - word.count, size), kind: .latin, isMath: false, head: edge(word.first!), tail: edge(word.last!)))
            word = ""
        }
        let text = Array(s)
        for (n, c) in text.enumerated() {
            defer { offset += 1 }
            if c == " " {
                flush()
                // 连着两个以上的空格每个占半格，单个的按字体（在 EE 里量过）
                let isRun = n > 0 && text[n - 1] == " " || n + 1 < text.count && text[n + 1] == " "
                let font = cache.font(style.latinFont, size, bold: style.bold, italic: style.italic)
                let width = isRun ? size / 2 : cache.rise(of: font) == .math ? size * MathWidths.letterSpace : cache.box(" ", font, ink).width
                out.append(Atom(box: marked(Box(width: width), offset, size), kind: .space, isMath: false))
            } else if c.unicodeScalars.first!.isCJK {
                flush()
                let kind: Class = Self.openers.contains(c) ? .open : Self.closers.contains(c) ? .close
                    : Self.stops.contains(c) ? .punctuation : .cjk
                var atom = Atom(box: cache.box(String(c), cache.font(style.cjkFont, size, bold: style.bold, italic: style.italic), ink), kind: kind, isMath: false)
                if kind == .cjk { (atom.head, atom.tail) = (.ideograph, .ideograph) }
                if "“”‘’".contains(c), atom.box.width < size {
                    // 中文引号占一格，前引号靠右
                    if kind == .open { let spare = size - atom.box.width; atom.box.ops = atom.box.ops.map { $0.moved(spare, 0) } }
                    atom.box.width = size
                }
                if metrics.halfPunctuation {
                    atom.halvesBeforePunctuation = "。？！".contains(c)
                    if let part = compressedWidth(c), atom.box.width > size * part {
                        let spare = atom.box.width - size * part
                        // 左括号的空白在左边
                        if kind == .open { atom.box.ops = atom.box.ops.map { $0.moved(-spare, 0) }; atom.indent = spare }
                        if kind == .close { atom.closingSpare = spare }
                        atom.box.width = size * part
                    }
                }
                atom.box = marked(atom.box, offset, size)
                out.append(atom)
            } else {
                word.append(c)
            }
        }
        flush()
        return out
    }

    /// 连成一块的单词和数字，块内每个字符前都能停光标。
    private func spotted(_ box: Box, _ text: String, _ font: TextFont, _ base: Int, _ size: CGFloat) -> Box {
        var box = box, index = 0
        let line = FontCache.shared.line(text, font), cells = FontCache.shared.cells(text, font)
        for (n, c) in text.enumerated() {
            box.spots.append(Self.spot(base + n, x: cells.map { $0.prefix(n).reduce(0, +) } ?? Host.services.caret(line, at: index), size: size))
            index += c.utf16.count
        }
        return box
    }

    /// 相邻两块之间的空
    private func applySpacing(_ atoms: inout [Atom], _ size: CGFloat) {
        let mixed = size * metrics.mixedGap * spread, relation = size * metrics.relationGap * spread, operation = size * metrics.operatorGap * spread
        let scriptRight = size * metrics.scriptGap * spread
        for i in atoms.indices {
            let previous = i > 0 ? atoms[i - 1] : nil
            guard atoms[i].isMath || previous?.isMath == true else {
                guard let previous else { continue }
                if previous.halvesBeforePunctuation, atoms[i].kind == .close || atoms[i].halvesBeforePunctuation { atoms[i].lead = -size / 2 }
                if (previous.tail, atoms[i].head) == (.ideograph, .word) || (previous.tail, atoms[i].head) == (.word, .ideograph) { atoms[i].lead = size * metrics.wordGap }
                continue
            }
            if atoms[i].isMath, atoms[i].kind == .binary {
                // 开头或运算符后面的正负号不当作运算符
                let unary = previous.map { [.relation, .binary, .open, .punctuation, .cjk].contains($0.kind) || $0.tail == .opening } ?? true
                if unary { (atoms[i].kind, atoms[i].isSign) = (.ordinary, true) }
            }
            // 上下标紧跟公式里的字；跟在正文文字后面时照样留空，例如 cm²
            guard let previous, !atoms[i].isScript || !previous.isMath && previous.kind != .space else { continue }
            if atoms[i].isScript { atoms[i].lead = mixed; continue }
            if previous.isMath != atoms[i].isMath {
                // 公式紧贴它后面的逗号、括号内侧，其余地方留空
                let isTight = previous.isMath && previous.hugsNext || atoms[i].isMath && atoms[i].hugsPrevious || previous.kind == .open || previous.tail == .opening || atoms[i].kind == .close || (atoms[i].kind == .punctuation && !atoms[i].isInFormula) || (previous.isMath && atoms[i].head == .stop)
                if atoms[i].isMath, atoms[i].kind == .punctuation, previous.closingSpare > 0 {
                    atoms[i - 1].box.width += previous.closingSpare
                } else if previous.kind != .space, atoms[i].kind != .space, !isTight, !previous.isTight, !atoms[i].isTight {
                    atoms[i].lead = previous.isScript ? scriptRight : mixed
                }
            } else if atoms[i].isSign || (previous.isOperator || previous.isSign && atoms[i].kind == .close ? atoms[i].isOperator || atoms[i].kind == .close || atoms[i].kind == .punctuation : atoms[i].isOperator && (previous.kind == .open || previous.kind == .punctuation)) {
                // 两个运算符之间、运算符和括号内侧或标点之间不留空
                continue
            } else if previous.kind == .relation || atoms[i].kind == .relation {
                atoms[i].lead = previous.isScript ? scriptRight : relation
            } else if previous.isTight || atoms[i].isTight {
                continue
            } else if previous.kind == .binary || atoms[i].kind == .binary {
                atoms[i].lead = previous.isScript ? scriptRight : operation
            } else if fonts.hugsComma, atoms[i].isComma, !previous.isScript {
                atoms[i].lead = 0
            } else if previous.kind == .punctuation || atoms[i].kind == .punctuation {
                atoms[i].lead = previous.isScript ? scriptRight : size * metrics.commaGap * spread
            } else if previous.kind == .latin {
                atoms[i].lead = size * metrics.functionGap
            } else if previous.isSlash, atoms[i].isDigit {
                atoms[i].lead = size * 0.065
            } else if atoms[i].kind == .open, !previous.isScript, previous.kind == .close || previous.opensGap {
                // 右括号后面再开括号，例如 (a+b)(c+d)
                atoms[i].lead = operation
            } else if previous.isRoot, atoms[i].kind == .ordinary || atoms[i].kind == .open {
                // 根号右边 0.08，嵌套内减半
                atoms[i].lead = size * 0.08 * spread
            } else if let a = previous.letter, let b = atoms[i].letter {
                atoms[i].lead = size * MathWidths.kern(a, b)
            }
        }
        // 填空线自己两边的空和公式的间距只算一次；紧接标点、括号时也收掉（在 EE 里试了 28 种相邻情况）
        for i in atoms.indices.dropFirst() where atoms[i].isBlank || atoms[i - 1].isBlank {
            let a = atoms[i - 1], b = atoms[i], overlap = size * metrics.mixedGap
            if a.isBlank && b.isBlank { atoms[i].lead = -2 * overlap } else if a.isMath {
                atoms[i].lead = a.isOperator || a.kind == .punctuation ? 0 : -overlap
            } else if b.isMath {
                atoms[i].lead = b.isOperator || b.kind == .punctuation && !b.isPoint ? 0 : -overlap
            } else if a.kind == .open || a.tail == .opening || b.kind == .punctuation || b.kind == .close || b.head == .stop {
                atoms[i].lead -= overlap
            }
        }
    }

    /// 挨着括号和竖线的字母，把伸出格子的部分再补一次
    private func padOverhangs(_ atoms: inout [Atom]) {
        for i in atoms.indices.dropFirst() where atoms[i].isMath && atoms[i - 1].isMath {
            if atoms[i - 1].kind == .open || atoms[i - 1].isBar { atoms[i].lead += atoms[i].overhangs.left }
            if atoms[i].kind == .close || atoms[i].isBar { atoms[i].lead += atoms[i - 1].overhangs.right }
        }
    }

    // MARK: 结构

    /// at 是结构在所在列表里的位置
    private func structure(_ inline: Inline, _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        switch inline {
        case .function(let name): return functionName(name, size)
        case .fraction(let a, let b, let style): return spread(0.5).fraction(a, b, style: style, size, depth, at)
        case .root(let index, let body): return spread(0.5).root(index, body, size, depth, at)
        case .fence(let l, let r, let rows): return spread(0.5).fence(l, r, rows, size, depth, at)
        case .accent(let kind, let body): return spread(0.5).accent(kind, body, size, depth, at)
        case .slot:
            let w = size * 0.62, h = size * 0.78
            return Box(width: w + size * 0.1, ascent: h, descent: size * 0.04, ops: [.slot(CGRect(x: size * 0.05, y: -h, width: w, height: h))])
        case .blank(let count):
            return Box(width: size * (count + 2 * Self.blankMargin), ascent: size * 0.8, descent: size * 0.2,
                       ops: [.rule(CGRect(x: size * Self.blankMargin, y: size * 0.16, width: size * (count + 0.1), height: 0.6), Ink(hex))])
        case .fill(let count, let answer): return fill(count, answer, size, depth, at)
        case .choice(let answer): return choice(answer, size)
        case .limits(let base, let over, let under, let stacked):
            let arrow = stacked ? arrow(base, over, under, size, depth) : nil, main = arrow ?? box(base, size: size, depth: depth)
            let isWord = if base.count == 1, case .function = base[0] { true } else { false }
            return bounded(main.nested(at, 0), over, under, stacked, size, depth, at, first: 1, isWord: isWord, isArrow: arrow != nil)
        case .operation(let symbol, let over, let under, let body, let stacked):
            return operation(symbol, over, under, body, stacked, size, depth, at)
        case .boxed(let rows, let look): return look.map { boxed(rows, $0, size, depth, at) } ?? boxed(rows, size, depth, at)
        case .figure, .table: return object?(inline) ?? Box()
        case .note(let note):
            // 编号抬高，不影响行高
            let look = NoteLook.current, small = size * look.markSize
            var mark = box([.text(note.label, .normal)], size: small, depth: depth)
            (mark.spots, mark.zones) = ([], [])
            var out = Box()
            out.add(mark, x: 0, y: -size * look.markRise)
            return out.withoutHeight()
        case .bookmark:
            // 只在屏幕上看得到，不占宽度
            let line = FontCache.shared.line("⌶", FontCache.shared.font("STIXTwoMath-Regular", size))
            return Box(ops: [.mark(line, CGPoint(x: -FontCache.shared.width(line) / 2, y: 0))])
        case .foreign(_, let title):
            guard !title.isEmpty else { return Box() }
            // 只有一个字的是原文件里的特殊符号，照常显示和打印；其余是“这里有个竖式”之类的提示
            if title.count == 1 { return box([.text(title, .math)], size: size, depth: depth) }
            let font = FontCache.shared.font(style.cjkFont, size * 0.8), line = FontCache.shared.line("［" + title + "］", font)
            return Box(width: FontCache.shared.width(line), ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent, ops: [.hint(line, .zero)])
        default: return Box()
        }
    }

    /// 上下标。位置按 EE 导出页里每个字的基线归纳（见 audit/ee-nesting）：
    /// 上标比主体的顶低 0.35，至少抬 0.35，底不低于基线上 0.3；下标至少降 0.15，顶不高于基线上 0.25。
    private func script(_ sup: [Inline]?, _ sub: [Inline]?, after before: Inline?, _ grip: (ascent: CGFloat, descent: CGFloat)?, _ wasTight: Bool, _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        let small = scriptSize(size, depth)
        // 主体是字时按最后一个字的高低；分式、向量不影响上下标
        let letter = before?.run?.text.last ?? { if case .function(let name)? = before { name.last } else { nil } }()
        let edge: (ascent: CGFloat, descent: CGFloat) = letter.map { extent($0, isPlain: before?.run?.mode != .math || before?.run?.format.latinFont != nil) } ?? (0.65, 0)
        let ascent = grip?.ascent ?? size * (edge.ascent + 0.05), descent = grip?.descent ?? size * (edge.descent + 0.05)
        let kerned = before.flatMap(italicEnd)
        var out = Box()
        if let sup {
            var b = box(sup, size: small, depth: depth + 1).nested(at, 0)
            let below = extent(sup, b, small).descent
            let raised = max(size * 0.35, ascent - size * 0.35)
            if textExtent(sup) != nil {
                b.ascent = small * max(0.7, limitText(sup)?.ascent ?? 0)
                // 因为字母高而多抬的，不另外占地方；分式、根号里少占 0.05
                b.ascent -= grip == nil ? raised - size * 0.35 : wasTight ? size * 0.05 : 0
            }
            // 字和上标之间横向的进退
            let shift: CGFloat = switch before {
            case .root?: 0.08
            case .fence(_, let right, _)? where sub == nil: right == "|" ? -0.04 : right == ")" ? -0.1 : 0
            default: kerned.map { MathWidths.scriptShift(after: $0, isSuperscript: true, isAlone: sub == nil) } ?? 0
            }
            b.width += small * tail(of: sup)
            var y = max(raised, below + size * 0.3 + (grip == nil ? 0 : max(0, ascent - size * 0.82) * 0.6))
            // 上标里只有一个没有主体的上标时抬得特别高，下标里只有下标时特别低（EE 里五种字号都这样）
            if sub == nil, sup.count == 1, case .script(_?, nil) = sup[0] { y = size * 0.818 - small * 0.35 }
            out.add(b, x: size * shift, y: -y)
            out.width = max(out.width, 0)
        }
        if let sub {
            var b = box(sub, size: small, depth: depth + 1).nested(at, sup == nil ? 0 : 1)
            let top = limitText(sub).map { small * $0.ascent } ?? b.ascent
            b.descent = extent(sub, b, small).descent
            var shift: CGFloat = kerned.map { MathWidths.scriptShift(after: $0, isSuperscript: false, isAlone: sup == nil) } ?? 0
            if case .root? = before { shift = 0.08 }
            if let c = before.flatMap(overhanging) { shift = -(fonts.corrections[c] ?? 0) }
            b.width += small * tail(of: sub)
            var y = max(size * 0.15, top - size * 0.25, descent - size * 0.05)
            if sup == nil, sub.count == 1, case .script(nil, let inner?) = sub[0] {
                y = size * 0.69 - max(small * 0.15, scriptSize(small, depth + 1) * (limitText(inner)?.ascent ?? 0.5) - small * 0.25)
                b.descent += size * 0.011
            }
            out.add(b, x: size * shift, y: y)
        }
        // 小字的字体不影响行高，只看它实际伸出多少
        out.rise = nil
        return out
    }

    /// 填空：答案写在横线上。学生卷留同样长的横线。
    /// 填空线两边的空，字宽的倍数，按 EE 的画面量得
    private static let blankMargin = 0.28

    private func fill(_ count: Double, _ answer: [Inline], _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        var child = self
        (child.inFill, child.inRows, child.inLines, child.sitsOnFont) = (true, true, false, true)
        var inner = answer.isPlaceholder && edition.hidesAnswers ? Box() : child.box(answer, size: size, depth: depth).nested(at, 0)
        let line = max(size * (count + 0.1), inner.width + size * 0.6), margin = size * Self.blankMargin, width = line - size * 0.1 + 2 * margin
        // 空着的填空只画横线，不画占位的方框
        if edition.hidesAnswers || answer.isPlaceholder { inner.ops = [] }
        var out = Box(width: width, ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent)
        // 横线的高低固定。分式、求和这类往下伸的答案整个抬高，最低一行字落在正文的基线上；普通下标不抬
        // （三种字号、46 种内容在 EE 里量过，见 audit/ee-fill。要不要抬的界限取在量到的 0.18 和 0.30 之间）
        let drop = inner.descent - size * 0.025, thick = 0.6
        // 抬高的只按普通文字的字深算行高，空着的按公式字体
        if drop > size * 0.22 { inner.rise = nil } else if answer.isPlaceholder { inner.rise = .math }
        out.add(inner, x: margin + (line - inner.width) / 2, y: drop > size * 0.22 ? -drop : 0)
        out.mark(.fill, CGRect(x: margin, y: -out.ascent, width: line, height: out.height))
        out.ops.append(.rule(CGRect(x: margin, y: size * 0.172 - thick / 2, width: line, height: thick), Ink(hex)))
        // 算行高时填空按公式字体算
        out.letterRise = .math
        return out
    }

    private func choice(_ answer: String, _ size: CGFloat) -> Box {
        let cache = FontCache.shared, font = cache.font(style.latinFont, size, bold: style.bold), ink = Ink(hex)
        // 括号各占半格，中间留两格，和 EE 一样
        var left = cache.box("(", font, ink), right = cache.box(")", font, ink)
        (left.width, right.width) = (max(left.width, size / 2), max(right.width, size / 2))
        var text = edition.hidesAnswers || answer.isEmpty ? Box() : cache.box(answer, cache.font(style.latinFont, size, bold: style.bold), ink)
        let room = max(size * 2, text.width + size * 0.4)
        text.mark(.choice)
        var out = left
        out.add(text, x: left.width + (room - text.width) / 2)
        out.add(right, x: left.width + room)
        return out
    }

    /// 上下带内容。stacked 时放在正上正下，否则在右上右下。first 为上方内容是第几个槽。
    private func bounded(_ main: Box, _ over: [Inline]?, _ under: [Inline]?, _ stacked: Bool, _ size: CGFloat, _ depth: Int, _ at: Int, first: Int, isWord: Bool = false, isArrow: Bool = false) -> Box {
        // 箭头上的字用小号，里面再有上标时仍按第一次缩小
        let small = isArrow ? size * factor(metrics.look.small, depth) : scriptSize(size, depth), inner = script(spread: 0), inside = isArrow ? depth : depth + 1
        let top = over.map { inner.box($0, size: small, depth: inside).nested(at, first) }
        let bottom = under.map { inner.box($0, size: small, depth: inside).nested(at, first + (over == nil ? 0 : 1)) }
        var out = Box()
        if stacked {
            let width = max(main.width, top?.width ?? 0, bottom?.width ?? 0), gap = size * 0.12
            // lim、max 这类字的下限比别的贴近一些，下面留 0.033 个字
            if isWord, var bottom, let under, let h = limitText(under) {
                (bottom.ascent, bottom.descent) = (small * max(h.ascent, 0.6) + size * 0.06 - gap, small * h.descent + size * 0.033)
                // 两边各留 0.05
                let side = size * 0.05
                out.add(main, x: side + (width - main.width) / 2)
                if let top { out.add(top, x: side + (width - top.width) / 2, y: -main.ascent - gap - top.descent) }
                out.add(bottom, x: side + (width - bottom.width) / 2, y: main.descent + gap + bottom.ascent)
                out.width = width + side * 2
                out.ascent = max(out.ascent, size * (isTight ? 0.77 : 0.82))
                return out
            }
            out.add(main, x: (width - main.width) / 2)
            if let top { out.add(top, x: (width - top.width) / 2, y: -main.ascent - gap - top.descent) }
            if let bottom { out.add(bottom, x: (width - bottom.width) / 2, y: main.descent + gap + bottom.ascent) }
            out.width = width
        } else {
            out.add(main, x: 0)
            let x = main.width + size * 0.05
            if let top { out.add(top, x: x, y: -max(size * 0.38, main.ascent - small * 0.38)) }
            if let bottom { out.add(bottom, x: x, y: max(size * 0.17, main.descent + small * 0.1)) }
        }
        return out
    }

    /// 带字的箭头随字伸长。主体不是单个箭头时返回 nil
    private func arrow(_ base: [Inline], _ over: [Inline]?, _ under: [Inline]?, _ size: CGFloat, _ depth: Int) -> Box? {
        guard base.count == 1, let mark = base[0].run?.text, let shape = ["→": (0, 1, 1), "←": (1, 0, 1), "↔": (1, 1, 1), "⇒": (0, 1, 2), "⇐": (1, 0, 2), "⇔": (1, 1, 2)][mark] else { return nil }
        let (toLeft, toRight, lines) = shape, small = size * factor(metrics.look.small, depth), inner = script(spread: 0)
        let label = [over, under].compactMap { $0 }.map { inner.box($0, size: small, depth: depth).width }.max() ?? 0
        // 箭头比字长 0.96，最短按设置，两头另留 0.22（在 EE 里量过两种长度）
        let w = max(size * CGFloat(metrics.look.arrow) / 100, label + size * 0.96) + size * 0.22, y = -size * metrics.axis, h = size * 0.13, half = lines == 2 ? size * 0.065 : 0
        let path = DrawPath(), side = size * 0.1
        for dy in lines == 2 ? [-half, half] : [0] {
            path.move(to: CGPoint(x: side + (toLeft == 1 ? half * 1.3 : 0), y: y + dy))
            path.addLine(to: CGPoint(x: w - side - (toRight == 1 ? half * 1.3 : 0), y: y + dy))
        }
        for (isOn, x, back) in [(toLeft, side, CGFloat(1)), (toRight, w - side, -1)] where isOn == 1 {
            path.move(to: CGPoint(x: x + back * h * 1.4, y: y - h))
            path.addLine(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x + back * h * 1.4, y: y + h))
        }
        var out = Box(width: w, ascent: -y + h, descent: max(y + h, 0), ops: [.stroke(path, max(size * metrics.rule, 0.5), mathInk, dashed: false)])
        out.spots = [Self.spot(0, x: 0, size: size), Self.spot(1, x: w, size: size)]
        return out
    }

    /// 上下标的字号。缩小过一次的地方，再缩用另一个比例
    private func scriptSize(_ size: CGFloat, _ depth: Int) -> CGFloat { size * factor(metrics.look.script, depth) }
    private func factor(_ pair: MathLook.Pair, _ depth: Int) -> CGFloat { CGFloat(depth == 0 ? pair.first : pair.second) / 100 }

    private func operation(_ symbol: String, _ over: [Inline]?, _ under: [Inline]?, _ body: [Inline], _ stacked: Bool, _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        let isWord = symbol.allSatisfy { $0.isASCII && $0.isLetter }, isIntegral = "∫∬∭∮∯∰".contains(symbol)
        var out: Box
        if isWord {
            out = bounded(functionName(symbol, size), over, under, stacked, size, depth, at, first: 0, isWord: true)
        } else {
            out = bigOperation(symbol, isIntegral, over, under, stacked, size, depth, at)
        }
        let inner = box(body, size: size, depth: depth).nested(at, [over, under].compactMap { $0 }.count)
        out.add(inner, x: out.width + size * (isWord ? 0.06 : 0))
        return out
    }

    /// 单个大符号，竖向居中在 center 的高度
    private func bigSymbol(_ symbol: String, _ size: CGFloat, center: CGFloat, isIntegral: Bool = false, isUpright: Bool = false) -> Box {
        var font = FontCache.shared.font(fonts.symbol, size, bold: style.bold)
        // 字体里只有斜的积分号，推回来就是正的
        if isUpright { font.slant = -0.27 }
        // 字体里的积分号比 EE 的宽，压窄才不会碰到上下限
        if isIntegral { font.squeeze = 0.78 }
        let mark = FontCache.shared.inkBox(symbol, font, mathInk)
        var out = Box()
        out.add(mark, x: 0, y: (mark.ascent - mark.descent) / 2 - center)
        return out
    }

    /// 带上下限的求和、求积、积分。尺寸由 EE 的画面量得：缩放表的四种比例乘 12 种上下限，都是比例的一次式。
    /// 符号占的高度正好是它的字号，中心在基线上 0.32 个字。
    private func bigOperation(_ symbol: String, _ isIntegral: Bool, _ over: [Inline]?, _ under: [Inline]?, _ stacked: Bool, _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        let look = metrics.look, isUpright = isIntegral && look.uprightIntegral
        // 叠在上下的和上下标一样大，写在右边的另有一档
        let em = size * factor(isIntegral ? look.integral : look.sum, depth), axis = size * 0.32, small = size * factor(stacked ? look.script : look.limit, depth), inner = script(spread: 0)
        // 替代字体的字形比 EE 的大一点，缩到一样高
        let mark = bigSymbol(symbol, em * (isIntegral ? 0.935 : 0.967), center: axis, isIntegral: isIntegral, isUpright: isUpright)
        // 符号的宽度，以及两边另留的空
        var (width, lead, trail): (CGFloat, CGFloat, CGFloat) = switch symbol {
        case "∑": (em * 0.972, 0, 0)
        case "∏", "∐": (em * 0.851, 0, size * 0.1)
        // 多重积分每多一重加宽 0.3 个字；带圈的两边各留 0.1
        case "∫", "∬", "∭": (em * (0.43 + 0.1333 * CGFloat(symbol == "∫" ? 0 : symbol == "∬" ? 1 : 2)), 0, 0)
        case _ where isIntegral: (em * (0.43 + 0.1333 * CGFloat(symbol == "∮" ? 0 : symbol == "∯" ? 1 : 2)), size * 0.1, size * 0.1)
        default: (em * 0.732, size * 0.1, size * 0.1)
        }
        // 正的积分号窄一截，下限几乎不用往里收（在 EE 里量过）
        // 带圈的字形比 EE 的宽，少收一些
        if isUpright { width -= em * ("∫∬∭".contains(symbol) ? 0.17 : 0.08) }
        let tuck = isUpright ? em * 0.05 : isIntegral ? em * 0.18 : 0
        func limit(_ content: [Inline]?, _ slot: Int) -> Box? {
            guard let content else { return nil }
            var result = inner.box(content, size: small, depth: depth + 1).nested(at, slot)
            if let h = limitText(content, nested: scriptSize(small, depth + 1) / small) { (result.ascent, result.descent) = (small * h.ascent, small * h.descent) }
            return result
        }
        let top = limit(over, 0), bottom = limit(under, over == nil ? 0 : 1), rise = em / 2 + axis, drop = em / 2 - axis
        var out = Box(ascent: rise, descent: drop)
        if stacked {
            let widest = max(top?.width ?? 0, bottom?.width ?? 0), center = max(lead + width / 2, widest / 2)
            // 积分号是斜的，上限偏右、下限偏左
            let lean = isUpright ? em * 0.04 : isIntegral ? em * 0.145 : 0
            out.ops = mark.ops.map { $0.moved(center - mark.width / 2, 0) }
            if let top { out.add(top, x: center + lean - top.width / 2, y: -rise - size * 0.13 - top.descent) }
            if var bottom {
                bottom.descent += size * 0.032
                out.add(bottom, x: center - lean - bottom.width / 2, y: drop + size * 0.15 + bottom.ascent)
            }
            out.width = max(center + width / 2 + trail, center + widest / 2 + (widest > 0 ? size * 0.05 : 0))
        } else {
            out.ops = mark.ops.map { $0.moved(lead + (width - mark.width) / 2, 0) }
            out.width = lead + width + trail
            // 积分号是斜的，下限往里收
            let x = lead + width, end = out.width
            if let top { out.add(top, x: x, y: size * 0.0065 - em / 2) }
            if let bottom { out.add(bottom, x: x - tuck, y: drop - size * 0.03 - bottom.descent) }
            let widest = max(top.map { x + $0.width } ?? 0, bottom.map { x - tuck + $0.width } ?? 0)
            out.width = max(end, widest > 0 ? widest + size * 0.05 : 0)
        }
        if isTight { out.ascent -= size * 0.05 }
        return out
    }

    /// 上下限的文字在 EE 里占的高低，小字号的倍数。关系符、运算符不计，所以 i=1 和 1≤i≤n 一样高。
    /// 有别的结构时返回 nil，照画出来的样子算
    private func limitText(_ content: [Inline], nested: CGFloat = 0.748) -> (ascent: CGFloat, descent: CGFloat)? {
        guard fonts == MathFonts(), !content.isEmpty else { return nil }
        var up: CGFloat = 0, down: CGFloat = 0
        for item in content {
            // 界限里的下标按它自己的高低算，和二级缩放有关（两种缩放、三种字母量过）
            if case .script(nil, let sub?) = item, let h = limitText(sub, nested: nested) {
                down = max(down, max(0.15, nested * h.ascent - 0.25) + nested * h.descent - 0.0125)
                continue
            }
            guard let run = item.run, run.mode == .math, run.format.isEmpty else { return nil }
            for c in run.text {
                switch c {
                case "i", "j": up = max(up, 0.7)
                case "b", "d", "f", "h", "k", "l", "t": up = max(up, 0.735)
                case "A": up = max(up, 0.755)
                case "B"..."Z": up = max(up, 0.73)
                case "0"..."9": up = max(up, 0.669)
                case "a"..."z", "∞": up = max(up, 0.5)
                case "=", "≠", "<", ">", "≤", "≥", "+", "-", "−", "→", "∈", ",", "⋯", " ": break
                default: return nil
                }
                if "fgjpqyQ".contains(c) { down = max(down, 0.155) }
            }
        }
        return up > 0 ? (up, down) : nil
    }

    private func boxed(_ rows: [[Inline]], _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        var body = Box(), y: CGFloat = 0
        let pad = size * 0.3
        for (r, row) in rows.enumerated() {
            let line = box(row, size: size, depth: depth).nested(at, r)
            if r > 0 { y += max(line.ascent, size * 0.86) + size * 0.3 }
            body.add(line, x: pad, y: y)
            y += max(line.descent, size * 0.14)
        }
        body.width += pad
        body.ascent = max(body.ascent, size * 0.86) + pad * 0.6
        body.descent += pad * 0.6
        let shift = rows.count > 1 ? (body.ascent - body.descent) / 2 - size * metrics.axis : 0
        var out = Box()
        let frame = DrawPath(rect: CGRect(x: 0, y: -body.ascent, width: body.width, height: body.height))
        body.ops.append(.stroke(frame, 0.6, Ink(hex), dashed: false))
        out.add(body, x: 0, y: shift)
        out.mark(.box)
        return out
    }

    /// 有指定样子的方框。形状、边距和行距按 EE 的画面量得
    private func boxed(_ rows: [[Inline]], _ look: BoxLook, _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        // 行高只看字体，不看 g、p 这些字母伸出多少
        var plain = self
        plain.sitsOnFont = true
        let lines = rows.enumerated().map { plain.box($0.element, size: size, depth: depth).nested(at, $0.offset) }, inner = lines.map(\.width).max() ?? 0
        var body = Box(), y: CGFloat = 0
        for (n, var line) in lines.enumerated() {
            if rows[n].isEmpty { (line.ascent, line.descent) = (size * Rise.standard.ascent, size * Rise.standard.descent) }
            if n > 0 { y += line.ascent + metrics.boxRowGap }
            let spare = inner - line.width
            body.add(line, x: look.align == .center ? spare / 2 : look.align == .right ? spare : 0, y: y)
            y += line.descent
        }
        // 只有一行字时，框的高低按方框自己的字号算（三种字号、三种字体、两种行距都是这样）
        let font = boxFont ?? (Double(size), 0.22), floor = lines.count == 1 ? font.size * font.descent : 0
        let top = max(body.ascent, font.size * 0.88) + look.paddingY, height = top + max(body.descent, floor) + look.paddingY
        /// 左右为形状让出的宽度，占高度的几分之几
        let side: (left: CGFloat, right: CGFloat) = switch look.shape {
        case .capsule: (0.3, 0.3)
        case .leftHalf: (0.3, 0)
        case .rightHalf: (0, 0.2)
        case .arrow: (0.2, 0.42)
        case .chevron: (0.62, 0.5)
        default: (0, 0)
        }
        let left = side.left * height + look.paddingX, width = left + inner + look.paddingX + side.right * height
        let frame = CGRect(x: 0, y: -top, width: width, height: height), path = DrawPath(), round: CGFloat = min(2.7, height / 2), half = height / 2
        func corners(_ l: CGFloat, _ r: CGFloat) {
            path.move(to: CGPoint(x: frame.minX, y: frame.midY))
            for (a, b, radius) in [(CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.midX, y: frame.minY), l), (CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.midY), r),
                                   (CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.midX, y: frame.maxY), r), (CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.midY), l)] {
                path.addArc(tangent1End: a, tangent2End: b, radius: radius)
            }
            path.closeSubpath()
        }
        switch look.shape {
        case .rect: path.addRect(frame)
        case .ellipse: path.addEllipse(in: frame)
        case .rounded: corners(round, round)
        case .leftRounded: corners(round, 0)
        case .rightRounded: corners(0, round)
        case .capsule: corners(half, half)
        case .leftHalf: corners(half, 0)
        case .rightHalf: corners(0, half)
        case .arrow, .chevron:
            var points = [CGPoint(x: 0, y: frame.minY), CGPoint(x: width - half, y: frame.minY), CGPoint(x: width, y: frame.midY), CGPoint(x: width - half, y: frame.maxY), CGPoint(x: 0, y: frame.maxY)]
            if look.shape == .chevron { points.append(CGPoint(x: half, y: frame.midY)) }
            path.addLines(between: points)
            path.closeSubpath()
        }
        var framed = Box()
        if let fill = look.fill { framed.ops.append(.fill(path, Ink(fill), isHatch: false)) }
        framed.add(body, x: left)
        if let color = look.color, look.width > 0 { framed.ops.append(.stroke(path, look.width, Ink(color), dashed: false)) }
        (framed.ascent, framed.descent, framed.width) = (top + look.marginY, height - top + look.marginY, width)
        let shift = rows.count > 1 ? (framed.ascent - framed.descent) / 2 - size * metrics.axis : 0
        var out = Box()
        out.add(framed, x: look.marginX, y: shift)
        out.width = width + look.marginX * 2
        out.mark(.box)
        return out
    }

    /// 一个字在分式、根号里占的高低，单位为字号。按 EE 导出页里 X/2、2/X 的基线量得，矮的字都算 0.65
    /// isPlain 为函数名、正文和 Times 的字母，不分高矮都算 0.65；汉字按字形实际的高低
    private func extent(_ c: Character, isPlain: Bool = false) -> (ascent: CGFloat, descent: CGFloat) {
        if c.unicodeScalars.first!.isCJK, !"，。、；：…—".contains(c) {
            let ink = FontCache.shared.inkBox(String(c), FontCache.shared.font(style.cjkFont, 100), mathInk)
            return (max(0.65, ink.ascent / 100 - 0.02), max(0, ink.descent / 100 - 0.1))
        }
        let up: CGFloat = switch c {
        case "b", "d", "k", "l", "h": 0.686
        case "f", "C", "G", "O", "Q": 0.696
        case "A": 0.704
        case "E", "F", "Δ": 0.671
        case "T", "/": 0.668
        case "S", "W", "X", "Y", "Z": 0.674
        case "A"..."Z": 0.675
        case "β", "δ", "λ", "ξ": 0.695
        case "θ": 0.714
        case "°": 0.723
        case "(", ")", "[", "]", "{", "}", "|", "‖": 0.752
        default: 0.65
        }
        let down: CGFloat = switch c {
        case "f", "g", "j", "y": 0.155
        case "p", "q", "Q": 0.145
        case "β", "γ", "η", "ρ", "φ", "ϕ", "χ", "ψ", "ζ", "(", ")", "[", "]", "{", "}": 0.149
        case "|", "‖": 0.138
        case "μ", "ξ": 0.115
        case ",", ";": 0.066
        default: 0
        }
        return (isPlain ? 0.65 : up, down)
    }

    /// 只有文字时整段占的高低，有别的结构时为 nil。加粗的也按这张表；函数名和 Times 的字母不分高矮，都算 0.65
    private func textExtent(_ content: [Inline]) -> (ascent: CGFloat, descent: CGFloat)? {
        guard fonts == MathFonts(), !content.isEmpty else { return nil }
        var out: (ascent: CGFloat, descent: CGFloat) = (0.65, 0)
        for item in content {
            let letters: String, isPlain: Bool
            if case .function(let name) = item { (letters, isPlain) = (name, true) } else if let run = item.run, run.format.size == nil, run.format.raise == nil { (letters, isPlain) = (run.text, run.format.latinFont != nil) } else { return nil }
            for c in letters { let e = extent(c, isPlain: isPlain); out = (max(out.ascent, e.ascent), max(out.descent, e.descent)) }
        }
        return out
    }

    /// 分式、根号、上下标里的内容占的高低。字的下面另留 0.05
    private func extent(_ content: [Inline], _ box: Box, _ size: CGFloat) -> (ascent: CGFloat, descent: CGFloat) {
        if let h = textExtent(content) { return (size * h.ascent, size * (h.descent + 0.05)) }
        guard let h = textExtent(content.filter { $0.run != nil }) else { return (box.ascent, box.descent) }
        return (max(box.ascent, size * h.ascent), max(box.descent, size * (h.descent + 0.05)))
    }

    /// 默认分数线中心比其他结构的轴线高 0.01 个字号。
    private var fractionAxis: CGFloat { metrics.axis + 0.01 }

    private func fraction(_ a: [Inline], _ b: [Inline], style rawStyle: FractionStyle?, _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        let style = rawStyle ?? FractionStyle()
        // 只有没指定变体的分式才自动缩小：
        // 已经在缩小的地方，或者在分式、根号、填空里面而对应的开关打开。
        let shrinks = metrics.look.shrinks
        let autoShrunk = rawStyle == nil && (
            depth > 0
            || (inFraction && shrinks.contains(.fraction))
            || (inRoot && shrinks.contains(.root))
            || (inFill && shrinks.contains(.blank))
            || (inLines && shrinks.contains(.rows))
        )
        let isSmall = style.scale == .small || autoShrunk
        let isCompact = style.scale == .compact
        let smallFactor = factor(metrics.look.small, depth)
        let compactFactor = factor(metrics.look.script, depth)
        let inner: CGFloat = isCompact ? size * compactFactor : isSmall ? size * smallFactor : (depth == 0 ? size : size * metrics.nestedFraction)
        // 小号、紧凑和自动缩小的分式，分数线也按小号的比例变细
        let ruleSize: CGFloat = (isSmall || isCompact) ? size * smallFactor : size
        let rule = ruleSize * (metrics.rule + 0.01)

        var child = self
        (child.inFraction, child.inRows, child.inLines) = (true, false, false)
        let childDepth = isCompact ? depth + 1 : depth
        func part(_ content: [Inline], slot: Int) -> Box {
            var result = child.box(content, size: inner, depth: childDepth).nested(at, slot)
            (result.ascent, result.descent) = extent(content, result, inner)
            // 间距按文字的底边算，留的那 0.05 在后面加
            result.descent -= inner * 0.05
            return result
        }
        let top = part(a, slot: 0), bottom = part(b, slot: 1)

        // 斜分式（错位斜、行内斜）与竖分隔
        if style.kind != .bar {
            let ref = (isSmall || isCompact) ? ruleSize : size
            let gap = ref / 4
            let dy: CGFloat = style.kind == .beveled ? ref / 5 : 0
            var out = Box()
            out.add(top, x: 0, y: -dy)
            out.add(bottom, x: top.width + gap, y: dy)
            let yTop = -ref * 0.80, yBot = ref * 0.20
            if !style.isBarless {
                let midX = top.width + gap / 2
                let slopeX: CGFloat = style.kind == .beveled ? ref / 4 : style.kind == .slash ? ref / 6 : 0
                let path = DrawPath()
                path.move(to: CGPoint(x: midX + slopeX, y: yTop))
                path.addLine(to: CGPoint(x: midX - slopeX, y: yBot))
                out.ops.append(.stroke(path, rule, mathInk, dashed: false))
            }
            out.width = top.width + gap + bottom.width
            out.ascent = max(out.ascent, -yTop)
            out.descent = max(out.descent, yBot)
            return out
        }

        // 斜体字母伸出字格的部分也要计入所需宽度，字形及光标仍按原格居中。
        func span(_ content: [Inline], _ box: Box) -> CGFloat {
            guard content.count == 1, let run = content[0].run, run.format.latinFont == nil, case let text = run.text, text.count == 1, let c = text.first,
                  let measured = MathWidths.fractionCapitals[c], textExtent(content) != nil else { return box.width }
            return max(box.width, measured * inner)
        }
        let axis = size * fractionAxis
        let maxW = max(span(a, top), span(b, bottom))
        let width: CGFloat, inset: CGFloat, topGap: CGFloat, bottomGap: CGFloat
        if isCompact {
            // 紧凑（角标号）分式
            let pad = size * 0.15
            width = maxW + pad * 2
            inset = pad
            let d = size * (style.isBarless ? 0.06 : 0.12)
            topGap = d + top.descent
            bottomGap = d + bottom.ascent
        } else if isSmall {
            // 小号或自动缩小的横分式
            let c4 = size * 0.15, pad = inner * 0.05
            width = max(maxW, 3 * c4) + 2 * c4 + 2 * pad
            inset = min(width / 2, pad + c4 / 4)
            // 自动缩小的（上下标里的分式）没有最小间距
            topGap = max(size * 0.10 + top.descent, depth > 0 ? 0 : inner * 0.22)
            let c8 = size * (!metrics.look.compactFraction ? 0.15 : 0.12)
            bottomGap = c8 + inner * 0.10 + bottom.ascent
        } else {
            // 普通横分式：axis = 0.30*size, c4 = 0.20*size, 顶层较嵌套多 c4/4 = 0.05*size, 0x8000 位使分母间距由 c0(0.12) 增至 c4(0.20)
            let side = size * metrics.fractionSide, gap = size * max(0, metrics.fractionGap - (isTight || inRows ? 0.05 : 0))
            width = max(maxW + side * 2, size * metrics.fractionWidth)
            inset = min(width / 2, size * 0.1)
            let wideExtra = !metrics.look.compactFraction ? size * 0.075 : 0
            // 分子这边 EE 几次取整共少 2.4 个单位（12 种字号都是这样）
            topGap = max(0, gap - size * 0.01) + max(size * 0.01, top.descent) - 2.4 * EEUnit.points
            bottomGap = max(0, gap - size * 0.005) + wideExtra + bottom.ascent
        }
        var out = Box()
        out.add(top, x: (width - top.width) / 2, y: -axis - topGap)
        out.add(bottom, x: (width - bottom.width) / 2, y: -axis + bottomGap)
        if !style.isBarless {
            out.ops.append(.rule(CGRect(x: inset, y: -axis - rule / 2, width: width - inset * 2, height: rule), mathInk))
        }
        // 指定为小号的分式，外框上沿紧贴字形高度
        if style.scale == .small, textExtent(a) != nil {
            out.ascent = max(0, out.ascent - inner * 0.20)
        }
        // 排得紧的，省下的空留在外面
        if !isCompact, isSmall ? depth > 0 : isTight || inRows { out.descent += inner * 0.05 }
        if !isCompact, isSmall ? depth > 0 : inRows && !isTight { out.ascent += inner * 0.05 }
        // 别的字体的高低是笔画本身的，没有留那 0.05，要还回来；再上下各留 0.05，两行分式上下挨着时隔开约 1 磅，和 LaTeX 差不多（自定）
        if fonts != MathFonts(), depth == 0, !isTight, !inRows, !inFraction, !inRoot { (out.ascent, out.descent) = (out.ascent + inner * 0.05, out.descent + inner * 0.1) }
        out.width = width
        return out
    }

    private func root(_ index: [Inline]?, _ body: [Inline], _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        var child = self
        (child.inRoot, child.inRows, child.inLines) = (true, false, false)
        let inner = child.box(body, size: size, depth: depth).nested(at, index == nil ? 0 : 1), high = extent(body, inner, size)
        let gap = size * 0.12, rule = max(size * metrics.rule, 0.5)
        let top = -high.ascent - gap, bottom = max(inner.descent, size * 0.06)
        // 根号越高越宽
        let hook = size * 0.51 + (bottom - top) * 0.2
        var x: CGFloat = 0
        var out = Box()
        if let index {
            // 次数的字号和上标一样，右边靠着根号的斜线
            let small = size * factor(metrics.look.root, depth), i = script(spread: 0.5).box(index, size: small, depth: depth + 1).nested(at, 0)
            var room = hook * 0.8 - size * 0.05, y = -high.ascent + size * 0.2
            if metrics.look.lowRootIndex {
                // 放在小勾上：根号越往下伸，次数越低（五种根号在 EE 里量过）
                (room, y) = (room - size * 0.1 - (high.ascent + high.descent) * 0.04, y * 0.45 + high.descent * 0.55 - size * 0.24)
            }
            x = max(size * 0.05, i.width - room)
            out.add(i, x: x + room - i.width, y: y)
        }
        let path = DrawPath()
        path.move(to: CGPoint(x: x + hook * 0.05, y: top * 0.38 + bottom * 0.3))
        path.addLine(to: CGPoint(x: x + hook * 0.28, y: top * 0.45 + bottom * 0.3))
        path.addLine(to: CGPoint(x: x + hook * 0.55, y: bottom))
        path.addLine(to: CGPoint(x: x + hook * 0.98, y: top))
        path.addLine(to: CGPoint(x: x + hook + inner.width + size * 0.08, y: top))
        out.ops.append(.stroke(path, rule * 1.15, mathInk, dashed: false))
        out.add(inner, x: x + hook)
        // EE 里根号比内容高 0.175，单独一行时下面至少 0.2
        let tall = high.ascent + size * (isTight ? 0.125 : 0.175)
        (out.ascent, out.descent) = (max(tall, index == nil ? 0 : out.ascent), depth > 0 || isTight ? high.descent : max(high.descent, size * 0.2))
        out.grip = (tall, high.descent)
        out.width = x + hook + inner.width + size * 0.1
        return out
    }

    private func accent(_ kind: Inline.Accent, _ body: [Inline], _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        if kind == .arrow, !isVector, metrics.look.faces[.vector] != nil {
            var me = self
            me.isVector = true
            return me.accent(kind, body, size, depth, at)
        }
        if let mark = LetterMark(kind), let c = body.singleLetter {
            var bare = self
            bare.isBare = true
            return letterAccent(mark, c, bare.box(body, size: size, depth: depth + 1).nested(at, 0), size)
        }
        var out = box(body, size: size, depth: depth + 1).nested(at, 0)
        let isUnder = kind.isUnder
        // 几个字母上的线高度固定，只分有没有高字母（EE 里 AB、ab、xy 各种符号都量过）
        let isTall = (textExtent(body)?.ascent ?? 1) > 0.66, isLetters = textExtent(body) != nil && LetterMark(kind) != nil
        let y = isUnder ? out.descent + size * 0.14 : isLetters ? -size * (isTall ? 0.91 : 0.74) : -out.ascent - size * (kind == .arrow ? 0.2 : 0.14), w = max(out.width, size * 0.4), line = max(size * metrics.rule, 0.5)
        let path = DrawPath()
        switch kind {
        case .arc:
            path.move(to: CGPoint(x: 0, y: y + size * 0.05))
            path.addQuadCurve(to: CGPoint(x: w, y: y + size * 0.05), control: CGPoint(x: w / 2, y: y - size * 0.28))
        case .hat:
            let half = min(w * 0.42, size * 0.5)
            path.move(to: CGPoint(x: w / 2 - half, y: y + size * 0.04))
            path.addLine(to: CGPoint(x: w / 2, y: y - size * 0.12))
            path.addLine(to: CGPoint(x: w / 2 + half, y: y + size * 0.04))
        case .tilde:
            path.move(to: CGPoint(x: w * 0.1, y: y + size * 0.03))
            path.addCurve(to: CGPoint(x: w * 0.9, y: y - size * 0.03), control1: CGPoint(x: w * 0.4, y: y - size * 0.18), control2: CGPoint(x: w * 0.6, y: y + size * 0.18))
        case .dot, .doubleDot:
            let r = size * 0.06
            for x in kind == .dot ? [w / 2] : [w / 2 - size * 0.13, w / 2 + size * 0.13] { path.addEllipse(in: CGRect(x: x - r, y: y - size * 0.04 - r, width: r * 2, height: r * 2)) }
            out.ops.append(.fill(path, mathInk, isHatch: false))
            out.ascent += size * 0.26
            out.width = w
            return out
        case .acute, .grave, .check, .breve, .ring, .tripleDot:
            // 几个字母共用一个时不拉宽，画在正中（EE 只有短弧能这样用）
            let mark = LetterMark(kind)!
            draw(mark, on: path, x: w / 2, y: y - size * 0.06, size: size, inset: line / 2)
            out.ops.append(kind == .tripleDot ? .fill(path, mathInk, isHatch: false) : .stroke(path, line, mathInk, dashed: false))
            out.ascent += size * 0.3
            out.width = w
            return out
        case .overBrace, .underBrace:
            let d = isUnder ? size * 0.13 : -size * 0.13, r = min(w / 4, size * 0.3), m = w / 2
            path.move(to: CGPoint(x: 0, y: y - d * 0.6))
            path.addQuadCurve(to: CGPoint(x: r, y: y + d * 0.4), control: CGPoint(x: 0, y: y + d * 0.4))
            path.addLine(to: CGPoint(x: m - r, y: y + d * 0.4))
            path.addQuadCurve(to: CGPoint(x: m, y: y + d * 1.5), control: CGPoint(x: m, y: y + d * 0.4))
            path.addQuadCurve(to: CGPoint(x: m + r, y: y + d * 0.4), control: CGPoint(x: m, y: y + d * 0.4))
            path.addLine(to: CGPoint(x: w - r, y: y + d * 0.4))
            path.addQuadCurve(to: CGPoint(x: w, y: y - d * 0.6), control: CGPoint(x: w, y: y + d * 0.4))
        default:
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: w, y: y))
            if kind == .doubleBar || kind == .underDoubleBar {
                let second = y + (isUnder ? size * 0.13 : -size * 0.13)
                path.move(to: CGPoint(x: 0, y: second))
                path.addLine(to: CGPoint(x: w, y: second))
            }
            // 实心的小箭头
            let h = size * 0.12, heads = DrawPath()
            func head(at x: CGFloat, _ side: CGFloat) {
                heads.move(to: CGPoint(x: x - side * h * 1.7, y: y - h))
                heads.addLine(to: CGPoint(x: x + side * h * 0.3, y: y))
                heads.addLine(to: CGPoint(x: x - side * h * 1.7, y: y + h))
                heads.addLine(to: CGPoint(x: x - side * h * 1.1, y: y))
                heads.closeSubpath()
            }
            if [.arrow, .doubleArrow, .underArrow, .underDoubleArrow].contains(kind) { head(at: w, 1) }
            if [.leftArrow, .doubleArrow, .underLeftArrow, .underDoubleArrow].contains(kind) { head(at: 0, -1) }
            if !heads.isEmpty { out.ops.append(.fill(heads, mathInk, isHatch: false)) }
        }
        out.ops.append(.stroke(path, line, mathInk, dashed: false))
        if isUnder { out.descent += size * 0.32 } else { out.ascent += size * 0.3 }
        if isLetters {
            (out.ascent, out.descent, out.rise) = (size * (isTall ? 0.976 : 0.82), size * max(0.137, textExtent(body)!.descent), nil)
        } else if !isUnder {
            if kind == .arrow { out.ascent = max(out.ascent, size * 0.977) }
            out.descent = max(out.descent, size * 0.14)
        }
        if !isUnder, isTight { out.ascent -= size * 0.05 }
        out.width = w + (isLetters && !isUnder ? size * tail(of: body) : 0)
        return out
    }

    /// 末尾是默认公式字体的斜体字母时，是哪个
    private func italicEnd(_ item: Inline) -> Character? {
        guard fonts == MathFonts(), mathFace == nil, mathItalic == nil, let run = item.run, run.mode == .math, run.format.latinFont == nil, run.format.italic == nil,
              let c = run.text.last, c.isASCII, c.isLetter else { return nil }
        return c
    }
    /// 末尾是数学字体的斜体字母时，是哪个
    private func overhanging(_ item: Inline) -> Character? {
        guard !fonts.corrections.isEmpty, mathFace == nil, mathItalic != false, let run = item.run, run.mode == .math, run.format.latinFont == nil, run.format.italic != false else { return nil }
        return run.text.last
    }
    private func tail(of content: [Inline]) -> CGFloat { content.last.flatMap(italicEnd).flatMap { MathWidths.tails[$0] } ?? 0 }

    /// 单个字母上的符号：大小、高度固定，不随字母伸缩。数值是在 EE 里 15 种字母、7 种符号逐个量的（audit/ee-symbols 的 accents），单位都是字高
    private struct LetterMark {
        /// 占高；画在矮字母上时的中线；符号宽、高
        let ascent: CGFloat, middle: CGFloat, width: CGFloat, height: CGFloat
        /// 字母窄时整体占“它减去字宽”那么宽
        let room: CGFloat
        let kind: Inline.Accent
        init?(_ kind: Inline.Accent) {
            self.kind = kind
            switch kind {
            case .arrow, .leftArrow, .doubleArrow: (ascent, middle, width, height, room) = (1.09, 0.6925, 0.47, 0.265, 0.926)
            case .bar: (ascent, middle, width, height, room) = (0.919, 0.6625, 0.42, 0.045, 0.841)
            case .hat: (ascent, middle, width, height, room) = (0.97, 0.66, 0.295, 0.15, 0)
            case .tilde: (ascent, middle, width, height, room) = (0.927, 0.6725, 0.3, 0.105, 0)
            case .dot: (ascent, middle, width, height, room) = (0.979, 0.725, 0.155, 0.155, 0)
            case .doubleDot: (ascent, middle, width, height, room) = (0.982, 0.725, 0.36, 0.16, 0.708)
            case .arc: (ascent, middle, width, height, room) = (0.941, 0.65, 0.33, 0.12, 0.655)
            // 下面几个的大小和中线量过，占高照点、帽取的（推断）
            case .tripleDot: (ascent, middle, width, height, room) = (0.982, 0.7276, 0.515, 0.162, 0.708)
            case .acute, .grave: (ascent, middle, width, height, room) = (0.98, 0.686, 0.178, 0.182, 0)
            case .check: (ascent, middle, width, height, room) = (0.97, 0.666, 0.297, 0.166, 0)
            case .breve: (ascent, middle, width, height, room) = (0.941, 0.65, 0.325, 0.119, 0)
            case .ring: (ascent, middle, width, height, room) = (0.98, 0.682, 0.178, 0.182, 0)
            default: return nil
            }
        }
    }

    /// 锐音、钝音、倒帽、短弧、圈、三点，中心在 (x, y)
    private func draw(_ mark: LetterMark, on path: DrawPath, x: CGFloat, y: CGFloat, size: CGFloat, inset: CGFloat) {
        let w = mark.width * size / 2 - inset, h = mark.height * size / 2 - inset
        switch mark.kind {
        case .acute, .grave:
            let side: CGFloat = mark.kind == .acute ? 1 : -1
            path.move(to: CGPoint(x: x + side * w, y: y - h))
            path.addLine(to: CGPoint(x: x - side * w, y: y + h))
        case .check:
            path.move(to: CGPoint(x: x - w, y: y - h))
            path.addLine(to: CGPoint(x: x, y: y + h))
            path.addLine(to: CGPoint(x: x + w, y: y - h))
        case .breve:
            path.move(to: CGPoint(x: x - w, y: y - h))
            path.addQuadCurve(to: CGPoint(x: x + w, y: y - h), control: CGPoint(x: x, y: y + h * 3))
        case .ring: path.addEllipse(in: CGRect(x: x - w, y: y - h, width: w * 2, height: h * 2))
        default:
            let r = mark.height * size / 2, far = mark.width * size / 2 - r
            for shift in [-far, 0, far] { path.addEllipse(in: CGRect(x: x + shift - r, y: y - r, width: r * 2, height: r * 2)) }
        }
    }

    private func letterAccent(_ mark: LetterMark, _ c: Character, _ letter: Box, _ size: CGFloat) -> Box {
        let isHan = c.unicodeScalars.first!.isCJK, isTall = isHan || "ijt".contains(c) || c.isNumber || extent(c).ascent > 0.66
        // 斜体的符号跟着往右偏
        let isSlanted = mathItalic ?? (c.isLetter && !isHan && !("Α"..."Ω").contains(c)), slant: CGFloat = isSlanted ? (isTall ? 0.12 : 0.08) : 0.01
        // f 右边伸出格子的部分不算
        let wide = letter.width / size - (c == "f" ? 0.139 : 0), total = max(wide, mark.room - wide), pad = (total - wide) / 2
        let middle = -(mark.middle + (isHan ? 0.205 : isTall || metrics.look.levelMarks ? 0.155 : 0)) * size, x = (pad + wide / 2 + slant) * size, w = mark.width * size / 2, h = mark.height * size / 2
        var out = Box()
        out.add(letter, x: pad * size)
        let path = DrawPath()
        var line = size * 0.036
        switch mark.kind {
        case .arrow, .leftArrow, .doubleArrow:
            func head(_ tip: CGFloat, _ side: CGFloat) {
                path.move(to: CGPoint(x: tip, y: middle))
                path.addLine(to: CGPoint(x: tip - side * size * 0.21, y: middle - h))
                path.addLine(to: CGPoint(x: tip - side * size * 0.145, y: middle))
                path.addLine(to: CGPoint(x: tip - side * size * 0.21, y: middle + h))
                path.closeSubpath()
            }
            if mark.kind != .leftArrow { head(x + w, 1) }
            if mark.kind != .arrow { head(x - w, -1) }
            out.ops.append(.fill(path, mathInk, isHatch: false))
            let shaft = DrawPath()
            shaft.move(to: CGPoint(x: x - w + (mark.kind == .arrow ? 0 : size * 0.1), y: middle))
            shaft.addLine(to: CGPoint(x: x + w - (mark.kind == .leftArrow ? 0 : size * 0.1), y: middle))
            out.ops.append(.stroke(shaft, line, mathInk, dashed: false))
        case .acute, .grave, .check, .breve, .ring, .tripleDot:
            draw(mark, on: path, x: x, y: middle, size: size, inset: line / 2)
            out.ops.append(mark.kind == .tripleDot ? .fill(path, mathInk, isHatch: false) : .stroke(path, line, mathInk, dashed: false))
        case .dot, .doubleDot:
            for shift in mark.kind == .dot ? [0] : [-w + h, w - h] { path.addEllipse(in: CGRect(x: x + shift - h, y: middle - h, width: h * 2, height: h * 2)) }
            out.ops.append(.fill(path, mathInk, isHatch: false))
        default:
            let inset = line / 2
            switch mark.kind {
            case .bar:
                line = h * 2
                path.move(to: CGPoint(x: x - w, y: middle))
                path.addLine(to: CGPoint(x: x + w, y: middle))
            case .hat:
                path.move(to: CGPoint(x: x - w + inset, y: middle + h - inset))
                path.addLine(to: CGPoint(x: x, y: middle - h + inset))
                path.addLine(to: CGPoint(x: x + w - inset, y: middle + h - inset))
            case .tilde:
                path.move(to: CGPoint(x: x - w, y: middle + h - inset))
                path.addCurve(to: CGPoint(x: x + w, y: middle - h + inset), control1: CGPoint(x: x - w * 0.4, y: middle - h * 2.4), control2: CGPoint(x: x + w * 0.4, y: middle + h * 2.4))
            default:
                path.move(to: CGPoint(x: x - w + inset, y: middle + h - inset))
                path.addQuadCurve(to: CGPoint(x: x + w - inset, y: middle + h - inset), control: CGPoint(x: x, y: middle - h * 3 + inset * 3))
            }
            out.ops.append(.stroke(path, line, mathInk, dashed: false))
        }
        // 汉字比公式字高出它们的基线差
        let raise = isHan ? Rise.standard.high - Rise.math.high : 0
        (out.ascent, out.descent, out.rise) = (size * (mark.ascent + raise - (isTight ? 0.05 : 0)), size * (0.18 - raise), isHan ? .standard : letter.rise)
        out.width = total * size
        return out
    }

    private func fence(_ left: String, _ right: String, _ rows: [[Inline]], _ size: CGFloat, _ depth: Int, _ at: Int) -> Box {
        // 每行按制表符分列。矩阵各列居中，只有左花括号的靠左；按等号对齐时，奇数列靠右、紧接着等号
        let inline = Inline.fence(left: left, right: right, rows: rows), isAligned = inline.isAligned, isCentered = inline.isMatrix
        func gap(_ c: Int) -> CGFloat { isAligned && c % 2 == 0 ? size * 0.26 : size * (0.08 + CGFloat(metrics.look.matrixColumn) / 100) }
        let isLines = rows.count > 1 && !rows.contains { $0.contains(.tab) }
        var child = self
        // 直接放在填空里的，单行括号里面照填空的紧间距；方程组每行按字形的高低排，不按整行（在 EE 里量过）
        let isInBlank = inFill && inRows, isPacked = isInBlank && isLines
        (child.inRows, child.sitsOnFont) = (isLines || isInBlank && rows.count == 1, rows.count > 1 && !isPacked)
        child.inLines = isLines
        let cells = rows.enumerated().map { r, row in
            var base = 0
            return row.split(separator: .tab, omittingEmptySubsequences: false).map { cell in
                defer { base += Array(cell).length + 1 }
                var content = child.box(Array(cell), size: size, depth: depth, base: base)
                // 只有一个方框的格子，前后落点重合在方框中间
                if !row.isPlaceholder, Array(cell).isPlaceholder { content.spots = [0, 1].map { Self.spot(base + $0, x: content.width / 2, size: size) } }
                return content.nested(at, r)
            }
        }
        /// 一行的上下高度：汉字偏上，公式偏下，和正文的行高规则一样
        func rowHeight(_ r: Int) -> (CGFloat, CGFloat) {
            let row = cells[r]
            if isPacked, let box = row.first {
                let high = extent(rows[r], box, size)
                return (high.ascent + (textExtent(rows[r]) == nil ? 0 : size * 0.05), high.descent)
            }
            let ascent = row.map(\.ascent).max() ?? 0, descent = row.map(\.descent).max() ?? 0
            let rise = row.reduce(Rise?.none) { Rise.union($0, $1.rise) } ?? .standard
            return (max(ascent, size * rise.ascent), max(descent, size * rise.descent))
        }
        let rowGap = size * (left == Inline.treeMark || left == Inline.classMark ? metrics.classRowGap : cells.contains { $0.count > 1 } ? CGFloat(metrics.look.matrixRow) / 100 : metrics.rowGap / size)
        let columns = cells.map(\.count).max() ?? 1
        let widths = (0..<columns).map { c in cells.compactMap { c < $0.count ? $0[c].width : nil }.max() ?? 0 }
        var body = Box(), y: CGFloat = 0, lastBaseline: CGFloat = 0
        for (r, row) in cells.enumerated() {
            let (ascent, descent) = rowHeight(r)
            if r > 0 { y += ascent + rowGap }
            lastBaseline = y
            var x: CGFloat = 0
            for (c, cell) in row.enumerated() {
                let spare = widths[c] - cell.width
                body.add(cell, x: x + (isCentered ? spare / 2 : isAligned && c % 2 == 0 ? spare : 0), y: y)
                x += widths[c] + gap(c)
            }
            y += descent
        }
        body.width = widths.reduce(0, +) + (0..<(columns - 1)).reduce(0) { $0 + gap($1) }
        body.ascent = max(body.ascent, size * 0.72)
        body.descent = max(body.descent, size * 0.18)
        if cells.count > 1 {
            (body.ascent, body.descent) = (rowHeight(0).0, y)
        }
        if left == Inline.treeMark {
            // 第一行和前面的文字在同一行，竖线从第一行引到最后一行（尺寸按 EE 的画面量得）
            var out = Box(), low: CGFloat = 0, y: CGFloat = 0
            let axis = -size * 0.36, path = DrawPath(), stem = size * 0.73, end = size * 1.43
            for r in cells.indices {
                if r > 0 { y += rowHeight(r).0 + rowGap }
                path.move(to: CGPoint(x: r == 0 ? 0 : stem, y: y + axis))
                path.addLine(to: CGPoint(x: end, y: y + axis))
                low = y + axis
                y += rowHeight(r).1
            }
            path.move(to: CGPoint(x: stem, y: axis))
            path.addLine(to: CGPoint(x: stem, y: low))
            out.add(body, x: size * 1.7)
            out.ops.append(.stroke(path, max(size * 0.045, 0.5), Ink("#1A1A1A"), dashed: false, cap: .butt))
            return out
        }
        // 多行时整体对齐到公式轴线
        // 分类框是首末两行的基线上下对称
        var shift = rows.count == 1 ? 0 : left == Inline.classMark ? -lastBaseline / 2 : (body.ascent - body.descent) / 2 - size * (isLines ? 0.32 : 0.3)
        var out = Box()
        // 单行内容从分数线往上、往下各有多高。相差超过容差时按这种括号的对齐方式，没超过的都对称
        var halves: (up: CGFloat, down: CGFloat)?
        let axis = size * fractionAxis
        if rows.count == 1, !(left.isEmpty && right.isEmpty) {
            let high = extent(rows[0], body, size)
            halves = (high.ascent - axis, high.descent + axis)
        }
        let isUneven = halves.map { abs($0.up - $0.down) > size * CGFloat(metrics.look.tolerance) / 100 } ?? false
        let fits = isUneven ? (fit(left), fit(right)) : (.even, .even), main = left.isEmpty ? fits.1 : fits.0
        if main == .centered, let (up, down) = halves { shift = (up - down) / 2 }
        func side(_ mark: String, _ fit: MathLook.Fit) -> Box {
            guard let (up, down) = halves else { return delimiter(mark, body, size) }
            // 括号比内容短：高的一边少 0.2，矮的一边正好（四种对齐、十二种内容在 EE 里量过）
            let high = up - (up >= down ? size * 0.2 : 0), low = down - (up >= down ? 0 : size * 0.2), least = size * 0.463
            let half: (CGFloat, CGFloat) = switch fit {
            case .even: { let h = isUneven ? max(high, low) : min(high, low); return (h, h) }()
            case .short: (min(high, low), min(high, low))
            case .snug: (high, low)
            case .centered: ((up + down) / 2 - size * 0.2, (up + down) / 2 - size * 0.2)
            }
            return delimiter(mark, top: -max(half.0, least) - axis - shift, bottom: max(half.1, least) - axis - shift, size, around: body)
        }
        var l = side(left, fits.0)
        let r = side(right, fits.1)
        // 只有左括号时，里面离括号远一点
        if right.isEmpty, !left.isEmpty, rows.count == 1 { l.width += size * 0.1 }
        // 多行而只有一边括号时，另一边空 0.1；分类框的括号左边空 0.4，里面和右边也松一些
        let isClass = left == Inline.classMark, isOneSided = rows.count > 1 && left.isEmpty != right.isEmpty
        let before = size * (isClass ? 0.4 : isOneSided && left.isEmpty ? 0.1 : 0), inner = isClass ? size * 0.21 : 0
        out.add(l, x: before, y: shift)
        out.add(body, x: before + l.width + inner, y: shift)
        out.add(r, x: before + l.width + inner + body.width, y: shift)
        if isClass { out.width += size * 0.2 } else if isOneSided, right.isEmpty { out.width += size * 0.1 }
        // 括号伸出内容的部分不撑高这一行
        (out.ascent, out.descent) = (body.ascent - shift, body.descent + shift)
        // 单行的括号上下对称，中心在分数线上，再小也有 0.82 高。单字母的向量例外
        if rows.count == 1, !(left.isEmpty && right.isEmpty) {
            let row = rows[0], base = extent(row, out, size)
            var high = (ascent: base.ascent, descent: base.descent - (textExtent(row) == nil ? 0 : size * 0.05))
            let isVector = row.contains { if case .accent(.arrow, let body) = $0 { body.count == 1 && body[0].run?.text.utf16.count == 1 } else { false } }
            if main == .centered {
                // 露在括号外面的部分不撑高这一行
                let half = halves.map { ($0.up + $0.down) / 2 } ?? 0
                (out.ascent, out.descent) = (half + axis, half - axis)
                out.grip = (out.ascent, out.descent)
                return out
            }
            let isEven = main == .even
            // 一边长一边短时，短的一边另留 0.2（在 EE 里量过四种内容）
            if let (up, down) = halves, main == .snug || main == .short { if up > down { high.descent += size * 0.2 } else { high.ascent += size * 0.2 } }
            out.ascent = max(high.ascent, size * (isTight ? 0.77 : 0.82), isVector || !isEven ? 0 : high.descent + size * (2 * fractionAxis - (isTight ? 0.05 : 0)))
            // 括号里直接有汉字时下面多出汉字和公式字的高低差（三种字号、四种括号都是这样，见 audit/ee-symbols 的 fences）
            let hasHan = depth == 0 && row.contains { $0.run?.text.unicodeScalars.contains(where: \.isCJK) == true }
            let floor = size * (0.222 + (hasHan ? Rise.standard.high - Rise.math.high : 0))
            out.descent = isVector ? max(high.descent, size * 0.38) : max(high.descent, isEven ? out.ascent - size * 2 * fractionAxis : 0, floor)
            // 里面高的，上标少抬一点
            let top = max(high.ascent, size * 0.82)
            out.grip = (top - min(max(0, top - size * 0.92) * 0.17, size * 0.045), out.descent)
        }
        return out
    }

    private func fit(_ mark: String) -> MathLook.Fit {
        metrics.look.fit("()".contains(mark) ? .round : "〈〉《》".contains(mark) ? .angle : "{}".contains(mark) || mark == Inline.classMark ? .curly : .square)
    }

    /// 里面是 body 时括号的上下边，大致对称：上边高出来时下边也跟着放长
    private func reach(_ body: Box, _ size: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        let top = -body.ascent - size * 0.06
        return (top, max(body.descent + size * 0.06, -top - size * 0.67))
    }
    private func delimiter(_ mark: String, _ body: Box, _ size: CGFloat) -> Box {
        let (top, bottom) = reach(body, size)
        return delimiter(mark, top: top, bottom: bottom, size, around: body)
    }

    private func delimiter(_ mark: String, top: CGFloat, bottom: CGFloat, _ size: CGFloat, around body: Box) -> Box {
        guard !mark.isEmpty else { return Box() }
        // 占宽看里面的内容有多高，不看括号画多长
        let h = bottom - top, (high, low) = reach(body, size), tall = low - high
        let w = size * (mark == "‖" ? 0.46 : 0.364) + min(max(0, tall - size * 1.15) * 0.045, size * 0.07)
        let path = DrawPath()
        // 按左括号画，右括号镜像
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: "})]⌋⌉〉》〕⟧".contains(mark) ? w - x : x, y: y)
        }
        let a = w * 0.25, b = w * 0.85, mid = (top + bottom) / 2
        switch mark {
        case "|":
            path.move(to: p(w / 2, top)); path.addLine(to: p(w / 2, bottom))
        case "[", "]":
            path.move(to: p(b, top)); path.addLine(to: p(a, top)); path.addLine(to: p(a, bottom)); path.addLine(to: p(b, bottom))
        case "‖":
            for x in [w * 0.32, w * 0.68] { path.move(to: p(x, top)); path.addLine(to: p(x, bottom)) }
        case "⌊", "⌋":
            path.move(to: p(a, top)); path.addLine(to: p(a, bottom)); path.addLine(to: p(b, bottom))
        case "⌈", "⌉":
            path.move(to: p(b, top)); path.addLine(to: p(a, top)); path.addLine(to: p(a, bottom))
        case "〈", "〉", "《", "》":
            for shift in mark == "〈" || mark == "〉" ? [0] : [0, w * 0.25] {
                path.move(to: p(b + shift * 0.6, top)); path.addLine(to: p(a + shift, mid)); path.addLine(to: p(b + shift * 0.6, bottom))
            }
        case "{", "}", Inline.classMark:
            let m = (a + b) / 2, r = min(h * 0.12, size * 0.4)
            path.move(to: p(b, top))
            path.addQuadCurve(to: p(m, top + r), control: p(m, top))
            path.addLine(to: p(m, mid - r))
            path.addQuadCurve(to: p(a * 0.6, mid), control: p(m, mid))
            path.addQuadCurve(to: p(m, mid + r), control: p(m, mid))
            path.addLine(to: p(m, bottom - r))
            path.addQuadCurve(to: p(b, bottom), control: p(m, bottom))
        default:
            path.move(to: p(b, top))
            path.addCurve(to: p(b, bottom), control1: p(a * 0.4, top + h * 0.28), control2: p(a * 0.4, bottom - h * 0.28))
        }
        return Box(width: w, ascent: -top, descent: bottom, ops: [.stroke(path, max(size * 0.055, 0.6), mathInk, dashed: false)])
    }
}

private extension Inline {
    /// 几个字母上的线。它自己的字体不参与行高
    var isLineOverLetters: Bool { if case .accent(_, let body) = self { body.singleLetter == nil } else { false } }
}
