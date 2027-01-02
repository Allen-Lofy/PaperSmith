import CoreBase
/// 标题和题号的装饰，对应 EE 的“项目模板”（EE-09）：一幅图，加上编号和正文各放在哪里、变长时从哪里撑开。
///
/// 坐标以磅为单位，是字号等于 `size` 时的大小；用在别的字号上按比例放大。
public struct Ornament: Codable, Hashable, Sendable {
    public enum Option: String, Codable, CaseIterable, Sendable {
        case widensNumber, cutsAtNumber, widensText, cutsTextLeft, cutsTextRight, usesExtraCuts, fillsWidth, hidesAffixes, sharesBaseline

        public var title: String {
            switch self {
            case .widensNumber: "编号变宽时撑开"
            case .cutsAtNumber: "编号处可以切开"
            case .widensText: "标题变长时撑开"
            case .cutsTextLeft: "从标题左边切开"
            case .cutsTextRight: "从标题右边切开"
            case .usesExtraCuts: "使用附加切割线"
            case .fillsWidth: "占满整行"
            case .hidesAffixes: "隐藏编号的前后缀"
            case .sharesBaseline: "编号和标题对齐"
            }
        }
    }

    public var name = ""
    /// 只有 path 一种图形
    public var shapes: [Figure.Shape] = []
    /// 设计磅数
    public var size = 10.5
    /// 编号区的中点和基线。编号在区里靠哪边看编号自己的对齐
    public var number = [0.0, 0.0]
    /// 给编号留的宽度，以字高计；编号比它宽时撑开
    public var numberRoom = 0.5
    /// 标题的左右边界和基线
    public var text = [0.0, 0.0], baseline = 0.0
    /// 排版时占的范围：左、上、右、下。图可以画到外面
    public var frame = [0.0, 0.0, 0.0, 0.0]
    /// 附加切割线的横坐标
    public var cuts: [Double] = []
    /// 标题区有富余时标题靠哪边
    public var align = TextAlign.left
    public var options: Set<Option> = [.widensNumber, .cutsAtNumber, .widensText, .cutsTextLeft, .cutsTextRight, .hidesAffixes, .sharesBaseline]
    /// 选用时编号和标题换成的颜色、字体；nil 为不变
    public var numberFont: TextFormat?, textFont: TextFormat?

    public init() {}

    enum CodingKeys: String, CodingKey { case name, shapes, size, number, numberRoom, text, baseline, frame, cuts, align, options, numberFont, textFont }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { if let v = try c.decodeIfPresent(T.self, forKey: key) { value = v } }
        try read(.name, &name)
        try read(.shapes, &shapes)
        try read(.size, &size)
        try read(.number, &number)
        try read(.numberRoom, &numberRoom)
        try read(.text, &text)
        try read(.baseline, &baseline)
        try read(.frame, &frame)
        try read(.cuts, &cuts)
        try read(.align, &align)
        try read(.options, &options)
        numberFont = try c.decodeIfPresent(TextFormat.self, forKey: .numberFont)
        textFont = try c.decodeIfPresent(TextFormat.self, forKey: .textFont)
        guard number.count == 2, text.count == 2, frame.count == 4, size > 0, (numbers + cuts).allSatisfy(\.isFinite) else {
            throw DecodingError.dataCorruptedError(forKey: .frame, in: c, debugDescription: "装饰的坐标不完整")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(shapes, forKey: .shapes)
        try c.encode(size, forKey: .size)
        try c.encode(number, forKey: .number)
        try c.encode(numberRoom, forKey: .numberRoom)
        try c.encode(text, forKey: .text)
        try c.encode(baseline, forKey: .baseline)
        try c.encode(frame, forKey: .frame)
        if !cuts.isEmpty { try c.encode(cuts, forKey: .cuts) }
        try c.encode(align, forKey: .align)
        // 按固定的先后写，文件内容不随机变
        try c.encode(Option.allCases.filter(options.contains), forKey: .options)
        try c.encodeIfPresent(numberFont, forKey: .numberFont)
        try c.encodeIfPresent(textFont, forKey: .textFont)
    }

    private var numbers: [Double] { [size, numberRoom, baseline] + number + text + frame }

    // MARK: 撑开

    /// 某段标题实际用的样子，左上角为占位范围的左上角
    public struct Placed: Sendable {
        public var figure: Figure
        /// 编号的中点；numberY 从标题的基线往下量
        public var numberX, numberY: Double
        public var baseline, textX: Double
        /// 花边没有撑开时标题从哪里开始，制表位按它算
        public var plainTextX: Double
    }

    /// 编号和标题各从哪里切开。规则照 EE 的程序写。
    private var seams: (number: Double?, text: [Double], full: [Double]) {
        var inner: [Double] = [], outer: [Double] = []
        let widens = options.contains(.widensText), fills = options.contains(.fillsWidth)
        if options.contains(.usesExtraCuts) {
            for cut in cuts {
                if widens, cut > text[0], cut < text[1] { inner.append(cut) } else if fills { outer.append(cut) }
            }
        }
        // 没有附加切割线时用标题两边的
        if widens, inner.isEmpty {
            if options.contains(.cutsTextLeft) { inner.append(text[0]) }
            if options.contains(.cutsTextRight), text[1] > text[0] { inner.append(text[1]) }
        }
        if fills, inner.isEmpty, outer.isEmpty { outer = [text[1]] }
        return (options.isSuperset(of: [.widensNumber, .cutsAtNumber]) ? number[0] : nil, inner, outer)
    }

    /// 切线右边的整块平移，花纹和圆角不变形。titleWidth 给出标题从某处排起的宽度，room 为整行的宽度，单位都是磅。
    public func placed(size actual: Double, numberWidth: Double, numberAlign: NumberFormat.Align = .center, room: Double? = nil, titleWidth: (_ x: Double) -> Double) -> Placed? {
        let k = actual / size
        guard k > 0, (numbers + cuts).allSatisfy({ ($0 * k).isFinite && abs($0 * k) < 4096 }) else { return nil }
        let seams = seams
        var numberExtra = 0.0, textExtra = 0.0, fullExtra = 0.0
        // 编号比预留的宽时左边不动，往右伸
        let spareNumber = numberRoom * actual - numberWidth, over = numberWidth > 0 ? max(0, -spareNumber) : 0
        let nudge = spareNumber > 0 ? spareNumber / 2 * (numberAlign == .left ? -1 : numberAlign == .right ? 1 : 0) : over / 2
        if seams.number != nil { numberExtra = over }
        func shift(_ x: Double) -> Double {
            func moved(_ cuts: [Double], _ extra: Double) -> Double { cuts.isEmpty ? 0 : extra * Double(cuts.count { $0 < x }) / Double(cuts.count) }
            return (x - frame[0]) * k + (seams.number.map { $0 < x } == true ? numberExtra : 0) + moved(seams.text, textExtra) + moved(seams.full, fullExtra)
        }
        let plain = shift(text[0]), need = titleWidth(plain)
        if !seams.text.isEmpty { textExtra = max(0, need - (text[1] - text[0]) * k) }
        if let room {
            let spare = max(0, room - (frame[2] - frame[0]) * k - numberExtra)
            if options.contains(.fillsWidth), spare > textExtra {
                if !seams.full.isEmpty { fullExtra = spare - textExtra } else if !seams.text.isEmpty { textExtra = spare }
            } else {
                textExtra = min(textExtra, spare)
            }
        }
        var start = shift(text[0])
        // 标题区里和两边撑出来的都归标题用
        let inner = seams.full.isEmpty ? 0 : fullExtra * Double(seams.full.count { $0 >= text[0] && $0 < text[1] }) / Double(seams.full.count)
        let slack = (text[1] - text[0]) * k + textExtra + inner - need
        if slack > 0 { start += align == .right ? slack : align == .center ? slack / 2 : 0 }
        var figure = Figure(width: max(shift(frame[2]), start + max(0, slack < 0 ? 0 : need)), height: (frame[3] - frame[1]) * k)
        figure.shapes = shapes.map { shape in
            var shape = shape, trace = FigureTrace(shape.path ?? "")
            trace.map { [shift($0[0]), ($0[1] - frame[1]) * k] }
            (shape.path, shape.width) = (trace.text, (shape.width ?? 0.8) * k)
            if let spacing = shape.spacing { shape.spacing = spacing * k }
            return shape
        }
        let base = (baseline - frame[1]) * k
        return Placed(figure: figure, numberX: shift(number[0]) + nudge, numberY: options.contains(.sharesBaseline) ? 0 : (number[1] - baseline) * k, baseline: base, textX: start, plainTextX: plain)
    }

    // MARK: 制作和换色

    public enum Problem: LocalizedError, Equatable {
        case empty, unsupported(String), tooManyNumbers
        public var errorDescription: String? {
            switch self {
            case .empty: "先选中要做成标题装饰的图形"
            case .unsupported(let what): "标题装饰里不能有\(what)"
            case .tooManyNumbers: "编号的位置只能有一处"
            }
        }
    }

    /// 用画好的图形做装饰（EE-09-02、04、22）。文字框指明编号放在哪里，没有时放在左边；固定的字要先转成图形。
    /// 标题区取编号右边到图形右缘，做好后可以再调。
    public init(name: String, figure: Figure, size: Double) throws {
        guard !figure.shapes.isEmpty else { throw Problem.empty }
        if !(figure.pictures ?? []).isEmpty { throw Problem.unsupported("图片") }
        if !figure.labels.isEmpty { throw Problem.unsupported("标注") }
        let marks = figure.texts ?? []
        guard marks.count <= 1 else { throw Problem.tooManyNumbers }
        self.init()
        (self.name, self.size) = (name, size)
        shapes = figure.shapes.flatMap(\.outlines)
        let box = shapes.reduce(nil as [Double]?) { all, shape in
            let points = FigureTrace(shape.path ?? "").steps.flatMap(\.points), pad = (shape.width ?? 0) / 2
            guard let x = points.map({ $0[0] }).minMax, let y = points.map({ $0[1] }).minMax else { return all }
            let own = [x.0 - pad, y.0 - pad, x.1 + pad, y.1 + pad]
            return all.map { [min($0[0], own[0]), min($0[1], own[1]), max($0[2], own[2]), max($0[3], own[3])] } ?? own
        }
        guard let box, box[2] > box[0], box[3] > box[1] else { throw Problem.empty }
        for i in shapes.indices {
            var trace = FigureTrace(shapes[i].path ?? "")
            trace.map { [$0[0] - box[0], $0[1] - box[1]] }
            shapes[i].path = trace.text
        }
        frame = [0, 0, box[2] - box[0], box[3] - box[1]]
        // 字身的中线大约在基线上方 0.36 字高处
        let middle = frame[3] / 2 + size * 0.36
        (number, baseline) = ([size, middle], middle)
        if let mark = marks.first {
            let f = mark.frame, pin = mark.pin ?? [0, 0], isFree = mark.pin != nil
            let w = isFree ? size : f[2], h = isFree ? size * 1.2 : f[3]
            number = [f[0] - box[0] + w * (0.5 - pin[0]), f[1] - box[1] + h * (0.5 - pin[1]) + size * 0.36]
            baseline = number[1]
            numberRoom = max(0.5, (w / size * 100).rounded() / 100)
        }
        let left = min(max(number[0] + (numberRoom / 2 + 0.5) * size, 0), frame[2])
        text = [left, max(left, frame[2] - size / 2)]
    }

    /// 图里用到的颜色，按出现的先后
    public var colors: [String] {
        var out: [String] = []
        for shape in shapes {
            for color in [shape.fill, (shape.width ?? 0) > 0 ? shape.color : nil, shape.back].compactMap({ $0 }) + (shape.gradient?.colors ?? []) where !out.contains(color) { out.append(color) }
        }
        return out
    }

    /// 换掉一种颜色，编号的颜色相同时跟着换
    public mutating func replace(_ old: String, with new: String) { recolor { $0 == old ? new : $0 } }

    private var mainTone: Tone? {
        colors.compactMap(Tone.init).filter { $0.saturation > 0.08 }.max { $0.saturation * (1 - abs($0.light - 0.5)) < $1.saturation * (1 - abs($1.light - 0.5)) }
    }
    /// 最鲜明的颜色，全是灰色时没有
    public var mainColor: String? { mainTone?.hex }
    /// 编号那一块留得宽，前面能写“例”之类的字
    public var takesText: Bool { !options.contains(.hidesAffixes) && numberRoom > 2 }

    /// 去掉底图以后文字用什么颜色：太浅的在白纸上看不见，换成装饰的主色
    public func readable(_ hex: String) -> String { (Tone(hex)?.light ?? 0) > 0.8 ? mainColor ?? "#000000" : hex }

    /// 整体换成同一色调，深浅的关系不变；灰、白、黑不动（EE-09-20）
    public mutating func tint(_ hex: String) {
        guard let goal = Tone(hex) else { return }
        // 以最鲜明的颜色为准，其余的按和它的差别来换
        guard let main = mainTone else { return }
        recolor { hex in
            guard var tone = Tone(hex), tone.saturation > 0.08 else { return hex }
            tone.hue = goal.hue
            tone.saturation = min(1, tone.saturation * goal.saturation / main.saturation)
            // 比主色浅的往白靠，比主色深的往黑靠，比例和原来一样
            tone.light = tone.light >= main.light ? 1 - (1 - tone.light) * (1 - goal.light) / max(1 - main.light, 0.01) : tone.light * goal.light / max(main.light, 0.01)
            return tone.hex + hex.dropFirst(7)
        }
    }

    mutating func recolor(_ change: (String) -> String) {
        shapes = shapes.map { shape in
            var shape = shape
            (shape.color, shape.fill, shape.back) = (shape.color.map(change), shape.fill.map(change), shape.back.map(change))
            if let colors = shape.gradient?.colors { shape.gradient?.colors = colors.map(change) }
            return shape
        }
        if let color = numberFont?.color { numberFont?.color = change(color) }
        if let color = textFont?.color { textFont?.color = change(color) }
    }

    /// 画成普通的图，编号的位置放一个文字框，供复制回画板修改（EE-09-21）
    public func figure(number style: ParagraphStyle) -> Figure {
        var figure = Figure(width: frame[2], height: frame[3], shapes: shapes)
        var look = style
        look.size = size
        look.color = numberFont?.color ?? style.color
        figure.texts = [.init(frame: [number[0], number[1], 0, 0], paragraphs: [Paragraph(kind: .body, content: [.text("1", .normal)], style: look)], pin: [0.5, 0.8])]
        return figure
    }
}

/// 色相、饱和度、明度
struct Tone {
    /// 不是灰、白、黑
    static func isColorful(_ hex: String) -> Bool { Tone(hex).map { $0.saturation > 0.08 && $0.light > 0.04 && $0.light < 0.97 } ?? false }
    static func isDark(_ hex: String) -> Bool { (Tone(hex)?.light ?? 1) < 0.4 }
    /// 色相差不多，算同一种颜色的深浅
    static func isNear(_ a: String, _ b: String) -> Bool {
        guard let a = Tone(a), let b = Tone(b) else { return false }
        let d = abs(a.hue - b.hue)
        return min(d, 6 - d) < 0.4
    }
    /// base 换成 goal 时，同一组里的 hex 跟着换成什么：深浅的比例不变
    static func follow(_ hex: String, from base: String, to goal: String) -> String {
        guard var tone = Tone(hex), let base = Tone(base), let goal = Tone(goal) else { return hex }
        tone.hue = goal.hue
        tone.saturation = min(1, tone.saturation * goal.saturation / max(base.saturation, 0.01))
        tone.light = tone.light >= base.light ? 1 - (1 - tone.light) * (1 - goal.light) / max(1 - base.light, 0.01) : tone.light * goal.light / max(base.light, 0.01)
        return tone.hex
    }

    var hue = 0.0, saturation = 0.0, light = 0.0

    init?(_ hex: String) {
        guard let v = Int(hex.dropFirst().prefix(6), radix: 16), hex.count >= 7 else { return nil }
        let c = [v >> 16, v >> 8 & 255, v & 255].map { Double($0) / 255 }, high = c.max()!, low = c.min()!, d = high - low
        light = (high + low) / 2
        guard d > 0 else { return }
        saturation = d / (1 - abs(2 * light - 1))
        hue = high == c[0] ? (c[1] - c[2]) / d : high == c[1] ? (c[2] - c[0]) / d + 2 : (c[0] - c[1]) / d + 4
        if hue < 0 { hue += 6 }
    }

    var hex: String {
        let c = (1 - abs(2 * light - 1)) * saturation, x = c * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1)), m = light - c / 2
        let rgb = [[c, x, 0], [x, c, 0], [0, c, x], [0, x, c], [x, 0, c], [c, 0, x]][min(Int(hue), 5)]
        return "#" + rgb.map { hexText(Int((min(max($0 + m, 0), 1) * 255).rounded()), 2) }.joined()
    }
}

private extension [Double] {
    var minMax: (Double, Double)? { isEmpty ? nil : (self.min()!, self.max()!) }
}

private extension Figure.Shape {
    /// 换成 path；箭头变成一条线加一个三角形
    var outlines: [Figure.Shape] {
        func trace(_ steps: [(Character, [[Double]])]) -> String { var t = FigureTrace(""); t.steps = steps.map { ($0.0, $0.1) }; return t.text }
        func lines(_ p: [[Double]], closed: Bool) -> String { trace(p.enumerated().map { ($0 == 0 ? "M" : "L", [$1]) } + (closed ? [("Z", [])] : [])) }
        func oval(_ c: [Double], _ rx: Double, _ ry: Double) -> String {
            let k = 0.5523
            func at(_ x: Double, _ y: Double) -> [Double] { [c[0] + x * rx, c[1] + y * ry] }
            return trace([("M", [at(1, 0)]), ("C", [at(1, k), at(k, 1), at(0, 1)]), ("C", [at(-k, 1), at(-1, k), at(-1, 0)]), ("C", [at(-1, -k), at(-k, -1), at(0, -1)]), ("C", [at(k, -1), at(1, -k), at(1, 0)]), ("Z", [])])
        }
        var out = self
        (out.kind, out.points, out.radius, out.group, out.startsWithArrow) = (.path, [], nil, nil, nil)
        switch kind {
        case .path: break
        case .line: out.path = lines(points, closed: false)
        case .polygon: out.path = lines(points, closed: true)
        case .rect where points.count == 2: out.path = lines([points[0], [points[1][0], points[0][1]], points[1], [points[0][0], points[1][1]]], closed: true)
        case .ellipse where points.count == 2: out.path = oval([(points[0][0] + points[1][0]) / 2, (points[0][1] + points[1][1]) / 2], abs(points[1][0] - points[0][0]) / 2, abs(points[1][1] - points[0][1]) / 2)
        case .circle where !points.isEmpty: out.path = oval(points[0], radius ?? 10, radius ?? 10)
        case .quad where points.count == 3:
            let (a, b, c) = (points[0], points[1], points[2])
            func mix(_ p: [Double]) -> [Double] { [p[0] / 3 + b[0] * 2 / 3, p[1] / 3 + b[1] * 2 / 3] }
            out.path = trace([("M", [a]), ("C", [mix(a), mix(c), c])])
        case .arrow where points.count >= 2:
            // 箭头的大小和画板上的一样
            let w = width ?? 0.8
            var body = points, heads: [Figure.Shape] = []
            func head(_ tip: Int, _ from: Int) {
                let e = points[tip], s = points[from], length = max(hypot(e[0] - s[0], e[1] - s[1]), 0.01), u = [(s[0] - e[0]) / length, (s[1] - e[1]) / length]
                func at(_ back: Double, _ side: Double) -> [Double] { [e[0] + (u[0] * back - u[1] * side) * w, e[1] + (u[1] * back + u[0] * side) * w] }
                heads.append(.init(kind: .path, path: lines([e, at(16, 4), at(12, 0), at(16, -4)], closed: true), width: 0, fill: color ?? "#1A1A1A"))
                body[tip] = at(11.5, 0)
            }
            head(points.count - 1, points.count - 2)
            if startsWithArrow == true { head(0, 1) }
            out.path = lines(body, closed: false)
            return [out] + heads
        default: return []
        }
        return [out]
    }
}

public extension ParagraphStyle {
    /// 选用或去掉装饰。装饰带着的颜色和字体一起换上，它没指定的不动
    mutating func setOrnament(_ new: Ornament?) {
        ornament = new
        numberColor = new?.numberFont?.color
        guard let new else { return }
        numberFormat.align = .center
        if let font = new.numberFont, font.cjkFont != nil || font.latinFont != nil || font.bold != nil || font.italic != nil {
            var own = font
            (own.color, own.size) = (nil, nil)
            numberFont = own
        }
        guard let font = new.textFont else { return }
        color = font.color ?? color
        (cjkFont, latinFont) = (font.cjkFont ?? cjkFont, font.latinFont ?? latinFont)
        (bold, italic) = (font.bold ?? bold, font.italic ?? italic)
    }

    /// 改装饰本身，例如换色。编号后来单独改过的颜色算在装饰里
    mutating func changeOrnament(_ change: (inout Ornament) -> Void) {
        guard var new = ornament else { return }
        if new.numberFont == nil { new.numberFont = TextFormat() }
        new.numberFont?.color = numberColor ?? color
        change(&new)
        ornament = new
        numberColor = new.numberFont?.color
    }
}

public extension Document {
    /// 给段落换装饰。没有编号的段落变成带标签的，这样装饰才有地方放；去掉时空标签一起去掉。
    mutating func setOrnament(_ new: Ornament?, in scope: StyleScope, from range: ClosedRange<Int>) {
        let places = targets(of: scope, from: range)
        func item(_ old: ItemKind, _ style: ParagraphStyle) -> ItemKind {
            new != nil && old == .none ? .label : new == nil && old == .label && style.numberFormat.prefix.isEmpty ? .none : old
        }
        // 先记下来，改完外观再改类型，免得同类段落对不上
        let items = places.map { item(paragraphs[$0].item, paragraphs[$0].style) }
        let features = Set(places.filter { paragraphs[$0].kind.isTitleLike }.map { paragraphs[$0].feature })
        let plain = Set(places.filter { paragraphs[$0].item == .none }.map { paragraphs[$0].id })
        changeStyle(in: scope, from: range) { $0.setOrnament(new) }
        for (i, item) in zip(places, items) {
            paragraphs[i].item = item
            if new != nil, plain.contains(paragraphs[i].id) { (paragraphs[i].style.numberFormat.prefix, paragraphs[i].style.numberFormat.suffix) = ("", "") }
        }
        guard scope == .similar || scope == .role else { return }
        for i in styles.definitions.indices where features.contains(where: { $0.isSimilar(to: styles.definitions[i].feature) }) {
            styles.definitions[i].feature.item = item(styles.definitions[i].feature.item, styles.definitions[i].style)
        }
    }
}
