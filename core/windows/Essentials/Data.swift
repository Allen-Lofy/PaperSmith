// 编 Windows 版时顶替系统的 FoundationEssentials，只有核心用到的几样：Data、UUID、Date、JSON。
// 系统那份连同它带的库编进去有 4 MB 多。结果和系统的一样，由 EssentialsTests 对照

/// 一段字节。切片沿用原来的下标，和系统的一样
@frozen public struct Data: Hashable, Sendable, RandomAccessCollection, MutableCollection, RangeReplaceableCollection {
    @usableFromInline var bytes: ArraySlice<UInt8>
    @inlinable init(slice: ArraySlice<UInt8>) { bytes = slice }
    @inlinable public init() { bytes = [] }
    @inlinable public init(count: Int) { bytes = ArraySlice(repeating: 0, count: count) }
    @inlinable public init(capacity: Int) { bytes = []; bytes.reserveCapacity(capacity) }
    @inlinable public init(repeating byte: UInt8, count: Int) { bytes = ArraySlice(repeating: byte, count: count) }
    @inlinable public init(_ all: [UInt8]) { bytes = all[...] }
    /// 从别处来的都从 0 数起
    @inlinable public init<S: Sequence>(_ all: S) where S.Element == UInt8 { bytes = Array(all)[...] }
    @inlinable public init(bytes: UnsafeRawPointer, count: Int) { self.bytes = Array(UnsafeRawBufferPointer(start: bytes, count: count))[...] }

    @inlinable public var startIndex: Int { bytes.startIndex }
    @inlinable public var endIndex: Int { bytes.endIndex }
    @inlinable public var count: Int { bytes.count }
    @inlinable public func index(after i: Int) -> Int { i + 1 }
    @inlinable public func index(before i: Int) -> Int { i - 1 }
    @inlinable public subscript(i: Int) -> UInt8 {
        get { bytes[i] }
        set { bytes[i] = newValue }
    }
    @inlinable public subscript(r: Range<Int>) -> Data {
        get { Data(slice: bytes[r]) }
        set { bytes.replaceSubrange(r, with: newValue.bytes) }
    }
    @inlinable public mutating func replaceSubrange<C: Collection>(_ r: Range<Int>, with new: C) where C.Element == UInt8 { bytes.replaceSubrange(r, with: new) }
    @inlinable public mutating func reserveCapacity(_ n: Int) { bytes.reserveCapacity(n) }
    @inlinable public mutating func append(_ byte: UInt8) { bytes.append(byte) }
    @inlinable public mutating func append(_ other: Data) { bytes.append(contentsOf: other.bytes) }
    @inlinable public mutating func append<S: Sequence>(contentsOf all: S) where S.Element == UInt8 { bytes.append(contentsOf: all) }
    @inlinable public func subdata(in r: Range<Int>) -> Data { Data(Array(bytes[r])) }
    @inlinable public func withContiguousStorageIfAvailable<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R? { try bytes.withContiguousStorageIfAvailable(body) }
    @inlinable public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeBytes(body) }
    @inlinable public mutating func withUnsafeMutableBytes<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeMutableBytes(body) }
}

extension Data: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        guard let d = Data(base64Encoded: try c.decode(String.self)) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Encountered Data is not valid Base64.") }
        self = d
    }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(base64EncodedString()) }

    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    private static let values: [UInt8] = { var v = [UInt8](repeating: 255, count: 256); for (i, c) in letters.enumerated() { v[Int(c)] = UInt8(i) }; return v }()

    public func base64EncodedString() -> String {
        var out: [UInt8] = []
        out.reserveCapacity((count + 2) / 3 * 4)
        var i = startIndex
        while i < endIndex {
            let left = endIndex - i, n = UInt32(bytes[i]) << 16 | (left > 1 ? UInt32(bytes[i + 1]) << 8 : 0) | (left > 2 ? UInt32(bytes[i + 2]) : 0)
            out.append(Self.letters[Int(n >> 18)])
            out.append(Self.letters[Int(n >> 12 & 63)])
            out.append(left > 1 ? Self.letters[Int(n >> 6 & 63)] : 61)
            out.append(left > 2 ? Self.letters[Int(n & 63)] : 61)
            i += 3
        }
        return String(decoding: out, as: UTF8.self)
    }
    /// 不认得的字、长度不对都算错，和系统默认的一样严
    public init?(base64Encoded text: String) {
        let all = Array(text.utf8), pad = all.reversed().prefix { $0 == 61 }.count
        guard all.count % 4 == 0, pad <= 2 else { return nil }
        var out: [UInt8] = [], n: UInt32 = 0, held = 0
        out.reserveCapacity(all.count / 4 * 3)
        for c in all.dropLast(pad) {
            let v = Self.values[Int(c)]
            guard v != 255 else { return nil }
            (n, held) = (n << 6 | UInt32(v), held + 6)
            if held >= 8 { held -= 8; out.append(UInt8(truncatingIfNeeded: n >> UInt32(held))) }
        }
        self.init(out)
    }
}

/// 不是正确的 UTF-8 时为 nil
func valid(_ bytes: ArraySlice<UInt8>) -> String? { let s = String(decoding: bytes, as: UTF8.self); return s.utf8.elementsEqual(bytes) ? s : nil }

public extension String {
    enum Encoding: Sendable { case utf8, isoLatin1 }
    init?(data: Data, encoding: Encoding) {
        switch encoding {
        case .utf8: guard let s = valid(data.bytes) else { return nil }; self = s
        case .isoLatin1: self = String(String.UnicodeScalarView(data.bytes.map { Unicode.Scalar($0) }))
        }
    }
    func data(using encoding: Encoding) -> Data? {
        switch encoding {
        case .utf8: return Data(utf8)
        case .isoLatin1:
            let all = unicodeScalars.map(\.value)
            return all.allSatisfy { $0 < 256 } ? Data(all.map { UInt8($0) }) : nil
        }
    }
}

public extension StringProtocol {
    /// 按字找，和系统的一样：“é”不算含有“e”
    func contains(_ part: some StringProtocol) -> Bool { has(String(self), String(part)) }
}
func has(_ text: String, _ part: String) -> Bool {
    guard let first = part.first else { return true }
    var rest = text[...]
    while let i = rest.firstIndex(of: first) {
        if rest[i...].starts(with: part) { return true }
        rest = rest[rest.index(after: i)...]
    }
    return false
}

public protocol LocalizedError: Error { var errorDescription: String? { get } }
public extension LocalizedError { var errorDescription: String? { nil } }

public struct UUID: Hashable, Codable, Sendable, CustomStringConvertible, Comparable {
    private var high, low: UInt64
    /// 随机的一种，第 4 版
    public init() {
        high = .random(in: .min ... .max) & ~0xf000 | 0x4000
        low = .random(in: .min ... .max) & ~(3 << 62) | 1 << 63
    }
    public init(uuid u: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)) {
        high = [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7].reduce(0) { $0 << 8 | UInt64($1) }
        low = [u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15].reduce(0) { $0 << 8 | UInt64($1) }
    }
    public init?(uuidString s: String) {
        let all = Array(s.utf8)
        guard all.count == 36 else { return nil }
        var parts: [UInt64] = [0, 0], n = 0
        for (i, c) in all.enumerated() {
            if [8, 13, 18, 23].contains(i) { guard c == 45 else { return nil }; continue }
            guard c < 128, let v = Character(Unicode.Scalar(c)).hexDigitValue else { return nil }
            parts[n / 16] = parts[n / 16] << 4 | UInt64(v)
            n += 1
        }
        (high, low) = (parts[0], parts[1])
    }
    public var uuidString: String {
        let digits = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        for i in 0..<32 {
            if [8, 12, 16, 20].contains(i) { out.append(45) }
            out.append(digits[Int((i < 16 ? high >> UInt64(60 - i * 4) : low >> UInt64(124 - i * 4)) & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }
    public var description: String { uuidString }
    public static func < (a: UUID, b: UUID) -> Bool { (a.high, a.low) < (b.high, b.low) }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        guard let u = UUID(uuidString: try c.decode(String.self)) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Attempted to decode UUID from invalid UUID string.") }
        self = u
    }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(uuidString) }
}

/// 几何内核的模板记着建立时间，这边不用，不去问系统时钟
public struct Date: Hashable, Codable, Sendable {
    public var timeIntervalSinceReferenceDate: Double
    public init() { timeIntervalSinceReferenceDate = 0 }
    public init(timeIntervalSinceReferenceDate t: Double) { timeIntervalSinceReferenceDate = t }
    public init(from decoder: Decoder) throws { timeIntervalSinceReferenceDate = try decoder.singleValueContainer().decode(Double.self) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(timeIntervalSinceReferenceDate) }
}
