import CoreBase
/// 解析后的 .wsd / .tpl，两者格式相同。
struct WsdFile: Sendable {
    /// 文件末尾形态（只用于完整 .wsd / .tpl 文件，不用于 .ssf 或片段数据）
    enum Ending: Equatable, Sendable {
        /// 刚好读到文件末尾（1.x 常见；2.0 缺失 8 字节尾时也落在此处）
        case none
        /// 1.9.9.45 部分文件末尾多出的 4 字节 0（EE 自己不读）
        case legacyZero
        /// 2.0 合法文件尾：u32 文件总长（与字节数一致）+ u32 结束标志 0xFFFFFFFF
        case lengthMarker
        /// 未识别或校验不符的尾部字节数（原样保留，绝不静默截断）
        case extra(Int)
    }

    var version: UInt32
    /// 文档属性：标题、作者等
    var properties: [String]
    var styles: WsdStyles
    var pages: [WsdPage]
    private(set) var pageCountAt = 0
    /// 末尾形态
    var ending: Ending
    /// 没读完的字节数，正常为 0
    var leftover: Int

    static func matches(_ data: Data) -> Bool { data.prefix(8).elementsEqual([0] + Array("WSTUDIO".utf8)) }

    /// 只有样式表（.ssf 不走完整文件尾校验）
    init(version: UInt32, styles: WsdStyles) { (self.version, properties, self.styles, pages, ending, leftover) = (version, [], styles, [], .none, 0) }

    init(_ data: Data) throws {
        guard Self.matches(data) else { throw WsdError.notWsd }
        var r = WsdReader(data)
        try r.skip(8)
        r.version = try r.u32()
        guard r.version >= 0x107020f else { throw WsdError.tooOld(r.version) }
        // 2.0.9 的图片和段落模板换了写法
        guard r.version < 0x2000938 else { throw WsdError.tooNew(r.version) }
        // 文档标志：0x10 锁定参考线、0x20 隐藏参考线、0x100 整页视图、0x200 单页视图
        try r.skip(4)
        // 不为零表示文件加了密码，不打开
        guard try r.u32() == 0 else { throw WsdError.locked }

        version = r.version
        properties = try (0..<8).map { _ in try r.string() }
        if version >= 0x1090125, try r.u32() & 0x20 != 0 {
            try r.skip(16 + 4)
            _ = try r.string()
        }
        try r.skip(5)
        styles = try r.within("样式表") { try $0.styles() }
        if version >= 0x1080317, version < 0x1090326 {
            if version >= 0x1090124 { try r.examStyle() }
            styles.templates += try r.oldTemplates(9)
        }
        if version <= 0x1080621 { try r.skip(Int(try r.u16()) * 2) }
        if version < 0x1090125 { try r.skip(4) }
        try r.skip(6)
        pages = try r.pages()
        pageCountAt = r.pageCountAt
        if version < 0x1090528 { try r.skip(4) }
        try r.within("文档末尾") { r in
            try r.skip(0x18)
            try r.pageNumber()
            // 只有这两个版本写这份列表（填空线方案）
            guard r.version == 0x2000836 || r.version == 0x2000837 else { return }
            for _ in 0..<(try r.count32()) { _ = try r.string(); try r.skip(8) }
        }
        ending = try r.ending(size: data.count)
        leftover = r.remaining
    }
}

extension WsdReader {
    /// 核对文件最后的几个字节（不把 2.0 规则套到 1.x，也不用于 .ssf 或剪贴板片段）。
    /// EE 2.0.8 在末尾写 u32 文件总长 + u32 0xFFFFFFFF，读的时候到页码、填空线方案为止。
    /// 这里只消费合法尾部，异常或未知字节留给上层只读保护。
    @discardableResult
    mutating func ending(size: Int) throws -> WsdFile.Ending {
        if version < 0x2000000 {
            if remaining == 0 { return .none }
            // 1.9.9.45 的部分文件末尾多一个 0，EE 自己也不读
            if remaining == 4 {
                guard try u32() == 0 else { throw damaged() }
                return .legacyZero
            }
            return .extra(remaining)
        }
        if remaining == 0 { return .none }
        if remaining == 8 {
            var probe = self
            let length = try probe.u32(), marker = try probe.u32()
            if Int(length) == size && marker == 0xffff_ffff {
                self = probe
                return .lengthMarker
            }
        }
        return .extra(remaining)
    }
}
