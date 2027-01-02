import CoreBase
/// 读 .wsd 时的错误。位置写进提示，方便对照是哪种内容读不了。
public enum WsdError: LocalizedError, Equatable {
    case notWsd, tooOld(UInt32), tooNew(UInt32), locked
    case damaged(String, Int)
    case unsupported(String, Int)

    public var errorDescription: String? {
        switch self {
        case .notWsd: "这不是 EduEditer 的文档。"
        case .tooOld(let v): "这个文档由很早的 EduEditer（\(Self.name(v))）保存，请先在新版 EduEditer 里打开并另存。"
        case .tooNew(let v): "这个文档由更新的 EduEditer（\(Self.name(v))）保存，格式有变化，本软件还读不了。"
        case .locked: "这个文档设了密码，请先在 EduEditer 里去掉密码再打开。"
        case .damaged(let part, let at): "文档在“\(part)”处读不下去了（第 \(at) 字节），可能已损坏。"
        case .unsupported(let part, let at): "文档里有还不支持的内容：\(part)（第 \(at) 字节）。"
        }
    }

    static func name(_ v: UInt32) -> String { [24, 16, 8, 0].map { String((v >> $0) & 0xff) }.joined(separator: ".") }
}

/// 顺序读取器。.wsd 没有长度字段，每一项都要按类型读完才能知道下一项在哪里。
struct WsdReader {
    let bytes: [UInt8]
    private(set) var position = 0
    var version: UInt32 = 0
    /// 正在读的内容，出错时用来说明位置
    var path: [String] = []
    /// 公式框、单元格互相嵌套的层数，防止坏文件无限嵌套
    var depth = 0
    /// 各样式列表的起止位置
    var lists: [String: (start: Int, end: Int)] = [:]
    /// 页面个数的位置
    var pageCountAt = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    var remaining: Int { bytes.count - position }
    func damaged() -> WsdError { .damaged(path.last ?? "文档", position) }
    func unsupported(_ what: String) -> WsdError { .unsupported(what, position) }

    mutating func skip(_ count: Int) throws { _ = try take(count) }
    mutating func move(to place: Int) throws {
        guard bytes.indices.contains(place) else { throw damaged() }
        position = place
    }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= remaining else { throw damaged() }
        defer { position += count }
        return bytes[position..<position + count]
    }

    mutating func u8() throws -> UInt8 { try take(1).first! }
    mutating func u16() throws -> UInt16 {
        let b = try take(2)
        return UInt16(b[b.startIndex]) | UInt16(b[b.startIndex + 1]) << 8
    }
    mutating func u32() throws -> UInt32 { UInt32(try u16()) | UInt32(try u16()) << 16 }
    mutating func i16() throws -> Int { Int(Int16(bitPattern: try u16())) }
    mutating func i32() throws -> Int { Int(Int32(bitPattern: try u32())) }
    mutating func float() throws -> Double { Double(Float(bitPattern: try u32())) }

    mutating func words(_ count: Int) throws -> [UInt16] {
        guard count >= 0, count * 2 <= remaining else { throw damaged() }
        return try (0..<count).map { _ in try u16() }
    }
    mutating func characters(_ count: Int) throws -> String { String(decoding: try words(count), as: UTF16.self) }

    /// 带长度的字符串：FF FE FF，长度不够一个字节时逐级放大。
    mutating func string() throws -> String {
        guard try u8() == 0xff, try u16() == 0xfffe else { throw damaged() }
        var count = Int(try u8())
        if count == 0xff {
            count = Int(try u16())
            if count == 0xffff { count = Int(try u32()) }
        }
        return try characters(count)
    }

    /// 个数，至少要够每项一个字节，避免坏数据申请过多内存。
    mutating func count16() throws -> Int { try checked(Int(try u16())) }
    mutating func count32() throws -> Int { try checked(try i32()) }
    private func checked(_ n: Int) throws -> Int {
        guard n >= 0, n <= remaining else { throw damaged() }
        return n
    }

    mutating func within<T>(_ name: String, _ body: (inout WsdReader) throws -> T) throws -> T {
        path.append(name)
        depth += 1
        guard depth < 200 else { throw damaged() }
        let result = try body(&self)
        depth -= 1
        path.removeLast()
        return result
    }

    /// 变换矩阵，只写和单位矩阵不同的项。
    mutating func matrix() throws -> WsdMatrix {
        let bits = try u8()
        var m = WsdMatrix()
        if bits & 1 != 0 { m.a = try float() }
        if bits & 2 != 0 { m.b = try float() }
        if bits & 4 != 0 { m.c = try float() }
        if bits & 8 != 0 { m.d = try float() }
        if bits & 0x10 != 0 { m.x = try float() }
        if bits & 0x20 != 0 { m.y = try float() }
        return m
    }
}

struct WsdMatrix: Equatable, Sendable { var a = 1.0, b = 0.0, c = 0.0, d = 1.0, x = 0.0, y = 0.0 }
