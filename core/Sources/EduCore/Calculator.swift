import CoreBase
public enum CalculationError: LocalizedError, Equatable {
    case empty, unknown(String), unfinished, undefined, reference(String), cycle

    public var errorDescription: String? {
        switch self {
        case .empty: "没有可以计算的内容"
        case .unknown(let s): "“\(s)”不能计算"
        case .unfinished: "式子没有写完整"
        case .undefined: "这个式子没有意义，例如除数是 0"
        case .reference(let s): "表格里没有 \(s)"
        case .cycle: "公式绕回了自己"
        }
    }
}

/// 计算结果。能写成分数时同时记着分子分母，结果不丢精度；不能时记着算式，化简根式用。
public struct Quantity: Hashable, Sendable {
    public var number: Double
    public private(set) var ratio: Ratio?
    public struct Ratio: Hashable, Sendable { public var top: Int, bottom: Int }
    /// 不是分数时怎么算来的，每一步都加括号，如 (2*root(2,3))
    private var steps: String?
    /// 算式，写法是 GeoSketch 内核认得的
    public var expression: String? { ratio.map { $0.bottom == 1 ? "(\($0.top))" : "(\($0.top)/\($0.bottom))" } ?? steps }

    /// 记下这个数是怎么来的；有一项不知道来历时就不记
    func from(_ parts: Quantity..., write: ([String]) -> String) -> Quantity {
        let known = parts.compactMap(\.expression)
        var out = self
        if ratio == nil, known.count == parts.count { out.steps = write(known) }
        return out
    }
    static let pi = Quantity(.pi).from { _ in "π" }, e = Quantity(M_E).from { _ in "e" }

    public init(_ number: Double) {
        self.number = number
        if number == number.rounded(), abs(number) < 1e15 { ratio = .init(top: Int(number), bottom: 1) }
    }

    init?(top: (Int, Bool), bottom: (Int, Bool)) {
        guard !top.1, !bottom.1, bottom.0 != 0, top.0 != .min, bottom.0 != .min else { return nil }
        var (a, b) = (abs(top.0), abs(bottom.0))
        while b != 0 { (a, b) = (b, a % b) }
        let sign = bottom.0 < 0 ? -1 : 1
        ratio = .init(top: top.0 / max(a, 1) * sign, bottom: abs(bottom.0) / max(a, 1))
        number = Double(ratio!.top) / Double(ratio!.bottom)
    }

    /// 三角函数、对数算出来的整数和一半，去掉浮点误差
    static func snapped(_ x: Double) -> Quantity {
        let twice = (x * 2).rounded()
        return abs(x * 2 - twice) < 1e-12 && abs(twice) < 1e15 ? Quantity(top: (Int(twice), false), bottom: (2, false))! : Quantity(x)
    }

    private static func pair(_ a: Quantity, _ b: Quantity, _ sign: String, _ exact: (Ratio, Ratio) -> Quantity?, _ rough: (Double, Double) -> Double) -> Quantity {
        if let u = a.ratio, let v = b.ratio, let value = exact(u, v) { return value }
        return Quantity(rough(a.number, b.number)).from(a, b) { "(\($0[0])\(sign)\($0[1]))" }
    }
    private static func times(_ a: Int, _ b: Int) -> (Int, Bool) { let r = a.multipliedReportingOverflow(by: b); return (r.partialValue, r.overflow) }
    private static func plus(_ a: (Int, Bool), _ b: (Int, Bool)) -> (Int, Bool) { let r = a.0.addingReportingOverflow(b.0); return (r.partialValue, r.overflow || a.1 || b.1) }

    static func + (a: Quantity, b: Quantity) -> Quantity { pair(a, b, "+", { Quantity(top: plus(times($0.top, $1.bottom), times($1.top, $0.bottom)), bottom: times($0.bottom, $1.bottom)) }, +) }
    static func - (a: Quantity, b: Quantity) -> Quantity { a + -b }
    static func * (a: Quantity, b: Quantity) -> Quantity { pair(a, b, "*", { Quantity(top: times($0.top, $1.top), bottom: times($0.bottom, $1.bottom)) }, *) }
    static func / (a: Quantity, b: Quantity) -> Quantity { pair(a, b, "/", { Quantity(top: times($0.top, $1.bottom), bottom: times($0.bottom, $1.top)) }, /) }
    static prefix func - (a: Quantity) -> Quantity { a * Quantity(-1) }

    func power(_ e: Quantity) -> Quantity {
        if let n = e.ratio, n.bottom == 1, abs(n.top) <= 64, ratio != nil {
            var out = Quantity(1)
            for _ in 0..<abs(n.top) { out = out * self }
            return n.top < 0 ? Quantity(1) / out : out
        }
        func write(_ s: [String]) -> String { "(\(s[0])^\(s[1]))" }
        // 负数的奇次方根
        if number < 0, let r = e.ratio, r.bottom % 2 == 1 { return Quantity.snapped((r.top % 2 == 0 ? 1 : -1) * pow(-number, e.number)).from(self, e, write: write) }
        return Quantity.snapped(pow(number, e.number)).from(self, e, write: write)
    }

    /// 写成小数，最多 digits 位，多余的 0 去掉。
    public func decimal(digits: Int) -> String {
        let scale = pow(10, Double(digits)), value = (number * scale).rounded() / scale
        var text = fixedText(value == 0 ? 0 : value, digits)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    /// 这么多位小数是不是正好写完
    public func isExact(digits: Int) -> Bool { abs((Double(decimal(digits: digits)) ?? 0) - number) <= abs(number) * 1e-14 }
}

/// 算一行式子。单元格怎么取值由外面给，这里只管运算。
struct Calculator {
    /// 单元格的地址，列和行都从 0 起
    struct Cell: Hashable { var column: Int, row: Int }
    /// 一个格的数；不是数时为 nil
    typealias Lookup = (Cell) throws -> Quantity?
    /// 一片格子里的数，不是数的格跳过。名称是“左边”“上面”这类时由外面决定是哪些格
    enum Area: Hashable { case range(Cell, Cell), above, left }
    typealias Region = (Area) throws -> [Quantity]

    private let text: [Character]
    private var at = 0
    private let lookup: Lookup?, region: Region?

    static func value(_ text: String, lookup: Lookup? = nil, region: Region? = nil) throws -> Quantity {
        var work = Calculator(text: Array(plain(text).filter { !$0.isWhitespace && $0 != "$" }), lookup: lookup, region: region)
        guard !work.text.isEmpty else { throw CalculationError.empty }
        let value = try work.sum()
        guard work.at == work.text.count else { throw CalculationError.unknown(String(work.text[work.at...])) }
        guard value.number.isFinite else { throw CalculationError.undefined }
        return value
    }

    /// 全角、中文和数学里的写法换成一种
    static func plain(_ text: String) -> String {
        let same: [Character: Character] = ["−": "-", "–": "-", "×": "*", "·": "*", "⋅": "*", "∙": "*", "÷": "/", "∕": "/", "（": "(", "）": ")", "，": ",", "；": ",", ";": ",", "：": ":", "［": "(", "］": ")",
                                            "[": "(", "]": ")", "{": "(", "}": ")", "≥": "≥", "％": "%", "∘": "°", "º": "°", "．": ".", "＝": "=", "＋": "+", "－": "-", "＜": "<", "＞": ">"]
        return String(text.map { c in
            if let new = same[c] { return new }
            // 全角字母和数字
            if let s = c.unicodeScalars.first, c.unicodeScalars.count == 1, (0xff10...0xff5a).contains(s.value) { return Character(UnicodeScalar(s.value - 0xfee0)!) }
            return c
        })
    }

    // MARK: 语法

    private var next: Character? { at < text.count ? text[at] : nil }
    private mutating func take(_ c: Character) -> Bool { if next == c { at += 1; return true }; return false }
    private mutating func close() throws { guard take(")") else { throw CalculationError.unfinished } }

    private mutating func sum() throws -> Quantity {
        var value = try product()
        while let c = next, c == "+" || c == "-" {
            at += 1
            let other = try product()
            value = c == "+" ? value + other : value - other
        }
        return value
    }

    private mutating func product() throws -> Quantity {
        var value = try signed()
        while let c = next {
            if c == "*" || c == "/" {
                at += 1
                let other = try signed()
                if c == "/", other.number == 0 { throw CalculationError.undefined }
                value = c == "*" ? value * other : value / other
            } else if startsFactor(c) { value = value * (try power()) } else { break }
        }
        return value
    }

    private func startsFactor(_ c: Character) -> Bool { c == "(" || c == "√" || c.isLetter || c.isNumber }

    private mutating func signed() throws -> Quantity {
        if take("-") { return -(try signed()) }
        if take("+") { return try signed() }
        return try power()
    }

    private mutating func power() throws -> Quantity {
        var value = try primary()
        while let c = next {
            switch c {
            case "!":
                at += 1
                guard let n = value.ratio, n.bottom == 1, (0...170).contains(n.top) else { throw CalculationError.undefined }
                value = (1...max(n.top, 1)).reduce(Quantity(1)) { $0 * Quantity(Double($1)) }
            case "%": at += 1; value = value / Quantity(100)
            case "°": at += 1; value = value * .pi / Quantity(180)
            case "^":
                at += 1
                value = value.power(try signed())
            default: return value
            }
        }
        return value
    }

    private mutating func primary() throws -> Quantity {
        guard let c = next else { throw CalculationError.unfinished }
        if take("(") {
            let value = try sum()
            try close()
            return value
        }
        if take("√") { return try root(Quantity(2), of: power()) }
        if c.isASCII, c.isNumber || c == "." { return try number() }
        var name = ""
        while let c = next, c.isLetter { name.append(c); at += 1 }
        guard !name.isEmpty else { throw CalculationError.unknown(String(c)) }
        return try named(name)
    }

    private mutating func number() throws -> Quantity {
        var digits = "", places = 0, sawPoint = false
        while let c = next, c.isASCII && c.isNumber || c == "." && !sawPoint {
            if c == "." { sawPoint = true } else { digits.append(c); if sawPoint { places += 1 } }
            at += 1
        }
        guard !digits.isEmpty else { throw CalculationError.unfinished }
        if digits.count <= 17, places <= 17, let n = Int(digits), let value = Quantity(top: (n, false), bottom: ((0..<places).reduce(1) { x, _ in x * 10 }, false)) { return value }
        return Quantity((Double(digits) ?? 0) / pow(10, Double(places)))
    }

    private static let trig: [String: (Double) -> Double] = ["sin": sin, "cos": cos, "tan": tan, "arcsin": asin, "arccos": acos, "arctan": atan]
    private static let lists: [String: String] = ["SUM": "SUM", "求和": "SUM", "合计": "SUM", "AVERAGE": "AVERAGE", "平均": "AVERAGE", "平均分": "AVERAGE", "MAX": "MAX", "最大": "MAX", "最高": "MAX", "MIN": "MIN", "最小": "MIN", "最低": "MIN",
                                                  "COUNT": "COUNT", "计数": "COUNT", "个数": "COUNT", "PRODUCT": "PRODUCT", "求积": "PRODUCT", "RANK": "RANK", "名次": "RANK", "COUNTIF": "COUNTIF", "条件计数": "COUNTIF", "ROUND": "ROUND", "四舍五入": "ROUND"]

    private mutating func named(_ name: String) throws -> Quantity {
        let start = at - name.count
        // 函数名和后面的字母连着写，例如 lne
        if let known = ["log", "ln", "lg"].first(where: { name.hasPrefix($0) && name.count > $0.count }) {
            at = start + known.count
            return try named(known)
        }
        if next == "(", let list = Self.lists[name.uppercased()] { at += 1; return try self.list(list) }
        // 单元格地址，例如 B3。只在表格里认
        if let lookup, let cell = cell(from: start) { return try lookup(cell) ?? Quantity(0) }
        switch name {
        case "π", "pi", "PI": return .pi
        case "e": return .e
        case "abs", "ABS": let v = try argument(); return v.number < 0 ? -v : v
        case "sqrt", "SQRT": return try root(Quantity(2), of: argument())
        case "root":
            guard take("(") else { throw CalculationError.unfinished }
            let index = try sum()
            guard take(",") else { throw CalculationError.unfinished }
            let body = try sum()
            try close()
            return try root(index, of: body)
        case "ln": return try log(argument(), base: .e)
        case "lg": return try log(argument(), base: Quantity(10))
        case "log":
            var base = Quantity(10)
            if take("_") { base = try primary() }
            return try log(argument(), base: base)
        default: break
        }
        // sin 可以带指数：sin²30°
        for (key, function) in Self.trig where name == key || name.hasPrefix(key) && name.count > key.count {
            if name != key { at = start + key.count }
            var exponent: Quantity?
            if take("^") { exponent = try signed() }
            let x = try argument()
            if key == "tan", abs(Maths.cosine(x.number)) < 1e-14 { throw CalculationError.undefined }
            let value = Quantity.snapped(function(x.number)).from(x) { "\(key)(\($0[0]))" }
            guard !value.number.isNaN else { throw CalculationError.undefined }
            return exponent.map(value.power) ?? value
        }
        // 几个名称连写，例如 2πe
        if let first = name.first, name.count > 1, first == "π" || first == "e" {
            at = start + 1
            return first == "e" ? .e : .pi
        }
        throw CalculationError.unknown(name)
    }

    /// 函数后面的内容：有括号取括号里的，没有时取到下一个加减乘除为止，例如 sin 2π
    private mutating func argument() throws -> Quantity {
        if next == "(" { return try power() }
        var value = try signed()
        while let c = next, c == "(" || c.isNumber || c == "π" { value = value * (try power()) }
        return value
    }

    private func root(_ n: Quantity, of x: Quantity) throws -> Quantity {
        guard n.number != 0, x.number >= 0 || Int(exactly: n.number).map({ $0 % 2 != 0 }) == true else { throw CalculationError.undefined }
        // 分子分母都开得尽时结果是分数
        func exact(_ v: Int) -> Int? {
            let r = (Maths.power(Double(abs(v)), 1 / n.number)).rounded()
            guard r < 1e9, Maths.power(r, n.number) == Double(abs(v)) else { return nil }
            return v < 0 ? -Int(r) : Int(r)
        }
        if let r = x.ratio, let a = exact(r.top), let b = exact(r.bottom) { return Quantity(top: (a, false), bottom: (b, false)) ?? Quantity(0) }
        return Quantity((x.number < 0 ? -1 : 1) * Maths.power(abs(x.number), 1 / n.number)).from(n, x) { "root(\($0[0]),\($0[1]))" }
    }

    private func log(_ x: Quantity, base: Quantity) throws -> Quantity {
        guard x.number > 0, base.number > 0, base.number != 1 else { throw CalculationError.undefined }
        return Quantity.snapped(Maths.ln(x.number) / Maths.ln(base.number)).from(x, base) { base == .e ? "ln(\($0[0]))" : "(ln(\($0[0]))/ln(\($0[1])))" }
    }

    // MARK: 表格里的函数

    private mutating func cell(from start: Int) -> Cell? {
        var i = start, column = 0
        while i < text.count, text[i].isASCII, text[i].isLetter { column = column * 26 + Int(text[i].uppercased().unicodeScalars.first!.value) - 64; i += 1; if i - start > 2 { return nil } }
        guard i > start else { return nil }
        var row = 0, digits = 0
        while i < text.count, text[i].isASCII, let d = text[i].wholeNumberValue, digits < 4 { row = row * 10 + d; i += 1; digits += 1 }
        guard digits > 0, row > 0 else { return nil }
        at = i
        return Cell(column: column - 1, row: row - 1)
    }

    /// 函数的一项：一片格子，或一个数
    private mutating func item() throws -> [Quantity] {
        let start = at
        if let region {
            for (name, area) in [("ABOVE", Area.above), ("上面", .above), ("上方", .above), ("LEFT", .left), ("左边", .left), ("左侧", .left)] {
                let end = at + name.count
                if end <= text.count, String(text[at..<end]).uppercased() == name, end == text.count || text[end] == ")" || text[end] == "," { at = end; return try region(area) }
            }
            if let a = cell(from: at) {
                if take(":") {
                    guard let b = cell(from: at) else { throw CalculationError.unfinished }
                    return try region(.range(a, b))
                }
                // 单独一格也当作一片，空格子不算 0
                if next == ")" || next == "," { return try region(.range(a, a)) }
                at = start
            }
        }
        return [try sum()]
    }

    private mutating func list(_ name: String) throws -> Quantity {
        var values: [Quantity] = []
        switch name {
        case "ROUND":
            let x = try sum()
            var digits = 0
            if take(",") { digits = Int((try sum()).number.rounded()) }
            try close()
            guard abs(digits) <= 12 else { throw CalculationError.undefined }
            return try Calculator.value(x.decimal(digits: max(digits, 0)))
        case "RANK":
            // 从高到低排第几，并列的名次相同
            let own = try item()
            guard take(",") else { throw CalculationError.unfinished }
            let all = try item()
            try close()
            guard let x = own.first else { throw CalculationError.empty }
            return Quantity(Double(all.filter { $0.number > x.number }.count + 1))
        case "COUNTIF":
            let all = try item()
            guard take(",") else { throw CalculationError.unfinished }
            var test = ""
            while let c = next, "<>=≤≥≠\"“”".contains(c) { if !"\"“”".contains(c) { test.append(c) }; at += 1 }
            let limit = try sum().number
            while let c = next, "\"“”".contains(c) { at += 1 }
            try close()
            return Quantity(Double(all.filter { v in
                switch test {
                case ">": v.number > limit
                case ">=", "≥": v.number >= limit
                case "<": v.number < limit
                case "<=", "≤": v.number <= limit
                case "<>", "≠": v.number != limit
                default: v.number == limit
                }
            }.count))
        default:
            repeat { values += try item() } while take(",")
            try close()
        }
        let total = values.reduce(Quantity(0), +)
        switch name {
        case "COUNT": return Quantity(Double(values.count))
        case "SUM": return total
        case "PRODUCT": return values.reduce(Quantity(1), *)
        default: guard !values.isEmpty else { throw CalculationError.empty }
        }
        if name == "AVERAGE" { return total / Quantity(Double(values.count)) }
        return name == "MAX" ? values.max { $0.number < $1.number }! : values.min { $0.number < $1.number }!
    }
}

// MARK: 文档里的式子

public extension [Inline] {
    /// 算出这段式子的值。有等号时算最后一个等号后面的；以等号结尾时算它前面的。
    func calculated() throws -> Quantity { try Calculator.value(linear()) }

    /// 式子里有没有小数，结果跟着写成小数
    var hasDecimals: Bool { ((try? linear()) ?? "").contains { $0 == "." || $0 == "．" } }

    /// 是不是同一个式子，只差各项的先后，例如 √2+1 和 1+√2。只比较值相等的两个式子
    func isRearranged(_ other: [Inline]) -> Bool {
        guard let a = try? linear(), let b = try? other.linear() else { return false }
        return a.filter { !$0.isWhitespace }.sorted() == b.filter { !$0.isWhitespace }.sorted()
    }

    private func linear() throws -> String {
        let text = Calculator.plain(try Self.write(self)).trimmed()
        return text.split(whereSeparator: { "=≈".contains($0) }).last.map(String.init) ?? ""
    }

    private static func write(_ list: [Inline]) throws -> String {
        var out = ""
        for item in list {
            if let run = item.run { out += run.text; continue }
            switch item {
            case .function(let name): out += name
            case .tab, .softBreak: out += " "
            case .fraction(let a, let b, _):
                let top = try write(a), bottom = try write(b), value = "((\(top))/(\(bottom)))"
                // 整数紧跟着真分数是带分数
                let whole = String(out.reversed().prefix { $0.isASCII && $0.isNumber || $0 == "." }.reversed())
                if !whole.isEmpty, Int(whole) != nil, let n = Int(top), let d = Int(bottom), n > 0, n < d { out = out.dropLast(whole.count) + "(\(whole)+\(value))" } else { out += value }
            case .root(let index, let body): out += "root((\(try index.map(write) ?? "2")),(\(try write(body))))"
            case .script(let sup, let sub):
                if let sub { out += "_(\(try write(sub)))" }
                if let sup {
                    let text = try write(sup)
                    out += Calculator.plain(text) == "°" ? "°" : "^(\(text))"
                }
            case .fence(let left, let right, let rows) where rows.count == 1:
                let isAbsolute = left == "|" && right == "|"
                guard isAbsolute || !left.isEmpty && !right.isEmpty && !"|‖⟨⌊⌈".contains(left) else { throw CalculationError.unknown(left + right) }
                out += (isAbsolute ? "abs" : "") + "(\(try write(rows[0])))"
            case .operation(let s, _, _, _, _): throw CalculationError.unknown(s)
            case .slot: throw CalculationError.unfinished
            default: throw CalculationError.unknown("选中的内容")
            }
        }
        return out
    }
}

public extension Quantity {
    /// 写进式子里的结果。是分数就写成分数；式子里有小数、或者是无理数时写成小数，写不完的用约等号。
    func written(digits: Int, prefersDecimal: Bool) -> (sign: String, value: [Inline]) {
        if let ratio, ratio.bottom != 1, !(prefersDecimal && isExact(digits: 10)), !prefersDecimal {
            return ("=", (ratio.top < 0 ? [.text("-", .math)] : []) + [.fraction([.text(String(abs(ratio.top)), .math)], [.text(String(ratio.bottom), .math)])])
        }
        let isExact = isExact(digits: 10)
        return (isExact ? "=" : "≈", [.text(decimal(digits: isExact ? 10 : digits), .math)])
    }
}
