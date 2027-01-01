import CoreBase
/// 一套配色：几种主要的颜色，第一种用在标题上（EE 的配色方案是深浅两组笔色加几种强调色，这里只留强调色）
public struct ColorTheme: Codable, Hashable, Sendable {
    public var name: String, colors: [String]
}

/// 换颜色时改哪些地方
public struct Recoloring: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// 标题类段落、标题装饰、编号、底色和边框；表格的底纹和线；正文里的字；图形
    public static let titles = Recoloring(rawValue: 1), tables = Recoloring(rawValue: 2), text = Recoloring(rawValue: 4), figures = Recoloring(rawValue: 8)
    public static let all: Recoloring = [.titles, .tables, .text, .figures]
}

extension Document {
    /// 把每一处颜色换成 new 给出的。颜色写成 #RRGGBB，后面带的不透明度不动
    public mutating func recolor(_ parts: Recoloring = .all, _ new: (String) -> String) {
        func change(_ hex: inout String) { let goal = new(String(hex.prefix(7)).uppercased()); if hex.count >= 7, goal != hex.prefix(7).uppercased() { hex = goal + hex.dropFirst(7) } }
        func change(_ hex: inout String?) { if hex != nil { change(&hex!) } }
        func look(_ f: inout TextFormat) { change(&f.color); change(&f.underlineColor) }
        func style(_ s: inout ParagraphStyle, isTitle: Bool) {
            if parts.contains(isTitle ? .titles : .text) { change(&s.color) }
            guard parts.contains(.titles) else { return }
            change(&s.numberColor); change(&s.fill)
            if s.numberFont != nil { look(&s.numberFont!) }
            if s.frame != nil { change(&s.frame!.color) }
            if s.rowLine != nil { change(&s.rowLine!.color) }
            if var o = s.ornament { o.recolor { var c = $0; change(&c); return c }; s.ornament = o }
        }
        func content(_ list: [Inline], isTitle: Bool) -> [Inline] {
            list.map { inline in
                if case .styled(let text, let mode, var format) = inline {
                    if parts.contains(isTitle ? .titles : .text) { look(&format) }
                    return .styled(text, mode, format)
                }
                if case .table(var table) = inline { grid(&table); return .table(table) }
                var out = inline
                for (n, group) in inline.groups.enumerated() { let made = content(group, isTitle: isTitle); if made != group { out = out.replacingGroup(n, with: made) } }
                return out
            }
        }
        func grid(_ table: inout Table) {
            for c in table.cells.indices {
                if parts.contains(.tables) {
                    change(&table.cells[c].fill)
                    for n in (table.cells[c].lines ?? []).indices where table.cells[c].lines![n] != nil { change(&table.cells[c].lines![n]!.color) }
                }
                for p in table.cells[c].paragraphs.indices { paragraph(&table.cells[c].paragraphs[p]) }
            }
        }
        func paragraph(_ p: inout Paragraph) {
            style(&p.style, isTitle: p.kind.isTitleLike)
            let made = content(p.content, isTitle: p.kind.isTitleLike)
            if made != p.content { p.content = made }
        }
        for i in paragraphs.indices { paragraph(&paragraphs[i]) }
        for i in styles.definitions.indices { style(&styles.definitions[i].style, isTitle: styles.definitions[i].feature.kind.isTitleLike) }
        guard parts.contains(.figures) else { return }
        if var back = page.backdrop {
            change(&back.color)
            if back.mark != nil { change(&back.mark!.color) }
            if back.edge != nil { change(&back.edge!.color) }
            page.backdrop = back
        }
        for name in usedFigures {
            guard var figure = figures[name] else { continue }
            for n in figure.shapes.indices {
                change(&figure.shapes[n].color); change(&figure.shapes[n].fill); change(&figure.shapes[n].back)
                for c in (figure.shapes[n].gradient?.colors ?? []).indices { change(&figure.shapes[n].gradient!.colors[c]) }
            }
            for t in (figure.texts ?? []).indices { for p in figure.texts![t].paragraphs.indices { paragraph(&figure.texts![t].paragraphs[p]) } }
            if figure != figures[name] { figures[name] = figure }
        }
    }

    /// 用到的彩色和各有几处，多的在前；灰、白、黑不算
    public func usedColors(_ parts: Recoloring = .all) -> [(hex: String, count: Int)] {
        var copy = self, counts: [String: Int] = [:], order: [String] = []
        // 样式表里登记了没用到的不算
        copy.styles.definitions = []
        copy.recolor(parts) { hex in
            if Tone.isColorful(hex) { if counts[hex] == nil { order.append(hex) }; counts[hex, default: 0] += 1 }
            return hex
        }
        return order.enumerated().sorted { (-counts[$0.element]!, $0.offset) < (-counts[$1.element]!, $1.offset) }.map { ($0.element, counts[$0.element]!) }
    }

    /// 换成另一套配色。现在用的颜色先认出属于哪一套，按次序一一对应，深浅关系不变；认不出的按色相分组，用得多的在前。
    /// 标题原来是黑的，换成第一种颜色
    public mutating func apply(_ theme: ColorTheme, among themes: [ColorTheme], _ parts: Recoloring) {
        guard !theme.colors.isEmpty else { return }
        let used = usedColors(parts).map(\.hex)
        let current = themes.max { a, b in used.count { a.colors.contains($0) } < used.count { b.colors.contains($0) } }?.colors ?? []
        // 每组一个代表色和它对应的新颜色
        var groups: [(base: String, goal: String)] = [], next = 0
        var map: [String: String] = [:]
        for hex in used.sorted(by: { a, b in (current.firstIndex(of: a) ?? .max) < (current.firstIndex(of: b) ?? .max) }) {
            if let i = current.firstIndex(of: hex) { groups.append((hex, theme.colors[i % theme.colors.count])); map[hex] = groups.last!.goal; next = max(next, i + 1); continue }
            if let own = groups.first(where: { Tone.isNear($0.base, hex) }) { map[hex] = Tone.follow(hex, from: own.base, to: own.goal); continue }
            groups.append((hex, theme.colors[next % theme.colors.count]))
            map[hex] = groups.last!.goal
            next += 1
        }
        recolor(parts) { map[$0] ?? $0 }
        guard parts.contains(.titles) else { return }
        func title(_ kind: ParagraphKind, _ s: inout ParagraphStyle) {
            guard kind.isTitleLike, kind != .questionTitle, s.ornament == nil, s.fill == nil, !Tone.isColorful(s.color), Tone.isDark(s.color) else { return }
            s.color = theme.colors[0]
        }
        for i in paragraphs.indices { title(paragraphs[i].kind, &paragraphs[i].style) }
        for i in styles.definitions.indices { title(styles.definitions[i].feature.kind, &styles.definitions[i].style) }
    }
}
