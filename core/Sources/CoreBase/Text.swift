// 数字和字符串的小工具，各系统结果一样

/// 十六进制大写，不够 width 位时前面补 0
public func hexText(_ value: Int, _ width: Int) -> String {
    let s = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(width - s.count, 0)) + s
}

/// 固定 places 位小数，和 C 的 %.nf 逐位相同：按二进制的准确值四舍六入，正好一半时取偶数
public func fixedText(_ v: Double, _ places: Int) -> String {
    guard v.isFinite else { return v.isNaN ? "nan" : v < 0 ? "-inf" : "inf" }
    let sign = v.sign == .minus ? "-" : ""
    // v = m × 2^e
    let m = v.significandBitPattern | (v.exponentBitPattern == 0 ? 0 : 1 << 52), e = Int(max(v.exponentBitPattern, 1)) - 1075
    var digits: [UInt8]
    // 常见大小用 128 位整数直接算
    if places <= 19, e < 0, e > -127, case let product = m.multipliedFullWidth(by: (0..<places).reduce(UInt64(1)) { x, _ in x &* 10 }), product.high >> 1 == 0 || e <= -64 {
        let (high, low, k) = (product.high, product.low, -e)
        // 整数部分和舍掉的部分
        let whole: (UInt64, UInt64) = k >= 64 ? (0, k == 64 ? high : high >> UInt64(k - 64)) : (high >> UInt64(k), low >> UInt64(k) | (k == 0 ? 0 : high << UInt64(64 - k)))
        if whole.0 == 0 {
            let restHigh = k >= 64 ? (k == 64 ? 0 : high & ((1 << UInt64(k - 64)) - 1)) : 0, restLow = k >= 64 ? low : low & ((1 << UInt64(k)) - 1)
            let half: (UInt64, UInt64) = k > 64 ? (1 << UInt64(k - 65), 0) : (0, 1 << UInt64(k - 1))
            let isMore = (restHigh, restLow) > half, isHalf = (restHigh, restLow) == half
            let n = whole.1 &+ (isMore || isHalf && whole.1 & 1 == 1 ? 1 : 0)
            digits = Array(String(n).utf8).map { $0 - 48 }
            return sign + placed(digits, places)
        }
    }
    // 其余按十进制逐位乘除，慢但准
    digits = Array(String(m).utf8).map { $0 - 48 }
    var point = digits.count
    if e > 0 { for _ in 0..<e {
        var carry: UInt8 = 0
        for i in digits.indices.reversed() { let d = digits[i] * 2 + carry; digits[i] = d % 10; carry = d / 10 }
        if carry > 0 { digits.insert(carry, at: 0); point += 1 }
    } }
    if e < 0 { for _ in 0..<(-e) {
        var rest: UInt8 = 0
        for i in digits.indices { let d = rest * 10 + digits[i]; digits[i] = d / 2; rest = d % 2 }
        if rest > 0 { digits.append(5) }
    } }
    // 小数点后只留 places 位
    let keep = point + places, tail = digits.dropFirst(keep)
    var kept = Array(digits.prefix(keep)) + [UInt8](repeating: 0, count: max(keep - digits.count, 0))
    if let first = tail.first, first > 5 || first == 5 && (tail.dropFirst().contains { $0 > 0 } || (kept.last ?? 0) % 2 == 1) {
        var i = kept.count - 1
        while i >= 0, kept[i] == 9 { kept[i] = 0; i -= 1 }
        if i >= 0 { kept[i] += 1 } else { kept.insert(1, at: 0) }
    }
    return sign + placed(kept, places)
}
/// 数字串的末 places 位是小数
private func placed(_ digits: [UInt8], _ places: Int) -> String {
    var d = Array(digits.drop { $0 == 0 })
    if d.count <= places { d = [UInt8](repeating: 0, count: places + 1 - d.count) + d }
    let text = String(decoding: d.map { $0 + 48 }, as: UTF8.self)
    return places == 0 ? text : text.dropLast(places) + "." + text.suffix(places)
}

public extension StringProtocol {
    /// 去掉两头的空格、换行
    func trimmed() -> String { trimmed { $0.isWhitespace } }
    func trimmed(_ isRemoved: (Character) -> Bool) -> String {
        var s = Substring(self)
        while let c = s.first, isRemoved(c) { s.removeFirst() }
        while let c = s.last, isRemoved(c) { s.removeLast() }
        return String(s)
    }
    /// 第一处 part，逐个编码比较
    func firstRange(of part: String) -> Range<Index>? {
        let p = Array(part.unicodeScalars), s = unicodeScalars
        guard let first = p.first else { return nil }
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == first {
                var j = s.index(after: i), n = 1
                while n < p.count, j < s.endIndex, s[j] == p[n] { s.formIndex(after: &j); n += 1 }
                if n == p.count { return i..<j }
            }
            s.formIndex(after: &i)
        }
        return nil
    }
    func pieces(between separator: String) -> [String] {
        var out: [String] = [], rest = Substring(self)
        while let r = rest.firstRange(of: separator) { out.append(String(rest[..<r.lowerBound])); rest = rest[r.upperBound...] }
        return out + [String(rest)]
    }
    func swapping(_ old: String, for new: String) -> String {
        guard firstRange(of: old) != nil else { return String(self) }
        return pieces(between: old).joined(separator: new)
    }
}

/// 数学符号加上斜杠（U+0338）后合成的字。只有这些有合成形式（Unicode 的规范合成表）
private let struck: [Character: Character] = [
    "←": "↚", "→": "↛", "↔": "↮", "⇐": "⇍", "⇔": "⇎", "⇒": "⇏", "∃": "∄", "∈": "∉", "∋": "∌", "∣": "∤", "∥": "∦", "∼": "≁", "≃": "≄", "≅": "≇", "≈": "≉",
    "=": "≠", "≡": "≢", "≍": "≭", "<": "≮", ">": "≯", "≤": "≰", "≥": "≱", "≲": "≴", "≳": "≵", "≶": "≸", "≷": "≹", "≺": "⊀", "≻": "⊁", "⊂": "⊄", "⊃": "⊅", "⊆": "⊈", "⊇": "⊉",
    "⊢": "⊬", "⊨": "⊭", "⊩": "⊮", "⊫": "⊯", "≼": "⋠", "≽": "⋡", "⊑": "⋢", "⊒": "⋣", "⊲": "⋪", "⊳": "⋫", "⊴": "⋬", "⊵": "⋭",
]
public func struckThrough(_ s: String) -> String { s.count == 1 && struck[s.first!] != nil ? String(struck[s.first!]!) : s + "\u{338}" }

public extension StringProtocol {
    /// 去掉两头的空格，留着换行
    func trimmedSpaces() -> String { trimmed { $0.isWhitespace && !$0.isNewline } }
}

/// 普通写法的小数，最多三位，多余的 0 去掉
public func plainNumber(_ v: Double) -> String {
    var s = fixedText(v, 3)
    while s.last == "0" { s.removeLast() }
    if s.last == "." { s.removeLast() }
    return s == "-0" ? "0" : s
}

/// 字典、数组写成 JSON，键按字母排，斜杠不转义，和 JSONSerialization 的 sortedKeys 一样
public func jsonText(_ value: Any) -> String {
    switch value {
    case let v as Bool: return v ? "true" : "false"
    case let v as Int: return String(v)
    case let v as Double: return v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : "\(v)"
    case let v as String:
        var out = "\""
        for u in v.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where u.value < 0x20: out += "\\u" + hexText(Int(u.value), 4).lowercased()
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    case let v as [String: Any]: return "{" + v.sorted { $0.key < $1.key }.map { jsonText($0.key) + ":" + jsonText($0.value) }.joined(separator: ",") + "}"
    case let v as [Any]: return "[" + v.map(jsonText).joined(separator: ",") + "]"
    default: return "null"
    }
}

/// 数学函数。单列出来，免得和各处同名的方法混淆
public enum Maths {
    public static func power(_ x: Double, _ y: Double) -> Double { pow(x, y) }
    public static func ln(_ x: Double) -> Double { log(x) }
    public static func cosine(_ x: Double) -> Double { cos(x) }
}

/// 32 位的标记值。Int 只有 32 位的系统上最高位算负号，和按字节拼出来的结果一致
public func bits32(_ v: UInt32) -> Int { Int(truncatingIfNeeded: v) }

/// 六位有效数字，和 C 的 %.6g 一样：多余的 0 去掉，太大太小时写成 1.5e+07
public func sixDigits(_ v: Double) -> String {
    guard v.isFinite, v != 0 else { return v == 0 ? (v.sign == .minus ? "-0" : "0") : fixedText(v, 0) }
    func short(_ s: String) -> String {
        guard s.contains(".") else { return s }
        var s = Substring(s)
        while s.last == "0" { s.removeLast() }
        if s.last == "." { s.removeLast() }
        return String(s)
    }
    var power = Int(log10(abs(v)).rounded(.down))
    /// 进位后多出一位的，要按大一级来写
    func digits(_ p: Int) -> String { p <= 5 ? fixedText(v, 5 - p) : fixedText(v / pow(10, Double(p)), 5) }
    let limit = power <= 5 ? pow(10, Double(power + 1)) : 10
    if let n = Double(digits(power)), abs(n) >= limit { power += 1 }
    if power >= -4, power < 6 { return short(digits(power)) }
    return short(fixedText(power < 0 ? v * pow(10, Double(-power)) : v / pow(10, Double(power)), 5)) + "e" + (power < 0 ? "-" : "+") + (abs(power) < 10 ? "0" : "") + String(abs(power))
}
