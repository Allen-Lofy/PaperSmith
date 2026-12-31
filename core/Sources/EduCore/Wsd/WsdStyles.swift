import CoreBase
/// 按标志位存的原始字段，键是标志位。
struct WsdParts: Equatable, Sendable {
    private var fields: [UInt16: [UInt8]] = [:]
    subscript(bit: UInt16) -> [UInt8]? { get { fields[bit] } set { fields[bit] = newValue } }

    func word(_ bit: UInt16) -> UInt16? { fields[bit].map { UInt16($0[0]) | UInt16($0[1]) << 8 } }
    func long(_ bit: UInt16) -> UInt32? { fields[bit].map { $0.reversed().reduce(0) { $0 << 8 | UInt32($1) } } }
    mutating func set(_ bit: UInt16, word: UInt16?) { fields[bit] = word.map { [UInt8($0 & 0xff), UInt8($0 >> 8)] } }
    mutating func set(_ bit: UInt16, long: UInt32?) { fields[bit] = long.map { v in (0..<4).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } } }
}

/// 文档里的样式表。按编号引用，编号不连续。只保留转换要用的字段，其余读过即弃。
struct WsdStyles: Sendable {
    struct Font: Equatable, Sendable {
        /// 标志位和字段长度，按文件里的先后顺序
        static let layout: [(bits: UInt16, size: Int)] = [
            (2, 4), (4, 4), (8, 4), (0x10, 4), (0x20, 4), (0x30, 2), (0x40, 2), (0x100, 2), (0x200, 2), (0x400, 2), (0x800, 2), (0x1000, 4), (0x2000, 2), (0x4000, 2),
        ]
        var family: UInt16 = 0
        var parts = WsdParts()

        var cjkFamily: UInt16? { get { parts.word(0x400) } set { parts.set(0x400, word: newValue) } }
        var latinFamily: UInt16? { get { parts.word(0x800) } set { parts.set(0x800, word: newValue) } }
        /// 百分之一磅
        var size: Int {
            get { parts.long(0x20).map(Int.init) ?? 1050 }
            set {
                parts.set(0x20, long: UInt32(newValue))
                pairUp()
            }
        }
        /// 0x10、0x20 有一个，后面就一定跟着 0x30
        private mutating func pairUp() {
            if parts[0x10] == nil, parts[0x20] == nil { parts[0x30] = nil } else if parts[0x30] == nil { parts[0x30] = [0, 0] }
        }
        var color: UInt32? { get { parts.long(4) } set { parts.set(4, long: newValue) } }
        /// 粗体 0x10001，斜体 0x20002，0x40000 为公式里的字
        var effects: UInt32 { get { parts.long(2) ?? 0 } set { parts.set(2, long: newValue == 0 ? nil : newValue) } }
        /// 上下偏移，单位同坐标
        var raise: Int { get { parts.word(0x100).map { Int(Int16(bitPattern: $0)) } ?? 0 } set { parts.set(0x100, word: newValue == 0 ? nil : UInt16(bitPattern: Int16(clamping: newValue))) } }
        /// 下划线颜色（出书模板的橙色下划线）
        var underlineColor: UInt32? {
            get { parts.long(0x10) }
            set {
                parts.set(0x10, long: newValue)
                pairUp()
            }
        }
        /// 0x1000 为开关，0xf00 为线型，例：0xd00 波浪线（出书模板）
        var underlineStyle: UInt8 { UInt8((effects >> 8) & 15) }
        var isUnderlined: Bool { effects & 0x1000 != 0 }
        var isBold: Bool { effects & 0x10001 != 0 }
        var isItalic: Bool { effects & 0x20002 != 0 }
    }
    struct Paragraph: Equatable, Sendable {
        /// 位 0–3 类型，4–7 级别，10–12 对齐，13–15 选项列数，16–17 试题类别
        var attributes: UInt32 = 0
        /// 位 1 悬挂缩进，位 0 不改变首行位置，位 12–13 分页
        var flags: UInt16 = 0x1e4
        var indent: UInt16 = 0, tab: UInt16 = 0, bullet: UInt16 = 0, block: UInt16 = 0, dropcap: UInt16 = 0, extraBullet: UInt16 = 0
    }
    struct Bullet: Equatable, Sendable {
        var font: UInt16 = 0
        /// 小于 0x1f 为编号类型，0x1f 和 0x7f 为文字标签，0x20 为无，其余为项目符号
        var mark: UInt16 = 0x20
        /// 低 2 位对齐，0x08 不参与段落动画，0x44 多级编号（0x44 第一级，0x40 中间级，0x04 最末级），0x30 显示几级，0x80 接着前面编号
        var flags: UInt8 = 0
        var isMulti: Bool { flags & 0x44 != 0 }
        var role: NumberFormat.Role { flags & 0x44 == 0x44 ? .first : flags & 0x40 != 0 ? .middle : .last }
        var depth: Int { Int(flags >> 4 & 3) }
        var align: NumberFormat.Align { [.left, .center, .right, .right][Int(flags & 3)] }
        var start = 0
        var prefix = "", suffix = ""
        /// extra 是编号和正文之间的空，字高的百分之几；extraWord 是花边编号
        var extra: UInt8?, extraWord: UInt16?
    }
    struct Block: Equatable, Sendable {
        static let layout: [(bits: UInt16, size: Int)] = [
            (1, 4), (2, 4), (4, 1), (8, 4), (0x10, 1), (0x20, 2), (0x40, 2), (0x80, 2), (0x100, 4), (0x200, 2), (0x400, 2), (0x800, 1), (0x1000, 2), (0x2000, 2),
        ]
        var parts = WsdParts()
        var fillColor: UInt32 { get { parts.long(1) ?? 0 } set { parts.set(1, long: newValue == 0 ? nil : newValue) } }
        /// 每行下面的横线：颜色和线型。线型的样子在 EE 导出的 PDF 里量过，其余编号没试
        var rowLineColor: UInt32? { get { parts.long(2) } set { parts.set(2, long: newValue) } }
        static let rowLineDashes: [UInt8: [Double]] = [1: [2, 2], 2: [6, 3], 3: [8, 2, 2, 2], 4: [8, 2, 2, 2, 2, 2]]
        /// 低 4 位：0 只有底色，1 画边框，2 用花纹字符围一圈
        var kind: UInt8 { parts[0x10]?.first ?? 0 }
        var lineColor: UInt32 { get { parts.long(0x100) ?? 0xff01 } set { parts.set(0x100, long: newValue == 0xff01 ? nil : newValue) } }
        var lineWidth: UInt16 { get { parts.word(0x80) ?? 20 } set { parts.set(0x80, word: newValue) } }
        // 0x20 经 EE 对照确认，圆角半径按“出书模板”近似为 2 毫米。
        static let roundedRadius = 2.0 * 72 / 25.4
        /// 左右、上下的内边距。0x1000、0x2000 是框外上、下的空，样本里没有，照抄不显示
        var padding: UInt16 { get { parts.word(0x200) ?? 400 } set { parts.set(0x200, word: newValue) } }
        var paddingY: UInt16 { get { parts.word(0x400) ?? 0 } set { parts.set(0x400, word: newValue == 0 ? nil : newValue) } }
    }
    /// 单元格四边的线和底色，依次为左、上、右、下（顺序为推断）
    /// 尺寸标注的样式。默认值取自 EE 2.0.8 的程序：等于默认值的不写进文件
    struct Dimension: Equatable, Sendable {
        var color: UInt32 = 0xff01, dash: UInt32 = 0, width = 40.0
        /// 位 0–3 文字靠哪头（1 起点，2 终点），4–5 文字在线的哪边（0 断开线放中间，1 上，2 下），6–7 文字方向（0 总是水平，1 沿着线），
        /// 8、9 不画第一、第二条界线，10、11 不画第一、第二段标注线，16–18 放不下时怎么办，19 相邻的标注用圆点代替箭头
        var options: UInt32 = 0x280050
        var endArrow: UInt16 = 0x301, startArrow: UInt16 = 1
        /// 界线：颜色、线型、粗细，离标注点多远、超出标注线多少；spacing 为几层标注线的间隔
        var sideColor: UInt32 = 0xff01, sideDash: UInt32 = 0, sideWidth = 40.0, spacing = 1600.0, gap = 252.0, overhang = 500.0
    }
    struct CellStyle: Equatable, Sendable { var lines: [Line?] = Array(repeating: nil, count: 6), fill: UInt32? }
    struct Line: Equatable, Sendable { var kind: UInt8, width: UInt8, color: UInt32 }
    /// 形状编号见 BoxLook.Shape，长度单位为 1/400 毫米
    struct Border: Sendable { var shape: UInt16, width: UInt16, paddingX: UInt16, marginX: UInt16, paddingY: UInt16, marginY: UInt16, line: UInt32, fill: UInt32 }
    struct Exam: Sendable { var index: UInt16; var words: [UInt16] }
    struct Image: Equatable, Sendable { var data: Data }
    /// 母版：纸张和页边距
    struct Master: Sendable {
        var numbers: [Int]
        /// 配色方案编号，0xffff 为没有指定
        var scheme: UInt16 = 0xffff
        /// 页面背景，以及首页、偶数页单独用的背景
        var background: [WsdCanvas] = [], first: [WsdCanvas]?, even: [WsdCanvas]?
        var pageNumber: PageNumber?
        /// 左右页的排法等标志，以及装订线宽度（1/400 毫米）
        var layout: UInt32 = 0, gutter = 0
        /// 在文件里的位置：背景、装订线宽度、附加背景的标志连同首页背景。老版本没有后两项
        var backgroundRange = 0..<0, gutterAt: Int?, partsRange = 0..<0, layoutAt: Int?
        /// 整个母版的范围，从类型算起，不含后面的版面；版面个数的位置和最后一个版面的末尾
        var range = 0..<0, formatsAt = 0, formatsEnd = 0
        /// 单双页的左右页边距互换
        var isMirrored: Bool { layout >> 3 & 7 == 1 }
    }
    struct PageNumber: Sendable { var words: [UInt16], text: String }
    struct Format: Sendable { var master: UInt16, background: [WsdCanvas]; var pageNumber: PageNumber? = nil; var range = 0..<0, numberRange = 0..<0 }
    /// at 为在文件里的位置，旧版本补写的没有
    struct Template: Sendable { var paragraph: UInt16, font: UInt16, leading: Int, minimumHeight: Int, feature: UInt32, at: Int? = nil }

    /// 标点压缩：逗号、括号等只占半格
    var halvesPunctuation = false
    var numberSeparator = "."
    /// 公式字号缩放表：一级上下标、二级上下标、一级小号分式、二级小号分式
    var scriptScale = 0.6
    /// 积分号、求和求积等大符号的字号，前两项用在最外层，后两项用在上下标这类缩小的地方（缩放表第 0、1、10、11 项）
    var integralScale = 2.3, sumScale = 1.5, nestedIntegralScale = 2.0, nestedSumScale = 1.5
    var subScriptScale = 0.75
    var smallFractionScale = 0.8
    var nestedSmallFractionScale = 0.9
    /// 公式排版选项位（0x0800 嵌套分式自动缩小，0x2000 根号内，0x4000 填空内，0x8000 分式下间距加宽）
    var fontSheetFlags: UInt32 = 0x0565
    var questionGap: UInt8 = 0
    /// 选项：整行右边预留（0.1 倍基准字高）、列间最小空（0.1 倍基准字高）、选项段上下空（0.1 毫米）
    var optionReserve: UInt8 = 10, optionGap: UInt8 = 10, optionMargin: UInt8 = 10
    /// 选项基准字体编号
    var choiceFont: UInt16 = 0
    var examFlags: UInt16 = 0, spaceFlags: UInt16 = 0
    /// 两组标志、「隐藏类似段落」表在文件里的位置
    var examFlagsAt: Int?, hiddenAt: Int?
    var hidden: [UInt8] = []
    /// 最大的版面编号记在哪里
    var formatLimitAt: Int?
    var edges: [UInt16: WsdEdge] = [:]
    /// 公式里的方框用的边框
    var borders: [UInt16: Border] = [:]
    var labels: [UInt16: UInt16] = [:]
    var fontNames: [UInt16: String] = [:]
    var fonts: [UInt16: Font] = [:]
    var paragraphs: [UInt16: Paragraph] = [:]
    var indents: [UInt16: [Int]] = [:]
    /// 制表位：低 24 位是位置，24–27 位是前导线，28–30 位是对齐方式
    var tabs: [UInt16: [UInt32]] = [:]
    var bullets: [UInt16: Bullet] = [:]
    var dimensions: [UInt16: Dimension] = [:]
    var blocks: [UInt16: Block] = [:]
    var cells: [UInt16: CellStyle] = [:]
    var exams: [UInt16: Exam] = [:]
    var strings: [UInt16: String] = [:]
    var images: [UInt16: Image] = [:]
    var templates: [Template] = []
    var masters: [UInt16: Master] = [:]
    /// 页面引用的是母版下面的版面，这里记版面属于哪个母版
    var formats: [UInt16: Format] = [:]
    /// 配色方案，每个 12 种颜色
    var schemes: [UInt16: [UInt32]] = [:]
    /// 往列表末尾追加时要改的位置：个数、最大序号，以及列表结束处
    struct Slot: Sendable { var count: Int, last: Int?, end: Int; var highest: UInt16 }
    var slots: [String: Slot] = [:]
    /// 字体名列表的结束处。字体表开头依次是字体个数、字体名个数、字体名编号上限
    var fontNamesEnd = 0
    /// 样式表开头两个相同标志的位置
    var flagsAt: Int?
    /// 整张样式表在文件里的位置，以及其中和段落样式无关的几部分和各自的标志
    var range = 0..<0, extras: [(bit: UInt32, range: Range<Int>)] = []
    /// 字体名编号的上限，每个编号都要比它小，否则 EE 打不开
    var fontNameLimit: UInt16 = 0
    /// 每个母版的 7 个数在文件里的位置
    var masterOffsets: [UInt16: Int] = [:]
}

extension WsdReader {
    /// 样式表文件 .ssf 没有开头的字体设置
    mutating func styles(hasSettings: Bool = true) throws -> WsdStyles {
        var s = WsdStyles()
        let begin = position
        if hasSettings { try within("字体设置") { try $0.fontSettings(&s) } }
        var flags: UInt32 = 0xffff_ffff
        if version >= 0x1090528 {
            s.flagsAt = position
            flags = try u32()
            guard try u32() == flags else { throw damaged() }
        }
        // 旧版本写出来的标志里有些位当时还没有含义
        switch version {
        case ..<0x1070614: flags &= 0x13103ffe
        case ..<0x109082c: flags &= 0x13103fff
        case ..<0x200012f: flags &= 0x33103fff
        default: flags &= 0xf311ffff
        }
        func has(_ bit: UInt32) -> Bool { flags & bit != 0 }
        func extra(_ bit: UInt32, from start: Int) { s.extras.append((bit, start..<position)) }

        if version >= 0x2000230, has(0x800) { s.images = try list("图片") { try $0.image() } }
        if has(1) { s.exams = try exams() }
        if has(2) { s.strings = try stringTable() }
        if has(4) { try within("字体") { try $0.fontTable(&s) } }
        if has(8) { s.schemes = try list("配色") { r in try r.skip(4); return try (0..<12).map { _ in try r.u32() } } }
        if has(0x4000) { s.borders = try list("边框") { try $0.border() } }
        if has(0x8000) { s.edges = try list("花边") { try $0.edge() } }
        if has(0x10) { s.cells = try list("单元格样式") { try $0.cellStyle() } }
        if has(0x20) { s.indents = try list("缩进") { try $0.indent() } }
        if has(0x40) { s.tabs = try list("制表位") { r in try (0..<Int(try r.u8())).map { _ in try r.u32() } } }
        if version >= 0x109082b {
            if has(0x2000) { _ = try list("首字下沉") { try $0.skip(6) } }
            if has(0x80) { s.blocks = try list("底框") { try $0.block() } }
        } else if has(0x80) {
            s.blocks = try list("底框") { try $0.oldBlock() }
        }
        if has(0x100) { s.bullets = try list("编号") { try $0.bullet() } }
        if has(0x200) { s.paragraphs = try list("段落样式") { try $0.paragraphStyle() } }
        if has(0x400) { s.dimensions = try list("标注样式") { try $0.dimensionStyle() } }
        if version < 0x2000230, has(0x800) { s.images = try list("图片") { try $0.image() } }
        if has(0x1000) {
            _ = try list("填充") { r in
                let kind = try r.u8()
                if kind != 0 { try r.brush(kind) }
            }
        }
        if has(0x100000) {
            let start = position
            try within("动画角色") { try $0.roleTable() }
            extra(0x100000, from: start)
        }
        if has(0x1000000) {
            let start = position
            s.formatLimitAt = position
            try skip(2)
            extra(0x1000000, from: start)
        }
        if has(0x2000000) {
            let start = position
            s.masters = try list("母版") { r in
                let index = UInt16(r.bytes[r.position - 2]) | UInt16(r.bytes[r.position - 1]) << 8
                s.masterOffsets[index] = r.position + 2
                let begin = r.position
                var master = try r.masterPage()
                (master.range, master.formatsAt) = (begin..<r.position, r.position)
                for _ in 0..<(try r.count16()) { s.formats[try r.u16()] = try r.formatPage(master: index) }
                master.formatsEnd = r.position
                return master
            }
            extra(0x2000000, from: start)
        }
        if has(0x20000000) {
            let start = position
            try within("段落模板") { s.templates = try $0.templates() }
            lists["段落模板"] = (start, position)
        }
        if has(0x40000000) {
            let start = position
            try within("动画列表") { r in
                try r.skip(4)
                for _ in 0..<(try r.count16()) {
                    try r.skip(2)
                    try r.role()
                    try r.skip(4)
                    _ = try r.string()
                }
            }
            extra(0x40000000, from: start)
        }
        if has(0x80000000) {
            while true {
                let bullet = try u16()
                if bullet == 0 { break }
                s.labels[try u16()] = bullet
            }
        }
        if has(0x10000000) {
            let start = position
            let old = try within("文档样式") { try $0.documentStyle(&s) }
            s.templates += old
            extra(0x10000000, from: start)
        }
        // 2.0.8 新增：「隐藏类似段落」
        if has(0x10000) {
            let start = position
            s.hiddenAt = position
            s.hidden = Array(try take(32))
            extra(0x10000, from: start)
        }
        s.range = begin..<position
        for (name, place) in lists { s.slots[name] = slot(from: place.start, to: place.end) }
        return s
    }

    private func slot(from start: Int, to end: Int) -> WsdStyles.Slot {
        func word(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        let isEmpty = word(start) == 0
        return .init(count: start, last: isEmpty ? nil : start + 2, end: end, highest: isEmpty ? 0 : word(start + 2))
    }

    /// 样式列表：个数、最大序号，之后每项前面带自己的序号。
    private mutating func list<T>(_ name: String, _ item: (inout WsdReader) throws -> T) throws -> [UInt16: T] {
        try within(name) { r in
            let start = r.position
            defer { r.lists[name] = (start, r.position) }
            let count = try r.count16()
            var result: [UInt16: T] = [:]
            guard count > 0 else { return result }
            let last = try r.u16()
            for _ in 0..<count {
                let index = try r.u16()
                guard index <= last else { throw r.damaged() }
                result[index] = try item(&r)
            }
            return result
        }
    }

    private mutating func fontSettings(_ s: inout WsdStyles) throws {
        for _ in 0..<11 { try skip(Int(try u8()) * 2 + 2) }
        let scales = try (0..<18).map { _ in try u16() }
        // 前 10 项用在最外层，后 8 项用在缩小的地方，单位为百分比
        func big(_ n: Int, _ old: Double) -> Double { (50...400).contains(scales[n]) ? Double(scales[n]) / 100 : old }
        (s.integralScale, s.sumScale) = (big(0, s.integralScale), big(1, s.sumScale))
        (s.nestedIntegralScale, s.nestedSumScale) = (big(10, s.nestedIntegralScale), big(11, s.nestedSumScale))
        if (30...100).contains(scales[2]) { s.scriptScale = Double(scales[2]) / 100 }
        if (30...100).contains(scales[5]) { s.smallFractionScale = Double(scales[5]) / 100 }
        if (30...100).contains(scales[12]) { s.subScriptScale = Double(scales[12]) / 100 }
        if (30...100).contains(scales[15]) { s.nestedSmallFractionScale = Double(scales[15]) / 100 }
        if version < 0x1090528 { try skip(version >= 0x106070b ? 8 : 4) }
        // 公式排版选项位
        s.fontSheetFlags = try u32()
        try skip(2 + 8 + (version >= 0x2000735 ? 4 : 0) + 4)
        // 0x02 为标点压缩，0x800 为多级编号用横线隔开，其余位的含义未解
        let options = try u16()
        s.halvesPunctuation = options & 2 != 0
        s.numberSeparator = options & 0x800 != 0 ? "-" : "."
        try skip(2)
        // 行首行尾禁则
        try skip(1)
        for _ in 0..<4 where try u16() == 2 {
            let a = Int(try u16()), b = Int(try u16())
            try skip((a + b) * 2)
        }
    }

    private mutating func border() throws -> WsdStyles.Border {
        .init(shape: try u16(), width: try u16(), paddingX: try u16(), marginX: try u16(), paddingY: try u16(), marginY: try u16(), line: try u32(), fill: try u32())
    }

    private mutating func fontTable(_ s: inout WsdStyles) throws {
        let start = position
        defer { lists["字体"] = (start, position) }
        let count = try count16()
        guard count > 0 else { return }
        let names = try count16()
        s.fontNameLimit = try u16()
        for _ in 0..<names {
            let index = try u16()
            s.fontNames[index] = try string()
            if version >= 0x106070b { _ = try string() }
        }
        s.fontNamesEnd = position
        try skip(2)
        for _ in 0..<count {
            let index = try u16()
            s.fonts[index] = try font()
        }
    }

    /// 按标志位依次读出原始字段。字段含义不全知道，原样留着，写回时照抄。
    private mutating func parts(_ bits: UInt16, _ table: [(bits: UInt16, size: Int)]) throws -> WsdParts {
        var parts = WsdParts()
        for (bit, size) in table where bits & bit != 0 { parts[bit] = Array(try take(size)) }
        return parts
    }

    private mutating func font() throws -> WsdStyles.Font {
        let bits = try u16()
        var f = WsdStyles.Font()
        f.family = try u16()
        f.parts = try parts(bits, WsdStyles.Font.layout)
        return f
    }

    private mutating func image() throws -> WsdStyles.Image {
        try skip(4)
        let size = try count32()
        let data = Data(try take(size))
        if version >= 0x106070b { try skip(4) }
        return WsdStyles.Image(data: data)
    }

    private mutating func exams() throws -> [UInt16: WsdStyles.Exam] {
        try within("试题表") { r in
            var result: [UInt16: WsdStyles.Exam] = [:]
            let count = try r.count16()
            guard count > 0 else { return result }
            try r.skip(2)
            for _ in 0..<count {
                let index = try r.u16(), bits = try r.u8()
                try r.skip(16)
                var words: [UInt16] = []
                for bit: UInt8 in [1, 2, 4] { words.append(bits & bit != 0 ? try r.u16() : 0) }
                result[index] = .init(index: index, words: words)
            }
            return result
        }
    }

    private mutating func stringTable() throws -> [UInt16: String] {
        try within("字符串表") { r in
            var result: [UInt16: String] = [:]
            let count = try r.count32()
            guard count > 0 else { return result }
            try r.skip(4)
            for _ in 0..<count {
                let length = try r.count32(), index = try r.u16()
                result[index] = try r.characters(length)
            }
            return result
        }
    }

    private mutating func cellStyle() throws -> WsdStyles.CellStyle {
        var style = WsdStyles.CellStyle()
        let bits = try u16()
        if bits & 0x4000 != 0 { style.fill = try u32() }
        for side in 0..<6 {
            // 0 没有线，1 自己写出来，2 起表示和前面第几条边相同
            let code = switch side {
            case 0: Int(bits & 1)
            case 1, 2: Int(bits >> (side * 2 - 1) & 3)
            default: Int(bits >> (side * 3 - 4) & 7)
            }
            if code == 1 { style.lines[side] = .init(kind: try u8(), width: try u8(), color: try u32()) }
            if code > 1, code - 2 < side { style.lines[side] = style.lines[code - 2] }
        }
        return style
    }

    private mutating func indent() throws -> [Int] {
        let bits = try u8()
        return try (0..<6).map { bits & (1 << $0) != 0 ? try i16() : 0 }
    }

    private mutating func bullet() throws -> WsdStyles.Bullet {
        var b = WsdStyles.Bullet()
        let bits = try u8()
        if bits & 1 != 0 { b.font = try u16() }
        if bits & 2 != 0 { b.mark = try u16() }
        if bits & 4 != 0 { b.flags = try u8() } else { b.flags = version < 0x109092d ? 1 : 0 }
        var start: UInt16 = 0
        if bits & 8 != 0 { start = version >= 0x107010e ? try u16() : UInt16(try u8()) }
        if bits & 0x10 != 0 { b.extra = try u8() }
        if bits & 0x20 != 0 { b.prefix = try string() }
        if bits & 0x40 != 0 { b.suffix = try string() }
        if bits & 0x80 != 0 { b.extraWord = try u16() }
        // 旧版本把标志放在起始编号的高四位
        if version < 0x200012f {
            b.flags = b.flags & 0xf | UInt8(start >> 12) << 4
            start &= 0xfff
        }
        b.start = Int(start & 0x7fff)
        return b
    }

    private mutating func block() throws -> WsdStyles.Block {
        let bits = try u16()
        return WsdStyles.Block(parts: try parts(bits, WsdStyles.Block.layout))
    }

    private mutating func oldBlock() throws -> WsdStyles.Block {
        var b = WsdStyles.Block()
        let bits = try u16()
        for bit in 0..<3 where bits & (1 << bit) != 0 { try skip(2) }
        if bits & 8 != 0 { b.fillColor = try u32() }
        if bits & 0x10 != 0 { b.rowLineColor = try u32() }
        for (bit, size) in [(0x20, 1), (0x40, 4), (0x80, 1), (0x100, 2), (0x200, 2), (0x400, 2), (0x800, 4), (0x1000, 2), (0x2000, 2)] where bits & UInt16(bit) != 0 {
            try skip(size)
        }
        return b
    }

    private mutating func paragraphStyle() throws -> WsdStyles.Paragraph {
        var p = WsdStyles.Paragraph()
        let bits = try u8()
        if version >= 0x109082b {
            p.attributes = try u32()
            if bits & 1 != 0 { p.flags = try u16() }
            if bits & 2 != 0 { p.indent = try u16() }
            if bits & 4 != 0 { p.tab = try u16() }
            if bits & 8 != 0 { p.bullet = try u16() }
            if bits & 0x10 != 0 { p.block = try u16() }
            if bits & 0x20 != 0 { p.dropcap = try u16() }
            if bits & 0x40 != 0 { p.extraBullet = try u16() }
            return p
        }
        // 老格式把对齐、级别、类型分开写，这里拼成和新格式一样的位
        p.attributes = 0x400
        if bits & 1 != 0 { p.flags = try u16() }
        if bits & 2 != 0 {
            let v = UInt32(try u8())
            p.attributes = (v & 7) << 10 | ((v >> 4) & 3) << 8
        }
        if bits & 4 != 0 { p.indent = try u16() }
        if bits & 8 != 0 { p.tab = try u16() }
        if bits & 0x10 != 0 { p.bullet = try u16() }
        if bits & 0x20 != 0 { p.block = try u16() }
        if bits & 0x40 != 0 { p.attributes |= UInt32(min(try u8() & 0xf, 7)) << 4 }
        if bits & 0x80 != 0 {
            let v = UInt32(try u8())
            var kind = v & 0xf
            if kind > 10 { kind = 0 }
            if kind == 4 { kind = 1 } else if (1...3).contains(kind) { kind += 1 }
            p.attributes |= kind
            if v & 0x80 != 0 { p.attributes |= 0x10000; try skip(2) }
        }
        return p
    }

    private mutating func dimensionStyle() throws -> WsdStyles.Dimension {
        // 类型号对应的字段数：横纵标注最多，其次双线、单线、纯文字
        let kinds: [UInt8: Int] = [1: 3, 2: 3, 3: 2, 4: 1, 6: 1, 7: 1, 8: 1, 9: 1, 10: 1, 11: 0, 12: 1, 13: 0, 14: 1, 15: 1]
        guard let level = kinds[try u8()] else { throw damaged() }
        let bits = try u16()
        func has(_ bit: UInt16, _ least: Int = 0) -> Bool { level >= least && bits & bit != 0 }
        var s = WsdStyles.Dimension()
        // 只有箭头没有第二头的几种（引线、序号等）只在开头画箭头
        if level < 2 { s.startArrow = 0 }
        if has(1) { s.dash = UInt32(try u8()) }
        if has(2) { s.color = try u32() }
        if has(4) { s.width = Double(try u16()) }
        if has(0x10) { s.options = try u32() }
        if has(0x20) { try skip(4) }
        if has(0x40, 1) { s.endArrow = try u16() }
        if has(0x80, 2) { s.startArrow = UInt16(try u8()) }
        if has(0x100, 3) { s.sideDash = UInt32(try u8()) }
        if has(0x200, 3) { s.sideColor = try u32() }
        if has(0x400, 3) { s.spacing = Double(try u16()) }
        if has(0x800, 3) { s.sideWidth = Double(try u16()) }
        if has(0x1000, 3) { s.gap = Double(try u16()) }
        if has(0x2000, 3) { s.overhang = Double(try u16()) }
        return s
    }

    // MARK: 动画

    private mutating func roleTable() throws {
        let count = try count32()
        guard count > 0 else { return }
        try skip(4)
        for _ in 0..<count { try skip(2); try role() }
    }

    private mutating func role() throws {
        try skip(4 + 4)
        try skip(Int(try u8()) * 2)
        for _ in 0..<(try count16()) { try skip(2); try film() }
        _ = try matrix()
    }

    private mutating func film() throws {
        try skip(8)
        for _ in 0..<(try count16()) {
            let kind = try u16()
            guard kind == 1 || kind == 2 else { throw damaged() }
            try skip(8)
            try skip(version >= 0x107010e ? 8 : 4)
            if version >= 0x1070613, version <= 0x200002e {
                for _ in 0..<(try count16()) {
                    try skip(2)
                    for _ in 0..<(try count16()) { _ = try segments([]) }
                }
            }
            if kind == 1 { try skip(4); continue }
            _ = try matrix()
            try skip(8 + 4)
            try skip(Int(try u16()) * 8)
        }
        try skip(8)
        try skip(version >= 0x107010e ? 12 : 8)
    }

    // MARK: 段落模板和文档样式

    private mutating func templates() throws -> [WsdStyles.Template] {
        let count = try count16()
        let old = version < 0x200012f
        guard count > 0 else { return [] }
        if old { try skip(2) }
        return try (0..<count).map { _ in
            if old { try skip(2) }
            let at = position, paragraph = try u16(), font = try u16(), leading = try i16(), minimumHeight = try i16()
            if version >= 0x2000432 { try skip(2) }
            return .init(paragraph: paragraph, font: font, leading: leading, minimumHeight: minimumHeight, feature: try u32(), at: at)
        }
    }

    mutating func oldTemplates(_ count: Int) throws -> [WsdStyles.Template] {
        try (0..<count).map { _ in
            let paragraph = try u16(), font = try u16()
            guard version > 0x1080318 else { return .init(paragraph: paragraph, font: font, leading: 0, minimumHeight: 0, feature: 0) }
            try skip(2)
            _ = try string()
            return .init(paragraph: paragraph, font: font, leading: try i16(), minimumHeight: try i16(), feature: 0)
        }
    }

    private mutating func documentStyle(_ styles: inout WsdStyles) throws -> [WsdStyles.Template] {
        var old: [WsdStyles.Template] = []
        if version >= 0x1090326 {
            if version >= 0x109092d, position + 8 <= bytes.count { (styles.optionReserve, styles.optionGap, styles.optionMargin) = (bytes[position + 1], bytes[position + 6], bytes[position + 7]) }
            if version >= 0x109092d { styles.examFlagsAt = position + 10 }
            (styles.questionGap, styles.examFlags, styles.spaceFlags, styles.choiceFont) = try examStyle()
            // 更早的文件没有试题间距，EE 按 2 毫米排（在 1.9.7.42 的文件里量过）
            if version < 0x109092d { styles.questionGap = 20 }
            if version <= 0x109072a { old = try oldTemplates(11) }
        } else if version >= 0x1080319, version <= 0x1080923 {
            if version >= 0x1080620 {
                try skip(12)
                _ = try string()
                _ = try string()
            } else {
                try skip(8)
            }
        }
        if version >= 0x109082c { try skip(4) }
        return old
    }

    @discardableResult
    mutating func examStyle() throws -> (UInt8, UInt16, UInt16, UInt16) {
        var result: (UInt8, UInt16, UInt16, UInt16) = (0, 0, 0, 0)
        if version >= 0x109092d {
            let gap = try u8()
            try skip(9)
            let examFlags = try u16(), spaceFlags = try u16()
            try skip(2)
            // 连续 5 个 u16 字体样式编号，第 2 个是选项基准字体
            _ = try u16()
            let choiceFont = try u16()
            try skip(6)
            result = (gap, examFlags, spaceFlags, choiceFont)
            if version < 0x2000432 { try skip(4) }
            try skip(16 + 4)
        } else {
            try skip(12)
            if version >= 0x1090326 { try skip(4 + 8 + 12) }
        }
        for _ in 0..<(version >= 0x1090326 ? 6 : 4) { _ = try string() }
        return result
    }
}
