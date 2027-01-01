import CoreBase
/// 进入某个公式结构的一步：结构在所在列表里的位置，以及第几个槽。
public struct CaretStep: Hashable, Sendable {
    public var offset: Int
    public var slot: Int
    public init(offset: Int, slot: Int) { self.offset = offset; self.slot = slot }
}

/// 插入点。path 为空表示在段落正文里，否则在公式的某个槽里。
/// offset 按单位计：文字一个字符一个单位，公式结构、制表符等各占一个单位。
public struct Caret: Hashable, Sendable {
    public var paragraph: Int
    public var path: [CaretStep]
    public var offset: Int
    /// 折行处同一位置有两个落点，true 表示停在上一行末尾。只影响显示。
    public var upstream = false

    public init(paragraph: Int, path: [CaretStep] = [], offset: Int = 0, upstream: Bool = false) {
        self.paragraph = paragraph
        self.path = path
        self.offset = offset
        self.upstream = upstream
    }

    public func at(_ offset: Int) -> Caret { Caret(paragraph: paragraph, path: path, offset: offset) }

    /// 退到外层，停在所在结构的前面或后面。
    public func leaving(after: Bool) -> Caret {
        guard let last = path.last else { return self }
        return Caret(paragraph: paragraph, path: Array(path.dropLast()), offset: last.offset + (after ? 1 : 0))
    }

    /// 文档顺序。结构内部排在结构的前后两个位置之间。
    private var key: [Int] { [paragraph] + path.flatMap { [$0.offset * 2 + 1, $0.slot] } + [offset * 2] }
    public func isBefore(_ other: Caret) -> Bool { key.lexicographicallyPrecedes(other.key) }
    public func isSamePlace(_ other: Caret) -> Bool { key == other.key }
}

/// 规整后的选区：同一段时两端在同一个列表里，跨段时两端都在正文里。
public struct CaretRange: Hashable, Sendable {
    public var start: Caret
    public var end: Caret

    /// 两端不在同一个槽时，扩大到包住整个公式结构，避免选中半个分式。
    public init(_ a: Caret, _ b: Caret) {
        let (first, last) = b.isBefore(a) ? (b, a) : (a, b)
        var depth = 0
        if first.paragraph == last.paragraph {
            while depth < first.path.count, depth < last.path.count, first.path[depth] == last.path[depth] { depth += 1 }
        }
        let common = Array(first.path.prefix(depth))
        let lower = depth < first.path.count ? first.path[depth].offset : first.offset
        let upper = depth < last.path.count ? last.path[depth].offset + 1 : last.offset
        start = Caret(paragraph: first.paragraph, path: common, offset: lower)
        end = Caret(paragraph: last.paragraph, path: common, offset: upper)
    }

    public var isEmpty: Bool { start.isSamePlace(end) }
    public var paragraphs: ClosedRange<Int> { start.paragraph...end.paragraph }
}

public struct CaretSelection: Hashable, Sendable {
    public var anchor: Caret
    public var head: Caret
    public init(anchor: Caret, head: Caret) { self.anchor = anchor; self.head = head }
    public init(_ caret: Caret) { anchor = caret; head = caret }
    public var range: CaretRange { CaretRange(anchor, head) }
    public var isEmpty: Bool { anchor.isSamePlace(head) }
}

// MARK: 行内列表

public extension Inline {
    var length: Int { run?.text.count ?? 1 }

    /// 可以进入编辑的槽，按输入顺序排列。
    var groups: [[Inline]] {
        switch self {
        case .fraction(let a, let b, _): [a, b]
        case .root(let index, let body): [index, body].compactMap { $0 }
        case .script(let sup, let sub): [sup, sub].compactMap { $0 }
        case .fence(_, _, let rows): rows
        case .accent(_, let body), .fill(_, let body): [body]
        case .limits(let base, let over, let under, _): [base] + [over, under].compactMap { $0 }
        case .operation(_, let over, let under, let body, _): [over, under].compactMap { $0 } + [body]
        case .boxed(let rows, _): rows
        case .note(let note): note.rows
        // 单元格里的空段用空列表表示，不放方框
        case .table(let table): table.cells.flatMap { $0.paragraphs.map(\.content) }
        default: []
        }
    }

    /// 连同里层一起改文字。
    public func mapText(_ change: (String) -> String) -> Inline {
        if let (text, mode, format) = run { return .run(change(text), mode, format) }
        return groups.enumerated().reduce(self) { $0.replacingGroup($1.offset, with: $1.element.map { $0.mapText(change) }) }
    }

    func replacingGroup(_ i: Int, with new: [Inline]) -> Inline {
        switch self {
        case .fraction(let a, let b, let style): return i == 0 ? .fraction(new, b, style) : .fraction(a, new, style)
        case .root(let index, let body): return index != nil && i == 0 ? .root(index: new, body: body) : .root(index: index, body: new)
        case .script(let sup, let sub): return sup != nil && i == 0 ? .script(sup: new, sub: sub) : .script(sup: sup, sub: new)
        case .fence(let l, let r, var rows): rows[i] = new; return .fence(left: l, right: r, rows: rows)
        case .accent(let kind, _): return .accent(kind, new)
        case .fill(let width, _): return .fill(width, new)
        case .limits(let base, let over, let under, let stacked):
            if i == 0 { return .limits(base: new, over: over, under: under, stacked: stacked) }
            return over != nil && i == 1 ? .limits(base: base, over: new, under: under, stacked: stacked) : .limits(base: base, over: over, under: new, stacked: stacked)
        case .operation(let symbol, let over, let under, let body, let stacked):
            let last = groups.count - 1
            if i == last { return .operation(symbol, over: over, under: under, body: new, stacked: stacked) }
            return over != nil && i == 0 ? .operation(symbol, over: new, under: under, body: body, stacked: stacked) : .operation(symbol, over: over, under: new, body: body, stacked: stacked)
        case .boxed(var rows, let look): rows[i] = new; return .boxed(rows, look)
        case .note(var note): note.rows[i] = new; return .note(note)
        case .table(var table):
            guard let place = table.place(of: i) else { return self }
            table.cells[place.cell].paragraphs[place.paragraph].content = new
            return .table(table)
        default: return self
        }
    }

    /// 所有槽都还没填。
    var isBlank: Bool { if case .note(let note) = self { note.rows.allSatisfy(\.isEmpty) } else if case .table = self { false } else { !groups.isEmpty && groups.allSatisfy { $0.allSatisfy { $0 == .slot || $0 == .tab } } } }
    var isNote: Bool { if case .note = self { true } else { false } }
    /// 里面是段落而不是公式
    var holdsParagraphs: Bool { switch self { case .table, .note: true; default: false } }
}

public extension Array where Element == Inline {
    var length: Int { reduce(0) { $0 + $1.length } }
    /// 整个槽只有占位方框。光标在里面只有一个位置。
    var isPlaceholder: Bool { self == [.slot] }
    var editableLength: Int { isPlaceholder ? 0 : length }
    /// 只有一个字时是哪个字
    var singleLetter: Character? { count == 1 && self[0].run?.text.utf16.count == 1 ? self[0].run!.text.first : nil }

    private func locate(_ offset: Int) -> (index: Int, inner: Int)? {
        var rest = offset
        for (i, inline) in enumerated() {
            if rest < inline.length { return (i, rest) }
            rest -= inline.length
        }
        return nil
    }

    /// 某个位置上的一个单位；文字返回单个字符。
    func unit(at offset: Int) -> Inline? {
        guard offset >= 0, let (i, inner) = locate(offset) else { return nil }
        guard let (s, mode, format) = self[i].run else { return self[i] }
        return .run(String(s[s.index(s.startIndex, offsetBy: inner)]), mode, format)
    }

    func slice(_ range: Range<Int>) -> [Inline] {
        var out: [Inline] = [], position = 0
        for inline in self {
            let lower = Swift.max(range.lowerBound, position), upper = Swift.min(range.upperBound, position + inline.length)
            if lower < upper {
                if let (s, mode, format) = inline.run {
                    out.append(.run(String(s.dropFirst(lower - position).prefix(upper - lower)), mode, format))
                } else { out.append(inline) }
            }
            position += inline.length
        }
        return out
    }

    /// 相接处同类型的文字并成一段。
    func joined(with other: [Inline]) -> [Inline] {
        if let (a, m, f) = last?.run, let (b, n, g) = other.first?.run, m == n, f == g {
            return dropLast() + [.run(a + b, m, f)] + other.dropFirst()
        }
        return self + other
    }

    func replacing(_ range: Range<Int>, with new: [Inline]) -> [Inline] {
        slice(0..<range.lowerBound).joined(with: new).joined(with: slice(range.upperBound..<Swift.max(length, range.upperBound)))
    }

    func list(at path: some Collection<CaretStep>) -> [Inline]? {
        guard let step = path.first else { return self }
        guard let groups = unit(at: step.offset)?.groups, groups.indices.contains(step.slot) else { return nil }
        return groups[step.slot].list(at: Array<CaretStep>(path.dropFirst()))
    }

    mutating func updateList(at path: some Collection<CaretStep>, _ body: (inout [Inline]) -> Void) {
        guard let step = path.first else { return body(&self) }
        guard let (i, _) = locate(step.offset), self[i].groups.indices.contains(step.slot) else { return }
        var group = self[i].groups[step.slot]
        group.updateList(at: Array<CaretStep>(path.dropFirst()), body)
        if group.isEmpty, !self[i].holdsParagraphs { group = [.slot] }
        self[i] = self[i].replacingGroup(step.slot, with: group)
    }

    /// range 内第一个空槽，先外后内、按书写顺序。
    func firstSlot(in range: Range<Int>) -> (path: [CaretStep], offset: Int)? {
        for offset in range {
            guard let unit = unit(at: offset) else { return nil }
            if unit == .slot { return ([], offset) }
            for (i, group) in unit.groups.enumerated() {
                if let found = group.firstSlot(in: 0..<group.length) { return ([CaretStep(offset: offset, slot: i)] + found.path, found.offset) }
            }
        }
        return nil
    }

    /// 常规与数学互转。直立的函数名本来就属于数学，不动。
    func converted(to mode: TextMode) -> [Inline] {
        reduce(into: []) { out, inline in
            var new = inline
            if let (s, _, format) = inline.run { new = .run(s, mode, format) }
            for (i, group) in inline.groups.enumerated() { new = new.replacingGroup(i, with: group.converted(to: mode)) }
            out = out.joined(with: [new])
        }
    }

    /// 改局部格式，公式里的文字一起改。
    func formatted(_ change: (inout TextFormat, TextMode) -> Void) -> [Inline] {
        reduce(into: []) { out, inline in
            var new = inline
            if let (s, mode, old) = inline.run {
                var format = old
                change(&format, mode)
                new = .run(s, mode, format)
            }
            for (i, group) in inline.groups.enumerated() { new = new.replacingGroup(i, with: group.formatted(change)) }
            out = out.joined(with: [new])
        }
    }

    /// 与单位一一对应的文字，结构用替代符占位，供查词和输入法使用。
    var unitText: String {
        map { $0.run?.text ?? "\u{FFFC}" }.joined()
    }
}
