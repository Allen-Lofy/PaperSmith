import CoreBase
/// 不认识具体类型的 JSON。数字照原文留着，读进来再写出去一位不差
enum JsonTree: Equatable {
    case null, bool(Bool), number(String), string(String), array([JsonTree]), object([String: JsonTree])

    subscript(_ key: String) -> JsonTree? {
        get { if case .object(let o) = self { o[key] } else { nil } }
        set { if case .object(var o) = self { o[key] = newValue; self = .object(o) } }
    }
    var text: String? { if case .string(let s) = self { s } else { nil } }
    var list: [JsonTree]? { if case .array(let a) = self { a } else { nil } }

    init(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        self = try Self.parse(Array(encoder.encode(value)))
    }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: Data(line.utf8)) }

    // MARK: 写

    /// 先写这几项，其余按字母
    private static let order = ["name", "kind", "text", "mode", "format", "content", "feature", "style", "table", "widths", "heights", "column", "row", "columnEnd", "rowEnd"]
    private static func isBefore(_ a: String, _ b: String) -> Bool {
        switch (order.firstIndex(of: a), order.firstIndex(of: b)) {
        case (let x?, let y?): x < y
        case (_?, nil): true
        case (nil, _?): false
        default: a < b
        }
    }
    /// 写成一行
    var line: String {
        switch self {
        case .null: "null"
        case .bool(let b): b ? "true" : "false"
        case .number(let n): n
        case .string(let s): Self.quoted(s)
        case .array(let a): "[" + a.map(\.line).joined(separator: ", ") + "]"
        case .object(let o): "{" + o.keys.sorted(by: Self.isBefore).map { Self.quoted($0) + ": " + o[$0]!.line }.joined(separator: ", ") + "}"
        }
    }
    /// 短的写在一行，长的拆开，每层多缩进两格
    func pretty(_ indent: String = "", room: Int = 120) -> String {
        let whole = line
        if whole.utf8.count <= room { return whole }
        let next = indent + "  "
        switch self {
        case .array(let a) where a.contains { $0.isBranch }:
            return "[\n" + a.map { next + $0.pretty(next, room: room) }.joined(separator: ",\n") + "\n" + indent + "]"
        case .object(let o) where o.values.contains { $0.isBranch }:
            return "{\n" + o.keys.sorted(by: Self.isBefore).map { next + Self.quoted($0) + ": " + o[$0]!.pretty(next, room: room) }.joined(separator: ",\n") + "\n" + indent + "}"
        default: return whole
        }
    }
    private var isBranch: Bool { switch self { case .array(let a): !a.isEmpty; case .object(let o): !o.isEmpty; default: false } }

    static func quoted(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            // 有的编辑器把这几个当成换行
            case "\u{85}", "\u{2028}", "\u{2029}", "\u{0}"..."\u{1F}", "\u{FEFF}": out += "\\u" + hexText(Int(c.value), 4)
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }

    // MARK: 读

    struct Problem: Error { var at: Int }

    static func parse(_ bytes: [UInt8]) throws -> JsonTree {
        var reader = Reader(s: bytes)
        let value = try reader.value(depth: 0)
        reader.skip()
        guard reader.i == bytes.count else { throw Problem(at: reader.i) }
        return value
    }

    private struct Reader {
        let s: [UInt8]
        var i = 0
        mutating func skip() { while i < s.count, s[i] == 32 || s[i] == 10 || s[i] == 13 || s[i] == 9 { i += 1 } }
        mutating func take(_ c: UInt8) -> Bool { skip(); if i < s.count, s[i] == c { i += 1; return true }; return false }
        mutating func need(_ c: UInt8) throws { guard take(c) else { throw Problem(at: i) } }
        mutating func word(_ w: StaticString, _ v: JsonTree) throws -> JsonTree {
            let n = w.utf8CodeUnitCount
            guard i + n <= s.count, (0..<n).allSatisfy({ s[i + $0] == w.utf8Start[$0] }) else { throw Problem(at: i) }
            i += n
            return v
        }
        mutating func value(depth: Int) throws -> JsonTree {
            skip()
            guard i < s.count, depth < 200 else { throw Problem(at: i) }
            switch s[i] {
            case UInt8(ascii: "{"):
                i += 1
                var out: [String: JsonTree] = [:]
                if take(UInt8(ascii: "}")) { return .object(out) }
                repeat { skip(); let key = try string(); try need(UInt8(ascii: ":")); out[key] = try value(depth: depth + 1) } while take(UInt8(ascii: ","))
                try need(UInt8(ascii: "}"))
                return .object(out)
            case UInt8(ascii: "["):
                i += 1
                var out: [JsonTree] = []
                if take(UInt8(ascii: "]")) { return .array(out) }
                repeat { out.append(try value(depth: depth + 1)) } while take(UInt8(ascii: ","))
                try need(UInt8(ascii: "]"))
                return .array(out)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): return try word("true", .bool(true))
            case UInt8(ascii: "f"): return try word("false", .bool(false))
            case UInt8(ascii: "n"): return try word("null", .null)
            default:
                let from = i
                while i < s.count, "+-.eE".utf8.contains(s[i]) || (48...57).contains(s[i]) { i += 1 }
                let text = String(decoding: s[from..<i], as: UTF8.self)
                guard Double(text) != nil else { throw Problem(at: from) }
                return .number(text)
            }
        }
        mutating func hex() throws -> UInt32 {
            guard i + 4 <= s.count, let v = UInt32(String(decoding: s[i..<i + 4], as: UTF8.self), radix: 16) else { throw Problem(at: i) }
            i += 4
            return v
        }
        mutating func string() throws -> String {
            guard i < s.count, s[i] == UInt8(ascii: "\"") else { throw Problem(at: i) }
            i += 1
            var out: [UInt8] = []
            while true {
                guard i < s.count else { throw Problem(at: i) }
                let c = s[i]
                i += 1
                if c == UInt8(ascii: "\"") { return String(decoding: out, as: UTF8.self) }
                guard c == UInt8(ascii: "\\") else { out.append(c); continue }
                guard i < s.count else { throw Problem(at: i) }
                let e = s[i]
                i += 1
                switch e {
                case UInt8(ascii: "n"): out.append(10)
                case UInt8(ascii: "t"): out.append(9)
                case UInt8(ascii: "r"): out.append(13)
                case UInt8(ascii: "b"): out.append(8)
                case UInt8(ascii: "f"): out.append(12)
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(e)
                case UInt8(ascii: "u"):
                    var v = try hex()
                    if (0xD800..<0xDC00).contains(v), i + 1 < s.count, s[i] == UInt8(ascii: "\\"), s[i + 1] == UInt8(ascii: "u") {
                        i += 2
                        let low = try hex()
                        guard (0xDC00..<0xE000).contains(low) else { throw Problem(at: i) }
                        v = 0x10000 + (v - 0xD800) << 10 + (low - 0xDC00)
                    }
                    guard let c = Unicode.Scalar(v) else { throw Problem(at: i) }
                    out += Array(String(Character(c)).utf8)
                default: throw Problem(at: i)
                }
            }
        }
    }
}
