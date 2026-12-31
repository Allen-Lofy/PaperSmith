import CoreBase
/// 写 zip 包，Word 文件就是一个 zip。不支持超过 4 GB。
struct Zip {
    private var body = Data(), directory = Data(), count: UInt16 = 0

    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
    }

    static func crc(_ data: Data) -> UInt32 { ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) } }

    /// 压缩后没有变小时返回 nil，照原样存
    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        let out = Deflate.pack([UInt8](data))
        return out.count < data.count ? Data(out) : nil
    }

    mutating func add(_ name: String, _ data: Data) {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16(v >> 16 & 0xFFFF) }
        let packed = Self.deflate(data), path = Array(name.utf8), offset = body.count
        // 文件名用 UTF-8；时间固定为 1980-01-01，同样的内容导出结果相同
        let common = u16(20) + u16(0x0800) + u16(packed == nil ? 0 : 8) + u16(0) + u16(0x21)
            + u32(bits32(Self.crc(data))) + u32(packed?.count ?? data.count) + u32(data.count) + u16(path.count) + u16(0)
        body.append(contentsOf: u32(0x04034B50) + common + path)
        body.append(packed ?? data)
        directory.append(contentsOf: u32(0x02014B50) + u16(20) + common + u16(0) + u16(0) + u16(0) + u32(0) + u32(offset) + path)
        count += 1
    }

    var data: Data {
        func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        return body + directory + bytes(UInt32(0x06054B50)) + bytes(UInt32(0)) + bytes(count) + bytes(count)
            + bytes(UInt32(directory.count)) + bytes(UInt32(body.count)) + bytes(UInt16(0))
    }
}

/// 读 zip 包。只认不压缩和 deflate 两种，Word 文件只用这两种。
struct Unzip {
    enum Failure: LocalizedError {
        case notZip, damaged(String)
        var errorDescription: String? {
            switch self {
            case .notZip: "不是 Word 2007 以后的 .docx 文件；旧的 .doc 请先在 Word 里另存为 .docx"
            case .damaged(let name): "文件已损坏，读不出“\(name)”"
            }
        }
    }
    private struct Entry { var method: Int, packed: Int, size: Int, offset: Int }
    /// 单个文件解开后的上限，防止恶意文件占满内存；deflate 最多压缩到千分之一左右
    private static let limit = 400 << 20
    private let bytes: [UInt8]
    private var entries: [String: Entry] = [:]

    private func number(_ at: Int, _ count: Int) -> Int? {
        guard at >= 0, at + count <= bytes.count else { return nil }
        return (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        // 目录的位置写在文件末尾，后面最多跟 64 KB 注释
        guard let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65535), by: -1).first(where: { number($0, 4) == 0x06054B50 }),
              let count = number(end + 10, 2), var at = number(end + 16, 4) else { throw Failure.notZip }
        for _ in 0..<count {
            guard number(at, 4) == 0x02014B50, let method = number(at + 10, 2), let packed = number(at + 20, 4), let size = number(at + 24, 4),
                  let name = number(at + 28, 2), let extra = number(at + 30, 2), let comment = number(at + 32, 2), let offset = number(at + 42, 4), at + 46 + name <= bytes.count else { throw Failure.damaged("目录") }
            let title = String(decoding: bytes[(at + 46)..<(at + 46 + name)], as: UTF8.self)
            entries[title] = Entry(method: method, packed: packed, size: size, offset: offset)
            at += 46 + name + extra + comment
        }
    }

    /// 没有这个文件时返回 nil
    func file(_ name: String) throws -> Data? {
        guard let entry = entries[name] else { return nil }
        guard number(entry.offset, 4) == 0x04034B50, let a = number(entry.offset + 26, 2), let b = number(entry.offset + 28, 2), entry.size <= Self.limit, entry.size <= max(entry.packed * 1100, 1024) else { throw Failure.damaged(name) }
        let start = entry.offset + 30 + a + b
        guard start + entry.packed <= bytes.count else { throw Failure.damaged(name) }
        if entry.method == 0 { return Data(bytes[start..<(start + entry.packed)]) }
        guard entry.method == 8 else { throw Failure.damaged(name) }
        guard entry.size > 0 else { return Data() }
        guard let out = Deflate.unpack(bytes[start..<(start + entry.packed)], size: entry.size) else { throw Failure.damaged(name) }
        return Data(out)
    }
}
