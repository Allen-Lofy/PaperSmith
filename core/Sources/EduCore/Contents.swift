import CoreBase

/// 目录（照 EE：每个标题一段，后面是点线和靠右的页码）。没有专门的结构，标题改了要点“更新目录”
public struct ContentsOptions: Codable, Hashable, Sendable {
    /// 列到第几级，从 1 数起
    public var depth: Int
    public var leader: TabStop.Leader
    public var showsPages: Bool
    public init(depth: Int = 4, leader: TabStop.Leader = .dots, showsPages: Bool = true) { (self.depth, self.leader, self.showsPages) = (depth, leader, showsPages) }

    /// 每一级缩进几个字，最上面一级也缩进一点
    static let indent = 1.0, step = 1.5
}

public extension Document {
    /// 标题的层次：先比类型，同类型再比级别；大标题下面的算它的下一层。试题不算。PDF 书签和目录都用它
    func headings() -> [(paragraph: Int, depth: Int)] {
        var stack: [(rank: Int, level: Int)] = [], out: [(paragraph: Int, depth: Int)] = []
        for (i, p) in paragraphs.enumerated() where p.question == nil {
            guard let rank = p.kind.outlineRank, !Self.contentsTitle(p).isEmpty else { continue }
            while let last = stack.last, (last.rank, last.level) >= (rank, p.level) { stack.removeLast() }
            out.append((i, stack.count))
            stack.append((rank, p.level))
        }
        return out
    }

    /// 标题写进目录的内容：图、表、注释、书签不要，字的样子跟目录走
    private static func contentsTitle(_ p: Paragraph) -> [Inline] {
        let content: [Inline] = p.content.compactMap { inline in
            switch inline {
            case .tab, .softBreak: .text(" ", .normal)
            case .figure, .table, .foreign, .note, .bookmark, .option, .slot: nil
            case .styled(let s, let mode, _): .text(s, mode)
            default: inline
            }
        }
        return content.allSatisfy({ $0.run?.text.trimmed().isEmpty == true }) ? [] : content.reduce(into: []) { $0 = $0.joined(with: [$1]) }
    }

    /// 是不是目录里的一条：靠右有前导符，制表符后面是页码（没有页码时后面是空的）
    func isContentsEntry(_ i: Int) -> Bool {
        let p = paragraphs[i]
        guard p.kind == .special || p.kind == .contents, p.question == nil, p.style.endTab != nil, let tab = p.content.lastIndex(of: .tab) else { return false }
        let page = p.content[(tab + 1)...].map(\.plainText).joined()
        return page.allSatisfy { $0.isLetter || $0.isNumber } && page.count < 8
    }

    /// 离第 i 段最近的一份目录；光标在里面时就是那一份
    func contentsRange(near i: Int) -> Range<Int>? {
        var found: [Range<Int>] = []
        for k in paragraphs.indices where isContentsEntry(k) {
            if let last = found.last, last.upperBound == k { found[found.count - 1] = last.lowerBound..<(k + 1) } else { found.append(k..<(k + 1)) }
        }
        func distance(_ r: Range<Int>) -> Int { r.contains(i) ? 0 : i < r.lowerBound ? r.lowerBound - i : i - r.upperBound + 1 }
        return found.min { distance($0) < distance($1) }
    }

    /// 从已有的目录看出当初怎么选的
    func contentsOptions(of range: Range<Int>) -> ContentsOptions {
        let list = paragraphs[range], depth = list.map(\.level).max() ?? 0, deepest = headings().map(\.depth).max() ?? 0
        // 已经列到最深一级的，以后加了更深的标题也列
        return ContentsOptions(depth: depth >= deepest ? max(depth + 1, ContentsOptions().depth) : depth + 1, leader: list.first?.style.endTab ?? .dots,
                               showsPages: list.contains { $0.content.last != .tab })
    }

    /// 目录的各条。page 给出第几段在第几页
    private func contentsEntries(_ options: ContentsOptions, page: (Int) -> String) -> [Paragraph] {
        let numbers = numbering(), body = styles.resolve(StyleFeature(kind: .body))
        return headings().filter { $0.depth < options.depth }.map { i, depth in
            let heading = paragraphs[i], number = numbers[heading.id] ?? ""
            var style = body
            (style.leftIndent, style.firstLineIndent, style.rightIndent) = (ContentsOptions.indent + Double(depth) * ContentsOptions.step, 0, 0)
            (style.before, style.after, style.align, style.bold, style.italic) = (0, 0, .justify, heading.style.bold, false)
            (style.tabs, style.endTab, style.color) = ([], options.leader, "#000000")
            var p = Paragraph(kind: .special, content: number.isEmpty ? [] : [.text(number + " ", .normal)], style: style)
            p.content = p.content.joined(with: Self.contentsTitle(heading)) + [.tab]
            var plain = TextFormat()
            plain.bold = heading.style.bold ? false : nil
            if options.showsPages { p.content.append(.run(page(i), .normal, plain)) }
            p.level = min(depth, Paragraph.levelRange.upperBound)
            return p
        }
    }

    /// 插入或更新目录，返回它现在占哪几段；没有标题时返回 nil。
    /// 已经有目录就换掉离光标最近的那一份；没有时放在光标处，光标不在空段落里就放在下一段。
    mutating func placeContents(_ options: ContentsOptions, near i: Int) -> Range<Int>? {
        let old = contentsRange(near: i)
        // 自己不能列进去
        guard !headings().isEmpty else { return nil }
        let isBlank = paragraphs[i].kind == .body && paragraphs[i].isBlankText && paragraphs[i].question == nil
        let place = old ?? (isBlank ? i..<(i + 1) : (questionRange(at: i)?.upperBound ?? i) + 1..<(questionRange(at: i)?.upperBound ?? i) + 1)
        var new = contentsEntries(options) { _ in "1" }
        guard !new.isEmpty else { return nil }
        if let first = place.first {
            // 原来这一段从新的一页、新的一节开始的，还从那里开始
            (new[0].startsPage, new[0].startsColumn, new[0].section) = (paragraphs[first].startsPage, paragraphs[first].startsColumn, paragraphs[first].section)
        }
        paragraphs.replaceSubrange(place, with: new)
        return place.lowerBound..<(place.lowerBound + new.count)
    }

    /// 按排版的结果填页码，返回有没有改动。目录变长会把后面推到下一页，所以要排到不再变为止
    mutating func fillContents(_ range: Range<Int>, _ options: ContentsOptions, page: (Int) -> String) -> Bool {
        let new = contentsEntries(options, page: page)
        guard new.count == range.count else { return false }
        var isChanged = false
        for (k, entry) in zip(range, new) where paragraphs[k].content != entry.content { (paragraphs[k].content, isChanged) = (entry.content, true) }
        return isChanged
    }

    /// 目录里这一条说的是哪个标题。同名的按先后对应
    func heading(ofEntry i: Int) -> Int? {
        guard paragraphs.indices.contains(i), isContentsEntry(i), let range = contentsRange(near: i) else { return nil }
        let entries = contentsEntries(ContentsOptions(depth: .max, showsPages: false)) { _ in "" }.map { $0.content.map(\.plainText).joined().trimmed() }
        func title(_ k: Int) -> String { paragraphs[k].content.prefix { $0 != .tab }.map(\.plainText).joined().trimmed() }
        let own = title(i), before = range.lowerBound..<i, nth = before.count { title($0) == own }
        let same = entries.indices.filter { entries[$0] == own }
        return same.isEmpty ? nil : headings()[same[min(nth, same.count - 1)]].paragraph
    }

    // MARK: 书签

    /// 全部书签，按在文中的先后。一段里可以有几个，表格、注释里的也算
    var bookmarks: [(name: String, caret: Caret)] {
        var out: [(name: String, caret: Caret)] = []
        func collect(_ list: [Inline], _ caret: Caret) {
            var offset = 0
            for inline in list {
                if case .bookmark(let name) = inline { out.append((name, caret.at(offset))) }
                for (slot, group) in inline.groups.enumerated() { collect(group, Caret(paragraph: caret.paragraph, path: caret.path + [CaretStep(offset: offset, slot: slot)])) }
                offset += inline.length
            }
        }
        for (i, p) in paragraphs.enumerated() { collect(p.content, Caret(paragraph: i)) }
        return out
    }

    /// 删掉这个名字的书签；nil 为全部
    mutating func removeBookmark(_ name: String?) {
        func clean(_ list: [Inline]) -> [Inline] {
            list.reduce(into: []) { out, inline in
                if case .bookmark(let own) = inline, name == nil || own == name { return }
                out = out.joined(with: [inline.groups.enumerated().reduce(inline) { $0.replacingGroup($1.offset, with: clean($1.element)) }])
            }
        }
        for i in paragraphs.indices where !paragraphs[i].content.isEmpty { paragraphs[i].content = clean(paragraphs[i].content) }
    }
}
