import CoreBase
import EduCore

public let pointsPerMM = 72.0 / 25.4

public struct LaidLine {
    public var paragraph: Int
    /// 行框，页面坐标，y 向下
    public var frame: CGRect
    public var baseline: CGFloat
    public var isParagraphEnd: Bool
    /// 本行可用的右边界，旁边有配图时会变窄
    public var limit: CGFloat
    /// 所在栏的左边界
    public var origin: CGFloat = 0
    public var spots: [Spot]
    var ops: [Op]
    var zones: [Zone] = []
}

public struct Panel {
    public var frame: CGRect
    var fill: String?
    var border: Frame?
}

public struct LaidPage {
    /// 这一页的版心
    public var content = CGRect.zero
    var section: String?
    var startsSection = false
    public var lines: [LaidLine] = []
    var panels: [Panel] = []
    var figures: [[Op]] = []
    /// 页底的脚注、文末的尾注。每行的光标位置指到正文里那个注释的里面
    public var notes: [LaidLine] = []
    /// 页眉页脚
    var furniture: [Op] = []
    /// 页面背景
    var backdrop: [Op] = []
    /// 浮动的图最低到哪里
    public var floatBottom: CGFloat { figures.joined().map { if case .figure(_, let r) = $0 { r.maxY } else { 0 } }.max() ?? 0 }
}

/// 排版时发现的问题，给样式面板提示用。
public struct LayoutNotice: Hashable {
    public var paragraph: Int
    public var text: String
}

/// 一份文档的排版结果。屏幕、缩略图和输出都用它。
public struct DocumentLayout {
    public var pageSize: CGSize
    public var content: CGRect
    public var pages: [LaidPage] = [LaidPage()]
    public var document: Document
    public var notices: [LayoutNotice] = []

    public func paragraph(at point: CGPoint, page: Int) -> Int? {
        line(at: point, page: page)?.paragraph
    }

    /// 分栏时先按横向位置定下是哪一栏。
    func line(at point: CGPoint, page: Int) -> LaidLine? {
        guard pages.indices.contains(page), let first = pages[page].lines.first else { return nil }
        // 点在注文上
        if let note = pages[page].notes.filter({ $0.origin - 6 <= point.x && point.y >= $0.frame.minY }).max(by: { ($0.origin, $0.frame.minY) < ($1.origin, $1.frame.minY) }) { return note }
        let origins = Set(pages[page].lines.map(\.origin))
        let origin = origins.filter { $0 - 6 <= point.x }.max() ?? origins.min() ?? first.origin
        let lines = pages[page].lines.filter { $0.origin == origin }
        return lines.first { point.y < $0.frame.maxY } ?? lines.last
    }

    /// 每一页的页码
    func pageNumbers(_ doc: Document) -> [Int] {
        var number = 0
        return pages.enumerated().map { i, page in
            number = i == 0 || page.startsSection ? (page.section.flatMap { doc.sections[$0] } ?? PageSection()).firstNumber(after: number) : number + 1
            return number
        }
    }
    /// 每一页的页码写出来的样子，目录用
    public var pageLabels: [String] {
        zip(pages, pageNumbers(document)).map { NumberFormat(numerals: $0.section.flatMap { document.sections[$0] }?.number?.numerals ?? .arabic, suffix: "").text($1) }
    }

    public func firstLine(of paragraph: Int) -> (page: Int, line: LaidLine)? {
        for (i, page) in pages.enumerated() {
            if let line = page.lines.first(where: { $0.paragraph == paragraph }) { return (i, line) }
        }
        return nil
    }
}

public struct LayoutEngine {
    public var fonts = MathFonts()
    public var metrics = MathMetrics()
    public var figures: [String: Figure] = [:]
    public var markup = Markup()
    public var pictureFonts = WsdMap()
    /// 选项没有指定列数时先按这个数排（EE-06-18），放不下再依次试更少的列数
    public var defaultOptionColumns = 4
    public var fallbackColumns = [4, 2, 1]
    /// 样式里可选的数学字体，来自 fonts.json
    public var mathFamilies: [String: MathFonts] = [:]
    // 正在排的这份文档的图片、编号和版本
    private var wsdSource: WsdSource?
    private var pictures: [String: Data] = [:]
    private var numbers: [UUID: String] = [:]
    private var edition = Edition.all

    public init() {}

    /// 没改动的段落直接用上次断好的行，长文档打字才跟手。
    /// 旁边有配图的段落宽度逐行变化，不进缓存。
    private final class LineCache {
        struct Key: Hashable {
            var paragraph: Paragraph
            var number: String?
            var width: CGFloat
            var fonts: MathFonts
            var metrics: MathMetrics
            var columns: Int
            var edition: Edition
            /// 段里用到的配图，和表格里各段的编号
            var figures: [Figure]
            var pictures: [Data?]
            var inner: [String]
        }
        var lines: [Key: Lines] = [:]
        /// 旁边有图时，折行的结果还取决于每一行能用多宽。asked 是折行时问过的位置和答案，答案都没变才能沿用
        struct Beside { var asked: [(offset: CGFloat, room: Obstacles.Room)]; var lines: Lines }
        var beside: [Key: [Beside]] = [:]
        var images: [String: (data: Data, image: Picture)] = [:]
    }
    private let cache = LineCache()

    private struct Lines {
        var lines: [Box]; var notice: String?
        /// 第几行开始前需下移多少才能越过图底。不能把空隙当成可编辑行。
        var clearance: [Int: CGFloat] = [:]
        /// 表格左右占的地方
        var tableSpan: ClosedRange<CGFloat>? {
            let frames = lines.flatMap { $0.zones.filter(\.path.isEmpty).map(\.frame) }
            guard let left = frames.map(\.minX).min(), let right = frames.map(\.maxX).max() else { return nil }
            return left...right
        }
    }

    private struct Piece {
        enum Kind { case atom(MathTypesetter.Atom), tab, softBreak, option(Box), table(Table), float(String, Figure) }
        var kind: Kind
        /// 在段落内容里的位置
        var offset: Int
    }

    // MARK: 整篇

    /// 跳过不显示的段落，但段落序号不变，光标和题号都还对得上。编辑时全部显示。
    public func layout(_ original: Document, edition: Edition? = nil, editing: Bool = false) -> DocumentLayout {
        let edition = editing ? .all : edition ?? original.edition
        let doc = original.applyingWsdLayout().applyingStamps().numberingNotes { edition.state(of: $0) == .shown }
        let engine = prepared(for: doc, edition: edition)
        var flow = Flow(engine: engine, doc: doc, edition: edition, editing: editing)
        let blocks = flow.blocks()
        let tracksRollback = doc.figures.values.contains { $0.wraps == true && $0.offset != nil }
        var snapshots: [Int: (block: Int, flow: Flow)] = [:]
        var snapshotRegion = -1
        var b = 0
        while b < blocks.count {
            let block = blocks[b]
            flow.prepareRegion(for: block)
            if tracksRollback {
                if flow.region != snapshotRegion {
                    snapshots = [:]
                    snapshotRegion = flow.region
                }
                for p in block where snapshots[p] == nil {
                    snapshots[p] = (b, flow)
                }
            }
            flow.place(block)
            if let req = flow.pendingRollback,
               let snap = snapshots[req.targetPara],
               snap.block <= b,
               snap.flow.region == flow.region,
               flow.rollbacksInColumn < 64 {
                // 回退重排：
                // 保留当前栏中已落位的浮动图（及其绕排区域）与本次触发回退的浮动图，回退正文行到 firstPara 之前重排。
                let targetPage = flow.out.pages.count - 1
                let keptFloats = flow.columnFloats + [req.trigger]
                let newPinned = flow.pinnedFloats.union(keptFloats.map(\.key))
                let nextCount = flow.rollbacksInColumn + 1
                var restored = snap.flow
                restored.pinnedFloats = newPinned
                restored.rollbacksInColumn = nextCount
                restored.pendingRollback = nil
                let existingKeys = Set(restored.columnFloats.map(\.key))
                for fl in keptFloats where !existingKeys.contains(fl.key) {
                    restored.columnFloats.append(fl)
                    if let area = fl.area { restored.taken.areas.append(area) }
                    if !fl.ops.isEmpty, restored.out.pages.indices.contains(targetPage) {
                        restored.out.pages[targetPage].figures.append(fl.ops)
                    }
                }
                flow = restored
                snapshots = snapshots.filter { $0.value.block <= snap.block }
                b = snap.block
                continue
            }
            flow.pendingRollback = nil
            b += 1
        }
        flow.finish()
        var out = flow.out
        out.document = original
        engine.dress(doc, &out)
        return out
    }

    /// 带上这份文档的配图和编号
    func prepared(for doc: Document, edition: Edition) -> LayoutEngine {
        var engine = self
        engine.figures.merge(doc.figures) { $1 }
        engine.pictures = doc.pictures
        engine.wsdSource = doc.source
        engine.numbers = doc.numbering()
        engine.edition = edition
        engine.metrics.look = doc.mathLook
        if let source = doc.source {
            engine.metrics.halfPunctuation = source.halvesPunctuation
            (engine.metrics.optionReserve, engine.metrics.optionMargin) = (source.optionReserve, source.optionMargin)
            engine.metrics.optionFontSize = source.optionChoiceFontSize
        }
        return engine
    }

    /// 「共几页」写的是最后一页的页码，不是张数：从 3 起共 3 页时为 5（在 EE 里看过）
    func lastNumber(_ doc: Document, _ out: DocumentLayout) -> Int { out.pageNumbers(doc).last ?? 0 }

    /// 背景、页眉页脚和页码：都不属于正文，每一页按它所在的节来画。
    private func dress(_ doc: Document, _ out: inout DocumentLayout) {
        var start = 0, base = 1, drawn: [String: [Op]] = [:], header: PageSection.Running?, footer: PageSection.Running?
        let count = lastNumber(doc, out)
        for i in out.pages.indices {
            let page = out.pages[i]
            let section = page.section.flatMap { doc.sections[$0] } ?? PageSection()
            if i == 0 || page.startsSection {
                base = section.firstNumber(after: i > 0 ? base + i - start - 1 : 0)
                start = i
                header = section.header ?? header
                footer = section.footer ?? footer
            }
            let number = i - start + base, isEven = number % 2 == 0
            func pick<T>(_ every: T, _ first: T?, _ even: T?) -> T { i == start && first != nil ? first! : isEven ? even ?? every : every }
            func fill(_ text: String) -> String {
                text.swapping("{页码}", for: NumberFormat(numerals: section.number?.numerals ?? .arabic, suffix: "").text(number)).swapping("{总页数}", for: String(count)).swapping("{卷名}", for: doc.name)
            }
            out.pages[i].backdrop = pick(section.every, section.first, section.even).flatMap { name -> [Op] in
                guard var figure = figures[name] else { return [] }
                // 带页码的背景每页都要重画
                let inner: [Paragraph] = (figure.texts ?? []).flatMap(\.paragraphs)
                let isFixed = !inner.contains { (p: Paragraph) in p.content.contains { $0.plainText.contains("{") } }
                if isFixed, let known = drawn[name] { return known }
                for t in (figure.texts ?? []).indices { figure.texts![t].paragraphs = figure.texts![t].paragraphs.map { filled($0, fill) } }
                let new = self.ops(of: figure, style: ParagraphStyle())
                if isFixed { drawn[name] = new }
                return new
            }.map { $0.moved(page.content.minX, page.content.minY) }
            if let color = section.color { out.pages[i].backdrop.insert(.fill(DrawPath(rect: CGRect(origin: .zero, size: out.pageSize)), Ink(color), isHatch: false), at: 0) }

            let content = page.content, height = out.pageSize.height
            let columns = section.columns ?? doc.page.columns
            if let line = section.divider, columns > 1, columns <= 255 {
                let gap = (section.columnGap ?? doc.page.columnGap) * pointsPerMM
                let step = columnWidth(columns, gap: section.columnGap ?? doc.page.columnGap, in: content.width) + gap
                // 线宽为 0 表示细线。虚线的节距暂按样本近似。
                let width = max(0.4, line.width)
                for col in 1..<columns {
                    let x = content.minX + step * CGFloat(col) - gap / 2
                    let path = DrawPath()
                    path.move(to: CGPoint(x: x, y: content.minY))
                    path.addLine(to: CGPoint(x: x, y: content.maxY))
                    let pattern: [CGFloat] = line.kind == 1 ? [width, 2 * width] : [line.kind == 2 ? 2 : 3, 2]
                    out.pages[i].backdrop.append(.stroke(path, width, Ink(line.color), dashed: false, pattern: line.kind == 0 ? [] : pattern))
                }
            }
            func line(_ text: String, size: CGFloat = 9, color: String = "#4A4E58") -> Box {
                var style = ParagraphStyle()
                style.size = size
                return setter(for: style, hex: color).box([.text(fill(text), .normal)], size: size)
            }
            func centered(_ text: String, y: CGFloat) -> [Op] {
                guard !text.isEmpty else { return [] }
                let box = line(text)
                return box.ops.map { $0.moved(content.midX - box.width / 2, y + 9 * 0.35) }
            }
            let gaps = (section.runningGaps ?? PageSection.defaultGaps).map { $0 * pointsPerMM }
            /// 页眉的底边、页脚的顶边离正文一定的距离，和 EE 一样
            func table(_ table: Table?, isHeader: Bool) -> [Op] {
                guard var table else { return [] }
                for c in table.cells.indices { table.cells[c].paragraphs = table.cells[c].paragraphs.map { filled($0, fill) } }
                let box = stacked(table, maxWidth: content.width)
                return box.ops.map { $0.moved(content.minX, (isHeader ? content.minY - gaps[0] - box.height : content.maxY + gaps[1]) + box.ascent) }
            }
            let top = content.minY / 2, bottom = (content.maxY + height) / 2
            /// 首页不显示只管设置它的那一节，接着用的节首页照常显示（和 EE 对照过）
            func shown(_ running: PageSection.Running?, _ own: PageSection.Running?) -> PageSection.Running? {
                guard own == nil, var running, running.hidesFirst else { return running }
                running.first = nil
                return running
            }
            /// 有自己的页眉页脚的节不再画整份文档的
            func running(_ own: PageSection.Running?, _ text: String, y: CGFloat) -> [Op] {
                guard let own, own.usesDocument != true else { return centered(text, y: y) }
                return table(pick(own.every, own.first.map { $0 }, own.even.map { $0 }), isHeader: y == top)
            }
            var ops = running(shown(header, section.header), doc.page.header, y: top) + running(shown(footer, section.footer), doc.page.footer, y: bottom)
            if let n = section.number, !(n.hidesFirst && i == start) {
                let box = line(n.text, size: n.size, color: n.color ?? "#000000"), k = pointsPerMM
                let inset = n.inset * k, isLeft = n.side == .left || n.side == (isEven ? .outer : .inner)
                let x: CGFloat = n.side == .center ? content.midX - box.width / 2 : isLeft ? content.minX + inset : content.maxX - inset - box.width
                ops += box.ops.map { $0.moved(x, n.isTop ? content.minY - n.gap * k - box.descent : content.maxY + n.gap * k + box.ascent) }
            }
            out.pages[i].furniture = ops
        }
    }

    /// 一栏多宽。打开的 .wsd 用文件里记的，改过纸张、边距以后对不上时按版心平分
    private func columnWidth(_ columns: Int, gap: Double, in width: CGFloat) -> CGFloat {
        let gaps = CGFloat(gap) * pointsPerMM * CGFloat(columns - 1), even = (width - gaps) / CGFloat(columns)
        if columns > 1, let own = wsdSource?.columnWidth(columns: columns, gap: gap), abs(CGFloat(own) * pointsPerMM - even) < pointsPerMM { return CGFloat(own) * pointsPerMM }
        return max(even, 40)
    }

    /// 每行下面的横线，画在行框的底边，左右到栏的两边，不管缩进和底框（在 EE 里量过，缩进是推断）
    fileprivate static func rowLine(_ style: ParagraphStyle, from left: CGFloat, to right: CGFloat, y: CGFloat) -> [Op] {
        guard let line = style.rowLine else { return [] }
        let path = DrawPath(), width = CGFloat(RowLine.width)
        path.addLines(between: [CGPoint(x: left, y: y), CGPoint(x: right, y: y)])
        return [.stroke(path, width, Ink(line.color), dashed: !line.dash.isEmpty, cap: .butt, pattern: line.dash.map { $0 * width })]
    }

    private func filled(_ paragraph: Paragraph, _ fill: (String) -> String) -> Paragraph {
        var paragraph = paragraph
        // EE 在母版文字的页码两边各留一个空格（封面目录文档模板的五页页脚都是）
        let isInText = wsdSource != nil && paragraph.content.count > 1
        paragraph.content = paragraph.content.map { part in
            let isToken = isInText && ["{页码}", "{总页数}"].contains(part.run?.text)
            return part.mapText { isToken ? " " + fill($0) + " " : fill($0) }
        }
        return paragraph
    }

    /// 排版进行到哪里。值类型，整题先在副本上试排，看会不会断页再决定要不要。
    private struct Flow {
        let engine: LayoutEngine
        let doc: Document
        let edition: Edition
        var content: CGRect
        var columns = 1, columnWidth: CGFloat = 0, columnGap: CGFloat = 0
        var section: String?
        var margins: [Double] = [], isMirrored = false
        var sectionStart = 0, firstNumber = 1
        /// 这一版里要排的段落
        let shown: [Int]
        let before: [Int: Int], after: [Int: Int]
        var out: DocumentLayout
        var y: CGFloat
        var column = 0
        /// 当前这一栏还没有内容
        var isFresh = true
        // 右侧配图占用的宽度和底边
        /// 绕排的图占的地方，上下是页面坐标
        var taken = Obstacles()
        /// 同一段内已固定在当前栏的浮动图标识
        struct PlacedFloatKey: Hashable {
            var paragraph: Int
            var name: String
            var occurrence: Int
        }
        struct PinnedFloat {
            var key: PlacedFloatKey
            var ops: [Op]
            var area: Obstacles.Area?
        }
        struct RollbackRequest {
            var targetPara: Int
            var trigger: PinnedFloat
        }

        /// 这一页放不下、挪到下一页的图
        var carried: [(ops: [Op], x: CGFloat, y: CGFloat, area: Obstacles.Area?)] = []
        /// 已经落位且在回退重排时保持不动、不再重复放置的浮动图
        var pinnedFloats: Set<PlacedFloatKey> = []
        /// 当前栏已放置的浮动图（回退时保留）
        var columnFloats: [PinnedFloat] = []
        var pendingRollback: RollbackRequest?
        var rollbacksInColumn = 0
        var breaksNext = false
        /// 题后的答题空间放不下
        var overflows = false

        init(engine: LayoutEngine, doc: Document, edition: Edition, editing: Bool) {
            let k = pointsPerMM, setup = doc.page
            self.engine = engine
            self.doc = doc
            self.edition = edition
            let size = CGSize(width: setup.width * k, height: setup.height * k)
            content = CGRect(x: setup.textLeft * k, y: setup.top * k,
                             width: max(setup.textWidth * k, 40),
                             height: max((setup.height - setup.top - setup.bottom) * k, 40))
            out = DocumentLayout(pageSize: size, content: content, document: doc)
            let visible = doc.paragraphs.indices.filter { edition.shows(doc.paragraphs[$0]) }
            shown = visible
            before = Dictionary(uniqueKeysWithValues: zip(visible.dropFirst(), visible))
            after = Dictionary(uniqueKeysWithValues: zip(visible, visible.dropFirst()))
            y = content.minY
            setRegion(nil)
        }

        /// 换用一节的页边距和栏数，之后翻到新页才生效。
        private mutating func setRegion(_ name: String?) {
            let k = pointsPerMM, page = doc.page, new = name.flatMap { doc.sections[$0] }, m = new?.margins ?? [page.textLeft, page.top, page.right, page.bottom]
            isMirrored = new?.isMirrored ?? false
            margins = m
            section = name
            if new != nil { firstNumber = new!.firstNumber(after: firstNumber + out.pages.count - 2 - sectionStart) }
            sectionStart = out.pages.count - 1
            out.pages[out.pages.count - 1].startsSection = true
            setContent()
            columns = max(new?.columns ?? page.columns, 1)
            columnGap = columns > 1 ? (new?.columnGap ?? page.columnGap) * k : 0
            columnWidth = engine.columnWidth(columns, gap: new?.columnGap ?? page.columnGap, in: content.width)
            y = content.minY
            markPage()
        }

        /// 左右页边距互换时，偶数页的版心在另一边。
        private mutating func setContent() {
            let k = pointsPerMM, m = margins, left = isMirrored && (firstNumber + out.pages.count - 1 - sectionStart) % 2 == 0 ? m[2] : m[0]
            content = CGRect(x: left * k, y: m[1] * k, width: max(out.pageSize.width - (m[0] + m[2]) * k, 40), height: max(out.pageSize.height - (m[1] + m[3]) * k, 40))
        }

        private mutating func markPage() {
            out.pages[out.pages.count - 1].content = content
            out.pages[out.pages.count - 1].section = section
        }

        private func question(_ i: Int?) -> UUID? { i.flatMap { doc.paragraphs[$0].question?.id } }

        /// 分成不宜拆开的块：标题连同它后面的一段或一题，一道题，一个普通段落。
        func blocks() -> [[Int]] {
            var out: [[Int]] = [], n = 0
            func startsPage(_ n: Int) -> Bool { doc.paragraphs[shown[n]].startsPage || doc.paragraphs[shown[n]].startsColumn || doc.paragraphs[shown[n]].section != nil }
            while n < shown.count {
                var end = n
                while end + 1 < shown.count, doc.paragraphs[shown[end]].keepsNext, !startsPage(end + 1) { end += 1 }
                // 打开的 .wsd 默认和 EE 一样按行分页，只有题干和选项放在一起
                if doc.source != nil, !doc.page.keepsQuestions {
                    if end == n, doc.paragraphs[shown[n]].question != nil, doc.paragraphs[shown[n]].kind != .options {
                        while end + 1 < shown.count, [.stem, .questionTitle].contains(doc.paragraphs[shown[end]].kind), question(shown[end + 1]) == question(shown[n]),
                              doc.paragraphs[shown[end + 1]].kind == .options || doc.paragraphs[shown[end + 1]].kind == .stem, !startsPage(end + 1) { end += 1 }
                        if doc.paragraphs[shown[end]].kind != .options { end = n }
                    }
                    out.append(Array(shown[n...end]))
                    n = end + 1
                    continue
                }
                while end + 1 < shown.count, isHeading(shown[end]), !startsPage(end + 1) { end += 1 }
                if let id = question(shown[end]) {
                    while end + 1 < shown.count, question(shown[end + 1]) == id, !startsPage(end + 1) { end += 1 }
                }
                out.append(Array(shown[n...end]))
                n = end + 1
            }
            return out
        }

        private func isHeading(_ i: Int) -> Bool { doc.paragraphs[i].kind.outlineRank != nil && doc.paragraphs[i].question == nil }

        private var minX: CGFloat { content.minX + CGFloat(column) * (columnWidth + columnGap) }
        /// 从头数第几栏
        var region: Int { (out.pages.count - 1) * columns + column }

        private mutating func newPage() {
            settleNotes()
            out.pages.append(LaidPage())
            column = 0
            setContent()
            start()
            markPage()
        }

        // MARK: 注释

        /// 注文的一行，还没定位置
        struct NoteLine { var box: Box, paragraph: Int, height: CGFloat, baseline: CGFloat, isEnd: Bool }
        /// 这一栏页底要放的，和上一栏放不下接着放的
        var notes: [NoteLine] = [], restNotes: [NoteLine] = []
        /// 全部尾注，正文排完再放
        var endNotes: [NoteLine] = []
        private static func ruleRoom() -> CGFloat { let look = NoteLook.current; return look.above + look.ruleWidth + look.below }
        /// 页底要留多高
        private func noteRoom(_ notes: [NoteLine]) -> CGFloat { notes.isEmpty ? 0 : Self.ruleRoom() + notes.reduce(0) { $0 + $1.height } }

        /// 一段里的注释在哪
        private func marks(in p: Paragraph) -> [(path: [CaretStep], offset: Int, note: Note)] {
            guard p.content.hasNote else { return [] }
            var out: [(path: [CaretStep], offset: Int, note: Note)] = []
            func collect(_ list: [Inline], _ path: [CaretStep]) {
                var offset = 0
                for inline in list {
                    if case .note(let note) = inline { out.append((path, offset, note)) } else {
                        for (slot, group) in inline.groups.enumerated() { collect(group, path + [CaretStep(offset: offset, slot: slot)]) }
                    }
                    offset += inline.length
                }
            }
            collect(p.content, [])
            return out
        }

        /// 把一个注释排成几行
        private func lines(of note: Note, at path: [CaretStep], _ offset: Int, paragraph: Int) -> [NoteLine] {
            let look = NoteLook.current, style = doc.noteStyle
            return note.rows.enumerated().flatMap { n, row -> [NoteLine] in
                var p = Paragraph(kind: .body, content: row, style: style)
                p.id = Self.noteID
                if n == 0 { (p.item, p.style.firstLineIndent) = (.number, -look.hang) }
                let prefix = path + [CaretStep(offset: offset, slot: n)]
                return engine.cachedLines(p, number: n == 0 ? note.label : nil, room: columnWidth).lines.map { line in
                    var box = line
                    for i in box.spots.indices { box.spots[i].path.insert(contentsOf: prefix, at: 0) }
                    for i in box.zones.indices { box.zones[i].path.insert(contentsOf: prefix, at: 0) }
                    let place = line.placement(in: p.style)
                    return NoteLine(box: box, paragraph: paragraph, height: place.height, baseline: place.baseline, isEnd: note.isEnd)
                }
            }
        }
        /// 排好的行按段落记着，编号固定才找得到
        private static let noteID = UUID(uuidString: "4E4F5445-0000-4000-8000-000000000001")!

        private mutating func add(_ line: NoteLine, at y: CGFloat) {
            let baseline = y + line.baseline
            out.pages[out.pages.count - 1].notes.append(LaidLine(
                paragraph: line.paragraph, frame: CGRect(x: minX, y: y, width: line.box.width, height: line.height), baseline: baseline, isParagraphEnd: false,
                limit: minX + columnWidth, origin: minX, spots: line.box.spots.map { $0.moved(minX, baseline) }, ops: line.box.ops.map { $0.moved(minX, baseline) }, zones: line.box.zones.map { $0.moved(minX, baseline) }))
        }
        private mutating func rule(at y: CGFloat) {
            let look = NoteLook.current, path = DrawPath()
            path.addLines(between: [CGPoint(x: minX, y: y), CGPoint(x: minX + columnWidth * look.rule, y: y)])
            out.pages[out.pages.count - 1].figures.append([.stroke(path, look.ruleWidth, Ink("#000000"), dashed: false)])
        }

        /// 这一栏排完了，把注文放到页底。只有一行正文带着很长的注文时会放不下，剩下的放到下一栏
        private mutating func settleNotes() {
            guard !notes.isEmpty else { return }
            let space = content.maxY - y - Self.ruleRoom()
            var fits: [NoteLine] = [], used: CGFloat = 0
            for line in notes {
                // 整栏都给注文时，至少放一行，免得没完没了
                guard used + line.height <= space + 0.01 || fits.isEmpty && isFresh else { break }
                fits.append(line)
                used += line.height
            }
            restNotes = Array(notes.dropFirst(fits.count))
            notes = []
            guard !fits.isEmpty else { return }
            var at = content.maxY - used
            rule(at: at - NoteLook.current.below)
            for line in fits { add(line, at: at); at += line.height }
        }

        /// 尾注接在正文后面
        private mutating func placeEndNotes() {
            guard !endNotes.isEmpty else { return }
            let all = endNotes, look = NoteLook.current
            endNotes = []
            if y + Self.ruleRoom() + all[0].height > content.maxY - noteRoom(notes) { newRegion() }
            y += look.above + bodyOffset
            rule(at: y)
            y += look.ruleWidth + look.below
            for line in all {
                if y + line.height > content.maxY - noteRoom(notes) + 0.01, !isFresh { newRegion() }
                add(line, at: y)
                y += line.height
                isFresh = false
            }
        }

        /// 换到下一栏，没有了才换页
        private mutating func newRegion() {
            settleNotes()
            guard column + 1 < columns else { return newPage() }
            column += 1
            start()
        }

        private mutating func start() {
            (notes, restNotes) = (restNotes, [])
            y = content.minY
            taken = Obstacles()
            columnFloats = []
            rollbacksInColumn = 0
            isFresh = true
            // 上一页放不下的图放在这一页，文字照样绕排
            for item in carried {
                out.pages[out.pages.count - 1].figures.append(item.ops.map { $0.moved(minX + item.x, item.y) })
                if let area = item.area { taken.areas.append(area) }
            }
            carried = []
        }

        /// 最后一页放不下的图另起一页
        mutating func finish() {
            if !carried.isEmpty { newRegion() }
            placeEndNotes()
            settleNotes()
            while !restNotes.isEmpty { newRegion(); settleNotes() }
        }

        /// 按 400 单位（1 毫米）取整，带正负号，和 EE 一致：
        /// `if (v % 400 > 200) v += 200; return (v / 400) * 400;`
        private func snap400(_ pt: CGFloat) -> CGFloat {
            let unit: CGFloat = 400.0 * 25.4 / 72.0
            var v = Int((pt * unit).rounded())
            if v % 400 > 200 { v += 200 }
            return CGFloat((v / 400) * 400) / unit
        }

        /// 图放到版心下边以外时：伸出去不到一半就往上推，超过一半就挪到下一页，超出多少就从版心顶端往下多少
        /// （和 EE 一致）
        private func settled(_ top: CGFloat, height: CGFloat) -> (top: CGFloat, isCarried: Bool) {
            let over = top + height - (content.maxY - noteRoom(notes))
            guard over > 0.5, top > content.minY + 0.5 else { return (top, false) }
            guard over > height / 2, height < content.height else { return (max(content.maxY - height, content.minY), false) }
            return (content.minY + max(top - content.maxY, bodyOffset), true)
        }

        /// WSD 0x81 浮动画布的纵向放置与跨页搬移，和 EE 一致。
        /// 上推和半高跨页都按含上下各 1 毫米边距的高度（`height + 2mm`）判断。
        private func settledWsdFloat(anchorY: CGFloat, dy: CGFloat, height: CGFloat) -> (figTop: CGFloat, isCarried: Bool) {
            let colTop = content.minY + bodyOffset
            let colBottom = content.maxY - CGFloat(doc.source?.cellPadding.bottom ?? 0)
            let colHeight = max(colBottom - colTop, 1)
            let outlineH = height + 2 * pointsPerMM
            let rowY = (anchorY - content.minY) + dy
            if rowY + outlineH > colHeight + 0.5, rowY > 0.5 {
                if rowY + outlineH / 2 > colHeight, outlineH < colHeight {
                    let nextRowY = max(0, rowY - colHeight)
                    return (colTop + nextRowY + pointsPerMM, true)
                }
                let pushedRowY = max(0, colHeight - outlineH)
                return (colTop + pushedRowY + pointsPerMM, false)
            }
            return (colTop + rowY + pointsPerMM, false)
        }

        /// 在保存块级回退快照前先执行换页/换栏/换节，确保快照位于块实际起始栏。
        mutating func prepareRegion(for block: [Int]) {
            let head = doc.paragraphs[block[0]]
            if breaksNext || head.startsPage || head.section != nil, y > content.minY || !isFresh || column > 0 { newPage() } else if head.startsColumn, !isFresh { newRegion() }
            if let name = head.section { setRegion(name) }
            breaksNext = false
        }

        /// 不超过半页的题整题移到下一页；更长的题可以跨页，但标题、题干不单独留在页末（自定规则）。
        mutating func place(_ block: [Int]) {
            overflows = false
            pendingRollback = nil
            var trial = self
            for i in block {
                trial.put(i)
                if trial.pendingRollback != nil { break }
            }
            if trial.pendingRollback != nil, !(trial.overflows && doc.page.keepsQuestions && !isFresh) {
                self = trial
                return
            }
            guard trial.region > region || trial.overflows, !isFresh else { self = trial; return }
            var fresh = self
            fresh.newRegion()
            let begin = fresh.region
            for i in block {
                fresh.put(i)
                if fresh.pendingRollback != nil { break }
            }
            let isWhole = fresh.region == begin && fresh.y - content.minY <= content.height / 2
            let keeps = doc.page.keepsQuestions && isWhole && block.contains { doc.paragraphs[$0].question != nil }
            self = keeps || (trial.splitsHead(of: block) && !fresh.splitsHead(of: block)) ? fresh : trial
        }

        /// 开头的标题、题目有没有和紧接着的内容分在两页。
        private func splitsHead(of block: [Int]) -> Bool {
            for (i, next) in zip(block, block.dropFirst()) {
                let isTitle = isHeading(i) || doc.paragraphs[i].kind == .questionTitle || doc.paragraphs[i].keepsNext
                guard isTitle else { return false }
                // “与下段同页”：这一段和下一段都整段留在一处（在 EE 里试了 16 种位置）
                if doc.paragraphs[i].keepsNext {
                    let places = Set(out.pages.indices.flatMap { n in out.pages[n].lines.filter { $0.paragraph == i || $0.paragraph == next }.map { [CGFloat(n), $0.origin] } })
                    if places.count > 1 { return true }
                    continue
                }
                let last = out.pages.lastIndex { $0.lines.contains { $0.paragraph == i } }
                let first = out.pages.firstIndex { $0.lines.contains { $0.paragraph == next } }
                guard let last, let first else { continue }
                if last != first || out.pages[last].lines.last(where: { $0.paragraph == i })?.origin != out.pages[first].lines.first(where: { $0.paragraph == next })?.origin { return true }
            }
            return false
        }

        // 正文整体下移，分页仍以原版心为准。整页画布有自己的坐标。
        private var bodyOffset: CGFloat { CGFloat(doc.source?.cellPadding.top ?? 0) }

        private func sameBox(_ a: Int?, _ b: Int?) -> Bool {
            guard let a, let b else { return false }
            let p = doc.paragraphs[a], q = doc.paragraphs[b]
            // 同题内同样的背景连成一框，不跨题（A04 07:08）
            guard p.style.fill == q.style.fill, p.style.frame == q.style.frame, p.question?.id == q.question?.id else { return false }
            // 样子相同、但用的不是同一个底框样式，或者不在同一格里时各画各的（出书模板）
            return engine.wsdSource?.sharesFrame(p, q) ?? true
        }

        /// 一段在本页的底框，能和上一段连起来就连成一个。
        private mutating func closePanel(_ i: Int, from top: CGFloat, to bottom: CGFloat) {
            let p = doc.paragraphs[i], previous = before[i], page = out.pages.count - 1
            guard p.style.fill != nil || p.style.frame != nil else { return }
            // 底框往版心外伸，文字仍和没有底框的段落对齐
            let frame = CGRect(x: minX - p.style.padding, y: top + bodyOffset, width: columnWidth + p.style.padding * 2, height: bottom - top)
            if let last = out.pages[page].panels.last, last.frame.minX == frame.minX, sameBox(previous, i), out.pages[page].lines.contains(where: { $0.paragraph == previous }) {
                out.pages[page].panels[out.pages[page].panels.count - 1].frame = last.frame.union(frame)
            } else {
                out.pages[page].panels.append(Panel(frame: frame, fill: p.style.fill, border: p.style.frame))
            }
        }

        /// 整页的表把最后一行加高到版心底部。内容本来就超过一页时不变。
        private func filled(_ p: Paragraph) -> Paragraph {
            guard p.content.count == 1, case .table(var table)? = p.content.first, table.fillsPage == true, !table.heights.isEmpty else { return p }
            let rows = engine.cachedLines(p, number: nil, room: columnWidth).lines
            let rest = content.maxY - y - rows.reduce(0) { $0 + $1.height }
            guard rest > 0, let last = rows.last(where: { ($0.tableRow?.height ?? 0) > 0 })?.tableRow else { return p }
            table.heights[table.heights.count - 1] = Double(last.height + rest)
            var new = p
            new.content = [.table(table)]
            return new
        }

        /// 查找当前栏中与纵坐标区间 `[top, bottom)` 重叠的最早段落（只看上下是否重叠）。
        private func findFirstParaInCurrentColumn(top: CGFloat, bottom: CGFloat, before currentPara: Int) -> Int? {
            let pageLines = out.pages[out.pages.count - 1].lines
            var best: Int?
            for line in pageLines.reversed() {
                guard abs(line.origin - minX) < 0.5, line.paragraph < currentPara else { continue }
                let lineTop = line.frame.minY - bodyOffset
                let lineBottom = line.frame.maxY - bodyOffset
                if lineBottom <= top + 0.01 { break }
                if lineTop < bottom - 0.01 {
                    best = best.map { min($0, line.paragraph) } ?? line.paragraph
                }
            }
            return best
        }

        /// 行底的空白允许与配图重叠，按这一段字号的文字下沿判断是否绕排
        private func settledText(_ p: Paragraph) -> Obstacles {
            guard doc.source != nil, !taken.areas.isEmpty else { return taken }
            let size = p.style.size, text = Box(ascent: Rise.standard.ascent * size, descent: Rise.standard.descent * size)
            var out = taken
            out.textBottom = text.placement(in: p.style).baseline + text.descent
            return out
        }

        /// 把浮动的图放到页面上，放不下时留给下一页。isPlaced 表示绕排的地方已经让出来了
        private mutating func hang(_ ops: [Op], x: CGFloat, top: CGFloat, height: CGFloat, area: Obstacles.Area?, isPlaced: Bool = false, anchorY: CGFloat? = nil, inCellAt cellOrigin: CGPoint? = nil, floatKey: PlacedFloatKey? = nil) {
            if let cellOrigin, case .figure(let name, _) = ops.first,
               let figure = engine.figures[name],
               let pad = doc.source?.canvasInset(for: name, figure: figure) {
                let exact = engine.exactWsdSolidRect(for: name, figure: figure)
                let exactOrigin = CGPoint(x: pad.x + (exact?.minX ?? 0), y: pad.y + (exact?.minY ?? 0))
                let drawX = snap400((cellOrigin.x + x) - exactOrigin.x) + pad.x
                let drawY = snap400((cellOrigin.y + top) - exactOrigin.y) + pad.y
                guard !ops.isEmpty else { return }
                out.pages[out.pages.count - 1].figures.append(ops.map { $0.moved(drawX, drawY) })
                return
            }
            if case .figure(let name, _) = ops.first,
               let figure = engine.figures[name], let dy = figure.offset?[1],
               let pad = doc.source?.canvasInset(for: name, figure: figure) {
                let baseY = anchorY ?? y
                let exact = engine.exactWsdSolidRect(for: name, figure: figure)
                let effectiveH = exact?.height ?? height
                let place = settledWsdFloat(anchorY: baseY, dy: dy, height: effectiveH)
                let origTop = content.minY + bodyOffset + (baseY - content.minY) + dy + pointsPerMM
                if abs(place.figTop - origTop) > 0.5, doc.page.keepsQuestions { overflows = true }
                // 和 EE 一致：
                // 无论原位、页底上推还是跨页搬移，都在绘制时按画布原点做一次 400 单位整毫米吸附。
                let exactOrigin = CGPoint(x: pad.x + (exact?.minX ?? 0), y: pad.y + (exact?.minY ?? 0))
                let drawX = snap400((minX + x) - exactOrigin.x) + pad.x
                let drawY = snap400(place.figTop - exactOrigin.y) + pad.y
                let areaTop = place.figTop - bodyOffset
                let movedArea = area?.moved(areaTop)
                if place.isCarried {
                    carried.append((ops, drawX - minX, drawY, movedArea))
                    return
                }
                if !isPlaced, let movedArea { taken.areas.append(movedArea) }
                let drawn = ops.isEmpty ? [] : ops.map { $0.moved(drawX, drawY) }
                if let floatKey { columnFloats.append(PinnedFloat(key: floatKey, ops: drawn, area: movedArea)) }
                guard !drawn.isEmpty else { return }
                out.pages[out.pages.count - 1].figures.append(drawn)
                return
            }
            let place = settled(top, height: height)
            if place.top != top, doc.page.keepsQuestions { overflows = true }
            let movedArea = area?.moved(place.top)
            if place.isCarried { carried.append((ops, x, place.top, movedArea)); return }
            if !isPlaced, let movedArea { taken.areas.append(movedArea) }
            let drawn = ops.isEmpty ? [] : ops.map { $0.moved(minX + x, place.top) }
            if let floatKey { columnFloats.append(PinnedFloat(key: floatKey, ops: drawn, area: movedArea)) }
            guard !drawn.isEmpty else { return }
            out.pages[out.pages.count - 1].figures.append(drawn)
        }

        private mutating func put(_ i: Int) {
            let p = filled(doc.paragraphs[i]), previous = before[i], next = after[i], isBlank = edition.state(of: p) == .blank
            let boxed = p.style.fill != nil || p.style.frame != nil
            // 边线穿过文字时，它自己的粗细不占高度
            func pad(_ isInLine: Bool?) -> CGFloat { boxed ? LayoutEngine.gridded((p.style.paddingY ?? p.style.padding) + (isInLine == true ? 0 : p.style.frame?.width ?? 0)) : 0 }
            let padTop = pad(p.style.frame?.startsInLine), padBottom = pad(p.style.frame?.endsInLine)
            /// 首行、末行的中间：基线往上 0.3 个字高（在 EE 里换字号、行距、线宽量的）
            let middle = 0.3 * p.style.size
            var lastBase = y
            y += LayoutEngine.gridded(p.style.before)
            if boxed, !sameBox(previous, i) { y += padTop }
            // 选项的上下多空一些，连着的几段选项之间不空（在 EE 里看过）
            func isOptions(_ i: Int?) -> Bool { i.map { doc.paragraphs[$0].kind == .options || engine.startsWithOption(doc.paragraphs[$0]) } ?? false }
            // EE 的试题间距只作用在题内的选项段。正文里的独立选项没有这段空。
            let optionMargin = doc.source != nil && p.question == nil ? 0 : engine.metrics.optionMargin
            if isOptions(i), !isOptions(previous) { y += optionMargin }

            if let name = p.figure, let figure = engine.figures[name] {
                let key = PlacedFloatKey(paragraph: i, name: name, occurrence: -1)
                if !pinnedFloats.contains(key) {
                    let area = Obstacles.Area(span: (columnWidth - figure.width - Obstacles.gap)...columnWidth, top: 0, bottom: figure.height + Obstacles.gap)
                    let ops = engine.ops(of: figure, name: name, style: p.style)
                    hang(isBlank ? [] : ops, x: columnWidth - figure.width, top: y + bodyOffset, height: figure.height, area: area, floatKey: key)
                }
            }
            let paraStartY = y
            var floatOcc = 0
            /// 每幅绕排的图从段内多高的地方量起：EE 排到图所在的那一行才放图，再重排这一行，所以取放图以前那一行的顶端
            var anchors: [Int: CGFloat] = [:]
            func anchorTop(_ occurrence: Int) -> CGFloat? {
                guard p.content.first.map({ engine.isFloating($0) }) != true || occurrence > 0 else { return 0 }
                let number = engine.numbers[p.id], size = p.style.size, wide = columnWidth
                var laid = engine.cachedLines(p, number: number, room: wide)
                if !taken.areas.isEmpty {
                    let taken = settledText(p), whole = engine.wholeWidth(p)
                    laid = engine.cachedLines(p, number: number, room: wide) { taken.room(at: paraStartY + $0, size: size, width: wide, whole: whole) }
                }
                var top: CGFloat = 0
                for (n, line) in laid.lines.enumerated() {
                    top += laid.clearance[n] ?? 0
                    let height = line.height(in: p.style)
                    // 排到下一页去的，等排到那一行再放
                    if paraStartY + bodyOffset + top + height > content.maxY + 0.01 { return nil }
                    if line.floats.contains(where: { $0.occurrence == occurrence }) { return top }
                    top += height
                }
                return 0
            }
            for case .figure(let name) in p.content {
                guard let figure = engine.figures[name], figure.offset != nil else { continue }
                let key = PlacedFloatKey(paragraph: i, name: name, occurrence: floatOcc)
                floatOcc += 1
                guard !pinnedFloats.contains(key) else { continue }
                guard figure.wraps == true, let anchor = anchorTop(key.occurrence) else { continue }
                anchors[key.occurrence] = anchor
                let anchorY = paraStartY + anchor
                let leftEdge = p.style.leftIndent * p.style.size, rightEdge = columnWidth - p.style.rightIndent * p.style.size
                guard let area = engine.floatArea(of: figure, name: name, left: leftEdge, right: rightEdge) else { continue }
                let exact = doc.source != nil ? engine.exactWsdSolidRect(for: name, figure: figure) : nil
                let effH: CGFloat = exact?.height ?? CGFloat(figure.height)
                let movedArea: Obstacles.Area
                let isCarried: Bool
                let drawnOps: [Op]
                let side: CGFloat = figure.side == .center ? (leftEdge + rightEdge) / 2 : figure.side == .right ? rightEdge : leftEdge
                let x = side + (figure.offset?[0] ?? 0)
                if doc.source != nil {
                    let dy = figure.offset?[1] ?? 0
                    let place = settledWsdFloat(anchorY: anchorY, dy: dy, height: effH)
                    let origTop = content.minY + bodyOffset + (anchorY - content.minY) + dy + pointsPerMM
                    if abs(place.figTop - origTop) > 0.5, doc.page.keepsQuestions { overflows = true }
                    isCarried = place.isCarried
                    movedArea = area.moved(place.figTop - bodyOffset)
                    if !isCarried, movedArea.top < paraStartY - 0.01 {
                        let ops = engine.ops(of: figure, name: name, style: p.style)
                        let padInset = doc.source?.canvasInset(for: name, figure: figure) ?? .zero
                        let exactOrigin = CGPoint(x: padInset.x + (exact?.minX ?? 0), y: padInset.y + (exact?.minY ?? 0))
                        let drawX = snap400((minX + x) - exactOrigin.x) + padInset.x
                        let drawY = snap400(place.figTop - exactOrigin.y) + padInset.y
                        drawnOps = isBlank ? [] : ops.map { $0.moved(drawX, drawY) }
                    } else {
                        drawnOps = []
                    }
                } else {
                    let size = CGFloat(p.style.size)
                    let textBox = Box(ascent: Rise.standard.ascent * size, descent: Rise.standard.descent * size)
                    let textTopOffset = textBox.placement(in: p.style).baseline - max(textBox.ascent, size * 0.86)
                    let origTop = anchorY + textTopOffset + (figure.offset?[1] ?? 0)
                    let place = settled(origTop, height: figure.height)
                    if place.top != origTop, doc.page.keepsQuestions { overflows = true }
                    isCarried = place.isCarried
                    movedArea = area.moved(place.top)
                    if !isCarried, movedArea.top < paraStartY - 0.01 {
                        let ops = engine.ops(of: figure, name: name, style: p.style)
                        drawnOps = isBlank ? [] : ops.map { $0.moved(minX + x, place.top) }
                    } else {
                        drawnOps = []
                    }
                }
                if !isCarried {
                    // 和 EE 一致：绕排浮动图顶边高于当前段起始 Y（负向 dy 或页底上推）
                    // 且与本栏更早段落纵向重叠时，回退至最早重叠段落重排，同时保留该浮动图及绕排区域。
                    if movedArea.top < paraStartY - 0.01,
                       let targetPara = findFirstParaInCurrentColumn(top: movedArea.top, bottom: movedArea.bottom, before: i) {
                        pendingRollback = RollbackRequest(targetPara: targetPara, trigger: PinnedFloat(key: key, ops: drawnOps, area: movedArea))
                        return
                    }
                    taken.areas.append(movedArea)
                }
            }
            taken = settledText(p)
            // 图和栏一样宽时，字排到图下面去；表格不绕排，和图碰上时也放到下面
            let unpushed = y
            if taken.isBlocked(at: y, size: p.style.size, width: columnWidth) || p.hasTable && taken.touches(engine.cachedLines(p, number: nil, room: columnWidth).tableSpan, at: y, size: p.style.size) { y = max(y, taken.bottom(at: y, size: p.style.size) + (p.hasTable ? Obstacles.gap : 0)) }

            let pushed = y - unpushed

            // 选项不能分成左右两截
            let whole = taken.areas.isEmpty ? nil : engine.wholeWidth(p)
            func room(at top: CGFloat) -> Obstacles.Room { p.hasTable ? (0, columnWidth, nil, 0) : taken.room(at: top, size: p.style.size, width: columnWidth, whole: whole) }
            /// 从 y 开始，段内每个高度能用的左右边界
            func space(from y: CGFloat) -> (CGFloat) -> Obstacles.Room {
                let taken = taken, wide = columnWidth, size = p.style.size, isPlain = p.hasTable
                return { isPlain ? (0, wide, nil, 0) : taken.room(at: y + $0, size: size, width: wide, whole: whole) }
            }
            func broken(_ space: @escaping (CGFloat) -> Obstacles.Room) -> Lines {
                engine.cachedLines(p, number: engine.numbers[p.id], room: columnWidth, space: space)
            }
            var laid: Lines, spaces = space(from: y)
            if !taken.areas.isEmpty {
                laid = broken(spaces)
            } else {
                laid = engine.cachedLines(p, number: engine.numbers[p.id], room: columnWidth)
            }
            if let notice = laid.notice { out.notices.append(LayoutNotice(paragraph: i, text: notice)) }

            var hasBroken = false
            /// 画出挂在第 n 行的浮动图
            func hangFloats(of line: Box, _ n: Int, base: CGFloat) {
                // 和 .wsd 一样，浮动图从文字的顶端量起，不含行距；首行若被本段自身宽图推下，WSD 锚点仍取推前原位
                let baseline = y + bodyOffset + base, left = minX + room(at: y).left
                let textTop = baseline - max(line.ascent, p.style.size * 0.86)
                if line.tableRow != nil {
                    for float in line.floats {
                        hang(isBlank ? [] : float.ops, x: float.origin.x, top: float.origin.y, height: float.height, area: nil, isPlaced: true, inCellAt: CGPoint(x: left, y: y + bodyOffset))
                    }
                } else {
                    for float in line.floats {
                        let key: PlacedFloatKey? = if case .figure(let name, _) = float.ops.first {
                            PlacedFloatKey(paragraph: i, name: name, occurrence: float.occurrence)
                        } else { nil }
                        if let key, pinnedFloats.contains(key) { continue }
                        // 换过页的从现在这一行量，还没给它让过地方
                        let known = hasBroken && n > 0 ? nil : anchors[float.occurrence], anchorY = known.map { paraStartY + $0 } ?? (n == 0 ? paraStartY : y)
                        hang(isBlank ? [] : float.ops, x: float.origin.x, top: textTop - (known == nil || hasBroken ? 0 : y - anchorY) + float.origin.y, height: float.height, area: float.area, isPlaced: known != nil, anchorY: anchorY, floatKey: key)
                    }
                }
            }
            var panelTop: CGFloat?
            var n = 0, marks = isBlank ? [] : marks(in: p)
            while n < laid.lines.count {
                defer { n += 1 }
                y += laid.clearance[n] ?? 0
                var hasHung = false
                var line = laid.lines[n], (height, base, blank) = line.fullPlacement(in: p.style)
                // 不超过半页的表格行不拆开
                let need = line.tableRow.map { $0.height <= content.height / 2 ? max($0.height, height) : height } ?? height
                // 这一行里的注释，页底要给它们留地方
                let own = marks.isEmpty ? [] : marks.filter { mark in line.spots.contains { $0.offset == mark.offset && $0.path == mark.path && !$0.isLineEnd } }
                marks.removeAll { mark in own.contains { $0.offset == mark.offset && $0.path == mark.path } }
                let added = own.flatMap { lines(of: $0.note, at: $0.path, $0.offset, paragraph: i) }, foot = added.filter { !$0.isEnd }
                let bottom = foot.isEmpty && notes.isEmpty ? content.maxY : content.maxY - noteRoom(notes + foot)
                // 严格判断：这一行自己的内容底边不能超出栏底，不留余量。
                let isOver = if line.tableRow == nil {
                    y + bodyOffset + need - blank > bottom - CGFloat(doc.source?.cellPadding.bottom ?? 0)
                } else {
                    y + need > bottom + 0.01
                }
                if isOver, y > content.minY {
                    // 被自己的图推到页底放不下时，图留在这一页，只把字挪到下一页（在 EE 里试过）
                    if n == 0, pushed > 0, line.tableRow == nil { hangFloats(of: line, n, base: base); hasHung = true }
                    if let panelTop { closePanel(i, from: panelTop, to: y) }
                    panelTop = nil
                    newRegion()
                    hasBroken = true
                    // 因“与下段同页”挪到页首的，EE 仍留段前距；自然换页的不留（出书模板第 3、5、8 页）
                    if n == 0, p.keepsNext { y += LayoutEngine.gridded(p.style.before) }
                    if boxed { y += padTop }
                    // 重复的表头只是画出来，点它不会选中
                    if let header = line.tableRow?.header, header.height < content.height / 2 {
                        if !isBlank { out.pages[out.pages.count - 1].figures.append(header.ops.map { $0.moved(minX + room(at: y).left, y + bodyOffset) }) }
                        y += header.height
                    }
                    // 上一页挪过来的图占了地方，剩下的行按新的宽度重新折
                    if !taken.areas.isEmpty, !p.hasTable {
                        let above = laid.lines.indices.prefix(n).reduce(CGFloat(0)) { $0 + laid.lines[$1].height(in: p.style) + (laid.clearance[$1] ?? 0) }, old = spaces, new = space(from: y - above)
                        spaces = { $0 < above - 0.01 ? old($0) : new($0) }
                        let again = broken(spaces)
                        if again.lines.count > n {
                            laid = again
                            line = laid.lines[n]
                            y += laid.clearance[n] ?? 0
                        }
                    }
                    // 换页后的第一行上面没有东西可收
                    line.tucked = 0
                    (height, base, blank) = line.fullPlacement(in: p.style)
                }
                if panelTop == nil { panelTop = n == 0 && p.style.frame?.startsInLine == true && !sameBox(previous, i) ? y + base - middle : y - (n > 0 || !sameBox(previous, i) ? padTop : 0) }
                lastBase = y + base
                let free = room(at: y), left = minX + free.left, limit = minX + free.right
                let baseline = y + bodyOffset + base
                out.pages[out.pages.count - 1].lines.append(LaidLine(
                    paragraph: i, frame: CGRect(x: left, y: y + bodyOffset, width: line.width, height: height),
                    baseline: baseline, isParagraphEnd: n == laid.lines.count - 1, limit: limit, origin: minX,
                    spots: line.spots.map { $0.moved(left, baseline) },
                    ops: isBlank ? [] : line.ops.map { $0.moved(left, baseline) } + LayoutEngine.rowLine(p.style, from: minX, to: minX + columnWidth, y: y + bodyOffset + height),
                    zones: line.zones.map { $0.moved(left, baseline) }))
                if !hasHung { hangFloats(of: line, n, base: base) }
                y += height
                isFresh = false
                notes += foot
                endNotes += added.filter(\.isEnd)
            }
            if isOptions(i), !isOptions(next) { y += optionMargin }
            let isBoxEnd = boxed && !sameBox(i, next)
            if let panelTop { closePanel(i, from: panelTop, to: isBoxEnd && p.style.frame?.endsInLine == true ? max(lastBase - middle, panelTop) : y + (isBoxEnd ? padBottom : 0)) }
            if isBoxEnd { y += padBottom }
            y += LayoutEngine.gridded(p.style.after)

            // 题末
            guard let ref = p.question, question(next) != ref.id else { return }
            if edition.leavesRoom, ref.answerSpace > 0 {
                y += ref.answerSpace * pointsPerMM
                overflows = y > content.maxY
            }
            breaksNext = ref.breaksAfter
        }
    }

    func setter(for style: ParagraphStyle, hex: String) -> MathTypesetter {
        var setter = MathTypesetter(fonts: (style.mathFont ?? metrics.look.family).flatMap { mathFamilies[$0] } ?? fonts, metrics: metrics, style: style, hex: hex)
        setter.families = mathFamilies
        setter.edition = edition
        setter.object = { inline in
            switch inline {
            case .figure(let name): figures[name].map { box(of: $0, name: name, style: style, maxWidth: .infinity) } ?? Box()
            case .table(let table): stacked(table, maxWidth: .infinity)
            default: Box()
            }
        }
        return setter
    }

    private func key(_ p: Paragraph, number: String?, room: CGFloat) -> LineCache.Key {
        var used: [Figure] = [], inner: [String] = []
        func collect(_ content: [Inline]) {
            for inline in content {
                if case .figure(let name) = inline, let figure = figures[name] { used.append(figure) }
                if case .table(let table) = inline { inner += table.cells.flatMap(\.paragraphs).map { numbers[$0.id] ?? "" } }
                inline.groups.forEach(collect)
            }
        }
        collect(p.content)
        return LineCache.Key(paragraph: p, number: number, width: room, fonts: fonts, metrics: metrics, columns: defaultOptionColumns, edition: edition, figures: used,
                             pictures: used.flatMap { ($0.pictures ?? []).map { pictures[$0.name] } }, inner: inner)
    }

    private func cachedLines(_ p: Paragraph, number: String?, room: CGFloat) -> Lines {
        let key = key(p, number: number, room: room)
        if let known = cache.lines[key] { return known }
        let lines = breakLines(p, number: number) { _, _ in room }
        if cache.lines.count > 4000 { cache.lines = [:] }
        cache.lines[key] = lines
        return lines
    }

    /// 旁边有图的段落。space 给出段内每个高度能用的左右边界
    private func cachedLines(_ p: Paragraph, number: String?, room: CGFloat, space: @escaping (CGFloat) -> Obstacles.Room) -> Lines {
        let key = key(p, number: number, room: room)
        if let known = cache.beside[key]?.first(where: { $0.asked.allSatisfy { space($0.offset) == $0.room } }) { return known.lines }
        final class Asked { var list: [(offset: CGFloat, room: Obstacles.Room)] = [] }
        let asked = Asked()
        func ask(_ offset: CGFloat) -> Obstacles.Room {
            if let last = asked.list.last, last.offset == offset { return last.room }
            let room = space(offset)
            asked.list.append((offset, room))
            return room
        }
        let lines = breakLines(p, number: number, width: { let r = ask($1); return r.right - r.left }, hole: { ask($0).hole }, column: (room, { ask($0).left }, { ask($0).clearance }))
        if cache.beside.count > 4000 { cache.beside = [:] }
        // 同一段换过几个位置时留最近的几份
        cache.beside[key] = [.init(asked: asked.list, lines: lines)] + (cache.beside[key] ?? []).prefix(3)
        return lines
    }

    // MARK: 一段

    /// hole 是从 offset 开始的那一行中间被图占去的一截，字分在它两边（EE 也这样排）
    private func breakLines(_ source: Paragraph, number: String?, width full: (Int, CGFloat) -> CGFloat, hole: (CGFloat) -> ClosedRange<CGFloat>? = { _ in nil }, column: (width: CGFloat, left: (CGFloat) -> CGFloat, clearance: (CGFloat) -> CGFloat)? = nil) -> Lines {
        var p = source
        // EE 里没有编号的段落不悬挂
        if wsdSource != nil, p.item == .none { p.style.firstLineIndent = max(p.style.firstLineIndent, 0) }
        let size = p.style.size, right = p.style.rightIndent * size
        func width(_ line: Int, _ offset: CGFloat) -> CGFloat { max(full(line, offset) - right, size) }
        var setter = setter(for: p.style, hex: p.style.color)
        var figureRise: Rise?
        setter.plainSymbols = wsdSource?.plainSymbols(in: source) ?? []
        for item in wsdSource?.formulas(in: source) ?? [] {
            if item.isFigure { figureRise = Rise.union(figureRise, FontCache.shared.rise(of: FontCache.shared.font(item.font, size))); continue }
            setter.objects[item.offset] = (FontCache.shared.rise(of: FontCache.shared.font(item.font, size)), item.rowGap.map { CGFloat($0) }, item.isSimpleScript, item.box, item.font)
        }
        let left = p.style.leftIndent * size
        let mark = FontCache.shared.line("→", FontCache.shared.font("STIXTwoMath-Regular", size * 0.7))

        let isAutomatic = p.style.ornament != nil && wsdSource?.isAutomaticLabel(p) == true
        let head = numberBox(of: p, number ?? "", room: width(0, 0) - (isAutomatic ? 0 : left), indent: isAutomatic ? 0 : left + p.style.firstLineIndent * size)

        if startsWithOption(p) { return optionLines(p, setter: setter, left: left, width: width, column: column.map { ($0.width - right, $0.left, $0.clearance) }) }

        let pieces = pieces(of: p.content, setter: setter, size: size, maxWidth: width(0, 0) - left)
        var lines: [Box] = [], offset: CGFloat = 0, i = 0, floatOccurrence = 0
        let firstIndent = isAutomatic ? 0 : left + p.style.firstLineIndent * size
        // 编号在悬挂的距离里靠左、居中或靠右；带花边的由花边决定
        // 居中和右对齐时不留悬挂的距离，文字紧跟编号（在 EE 里试了五种缩进）
        let isFree = wsdSource != nil && head.label == nil && (p.style.align == .center || p.style.align == .right)
        let spare = head.label == nil && p.item != .none && !isFree ? max(0, left - firstIndent - head.width) : 0
        let numberX = firstIndent + (p.style.numberFormat.align == .center ? spare / 2 : p.style.numberFormat.align == .right ? spare : 0)
        // 段首的全角左括号从文字该开始的地方往左收半格，有没有编号都一样，折到行首的不收（在 EE 里试了五种括号、五种编号和缩进）
        let opening = trimsOpening(p) ? size / 2 : 0
        var clearance: [Int: CGFloat] = [:]
        while i < pieces.count || lines.isEmpty {
            // 这一行整个被图占了，排到图下面去
            if let drop = column?.clearance(offset), drop > 0 {
                clearance[lines.count] = drop
                offset += drop
            }
            let isFirst = lines.isEmpty
            var start: CGFloat
            if isFirst, head.width > 0, isFree {
                start = firstIndent + head.width
            } else if head.width > 0 && p.style.firstLineIndent < 0 {
                // 编号比悬挂的距离宽时，文字紧跟编号，折行仍回到悬挂的位置
                start = isFirst || p.style.hangsNumber ? max(left, firstIndent + head.width) : left
            } else {
                start = isFirst || p.style.hangsNumber && head.width > 0 ? firstIndent + head.width : left
            }
            if isFirst { start -= opening }
            let limit = width(lines.count, offset)
            func place(_ table: Table, at offsetInText: Int, isFirst: Bool, inline: Bool = false, hasText: Bool = false, rise: Rise? = nil) {
                var rows = tableRows(table, at: offsetInText, maxWidth: limit - left)
                // EE 把段落的左缩进算两次，放在段首时再加首行缩进；放不下时顶着栏的右边，往左伸进缩进里（自造文件量过六种缩进）
                let align = table.align ?? p.style.align, start = left * 2 + (isFirst && p.item == .none ? max(p.style.firstLineIndent, 0) * size : 0), spare = limit - start - rows[0].width
                let shift = min(start + (align == .center ? spare / 2 : align == .right ? spare : 0), max(limit - rows[0].width, 0))
                let margins = table.margins.flatMap { $0.count == 4 ? $0 : nil } ?? (table.fillsPage == true && wsdSource != nil ? [0, 0, 0, 0] : Table.defaultMargins)
                rows[0].ascent += margins[1]
                rows[rows.count - 1].descent += margins[3]
                // 同一段里表格后面还有字时，那行字自己有行高，不用补
                if !inline, !hasText, table.fillsPage != true, p.style.isCompact || (wsdSource != nil && p.style.minimumHeight > 0) {
                    // 独立表格后面的空锚点行：
                    // 先从表格底边退回一个行高和下边距，再往下推进锚点行自己的高度，不高于表格底边。
                    // 空锚点行的高低看表格前最后一个字，是公式就按公式字体（十种结尾、四种行高量过）
                    let rise = rise ?? .standard
                    let anchor = Box(ascent: size * rise.ascent, descent: size * rise.descent, rise: rise)
                    let linerHeight = p.style.isCompact ? size : size * CGFloat(p.style.lineSpacing)
                    rows[rows.count - 1].descent += max(0, anchor.height(in: p.style) - linerHeight - margins[3])
                }
                for n in rows.indices {
                    var line = Box()
                    line.add(rows[n], x: shift)
                    line.mark(.table)
                    line.tableRow = rows[n].tableRow
                    line.floats = rows[n].floats.map { f in
                        var f = f
                        f.origin.x += shift
                        if n == 0 { f.origin.y += margins[1] }
                        return f
                    }
                    if let header = rows[n].tableRow?.header {
                        line.tableRow?.header = (header.height, header.ops.map { $0.moved(shift, 0) })
                    }
                    rows[n] = line
                    offset += line.height
                }
                lines += rows
            }
            if i < pieces.count, case .table(let table) = pieces[i].kind {
                let hasText = if i + 1 < pieces.count, case .atom = pieces[i + 1].kind { true } else { false }
                place(table, at: pieces[i].offset, isFirst: isFirst, hasText: hasText)
                i += 1
                continue
            }
            // 打开的 .wsd 里，行中间的表格放在这一行下面，表格后面的文字接着排在这一行
            var below: [(table: Table, offset: Int)] = []
            // 下层的图排在前面
            var floats: [Box.Float] = [], under = 0
            var x = start, placed: [(MathTypesetter.Atom, CGFloat)] = [], extra: [(offset: Int, op: Op)] = [], spots: [Spot] = []
            var broke = false, hasTab = false
            var lastBreak: (index: Int, count: Int)?
            // 图左边的字有几个；到了图右边以后 gap 为 nil
            var gap = hole(offset), cut: (count: Int, room: CGFloat)?, starts = true
            let first = i
            loop: while i < pieces.count {
                let offset = pieces[i].offset
                switch pieces[i].kind {
                case .softBreak:
                    spots.append(MathTypesetter.spot(offset, x: x, size: size))
                    i += 1
                    let arrow = FontCache.shared.line("↓", FontCache.shared.font("STIXTwoMath-Regular", size * 0.7))
                    extra.append((offset, .mark(arrow, CGPoint(x: x + 2, y: 0))))
                    broke = true
                    break loop
                case .tab:
                    spots.append(MathTypesetter.spot(offset, x: x, size: size))
                    extra.append((offset, .mark(mark, CGPoint(x: x + 2, y: 0))))
                    // 制表符后面放不下时，连同制表符一起换行，右边的括号在下一行仍靠右
                    if !placed.isEmpty { lastBreak = (i, placed.count) }
                    // 花边撑满整行时，制表位仍按没撑开时的位置算
                    let drift = isFirst ? head.tabDrift : 0
                    var next = tabEnd(from: x - drift, limit: limit - drift, before: pieces[(i + 1)...], isFirst: placed.isEmpty, content: p.content, stops: p.style.tabs, toEnd: p.style.endTab ?? (p.kind == .contents ? .dots : nil), size: size)
                    next.x += drift
                    extra += leader(next.leader, from: x, to: next.x, size: size, ink: Ink(p.style.color)).map { (offset, $0) }
                    x = next.x
                    hasTab = true
                    i += 1
                case .option(let letter):
                    spots.append(MathTypesetter.spot(offset, x: x, size: size))
                    extra += letter.ops.map { (offset, $0.moved(x, 0)) }
                    x += letter.width
                    i += 1
                case .table(let table) where wsdSource != nil:
                    below.append((table, offset))
                    i += 1
                case .table:
                    // 表格另起一行
                    broke = true
                    break loop
                case .float(let name, let figure):
                    spots.append(MathTypesetter.spot(offset, x: x, size: size))
                    // 绕排时这一行变窄，图仍以整栏为准
                    let edge: CGFloat = figure.wraps == true ? column.map { $0.width - right } ?? width(0, .greatestFiniteMagnitude) : limit
                    floats.insert(float(figure, name, p.style, left: left, right: edge, occurrence: floatOccurrence), at: figure.isInFront == true ? floats.count : under)
                    floatOccurrence += 1
                    if figure.isInFront != true { under += 1 }
                    i += 1
                case .atom(let atom):
                    // 压缩过的左括号折到行首恢复成一整格，段落开头的仍只占半格
                    let lead = starts ? (offset == 0 ? 0 : atom.indent) : atom.lead
                    // 这个字和下一个字之间的空也得放得下，只有右括号后面的不算（在 EE 里试了二十多种，见 audit/ee-wrap-gaps）
                    var trail: CGFloat = 0
                    if i + 1 < pieces.count, atom.kind != .close, atom.kind != .space, case .atom(let next) = pieces[i + 1].kind { trail = max(next.lead, 0) }
                    if let own = gap, x + lead + atom.box.width - atom.overhang(size) > own.lowerBound + 0.1, atom.kind != .space {
                        // 图左边排满了，从图的右边接着排
                        if !placed.isEmpty {
                            let back = lastBreak ?? (first, 0)
                            i = back.index
                            placed.removeLast(placed.count - back.count)
                            extra.removeAll { $0.offset >= pieces[i].offset }
                            spots.removeAll { $0.offset >= pieces[i].offset }
                        }
                        cut = (placed.count, own.lowerBound)
                        x = max(x, own.upperBound)
                        (gap, lastBreak, starts) = (nil, nil, true)
                        continue
                    }
                    // 字宽和间隙各有零头，差不到 0.1 磅的当作放得下
                    if x + lead + atom.box.width - atom.overhang(size) + trail > limit + 0.1, !placed.isEmpty, atom.kind != .space {
                        if let lastBreak {
                            i = lastBreak.index
                            placed.removeLast(placed.count - lastBreak.count)
                            extra.removeAll { $0.offset >= pieces[i].offset }
                            spots.removeAll { $0.offset >= pieces[i].offset }
                        }
                        broke = false
                        break loop
                    }
                    x += lead
                    placed.append((atom, x))
                    starts = false
                    x += atom.box.width
                    i += 1
                    if i < pieces.count, case .atom(let next) = pieces[i].kind, canBreak(atom, next) {
                        lastBreak = (i, placed.count)
                    }
                }
            }
            // 行尾的落点。自动折行时它和下一行开头是同一个位置
            if i >= pieces.count, !broke { spots.append(MathTypesetter.spot(p.content.length, x: x, size: size)) }
            var line = Box()
            if isFirst, !head.ops.isEmpty {
                var head = head
                // 装饰里编号的字体不影响这一行的高低，只看装饰占的上下
                if head.label != nil { head.rise = nil }
                line.add(head, x: numberX)
                line.label = head.label
                // 花边内的编号按普通字高算。正文稍后独立加入，向量等高公式仍会撑开本行。
                if let label = head.label, line.ascent <= label.ascent {
                    line.ascent = min(line.ascent, size * Rise.standard.ascent)
                }
            }
            let end = min(placed.last.map { $0.1 + $0.0.box.width } ?? start, max(limit, start))
            if i < pieces.count, !broke {
                var spot = MathTypesetter.spot(pieces[i].offset, x: end, size: size)
                spot.isLineEnd = true
                spots.append(spot)
            }
            // 居中时连标签一起算
            let slack = limit - max(end, isFirst ? firstIndent + head.outline : 0)
            let isLast = i >= pieces.count || broke
            var shift: CGFloat = 0, stretch: CGFloat = 0
            let before = cut?.count ?? 0
            // 分成两截时左边一截各自拉齐
            if let cut, p.style.align == .justify, !hasTab, before > 1 {
                let (atom, ax) = placed[before - 1], rest = cut.room - ax - atom.box.width
                if rest > 0, rest < size * 3 { for n in 1..<before { placed[n].1 += rest * CGFloat(n) / CGFloat(before - 1) } }
            }
            switch p.style.align {
            case .center where cut != nil, .right where cut != nil: break
            // 首行缩进不算，悬挂的算，在它和右边之间连编号一起居中（在 EE 里试了五种缩进，有没有编号都试了）
            case .center:
                let edge = isFirst ? left + min(p.style.firstLineIndent, 0) * size : left
                let from = isFirst ? (head.ops.isEmpty ? start + opening : firstIndent) : start
                shift = max((slack + edge - from) / 2, min(edge - from, 0))
            case .right: shift = max(0, slack)
            // 有制表符时不拉开字距，否则对不齐
            case .justify where !hasTab && !isLast && slack < max(size * 3, (limit - left) / 3) && placed.count - before > 1: stretch = slack / CGFloat(placed.count - before - 1)
            default: break
            }
            // 居中、靠右的行里有制表符时，往右移的距离取整到默认制表位的倍数（EE 里四种对齐和缩进共 176 行都是这样）
            if hasTab, wsdSource != nil, shift > 0, head.label == nil {
                let step = TabStop.step * pointsPerMM
                shift = floor((shift + 0.01) / step) * step
            }
            var drawn: [(MathTypesetter.Atom, CGFloat)] = []
            for (n, (atom, ax)) in placed.enumerated() {
                let px = ax + CGFloat(max(n - before, 0)) * stretch
                line.add(atom.box, x: px)
                drawn.append((atom, px))
            }
            line.appendUnderlines(drawn)
            line.ops = (line.ops + extra.map(\.op)).map { $0.moved(shift, 0) }
            // 两端对齐时行尾落点跟着最右边的字走
            line.spots = (line.spots + spots.map { $0.isLineEnd && stretch > 0 ? $0.moved(slack, 0) : $0 }).map { $0.moved(shift, 0) }
            line.width = max(end + shift + (stretch > 0 ? slack : 0), 0)
            // 只有图而没有文字时按图自己的字体，没有记录时以混排行高兜底。浮动图本身不应增加正文的字深。
            if wsdSource != nil, !floats.isEmpty, placed.isEmpty { line.rise = Rise.union(Rise.union(line.rise, .standard), figureRise ?? .math) }
            // 空行按段落自己的中文字体；段落的主要字体就是西文时按西文
            let blank = FontCache.shared.rise(of: FontCache.shared.font(p.style.emptyFont ?? p.style.cjkFont, p.style.size)), rise = line.rise ?? blank
            if p.style.emptyFont != nil, placed.isEmpty, floats.isEmpty { line.rise = rise }
            line.ascent = max(line.ascent, size * rise.ascent)
            line.descent = max(line.descent, size * rise.descent)
            if isFirst, !head.ops.isEmpty {
                // 编号和后面第一段同样的字合成一组，余下的字另算
                let own = { (atom: MathTypesetter.Atom) in atom.box.rise ?? .standard }, length = p.content.first?.length ?? 0
                // 空格没有高低
                let shown = placed.filter { $0.0.kind != .space }, first = shown.first?.0
                let end = first.map { max($0.box.spots.first?.offset ?? 0, length - 1) } ?? 0
                let count = shown.prefix { ($0.0.box.spots.first?.offset ?? 0) <= end && own($0.0) == own(first!) }.count
                line.lead = Rise.union(head.label == nil ? head.rise : nil, first.map(own) ?? blank)
                line.rise = shown.dropFirst(count).reduce(nil) { Rise.union($0, own($1.0)) }
            }
            line.floats = floats
            // 表格占一个字符。还跟着正文时，保留当前基线，表格上下不额外补最小行高。
            let inline = below.contains { $0.offset + 1 < p.content.length }
            line.anchorsInlineTable = inline
            line.tuck(under: lines.last, in: p.style)
            let (height, base) = line.placement(in: p.style)
            for stop in p.style.tabs where stop.kind == .bar {
                line.ops.append(.rule(CGRect(x: stop.position * pointsPerMM, y: -base, width: 0.6, height: height), Ink(p.style.color)))
            }
            offset += height
            lines.append(line)
            let last = placed.last { $0.0.kind != .space }?.0
            for item in below { place(item.table, at: item.offset, isFirst: false, inline: inline, rise: last.map { $0.isMath ? .math : $0.box.rise ?? .standard }) }
            // 以软回车结尾时，下面还有一个空行可以停光标
            if broke, i >= pieces.count {
                var empty = Box(width: left, ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent)
                empty.spots = [MathTypesetter.spot(p.content.length, x: left, size: size)]
                lines.append(empty)
            }
        }
        if let last = lines.last?.tableRow, last.height >= 0 { lines[lines.count - 1].spots.append(MathTypesetter.spot(p.content.length, x: lines[lines.count - 1].width, size: size).lowered(to: lines[lines.count - 1].descent)) }
        let isTooWide = lines.contains { $0.width > width(0, 0) + 1 && $0.tableRow == nil }
        return Lines(lines: lines, notice: isTooWide ? "有内容比版心还宽" : nil, clearance: clearance)
    }

    /// 编号的外观和编号本身
    private func numberLook(_ p: Paragraph, _ number: String) -> (style: ParagraphStyle, box: Box) {
        var style = p.style
        let face = style.numberFont
        style.size = face?.size ?? (p.item == .bullet ? style.size * 0.6 : style.size)
        style.cjkFont = face?.cjkFont ?? style.cjkFont
        style.latinFont = face?.latinFont ?? style.latinFont
        style.bold = face?.bold ?? style.bold
        style.italic = face?.italic ?? style.italic
        // 装饰是按字号放大的，里面的编号和标题一样大
        if p.style.ornament != nil { style.size = p.style.size }
        // 编号与标签：汉字数字间不加空，且始终压缩全角标点（和 EE 一致）
        var plain = self
        plain.metrics.wordGap = 0
        plain.metrics.halfPunctuation = true
        return (style, plain.setter(for: style, hex: style.numberColor ?? style.color).box([.text(number, .normal)], size: style.size).withoutSpots())
    }

    /// 编号从离正文左边多远开始
    func labelStart(_ p: Paragraph) -> CGFloat { wsdSource?.isAutomaticLabel(p) == true ? 0 : (p.style.leftIndent + p.style.firstLineIndent) * p.style.size }

    /// 标题装饰撑开以后的样子，以及里面的编号
    func ornamentArt(of p: Paragraph, _ number: String, room: CGFloat?, indent: CGFloat) -> (art: Ornament.Placed, number: Box)? {
        guard p.item != .none, let ornament = p.style.ornament else { return nil }
        let head = numberLook(p, number).box
        let art = ornament.placed(size: p.style.size, numberWidth: head.width, numberAlign: p.style.numberFormat.align, room: room.map { Double($0) }) { textX in
            var title = p
            let from = textX + Double(indent)
            (title.item, title.style.align, title.style.leftIndent, title.style.firstLineIndent, title.style.rightIndent) = (.none, .left, from / p.style.size, 0, 0)
            return Double(breakLines(title, number: nil) { _, _ in 4000 }.lines.first?.width ?? 0) - from
        }
        return art.map { ($0, head) }
    }

    /// 不算装饰和编号，第一行的文字和公式比基线高出多少
    func firstAscent(of p: Paragraph, from: CGFloat, room: CGFloat?) -> CGFloat {
        var title = p
        (title.item, title.style.ornament, title.style.firstLineIndent) = (.none, nil, 0)
        title.style.leftIndent = Double(from) / p.style.size
        return breakLines(title, number: nil) { _, _ in room ?? 4000 }.lines.first?.ascent ?? 0
    }

    private func numberBox(of p: Paragraph, _ number: String, room: CGFloat? = nil, indent: CGFloat = 0) -> Box {
        guard p.item != .none else { return Box() }
        let (style, plain) = numberLook(p, number)
        var head = plain
        let art = ornamentArt(of: p, number, room: room, indent: indent)?.art
        if let art {
            let ops = ops(of: art.figure, style: style).map { $0.moved(0, -art.baseline) }
            var label = Box(width: art.textX, ops: ops)
            label.label = (CGFloat(art.baseline), CGFloat(max(0, art.figure.height - art.baseline)))
            label.add(head, x: art.numberX - head.width / 2, y: art.numberY)
            // 里面的编号画在装饰上，不参与这一行的高低
            (label.ascent, label.descent, label.rise) = (0, 0, nil)
            (label.width, label.outline, label.tabDrift) = (art.textX, art.figure.width, art.textX - art.plainTextX)
            return label
        }
        // 编号后面只加编号自己的留空，不额外加中西文间距（和 EE 一致）
        // 编号在行里的高低看它的中文字体，数字实际用什么字体都一样；字号不影响这一行
        if p.item != .bullet {
            let rise = FontCache.shared.rise(of: FontCache.shared.font(style.cjkFont, style.size))
            (head.rise, head.ascent, head.descent) = (rise, min(head.ascent, p.style.size * Rise.standard.ascent), min(head.descent, p.style.size * Rise.standard.descent))
        }
        if !number.isEmpty {
            let unit: CGFloat = 400.0 * 25.4 / 72.0
            let fontH = Int(Double(Int((p.style.size * 100).rounded())) * 1.41111111)
            let gapPct = Int((p.style.numberFormat.gap * 100).rounded())
            head.width += CGFloat((gapPct * fontH) / 100) / unit
        }
        return head
    }

    /// 内容以全角左括号开头。压缩标点的文档里括号本来就只占半格，不用再收
    private func trimsOpening(_ p: Paragraph) -> Bool {
        guard !metrics.halfPunctuation, let first = p.content.first?.run?.text.first else { return false }
        return "（《【「『〈〔“‘".contains(first)
    }

    /// 段前、段后，以及底框的内边距连同线宽，EE 都向下取整到 0.04 毫米（线宽、内边距、段前段后各试了 8–12 种）
    static func gridded(_ height: CGFloat) -> CGFloat {
        let step = 0.04 * pointsPerMM
        return floor(height / step + 0.001) * step
    }

    /// 编号连同后面的空有多宽
    public func numberWidth(of p: Paragraph, _ number: String) -> CGFloat { numberBox(of: p, number).width }

    /// 制表符跳到哪里。规则和原版一致：依次试右边的制表位，要对齐的字符不在这一段里、或者放不下时换下一个，都不行就按默认间距。
    /// 一段文字到下一个制表符或换行为止，有几个等号时对齐第一个。
    private func tabEnd(from x: CGFloat, limit: CGFloat, before rest: ArraySlice<Piece>, isFirst: Bool, content: [Inline], stops: [TabStop], toEnd: TabStop.Leader?, size: CGFloat) -> (x: CGFloat, leader: TabStop.Leader) {
        /// 从制表符后面到 anchors 里的字符有多宽；不给 anchors 时为整段的宽度
        func width(to anchors: Set<Character>?) -> CGFloat? {
            var w: CGFloat = 0, isFirst = isFirst
            for piece in rest {
                switch piece.kind {
                case .tab, .softBreak, .table: return anchors == nil ? w : nil
                case .option(let letter): w += letter.width
                case .float: continue
                case .atom(let atom):
                    w += isFirst ? 0 : atom.lead
                    if let anchors, let spot = atom.box.spots.first(where: { spot in
                        spot.path.isEmpty && content.unit(at: spot.offset)?.run?.text.first.map(anchors.contains) == true
                    }) { return w + spot.x }
                    w += atom.box.width
                }
                isFirst = false
            }
            return anchors == nil ? w : nil
        }
        for stop in stops.sorted(by: { $0.position < $1.position }) where stop.kind != .bar {
            let at = stop.position * pointsPerMM
            guard at > x + 0.01, at <= limit + 0.01 else { continue }
            var end = at
            switch stop.kind {
            case .left, .bar: break
            case .center: end -= width(to: nil)! / 2
            case .right: end -= width(to: nil)!
            case .decimal, .equals:
                guard let w = width(to: stop.anchors) else { continue }
                end -= w
            }
            if end > x { return (end, stop.leader) }
        }
        if let first = rest.first, case .choice = content.unit(at: first.offset) {
            return (max(x, limit - (width(to: nil) ?? 0)), .none)
        }
        // 目录里的页码靠右，中间用点连起来
        if let toEnd { return (max(x, limit - (width(to: nil) ?? 0)), toEnd) }
        let step = TabStop.step * pointsPerMM
        return ((floor((x + 0.01) / step) + 1) * step, .none)
    }

    /// 等号制表位放在哪里能让每行都放得下：最宽的左边再加一点，毫米。没有等号时为 nil。
    public func equalsPosition(for range: ClosedRange<Int>, in doc: Document) -> Double? {
        var engine = self
        engine.figures.merge(doc.figures) { $1 }
        let numbers = doc.numbering()
        var widest: CGFloat?
        for p in doc.paragraphs[range] {
            let size = p.style.size, setter = engine.setter(for: p.style, hex: p.style.color)
            for (n, row) in p.content.split(separator: .softBreak, omittingEmptySubsequences: false).enumerated() where Array(row).hasRelation {
                let units = Array(row).filter { $0 != .tab }
                guard let at = (0..<units.length).first(where: { units.unit(at: $0)?.run?.text.first.map(TabStop.relations.contains) == true }) else { continue }
                var start = p.style.leftIndent * size
                if n == 0 {
                    start += p.style.firstLineIndent * size
                    if let number = numbers[p.id], !number.isEmpty { start = max(p.style.leftIndent * size, start + engine.numberWidth(of: p, number)) }
                }
                // 等号前的空隙也算在内
                widest = max(widest ?? 0, start + setter.box(units.slice(0..<at), size: size).width + size * 0.26)
            }
        }
        return widest.map { ((Double($0) / pointsPerMM + 0.3) * 2).rounded(.up) / 2 }
    }

    /// 前导线。点和短线从右边排起，几行的才能上下对齐
    private func leader(_ kind: TabStop.Leader, from a: CGFloat, to b: CGFloat, size: CGFloat, ink: Ink) -> [Op] {
        let y = kind == .middleDots ? -size * 0.3 : kind == .dashes ? -size * 0.28 : kind == .line ? size * 0.2 : -size * 0.04
        let path = DrawPath()
        switch kind {
        case .none: return []
        case .line: return [.rule(CGRect(x: a, y: y, width: b - a, height: max(size * 0.04, 0.5)), ink)]
        case .dots, .middleDots:
            for x in stride(from: b - size * 0.5, to: a + size * 0.2, by: -size * 0.54) { path.addEllipse(in: CGRect(x: x, y: y - size * 0.05, width: size * 0.1, height: size * 0.1)) }
        case .dashes:
            for x in stride(from: b - size * 0.3, to: a, by: -size / 3) { path.addRect(CGRect(x: x, y: y, width: size * 0.25, height: max(size * 0.045, 0.5))) }
        }
        return [.fill(path, ink, isHatch: false)]
    }

    /// 选项按列对齐，字母自动生成；列数和选项个数无关。
    ///
    /// 没有指定列数时，取每一项都不用折行的最大列数；指定了列数就保留，长选项在自己的列里折行。
    /// 有整块公式怎么折都放不下时才减少列数，并给出提示（自定规则）。
    private func optionLines(_ p: Paragraph, setter: MathTypesetter, left: CGFloat, width: (Int, CGFloat) -> CGFloat, column: (width: CGFloat, left: (CGFloat) -> CGFloat, clearance: (CGFloat) -> CGFloat)?) -> Lines {
        let size = p.style.size, indent = left + p.style.firstLineIndent * size, gap = p.style.optionGap * CGFloat(metrics.optionFontSize ?? size)
        // 图在左边时，缩进落在图的范围里就不另外空
        func inset(_ y: CGFloat) -> CGFloat { max(indent - (column?.left(y) ?? 0), 0) }
        let full = (column?.width ?? width(0, 0)) - indent
        var lines: [Box] = [], offset: CGFloat = 0, clearance: [Int: CGFloat] = [:]
        func available(_ top: CGFloat) -> CGFloat { width(lines.count, top) - inset(top) }
        func planAt(_ top: CGFloat) -> OptionPlan {
            optionPlan(p, setter: setter, room: available(top), full: full, nextWidth: { available(top + $0) })
        }
        var plan = planAt(0)
        // 第一项无法起排时整段移到图下，再按新的宽度分列。
        if let first = plan.atoms.first?.first, let letter = plan.letters.first,
           letter.width + first.box.width > available(0) + 0.5,
           let drop = column?.clearance(0), drop > 0, available(drop) > available(0) {
            offset = drop
            clearance[0] = drop
            plan = planAt(drop)
        }
        let (options, letters, atoms, columns, notice) = (plan.options, plan.letters, plan.atoms, plan.columns, plan.notice)
        // 挂在这一段的浮动图都从第一行量，下层的在前面
        var floats: [Box.Float] = [], under = 0
        for (n, name) in p.content.compactMap({ if case .figure(let name) = $0, isFloating($0) { name } else { nil } }).enumerated() {
            let figure = figures[name]!, edge = figure.wraps == true ? column?.width ?? width(0, .greatestFiniteMagnitude) : width(0, 0)
            floats.insert(float(figure, name, p.style, left: left, right: edge, occurrence: n), at: figure.isInFront == true ? floats.count : under)
            if figure.isInFront != true { under += 1 }
        }
        if p.content.contains(.tab), p.style.tabs.isEmpty, column == nil, floats.isEmpty,
           let lines = tabbedOptions(plan, setter: setter, size: size, gap: gap, indent: indent,
                                     columns: p.optionColumns ?? defaultOptionColumns, full: full) {
            return lines
        }
        // 格子宽度按整栏平分，先留出一份间距，和 EE 的列位置一致；图旁边只减少列数，格子不变窄
        let cell = (full - (plan.grid > 1 ? metrics.optionReserve : 0)) / CGFloat(plan.grid)

        for start in stride(from: 0, to: options.count, by: columns) {
            if width(lines.count, offset) <= size, let drop = column?.clearance(offset), drop > 0 {
                clearance[lines.count, default: 0] += drop
                offset += drop
            }
            // 后续项遇到不可拆分的长公式，标号留在原行，公式在图下接排。
            var continued = false
            if columns == 1, start > 0, let first = atoms[start].first,
               first.box.width + letters[start].width > available(offset) + 0.5,
               let drop = column?.clearance(offset), drop > 0 {
                var label = Box(ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent)
                let x = inset(offset)
                label.add(letters[start], x: x)
                var spot = MathTypesetter.spot(options[start].base, x: x + letters[start].width, size: size)
                spot.isLineEnd = true
                label.spots.append(spot)
                let height = label.height(in: p.style)
                if available(offset + max(drop, height)) > available(offset) {
                    lines.append(label)
                    clearance[lines.count] = max(drop - height, 0)
                    offset += max(drop, height)
                    continued = true
                }
            }
            let room = available(offset), inset = inset(offset)
            var row: [Box] = []
            let isSingle = columns == 1 || options.count == 1
            for c in 0..<min(columns, options.count - start) {
                let n = start + c, letter = letters[n]
                // 四格中也可能用三格排左项、一格排右项，或反过来。
                let startX = c == 1 ? plan.secondColumn ?? cell : CGFloat(c) * cell
                let x = inset + startX
                let span = c == 0 ? plan.secondColumn ?? cell : cell
                let limit = (c < columns - 1 ? span - gap : room - startX) - letter.width
                for (k, line) in wrap(atoms[n], options[n].content, base: options[n].base, size: size, limit: limit).enumerated() {
                    // 单列时行高只看这一行里的内容，全是公式就不按汉字垫高（见 audit/ee-options）
                    if k == row.count { row.append(isSingle && line.rise != nil ? Box() : Box(ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent)) }
                    if k == 0, !continued {
                        // 选项字母对行高的影响（在 EE 里试了四种字号，单列、两列、四列，字、公式、向量）：
                        // 第一行照实算；单列的后几行按上一项末尾那个字的字体算；一行有几个选项时先取整到格，第一项只有向量一类时除外。
                        // 取整时不紧凑的要按汉字补足，紧凑的只看字母自己
                        var shown = letter
                        if start > 0 || !isSingle && !options[0].content.allSatisfy({ $0.run == nil }) { shown = letter.withoutHeight() }
                        if isSingle, start > 0, let last = atoms[start - 1].last {
                            let rise = last.isMath ? Rise.math : last.box.rise ?? .standard
                            (shown.ascent, shown.descent, shown.rise) = (size * rise.ascent, size * rise.descent, rise)
                        } else if !isSingle, shown.rise == nil {
                            row[0].letterRise = Rise.union(row[0].letterRise ?? (p.style.isCompact ? nil : .standard), letter.rise ?? .times)
                        }
                        row[0].add(shown, x: x)
                    }
                    row[k].add(line, x: x + letter.width)
                }
            }
            for k in row.indices { row[k].tuck(under: k > 0 ? row[k - 1] : lines.last, in: p.style) }
            offset += row.reduce(0) { $0 + $1.height(in: p.style) }
            lines += row
        }
        if !floats.isEmpty {
            lines[0].floats = floats
            // 光标能停在挂着的图和第一个选项之间
            lines[0].spots += (0..<options[0].base).filter { _ in p.content.first != .option }.map { MathTypesetter.spot($0, x: inset(0), size: size) }
        }
        return Lines(lines: lines, notice: notice, clearance: clearance)
    }

    /// EE 的选项内有普通制表符时，制表符和下一项都跳到后面的列起点。
    /// 一项独占整行仍放不下时，回到原有的折行逻辑。
    private func tabbedOptions(_ plan: OptionPlan, setter: MathTypesetter, size: CGFloat, gap: CGFloat,
                               indent: CGFloat, columns: Int, full: CGFloat) -> Lines? {
        guard columns > 1, full > metrics.optionReserve else { return nil }
        let cell = (full - metrics.optionReserve) / CGFloat(columns)
        func next(_ x: CGFloat) -> CGFloat { (floor(x / cell) + 1) * cell }
        func empty() -> Box { Box(ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent) }
        var rows: [Box] = [], row = empty(), start: CGFloat = 0
        for (i, option) in plan.options.enumerated() {
            var item = plan.letters[i], offset = option.base
            for (j, segment) in option.content.split(separator: .tab, omittingEmptySubsequences: false).enumerated() {
                let content = Array(segment)
                let x = j == 0 ? item.width : next(item.width)
                item.add(setter.box(content, size: size, base: offset), x: x)
                offset += content.length + 1
            }
            guard item.width <= full + 0.5 else { return nil }
            if start > 0, start + item.width > full + 0.5 {
                rows.append(row)
                row = empty()
                start = 0
            }
            row.add(item, x: indent + start)
            start = max(next(start + item.width), ceil((start + item.width + gap) / cell) * cell)
        }
        rows.append(row)
        return Lines(lines: rows, notice: nil)
    }

    /// 选项分好的内容和要排的列数
    private struct OptionPlan {
        var options: [(base: Int, content: [Inline])], letters: [Box], atoms: [[MathTypesetter.Atom]], columns: Int, notice: String?
        /// 整栏平分成几格
        var grid: Int
        /// 两列不等宽时第二列距段首的距离。
        var secondColumn: CGFloat?
    }

    /// 选项段落排几列
    func optionColumns(_ p: Paragraph, room: CGFloat) -> Int {
        let size = p.style.size
        let room = room - (p.style.leftIndent + p.style.firstLineIndent + p.style.rightIndent) * size
        return optionPlan(p, setter: setter(for: p.style, hex: p.style.color), room: room, full: room).columns
    }

    /// 浮动图相对这一行放在哪里，left、right 是量位置用的两边
    private func float(_ figure: Figure, _ name: String, _ style: ParagraphStyle, left: CGFloat, right: CGFloat, occurrence: Int) -> Box.Float {
        let side: CGFloat = figure.side == .center ? (left + right) / 2 : figure.side == .right ? right : left
        return .init(ops: ops(of: figure, name: name, style: style), origin: CGPoint(x: side + (figure.offset?[0] ?? 0), y: figure.offset?[1] ?? 0),
                     height: exactWsdSolidRect(for: name, figure: figure)?.height ?? CGFloat(figure.height), area: floatArea(of: figure, name: name, left: left, right: right), occurrence: occurrence)
    }
    /// 图放在段落旁边，不占文字里的位置
    private func isFloating(_ inline: Inline) -> Bool { if case .figure(let name) = inline { figures[name]?.offset != nil } else { false } }
    /// 从选项开始的段落。开头挂着的浮动图不算
    private func startsWithOption(_ p: Paragraph) -> Bool { p.content.first { !isFloating($0) } == .option }

    /// 选项段落排在图的哪一边，看第一个选项的字母和开头不能拆的一块放不放得下
    func wholeWidth(_ p: Paragraph) -> Obstacles.Whole? {
        guard startsWithOption(p) else { return nil }
        let plan = optionPlan(p, setter: setter(for: p.style, hex: p.style.color), room: .infinity, full: .infinity), size = CGFloat(p.style.size)
        return .init(width: (plan.letters.first?.width ?? 0) + (plan.atoms.first?.first?.box.width ?? 0), indent: (p.style.leftIndent + p.style.firstLineIndent) * size)
    }

    private func optionPlan(_ p: Paragraph, setter: MathTypesetter, room: CGFloat, full: CGFloat, nextWidth: (CGFloat) -> CGFloat = { _ in 0 }) -> OptionPlan {
        let size = p.style.size, gap = p.style.optionGap * CGFloat(metrics.optionFontSize ?? size)
        var options: [(base: Int, content: [Inline])] = [], position = 0
        for inline in p.content {
            position += inline.length
            // 第一个选项前面只有挂着的浮动图，见 startsWithOption
            if inline == .option { options.append((position, [])) } else if !options.isEmpty { options[options.count - 1].content.append(inline) }
        }
        let letters = options.indices.map { n in
            var box = setter.box([.text(NumberFormat(numerals: .letter, suffix: ".").text(n + 1), .normal)], size: size).withoutSpots()
            // EE 的标号按四分之一字高取整。原模板可能另有标号字体，暂只对测过的西文字体使用。
            if p.style.latinFont == "Times New Roman", size > 0 {
                let quarter = size / 4
                box.width = (floor(box.width / quarter) + 2) * quarter
            } else {
                box.width = max(box.width + size * 0.3, size * 1.5)
            }
            return box
        }
        // 浮动图另外画，不占格子
        let atoms = options.map { option in
            var base = option.base, out: [MathTypesetter.Atom] = []
            for part in option.content.split(omittingEmptySubsequences: false, whereSeparator: isFloating) {
                out += setter.atoms(Array(part), size: size, base: base)
                base += part.reduce(0) { $0 + $1.length } + 1
            }
            return out
        }

        /// 每项在这个列数下能不能放进自己的格子：一行放下，或者至少最大的整块放得下
        /// 不是末列的，内容加最小空不超过格子；末列右边也要留出最小空，
        /// 格子可以放宽到占用右边预留的宽度。
        func fits(_ columns: Int, wrapping: Bool) -> Bool {
            let reserve = columns > 1 ? CGFloat(metrics.optionReserve) : 0, cell = (full - reserve) / CGFloat(columns)
            return options.indices.allSatisfy { n in
                let isLast = n % columns == columns - 1
                let slot = isLast ? (columns > 1 ? min(cell + reserve, full - gap - CGFloat(columns - 1) * cell) : full) : cell - gap
                let limit = slot - letters[n].width
                let need = wrapping ? atoms[n].map(\.box.width).max() ?? 0 : atoms[n].reduce(0) { $0 + $1.lead + $1.box.width }
                return need <= limit + 0.5
            }
        }
        let wanted = max(1, p.optionColumns ?? defaultOptionColumns)
        // 4 列放不下时：多于 4 项先降 3 列再降 2 列；不超过 4 项直接降 2 列
        let fallbacks = options.count > 4 ? [3, 2, 1] : fallbackColumns
        let candidates = [wanted] + fallbacks.filter { $0 < wanted }
        let grid = candidates.first { fits($0, wrapping: p.optionColumns != nil) } ?? 1
        // 图旁按整栏四格的格点试排。两列时，右项取能容纳 A、C 的最靠左格点。
        // D 所在行可能已经越过图底，需按该行的实际可用宽度判断。
        if room < full - 0.01, wanted == 4, p.optionColumns == nil, options.count == 4,
           fallbackColumns.contains(2), !p.content.contains(.tab) {
            let quarter = (full - metrics.optionReserve) / 4
            let need = options.indices.map { n in atoms[n].reduce(letters[n].width) { $0 + $1.lead + $1.box.width } }
            // 内容右边加最小空不超过这一行的宽度
            func fitsEnd(_ n: Int, at x: CGFloat, in span: CGFloat) -> Bool {
                x + need[n] + gap <= span + 0.001
            }
            if grid == 4, fitsEnd(3, at: 3 * quarter, in: room) {
                return OptionPlan(options: options, letters: letters, atoms: atoms, columns: 4, notice: nil, grid: 4)
            }
            var row = Box(ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent)
            for i in 0...1 {
                row.add(letters[i], x: 0)
                for atom in atoms[i] { row.add(atom.box, x: 0) }
            }
            let second = nextWidth(row.height(in: p.style))
            let left = max(need[0], need[2]) + gap
            for x in [quarter, quarter * 2, quarter * 3] where left <= x + 0.5 {
                if fitsEnd(1, at: x, in: room), fitsEnd(3, at: x, in: second) {
                    return OptionPlan(options: options, letters: letters, atoms: atoms, columns: 2, notice: nil,
                                      grid: 4, secondColumn: x)
                }
            }
            return OptionPlan(options: options, letters: letters, atoms: atoms, columns: 1, notice: nil, grid: 1)
        }
        // 4 项自动排版先试四等分、二等分；两者都放不下时，EE 还会试 3:1 和 1:3。
        // 这里只处理整栏的情况。
        if grid == 1, wanted == 4, options.count == 4, room >= full - 0.01,
           fallbackColumns.contains(2), !p.content.contains(.tab) {
            let quarter = (full - metrics.optionReserve) / 4
            let need = options.indices.map { n in
                atoms[n].reduce(letters[n].width) { $0 + $1.lead + $1.box.width }
            }
            let left = max(need[0], need[2]) + gap, right = max(need[1], need[3])
            for split in [3, 1] {
                let col1 = quarter * CGFloat(split)
                // 末列右边也要留出最小空
                if left <= col1 + 0.5 && col1 + right <= full - gap + 0.5 {
                    return OptionPlan(options: options, letters: letters, atoms: atoms, columns: 2, notice: nil,
                                      grid: 4, secondColumn: col1)
                }
            }
        }
        /// 图旁边窄的地方放不放得下这几列，最后一列只看内容有多宽
        func suits(_ columns: Int) -> Bool {
            let start = (full - (grid > 1 ? metrics.optionReserve : 0)) / CGFloat(grid) * CGFloat(columns - 1)
            return options.indices.allSatisfy { n in
                guard n % columns == columns - 1 || n == options.count - 1 else { return true }
                let rest = p.optionColumns != nil ? atoms[n].map(\.box.width).max() ?? 0 : atoms[n].reduce(0) { $0 + $1.lead + $1.box.width }
                return start + letters[n].width + rest <= room + 0.5
            }
        }
        let columns = room >= full - 0.01 ? grid : ([grid] + fallbackColumns.filter { $0 < grid }).first(where: suits) ?? 1
        var notice: String?
        if p.optionColumns != nil, columns < wanted { notice = "选项放不下 \(wanted) 列，已排成 \(columns) 列" }
        if columns == 1, !fits(1, wrapping: true) { notice = "有选项比版心还宽" }
        return OptionPlan(options: options, letters: letters, atoms: atoms, columns: columns, notice: notice, grid: grid)
    }

    /// 在一格里折行。整块放得下一行时和直接排的结果相同。
    private func wrap(_ atoms: [MathTypesetter.Atom], _ content: [Inline], base: Int, size: CGFloat, limit: CGFloat) -> [Box] {
        // 空选项和单个方框沿用原来的落点
        guard atoms.reduce(0, { $0 + $1.lead + $1.box.width }) > limit + 0.5 else {
            var line = Box(), x: CGFloat = 0
            for atom in atoms { x += atom.lead; line.add(atom.box, x: x); x += atom.box.width }
            line.width = x
            line.spots.append(MathTypesetter.spot(base + content.length, x: x, size: size))
            return [line]
        }
        var lines: [Box] = [], start = 0
        while start < atoms.count {
            var x: CGFloat = 0, end = start, lastBreak: Int?
            while end < atoms.count {
                let lead = end == start ? 0 : atoms[end].lead
                if x + lead + atoms[end].box.width > limit + 0.5, end > start, atoms[end].kind != .space { break }
                x += lead + atoms[end].box.width
                end += 1
                if end < atoms.count, canBreak(atoms[end - 1], atoms[end]) { lastBreak = end }
            }
            if end < atoms.count, let lastBreak { end = lastBreak }
            var line = Box()
            x = 0
            for n in start..<end {
                if n > start { x += atoms[n].lead }
                line.add(atoms[n].box, x: x)
                x += atoms[n].box.width
            }
            line.width = x
            let next = end < atoms.count ? atoms[end].box.spots.first?.offset ?? base : base + content.length
            var spot = MathTypesetter.spot(next, x: x, size: size)
            spot.isLineEnd = end < atoms.count
            line.spots.append(spot)
            lines.append(line)
            start = end
        }
        return lines
    }

    private func pieces(of content: [Inline], setter: MathTypesetter, size: CGFloat, maxWidth: CGFloat) -> [Piece] {
        var out: [Piece] = [], run: [Inline] = [], offset = 0, options = 0
        /// 图和公式、西文之间留的空，和汉字旁边一样
        func gap(beside atom: MathTypesetter.Atom, _ edge: MathTypesetter.Edge) -> CGFloat { size * (atom.isMath ? metrics.mixedGap : edge == .word ? metrics.wordGap : 0) }
        func flush() {
            var base = offset - run.length
            for (n, atom) in setter.atoms(run, size: size, base: base).enumerated() {
                var atom = atom
                if n == 0, case .atom(let previous)? = out.last?.kind, previous.isFigure { atom.lead = max(atom.lead, gap(beside: atom, atom.head)) }
                base = atom.box.spots.first?.offset ?? base
                out.append(Piece(kind: .atom(atom), offset: base))
            }
            run = []
        }
        for inline in content {
            defer { offset += inline.length }
            switch inline {
            case .tab: flush(); out.append(Piece(kind: .tab, offset: offset))
            case .softBreak: flush(); out.append(Piece(kind: .softBreak, offset: offset))
            case .option:
                flush()
                options += 1
                var letter = setter.box([.text(NumberFormat(numerals: .letter, suffix: ".").text(options), .normal)], size: size).withoutSpots()
                letter.width += size * 0.3
                out.append(Piece(kind: .option(letter), offset: offset))
            case .table(let table): flush(); out.append(Piece(kind: .table(table), offset: offset))
            case .figure(let name):
                guard let figure = figures[name] else { run.append(inline); continue }
                flush()
                if figure.offset != nil { out.append(Piece(kind: .float(name, figure), offset: offset)); continue }
                // 打开的 .wsd 里略微超出版心的图不缩小，和 EE 一样
                var box = box(of: figure, name: name, style: setter.style, maxWidth: wsdSource != nil && figure.width < maxWidth * 1.1 ? .infinity : maxWidth)
                // EE 在图的两侧各留 0.05 个字
                box.ops = box.ops.map { $0.moved(size * 0.05, 0) }
                box.width += size * 0.1
                box.mark(.figure)
                box.spots = [MathTypesetter.spot(offset, x: 0, size: size)]
                var atom = MathTypesetter.Atom(box: box, kind: .cjk, isMath: false, isFigure: true)
                if case .atom(let previous)? = out.last?.kind { atom.lead = gap(beside: previous, previous.tail) }
                out.append(Piece(kind: .atom(atom), offset: offset))
            default: run.append(inline)
            }
        }
        flush()
        return out
    }

    private func canBreak(_ a: MathTypesetter.Atom, _ b: MathTypesetter.Atom) -> Bool {
        if b.kind == .close || a.kind == .open { return false }
        // 公式里的运算符、关系符和逗号，前后都能折行
        if a.isMath, b.isMath { return [.relation, .binary, .punctuation].contains(a.kind) || [.relation, .binary, .punctuation].contains(b.kind) }
        if b.kind == .punctuation || b.head == .stop { return false }
        return true
    }

    // MARK: 表格

    /// 每行一个盒子；行里有文字时在不碰到字的地方切成几截，太高的行才能跨页。
    private func tableRows(_ table: Table, at offset: Int, maxWidth: CGFloat) -> [Box] {
        let total = table.widths.reduce(0, +), pad = table.padding.flatMap { $0.count == 4 ? $0 : nil } ?? Table.defaultPadding
        // 比版心宽时按比例缩窄。打开的 .wsd 按原来的宽度，和 EE 一样可以略微超出
        let isFixed = table.origin != nil && total < maxWidth * 1.1, isWide = total > maxWidth && !isFixed
        let scale = total > 0 && maxWidth.isFinite && (isWide || table.fillsWidth == true) ? maxWidth / total : 1
        let xs = table.widths.reduce(into: [CGFloat(0)]) { $0.append($0.last! + $1 * scale) }
        struct Laid { var lines: [Box] = []; var tops: [CGFloat] = []; var lefts: [CGFloat] = []; var height: CGFloat = 0; var figures: [ClosedRange<CGFloat>] = []; var floats: [(ops: [Op], x: CGFloat, y: CGFloat, height: CGFloat)] = [] }
        var slot = 0, slots: [Range<Int>] = []
        let cells = table.cells.map { cell -> Laid in
            var laid = Laid(), y: CGFloat = 0, taken = Obstacles()
            let first = slot, room = max(xs[min(cell.columnEnd, xs.count - 1)] - xs[min(cell.column, xs.count - 1)] - pad[0] - pad[2], 8)
            for p in cell.paragraphs {
                defer { slot += 1 }
                guard edition.shows(p) else { continue }
                // 只留位置的，行照排，不画
                let isBlank = edition.state(of: p) == .blank
                // 单元格里第一段的段前也算
                y += LayoutEngine.gridded(p.style.before)
                let cellParaY = y
                for case .figure(let name) in p.content {
                    guard let figure = figures[name], let area = floatArea(of: figure, name: name, left: p.style.leftIndent * p.style.size, right: room - p.style.rightIndent * p.style.size) else { continue }
                    let anchor = wsdSource == nil ? cellParaY : cellParaY + pointsPerMM
                    taken.areas.append(area.moved(anchor + (figure.offset?[1] ?? 0)))
                }
                let begin = y, size = CGFloat(p.style.size), whole = p.hasTable ? Obstacles.Whole.table : taken.areas.isEmpty ? nil : wholeWidth(p)
                func free(_ top: CGFloat) -> Obstacles.Room { taken.room(at: top, size: size, width: room, whole: whole) }
                let block = taken.areas.isEmpty ? cachedLines(p, number: numbers[p.id], room: room)
                    : cachedLines(p, number: numbers[p.id], room: room) { free(begin + $0) }
                for (index, line) in block.lines.enumerated() {
                    y += block.clearance[index] ?? 0
                    let (height, base) = line.placement(in: p.style), left = free(y).left, textTop = base - max(line.ascent, size * 0.86)
                    laid.tops.append(y + base - line.ascent)
                    laid.lefts.append(left)
                    var nested = line.nested(offset, slot)
                    // 图从文字的顶端量起，格子至少要包住绕排的图；WSD 单元格浮动画布交由落页时统一做 1mm + snap400
                    for float in line.floats {
                        if wsdSource != nil {
                            let figTop = (index == 0 ? cellParaY : y) + pointsPerMM + float.origin.y
                            if !isBlank { laid.floats.append((float.ops, float.origin.x, figTop, float.height)) }
                            if float.area != nil { laid.figures.append(figTop...(figTop + float.height + Obstacles.gap)) }
                        } else {
                            // 第一行被自己的图推下去时，图仍从原来的地方量
                            let pushed = index == 0 ? y - cellParaY : 0
                            nested.ops += float.ops.map { $0.moved(float.origin.x - left, float.origin.y + textTop - base - pushed) }
                            if float.area != nil { laid.figures.append((y - pushed + textTop + float.origin.y)...(y - pushed + textTop + float.origin.y + float.height + Obstacles.gap)) }
                        }
                    }
                    nested.ops += Self.rowLine(p.style, from: -left, to: room - left, y: height - base)
                    if isBlank { nested.ops = [] }
                    laid.lines.append(nested)
                    y += height
                }
                y += LayoutEngine.gridded(p.style.after)
            }
            slots.append(first..<slot)
            laid.height = max(y, laid.figures.map(\.upperBound).max() ?? 0) + pad[1] + pad[3]
            return laid
        }
        // 行高：先看只占一行的格，再把跨行的格不够的部分加到最后一行
        var heights = table.heights.map { CGFloat($0) }
        for (cell, laid) in zip(table.cells, cells) where cell.rowEnd == cell.row + 1 && heights.indices.contains(cell.row) { heights[cell.row] = max(heights[cell.row], laid.height) }
        for (cell, laid) in zip(table.cells, cells) where cell.rowEnd > cell.row + 1 && cell.rowEnd <= heights.count {
            heights[cell.rowEnd - 1] += max(0, laid.height - heights[cell.row..<cell.rowEnd].reduce(0, +))
        }
        let ys = heights.reduce(into: [CGFloat(0)]) { $0.append($0.last! + $1) }

        /// 每行文字：上下范围、横向位置和盒子
        var texts: [(top: CGFloat, bottom: CGFloat, x: CGFloat, box: Box)] = []
        /// 单元格内的 WSD 浮动画布（坐标相对整张表格左上角）
        var cellFloats: [(rowTop: CGFloat, x: CGFloat, y: CGFloat, height: CGFloat, ops: [Op])] = []
        /// 图占的上下范围，分页时不从中间切开
        var solid: [(top: CGFloat, bottom: CGFloat)] = []
        for (cell, laid) in zip(table.cells, cells) where cell.row < heights.count {
            let room: CGFloat = ys[min(cell.rowEnd, heights.count)] - ys[cell.row]
            let shift: CGFloat = ys[cell.row] + (table.fillsPage == true && cell.rowEnd == heights.count ? 0 : max((room - laid.height) / 2, 0)) + CGFloat(pad[1])
            // 内容少时垂直居中，表头和表格数据都这样；占满一页的表格，最后一行是正文，靠上
            solid += laid.figures.map { ($0.lowerBound + shift, $0.upperBound + shift) }
            let cellX = xs[min(cell.column, xs.count - 1)] + pad[0]
            for fl in laid.floats { cellFloats.append((ys[cell.row], cellX + fl.x, shift + fl.y, fl.height, fl.ops)) }
            for ((line, top), left) in zip(zip(laid.lines, laid.tops), laid.lefts) {
                let x: CGFloat = cellX + left
                texts.append((shift + top, shift + top + line.height, x, line))
            }
        }
        texts.sort { $0.top < $1.top }
        // 可以切开的位置：行与行之间，以及没有字的地方
        var cuts = ys, reach: CGFloat = 0
        for (n, text) in texts.enumerated() {
            if n > 0, text.top >= reach { cuts.append((text.top + reach) / 2) }
            reach = max(reach, text.bottom)
        }
        cuts = cuts.filter { cut in ys.first == cut || ys.last == cut || !texts.contains { $0.top < cut - 0.01 && $0.bottom > cut + 0.01 } && !solid.contains { $0.top < cut - 0.01 && $0.bottom > cut + 0.01 } }.sorted()
        // 离得太近的合并，保留行的边界
        cuts = cuts.enumerated().filter { n, cut in n == 0 || cut - cuts[n - 1] > 0.5 }.map(\.element)

        var out: [Box] = []
        for (top, bottom) in zip(cuts, cuts.dropFirst()) {
            var box = Box(width: xs.last ?? 0, ascent: bottom - top, descent: 0)
            let row = ys.firstIndex { abs($0 - top) < 0.6 }
            // 有跨行的格时，到下一条没有被跨过的线为止算一整块
            let end = ys.first { y in y > top + 0.6 && !table.cells.contains { $0.row < heights.count && ys[$0.row] < y - 0.6 && ys[min($0.rowEnd, heights.count)] > y + 0.6 } }
            box.tableRow = TableRow(height: row != nil ? (end ?? bottom) - top : 0)
            for (n, cell) in table.cells.enumerated() where cell.row < heights.count && ys[cell.row] < bottom - 0.6 && ys[min(cell.rowEnd, heights.count)] > top + 0.6 {
                // 这一块可能含好几行，每格只占自己的那几行
                let start = ys[cell.row], stop = ys[min(cell.rowEnd, heights.count)], upper = max(start, top), lower = min(stop, bottom)
                let left = xs[min(cell.column, xs.count - 1)], right = xs[min(cell.columnEnd, xs.count - 1)]
                let frame = CGRect(x: left, y: upper - bottom, width: right - left, height: lower - upper)
                if let fill = cell.fill { box.ops.append(.fill(DrawPath(rect: frame), Ink(fill), isHatch: false)) }
                box.zones.append(Zone(frame: frame, path: [], offset: offset, slots: slots[n]))
                func rule(_ side: Int, _ rect: (CGFloat) -> CGRect) {
                    if let line = cell.line(side) { box.ops.append(.rule(rect(CGFloat(line.width)), Ink(line.color))) }
                }
                rule(0) { CGRect(x: frame.minX - $0 / 2, y: frame.minY, width: $0, height: frame.height) }
                rule(2) { CGRect(x: frame.maxX - $0 / 2, y: frame.minY, width: $0, height: frame.height) }
                // 切开的地方上下都补线，分到两页时各自是完整的框由翻页时处理不了，所以只画行的边界
                if start > top - 0.6 { rule(1) { CGRect(x: frame.minX, y: frame.minY - $0 / 2, width: frame.width, height: $0) } }
                // 斜线贯穿整格，格子切成几截时每截画自己那一段
                for side in 4..<6 {
                    guard let line = cell.line(side), stop > start else { continue }
                    func x(_ y: CGFloat) -> CGFloat { side == 4 ? left + (right - left) * (y - start) / (stop - start) : right - (right - left) * (y - start) / (stop - start) }
                    let path = DrawPath()
                    path.move(to: CGPoint(x: x(upper), y: upper - bottom))
                    path.addLine(to: CGPoint(x: x(lower), y: lower - bottom))
                    box.ops.append(.stroke(path, CGFloat(line.width), Ink(line.color), dashed: false, cap: .butt))
                }
                if stop < bottom + 0.6 { rule(3) { CGRect(x: frame.minX, y: frame.maxY - $0 / 2, width: frame.width, height: $0) } }
            }
            for text in texts where text.top >= top - 0.01 && text.bottom <= bottom + 0.01 { 
                let width = box.width
                box.add(text.box, x: text.x, y: text.top + text.box.ascent - bottom)
                box.width = width
            }
            for fl in cellFloats where fl.rowTop >= top - 0.6 && fl.rowTop < bottom - 0.6 {
                box.floats.append(.init(ops: fl.ops, origin: CGPoint(x: fl.x, y: fl.y - top), height: fl.height, area: nil))
            }
            box.ascent = bottom - top
            box.descent = 0
            var spot = Spot(offset: offset, x: 0, top: top - bottom, bottom: 0)
            spot.isLineEnd = !out.isEmpty
            box.spots.append(spot)
            out.append(box)
        }
        // 表头是第一行；有跨行的格时，到没有格子跨过的那条线为止
        if table.repeatsHeader == true, let edge = ys.dropFirst().first(where: { y in !table.cells.contains { $0.row < heights.count && ys[$0.row] < y - 0.6 && ys[min($0.rowEnd, heights.count)] > y + 0.6 } }) {
            var ops: [Op] = [], y: CGFloat = 0, n = 0
            while n < out.count, y < edge - 0.6 {
                ops += out[n].ops.map { $0.moved(0, y + out[n].height) }
                y += out[n].height
                n += 1
            }
            for i in out.indices.dropFirst(n) { out[i].tableRow?.header = (y, ops) }
        }
        return out.isEmpty ? [Box(ascent: 10, spots: [Spot(offset: offset, x: 0, top: -10, bottom: 0)], tableRow: TableRow(height: 10))] : out
    }

    /// 整张表格放进一个盒子，用于页眉页脚和公式里。
    private func stacked(_ table: Table, maxWidth: CGFloat) -> Box {
        var out = Box(), y: CGFloat = 0
        for row in tableRows(table, at: 0, maxWidth: maxWidth) {
            out.add(row, x: 0, y: y + row.ascent)
            for fl in row.floats { out.ops += fl.ops.map { $0.moved(fl.origin.x, y + fl.origin.y) } }
            y += row.height
        }
        return Box(width: out.width, ascent: y, descent: 0, ops: out.ops.map { $0.moved(0, -y) })
    }

    // MARK: 配图与小预览

    /// 含公式标注（0xA002）的 WSD 浮动画布在归一化 Figure 坐标系里实际占的矩形，和 EE 一致：
    /// 公式框四周先各扩 50 单位（1/400 毫米），
    /// 再在外面四周各扩 100 单位。
    func exactWsdSolidRect(for name: String, figure: Figure) -> CGRect? {
        guard let info = wsdSource?.canvasFormulaInfo(for: name, figure: figure),
              let texts = figure.texts, !info.formulaTextIndices.isEmpty else { return nil }
        let unit = 400.0 * 25.4 / 72.0
        let fboxBorder = 100.0 / unit
        let buildPad = 100.0 / unit
        var inner = self
        inner.metrics.wordGap = 0
        var minX = info.nonFormulaBounds.map { Double($0.minX) } ?? .infinity
        var minY = info.nonFormulaBounds.map { Double($0.minY) } ?? .infinity
        var maxX = info.nonFormulaBounds.map { Double($0.maxX) } ?? -.infinity
        var maxY = info.nonFormulaBounds.map { Double($0.maxY) } ?? -.infinity
        for idx in info.formulaTextIndices where texts.indices.contains(idx) {
            let text = texts[idx]
            let pin = text.pin ?? [0, 0]
            var equH: CGFloat = 0, equW: CGFloat = 0
            for var p in text.paragraphs {
                p.style.align = .left
                for line in inner.breakLines(p, number: numbers[p.id], width: { _, _ in 4000 }).lines {
                    let (h, _) = line.placement(in: p.style)
                    equH += h
                    equW = max(equW, line.width)
                }
            }
            let fboxW = Double(equW) + fboxBorder
            let fboxH = Double(equH) + fboxBorder
            let t = text.transform ?? [1, 0, 0, 1]
            for sx in [0.0, 1.0] {
                for sy in [0.0, 1.0] {
                    let lx = (sx - pin[0]) * fboxW + (sx == 0 ? -buildPad : buildPad)
                    let ly = (sy - pin[1]) * fboxH + (sy == 0 ? -buildPad : buildPad)
                    let px = text.frame[0] + t[0] * lx + t[2] * ly
                    let py = text.frame[1] + t[1] * lx + t[3] * ly
                    minX = min(minX, px)
                    minY = min(minY, py)
                    maxX = max(maxX, px)
                    maxY = max(maxY, py)
                }
            }
        }
        guard minX <= maxX, minY <= maxY else { return nil }
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
    }

    /// 绕排障碍区域：含公式标注（0xA002）的 WSD 浮动画布用实际占的矩形，其余沿用 `Obstacles.area`。
    func floatArea(of figure: Figure, name: String, left: CGFloat, right: CGFloat) -> Obstacles.Area? {
        if let exact = exactWsdSolidRect(for: name, figure: figure),
           figure.wraps == true, let offset = figure.offset {
            let x = (figure.side == .right ? right : figure.side == .center ? (left + right) / 2 : left) + offset[0]
            return Obstacles.Area(span: Obstacles.span(x - Obstacles.gap, x + exact.width + Obstacles.gap, figure.beside),
                                  top: -Obstacles.gap, bottom: exact.height + Obstacles.gap)
        }
        return Obstacles.area(of: figure, left: left, right: right)
    }

    /// 随文字排的图，底边和字的底边对齐（改 EE 的行高、行距各试过）；比可用宽度大时整体缩小。
    private func box(of figure: Figure, name: String, style: ParagraphStyle, maxWidth: CGFloat) -> Box {
        let scale = figure.width > maxWidth && maxWidth > 0 ? maxWidth / figure.width : 1
        let height = figure.height * scale, ops = ops(of: figure, style: style)
        let bottom = style.size * Rise.standard.descent, top = bottom - height
        return Box(width: figure.width * scale, ascent: -top, descent: bottom,
                   ops: [.figure(name, CGRect(x: 0, y: top, width: figure.width * scale, height: height))]
                       + (scale < 1 ? [.placed(ops, CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: 0, ty: top))] : ops.map { $0.moved(0, top) }))
    }

    private func image(_ name: String) -> Picture? {
        guard let data = pictures[name] else { return nil }
        if let known = cache.images[name], known.data == data { return known.image }
        guard let image = Picture(data) else { return nil }
        cache.images[name] = (data, image)
        return image
    }

    private func ops(of figure: Figure, name: String, style: ParagraphStyle) -> [Op] {
        [.figure(name, CGRect(x: 0, y: 0, width: figure.width, height: figure.height))] + ops(of: figure, style: style)
    }

    /// 单独画一幅图，左上角在原点。拖动图形时用它画预览
    public func draw(_ figure: Figure, of document: Document, in context: Canvas) {
        var engine = self
        (engine.pictures, engine.wsdSource) = (document.pictures, document.source)
        Renderer(options: .output).draw(engine.ops(of: figure, style: ParagraphStyle()), in: context)
    }

    func ops(of figure: Figure, style: ParagraphStyle) -> [Op] {
        var out: [Op] = []
        // .wsd 图形里的文字，汉字和普通西文之间不加空，公式照加（常规应用、出书模板）
        let inner = wsdSource == nil ? self : { var e = self; e.metrics.wordGap = 0; return e }()
        /// 画在前 n 个图形上面的图片和文字
        func inserts(_ n: Int, isLast: Bool) {
            for picture in figure.pictures ?? [] where (picture.layer ?? 0) == n || isLast && (picture.layer ?? 0) > n {
                let f = picture.frame, rect = CGRect(x: 0, y: 0, width: f[2], height: f[3])
                if let data = pictures[picture.name], Metafile.recognizes(data) {
                    if let vector = Metafile.decode(data, map: wsdSource?.map ?? pictureFonts) {
                        place([.pdf(vector, rect, picture.crop)], f, picture.transform)
                    }
                } else if let image = image(picture.name) {
                    place([.image(image, rect)], f, picture.transform)
                }
            }
            for text in figure.texts ?? [] where text.layer == n || isLast && (text.layer ?? .max) > n { draw(text) }
        }
        func place(_ ops: [Op], _ frame: [Double], _ transform: [Double]?) {
            if let t = transform {
                out.append(.placed(ops, CGAffineTransform(a: t[0], b: t[1], c: t[2], d: t[3], tx: frame[0], ty: frame[1])))
            } else {
                out += ops.map { $0.moved(frame[0], frame[1]) }
            }
        }
        for (n, shape) in figure.shapes.enumerated() {
            inserts(n, isLast: false)
            let ink = Ink(shape.color ?? "#1A1A1A"), width = shape.width ?? 0.8
            func paint(_ path: DrawPath) {
                if shape.gradient != nil || shape.spacing != nil || (shape.opacity ?? 1) < 1 {
                    out.append(.shade(path, Shade(fill: shape.fill ?? "#FFFFFF", gradient: shape.gradient, pattern: shape.pattern, back: shape.back,
                                                  spacing: shape.spacing ?? 4, phase: shape.phase.map { CGPoint(x: $0[0], y: $0[1]) } ?? .zero, opacity: shape.opacity ?? 1)))
                } else if let fill = shape.fill {
                    out.append(.fill(path, Ink(fill), isHatch: shape.pattern == .hatch))
                }
                guard width > 0 else { return }
                if let dash = shape.dash ?? (shape.dashed == true ? [4, 3] : nil) {
                    out.append(.stroke(path, width, ink, dashed: false, cap: .butt, pattern: dash.map { CGFloat($0) * width }))
                } else {
                    out.append(.stroke(path, width, ink, dashed: false))
                }
            }
            var shape = shape
            if shape.kind == .arrow, shape.points.count >= 2, width > 0 {
                // EE 的箭头：长为线宽的 16 倍，半宽 4 倍，凹口在 12 倍处，线画到 11.5 倍处（读自它导出的 PDF）
                func head(_ tip: Int, from: Int) {
                    let e = CGPoint(x: shape.points[tip][0], y: shape.points[tip][1]), s = CGPoint(x: shape.points[from][0], y: shape.points[from][1])
                    let length = max(hypot(e.x - s.x, e.y - s.y), 0.01), u = CGPoint(x: (s.x - e.x) / length, y: (s.y - e.y) / length)
                    func at(_ back: CGFloat, _ side: CGFloat) -> CGPoint { CGPoint(x: e.x + (u.x * back - u.y * side) * width, y: e.y + (u.y * back + u.x * side) * width) }
                    let head = DrawPath()
                    head.addLines(between: [e, at(16, 4), at(12, 0), at(16, -4)])
                    head.closeSubpath()
                    out.append(.fill(head, ink, isHatch: false))
                    let stop = at(min(11.5, length / width), 0)
                    shape.points[tip] = [stop.x, stop.y]
                }
                let last = shape.points.count - 1
                head(last, from: last - 1)
                if shape.startsWithArrow == true { head(0, from: 1) }
            }
            if let path = shape.outline { paint(path) }
        }
        let setter = MathTypesetter(fonts: fonts, metrics: metrics, style: ParagraphStyle(), hex: "#1A1A1A")
        for label in figure.labels {
            let box = setter.box(markup.parse(label.text), size: 9.5)
            let x = label.anchor[0] + label.offset[0] - box.width / 2
            let y = label.anchor[1] + label.offset[1] + (box.ascent - box.descent) / 2
            out += box.ops.map { $0.moved(x, y) }
        }
        inserts(figure.shapes.count, isLast: true)
        func draw(_ text: Figure.TextBox) {
            let inset = text.padding ?? [0, 0]
            let room = text.pin == nil ? text.frame[2] - inset[0] * 2 : 4000
            var y: CGFloat = 0, width: CGFloat = 0, ops: [Op] = []
            for var p in text.paragraphs {
                if text.pin != nil { p.style.align = .left }
                for line in inner.breakLines(p, number: numbers[p.id], width: { (_: Int, _: CGFloat) -> CGFloat in CGFloat(room) }).lines {
                    let (height, base) = line.placement(in: p.style)
                    ops += line.ops.map { $0.moved(0, y + base) }
                    y += height
                    if text.pin == nil { ops += LayoutEngine.rowLine(p.style, from: 0, to: room, y: y) }
                    width = max(width, line.width)
                }
            }
            let pin = text.pin ?? [0, 0]
            // 四周各扩 100 单位（1/400 毫米；半宽 50 单位 = 0.354 pt 内边距）
            let boxPad: CGFloat = (wsdSource != nil && text.pin != nil) ? CGFloat(100.0 / (400.0 * 25.4 / 72.0)) : 0
            let ox = inset[0] - width * pin[0] + (0.5 - pin[0]) * boxPad
            let oy = inset[1] - y * pin[1] + (0.5 - pin[1]) * boxPad
            place(ops.map { $0.moved(ox, oy) }, text.frame, text.transform)
        }
        return out
    }

    /// 单行预览，给公式按钮、收藏、题库用。
    public func snippet(_ content: [Inline], size: CGFloat, hex: String) -> Snippet {
        var style = ParagraphStyle()
        style.size = size
        let setter = MathTypesetter(fonts: fonts, metrics: metrics, style: style, hex: hex)
        return Snippet(box: setter.box(content, size: size))
    }
}

public struct Snippet {
    let box: Box
    public var size: CGSize { CGSize(width: box.width, height: box.height) }
    /// 在 y 向下的坐标系里，以左上角为原点画出来。
    public func draw(in context: Canvas, at origin: CGPoint, options: RenderOptions) {
        Renderer(options: options).draw(box.ops.map { $0.moved(origin.x, origin.y + box.ascent) }, in: context)
    }
}
