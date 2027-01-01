import CoreBase
/// 自动编号的计数。规则照 EE 2.0.8 的程序写，两边打开同一份文件编号相同。
///
/// 每段有一个“总级别”：类型的基数加缩进级别。编号按总级别计数，三类试题各数各的。
/// - 接着前面（continues）：同级别上一个数加 1。
/// - 自动：中间出现过级别更高的段落就从 1 重数。题号遇到任何标题都算中断。
/// - 多级编号：带上前面各级的数字；中间级和第一级出现后，下面带它的各级从 1 重数。和普通编号互不影响。
struct NumberCounter {
    private struct Node { var level: Int, value: Int, joinsParents: Bool, leads: Bool, isTop: Bool }
    /// last 是各级上一个数；open 是正在连续的几级；tree 是多级编号的各级
    private struct Lane { var last: [Int: Int] = [:], tree: [Node] = [] }
    private var outer = Lane(), inner = Lane()
    private var openTitles: [Int] = [], openTexts: [Int] = [], openInner: [Int] = []

    private static let innerBase = 0x200

    /// 段落的总级别。普通段落的基数取自 EE，标题之间隔 10，正文在标题之下
    static func level(of p: Paragraph) -> Int {
        let code = Int(WsdImport.kindCode(p.kind))
        if p.kind == .questionTitle { return 0x100 + (p.question?.category.rawValue ?? 1) << 6 + p.level }
        if 8...12 ~= code { return innerBase + (code - 8) << 4 + p.level }
        let base = [0: 70, 1: 0, 2: 20, 3: 30, 4: 40, 5: 50, 6: 60, 7: 10, 13: 80, 14: 90, 15: 100][code] ?? 110
        return base + p.level
    }

    /// 数到这一段。没有编号的段落返回 nil，但会打断下级的连续编号。
    mutating func next(_ p: Paragraph) -> (value: Int, parents: [Int])? {
        let level = Self.level(of: p), hasNumber = p.item == .number || p.item == .multiNumber
        func count(_ lane: inout Lane, _ open: inout [Int]) -> (Int, [Int])? {
            guard hasNumber else {
                // 同级或更低的段落不打断
                if let last = open.last, last > level { open = Array(open.prefix { $0 < level }) }
                return nil
            }
            return p.item == .multiNumber ? Self.multi(p, level, &lane, &open) : Self.single(p, level, &lane, &open)
        }
        if p.kind == .questionTitle {
            defer { (inner, openInner) = (Lane(), []) }
            return count(&outer, &openTitles)
        }
        if level >= Self.innerBase { return count(&inner, &openInner) }
        let result = count(&outer, &openTexts)
        if p.kind.isTitleLike { openTitles = [] }
        return result
    }

    private static func single(_ p: Paragraph, _ level: Int, _ lane: inout Lane, _ open: inout [Int]) -> (Int, [Int]) {
        let isGoing = open.first { $0 >= level } == level
        open = open.prefix { $0 < level } + [level]
        let value = p.startNumber ?? (isGoing || p.continuesNumber ? (lane.last[level] ?? 0) + 1 : 1)
        lane.last[level] = value
        return (value, [])
    }

    private static func multi(_ p: Paragraph, _ level: Int, _ lane: inout Lane, _ open: inout [Int]) -> (Int, [Int]) {
        open = open.prefix { $0 < level } + []
        let format = p.style.numberFormat
        var value = p.startNumber ?? 0
        if p.continuesNumber {
            if value == 0 { value = (lane.last[level] ?? 0) + 1 }
            lane.last[level] = value
        }
        let node = Node(level: level, value: 0, joinsParents: format.role != .first, leads: format.role != .last, isTop: format.role == .first || format.depth == 1)
        var parents: [Int] = []
        if node.joinsParents {
            for up in lane.tree.prefix(while: { $0.level < level }) where up.leads {
                if up.isTop { parents = [] }
                if up.value != 0 { parents.append(up.value) }
            }
        }
        let i = lane.tree.firstIndex { $0.level >= level } ?? lane.tree.count
        if i < lane.tree.count, lane.tree[i].level == level {
            if value == 0 { value = lane.tree[i].value + 1 }
        } else {
            lane.tree.insert(node, at: i)
            if value == 0 { value = 1 }
        }
        lane.tree[i] = node
        lane.tree[i].value = value
        // 重数到下一个“第一级”为止，例题不跟着标题重数
        if node.leads { for j in lane.tree.indices.dropFirst(i + 1).prefix(while: { lane.tree[$0].joinsParents }) { lane.tree[j].value = 0 } }
        if format.depth > 0 { parents = Array(parents.suffix(format.depth - 1)) }
        return (value, parents)
    }
}

public extension Paragraph {
    /// 编号是不是接着前面同级的数。没有另外指定时，题号接着数，其他自动
    var continuesNumber: Bool { style.numberFormat.continues ?? NumberFormat.continuesByDefault(kind) }
}

extension Document {
    /// 自动编号：显示的文字，这一级数到几，以及带着显示的上级数字。项目符号没有 value。
    public struct Number: Hashable, Sendable { public var text: String, value: Int? = nil, parents: [Int] = [] }

    /// 每段的自动编号文字。
    public func numbering() -> [UUID: String] { numbers().mapValues(\.text) }

    public func numbers() -> [UUID: Number] {
        var result: [UUID: Number] = [:]
        let separator = source?.numberSeparator ?? "."
        // 每张表格从头数，各格接着数
        func visit(_ list: [Paragraph]) {
            var counter = NumberCounter()
            for p in list {
                add(p, &counter)
                for case .table(let table) in p.content { visit(table.cells.flatMap(\.paragraphs)) }
            }
        }
        func add(_ p: Paragraph, _ counter: inout NumberCounter) {
            var format = p.style.numberFormat
            let count = counter.next(p)
            if p.style.ornament?.options.contains(.hidesAffixes) == true, p.item == .number || p.item == .multiNumber { (format.prefix, format.suffix) = ("", "") }
            switch p.item {
            case .none: return
            case .bullet: result[p.id] = Number(text: format.prefix.isEmpty ? NumberFormat.bullet : format.prefix)
            case .label: result[p.id] = Number(text: format.prefix)
            case .number, .multiNumber:
                guard let count else { return }
                result[p.id] = Number(text: format.text(count.value, parents: count.parents, separator: separator), value: count.value, parents: count.parents)
            }
        }
        visit(paragraphs)
        return result
    }
}
