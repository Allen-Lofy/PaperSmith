import CoreBase
import EduCore

/// 播放时的一步：一段、一行，或者填空的答案、图这样的一块
public struct PlayStep {
    public var frame: CGRect
    /// 点哪里出现，只在触发方式是点中时用
    public var hits: [CGRect]
    public var motion: Motion
    /// 它在哪一步里面。外面那一步没出现时，它也不出现；-1 为一开始就在
    public var parent = -1
    public var paragraph: Int
}

/// 一页分成几步。每样东西只属于一步，-1 是一开始就在的
public struct PlayPlan {
    public private(set) var steps: [PlayStep] = []
    /// 每一行、每幅图、每条注释的每个指令各是第几步，和页面里的次序一样
    var lines: [[Int]] = [], figures: [[Int]] = [], notes: [[Int]] = [], panels: [Int] = []

    /// 次序按页面上的先后：先是段落，再是它里面的块。没画出东西的不算一步。
    /// 点中才出现的连同它里面的排到最后，免得后面“前一个放完后”的跟着它走
    public init(page: LaidPage, document: Document, playback: Playback) {
        struct Last { var paragraph: Int, step: Int }
        var last: Last?, tables: [Int: Int] = [:], owned: [Int: Int] = [:], floats: [Int: [Int]] = [:]
        // 浮动的图跟着放它的那一段；同一幅图用了几次时，取这一页上有的
        let here = Set(page.lines.map(\.paragraph))
        var owners: [String: Int] = [:]
        for i in here.sorted() { for name in document.paragraphs[i].figureNames where owners[name] == nil { owners[name] = i } }
        figures = page.figures.map { Array(repeating: -1, count: $0.count) }
        for (n, ops) in page.figures.enumerated() {
            for case .figure(let name, _) in ops { if let i = owners[name] { floats[i, default: []].append(n); break } }
        }
        for (n, line) in page.lines.enumerated() {
            let i = line.paragraph, p = document.paragraphs[i], isFirst = n == 0 || page.lines[n - 1].paragraph != i
            var step = -1
            if let rule = playback.rule(for: p), Self.draws(line.ops) || !(floats[i] ?? []).isEmpty {
                if let last, last.paragraph == i ? rule.byLine != true : rule.joins == true && last.paragraph == i - 1 && document.paragraphs[i - 1].feature == p.feature && p.kind != .questionTitle { step = last.step } else {
                    steps.append(PlayStep(frame: .null, hits: [], motion: rule.motion, paragraph: i))
                    step = steps.count - 1
                }
                last = Last(paragraph: i, step: step)
                steps[step].frame = steps[step].frame.union(line.frame)
            }
            if owned[i] == nil { owned[i] = step }
            lines.append(assign(line.ops, step, i, playback, &tables))
            if isFirst { for f in floats[i] ?? [] { figures[f] = float(page.figures[f], step, i, playback, &tables) } }
        }
        notes = page.notes.map { Array(repeating: owned[$0.paragraph] ?? -1, count: $0.ops.count) }
        // 底框跟着它里面最先出现的那一段
        panels = page.panels.map { panel in page.lines.firstIndex { panel.frame.contains(CGPoint(x: panel.frame.midX, y: $0.frame.midY)) }.flatMap { owned[page.lines[$0].paragraph] } ?? -1 }
        for (n, step) in panels.enumerated() where step >= 0 { steps[step].frame = steps[step].frame.union(page.panels[n].frame) }
        for n in steps.indices where steps[n].hits.isEmpty { steps[n].hits = [steps[n].frame] }
        putHitsLast()
    }

    private mutating func putHitsLast() {
        var waits: [Bool] = []
        for step in steps { waits.append(step.motion.trigger == .hit || step.parent >= 0 && waits[step.parent]) }
        // 每个点中的连着它里面的；里面的再有点中的，又自成一组排在后面
        var root = Array(steps.indices)
        for (n, step) in steps.enumerated() where waits[n] && step.motion.trigger != .hit { root[n] = root[step.parent] }
        let order = steps.indices.filter { !waits[$0] } + steps.indices.filter { waits[$0] }.sorted { (root[$0], $0) < (root[$1], $1) }
        var place = Array(repeating: 0, count: steps.count)
        for (new, old) in order.enumerated() { place[old] = new }
        func moved(_ n: Int) -> Int { n < 0 ? n : place[n] }
        steps = order.map { var s = steps[$0]; s.parent = moved(s.parent); return s }
        (lines, figures, notes) = (lines.map { $0.map(moved) }, figures.map { $0.map(moved) }, notes.map { $0.map(moved) })
        panels = panels.map(moved)
    }

    /// 页面上的配图和它属于第几步
    public func figureSteps(_ page: LaidPage) -> [(name: String, frame: CGRect, step: Int)] {
        zip(page.lines.map(\.ops) + page.figures, lines + figures).flatMap { ops, steps in
            zip(ops, steps).compactMap { op, step in if case .figure(let name, let r) = op { (name, r, step) } else { nil } }
        }
    }

    private static func draws(_ ops: [Op]) -> Bool {
        ops.contains { switch $0 { case .figure, .piece, .pieceEnd, .hint, .mark, .slot: false; default: true } }
    }

    private mutating func float(_ ops: [Op], _ outer: Int, _ i: Int, _ playback: Playback, _ tables: inout [Int: Int]) -> [Int] {
        guard case .figure(_, let frame)? = ops.first(where: { if case .figure = $0 { true } else { false } }) else { return Array(repeating: outer, count: ops.count) }
        guard let rule = playback.rule(for: .figure) else {
            if outer >= 0 { steps[outer].frame = steps[outer].frame.union(frame) }
            return Array(repeating: outer, count: ops.count)
        }
        steps.append(PlayStep(frame: frame, hits: [frame], motion: rule.motion, parent: outer, paragraph: i))
        return Array(repeating: steps.count - 1, count: ops.count)
    }

    /// 一行里的块各成一步。同一段的表格分在几行里，算同一块
    private mutating func assign(_ ops: [Op], _ outer: Int, _ i: Int, _ playback: Playback, _ tables: inout [Int: Int]) -> [Int] {
        var stack = [outer]
        return ops.map { op in
            switch op {
            case .piece(let kind, let frame):
                guard let rule = playback.rule(for: kind) else { stack.append(stack.last!); break }
                if kind == .table, let known = tables[i], rule.byLine != true {
                    steps[known].frame = steps[known].frame.union(frame)
                    steps[known].hits.append(frame)
                    stack.append(known)
                } else {
                    steps.append(PlayStep(frame: frame, hits: [frame], motion: rule.motion, parent: stack.last!, paragraph: i))
                    if kind == .table { tables[i] = steps.count - 1 }
                    stack.append(steps.count - 1)
                }
            case .pieceEnd:
                // 多出来的收尾不管，最外一层总是留着
                if stack.count > 1 { return stack.removeLast() }
            default: break
            }
            return stack.last!
        }
    }
}

extension LaidPage {
    /// 正文、图、注释里最低的一处
    public var contentBottom: CGFloat { max(floatBottom, (lines.map(\.frame.maxY) + notes.map(\.frame.maxY) + panels.map(\.frame.maxY)).max() ?? 0) }
}

extension Renderer {
    /// 只画一页里的一步，-1 是一开始就在的那些（连同背景、页眉页脚）
    public func draw(step: Int, of plan: PlayPlan, page: LaidPage, in context: Canvas) {
        func pick(_ ops: [Op], _ steps: [Int]) { draw(zip(ops, steps).filter { $0.1 == step }.map(\.0), in: context) }
        if step < 0 { draw(page.backdrop, in: context) }
        for (panel, owner) in zip(page.panels, plan.panels) where owner == step { draw(panel, in: context) }
        for (ops, steps) in zip(page.figures, plan.figures) { pick(ops, steps) }
        for (line, steps) in zip(page.lines, plan.lines) { pick(line.ops, steps) }
        for (line, steps) in zip(page.notes, plan.notes) { pick(line.ops, steps) }
        if step < 0 { draw(page.furniture, in: context) }
    }
}
