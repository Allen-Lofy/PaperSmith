// JSON 读写。写出来的字和系统的逐字节相同，读得宽严也一样，见 EssentialsTests

enum JSONValue {
    case null, bool(Bool), number(String), string(String), array([JSONValue]), object([(key: String, value: JSONValue)])
    var kind: String {
        switch self {
        case .null: "null"
        case .bool: "bool"
        case .number: "number"
        case .string: "a string"
        case .array: "an array"
        case .object: "a dictionary"
        }
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String, intValue: Int?
    init(stringValue s: String) { stringValue = s }
    init(intValue i: Int) { (stringValue, intValue) = ("Index \(i)", i) }
}

// MARK: 写

public final class JSONEncoder {
    public struct OutputFormatting: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let prettyPrinted = Self(rawValue: 1), sortedKeys = Self(rawValue: 2), withoutEscapingSlashes = Self(rawValue: 8)
    }
    public var outputFormatting: OutputFormatting = []
    public init() {}
    public func encode<T: Encodable>(_ value: T) throws -> Data {
        let node = Node()
        try node.put(value, [])
        var writer = Writer(format: outputFormatting)
        writer.write(node.done, 0)
        return Data(writer.out)
    }
}

/// 正在写的一格。容器是引用，所以可以先放进上一层再接着填
private final class Node {
    enum Kind { case empty, value(JSONValue), array([Node]), object([String], [String: Node]) }
    var kind = Kind.empty
    var done: JSONValue {
        switch kind {
        // 什么都没写的，系统写成空字典
        case .empty: .object([])
        case .value(let v): v
        case .array(let all): .array(all.map(\.done))
        case .object(let keys, let all): .object(keys.map { ($0, all[$0]!.done) })
        }
    }
    func put<T: Encodable>(_ value: T, _ path: [CodingKey]) throws {
        switch value {
        case let v as Double: try put(v, path)
        case let v as String: kind = .value(.string(v))
        case let v as Int: kind = .value(.number(String(v)))
        case let v as Bool: kind = .value(.bool(v))
        case let v as Float:
            guard v.isFinite else { throw bad(Double(v), path) }
            kind = .value(.number(Self.short(v.description)))
        default: try value.encode(to: NodeEncoder(node: self, codingPath: path))
        }
    }
    func put(_ v: Double, _ path: [CodingKey]) throws {
        guard v.isFinite else { throw bad(v, path) }
        kind = .value(.number(Self.short(v.description)))
    }
    private func bad(_ v: Double, _ path: [CodingKey]) -> EncodingError { .invalidValue(v, .init(codingPath: path, debugDescription: "Unable to encode \(v) directly in JSON.")) }
    private static func short(_ s: String) -> String { s.hasSuffix(".0") ? String(s.dropLast(2)) : s }
    func child(_ key: String) -> Node {
        let new = Node()
        guard case .object(var keys, var all) = kind else { kind = .object([key], [key: new]); return new }
        kind = .empty
        if all.updateValue(new, forKey: key) == nil { keys.append(key) }
        kind = .object(keys, all)
        return new
    }
    var count: Int { if case .array(let all) = kind { all.count } else { 0 } }
    func next() -> Node {
        let new = Node()
        guard case .array(var all) = kind else { kind = .array([new]); return new }
        kind = .empty
        all.append(new)
        kind = .array(all)
        return new
    }
}

private struct NodeEncoder: Encoder, SingleValueEncodingContainer {
    let node: Node, codingPath: [CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    func container<K: CodingKey>(keyedBy type: K.Type) -> KeyedEncodingContainer<K> {
        if case .object = node.kind {} else { node.kind = .object([], [:]) }
        return KeyedEncodingContainer(KeyedWriter<K>(node: node, codingPath: codingPath))
    }
    func unkeyedContainer() -> UnkeyedEncodingContainer {
        if case .array = node.kind {} else { node.kind = .array([]) }
        return ListWriter(node: node, codingPath: codingPath)
    }
    func singleValueContainer() -> SingleValueEncodingContainer { self }
    func encodeNil() { node.kind = .value(.null) }
    func encode<T: Encodable>(_ value: T) throws {
        // 整数的各种宽度、嵌套的编码都走这里
        if let whole = value as? any BinaryInteger { node.kind = .value(.number(whole.description)) } else { try node.put(value, codingPath) }
    }
    func encode(_ v: Bool) { node.kind = .value(.bool(v)) }
    func encode(_ v: String) { node.kind = .value(.string(v)) }
    func encode(_ v: Double) throws { try node.put(v, codingPath) }
    func encode(_ v: Float) throws { try node.put(v, codingPath) }
    func encode(_ v: Int) { node.kind = .value(.number(String(v))) }
    func encode(_ v: Int8) { encode(Int(v)) }
    func encode(_ v: Int16) { encode(Int(v)) }
    func encode(_ v: Int32) { encode(Int(v)) }
    func encode(_ v: Int64) { node.kind = .value(.number(String(v))) }
    func encode(_ v: UInt) { node.kind = .value(.number(String(v))) }
    func encode(_ v: UInt8) { encode(UInt(v)) }
    func encode(_ v: UInt16) { encode(UInt(v)) }
    func encode(_ v: UInt32) { encode(UInt64(v)) }
    func encode(_ v: UInt64) { node.kind = .value(.number(String(v))) }
}

private struct KeyedWriter<K: CodingKey>: KeyedEncodingContainerProtocol {
    let node: Node, codingPath: [CodingKey]
    func at(_ key: CodingKey) -> NodeEncoder { NodeEncoder(node: node.child(key.stringValue), codingPath: codingPath + [key]) }
    func encodeNil(forKey key: K) { at(key).encodeNil() }
    func encode<T: Encodable>(_ value: T, forKey key: K) throws { try at(key).encode(value) }
    func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: K) -> KeyedEncodingContainer<N> { at(key).container(keyedBy: type) }
    func nestedUnkeyedContainer(forKey key: K) -> UnkeyedEncodingContainer { at(key).unkeyedContainer() }
    func superEncoder() -> Encoder { at(AnyKey(stringValue: "super")) }
    func superEncoder(forKey key: K) -> Encoder { at(key) }
}

private struct ListWriter: UnkeyedEncodingContainer {
    let node: Node, codingPath: [CodingKey]
    var count: Int { node.count }
    func more() -> NodeEncoder { let path = codingPath + [AnyKey(intValue: count)]; return NodeEncoder(node: node.next(), codingPath: path) }
    func encodeNil() { more().encodeNil() }
    func encode<T: Encodable>(_ value: T) throws { try more().encode(value) }
    func nestedContainer<N: CodingKey>(keyedBy type: N.Type) -> KeyedEncodingContainer<N> { more().container(keyedBy: type) }
    func nestedUnkeyedContainer() -> UnkeyedEncodingContainer { more().unkeyedContainer() }
    func superEncoder() -> Encoder { more() }
}

private struct Writer {
    let format: JSONEncoder.OutputFormatting
    var out: [UInt8] = []
    mutating func line(_ depth: Int) { if format.contains(.prettyPrinted) { out.append(10); for _ in 0..<depth * 2 { out.append(32) } } }
    mutating func write(_ v: JSONValue, _ depth: Int) {
        switch v {
        case .null: out += Array("null".utf8)
        case .bool(let b): out += Array((b ? "true" : "false").utf8)
        case .number(let n): out += Array(n.utf8)
        case .string(let s): write(s)
        case .array(let all):
            out.append(91)
            for (i, x) in all.enumerated() { if i > 0 { out.append(44) }; line(depth + 1); write(x, depth + 1) }
            if all.isEmpty, format.contains(.prettyPrinted) { out.append(10) }
            line(depth); out.append(93)
        case .object(let pairs):
            out.append(123)
            let all = format.contains(.sortedKeys) ? pairs.sorted { $0.key < $1.key } : pairs
            for (i, x) in all.enumerated() {
                if i > 0 { out.append(44) }
                line(depth + 1); write(x.key)
                out += format.contains(.prettyPrinted) ? [32, 58, 32] : [58]
                write(x.value, depth + 1)
            }
            if all.isEmpty, format.contains(.prettyPrinted) { out.append(10) }
            line(depth); out.append(125)
        }
    }
    mutating func write(_ s: String) {
        out.append(34)
        for c in s.utf8 {
            switch c {
            case 34, 92: out += [92, c]
            case 47 where !format.contains(.withoutEscapingSlashes): out += [92, c]
            case 8: out += [92, 98]
            case 9: out += [92, 116]
            case 10: out += [92, 110]
            case 12: out += [92, 102]
            case 13: out += [92, 114]
            case 0..<32: let h = Array("0123456789abcdef".utf8); out += [92, 117, 48, 48, h[Int(c >> 4)], h[Int(c & 15)]]
            default: out.append(c)
            }
        }
        out.append(34)
    }
}

// MARK: 读

public final class JSONDecoder {
    public init() {}
    public func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        var reader = Reader(all: Array(data))
        let value: JSONValue
        do { value = try reader.whole() } catch let e as Reader.Broken {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "The given data was not valid JSON.", underlyingError: e))
        }
        return try NodeDecoder(value: value, codingPath: []).decode(type)
    }
}

private struct Reader {
    struct Broken: Error, CustomStringConvertible { let at: Int; var description: String { "\(at)" } }
    let all: [UInt8]
    var i = 0, depth = 0
    init(all: [UInt8]) { self.all = all; if all.starts(with: [0xef, 0xbb, 0xbf]) { i = 3 } }
    var broken: Broken { Broken(at: i) }

    mutating func whole() throws -> JSONValue {
        let v = try value()
        skip()
        guard i == all.count else { throw broken }
        return v
    }
    mutating func skip() { while i < all.count, [32, 10, 13, 9].contains(all[i]) { i += 1 } }
    mutating func value() throws -> JSONValue {
        skip()
        guard i < all.count else { throw broken }
        switch all[i] {
        case 34: return .string(try string())
        case 91:
            var out: [JSONValue] = []
            try enter()
            if ends(93) { return .array(out) }
            while true {
                out.append(try value())
                if ends(93) { return .array(out) }
                try comma(93)
                // 系统允许最后多一个逗号
                if ends(93) { return .array(out) }
            }
        case 123:
            var out: [(key: String, value: JSONValue)] = []
            try enter()
            if ends(125) { return .object(out) }
            while true {
                skip()
                guard i < all.count, all[i] == 34 else { throw broken }
                let key = try string()
                skip()
                guard i < all.count, all[i] == 58 else { throw broken }
                i += 1
                out.append((key, try value()))
                if ends(125) { return .object(out) }
                try comma(125)
                if ends(125) { return .object(out) }
            }
        case 116: try word("true"); return .bool(true)
        case 102: try word("false"); return .bool(false)
        case 110: try word("null"); return .null
        default: return try number()
        }
    }
    mutating func enter() throws { i += 1; depth += 1; guard depth <= 512 else { throw broken } }
    mutating func ends(_ c: UInt8) -> Bool { skip(); guard i < all.count, all[i] == c else { return false }; i += 1; depth -= 1; return true }
    mutating func comma(_ end: UInt8) throws { guard i < all.count, all[i] == 44 else { throw broken }; i += 1 }
    mutating func word(_ w: String) throws { guard all[i...].starts(with: w.utf8) else { throw broken }; i += w.utf8.count }
    mutating func number() throws -> JSONValue {
        let from = i
        func digit(_ i: Int) -> Bool { i < all.count && (48...57).contains(all[i]) }
        if all[i] == 45 { i += 1 }
        guard digit(i) else { throw broken }
        // 前面不许多写 0
        if all[i] == 48, digit(i + 1) { throw broken }
        while digit(i) { i += 1 }
        if i < all.count, all[i] == 46 { i += 1; guard digit(i) else { throw broken }; while digit(i) { i += 1 } }
        if i < all.count, all[i] | 32 == 101 {
            i += 1
            if i < all.count, all[i] == 43 || all[i] == 45 { i += 1 }
            guard digit(i) else { throw broken }
            while digit(i) { i += 1 }
        }
        return .number(String(decoding: all[from..<i], as: UTF8.self))
    }
    mutating func string() throws -> String {
        i += 1
        var out: [UInt8] = [], from = i
        while i < all.count {
            let c = all[i]
            if c == 34 {
                let last = all[from..<i]
                i += 1
                guard let s = out.isEmpty ? valid(last) : valid(out[...] + last) else { throw broken }
                return s
            }
            guard c >= 32 else { throw broken }
            guard c == 92 else { i += 1; continue }
            out += all[from..<i]
            guard i + 1 < all.count else { throw broken }
            i += 2
            switch all[i - 1] {
            case 34: out.append(34)
            case 92: out.append(92)
            case 47: out.append(47)
            case 98: out.append(8)
            case 102: out.append(12)
            case 110: out.append(10)
            case 114: out.append(13)
            case 116: out.append(9)
            case 117:
                var v = try hex()
                if v >> 10 == 0x36 {
                    guard i + 1 < all.count, all[i] == 92, all[i + 1] == 117 else { throw broken }
                    i += 2
                    let low = try hex()
                    guard low >> 10 == 0x37 else { throw broken }
                    v = 0x10000 + (v & 0x3ff) << 10 + (low & 0x3ff)
                }
                guard let u = Unicode.Scalar(v) else { throw broken }
                out += Array(String(Character(u)).utf8)
            default: throw broken
            }
            from = i
        }
        throw broken
    }
    mutating func hex() throws -> UInt32 {
        guard i + 4 <= all.count else { throw broken }
        var v: UInt32 = 0
        for c in all[i..<i + 4] {
            guard c < 128, let d = Character(Unicode.Scalar(c)).hexDigitValue else { throw broken }
            v = v << 4 | UInt32(d)
        }
        i += 4
        return v
    }
}

private struct NodeDecoder: Decoder, SingleValueDecodingContainer {
    let value: JSONValue, codingPath: [CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func wrong(_ type: Any.Type) -> DecodingError {
        let context = DecodingError.Context(codingPath: codingPath, debugDescription: "Expected to decode \(type) but found \(value.kind) instead.")
        if case .null = value { return .valueNotFound(type, context) }
        return .typeMismatch(type, context)
    }
    func container<K: CodingKey>(keyedBy type: K.Type) throws -> KeyedDecodingContainer<K> {
        guard case .object(let pairs) = value else { throw wrong([String: Any].self) }
        // 重复的键取第一个
        return KeyedDecodingContainer(KeyedReader<K>(all: Dictionary(pairs.map { ($0.key, $0.value) }) { a, _ in a }, codingPath: codingPath))
    }
    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        guard case .array(let all) = value else { throw wrong([Any].self) }
        return ListReader(all: all, codingPath: codingPath)
    }
    func singleValueContainer() -> SingleValueDecodingContainer { self }

    func decodeNil() -> Bool { if case .null = value { true } else { false } }
    func decode(_ type: Bool.Type) throws -> Bool { if case .bool(let b) = value { b } else { throw wrong(type) } }
    func decode(_ type: String.Type) throws -> String { if case .string(let s) = value { s } else { throw wrong(type) } }
    func decode(_ type: Double.Type) throws -> Double {
        guard case .number(let n) = value else { throw wrong(type) }
        guard let v = Double(n), v.isFinite else { throw unfit(n, type) }
        return v
    }
    func decode(_ type: Float.Type) throws -> Float {
        guard case .number(let n) = value else { throw wrong(type) }
        guard let v = Float(n), v.isFinite else { throw unfit(n, type) }
        return v
    }
    func unfit(_ n: String, _ type: Any.Type) -> DecodingError { .dataCorrupted(.init(codingPath: codingPath, debugDescription: "Number \(n) is not representable in Swift.")) }
    /// 写成 1.0、1e2 的整数也认
    func whole<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        guard case .number(let n) = value else { throw wrong(type) }
        if let v = T(n) { return v }
        guard let v = Double(n), let whole = T(exactly: v) else { throw unfit(n, type) }
        return whole
    }
    func decode(_ type: Int.Type) throws -> Int { try whole(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try whole(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try whole(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try whole(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try whole(type) }
    func decode(_ type: UInt.Type) throws -> UInt { try whole(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try whole(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try whole(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try whole(type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try whole(type) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try T(from: self) }
}

private struct KeyedReader<K: CodingKey>: KeyedDecodingContainerProtocol {
    let all: [String: JSONValue], codingPath: [CodingKey]
    var allKeys: [K] { all.keys.compactMap { K(stringValue: $0) } }
    func contains(_ key: K) -> Bool { all[key.stringValue] != nil }
    func at(_ key: CodingKey) throws -> NodeDecoder {
        guard let v = all[key.stringValue] else { throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "No value associated with key \(key) (\"\(key.stringValue)\").")) }
        return NodeDecoder(value: v, codingPath: codingPath + [key])
    }
    func decodeNil(forKey key: K) throws -> Bool { try at(key).decodeNil() }
    func decode<T: Decodable>(_ type: T.Type, forKey key: K) throws -> T { try at(key).decode(type) }
    func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: K) throws -> KeyedDecodingContainer<N> { try at(key).container(keyedBy: type) }
    func nestedUnkeyedContainer(forKey key: K) throws -> UnkeyedDecodingContainer { try at(key).unkeyedContainer() }
    func superDecoder() throws -> Decoder { try at(AnyKey(stringValue: "super")) }
    func superDecoder(forKey key: K) throws -> Decoder { try at(key) }
}

private struct ListReader: UnkeyedDecodingContainer {
    let all: [JSONValue], codingPath: [CodingKey]
    var currentIndex = 0
    init(all: [JSONValue], codingPath: [CodingKey]) { (self.all, self.codingPath) = (all, codingPath) }
    var count: Int? { all.count }
    var isAtEnd: Bool { currentIndex >= all.count }
    func here(_ type: Any.Type) throws -> NodeDecoder {
        let path = codingPath + [AnyKey(intValue: currentIndex)]
        guard !isAtEnd else { throw DecodingError.valueNotFound(type, .init(codingPath: path, debugDescription: "Unkeyed container is at end.")) }
        return NodeDecoder(value: all[currentIndex], codingPath: path)
    }
    mutating func decodeNil() throws -> Bool {
        guard try here(Never.self).decodeNil() else { return false }
        currentIndex += 1
        return true
    }
    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T { let v = try here(type).decode(type); currentIndex += 1; return v }
    mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type) throws -> KeyedDecodingContainer<N> { let v = try here(type).container(keyedBy: type); currentIndex += 1; return v }
    mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer { let v = try here([Any].self).unkeyedContainer(); currentIndex += 1; return v }
    mutating func superDecoder() throws -> Decoder { let v = try here(Decoder.self); currentIndex += 1; return v }
}
