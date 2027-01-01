import CoreBase
/// .wsd 样式表里的动画列表（默认动画），规则见 wsd-format.md。
/// 时间按帧记，每秒 25 帧。没改过的条目原样写回；本软件没有的（退场、被动触发、单元格）只保留，不显示。
struct WsdPlay: Sendable {
    struct Item: Sendable { var feature: UInt32, rule: PlayRule?, bytes: [UInt8] }
    static let frames = 25.0, offFlag: UInt32 = 0x10000
    /// 没有列表时标志是 nil
    var flags: UInt32?
    var items: [Item] = []

    // MARK: 特征码

    private static let isOn: UInt32 = 0x8000_0000, piece: UInt32 = 0x8000
    /// 和默认动画有关的几位：种类、级别、题的类别
    static func key(_ feature: UInt32) -> UInt32 { feature & 0xffff }
    private static let kinds: [ParagraphKind] = [
        .body, .bigTitle, .heading1, .heading2, .heading3, .smallTitle, .subtitle, .appendix, .stem, .answer, .analysis, .space, .options, .special, .contents, .questionTitle,
    ]
    private static let pieces: [UInt32: PlayRule.Piece] = [0x10: .fill, 0x30: .box, 0x80: .table, 0xff: .figure]

    /// 一条默认动画写成几条：题里的种类不分类别时，EE 要三类各写一条。选择题的答案在 EE 里没有单独的一条
    private static func keys(_ rule: PlayRule) -> [UInt32] {
        if let piece = rule.piece { return pieces.filter { $0.value == piece }.map { $0.key | Self.piece } }
        guard let kind = rule.kind, let n = kinds.firstIndex(of: kind) else { return [] }
        let code = UInt32(n) | UInt32((rule.level ?? -1) + 1) << 8
        if 1...7 ~= n { return [code | 0x1000] }
        if let one = rule.category { return [code | UInt32(one.rawValue + 1) << 12] }
        return kind.isQuestionPart ? QuestionClass.allCases.map { code | UInt32($0.rawValue + 1) << 12 } : [code]
    }

    private static func rule(_ feature: UInt32, _ motion: Motion) -> PlayRule? {
        let isOn = feature & Self.isOn != 0
        if feature & Self.piece != 0 { return pieces[feature & 0xff].map { PlayRule(piece: $0, isOn: isOn, motion: motion) } }
        let level = Int(feature >> 8 & 0xf), region = Int(feature >> 12 & 7)
        return PlayRule(kind: kinds[Int(feature & 0xf)], category: QuestionClass(rawValue: region - 1), level: level > 0 ? level - 1 : nil, isOn: isOn, motion: motion)
    }

    // MARK: 读

    /// 一条的全部字节，从编号后面算起
    static func item(_ b: [UInt8]) -> Item {
        func u16(_ at: Int) -> Int { Int(b[at]) | Int(b[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
        // 名字后面依次是片段个数、片段（编号、起始帧、长度、段数、段、尾、触发）、矩阵标志、特征码、注释
        let film = 9 + Int(b[8]) * 2, note = film + 61
        guard b.count >= note + 4, u16(film) == 1, u16(film + 12) == 1, u16(film + 14) == 1, b[film + 56] == 0 else { return Item(feature: 0xffff_ffff, rule: nil, bytes: b) }
        let feature = u32(film + 57), effect = film + 32, trigger = film + 44
        let kinds: [UInt8: Motion.Trigger] = [0: .with, 1: .after, 2: .click, 4: .hit]
        guard b[effect] & 2 == 0, let when = kinds[b[trigger]] else { return Item(feature: feature, rule: nil, bytes: b) }
        let kind = PlayEffect.read(b[effect + 1], b[effect + 2]), side = Int(b[effect] >> 4)
        var motion = Motion(kind.id, option: side < kind.options?.count ?? 0 ? side : 0, trigger: when, length: max(Double(u32(film + 16)) / frames, 0.04))
        motion.delay = Double(u16(trigger + 2) >> 6) / frames
        motion.easesIn = b[effect] & 4 != 0 ? true : nil
        motion.easesOut = b[effect] & 8 != 0 ? true : nil
        var rule = rule(feature, motion)
        if rule?.kind != nil, b[3] & 0x80 != 0 { rule!.joins = true }
        return Item(feature: feature, rule: rule, bytes: b)
    }

    /// 打开文件时的播放设置。没有列表的文件在 EE 里播放时一开始内容就都在
    var playback: Playback {
        guard let flags else { var none = Playback(); none.isOn = false; return none }
        var rules: [PlayRule] = []
        for rule in items.compactMap(\.rule) {
            // 三类题设得一样的合成一条
            if rule.category == .three {
                let same = rules.indices.filter { n in var one = rules[n]; one.category = .three; return rules[n].category != nil && one == rule }
                if same.count == 2 {
                    rules[same[0]].category = nil
                    rules.remove(at: same[1])
                    continue
                }
            }
            rules.append(rule)
        }
        // 推断：选择题括号里的答案跟着填空框走
        if var choice = rules.first(where: { $0.piece == .fill }) { choice.piece = .choice; rules.append(choice) }
        var out = Playback(rules: rules)
        out.isOn = flags & Self.offFlag == 0
        return out
    }

    // MARK: 写

    /// 换上新的设置后整个列表的字节；两边一样时返回 nil
    func bytes(_ new: Playback, version: UInt32) -> [UInt8]? {
        guard new.isOn != playback.isOn || new.rules != playback.rules else { return nil }
        let list = new.rules.flatMap { rule in Self.keys(rule).map { ($0, rule) } }
        guard flags != nil || !list.isEmpty else { return nil }
        var out: [[UInt8]] = list.map { key, rule in
            let old = items.first { Self.key($0.feature) == key && $0.rule != nil }
            // 类别和启用写在特征码里，不用比
            var plain = rule
            (plain.category, plain.isOn) = (old?.rule?.category, old?.rule?.isOn ?? true)
            return plain == old?.rule ? old!.bytes(isOn: rule.isOn) : Self.encode(rule, key | (old?.feature ?? 0) & 0x7fff_0000, note: old?.note ?? [], version: version)
        }
        let used = Set(list.map(\.0))
        out += items.filter { $0.rule == nil && !used.contains(Self.key($0.feature)) }.map(\.bytes)
        var w = WsdWriter(version: version)
        let flags = self.flags ?? 0x106
        w.u32(new.isOn ? flags & ~Self.offFlag : flags | Self.offFlag)
        w.u16(UInt16(out.count))
        for one in out { w.u16(0x8000); w.raw(one) }
        return w.bytes
    }

    private static func encode(_ rule: PlayRule, _ feature: UInt32, note: [UInt8], version: UInt32) -> [UInt8] {
        var w = WsdWriter(version: version)
        let m = rule.motion, effect = PlayEffect.find(m.effect), code = effect?.wsd ?? PlayEffect.plain
        func count(_ seconds: Double, _ range: ClosedRange<Int>) -> Int { min(max(Int((seconds * frames).rounded()), range.lowerBound), range.upperBound) }
        w.raw([0xff, 0xff, 0, rule.joins == true ? 0x80 : 0, 0, 0, 0, 0])
        w.u8(4)
        w.characters("Auto")
        w.u16(1)
        // 片段：从第 5 帧开始，补间之后停 1 帧
        let length = count(m.length, 1...9999)
        w.u16(3)
        w.i32(5)
        w.i32(length + 1)
        w.u16(1)
        w.u16(1)
        w.i32(length)
        w.i32(1)
        w.raw([UInt8](repeating: 0, count: 8))
        let side = effect?.options == nil ? 0xf0 : UInt8(clamping: m.option) << 4
        w.raw([side | (m.easesIn == true ? 4 : 0) | (m.easesOut == true ? 8 : 0)] + code)
        w.raw([0, 0, 8, 0, 0, 0, 0, 0])
        let trigger: UInt8 = switch m.trigger { case .with: 0; case .after: 1; case .click: 2; case .hit: 4 }
        w.raw([trigger, 0])
        w.u16(UInt16(count(m.delay, 0...1023) << 6))
        w.raw([UInt8](repeating: 0, count: 8))
        w.u8(0)
        w.u32(feature | (rule.isOn ? isOn : 0))
        if note.isEmpty { w.string("") } else { w.raw(note) }
        return w.bytes
    }

    /// 写出来的样子，用来核对存取前后是不是一样
    static func summary(_ playback: Playback) -> [String] {
        [playback.isOn ? "开" : "关"] + playback.rules.flatMap { rule in keys(rule).map { key in encode(rule, key, note: [], version: WsdWriter.oldestVersion).map(String.init).joined(separator: " ") } }.sorted()
    }
}

private extension WsdPlay.Item {
    /// 注释，连同前面的长度
    var note: [UInt8] { Array(bytes[noteAt...]) }
    private var noteAt: Int { 9 + Int(bytes[8]) * 2 + 61 }
    /// 其余照旧，只改启用
    func bytes(isOn: Bool) -> [UInt8] {
        var out = bytes
        out[noteAt - 1] = out[noteAt - 1] & 0x7f | (isOn ? 0x80 : 0)
        return out
    }
}

extension PlayEffect {
    /// 认不出的效果用渐变
    static let plain: [UInt8] = [2, 4, 0x40]
    static func find(_ id: String) -> PlayEffect? { all.first { $0.id == id } }
    /// 同一个编号下，第三个字节不同的是另一种效果（出现和渐变）
    static func read(_ code: UInt8, _ group: UInt8) -> PlayEffect {
        all.first { $0.wsd?.first == code && $0.wsd?[1] == group } ?? all.first { $0.wsd?.first == code } ?? all.first { $0.wsdAlso?.contains(code) == true } ?? find("fade") ?? fallback
    }
}

// MARK: 换页

/// 页面记录里换页效果的 8 个字节：效果、用时（帧）、每秒几帧、自动翻页前等多久（四分之一秒），后 4 个是 0
extension PageTurn {
    init(wsd b: [UInt8]) {
        self.init()
        effect = Self.names.indices.contains(Int(b[0])) ? Self.names[Int(b[0])] : ""
        length = max(Double(b[1]) / Double(max(b[2], 1)), 0.1)
        wait = b[3] > 0 ? Double(b[3]) / 4 : nil
    }

    var wsd: [UInt8] {
        [UInt8(clamping: Self.names.firstIndex(of: effect) ?? 0), UInt8(clamping: Int((length * WsdPlay.frames).rounded())), UInt8(WsdPlay.frames), wait.map { UInt8(clamping: max(Int(($0 * 4).rounded()), 1)) } ?? 0, 0, 0, 0, 0]
    }
}
