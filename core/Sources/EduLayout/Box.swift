import CoreBase
import EduCore

/// 墨色。数学文字在屏幕上可以换成辅助色，输出时始终用实际颜色。
public struct Ink: Hashable {
    public var hex: String
    public var isMath = false
    public init(_ hex: String, isMath: Bool = false) { self.hex = hex; self.isMath = isMath }
}

enum Op {
    case glyphs(TextLine, CGPoint, Ink)
    case rule(CGRect, Ink)
    case stroke(DrawPath, CGFloat, Ink, dashed: Bool, cap: LineCap = .round, pattern: [CGFloat] = [])
    case slot(CGRect)
    /// 编辑标记，只在屏幕上画
    case mark(TextLine, CGPoint)
    /// 填色；isHatch 时画斜线
    case fill(DrawPath, Ink, isHatch: Bool)
    /// 渐变、半透明或带底色的图案
    case shade(DrawPath, Shade)
    case image(Picture, CGRect)
    case pdf(Metafile, CGRect, [Double]?)
    /// 本软件不能显示的内容的提示，只在屏幕上画
    case hint(TextLine, CGPoint)
    /// 一幅配图占的地方，不画出来，编辑时用
    case figure(String, CGRect)
    /// 从这里到对应的 pieceEnd 是能单独出现的一块，不画出来，播放时用
    case piece(PlayRule.Piece, CGRect), pieceEnd
    /// 整体缩放或倾斜后放在某一点
    case placed([Op], CGAffineTransform)

    func moved(_ dx: CGFloat, _ dy: CGFloat) -> Op {
        switch self {
        case .glyphs(let l, let p, let ink): return .glyphs(l, CGPoint(x: p.x + dx, y: p.y + dy), ink)
        case .rule(let r, let ink): return .rule(r.offsetBy(dx: dx, dy: dy), ink)
        case .stroke(let path, let w, let ink, let dashed, let cap, let pattern):
            return .stroke(path.transformed(CGAffineTransform(translationX: dx, y: dy)), w, ink, dashed: dashed, cap: cap, pattern: pattern)
        case .slot(let r): return .slot(r.offsetBy(dx: dx, dy: dy))
        case .mark(let l, let p): return .mark(l, CGPoint(x: p.x + dx, y: p.y + dy))
        case .fill(let path, let ink, let isHatch):
            return .fill(path.transformed(CGAffineTransform(translationX: dx, y: dy)), ink, isHatch: isHatch)
        case .shade(let path, let shade):
            var shade = shade
            shade.phase = CGPoint(x: shade.phase.x + dx, y: shade.phase.y + dy)
            return .shade(path.transformed(CGAffineTransform(translationX: dx, y: dy)), shade)
        case .pdf(let image, let r, let crop): return .pdf(image, r.offsetBy(dx: dx, dy: dy), crop)
        case .image(let image, let r): return .image(image, r.offsetBy(dx: dx, dy: dy))
        case .hint(let l, let p): return .hint(l, CGPoint(x: p.x + dx, y: p.y + dy))
        case .figure(let name, let r): return .figure(name, r.offsetBy(dx: dx, dy: dy))
        case .piece(let kind, let r): return .piece(kind, r.offsetBy(dx: dx, dy: dy))
        case .pieceEnd: return self
        case .placed(let ops, let t): return .placed(ops, t.concatenating(CGAffineTransform(translationX: dx, y: dy)))
        }
    }
}

struct Shade {
    /// 图案的线色，或者纯色
    var fill: String
    var gradient: Figure.Shape.Gradient?
    var pattern: Figure.Shape.Pattern?
    var back: String?
    var spacing: CGFloat = 4
    /// 图案从哪一点铺起
    var phase = CGPoint.zero
    var opacity: CGFloat = 1
}

/// 光标可以停的位置。排版时在盒子内坐标，排完后是页面坐标。
public struct Spot {
    public var path: [CaretStep] = []
    public var offset: Int
    public var x: CGFloat
    public var top: CGFloat
    public var bottom: CGFloat
    /// 自动折行的行尾，与下一行开头是同一个位置
    public var isLineEnd = false

    func moved(_ dx: CGFloat, _ dy: CGFloat) -> Spot {
        var s = self
        s.x += dx; s.top += dy; s.bottom += dy
        return s
    }
    func lowered(to y: CGFloat) -> Spot { moved(0, y - bottom) }
}

/// 表格在一行里占的一格。path 指到格里的某一段时少最后一步的段落号，所以记第一段到最后一段的槽号。
struct Zone {
    var frame: CGRect
    /// 表格自己所在的位置
    var path: [CaretStep]
    var offset: Int
    var slots: Range<Int>

    func contains(_ path: [CaretStep]) -> Bool {
        path.count > self.path.count && Array(path.prefix(self.path.count)) == self.path
            && path[self.path.count].offset == offset && slots.contains(path[self.path.count].slot)
    }
    func moved(_ dx: CGFloat, _ dy: CGFloat) -> Zone { var z = self; z.frame = frame.offsetBy(dx: dx, dy: dy); return z }
}

struct TableRow {
    /// 整行的高度，写在这一行的第一截上；后面几截为 0
    var height: CGFloat
    /// 这一截挪到新的一页时，先画在它上面的表头
    var header: (height: CGFloat, ops: [Op])?
}

/// EE 把每种字体都当成一个字高，只是基线高低不同（九种字体对照过）。
/// 记一行里基线最高和最低的字体，数值为字高的中线到基线的距离，以字高为单位；高低不同的字体混在一行时，行会略高
struct Rise: Equatable {
    var high: CGFloat, low: CGFloat
    init(_ value: CGFloat) { (high, low) = (value, value) }
    /// 宋体、黑体、楷体、仿宋
    static let standard = Rise(0.374)
    /// 公式字体
    static let math = Rise(0.32)
    /// Arial 等西文字体
    static let latin = Rise(0.305)
    static let times = Rise(0.3)
    /// 微软雅黑
    static let yahei = Rise(0.3095)
    var ascent: CGFloat { 0.5 + high }
    var descent: CGFloat { 0.5 - low }

    static func union(_ a: Rise?, _ b: Rise?) -> Rise? {
        guard var out = a, let b else { return a ?? b }
        (out.high, out.low) = (max(out.high, b.high), min(out.low, b.low))
        return out
    }
}

/// EE 用 1/400 毫米的整数算行高，每一步都舍去零头。一行只差一两个单位，但一页几十行加起来会让末行挪页
enum EEUnit {
    static let points: CGFloat = 72 / 25.4 / 400
    static func floor(_ length: CGFloat) -> CGFloat { (length / points + 0.0001).rounded(.down) * points }
    /// 字号换成整数单位，系数和 EE 一样是 1.41111111，所以 9 磅得 1269 而不是 1270
    static func fontHeight(_ size: CGFloat) -> CGFloat { (size * 100 * 1.41111111).rounded(.down) * points }
}

/// 排版盒子。原点在基线左端，y 向下。
struct Box {
    var width: CGFloat = 0
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var ops: [Op] = []
    var spots: [Spot] = []
    /// 编号花边的总宽，可以比 width 大
    var outline: CGFloat = 0
    /// 花边撑满整行时标题往右挪了多少，算制表位时要减掉
    var tabDrift: CGFloat = 0
    /// 里面各种字体的基线高低，行高由它定；没有文字时为 nil
    var rise: Rise?
    /// 段落第一行有编号时，编号和它后面第一段同样的字合起来的高低；这一行其余的字记在 rise 里
    var lead: Rise?
    /// 一行有几个选项时，选项字母合成的高低。它按行距或最小行高补足、取整到格以后才和文字比
    var letterRise: Rise?
    /// 后面的上下标按多高的主体来放。只有括号和根号有；分式、向量后面的上下标不跟着抬高
    var grip: (ascent: CGFloat, descent: CGFloat)?
    /// 同一段里往上一行的空白里收多少，见 tuck(under:in:)
    var tucked: CGFloat = 0
    /// 花边在基线上下占的高度
    var label: (ascent: CGFloat, descent: CGFloat)?
    /// 表格的一行，或一行中可以分到两页的一截
    var tableRow: TableRow?
    /// 段中插表且后面还有文字时，EE 从这一行的自然高度起排表格。
    var anchorsInlineTable = false
    /// 和正文错开放的图，位置相对本行左上角
    var floats: [Float] = []
    struct Float {
        var ops: [Op], origin: CGPoint, height: CGFloat
        /// 绕排时占的地方，nil 为不绕排
        var area: Obstacles.Area?
        /// 同一段内浮动图的出现次序，用于负向 dy/上推回退重排时去重
        var occurrence: Int = 0
    }
    /// 单元格占的范围，用来把鼠标和上下键限制在一格里
    var zones: [Zone] = []
    var height: CGFloat { ascent + descent }

    /// 在这种段落里占的行高，以及行顶到文字基线的距离。规则由 EE 的画面量得：
    /// 行距平分在上下两边；紧凑排列时，高出文字的公式先占用这部分行距，最小行高也是这样。编号花边自己够高时不再另加行距。
    func placement(in style: ParagraphStyle) -> (height: CGFloat, baseline: CGFloat) {
        let place = fullPlacement(in: style)
        return (place.height, place.baseline)
    }

    /// blank 是文字下面多出来的空白，在页底可以不算（只要求这一行自己的内容不超出栏底）
    func fullPlacement(in style: ParagraphStyle) -> (height: CGFloat, baseline: CGFloat, blank: CGFloat) {
        if tableRow != nil { return (height, ascent, 0) }
        let m = metrics(in: style), above = max(m.row.above, m.least.above), below = max(m.row.below, m.least.below)
        // 能不能放下只看这一行自己的下半，往下推进则取它和最小行高里较大的
        let blank = style.firstRowRise.map { above + below - CGFloat($0) - m.row.below } ?? max(0, below - m.row.below)
        if anchorsInlineTable {
            // 段中表格前面有文字时，表格从那行文字的底边开始放
            return (m.row.above + m.row.below, above, 0)
        }
        return (above + below - tucked, above - tucked, blank)
    }

    /// 同一段里相邻的两行，EE 先把上一行的下半和这一行的上半加起来，再和文字行距、最小行高比（在 EE 里量过：紧凑、不紧凑，有没有最小行高都是这样）。
    /// 段与段之间、换页以后是上下各自比，所以这里只记要往上收多少。
    mutating func tuck(under previous: Box?, in style: ParagraphStyle) {
        guard let previous, tableRow == nil, previous.tableRow == nil, !anchorsInlineTable, !previous.anchorsInlineTable else { return tucked = 0 }
        let a = previous.metrics(in: style), b = metrics(in: style)
        tucked = max(a.row.below, a.least.below) + max(b.row.above, b.least.above) - max(a.row.below + b.row.above, a.least.below + b.least.above)
    }

    /// row 是这一行自己的内容占的高低，least 是文字行距、最小行高和花边要求的
    private func metrics(in style: ParagraphStyle) -> (row: (above: CGFloat, below: CGFloat), least: (above: CGFloat, below: CGFloat)) {
        let size = CGFloat(style.size), whole = EEUnit.fontHeight(size), slack = size - whole
        // 12 种字号和 EE 的行高比过，相差不到一个单位（audit/ee-fill 的 sizes）
        let half = EEUnit.floor(whole * CGFloat(style.lineSpacing - 1) / 2)
        // 上半、下半各自向下对齐到 64 单位（0.16 毫米）
        // 汉字偏上 0.374 个字，公式字体偏上 0.32 个字，同一行里上下各取较大的（六种字号、两百多个行高都符合）
        let step: CGFloat = 0.16 * 72 / 25.4, rise = rise ?? .standard, upper = size * rise.high, lower = size * rise.low
        func halves(_ height: CGFloat, _ upper: CGFloat = upper, _ lower: CGFloat = lower) -> (CGFloat, CGFloat) {
            (((height / 2 + upper) / step + 0.001).rounded(.down) * step, ((height / 2 - lower) / step + 0.001).rounded(.down) * step)
        }
        // 不紧凑时上下各加半个行距，紧凑时保持字形自己的高度
        let row = style.isCompact ? (above: ascent, below: descent - slack) : (above: ascent + half, below: descent - slack + half)
        var (above, below) = style.isCompact ? halves(size * CGFloat(style.lineSpacing)) : (-.infinity, -.infinity)
        if label != nil || lead != nil {
            let isPlain = label == nil, first = lead ?? .standard, label = label ?? (0, 0), top = size / 2 + size * first.high, bottom = size / 2 - size * first.low
            // EE 用 1/400 毫米的整数算，正好落在格子边上时差一点点；普通编号的容差按 23 种行高量得
            let slip = isPlain ? 0.01 : 0.001
            // 编号和它后面第一段字合成一组（有装饰时先减去编号那一行的行距，取较高的），按行距、最小行高的倍数或固定的最小行高补足，上下平分，最后按格取整。
            // 没有最小行高、也不是紧凑行距时，文字自己的上下加上补的部分不取整，和取整后的比，取较高的。装饰的高度 EE 是一段段取整后加起来的，所以略小 0.02 磅（五种字号量得，见 audit/ee-symbols）
            let a = max(label.ascent - half - 0.02, top), b = max(label.descent - half, bottom), whole = a + b
            let spare = (max(whole * max(CGFloat(style.lineSpacing), CGFloat(style.minimumSpacing ?? 0)), CGFloat(style.minimumHeight)) - whole) / 2
            let isRounded = style.isCompact || style.minimumHeight > 0 || style.minimumSpacing != nil
            let raised = max(((a + spare) / step + slip).rounded(.down) * step, isRounded ? -.infinity : top + spare)
            let lowered = max(((b + spare) / step + slip).rounded(.down) * step, isRounded || isPlain ? -.infinity : bottom + spare)
            // 这一行其余的字照常各自比
            if self.rise == nil { return (row, (raised, lowered)) }
            (above, below) = (max(above, raised), max(below, lowered))
        }
        // 最小行高
        let least = max(CGFloat(style.minimumHeight), size * CGFloat(style.minimumSpacing ?? 0))
        if let letterRise {
            let (a, b) = halves(max(size * CGFloat(style.lineSpacing), least), size * letterRise.high, size * letterRise.low)
            (above, below) = (max(above, a), max(below, b))
        }
        let (a, b) = halves(least)
        return (row, (max(above, a), max(below, b)))
    }

    func height(in style: ParagraphStyle) -> CGFloat { placement(in: style).height }

    /// 标成播放时能单独出现的一块
    mutating func mark(_ kind: PlayRule.Piece, _ frame: CGRect? = nil) {
        if !ops.isEmpty { ops = [.piece(kind, frame ?? CGRect(x: 0, y: -ascent, width: width, height: height))] + ops + [.pieceEnd] }
    }

    mutating func add(_ other: Box, x: CGFloat, y: CGFloat = 0) {
        ops += other.ops.map { $0.moved(x, y) }
        spots += other.spots.map { $0.moved(x, y) }
        if !other.zones.isEmpty { zones += other.zones.map { $0.moved(x, y) } }
        width = max(width, x + other.width)
        rise = Rise.union(rise, other.rise)
        letterRise = Rise.union(letterRise, other.letterRise)
        ascent = max(ascent, other.ascent - y)
        descent = max(descent, other.descent + y)
    }

    /// 作为公式的一个槽放进外层时，给里面的光标位置加上这一步。
    func nested(_ offset: Int, _ slot: Int) -> Box {
        var box = self
        for i in box.spots.indices { box.spots[i].path.insert(CaretStep(offset: offset, slot: slot), at: 0) }
        for i in box.zones.indices { box.zones[i].path.insert(CaretStep(offset: offset, slot: slot), at: 0) }
        return box
    }

    /// 只画出来，不影响行高
    func withoutHeight() -> Box { var box = self; (box.ascent, box.descent, box.rise) = (0, 0, nil); return box }

    /// 编号、选项字母等不可编辑的内容不放光标。
    func withoutSpots() -> Box { var box = self; box.spots = []; box.zones = []; return box }
}
