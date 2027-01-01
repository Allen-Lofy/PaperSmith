import CoreBase

/// 公式的样子：各种小字的大小、间距、积分号和根号的外形、括号怎么对齐、每一类字符用什么字体。整份文档一套，相当于 EE 的“文字样式”窗口。
/// 大小都是所在行字号的百分之几，两个数分别用在最外层和已经缩小过的地方（上标的上标）
public struct MathLook: Codable, Hashable, Sendable {
    public struct Pair: Codable, Hashable, Sendable {
        public var first: Int, second: Int
        public init(_ first: Int, _ second: Int) { (self.first, self.second) = (first, second) }
        public init(from decoder: Decoder) throws { var c = try decoder.unkeyedContainer(); (first, second) = (try c.decode(Int.self), try c.decode(Int.self)) }
        public func encode(to encoder: Encoder) throws { var c = encoder.unkeyedContainer(); try c.encode(first); try c.encode(second) }
    }
    /// 积分号；求和、求积、集合等大符号；根号的次数；上下标和求和的上下限；积分、极限的上下限；小号分式和箭头上的字
    public var integral = Pair(230, 200), sum = Pair(150, 150), root = Pair(60, 75), script = Pair(60, 75), limit = Pair(60, 75), small = Pair(80, 90)
    /// 带字箭头最短多长
    public var arrow = 200
    /// 矩阵左右、上下两个元素之间的空
    public var matrixColumn = 100, matrixRow = 50

    public var uprightIntegral = false
    /// 根号的次数放在根号的小勾上，而不是和里面的内容一样高
    public var lowRootIndex = false
    /// 字母上的箭头、横线不论字母高矮都画在同一高度
    public var levelMarks = false

    /// 处在这些地方的分式自动用小号
    public enum Place: String, Codable, CaseIterable, Sendable { case fraction, rows, root, blank }
    public var shrinks: Set<Place> = []
    /// 分数线上下的空略小而且一样大；关掉时分母离得远一些
    public var compactFraction = true

    /// 里面的内容在分数线上下高矮不同时，括号怎么画
    public enum Fit: Int, Codable, CaseIterable, Sendable {
        /// 上下对称，按高的一边
        case even
        /// 贴着内容，可以一边长一边短
        case snug
        /// 上下对称，按矮的一边，高的一边露在外面
        case short
        /// 上下对称，内容挪到中间
        case centered
    }
    /// 方括号和竖线；圆括号；尖括号；花括号
    public enum Fence: String, Codable, CaseIterable, Sendable { case square, round, angle, curly }
    public var fits: [Fit] = [.snug, .snug, .short, .snug]
    /// 上下相差不超过这么多（字号的百分之几）时，都画成对称的
    public var tolerance = 20

    /// 每一类字符另外指定的字体，没写的跟着段落的数学字体
    public enum Letters: String, Codable, CaseIterable, Sendable { case variable, number, function, smallGreek, capitalGreek, vector }
    public struct Face: Codable, Hashable, Sendable {
        public var font: String?, bold: Bool?, italic: Bool?
        public init(font: String? = nil, bold: Bool? = nil, italic: Bool? = nil) { (self.font, self.bold, self.italic) = (font, bold, italic) }
        public var isEmpty: Bool { font == nil && bold == nil && italic == nil }
    }
    public var faces: [Letters: Face] = [:]
    /// 整份文档的数学字体，段落自己指定了的除外。nil 是和 EE 一样的那种，打开 .wsd 时就是它；.wsd 里没有地方记
    public var family: String?

    public init() {}

    public func fit(_ fence: Fence) -> Fit { fits[Fence.allCases.firstIndex(of: fence)!] }
    public mutating func setFit(_ fence: Fence, _ fit: Fit) { fits[Fence.allCases.firstIndex(of: fence)!] = fit }
    public mutating func setFace(_ letters: Letters, _ change: (inout Face) -> Void) {
        var face = faces[letters] ?? Face()
        change(&face)
        faces[letters] = face.isEmpty ? nil : face
    }

    // MARK: 存盘。只写和默认不同的，少写的按默认

    private enum CodingKeys: String, CodingKey {
        case integral, sum, root, script, limit, small, arrow, matrixColumn, matrixRow, uprightIntegral, lowRootIndex, levelMarks, shrinks, compactFraction, fits, tolerance, faces, family
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { if let new = try c.decodeIfPresent(T.self, forKey: key) { value = new } }
        try read(.integral, &integral); try read(.sum, &sum); try read(.root, &root); try read(.script, &script); try read(.limit, &limit); try read(.small, &small)
        try read(.arrow, &arrow); try read(.matrixColumn, &matrixColumn); try read(.matrixRow, &matrixRow)
        try read(.uprightIntegral, &uprightIntegral); try read(.lowRootIndex, &lowRootIndex); try read(.levelMarks, &levelMarks)
        try read(.shrinks, &shrinks); try read(.compactFraction, &compactFraction); try read(.tolerance, &tolerance)
        if let new = try c.decodeIfPresent([Fit].self, forKey: .fits), new.count == fits.count { fits = new }
        if let new = try c.decodeIfPresent([String: Face].self, forKey: .faces) { for (key, face) in new { if let letters = Letters(rawValue: key), !face.isEmpty { faces[letters] = face } } }
        family = try c.decodeIfPresent(String.self, forKey: .family)
        self = clamped
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let plain = MathLook()
        func write<T: Encodable & Equatable>(_ key: CodingKeys, _ value: T, _ old: T) throws { if value != old { try c.encode(value, forKey: key) } }
        try write(.integral, integral, plain.integral); try write(.sum, sum, plain.sum); try write(.root, root, plain.root)
        try write(.script, script, plain.script); try write(.limit, limit, plain.limit); try write(.small, small, plain.small)
        try write(.arrow, arrow, plain.arrow); try write(.matrixColumn, matrixColumn, plain.matrixColumn); try write(.matrixRow, matrixRow, plain.matrixRow)
        try write(.uprightIntegral, uprightIntegral, false); try write(.lowRootIndex, lowRootIndex, false); try write(.levelMarks, levelMarks, false)
        try write(.shrinks, Place.allCases.filter(shrinks.contains), []); try write(.compactFraction, compactFraction, true)
        try write(.fits, fits, plain.fits); try write(.tolerance, tolerance, plain.tolerance)
        try write(.faces, Dictionary(uniqueKeysWithValues: faces.map { ($0.key.rawValue, $0.value) }), [:])
        try write(.family, family, nil)
    }

    public static let bigRange = 50...400, smallRange = 30...100, arrowRange = 0...1000, matrixRange = 0...500, toleranceRange = 0...100
    /// 每一项都限制在能排的范围内，文件坏了也不会排出天大的字
    var clamped: MathLook {
        var out = self
        func fix(_ p: Pair, _ r: ClosedRange<Int>) -> Pair { Pair(min(max(p.first, r.lowerBound), r.upperBound), min(max(p.second, r.lowerBound), r.upperBound)) }
        func fix(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(max(v, r.lowerBound), r.upperBound) }
        (out.integral, out.sum) = (fix(integral, Self.bigRange), fix(sum, Self.bigRange))
        (out.root, out.script, out.limit, out.small) = (fix(root, Self.smallRange), fix(script, Self.smallRange), fix(limit, Self.smallRange), fix(small, Self.smallRange))
        (out.arrow, out.matrixColumn, out.matrixRow, out.tolerance) = (fix(arrow, Self.arrowRange), fix(matrixColumn, Self.matrixRange), fix(matrixRow, Self.matrixRange), fix(tolerance, Self.toleranceRange))
        return out
    }
}

/// 在 .wsd 里：18 个百分比、4 字节选项位、2 字节容差，连着放
extension MathLook {
    static let wsdLength = 18 * 2 + 4 + 2
    /// 选项位里归这里管的几位，其余的照抄
    private static let known: UInt32 = 0xffff

    init(scales: [UInt16], flags: UInt32, tolerance: UInt16) {
        let n = scales.map(Int.init), plain = MathLook()
        // 超出范围的不信，用默认的
        func pair(_ i: Int, _ range: ClosedRange<Int>, _ old: Pair) -> Pair { Pair(range.contains(n[i]) ? n[i] : old.first, range.contains(n[i + 10]) ? n[i + 10] : old.second) }
        (integral, sum) = (pair(0, Self.bigRange, plain.integral), pair(1, Self.bigRange, plain.sum))
        (root, script, limit, small) = (pair(2, Self.smallRange, plain.root), pair(3, Self.smallRange, plain.script), pair(4, Self.smallRange, plain.limit), pair(5, Self.smallRange, plain.small))
        if Self.arrowRange.contains(n[7]) { arrow = n[7] }
        if Self.matrixRange.contains(n[8]) { matrixColumn = n[8] }
        if Self.matrixRange.contains(n[9]) { matrixRow = n[9] }
        for i in 0..<4 { fits[i] = Fit(rawValue: Int(flags >> UInt32(i * 2) & 3))! }
        (uprightIntegral, levelMarks, lowRootIndex) = (flags & 0x100 == 0, flags & 0x200 != 0, flags & 0x400 == 0)
        for (place, bit) in Self.places where flags & bit != 0 { shrinks.insert(place) }
        compactFraction = flags & 0x8000 == 0
        if Self.toleranceRange.contains(Int(tolerance)) { self.tolerance = Int(tolerance) }
    }
    private static let places: [(Place, UInt32)] = [(.fraction, 0x800), (.rows, 0x1000), (.root, 0x2000), (.blank, 0x4000)]

    var flags: UInt32 {
        var out: UInt32 = 0
        for (i, fit) in fits.enumerated() { out |= UInt32(fit.rawValue) << UInt32(i * 2) }
        if !uprightIntegral { out |= 0x100 }
        if levelMarks { out |= 0x200 }
        if !lowRootIndex { out |= 0x400 }
        for (place, bit) in Self.places where shrinks.contains(place) { out |= bit }
        return compactFraction ? out : out | 0x8000
    }

    /// 用来比较的全部数字
    var scales: [Int] { [integral, sum, root, script, limit, small].flatMap { [$0.first, $0.second] } + [arrow, matrixColumn, matrixRow, tolerance] }

    /// 改过的样子写回原来那一段；没改的百分比和不认识的位照抄
    func wsd(over old: [UInt8], was: MathLook) -> [UInt8] {
        var out = old
        func put(_ v: Int, _ at: Int) { (out[at], out[at + 1]) = (UInt8(v & 0xff), UInt8(v >> 8 & 0xff)) }
        for (i, new, old) in [(0, integral, was.integral), (1, sum, was.sum), (2, root, was.root), (3, script, was.script), (4, limit, was.limit), (5, small, was.small)] {
            if new.first != old.first { put(new.first, i * 2) }
            if new.second != old.second { put(new.second, (i + 10) * 2) }
        }
        for (i, new, old) in [(7, arrow, was.arrow), (8, matrixColumn, was.matrixColumn), (9, matrixRow, was.matrixRow)] where new != old { put(new, i * 2) }
        for i in 0..<4 { out[36 + i] = out[36 + i] & ~UInt8(Self.known >> UInt32(i * 8) & 0xff) | UInt8(flags >> UInt32(i * 8) & 0xff) }
        if tolerance != was.tolerance { put(tolerance, 40) }
        return out
    }
}
