import CoreBase
/// 把文字、公式和样式编码成 .wsd 的字节，写法和 WsdReader 一一对应。只写 2.0.1.47 及以后的格式。
struct WsdWriter {
    /// 更早的版本字段不同，打开后只能另存
    static let oldestVersion: UInt32 = 0x200012f

    var version: UInt32
    private(set) var bytes: [UInt8] = []

    init(version: UInt32) { self.version = version }

    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u16(_ v: UInt16) { bytes += [UInt8(v & 0xff), UInt8(v >> 8)] }
    mutating func u32(_ v: UInt32) { u16(UInt16(v & 0xffff)); u16(UInt16(v >> 16)) }
    mutating func i16(_ v: Int) { u16(UInt16(bitPattern: Int16(clamping: v))) }
    mutating func i32(_ v: Int) { u32(UInt32(bitPattern: Int32(clamping: v))) }
    mutating func raw(_ data: some Sequence<UInt8>) { bytes += data }
    mutating func characters(_ s: String) { for c in s.utf16 { u16(c) } }

    mutating func string(_ s: String) {
        let count = s.utf16.count
        raw([0xff, 0xfe, 0xff])
        if count < 0xff { u8(UInt8(count)) } else if count < 0xffff { u8(0xff); u16(UInt16(count)) } else { u8(0xff); u16(0xffff); i32(count) }
        characters(s)
    }

    // MARK: 文字

    mutating func text(_ line: WsdLine) {
        u16(line.font)
        i32(line.atoms.count)
        for atom in line.atoms {
            switch atom {
            case .char(let c, _): u16(c)
            case .object(let o): u16(o.marker)
            }
        }
        // 和读取时相同：小于这个值的是控制字符。先写普通字符的字体分组，再依次写对象和控制字符
        let limit: UInt16 = version >= 0x2000634 ? 9 : 0x20
        var runs: [(count: UInt16, font: UInt16)] = []
        for atom in line.atoms {
            guard case .char(let c, let font) = atom, c >= limit else { continue }
            if let last = runs.last, last.font == font, last.count < 0xffff { runs[runs.count - 1].count += 1 } else { runs.append((1, font)) }
        }
        for run in runs { u16(run.count); u16(run.font) }
        for atom in line.atoms {
            switch atom {
            case .char(let c, let font): if c < limit { u16(font) }
            case .object(let o): object(o)
            }
        }
    }

    mutating func box(_ box: WsdBox) {
        u16(box.flags)
        i32(box.lines.count)
        for line in box.lines { text(line); u16(line.tail) }
        raw(box.tail)
    }

    /// 只编码公式和各种占位；画布、表格等由调用者直接照抄原字节。
    mutating func object(_ o: WsdObject) {
        u16(o.kind)
        guard o.kind != WsdKind.bookmark else { return raw(o.tail) }
        guard !WsdKind.keptAsIs.contains(o.kind) else { return raw(o.tail) }
        u16(o.font)
        u16(o.flags)
        if WsdKind.hasBoxes(o.kind) {
            u8(UInt8(o.boxes.count))
            for box in o.boxes { self.box(box) }
        }
        raw(o.tail)
    }

    mutating func paragraph(_ line: WsdLine) {
        text(line)
        u16(line.style | (line.extra.flag == nil ? 0 : 0x8000))
        i16(line.leading)
        if let flag = line.extra.flag { u8(flag) }
        paragraphEnd(line)
    }

    /// 段落样式后面的部分，新格式的文件和剪贴板一样
    mutating func paragraphRest(_ line: WsdLine) {
        i16(line.leading)
        paragraphEnd(line)
    }

    private mutating func paragraphEnd(_ line: WsdLine) {
        i16(line.minimumHeight)
        if version >= 0x2000432 { raw(line.extra.spacing.isEmpty ? [0, 0, 0, 0] : line.extra.spacing) }
        u8((line.extra.first == nil ? 0 : 1) | (line.exam == nil ? 0 : 2) | (line.extra.last == nil ? 0 : 4))
        for word in [line.extra.first, line.exam, line.extra.last] { if let word { u16(word) } }
    }

    // MARK: 样式

    private mutating func parts(_ parts: WsdParts, _ layout: [(bits: UInt16, size: Int)], head: UInt16? = nil) {
        u16(layout.reduce(0) { parts[$1.bits] != nil && $1.bits != 0x30 ? $0 | $1.bits : $0 })
        if let head { u16(head) }
        for (bit, _) in layout { if let field = parts[bit] { raw(field) } }
    }

    mutating func font(_ f: WsdStyles.Font) { parts(f.parts, WsdStyles.Font.layout, head: f.family) }
    mutating func block(_ b: WsdStyles.Block) { parts(b.parts, WsdStyles.Block.layout) }

    mutating func indent(_ values: [Int]) {
        u8(values.enumerated().reduce(0) { $1.element == 0 ? $0 : $0 | 1 << UInt8($1.offset) })
        for v in values where v != 0 { i16(v) }
    }

    mutating func tabs(_ values: [UInt32]) {
        u8(UInt8(values.count))
        values.forEach { u32($0) }
    }

    mutating func paragraphStyle(_ p: WsdStyles.Paragraph) {
        let words = [p.flags, p.indent, p.tab, p.bullet, p.block, p.dropcap, p.extraBullet]
        func isWritten(_ i: Int) -> Bool { i == 0 ? words[0] != 0x1e4 : words[i] != 0 }
        u8(words.indices.reduce(0) { isWritten($1) ? $0 | 1 << UInt8($1) : $0 })
        u32(p.attributes)
        for i in words.indices where isWritten(i) { u16(words[i]) }
    }

    mutating func bullet(_ b: WsdStyles.Bullet) {
        var bits: UInt8 = 0
        if b.font != 0 { bits |= 1 }
        if b.mark != 0x20 { bits |= 2 }
        if b.flags != 0 { bits |= 4 }
        if b.start != 0 { bits |= 8 }
        if b.extra != nil { bits |= 0x10 }
        if !b.prefix.isEmpty { bits |= 0x20 }
        if !b.suffix.isEmpty { bits |= 0x40 }
        if b.extraWord != nil { bits |= 0x80 }
        u8(bits)
        if bits & 1 != 0 { u16(b.font) }
        if bits & 2 != 0 { u16(b.mark) }
        if bits & 4 != 0 { u8(b.flags) }
        if bits & 8 != 0 { u16(UInt16(b.start)) }
        if let extra = b.extra { u8(extra) }
        if bits & 0x20 != 0 { string(b.prefix) }
        if bits & 0x40 != 0 { string(b.suffix) }
        if let word = b.extraWord { u16(word) }
    }
}
