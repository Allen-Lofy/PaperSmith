import CoreBase
/// 分节：从某一段起换一种版面。节的设置放在 sections 里，段落用名字引用。
extension Document {
    /// 第 index 段所在那一节从哪一段开始，文档开头没有写节名时是 0
    public func sectionStart(at index: Int) -> Int { paragraphs.indices.contains(index) ? paragraphs[...index].lastIndex { $0.section != nil } ?? 0 : 0 }

    public func section(at index: Int) -> PageSection? {
        guard paragraphs.indices.contains(index) else { return nil }
        return paragraphs[sectionStart(at: index)].section.flatMap { sections[$0] }
    }

    /// 每一节从哪一段开始
    public var sectionStarts: [Int] { [0] + paragraphs.indices.dropFirst().filter { paragraphs[$0].section != nil } }

    /// 新的一节照旧用前一节的边距、栏数和背景；页眉页脚本来就接着用，页码接着数
    func continued(from old: PageSection?) -> PageSection {
        var new = old ?? PageSection()
        (new.header, new.footer, new.first, new.even) = (nil, nil, nil, old?.even)
        (new.startNumber, new.startsOn) = (nil, nil)
        return new
    }

    mutating func addSection(_ section: PageSection) -> String {
        var n = sections.count + 1
        while sections["节\(n)"] != nil { n += 1 }
        sections["节\(n)"] = section
        return "节\(n)"
    }

    /// 从第 index 段起另起一节
    public mutating func breakSection(at index: Int) {
        guard index > 0, paragraphs.indices.contains(index), paragraphs[index].section == nil else { return }
        paragraphs[index].section = addSection(continued(from: section(at: index)))
        paragraphs[index].startsPage = true
    }

    /// 去掉这一节的开头，并进前一节
    public mutating func joinSection(at index: Int) {
        let start = sectionStart(at: index)
        guard start > 0, let name = paragraphs[start].section else { return }
        paragraphs[start].section = nil
        if !paragraphs.contains(where: { $0.section == name }) { sections[name] = nil }
    }

    /// 整段删掉一节的第一段时，由后面一段接过这一节的设置，免得版面跟着变（自定规则）
    mutating func handOverSection(of removed: ClosedRange<Int>) {
        let next = removed.upperBound + 1
        guard paragraphs.indices.contains(next), paragraphs[next].section == nil, let head = paragraphs[removed].last(where: { $0.section != nil }) else { return }
        (paragraphs[next].section, paragraphs[next].startsPage) = (head.section, head.startsPage)
    }

    /// 改这一节的设置。几处共用一个名字时先分开，免得连别处一起改
    public mutating func changeSection(at index: Int, _ change: (inout PageSection) -> Void) {
        let start = sectionStart(at: index)
        var section = section(at: index) ?? PageSection()
        change(&section)
        if let name = paragraphs[start].section, paragraphs.filter({ $0.section == name }).count == 1 { sections[name] = section } else { paragraphs[start].section = addSection(section) }
    }
}

// MARK: 页眉页脚的文字

extension PageSection {
    /// 只有一行字的页眉或页脚。从 .wsd 读来的可能是更复杂的表格，那时 text(of:) 返回 nil
    public struct RunningText: Hashable, Sendable {
        /// 可以写 {页码}、{总页数}、{卷名}
        public var text: String
        /// 首页、偶数页单独的文字，nil 为和其他页一样
        public var first: String?, even: String?
        public var side: PageNumber.Side
        /// 和正文之间画一条线
        public var hasRule: Bool
        public init(_ text: String = "", first: String? = nil, even: String? = nil, side: PageNumber.Side = .center, hasRule: Bool = false) {
            (self.text, self.first, self.even, self.side, self.hasRule) = (text, first, even, side, hasRule)
        }

        /// 首页文字留空时什么都不画，横线也不画
        public func running(isHeader: Bool) -> Running {
            func table(_ text: String, isEven: Bool) -> Table {
                var style = ParagraphStyle()
                (style.size, style.lineSpacing) = (9, 1)
                style.align = switch side { case .left: .left; case .right: .right; case .center: .center; case .outer: isEven ? .left : .right; case .inner: isEven ? .right : .left }
                let p = Paragraph(kind: .body, content: text.isEmpty ? [] : [.text(text, .normal)], style: style), line = hasRule && !text.isEmpty
                var table = Table(widths: [100], heights: [0], cells: [.init(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [p], borders: [false, !isHeader && line, false, isHeader && line])])
                (table.fillsWidth, table.padding) = (true, [0, 2, 0, 2])
                return table
            }
            let swaps = side == .outer || side == .inner
            return Running(every: table(text, isEven: false), first: first.map { table($0, isEven: false) }, even: even != nil || swaps ? table(even ?? text, isEven: true) : nil)
        }

        public init?(_ running: Running) {
            func read(_ t: Table?) -> (text: String, align: TextAlign, rule: Bool)? {
                guard let t, t.cells.count == 1, t.cells[0].paragraphs.count == 1, let p = t.cells[0].paragraphs.first, p.content.allSatisfy({ $0.run?.mode == .normal }), t.cells[0].fill == nil else { return nil }
                return (p.plainText, p.style.align, t.cells[0].borders.contains(true))
            }
            if running.every == nil, running.first == nil, running.even == nil { self.init(); return }
            guard let every = read(running.every) else { return nil }
            if running.first != nil, read(running.first) == nil || running.even != nil && read(running.even) == nil { return nil }
            let even = read(running.even), swaps = even.map { ($0.align == .left && every.align == .right) || ($0.align == .right && every.align == .left) } ?? false
            let side: PageNumber.Side = switch every.align { case .left, .justify: swaps ? .inner : .left; case .right: swaps ? .outer : .right; case .center: .center }
            self.init(every.text, first: read(running.first)?.text, even: even.flatMap { swaps && $0.text == every.text ? nil : $0.text }, side: side, hasRule: every.rule)
        }
    }
}
