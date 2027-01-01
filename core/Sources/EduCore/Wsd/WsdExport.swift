import CoreBase
public enum WsdWriteError: LocalizedError, Equatable {
    /// 文档不是从 .wsd 打开的，或原文件版本太早
    case noSource, tooOld
    /// 有内容写不进 .wsd，逐条列出位置
    case unwritable([String])

    public var errorDescription: String? {
        switch self {
        case .noSource: "这个文档不是从 .wsd 打开的，暂时不能存成 .wsd。"
        case .tooOld: "原文件由较早的 EduEditer 保存，本软件只能打开，不能写回 .wsd。"
        case .unwritable(let items):
            "有内容写不进 .wsd，没有保存：\n" + items.prefix(8).joined(separator: "\n") + (items.count > 8 ? "\n另外还有 \(items.count - 8) 处。" : "")
        }
    }
}

extension Document {
    /// 写成 .wsd。从 .wsd 打开的，没改的部分照抄原文件的字节；新建的在空白底稿上写，这时要给 map。
    /// 写完重新打开比对，有对不上的就报错，不给出结果。
    /// whole 是不拆到两页的题，用“与下段同页”表示。
    public func wsdData(map: WsdMap? = nil, whole: Set<UUID> = [], numberWidth: ((Paragraph, String) -> Double)? = nil) throws -> Data {
        var document = self
        let source: WsdSource
        if let own = self.source {
            guard own.canWrite else { throw own.writeRejection }
            if isUnchanged(from: own) { return own.data }
            source = own
            document.settleRunning()
        } else {
            guard let map else { throw WsdWriteError.noSource }
            // 只有一处文字时写成页码；页眉页脚都有，或者分了节，就写成每一节自己的页眉页脚
            if !sections.isEmpty || !page.header.isEmpty && !page.footer.isEmpty { document.settleRunning() }
            let blank = try WsdSource.blank(document.page, map: map)
            source = blank.source
            if document.sections.isEmpty { (document.sections, document.paragraphs[0].section) = (blank.document.sections, blank.document.paragraphs[0].section) }
            (document.page.header, document.page.footer) = ("", "")
        }
        // EE 只让有编号的段落悬挂，没有编号的整段缩进（在 EE 里看过）；打开的 .wsd 在屏幕上也这样排
        for i in document.paragraphs.indices where document.paragraphs[i].item == .none && document.paragraphs[i].style.firstLineIndent < 0 {
            document.paragraphs[i].style.firstLineIndent = 0
        }
        document.settle(whole, keepsHeadings: self.source == nil || page.keepsQuestions)
        // 写出和读回校验共用同一份具体缩进，不改变编辑器里的自动对齐选项。
        document.resolveNumberIndents(numberWidth)
        var stamped = document
        stamped.stamp()
        var work = WsdExport(document: stamped, source: source)
        let data = try work.run()
        guard let again = try? Document.wsd(data, name: name, map: source.map) else { throw WsdWriteError.unwritable(["写出的文件读不回来"]) }
        let problems = WsdExport.sectionDifferences(document, again) + WsdExport.differences(document, again, map: source.map)
        guard problems.isEmpty else { throw WsdWriteError.unwritable(problems) }
        return data
    }

    /// 把只有本软件才有的写法换成 .wsd 里等效的。只改写出的内容，编辑器里的文档不变。
    private mutating func settle(_ whole: Set<UUID>, keepsHeadings: Bool) {
        // 每一节都从新的一页开始
        for i in sectionStarts.dropFirst() { paragraphs[i].startsPage = true }
        // 题后的答题空间写成一个留白段落
        for i in paragraphs.indices.reversed() {
            guard let ref = paragraphs[i].question, ref.answerSpace > 0 else { continue }
            paragraphs[i].question?.answerSpace = 0
            guard i + 1 == paragraphs.count || paragraphs[i + 1].question?.id != ref.id else { continue }
            var blank = Paragraph(kind: .space, content: [], style: styles.resolve(StyleFeature(kind: .space, category: ref.category)))
            blank.question = paragraphs[i].question
            (blank.style.lineSpacing, blank.style.minimumHeight) = (1, ref.answerSpace * 72 / 25.4)
            paragraphs.insert(blank, at: i + 1)
        }
        for i in paragraphs.indices {
            // EE 的圆角只有一种大小
            if let radius = paragraphs[i].style.frame?.radius, radius > 0 { paragraphs[i].style.frame?.radius = WsdStyles.Block.roundedRadius }
            // 右侧配图写成锚在段首、文字绕排的浮动图
            if let name = paragraphs[i].figure, var figure = figures[name] {
                (figure.offset, figure.side, figure.wraps) = ([-figure.width, 0], .right, true)
                figure.isInFront = nil
                figures[name + "-右侧"] = figure
                paragraphs[i].content.insert(.figure(name + "-右侧"), at: 0)
                paragraphs[i].figure = nil
            }
            guard let ref = paragraphs[i].question else {
                // 标题不单独留在页末
                if keepsHeadings, paragraphs[i].kind.outlineRank != nil, i + 1 < paragraphs.count { paragraphs[i].keepsNext = true }
                continue
            }
            if i + 1 < paragraphs.count {
                if paragraphs[i + 1].question?.id != ref.id { if ref.breaksAfter { paragraphs[i + 1].startsPage = true } } else if whole.contains(ref.id) { paragraphs[i].keepsNext = true }
            }
            paragraphs[i].question?.breaksAfter = false
        }
    }

    private mutating func resolveNumberIndents(_ measure: ((Paragraph, String) -> Double)?) {
        guard paragraphs.contains(where: { $0.style.hangsNumber }) else { return }
        let numbers = numbering()
        for i in paragraphs.indices where paragraphs[i].style.hangsNumber {
            let p = paragraphs[i]
            paragraphs[i].style.hangsNumber = false
            guard let number = numbers[p.id], !number.isEmpty else { continue }
            // 独立使用 EduCore 时没有排版引擎，按中西文字宽估算。应用保存时传入实际宽度。
            let width = measure?(p, number) ?? number.unicodeScalars.reduce(0.0) { $0 + ($1.isCJK ? 1 : 0.5) } * (p.style.numberFont?.size ?? p.style.size)
            let distance = (width / max(p.style.size, 1) * 100).rounded(.up) / 100
            paragraphs[i].style.leftIndent += p.style.firstLineIndent + distance
            paragraphs[i].style.firstLineIndent = -distance
        }
    }

    private func isUnchanged(from source: WsdSource) -> Bool {
        paragraphs == source.paragraphs && page == source.page && edition == source.edition && playback == source.playback && mathLook == source.mathLook && sections == source.sections && (styles == source.styles || !source.keepsStyles) && source.figures.allSatisfy { figures[$0.key] == $0.value }
    }
}

/// 把改过的文档写回 .wsd：在原文件上打补丁，只换改过的段落，新增的字体和样式追加到各自的列表末尾。
struct WsdExport {
    struct Patch { var range: Range<Int>, bytes: [UInt8] }
    typealias Old = (content: [Inline], style: ParagraphStyle, line: WsdLine)

    let document: Document, source: WsdSource
    /// 用来看写出的样子；里面的样式表随追加更新
    var reader: WsdImport
    private var issues: [String] = []
    private var place = ""

    private var newNames: [UInt16] = [], newFonts: [UInt16] = [], newIndents: [UInt16] = [], newTabs: [UInt16] = [], newBlocks: [UInt16] = [], newBullets: [UInt16] = [], newEdges: [UInt16] = [], newStyles: [UInt16] = []
    var newCells: [UInt16] = [], newImages: [UInt16] = [], newStrings: [UInt16] = []
    /// 记着 GeoSketch 数据的小图
    var stamps: [String: Data] = [:]
    /// 新用上首页背景的页面记录
    var firstPages: Set<Int> = []
    /// 正文或单元格的宽度，磅。比它宽的表和图按比例缩小
    var room: Double
    private struct FontKey: Hashable { var look: WsdLook, base: UInt16, kind: Int }
    private var fontCache: [FontKey: UInt16] = [:]
    private var pool: [WsdToken: WsdObject]?
    private var commonFonts: [TextMode: UInt16] = [:]
    /// 新加的母版和版面，见 WsdSections
    var newMasters: [NewMaster] = [], newFormats: [NewFormat] = []

    init(document: Document, source: WsdSource) {
        (self.document, self.source) = (document, source)
        reader = WsdImport(file: source.file, map: source.map, stamp: 0)
        let page = document.page, gaps = Double(page.columns - 1) * page.columnGap
        room = (page.textWidth - gaps) / Double(max(page.columns, 1)) * 72 / 25.4
    }

    var styles: WsdStyles { reader.file.styles }
    mutating func issue(_ text: String) {
        let item = place.isEmpty ? text : place + "：" + text
        if !issues.contains(item) { issues.append(item) }
    }

    // MARK: 整篇

    mutating func run() throws -> Data {
        var patches: [Patch] = []
        for key in source.figures.keys.sorted() where document.figures[key] != source.figures[key] { issue("改过的配图") }

        // 图形页和整页表格单独处理，其余段落分到原来的各个单元格
        var flow: [(index: Int, paragraph: Paragraph)] = [], fixed: [Paragraph] = []
        for (i, p) in document.paragraphs.enumerated() {
            if let old = source.fixed[p.id] {
                fixed.append(p)
                guard p != old else { continue }
                place = "第 \(i + 1) 段"
                guard case .table(let table)? = p.content.first, p.content.count == 1, let key = table.origin, let change = self.patches(table, key: key) else { issue("改过的整页内容"); continue }
                patches += change
            } else {
                flow.append((i, p))
            }
        }
        place = ""
        if fixed.map(\.id) != source.paragraphs.filter({ source.fixed[$0.id] != nil }).map(\.id) { issue("整页图形或整页表格被删除、移动过") }

        let plans = sectionPlans()
        let backing = backingPatches(plans)
        if let plans {
            patches += sectionPatches(plans, flow)
        } else if source.cells.isEmpty {
            if !flow.isEmpty { issue("原文件没有正文区域，新加的段落放不进去") }
        } else {
            let homes = homes(of: flow.map(\.paragraph))
            for (n, cell) in source.cells.enumerated() {
                let part = flow.indices.filter { homes[$0] == n }.map { flow[$0] }
                let before = source.paragraphs.filter { source.origins[$0.id]?.cell == n }
                guard part.map(\.paragraph) != before else { continue }
                // 至少留一个空段
                let blank = before.last.map { [(index: 0, paragraph: Self.emptied($0))] } ?? []
                patches.append(Patch(range: cell.countAt..<cell.linesRange.upperBound, bytes: paragraphs(part.isEmpty ? blank : part)))
            }
        }
        place = ""
        patches += pagePatches(columns: plans == nil) + backing + (plans == nil ? turnPatches() : [])
        patches += editionPatches()
        if plans != nil { patches = masterPatches(after: patches) }
        patches += templatePatches() + playPatches() + mathPatches()
        guard issues.isEmpty else { throw WsdWriteError.unwritable(issues) }
        patches += try stylePatches()

        var bytes = apply(patches, to: source.bytes, in: 0..<source.bytes.count)
        // 仅对已通过合法 2.0 文件尾校验（总长 + 0xFFFFFFFF）的文档更新倒数第 8..5 字节的总长
        if source.file.ending == .lengthMarker {
            var length = WsdWriter(version: source.file.version)
            length.u32(UInt32(bytes.count))
            bytes.replaceSubrange((bytes.count - 8)..<(bytes.count - 4), with: length.bytes)
        }
        return Data(bytes)
    }

    func apply(_ patches: [Patch], to bytes: [UInt8], in range: Range<Int>) -> [UInt8] {
        var out: [UInt8] = [], at = range.lowerBound
        for p in patches.sorted(by: { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }) {
            out += bytes[at..<p.range.lowerBound]
            out += p.bytes
            at = p.range.upperBound
        }
        return out + bytes[at..<range.upperBound]
    }

    static func emptied(_ p: Paragraph) -> Paragraph {
        var p = p
        (p.content, p.id) = ([], UUID())
        return p
    }

    /// 每段放进原来的第几个单元格。顺序没变的段落留在原处，其余跟着前一段。
    func homes(of list: [Paragraph]) -> [Int] {
        let cells = list.map { source.origins[$0.id]?.cell }
        // 最长不下降子序列
        var tails: [Int] = [], previous = [Int?](repeating: nil, count: list.count)
        for (i, cell) in cells.enumerated() {
            guard let cell else { continue }
            var low = 0, high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if cells[tails[mid]]! <= cell { low = mid + 1 } else { high = mid }
            }
            previous[i] = low > 0 ? tails[low - 1] : nil
            if low == tails.count { tails.append(i) } else { tails[low] = i }
        }
        var kept = Set<Int>(), at = tails.last
        while let i = at { kept.insert(i); at = previous[i] }
        var home = cells.indices.first { kept.contains($0) }.flatMap { cells[$0] } ?? 0
        return cells.indices.map { i in
            if kept.contains(i) { home = cells[i]! }
            return home
        }
    }

    private mutating func pagePatches(columns hasColumns: Bool) -> [Patch] {
        var old = source.page, new = document.page
        // 只影响本软件排版的设置，.wsd 里没有对应的项
        (old.keepsQuestions, new.keepsQuestions, old.name, new.name) = (true, true, "", "")
        guard old != new else { return [] }
        func numbers(_ p: PageSetup) -> [Int] { [p.width, p.height, p.left, p.top, p.right, p.bottom].map { Int(($0 * 400).rounded()) } }
        let from = numbers(old), to = numbers(new)
        guard let id = source.master, let master = source.file.styles.masters[id] else { issue("页面设置"); return [] }
        var rest = new
        (rest.width, rest.height, rest.left, rest.top, rest.right, rest.bottom, rest.columns, rest.columnGap) = (old.width, old.height, old.left, old.top, old.right, old.bottom, old.columns, old.columnGap)
        (rest.gutter, rest.seal, rest.backdrop) = (old.gutter, old.seal, old.backdrop)
        if rest != old { issue("文字页眉页脚") }
        let columns = !hasColumns || (old.columns, old.columnGap) == (new.columns, new.columnGap) ? [] : columnPatches(old, new)
        // 用同样纸张和边距的母版一起改
        return columns + source.file.styles.masters.filter { $0.value.numbers.prefix(6) == master.numbers.prefix(6) }.flatMap { key, own -> [Patch] in
            guard let at = source.file.styles.masterOffsets[key] else { return [] }
            let numbers = own.numbers
            var w = WsdWriter(version: source.file.version)
            for i in 0..<6 { w.i32(from[i] == to[i] ? numbers[i] : to[i]) }
            var out = [Patch(range: at..<(at + 24), bytes: w.bytes)]
            if old.gutter != new.gutter {
                guard let at = own.gutterAt else { issue("装订线"); return out }
                var w = WsdWriter(version: source.file.version)
                w.i32(Int((new.gutter * 400).rounded()))
                out.append(Patch(range: at..<at + 4, bytes: w.bytes))
            }
            return out
        }
    }

    /// 答案、解析、留白的显示标志，和「隐藏类似段落」
    private mutating func editionPatches() -> [Patch] {
        let new = document.edition, old = source.edition, styles = source.file.styles
        guard new != old else { return [] }
        guard let at = styles.examFlagsAt else { issue("答案的显示和隐藏"); return [] }
        let flags = new.flags(exam: styles.examFlags, space: styles.spaceFlags)
        var out = [Patch(range: at..<at + 4, bytes: [flags.exam, flags.space].flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] })]
        guard new.kinds != old.kinds else { return out }
        if let at = styles.hiddenAt { out.append(Patch(range: at..<at + 32, bytes: new.table)) } else if let at = styles.flagsAt, styles.range.upperBound > 0 {
            // 原来没有这张表：放在样式区末尾，两处标志都打开
            let end = styles.range.upperBound
            out.append(Patch(range: end..<end, bytes: new.table))
            for i in [at + 2, at + 6] { out.append(Patch(range: i..<i + 1, bytes: [source.bytes[i] | 1])) }
        } else { issue("单独隐藏的段落") }
        return out
    }

    /// 母版的背景：用设置生成的密封线、页面背景各是一个组，读进来时取下，存盘时重画；别的图形是一张张画布，可以去掉或加上。
    /// 首页和其余各页不一样时用首页背景，它会代替平常的，所以先抄一份平常的。页面上“首页不同”的标志记在 firstPages，和页面记录的别的标志一起写。
    private mutating func backingPatches(_ plans: [SectionPlan]?) -> [Patch] {
        let new = document.page, old = source.page, page = source.file.pages.first { $0.body != nil }
        let masters = source.file.styles.masters, formats = source.file.styles.formats
        func edges(_ p: PageSetup) -> [Double] { [p.width, p.height, p.textLeft, p.top, p.right, p.bottom, p.gutter] }
        let isStamped = (new.seal, new.backdrop) != (old.seal, old.backdrop) || edges(new) != edges(old) && (new.seal != nil || new.backdrop != nil)
        // 用同一个母版的几节，背景要改成一样的
        var edits: [UInt16: SectionPlan] = [:]
        for plan in plans ?? [] where [plan.new.every, plan.new.first ?? [], plan.new.even ?? []] != [plan.old.every, plan.old.first ?? [], plan.old.even ?? []] {
            guard !(plan.isNew && plan.new.every == plan.old.every && plan.new.first == nil), let id = formats[source.file.pages[plan.page].format]?.master else { continue }
            edits[id] = edits[id] ?? plan
        }
        for plan in plans ?? [] {
            guard let id = formats[source.file.pages[plan.page].format]?.master, let edit = edits[id] else { continue }
            func shown(_ list: [String]?) -> [Figure?] { (list ?? []).map { document.figures[$0] } }
            if shown(plan.new.every) != shown(edit.new.every) { issue("用同一个母版的几节，背景要一样") }
        }
        guard isStamped || !edits.isEmpty else { return [] }
        guard let page, let main = formats[page.format]?.master, let master = masters[main], master.gutterAt != nil, !master.background.isEmpty else { issue("改过的页面背景"); return [] }

        /// 每个母版按自己的页边距画一份
        func made(_ stamp: (some PageStamp)?, _ id: UInt16) -> Canvas? {
            guard let stamp, let own = masters[id], let png = WsdLink.png(stamp, type(of: stamp).keyword) else { return nil }
            let isMain = own.numbers.prefix(6) == master.numbers.prefix(6), n = own.numbers.map { Double($0) / 400 }
            let edges = isMain ? [new.textLeft, new.top, new.right, new.bottom] : [n[2] + Double(own.gutter) / 400, n[3], n[4], n[5]]
            var figure = stamp.figure(on: new, margins: edges), canvas = Canvas(version: source.file.version, scale: WsdStyles.unitsPerPoint)
            stamps[type(of: stamp).name] = png
            figure.pictures = (figure.pictures ?? []) + [.init(name: type(of: stamp).name, frame: [-6, 0, 0.3, 0.3], group: 1)]
            write(figure, into: &canvas)
            return canvas
        }
        /// part 是这一串画布在图形名字里叫什么。names 是改后剩下和新加的图形，nil 为没改
        func change(_ list: [WsdCanvas], _ part: String, _ names: [String]?, under: Canvas?, over: Canvas?) -> [Patch] {
            // 名字以“-每页0”这样结尾的是原来的第 0 张画布
            let kept = names.map { names in list.indices.filter { n in names.contains { $0.hasSuffix("-\(part)\(n)") } } }
            var top = Canvas(version: source.file.version, scale: WsdStyles.unitsPerPoint)
            for name in names ?? [] where !list.indices.contains(where: { name.hasSuffix("-\(part)\($0)") }) && !name.contains("-版面") {
                if let figure = document.figures[name] { write(figure, into: &top) }
            }
            return list.enumerated().flatMap { n, canvas -> [Patch] in
                let isKept = kept?.contains(n) ?? true
                let old = canvas.shapes.filter { !isKept || WsdImport.stamp(PageSeal.self, in: $0, source.file.styles) != nil || WsdImport.stamp(PageBackdrop.self, in: $0, source.file.styles) != nil }
                let (first, last) = n == 0 ? (under, [top, over].compactMap { $0 }) : (nil, [])
                let count = (first?.count ?? 0) + last.reduce(0) { $0 + $1.count }
                guard !old.isEmpty || count > 0 else { return [] }
                var w = WsdWriter(version: source.file.version)
                w.i32(canvas.shapes.count - old.count + count)
                let at = canvas.shapesRange, start = at.lowerBound + 4
                return [Patch(range: at.lowerBound..<start, bytes: w.bytes)] + (first.map { [Patch(range: start..<start, bytes: $0.shapes.bytes)] } ?? [])
                    + old.map { Patch(range: $0.range, bytes: []) } + [Patch(range: at.upperBound..<at.upperBound, bytes: last.flatMap(\.shapes.bytes))]
            }
        }
        let backdrop = new.backdrop?.isEmpty == false ? new.backdrop : nil, seal = new.seal
        var out: [Patch] = []
        for id in isStamped ? Set(source.file.pages.compactMap { formats[$0.format]?.master }).union([main]).union(edits.keys).sorted() : edits.keys.sorted() {
            guard let own = masters[id], !own.background.isEmpty else { issue("改过的页面背景"); continue }
            let edit = edits[id], home = edit.map { source.file.pages[$0.page] } ?? page
            if let edit, edit.old.every.contains(where: { $0.contains("-版面") && !edit.new.every.contains($0) }) { issue("版面自带的背景不能去掉") }
            let under = made(backdrop, id), over = made(seal, id), restOver = seal?.onRest == true ? over : nil
            out += change(own.background, "每页", edit?.new.every, under: under, over: restOver)
            if let even = own.even { out += change(even, "偶数页", edit?.new.even, under: under, over: restOver) }
            // 第一页和其余各页一样
            let isSame = id != main || backdrop?.hidesFirst != true && restOver?.count == over?.count
            let (firstUnder, firstOver) = isSame ? (under, restOver) : (backdrop?.onFirst == true ? under : nil, over)
            if let first = own.first, home.hasFirst { out += change(first, "首页", edit?.new.first, under: firstUnder, over: firstOver); continue }
            let names = edit.flatMap { $0.new.first }
            guard !isSame || names != nil else { continue }
            let copy = apply(change(own.background, "每页", names ?? edit?.new.every, under: firstUnder, over: firstOver), to: source.bytes, in: own.backgroundRange), at = own.partsRange
            // 原来有一份没在用的首页背景时换掉它，偶数页的留着
            let rest = own.even == nil ? at.upperBound..<at.upperBound : (own.even!.first!.shapesRange.lowerBound..<at.upperBound)
            if own.even != nil, own.first == nil { out.append(Patch(range: at.lowerBound..<at.lowerBound + 1, bytes: [source.bytes[at.lowerBound] | 1] + copy)) }
            else if own.even == nil { out.append(Patch(range: at.lowerBound..<rest.lowerBound, bytes: [source.bytes[at.lowerBound] | 1] + copy)) }
            else { issue("首页和偶数页背景都不同的页面，改首页背景"); continue }
            let mine = source.file.pages.indices.filter { source.file.pages[$0].bitsAt == home.bitsAt }
            firstPages.formUnion(mine)
        }
        return out
    }

    /// 栏数和栏距写在正文的每一格里。和整份文档栏数不同的那几格不动。
    private func columnPatches(_ old: PageSetup, _ new: PageSetup) -> [Patch] {
        source.file.pages.compactMap(\.body).flatMap { body in
            body.cells.compactMap { cell -> Patch? in
                guard let at = cell.split, cell.columns == old.columns, old.columns <= 1 || cell.gaps.first.map({ Double($0) / 10 == old.columnGap }) ?? true else { return nil }
                // 只有一格时占满版心，分成几格时按这一格的宽度
                let width = body.columns == 1 ? new.textWidth * 10 : body.widths[cell.column..<min(cell.columnEnd, body.widths.count)].reduce(0, +) / 40
                return Patch(range: at, bytes: split(cell, columns: new.columns, gap: new.columnGap, width: width))
            }
        }
    }

    /// 一格的分栏设置，width 的单位是 0.1 毫米。divider 不给就照旧，给 nil 是去掉栏间的线
    func split(_ cell: WsdTable.Cell, columns: Int, gap: Double, width: Double, divider: PageSection.Divider?? = nil) -> [UInt8] {
        var w = WsdWriter(version: source.file.version)
        guard columns > 1 else { w.u8(0); return w.bytes }
        let gap = Int((gap * 10).rounded()), whole = Int(width.rounded())
        w.u8(UInt8(columns))
        if source.file.version >= 0x1070210 { w.i32(whole) }
        if let line = divider ?? nil {
            w.u32(UInt32((line.width * WsdStyles.unitsPerPoint).rounded()))
            w.u8(0x20 | line.kind)
            w.u32(WsdStyles.value(line.color))
        } else {
            w.u32(cell.dividerWidth)
            w.u8(cell.columns > 1 ? divider == nil ? cell.dividerKind : cell.dividerKind & ~0x20 : 3)
            w.u32(cell.dividerColor)
        }
        w.u8(1)
        w.i32((whole - gap * (columns - 1)) / columns)
        w.i32(gap)
        return w.bytes
    }

    // MARK: 播放

    /// 一页的换页效果，没改过的照原来的字节
    func turnBytes(_ page: WsdPage, _ section: PageSection?) -> [UInt8]? {
        let new = section?.turn ?? document.playback?.turn
        if let old = page.turn, new?.wsd == PageTurn(wsd: old).wsd { return old }
        return new.flatMap { $0.effect.isEmpty && $0.wait == nil ? nil : $0.wsd }
    }

    /// 页面记录开头的标志和换页效果。分节有改动时由页面记录一起写，不走这里
    private func turnPatches() -> [Patch] {
        var out: [Patch] = []
        let turns = Dictionary(source.pageStarts.map { start in (start.page, turnBytes(source.file.pages[start.page], document.paragraphs.first { $0.id == start.id }?.section.flatMap { document.sections[$0] })) }) { a, _ in a }
        for n in firstPages.union(turns.keys).sorted() {
            let page = source.file.pages[n], at = page.bitsAt, turn = turns[n] ?? page.turn
            let bits = source.bytes[at] & ~4 | (firstPages.contains(n) ? 8 : 0) | (turn == nil ? 0 : 4)
            if bits != source.bytes[at] { out.append(Patch(range: at..<at + 1, bytes: [bits])) }
            if turn != page.turn { out.append(Patch(range: at + 4..<page.formatAt, bytes: turn ?? [])) }
        }
        return out
    }

    /// 公式的大小和样子。各类字符另外指定的字体记在每一段文字上，这里只有本软件认识
    private mutating func mathPatches() -> [Patch] {
        let new = document.mathLook, old = source.mathLook
        guard new.flags != old.flags || new.scales != old.scales else { return [] }
        guard let at = source.file.styles.mathLookAt else { issue("公式的大小和样子"); return [] }
        let range = at..<at + MathLook.wsdLength
        return [Patch(range: range, bytes: new.wsd(over: Array(source.bytes[range]), was: old))]
    }

    private func playPatches() -> [Patch] {
        let styles = source.file.styles
        guard document.playback != source.playback, let at = styles.flagsAt, let bytes = styles.play.bytes(document.playback ?? Playback(), version: source.file.version) else { return [] }
        // 原来没有列表时两处标志都打开
        return [Patch(range: styles.playAt, bytes: bytes)] + (styles.play.flags != nil ? [] : [at + 3, at + 7].map { Patch(range: $0..<$0 + 1, bytes: [source.bytes[$0] | 0x40]) })
    }

    // MARK: 样式表

    /// 样式表里改过和新加的样式写进段落模板，EE 新起一段时也用它们。原来就有的换掉，没有的加在末尾。
    private mutating func templatePatches() -> [Patch] {
        guard document.styles != source.styles, source.keepsStyles, let slot = styles.slots["段落模板"] else { return [] }
        // 模板里个别写不出的地方不影响存盘
        let known = issues
        defer { issues = known }
        let version = source.file.version, templates = styles.templates
        reader.scheme = source.origins.values.min { $0.line.range.lowerBound < $1.line.range.lowerBound }?.scheme ?? reader.scheme
        let old = templates.map { t -> (feature: StyleFeature, origin: WsdSource.Origin) in
            var line = WsdLine()
            (line.font, line.style, line.leading, line.minimumHeight) = (t.font, t.paragraph, t.leading, t.minimumHeight)
            let p = reader.paragraph(line)
            return (reader.feature(of: t, p), .init(line: line, paragraph: p, cell: nil, scheme: reader.scheme))
        }
        var out: [Patch] = [], added = WsdWriter(version: version), count = 0
        for d in document.styles.definitions where source.styles.definition(for: d.feature) != d {
            let feature = d.feature
            // 不分类别的题内样式和“其他”没有对应的特征码
            guard feature.kind != .other, feature.kind != .questionTitle && !feature.kind.isQuestionPart || feature.category != nil else { continue }
            if let have = source.styles.definition(for: feature), have.style == d.style, have.feature == feature { continue }
            let index = old.firstIndex { $0.feature.isSimilar(to: feature) }
            guard let origin = index.map({ old[$0].origin }) ?? old.first(where: { $0.feature.kind == feature.kind })?.origin ?? old.first?.origin else { return [] }
            var p = Paragraph(kind: feature.kind, content: [], style: d.style)
            (p.level, p.item) = (feature.level, feature.item)
            p.question = feature.category.map { QuestionRef(id: p.id, category: $0) }
            if let radius = p.style.frame?.radius, radius > 0 { p.style.frame?.radius = WsdStyles.Block.roundedRadius }
            if p.item == .none { p.style.firstLineIndent = max(p.style.firstLineIndent, 0) }
            var line = line(p, origin, isSame: false)
            // 模板里没有字，西文字体要另外记下
            let map = source.map
            if var f = styles.fonts[line.font], map.kept(map.latin(styles.fontName(f.latinFamily ?? f.family))) != map.kept(p.style.latinFont) {
                f.latinFamily = Self.id(map.windowsName(p.style.latinFont, cjk: false), &reader.file.styles.fontNames, &newNames)
                line.font = Self.id(f, &reader.file.styles.fonts, &newFonts)
            }
            let style = styles.paragraphs[line.style] ?? .init()
            var w = WsdWriter(version: version)
            w.u16(line.style)
            w.u16(line.font)
            w.i16(line.leading)
            w.i16(line.minimumHeight)
            if let index, let at = templates[index].at {
                out.append(Patch(range: at..<at + 8, bytes: w.bytes))
            } else {
                w.u16(0)
                w.u32(WsdImport.featureCode(feature, style, styles.bullets[style.bullet], version: version))
                added.raw(w.bytes)
                count += 1
            }
        }
        if count > 0 {
            let total = UInt16(templates.count + count)
            out.append(Patch(range: slot.count..<slot.count + 2, bytes: [UInt8(total & 0xff), UInt8(total >> 8)]))
            out.append(Patch(range: slot.end..<slot.end, bytes: added.bytes))
        }
        return out
    }

    private mutating func stylePatches() throws -> [Patch] {
        let version = source.file.version, styles = self.styles, slots = styles.slots
        var out: [Patch] = []
        func words(_ list: UInt16...) -> [UInt8] { list.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] } }
        func word(_ at: Int) -> UInt16 { UInt16(source.bytes[at]) | UInt16(source.bytes[at + 1]) << 8 }
        func append(_ ids: [UInt16], count: Int, last: Int?, end: Int, _ item: (inout WsdWriter, UInt16) -> Void) {
            guard let highest = ids.max() else { return }
            var w = WsdWriter(version: version)
            if last == nil { w.u16(highest) }
            for id in ids { w.u16(id); item(&w, id) }
            out.append(Patch(range: count..<count + 2, bytes: words(word(count) + UInt16(ids.count))))
            if let last { out.append(Patch(range: last..<last + 2, bytes: words(highest))) }
            out.append(Patch(range: end..<end, bytes: w.bytes))
        }
        func append(_ name: String, _ ids: [UInt16], _ item: (inout WsdWriter, UInt16) -> Void) throws {
            guard !ids.isEmpty else { return }
            guard let slot = slots[name] else { throw WsdWriteError.unwritable(["原文件没有“\(name)”列表，新样式放不进去"]) }
            append(ids, count: slot.count, last: slot.last, end: slot.end, item)
        }
        if !newFonts.isEmpty || !newNames.isEmpty {
            guard let slot = slots["字体"], slot.last != nil else { throw WsdWriteError.unwritable(["原文件没有字体表"]) }
            if !newNames.isEmpty {
                var w = WsdWriter(version: version)
                for id in newNames { w.u16(id); w.string(styles.fontName(id)); w.string("") }
                out.append(Patch(range: slot.count + 2..<slot.count + 4, bytes: words(word(slot.count + 2) + UInt16(newNames.count))))
                out.append(Patch(range: styles.fontNamesEnd..<styles.fontNamesEnd, bytes: w.bytes))
            }
            append(newFonts, count: slot.count, last: styles.fontNamesEnd, end: slot.end) { w, id in w.font(styles.fonts[id]!) }
        }
        // 编号上限不够就调大；本软件早先写的文件上限少 1，EE 打不开，也在这里改正
        if let slot = slots["字体"], let highest = styles.fontNames.keys.max(), highest >= styles.fontNameLimit {
            out.append(Patch(range: slot.count + 4..<slot.count + 6, bytes: words(highest + 1)))
        }
        try append("缩进", newIndents) { w, id in w.indent(styles.indents[id]!) }
        try append("制表位", newTabs) { w, id in w.tabs(styles.tabs[id]!) }
        try append("底框", newBlocks) { w, id in w.block(styles.blocks[id]!) }
        try append("单元格样式", newCells) { w, id in w.cellStyle(styles.cells[id]!) }
        /// 文件里原来没有的列表：整个补在 place 处，标志等全部看完再改
        var added: UInt16 = 0
        func insert(_ bit: UInt16, at place: Int, _ ids: [UInt16], _ item: (inout WsdWriter, UInt16) -> Void) {
            added |= bit
            var w = WsdWriter(version: version)
            w.u16(UInt16(ids.count))
            w.u16(ids.max()!)
            for id in ids { w.u16(id); item(&w, id) }
            out.append(Patch(range: place..<place, bytes: w.bytes))
        }
        if slots["图片"] != nil {
            try append("图片", newImages) { w, id in w.image(styles.images[id]!) }
        } else if !newImages.isEmpty {
            // 没有图片的文件连列表都没有，在标志后面补一个
            guard version >= 0x2000230, let at = styles.flagsAt else { throw WsdWriteError.unwritable(["原文件的版本较早，放不进图片"]) }
            insert(0x800, at: at + 8, newImages) { w, id in w.image(styles.images[id]!) }
        }
        if slots["花边"] != nil {
            try append("花边", newEdges) { w, id in w.edge(styles.edges[id]!) }
        } else if !newEdges.isEmpty {
            guard styles.flagsAt != nil, let before = slots["边框"] ?? slots["配色"] else { throw WsdWriteError.unwritable(["原文件的版本较早，放不进标题装饰"]) }
            insert(0x8000, at: before.end, newEdges) { w, id in w.edge(styles.edges[id]!) }
        }
        if !newStrings.isEmpty {
            // 书签的名字表：个数、最大编号，每条是长度、编号、文字
            var w = WsdWriter(version: version)
            for id in newStrings { let name = styles.strings[id]!; w.i32(name.utf16.count); w.u16(id); w.characters(name) }
            var head = WsdWriter(version: version)
            head.i32(styles.strings.count)
            head.i32(Int(styles.strings.keys.max()!))
            if let own = source.file.styles.stringsAt, own.count >= 8 {
                out.append(Patch(range: own.lowerBound..<own.lowerBound + 8, bytes: head.bytes))
                out.append(Patch(range: own.upperBound..<own.upperBound, bytes: w.bytes))
            } else if let own = source.file.styles.stringsAt {
                out.append(Patch(range: own, bytes: head.bytes + w.bytes))
            } else {
                // 没有书签的文件连表都没有，补在字体表前面
                guard styles.flagsAt != nil, let slot = slots["字体"] else { throw WsdWriteError.unwritable(["原文件的版本较早，放不进书签"]) }
                added |= 2
                out.append(Patch(range: slot.count..<slot.count, bytes: head.bytes + w.bytes))
            }
        }
        // 标志前后写了两遍
        if added != 0, let at = styles.flagsAt { for i in [at, at + 4] { out.append(Patch(range: i..<i + 2, bytes: words(word(i) | added))) } }
        try append("编号", newBullets) { w, id in w.bullet(styles.bullets[id]!) }
        try append("段落样式", newStyles) { w, id in w.paragraphStyle(styles.paragraphs[id]!) }
        return out
    }

    /// 找一样的，没有就在末尾加一个。
    static func id<T: Equatable>(_ value: T, _ table: inout [UInt16: T], _ added: inout [UInt16]) -> UInt16 {
        if let known = table.filter({ $0.value == value }).keys.min() { return known }
        let new = (table.keys.max() ?? 0) + 1
        table[new] = value
        added.append(new)
        return new
    }

    // MARK: 字体

    private func look(_ c: UInt16, _ id: UInt16) -> WsdLook {
        let font = styles.fonts[id] ?? .init(), mode = reader.mode(c, font), plain = ParagraphStyle()
        return WsdLook(c, mode, plain, reader.format(c, font, mode, plain))
    }

    private func isSymbol(_ id: UInt16) -> Bool { source.map.symbols[styles.fontName(styles.fonts[id]?.family ?? 0)] != nil }

    /// 新打的字以哪种字体为底：先看旁边的，再用全文最常见的。
    mutating func base(_ mode: TextMode, near: [UInt16]) -> UInt16 {
        let wanted: TextMode = mode == .math ? .math : .normal
        func fits(_ id: UInt16) -> Bool { styles.fonts[id] != nil && reader.mode(styles.fonts[id]) == wanted && !isSymbol(id) }
        if let near = near.first(where: fits) { return near }
        if commonFonts.isEmpty {
            var counts: [UInt16: Int] = [:]
            for origin in source.origins.values { for case .char(_, let id) in origin.line.atoms { counts[id, default: 0] += 1 } }
            for mode in [TextMode.math, .normal] {
                commonFonts[mode] = counts.filter { reader.mode(styles.fonts[$0.key]) == mode && !isSymbol($0.key) }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
            }
        }
        return commonFonts[wanted] ?? near.first ?? styles.fonts.keys.min() ?? 0
    }

    /// 在 base 的基础上改到看起来是 target 的样子，其余属性不动。
    mutating func font(_ c: UInt16, _ target: WsdLook, base: UInt16) -> UInt16 {
        let isLetter = WsdImport.isItalicByDefault(c) != nil, isMath = target.mode == .math
        let mathName = isLetter || c == 0x20 || c == 0x2e || (0x30...0x39).contains(c) ? source.map.mathLetterFont : source.map.mathSymbolFont
        let key = FontKey(look: target, base: base, kind: (WsdLook.isCJK(c) ? 1 : 0) + (isLetter ? 0 : 2) + (mathName == source.map.mathLetterFont ? 0 : 4))
        if let known = fontCache[key] { return known }
        let have = look(c, base)
        var f = styles.fonts[base] ?? .init()
        // 数学里不是字母的字都用正体。字母和符号各用一种字体，用了别的字体的不动
        let isTilted = isMath && !isLetter && f.isItalic, family = styles.fontName(f.family)
        // 公式字体里没有的字用中文字体
        let isMissing = isMath && WsdLook.isMissingInMath(c)
        let isMisplaced = isMath && have.mode == .math && (isMissing ? source.map.mathFonts.contains(family)
            : family != mathName && ([source.map.mathLetterFont, source.map.mathSymbolFont].contains(family) || !source.map.isLatinOnly(family)))
        // 跟在西文后面的汉字和中文标点，不能沿用西文字体
        let isUnseen = !isMath && WsdLook.isCJK(c) && source.map.isLatinOnly(family)
        guard have != target || isTilted || isMisplaced || isUnseen else { fontCache[key] = base; return base }
        func name(_ text: String) -> UInt16 { Self.id(text, &reader.file.styles.fontNames, &newNames) }
        func useMath() {
            guard isMissing else {
                if !source.map.isLatinOnly(styles.fontName(f.family)) { f.cjkFamily = f.family }
                f.family = name(mathName)
                return
            }
            let map = source.map
            if map.isLatinOnly(styles.fontName(f.family)) { f.family = f.cjkFamily.flatMap { map.isLatinOnly(styles.fontName($0)) ? nil : $0 } ?? name(map.windowsName(ParagraphStyle().cjkFont, cjk: true)) }
        }
        if (target.mode == .math) != (have.mode == .math) {
            if isMath {
                // 原来的字体留作后备，公式字体里没有的字靠它显示
                (f.cjkFamily, f.latinFamily) = (f.cjkFamily ?? f.family, f.latinFamily ?? f.family)
                f.effects |= 0x40000
                useMath()
            } else {
                f.effects &= ~0x40000
                if source.map.mathFonts.contains(styles.fontName(f.family)) {
                    let other = self.base(.normal, near: [])
                    (f.family, f.cjkFamily, f.latinFamily) = (styles.fonts[other]?.family ?? f.family, styles.fonts[other]?.cjkFamily, styles.fonts[other]?.latinFamily)
                }
            }
        }
        if isTilted { f.effects &= ~0x20002 }
        // 旁边的公式字母用了 Times 之类的字体，新打的没指定时仍用公式字体
        if isMisplaced || isMath && target.family.isEmpty && !have.family.isEmpty { useMath() }
        if target.size != have.size { f.size = Int((target.size * 100).rounded()) }
        if target.color != have.color { f.color = WsdStyles.value(target.color) }
        if target.bold != have.bold { f.effects = target.bold ? f.effects | 0x10001 : f.effects & ~0x10001 }
        if target.underline != have.underline || target.underlineStyle != have.underlineStyle {
            f.effects = (f.effects & ~0x1f00) | (target.underline ? 0x1000 | (UInt32(target.underlineStyle) << 8) : 0)
        }
        // 原来没有下划线的字也可能留着颜色，加下划线时一起改
        if target.underlineColor != have.underlineColor || target.underline != have.underline { f.underlineColor = target.underlineColor.map { WsdStyles.value($0) } }
        if target.raise != have.raise { f.raise = Int((target.raise * WsdStyles.unitsPerPoint).rounded()) }
        if let italic = target.italic, italic != f.isItalic { f.effects = italic ? f.effects | 0x20002 : f.effects & ~0x20002 }
        if isMath {
            // 公式字母指定的西文字体直接当主字体，不看留作后备的那两种
            if !target.family.isEmpty, source.map.latin(styles.fontName(f.family)) != target.family {
                if !source.map.isLatinOnly(styles.fontName(f.family)) { f.cjkFamily = f.family }
                f.family = name(source.map.windowsName(target.family, cjk: false))
            }
        } else if !target.family.isEmpty {
            let isCJK = WsdLook.isCJK(c), names = styles.names(f, map: source.map), map = source.map
            let have = isCJK ? map.cjk(names.cjk) : map.latin(names.latin)
            // 主字体换成要用的，原来的留给另一种文字
            if map.kept(target.family) != map.kept(have) {
                let id = name(map.windowsName(target.family, cjk: isCJK)), isLatin = map.isLatinOnly(styles.fontName(f.family))
                if isCJK { (f.cjkFamily, f.latinFamily) = (nil, isLatin ? f.family : f.latinFamily) } else { (f.cjkFamily, f.latinFamily) = (isLatin ? f.cjkFamily : f.family, nil) }
                f.family = id
            } else if isCJK, map.isLatinOnly(styles.fontName(f.family)), let id = f.cjkFamily {
                (f.family, f.cjkFamily, f.latinFamily) = (id, nil, f.family)
            }
        }
        let new = Self.id(f, &reader.file.styles.fonts, &newFonts)
        fontCache[key] = new
        return new
    }

    // MARK: 段落

    mutating func paragraphs(_ list: [(index: Int, paragraph: Paragraph)]) -> [UInt8] {
        var w = WsdWriter(version: source.file.version)
        w.i32(list.count)
        let outer = place
        for (n, item) in list.enumerated() {
            let p = item.paragraph
            if let origin = source.origins[p.id], origin.paragraph == p {
                w.raw(source.bytes[origin.line.range])
                continue
            }
            place = outer.isEmpty ? "第 \(item.index + 1) 段" : outer
            guard let origin = source.origins[p.id] ?? neighbor(of: n, in: list.map(\.paragraph)) else { issue("找不到可以参照的段落"); continue }
            w.paragraph(line(p, origin, isSame: source.origins[p.id] != nil))
        }
        place = outer
        return w.bytes
    }

    /// 新段落参照的原段落：先往前找同类的，再找最近的。
    private func neighbor(of n: Int, in list: [Paragraph]) -> WsdSource.Origin? {
        let near = Array(list[..<n].reversed()) + list[(n + 1)...], known = near.compactMap { source.origins[$0.id] }
        let feature = list[n].feature
        return known.first { $0.paragraph.feature == feature } ?? source.paragraphs.lazy.compactMap { source.origins[$0.id] }.first { $0.paragraph.feature == feature }
            ?? known.first ?? source.origins.values.min { $0.line.range.lowerBound < $1.line.range.lowerBound }
    }

    private mutating func line(_ p: Paragraph, _ origin: WsdSource.Origin, isSame: Bool) -> WsdLine {
        reader.scheme = origin.scheme
        let old: Old = (origin.paragraph.content, origin.paragraph.style, origin.line)
        var line = origin.line
        if !isSame {
            line.exam = nil
            line.extra = .init(spacing: origin.line.extra.spacing)
        }
        line.atoms = atoms(p.content, p.style, old: old, font: line.font)
        // 没有普通文字时，段落的外观（选项字母、段落标记）由这一项决定。有文字时段前段后的百分数也按它的字号算，整段换了字体、字号要跟着换
        func look(_ s: ParagraphStyle) -> [AnyHashable] { [s.size, s.cjkFont, s.latinFont, s.bold, s.italic, s.color] }
        if look(p.style) != look(origin.paragraph.style) || !line.atoms.contains(where: { if case .char(let c, let id) = $0 { c > 32 && reader.mode(styles.fonts[id]) != .math } else { false } }) {
            let c: UInt16 = 0x4e00
            line.font = font(c, WsdLook(c, .normal, p.style, TextFormat()), base: line.font)
        }
        shape(&line, p, origin.paragraph, isSame: isSame)
        return line
    }

    /// 让段落样式读出来和 p 一样，已经一样的项不动。
    private mutating func shape(_ line: inout WsdLine, _ p: Paragraph, _ old: Paragraph, isSame: Bool) {
        var bare = line
        bare.atoms = line.atoms.filter { if case .object(let o) = $0 { o.kind == WsdKind.choice } else { true } }
        let now = reader.paragraph(bare), want = p.style, have = now.style
        var s = styles.paragraphs[line.style] ?? .init()
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.015 }

        // 类型、级别、对齐、选项列数、试题类别
        func set(_ shift: UInt32, _ mask: UInt32, _ v: UInt32) { s.attributes = s.attributes & ~(mask << shift) | (v & mask) << shift }
        if Self.plainKind(p.kind) != Self.plainKind(now.kind) { set(0, 0xf, WsdImport.kindCode(p.kind)) }
        if p.question?.category != now.question?.category || p.kind != now.kind { set(16, 3, p.kind == .questionTitle ? UInt32(p.question?.category.rawValue ?? 1) : 0) }
        if p.level != now.level { set(4, 0xf, UInt32(p.level)) }
        if want.align != have.align { set(10, 7, [.left: 0, .justify: 1, .center: 2, .right: 3][want.align]!) }
        if p.optionColumns != now.optionColumns { set(13, 7, UInt32(p.optionColumns ?? 0)) }
        if p.keepsNext != now.keepsNext { set(20, 1, p.keepsNext ? 1 : 0) }
        func breaks(_ p: (startsPage: Bool, startsColumn: Bool)) -> UInt16 { p.startsPage ? 0x1000 : p.startsColumn ? 0x2000 : 0 }
        let wanted = breaks((p.startsPage, p.startsColumn))
        if wanted != breaks((old.startsPage, old.startsColumn)) || !isSame && wanted != breaks((now.startsPage, now.startsColumn)) { s.flags = s.flags & ~0x3000 | wanted }

        // 编号要在缩进之前定下来，悬挂与否和有没有编号有关
        let isNumbered = p.item != .none
        let changedNumber = want.numberFormat != have.numberFormat || want.numberFont != have.numberFont
            || (want.numberColor ?? want.color) != (have.numberColor ?? have.color) || want.ornament != have.ornament
        if p.item != now.item || isNumbered && changedNumber || isNumbered && p.startNumber != now.startNumber {
            // 去掉编号后，原来藏在后面的花边标签也不要露出来
            if !isNumbered { s.extraBullet = 0 }
            s.bullet = !isNumbered ? 0 : sharedBullet(p, have) ?? bullet(p, styles.bullets[s.bullet], lineFont: line.font)
        }

        if want.isCompact != have.isCompact { s.flags = want.isCompact ? s.flags | 0x100 : s.flags & ~0x100 }
        if let least = want.minimumSpacing, least != have.minimumSpacing || !close(want.lineSpacing, have.lineSpacing) {
            line.leading = max(Int(((want.lineSpacing - 1) * 100).rounded()), 0)
            line.minimumHeight = Int((least * 100).rounded())
        } else if !close(want.lineSpacing, have.lineSpacing) || want.minimumSpacing == nil && have.minimumSpacing != nil {
            line.leading = max(Int(((want.lineSpacing - 1) * 100).rounded()), 0)
            if line.minimumHeight > 0 { line.minimumHeight = 0 }
        }
        if !close(want.minimumHeight, have.minimumHeight) { line.minimumHeight = -Int((want.minimumHeight * WsdStyles.unitsPerPoint).rounded()) }

        let pairs = [(want.leftIndent, have.leftIndent), (want.rightIndent, have.rightIndent), (want.firstLineIndent, have.firstLineIndent), (want.before, have.before), (want.after, have.after)]
        if (p.item != now.item && s.flags & 2 != 0) || pairs.contains(where: { !close($0.0, $0.1) }) {
            // 负数为字高的百分之几
            func percent(_ v: Double) -> Int { -max(Int((v * 100).rounded()), 0) }
            let first = want.firstLineIndent, size = max(want.size, 1)
            // 段前、段后在版面上取整到 0.04 毫米。四舍五入后的百分数会差一格时，改用相邻的
            func spacing(_ v: Double) -> Int {
                func cell(_ points: Double) -> Int { Int((points * WsdStyles.unitsPerPoint / 16 + 0.001).rounded(.down)) }
                let near = -percent(v / size), wanted = cell(v)
                return -([near, near + 1, max(near - 1, 0)].first { cell(WsdStyles.spacing(percent: $0, size: size)) == wanted } ?? near)
            }
            s.flags &= ~3
            if first < 0 { s.flags |= 2 }
            let values = [percent(abs(first)), percent(first < 0 ? want.leftIndent + first : want.leftIndent), percent(want.rightIndent), spacing(want.before), spacing(want.after)]
            s.indent = Self.id(values, &reader.file.styles.indents, &newIndents)
        }

        if want.tabs != have.tabs {
            let values = want.tabs.prefix(255).map { t in
                UInt32(max(0, min(t.position * 400, 0xffffff)).rounded()) | UInt32(TabStop.Kind.allCases.firstIndex(of: t.kind)!) << 28 | UInt32(TabStop.Leader.allCases.firstIndex(of: t.leader)!) << 24
            }
            // 0 表示没有指定
            s.tab = values.isEmpty ? 0 : Self.id(Array(values), &reader.file.styles.tabs, &newTabs)
        }

        let hasBlock = want.fill != nil || want.frame != nil || want.rowLine != nil
        if want.fill != have.fill || want.frame != have.frame || want.rowLine != have.rowLine || hasBlock && (!close(want.padding, have.padding) || !close(want.paddingY ?? want.padding, have.paddingY ?? have.padding)) {
            if hasBlock {
                var b = styles.blocks[s.block] ?? .init()
                let unit = WsdStyles.unitsPerPoint
                if want.fill != have.fill { b.fillColor = want.fill.map { WsdStyles.value($0) } ?? 0 }
                if want.frame != have.frame {
                    let round: UInt8 = (want.frame?.radius ?? 0) > 0 ? 0x20 : 0
                    let look = want.frame.map { 1 | ($0.startsInLine == true ? 4 : 0) | ($0.endsInLine == true ? 8 : 0) | ($0.hasShadow == true ? 0x10 : 0) } ?? 0
                    b.parts[0x10] = [b.kind & 0xc0 | round | UInt8(look)]
                    if let frame = want.frame { (b.lineColor, b.lineWidth) = (WsdStyles.value(frame.color), UInt16((frame.width * unit).rounded())) }
                }
                if want.rowLine != have.rowLine {
                    b.rowLineColor = want.rowLine.map { WsdStyles.value($0.color) }
                    b.parts[0x800] = want.rowLine.flatMap { line in WsdStyles.Block.rowLineDashes.first { $0.value == line.dash }.map { [$0.key] } }
                }
                b.padding = UInt16(max(want.padding * unit, 0).rounded())
                b.paddingY = UInt16(max((want.paddingY ?? want.padding) * unit, 0).rounded())
                s.block = Self.id(b, &reader.file.styles.blocks, &newBlocks)
            } else {
                s.block = 0
            }
        }
        if s != styles.paragraphs[line.style] { line.style = Self.id(s, &reader.file.styles.paragraphs, &newStyles) }
    }

    /// 文档里已经在用的同款编号，尽量共用，不多添样式
    /// have 是这一行现在读出来的样子：没有自带字体的编号跟着它走，颜色、字号不对就不能用
    private func sharedBullet(_ p: Paragraph, _ have: ParagraphStyle) -> UInt16? {
        let s = p.style
        return source.paragraphs.lazy.filter { q in
            let t = q.style
            return q.item == p.item && q.kind == p.kind && q.level == p.level && q.startNumber == p.startNumber
                && t.numberFormat == s.numberFormat && t.numberFont == s.numberFont && t.ornament == s.ornament && t.numberColor ?? t.color == s.numberColor ?? s.color
        }.compactMap { q in source.origins[q.id].flatMap { source.file.styles.paragraphs[$0.line.style]?.bullet } }.first {
            $0 != 0 && (styles.bullets[$0]?.font != 0 || have.color == s.numberColor ?? s.color && have.size == s.size && have.bold == s.bold)
        }
    }

    /// 装饰的编号。没改过的用原来那条，改过的另存一条；编号的颜色由装饰定，所以改了颜色也要另存
    private mutating func edge(_ ornament: Ornament, _ p: Paragraph, old: UInt16?, base: UInt16) -> UInt16? {
        let color = p.style.numberColor ?? p.style.color
        for id in [old].compactMap({ $0 }) + source.file.styles.edges.keys.sorted() where reader.ornament(id) == ornament && ornament.numberFont?.color ?? "#000000" == color { return id }
        var number = p.style.numberFont ?? TextFormat()
        (number.color, number.size) = (color, nil)
        let numberFont = font(0x31, WsdLook(0x31, .normal, p.style, number), base: base)
        let textFont = font(0x4e00, WsdLook(0x4e00, .normal, p.style, ornament.textFont ?? TextFormat()), base: base)
        guard let edge = WsdEdge(ornament, numberFont: numberFont, textFont: textFont) else { issue("标题装饰太复杂"); return nil }
        return Self.id(edge, &reader.file.styles.edges, &newEdges)
    }

    private mutating func bullet(_ p: Paragraph, _ old: WsdStyles.Bullet?, lineFont: UInt16) -> UInt16 {
        var b = old ?? .init(font: lineFont)
        let format = p.style.numberFormat
        (b.prefix, b.suffix) = (format.prefix, format.suffix)
        switch p.item {
        case .label:
            b.mark = 0x7f
            b.suffix = ""
        case .bullet:
            let units = Array((format.prefix.isEmpty ? NumberFormat.bullet : format.prefix).utf16)
            if units.count != 1 || units[0] <= 0x20 { issue("项目符号“\(format.prefix)”") }
            // 原来就是这个符号时保留原字符码，它可能是符号字体里的专用字符
            let known = old.flatMap { o in o.mark > 0x20 && source.map.character(o.mark, font: styles.fontName(styles.fonts[o.font]?.family ?? 0)) == format.prefix ? o.mark : nil }
            b.mark = known ?? units.first ?? 0x2022
            (b.prefix, b.suffix) = (old?.mark ?? 0 > 0x20 ? old!.prefix : "", old?.mark ?? 0 > 0x20 ? old!.suffix : "")
        default:
            let marks = WsdImport.numerals.filter { $0.value == format.numerals }.keys
            guard let mark = old.flatMap({ marks.contains($0.mark) ? $0.mark : nil }) ?? marks.min() else { issue("编号样式"); return 0 }
            b.mark = mark
            b.flags &= 0xb
            if p.item == .multiNumber { b.flags |= [.first: 0x44, .middle: 0x40, .last: 0x04][format.role]! | UInt8(max(0, min(format.depth, 3))) << 4 }
            if p.continuesNumber { b.flags |= 0x80 }
        }
        b.flags = b.flags & ~3 | UInt8(NumberFormat.Align.allCases.firstIndex(of: format.align)!)
        let gapByte = UInt8(max(0, min((format.gap * 100).rounded(), 255)))
        if gapByte != 20 || b.extra != nil { b.extra = gapByte }
        b.start = p.startNumber ?? 0
        if b.font == 0 { b.font = lineFont }
        var face = p.style.numberFont ?? TextFormat()
        face.color = p.style.numberColor ?? p.style.color
        // 一个编号只有一种字体，里面有汉字时按中文字体
        let hasCJK = (p.item == .label ? format.prefix : format.text(1)).utf16.contains(where: WsdLook.isCJK)
        for c: UInt16 in hasCJK ? [0x31, 0x4e00] : [0x4e00, 0x31] {
            b.font = font(c, WsdLook(c, .normal, p.style, face), base: b.font)
        }
        if b.font == 0, let plain = styles.fonts[0] {
            // 编号里的 0 表示没有指定，要用 0 号字体得另存一份
            b.font = (styles.fonts.keys.max() ?? 0) + 1
            reader.file.styles.fonts[b.font] = plain
            newFonts.append(b.font)
        }
        b.extraWord = p.style.ornament.flatMap { edge($0, p, old: b.extraWord, base: b.font) }
        return Self.id(b, &reader.file.styles.bullets, &newBullets)
    }

    // MARK: 一行文字

    /// 和原来的一行逐项对照：完全一样的照用，字没变只变外观的在原字体上改，新加的参照旁边。
    mutating func atoms(_ content: [Inline], _ style: ParagraphStyle, old: Old?, font lineFont: UInt16) -> [WsdAtom] {
        let new = WsdToken.list(content, style), sources = Self.sources(content)
        var was: [WsdToken] = [], before: [WsdAtom] = [], beforeSources: [Inline?] = []
        if let old {
            was = WsdToken.list(old.content, old.style)
            (before, beforeSources) = (old.line.atoms, Self.sources(old.content))
            // 对不上时当作没有原来的内容，按外观重写
            if was.count != before.count { (was, before, beforeSources) = ([], [], []) }
        }
        // 第 i 个新项对应的旧项，以及是不是完全一样
        var match = [(index: Int, isExact: Bool)?](repeating: nil, count: new.count)
        for (i, j) in Self.common(new[...], was[...], by: ==) { match[i] = (j, true) }
        var i = 0, floor = 0
        while i < new.count {
            if let m = match[i] { floor = m.index + 1; i += 1; continue }
            var end = i
            while end < new.count, match[end] == nil { end += 1 }
            let ceiling = end < new.count ? match[end]!.index : was.count
            for (a, b) in Self.common(new[i..<end], was[floor..<ceiling], by: { $0.resembles($1) }) { match[a] = (b, false) }
            i = end
        }

        var out: [WsdAtom] = [], last: UInt16?
        func following(_ i: Int) -> [UInt16] {
            for m in match[i...] { if let m, case .char(_, let id) = before[m.index] { return [id] } }
            return []
        }
        for (i, token) in new.enumerated() {
            let m = match[i], near = [last].compactMap { $0 } + following(i) + [lineFont]
            if let m, m.isExact {
                out.append(lettered(before[m.index], style, was: old?.style, near: near))
                if case .char(_, let id) = before[m.index] { last = id }
                continue
            }
            switch token {
            case .mark(let c): out.append(.char(c, font: near[0]))
            case .unit(let c, let target):
                var code = c, start: UInt16, isKept = false
                if let m, case .char(let known, let id) = before[m.index] { (code, start, isKept) = (known, id, true) } else {
                    start = base(target.mode, near: near)
                    if target.mode == .math { code = source.map.code(for: c) }
                }
                // 专用字符只有原来的字体才有，换了类型就按普通字符写
                if isKept, code != c, look(c, start).mode != target.mode { (code, start) = (c, base(target.mode, near: near)) }
                let id = font(c, target, base: start)
                out.append(.char(code, font: id))
                last = id
            case .object:
                guard let inline = sources[i] else { continue }
                var known: (Inline, WsdObject)?
                if let m, case .object(let o) = before[m.index], let was = beforeSources[m.index] { known = (was, o) }
                if known == nil, let same = pooled(token) { out.append(lettered(.object(same), style, was: nil, near: near)); continue }
                if case .function(let name) = inline {
                    // 单独的函数名写成正体字母。EE 2.0.8 有不带框的函数对象，但 2.0.7 打开会出错
                    for c in name.utf16 {
                        var upright = TextFormat()
                        upright.italic = false
                        let id = font(c, WsdLook(c, .math, style, upright), base: base(.math, near: near))
                        out.append(.char(c, font: id))
                        last = id
                    }
                    continue
                }
                if let o = object(inline, style, old: known.map { ($0.0, old!.style, $0.1) }, near: near) { out.append(lettered(.object(o), style, was: nil, near: near)) }
            }
        }
        if style.endTab != old?.style.endTab || style.endTab != nil && !match.allSatisfy({ $0?.isExact == true }) { markEndTab(&out, style.endTab, near: lineFont) }
        return out
    }

    /// 跳到行末的制表符，记在它自己的字体上：0xC000 加线的种类。只有最后一个跳到行末（在 EE 里看过它自己插的目录）
    private mutating func markEndTab(_ atoms: inout [WsdAtom], _ leader: TabStop.Leader?, near: UInt16) {
        let tabs = atoms.indices.filter { if case .char(9, _) = atoms[$0] { true } else { false } }
        for i in tabs {
            guard case .char(let c, let id) = atoms[i] else { continue }
            let wanted = i == tabs.last ? leader.flatMap { TabStop.Leader.allCases.firstIndex(of: $0) }.map { 0xc000 | UInt16($0) } : nil
            // 2.0.6 及以前没有字体，编号的位置直接写种类
            if source.file.version < 0x2000634 { atoms[i] = .char(c, font: wanted ?? (id >= 0x8000 ? near : id)); continue }
            var f = styles.fonts[id] ?? .init()
            let mode = f.parts.word(0x40) ?? 0, isEnd = mode & 0x8000 != 0
            guard isEnd != (wanted != nil) || isEnd && mode & 0xff != wanted! & 0xff else { continue }
            f.parts.set(0x40, word: wanted)
            let effect = f.parts.long(2) ?? 0
            f.parts.set(2, long: wanted == nil ? effect & ~0x400000 : effect | 0x400000)
            atoms[i] = .char(c, font: Self.id(f, &reader.file.styles.fonts, &newFonts))
        }
    }

    /// 选项字母和选择括号跟段落的外观，它们在对象里另有字体编号。was 是原来的段落样式，外观没变就不动。
    private mutating func lettered(_ atom: WsdAtom, _ style: ParagraphStyle, was: ParagraphStyle?, near: [UInt16]) -> WsdAtom {
        func look(_ s: ParagraphStyle) -> WsdLook { WsdLook(0x41, .normal, s, TextFormat()) }
        guard case .object(var o) = atom, o.kind == WsdKind.choice || o.kind == WsdKind.chooseBox, was.map({ look($0) != look(style) }) ?? true else { return atom }
        let start = reader.mode(styles.fonts[o.font]) == .math ? base(.normal, near: near) : o.font
        o.font = font(0x41, look(style), base: start)
        return .object(o)
    }

    /// 每个单位来自哪一项，字符为 nil
    private static func sources(_ content: [Inline]) -> [Inline?] {
        content.flatMap { inline -> [Inline?] in
            if let run = inline.run { return Array(repeating: nil, count: run.text.utf16.count) }
            return inline == .slot ? [] : [inline]
        }
    }

    /// 两列里按顺序能对上的项。先去掉相同的头尾，剩下的用标准库求差异。
    private static func common(_ a: ArraySlice<WsdToken>, _ b: ArraySlice<WsdToken>, by same: (WsdToken, WsdToken) -> Bool) -> [(Int, Int)] {
        var a = a, b = b, head: [(Int, Int)] = [], tail: [(Int, Int)] = []
        while let x = a.first, let y = b.first, same(x, y) { head.append((a.startIndex, b.startIndex)); a = a.dropFirst(); b = b.dropFirst() }
        while let x = a.last, let y = b.last, same(x, y) { tail.append((a.endIndex - 1, b.endIndex - 1)); a = a.dropLast(); b = b.dropLast() }
        guard !a.isEmpty, !b.isEmpty else { return head + tail.reversed() }
        let list = Array(a), change = list.difference(from: Array(b), by: same)
        let added = Set(change.insertions.map { if case .insert(let i, _, _) = $0 { i } else { -1 } })
        let removed = Set(change.removals.map { if case .remove(let i, _, _) = $0 { i } else { -1 } })
        let x = a.indices.filter { !added.contains($0 - a.startIndex) }, y = b.indices.filter { !removed.contains($0 - b.startIndex) }
        return head + Array(zip(x, y)) + tail.reversed()
    }

    /// 从别处剪切、复制来的内容，原文件里有一样的就照用。
    private mutating func pooled(_ token: WsdToken) -> WsdObject? {
        if pool == nil {
            var all: [WsdToken: WsdObject] = [:]
            // 一样的有好几个时用最前面的。字典的顺序每次运行都不同，不排好会让同样的修改存出不同的文件
            for origin in source.origins.values.sorted(by: { $0.line.range.lowerBound < $1.line.range.lowerBound }) {
                let tokens = WsdToken.list(origin.paragraph.content, origin.paragraph.style)
                guard tokens.count == origin.line.atoms.count else { continue }
                for (token, atom) in zip(tokens, origin.line.atoms) { if case .object(let o) = atom, all[token] == nil { all[token] = o } }
            }
            pool = all
        }
        return pool?[token]
    }

    // MARK: 对象

    private mutating func object(_ inline: Inline, _ style: ParagraphStyle, old: (inline: Inline, style: ParagraphStyle, object: WsdObject)?, near: [UInt16]) -> WsdObject? {
        switch inline {
        case .table(let table):
            guard let key = table.origin, var o = source.objects[key], let was = source.tables[key], Self.isSameShell(table, was) else { return newTable(table, style) }
            guard table != was else { return o }
            guard let patches = patches(table, key: key) else { return nil }
            // 类型号另写，后面的整块照抄
            o.tail = apply(patches, to: source.bytes, in: (o.range.lowerBound + 2)..<o.range.upperBound)
            return o
        case .figure(let key):
            guard let o = source.objects[key] else { return newFigure(key) }
            return o
        case .foreign(let key, let title):
            // 页眉页脚里的页码
            if let flags = WsdImport.autoTokens.first(where: { $0.value == title })?.key, key == title {
                return WsdObject(kind: WsdKind.autoText, marker: 8, font: base(.normal, near: near), flags: flags, tail: [0, 0, 0x80, 0x3f, 0])
            }
            guard let o = source.objects[key] else { issue("从别的文档带来的“\(title)”"); return nil }
            return o
        case .bookmark(let name):
            let id = Self.id(name, &reader.file.styles.strings, &newStrings)
            return WsdObject(kind: WsdKind.bookmark, marker: 8, value: id, tail: [UInt8(id & 0xff), UInt8(id >> 8)])
        case .note(let note):
            if let old, old.inline == inline { return old.object }
            let look = document.noteStyle, rows = note.rows.map { Paragraph(kind: .body, content: $0, style: look) }
            var w = WsdWriter(version: source.file.version)
            w.u16(0)
            w.raw(paragraphs(rows.enumerated().map { ($0.offset, $0.element) }))
            w.u16(0)
            if w.version >= 0x2000331 { w.u8(0) }
            return WsdObject(kind: WsdKind.note, marker: 8, font: base(.normal, near: near), flags: note.isEnd ? WsdImport.endNote : 0, tail: w.bytes)
        default: break
        }

        var o: WsdObject, reused: [[[Inline]]] = []
        if let old, Self.isSameShape(old.inline, inline), Self.fits(inline, old.object, was: old.inline) {
            o = old.object
            // EE 另存时可能把自动缩小位 0x100 和子框的 0x0005 写进文件，这些只在排版时有用，重新编辑时复位
            if o.kind == WsdKind.fraction, o.flags & 0x0100 != 0 {
                o.flags &= ~0x0100
                let resetBox: UInt16 = o.flags & 0x00f0 == 0 ? 0x0010 : o.flags & 0x0020 == 0 ? 0x8015 : 0x0014
                for i in o.boxes.indices where o.boxes[i].flags == 0x0005 { o.boxes[i].flags = resetBox }
            }
            reused = Self.boxes(old.inline, like: o)
        } else {
            guard let fresh = Self.fresh(inline) else { issue("公式里的“\(inline.plainText)”"); return nil }
            o = fresh
            // 分类框的行距跟着字号走：10 磅存 470，10.5 磅存 493
            if o.kind == WsdKind.classBox {
                let gap = Int(style.size * 47)
                for i in o.boxes.indices { o.boxes[i].tail = [0xff, 0xff, UInt8(gap & 255), UInt8(gap >> 8 & 255)] }
            }
            // 函数名用正体
            var format = TextFormat()
            if o.kind == WsdKind.function { format.italic = false }
            o.font = font(0x61, WsdLook(0x61, .math, style, format), base: base(.math, near: near))
        }
        switch inline {
        case .fill(let width, _), .blank(let width):
            let value = UInt16(clamping: Int((width * 10).rounded()))
            // EE 按标志里的数画线，末尾的数在见过的文件里和它相同
            if value != o.flags { (o.flags, o.value, o.tail) = (value, value, [UInt8(value & 0xff), UInt8(value >> 8)]) }
        case .choice(let answer) where answer != o.strings.last:
            o.strings = [o.strings.first ?? "", answer]
            var w = WsdWriter(version: source.file.version)
            w.u16(o.value)
            for s in o.strings { w.u8(UInt8(clamping: s.utf16.count)) }
            for s in o.strings { w.characters(s) }
            o.tail = w.bytes
        case .accent(_, let body) where o.kind == WsdKind.upper:
            // 单个字母上的符号把字母记在后面
            guard case .unit(let c, let target)? = WsdToken.list(body, style).first else { break }
            o.font = font(c, target, base: o.font)
            if c != o.value { (o.value, o.tail[0], o.tail[1]) = (c, UInt8(c & 0xff), UInt8(c >> 8)) }
        default: break
        }
        guard !o.boxes.isEmpty else { return o }
        let contents = Self.boxes(inline, like: o)
        guard contents.count == o.boxes.count else { issue("公式里的“\(inline.plainText)”"); return nil }
        for (i, rows) in contents.enumerated() {
            let was = o.boxes[i].lines
            let oldRows = reused.indices.contains(i) && reused[i].count == was.count ? reused[i] : []
            o.boxes[i].lines = rows.enumerated().map { n, row in
                // 行数变了时，多出来的行参照最后一行
                var line = was.isEmpty ? WsdLine(font: o.font) : was[min(n, was.count - 1)]
                let old: Old? = oldRows.indices.contains(n) ? (oldRows[n], old!.style, was[n]) : nil
                line.atoms = atoms(row, style, old: old, font: line.font)
                return line
            }
        }
        // 分段函数各列靠左（自定规则，和本软件的排法一致）
        if case .fence(let left, "", _) = inline, Inline.isBrace(left), !inline.isAligned, reused.isEmpty, case .fenced? = WsdFormula.rows(inline), case .object(var inner) = o.boxes[0].lines[0].atoms[0] {
            for i in inner.boxes.indices { inner.boxes[i].flags &= ~WsdFormula.Align.mask }
            o.boxes[0].lines[0].atoms[0] = .object(inner)
        }
        return o
    }

    private mutating func patches(_ new: Table, key: String) -> [Patch]? {
        guard let old = source.tables[key], let grid = source.grids[key], Self.isSameShell(new, old) else { issue("表格的行列、线条或底色改过"); return nil }
        let outer = place
        defer { place = outer }
        if place.isEmpty { place = "表格" }
        return new.cells.indices.filter { new.cells[$0].paragraphs != old.cells[$0].paragraphs }.map { i in
            let box = grid.cells[i].box
            return Patch(range: box.countAt..<box.linesRange.upperBound, bytes: paragraphs(new.cells[i].paragraphs.enumerated().map { ($0.offset, $0.element) }))
        }
    }

    /// 行列、线条、底色都没变，只有格子里的内容不同
    private static func isSameShell(_ new: Table, _ old: Table) -> Bool {
        var shell = new
        for i in shell.cells.indices where old.cells.indices.contains(i) { (shell.cells[i].paragraphs, shell.cells[i].formula) = (old.cells[i].paragraphs, old.cells[i].formula) }
        return shell == old
    }

    /// 只有内容不同，外壳可以沿用
    private static func isSameShape(_ a: Inline, _ b: Inline) -> Bool {
        switch (a, b) {
        case (.fill, .fill), (.fill, .blank), (.blank, .fill), (.choice, .choice): return true
        case (.accent(let x, let p), .accent(let y, let q)):
            func isLetter(_ c: [Inline]) -> Bool { c.count == 1 && c[0].run?.text.utf16.count == 1 }
            return x == y && isLetter(p) == isLetter(q)
        // 只有数字的上下标没有框，内容变了要重建
        case (.script, .script) where !a.groups.joined().contains(where: { $0 != .slot }): return true
        case (.fence(let l, let r, _), .fence(let l2, let r2, _)): return l == l2 && r == r2
        case (.boxed, .boxed): return true
        default:
            func shell(_ i: Inline) -> Inline { i.groups.indices.reduce(i) { $0.replacingGroup($1, with: []) } }
            return shell(a) == shell(b)
        }
    }

    /// 原对象的写法还能不能装下现在的内容
    private static func fits(_ inline: Inline, _ o: WsdObject, was: Inline) -> Bool {
        if o.kind == WsdKind.bigParen { return brace(inline)?.kind == brace(was)?.kind }
        // 主体写在标志或名字里，框里没有
        if hasFixedBase(o) { return inline.groups.first == was.groups.first }
        if brace(inline) != nil, case .limits = inline { return false }
        guard let new = WsdFormula.rows(inline), let old = WsdFormula.rows(o) else { return true }
        return new == old
    }

    private static func hasFixedBase(_ o: WsdObject) -> Bool {
        o.kind == WsdKind.arrow || (o.kind == WsdKind.integral || o.kind == WsdKind.function) && o.flags & 0x80 == 0
    }

    /// 上下大括号，连同另一侧的说明
    private static func brace(_ inline: Inline) -> (kind: Inline.Accent, body: [Inline], note: [Inline])? {
        switch inline {
        case .accent(let kind, let body) where kind == .overBrace || kind == .underBrace: return (kind, body, [])
        case .limits(let base, let over, let under, true) where base.count == 1:
            guard case .accent(let kind, let body) = base[0], (kind == .overBrace ? under : over) == nil else { return nil }
            return (kind == .overBrace ? over : kind == .underBrace ? under : nil).map { (kind, body, $0) }
        default: return nil
        }
    }

    /// 各行的格子，短的行补上空格子
    private static func cells(_ rows: [[Inline]]) -> [[[Inline]]] {
        let cells = rows.map { $0.split(separator: .tab, omittingEmptySubsequences: false).map(Array.init) }, columns = cells.map(\.count).max() ?? 1
        return cells.map { $0 + Array(repeating: [], count: columns - $0.count) }
    }

    /// 按 .wsd 的先后列出各个框，每个框是若干行
    private static func boxes(_ inline: Inline, like o: WsdObject) -> [[[Inline]]] {
        func lines(_ content: [Inline]) -> [[Inline]] { content.split(separator: .softBreak, omittingEmptySubsequences: false).map(Array.init) }
        if o.kind == WsdKind.bigParen, let brace = brace(inline) { return [lines(brace.body), lines(brace.note)] }
        switch inline {
        case .blank: return [[[]]]
        case .fence(_, _, let rows):
            switch WsdFormula.rows(inline) {
            case .matrix?: return cells(rows).joined().map { [$0] }
            case .fenced?: return [[[.fence(left: "", right: "", rows: rows)]]]
            case .aligned?: return rows.map { [$0.filter { $0 != .tab }] }
            default: return [rows]
            }
        case .boxed(let rows, _): return [rows]
        default: return inline.groups.dropFirst(hasFixedBase(o) ? 1 : 0).map(lines)
        }
    }

    /// 新建公式的外壳。标志和框的写法取自 EE 自己存的文件，以及用 EE 2.0.8 把 LaTeX 转成公式后存的文件，见 wsd-format.md 第 7 节。
    private static func fresh(_ inline: Inline) -> WsdObject? {
        func make(_ kind: UInt16, _ flags: UInt16, _ boxes: [UInt16], tail: [UInt8] = [], tight: Bool = false) -> WsdObject {
            var o = WsdObject(kind: kind)
            (o.marker, o.flags, o.tail) = (8, flags, tail)
            o.boxes = boxes.map { WsdBox(flags: $0, tail: tight ? [0xff, 0xff, 0, 0] : [0xff, 0xff, 0xc8, 0]) }
            return o
        }
        func ends(_ over: [Inline]?, _ under: [Inline]?, _ a: UInt16, _ b: UInt16) -> UInt16 { (over == nil ? 0 : a) | (under == nil ? 0 : b) }
        let small: UInt16 = 0x8093
        /// 函数名和求和号、积分号，上下限可以在正上下方，也可以在右边
        func big(_ symbol: String, _ over: [Inline]?, _ under: [Inline]?, stacked: Bool, hasBody: Bool) -> WsdObject? {
            let code = WsdFormula.symbols.first(where: { $0.value == symbol })?.key, name = Array(symbol.utf16)
            guard code != nil || name.count < 256 && name.allSatisfy({ $0 < 0x80 }) else { return nil }
            let limits = (over == nil ? 0 : 1) + (under == nil ? 0 : 1)
            var flags = (code ?? 0) << 12 | (stacked ? ends(over, under, 0x100, 0x200) : ends(over, under, 0x400, 0x800)) | UInt16(limits)
            if hasBody { flags = (flags | 0x80) + 1 }
            // 大号的积分号
            if let code, (1...6).contains(code) { flags |= 0x40 }
            // 函数在后面多记一个缩放比例（浮点数 1）和名字
            var o = make(code == nil ? WsdKind.function : WsdKind.integral, flags, Array(repeating: stacked ? small : 0x8094, count: limits) + (hasBody ? [0] : []),
                         tail: code == nil ? [0, 0, 0x80, 0x3f, UInt8(name.count)] + name.flatMap { [UInt8($0), 0] } : [], tight: true)
            if code == nil { o.strings = [symbol] }
            return o
        }
        switch inline {
        case .blank, .fill:
            var o = make(WsdKind.blank, 0x1e, [120], tail: [0x1e, 0])
            o.value = 0x1e
            return o
        case .fraction(_, _, let style):
            guard let style, !style.isDefault else { return make(WsdKind.fraction, 0, [0, 0]) }
            let scaleBits: UInt16 = style.scale == .small ? 0x0010 : style.scale == .compact ? 0x0020 : 0
            let flags = UInt16(style.kind.rawValue) | (style.isBarless ? 0x0004 : 0) | scaleBits
            // 子框标志：小号 0x8015，紧凑 0x0014，普通横分式 0x0010，普通斜分式 0x0000
            let boxFlag: UInt16 = switch style.scale {
            case .small: 0x8015
            case .compact: 0x0014
            case .normal: (style.kind == .beveled || style.kind == .slash) ? 0x0000 : 0x0010
            }
            return make(WsdKind.fraction, flags, [boxFlag, boxFlag])
        case .root(let index, _): return index == nil ? make(WsdKind.root, 0x301, [16]) : make(WsdKind.root, 0x302, [18, 16])
        case .script(let sup, let sub):
            let count = (sup == nil ? 0 : 1) + (sub == nil ? 0 : 1)
            return make(WsdKind.script, ends(sup, sub, 0x40, 0x80) | UInt16(count), count == 2 ? [small, small] : [sup == nil ? small : 0x13], tight: sup == nil)
        case .fence(Inline.treeMark, _, _): return make(WsdKind.classBox, 0x1011, [0], tail: [0, 0, 0, 0])
        case .fence(Inline.classMark, "", let rows) where !rows.contains { $0.contains(.tab) }: return make(WsdKind.classBox, 0x1201, [0], tail: [0, 0, 0, 0])
        case .fence(let mark, let right, let rows):
            let left = mark == Inline.classMark ? "{" : mark
            let shape = WsdFormula.rows(inline)
            if case .aligned(let count)? = shape { return make(WsdKind.matrix, 0x101 | UInt16(count << 4), Array(repeating: WsdFormula.Align.relation, count: count)) }
            if case .matrix(let count, let columns)? = shape {
                // 0x100：同一行按文字底线对齐。等号对齐的，左列靠右、右列靠左；其余居中
                let aligns: [UInt16] = inline.isAligned ? [WsdFormula.Align.right, 0] : [WsdFormula.Align.center]
                return make(WsdKind.matrix, 0x100 | UInt16(count << 4 | columns), (0..<count).flatMap { _ in (0..<columns).map { aligns[$0 % aligns.count] } })
            }
            // 高半个字节是用哪一组笔画，每种括号固定一种，用错了 EE 只画出上半截或画成别的括号
            func side(_ mark: String) -> UInt16? {
                guard !mark.isEmpty else { return 0 }
                let variants: [UInt16: UInt16] = [1: 0x10, 2: 0x20, 3: 0x20, 4: 0x40, 7: 0x20, 0xa: 0x20, 0xb: 0x20]
                for (code, pair) in WsdFormula.fences.sorted(by: { $0.key < $1.key }) where pair.0 == mark || pair.1 == mark { return code | (variants[code] ?? 0x30) | (pair.0 == mark && pair.0 != pair.1 ? 0 : 0x80) }
                return nil
            }
            guard var l = side(left), let r = side(right) else { return nil }
            // 两边一样的竖线靠位置区分
            if let pair = WsdFormula.fences[l & 0xf], pair.0 == pair.1 { l &= ~0x80 }
            return make(WsdKind.brace, l << 8 | r, [8])
        case .accent(let kind, let body):
            if body.count == 1, body[0].run?.text.utf16.count == 1, let mark = WsdFormula.letters.first(where: { $0.value == kind })?.key {
                // 单个字母上的符号，字母随后填
                var o = make(WsdKind.upper, 1, [], tail: [0, 0, UInt8(mark & 0xff), UInt8(mark >> 8)])
                o.strings = [String(decoding: [mark], as: UTF16.self)]
                return o
            }
            guard let flags = WsdFormula.accents.first(where: { $0.value == kind })?.key else { return nil }
            return make(WsdKind.vector, flags, [0x8018], tight: true)
        case .limits(let base, let over, let under, let stacked):
            if let brace = brace(inline) { return make(WsdKind.bigParen, brace.kind == .overBrace ? 1 : 2, [WsdFormula.Align.center, 0x13]) }
            if stacked, base.count == 1, let mark = base[0].run?.text, let arrow = WsdFormula.arrows.first(where: { $0.mark == mark }) {
                return make(WsdKind.arrow, arrow.flags | ends(over, under, 0x100, 0x200), Array(repeating: 0x15, count: (over == nil ? 0 : 1) + (under == nil ? 0 : 1)))
            }
            if base.count == 1 {
                if case .function(let name) = base[0], stacked { return big(name, over, under, stacked: stacked, hasBody: false) }
                if let mark = base[0].run?.text, WsdFormula.symbols.values.contains(mark) { return big(mark, over, under, stacked: stacked, hasBody: false) }
            }
            let count = 1 + (over == nil ? 0 : 1) + (under == nil ? 0 : 1)
            return make(WsdKind.script, 0x10 | ends(over, under, 0x40, 0x80) | (stacked ? 0x200 : 0) | UInt16(count), [128] + Array(repeating: small, count: count - 1))
        case .operation(let symbol, let over, let under, _, let stacked):
            return big(symbol, over, under, stacked: stacked, hasBody: true)
        case .choice:
            var o = make(WsdKind.chooseBox, 0, [], tail: [0x1e, 0, 0, 0])
            (o.value, o.strings) = (0x1e, ["", ""])
            return o
        case .option: return make(WsdKind.choice, 0x8000, [])
        case .boxed: return make(WsdKind.box, 0, [24], tail: [1, 0])
        default: return nil
        }
    }

    // MARK: 核对

    private static func plainKind(_ kind: ParagraphKind) -> ParagraphKind { kind == .options || kind == .questionTitle ? .stem : kind }

    /// 写出的文件重新打开后和原稿不一样的地方，逐条列出。
    static func differences(_ a: Document, _ b: Document, map: WsdMap = WsdMap()) -> [String] {
        var out: [String] = []
        // 整页里没有内容的单元格会多出一个空段
        func isPadding(_ p: Paragraph) -> Bool { p.content.isEmpty }
        let left = a.paragraphs, right = b.paragraphs
        guard left.count == right.count else {
            if left.filter({ !isPadding($0) }).count == right.filter({ !isPadding($0) }).count, left.count < right.count {
                return differences(a.keeping(left.filter { !isPadding($0) }), b.keeping(right.filter { !isPadding($0) }), map: map)
            }
            return ["段落数对不上（应有 \(left.count) 段，写出 \(right.count) 段）"]
        }
        let numbers = (a.numbering(), b.numbering())
        for i in left.indices {
            compare(left[i], right[i], numbers, map) { out.append("第 \(i + 1) 段：" + $0) }
            let new = figures(left[i].content), old = figures(right[i].content)
            if new.count == old.count, zip(new, old).contains(where: { !isSame(a.figures[$0], b.figures[$1]) }) { out.append("第 \(i + 1) 段：配图") }
        }
        let p = a.page, q = b.page
        if zip([p.width, p.height, p.left, p.top, p.right, p.bottom], [q.width, q.height, q.left, q.top, q.right, q.bottom]).contains(where: { abs($0 - $1) > 0.01 }) { out.append("页面设置") }
        if abs(p.gutter - q.gutter) > 0.01 { out.append("装订线") }
        if p.seal != q.seal { out.append("密封线") }
        func unnamed(_ b: PageBackdrop?) -> PageBackdrop? { var b = b?.isEmpty == false ? b : nil; b?.photo?.name = ""; return b }
        if unnamed(p.backdrop) != unnamed(q.backdrop) { out.append("页面背景") }
        if a.edition != b.edition { out.append("答案的显示和隐藏") }
        if left.map(\.play) != right.map(\.play) { out.append("本段动画") }
        // 一条动画都没有时不写列表，也就不用比
        let play = WsdPlay.summary(a.playback ?? Playback())
        if a.playback != b.playback, play.count > 1, play != WsdPlay.summary(b.playback ?? Playback()) { out.append("默认动画") }
        if a.mathLook.flags != b.mathLook.flags || a.mathLook.scales != b.mathLook.scales { out.append("公式的大小和样子") }
        if a.mathLook.faces != b.mathLook.faces { out.append("各类公式字符的字体") }
        if max(p.columns, 1) != max(q.columns, 1) || p.columns > 1 && abs(p.columnGap - q.columnGap) > 0.06 { out.append("分栏") }
        return out
    }

    private static func compare(_ a: Paragraph, _ b: Paragraph, _ numbers: ([UUID: String], [UUID: String]), _ map: WsdMap, _ report: (String) -> Void) {
        // 没有指定样子的方框写成文档里的第一种边框，读回来有了样子也算一样
        func hasPlainBox(_ content: [Inline]) -> Bool {
            content.contains { if case .boxed(_, nil) = $0 { true } else { $0.groups.contains(where: hasPlainBox) } }
        }
        let ignoresLook = hasPlainBox(a.content), x = plain(a, map, ignoresLook), y = plain(b, map, ignoresLook)
        if x != y { report("文字或公式") }
        let s = a.style, t = b.style
        func close(_ u: Double, _ v: Double) -> Bool { abs(u - v) < 0.03 }
        if plainKind(a.kind) != plainKind(b.kind) || a.question?.category != b.question?.category && a.kind == .questionTitle || a.level != b.level { report("段落类型或级别") }
        if (a.kind == .questionTitle) != (b.kind == .questionTitle) { report("试题类别") }
        if s.align != t.align || !close(s.leftIndent, t.leftIndent) || !close(s.rightIndent, t.rightIndent) || !close(s.firstLineIndent, t.firstLineIndent) || s.hangsNumber != t.hangsNumber { report("对齐或缩进") }
        if !close(s.pitch, t.pitch) || s.isCompact != t.isCompact || !close(s.minimumHeight, t.minimumHeight) || abs(s.before - t.before) > 0.3 || abs(s.after - t.after) > 0.3 { report("行距或段距") }
        if a.item != b.item || numbers.0[a.id] != numbers.1[b.id] || a.item != .none && s.numberColor ?? s.color != t.numberColor ?? t.color { report("编号") }
        if s.fill != t.fill || s.rowLine != t.rowLine || s.frame?.color != t.frame?.color || !close(s.frame?.width ?? 0, t.frame?.width ?? 0) || s.frame?.dashed ?? false || s.frame?.startsInLine != t.frame?.startsInLine || s.frame?.endsInLine != t.frame?.endsInLine || s.frame?.hasShadow != t.frame?.hasShadow || !close(s.frame?.radius ?? 0, t.frame?.radius ?? 0) || (s.fill != nil || s.frame != nil) && (!close(s.padding, t.padding) || !close(s.paddingY ?? s.padding, t.paddingY ?? t.padding)) { report("底色或边框") }
        if a.optionColumns != b.optionColumns || s.optionGap != t.optionGap { report("选项列数或间距") }
        if s.tabs.count != t.tabs.count || zip(s.tabs, t.tabs).contains(where: { $0.kind != $1.kind || $0.leader != $1.leader || abs($0.position - $1.position) > 0.01 }) { report("制表位") }
        if s.mathFont != t.mathFont { report("数学字体") }
        // 文字全都单独设过格式时，读回来会把它当成段落的样子，不能这样比
        if a.content.contains(.option), a.content.allSatisfy({ $0.run?.format.isEmpty ?? true }), s.color != t.color || s.bold != t.bold || !close(s.size, t.size) { report("选项字母的字体") }
        if a.startsPage != b.startsPage { report("另起一页") }
        if a.startsColumn != b.startsColumn && !a.startsPage { report("换栏") }
        if a.keepsNext != b.keepsNext { report("与下段同页") }
        if a.figure != nil { report("右侧配图") }
        if a.question?.answerSpace ?? 0 > 0 { report("答题空间") }
        // 表格里的段落逐个比
        let u = tables(a), v = tables(b)
        guard u.count == v.count else { return report("表格") }
        for (m, n) in zip(u, v) {
            let p = m.cells.map(\.paragraphs), q = n.cells.map(\.paragraphs)
            guard p.map(\.count) == q.map(\.count) else { report("表格"); continue }
            if !isSameGrid(m, n) { report("表格的行列、线条或底色") }
            for (c, d) in zip(p.joined(), q.joined()) { compare(c, d, numbers, map) { report("表格里的" + $0) } }
        }
    }

    private static func tables(_ p: Paragraph) -> [Table] { p.content.compactMap { if case .table(let t) = $0 { t } else { nil } } }

    /// 表格的外壳：行列、合并、线条、底色。宽度只比比例，写出时可能整体缩小过
    private static func isSameGrid(_ a: Table, _ b: Table) -> Bool {
        let wide = (max(a.widths.reduce(0, +), 1), max(b.widths.reduce(0, +), 1))
        func close(_ u: Double, _ v: Double, _ by: Double) -> Bool { abs(u - v) < by }
        func isSameLine(_ u: Table.Cell.Line?, _ v: Table.Cell.Line?) -> Bool {
            guard let u, let v else { return u == nil && v == nil }
            return u.color.uppercased() == v.color.uppercased() && close(u.width, v.width, 0.2)
        }
        return a.widths.count == b.widths.count && a.heights.count == b.heights.count && a.fillsWidth ?? false == b.fillsWidth ?? false && a.repeatsHeader ?? false == b.repeatsHeader ?? false
            && zip(a.widths, b.widths).allSatisfy { close($0 / wide.0, $1 / wide.1, 0.005) } && zip(a.heights, b.heights).allSatisfy { close($0, $1, 0.05) }
            && a.cells.count == b.cells.count && zip(a.cells, b.cells).allSatisfy { c, d in
                [c.column, c.row, c.columnEnd, c.rowEnd] == [d.column, d.row, d.columnEnd, d.rowEnd] && c.fill?.uppercased() == d.fill?.uppercased() && c.formula == d.formula && (0..<6).allSatisfy { isSameLine(c.line($0), d.line($0)) }
            }
    }

    private static func figures(_ content: [Inline]) -> [String] {
        content.flatMap { inline -> [String] in
            switch inline {
            case .figure(let name): [name]
            case .table(let table): table.cells.flatMap(\.paragraphs).flatMap { figures($0.content) }
            default: inline.groups.flatMap(figures)
            }
        }
    }

    /// 新画的配图，图形、图片、文字一个都不能少。箭头读回来是一条线加一个箭头
    private static func isSame(_ a: Figure?, _ b: Figure?) -> Bool {
        guard let a, let b else { return false }
        let count = a.shapes.reduce(0) { $0 + (WsdExport.tracks($1).isEmpty ? 0 : $1.kind == .arrow ? $1.startsWithArrow == true ? 3 : 2 : 1) }
        return (count == b.shapes.count || a.shapes.count == b.shapes.count) && a.pictures?.count ?? 0 == b.pictures?.count ?? 0 && a.texts?.count ?? 0 == b.texts?.count ?? 0
    }

    /// 去掉只在一份文件里有意义的名字后再比
    private static func plain(_ p: Paragraph, _ map: WsdMap, _ ignoresLook: Bool) -> [WsdToken] {
        func clean(_ inline: Inline) -> [Inline] {
            switch inline {
            case .table: return [.table(Table(widths: [], heights: [], cells: []))]
            case .figure: return [.figure("")]
            case .foreign(_, let title): return title.isEmpty ? [] : [.foreign("", title)]
            case .note(let note): return [.note(Note(isEnd: note.isEnd, rows: note.rows.map { [.text($0.map(\.plainText).joined(), .normal)] }))]
            // 括号里只有一个矩阵，和直接带格子的括号是一回事
            case .fence(let l, let r, let rows) where rows.count == 1 && rows[0].count == 1 && WsdFormula.rows(rows[0][0]).map { if case .matrix = $0 { true } else { false } } ?? false:
                guard case .fence(_, _, let cells) = rows[0][0] else { return [inline] }
                return clean(.fence(left: l, right: r, rows: cells))
            case .fence(let l, let r, let rows) where rows.contains(where: { $0.contains(.tab) }):
                return [.fence(left: l, right: r, rows: cells(rows).map { Array($0.map { $0.flatMap(clean) }.joined(separator: [.tab])) })]
            case .boxed(let rows, _) where ignoresLook: return [.boxed(rows.map { $0.flatMap(clean) }, nil)]
            case .function(let name):
                var upright = TextFormat()
                upright.italic = false
                return [.run(name, .math, upright)]
            default: return [inline.groups.enumerated().reduce(inline) { $0.replacingGroup($1.offset, with: $1.element.flatMap(clean)) }]
            }
        }
        return WsdToken.list(p.content.flatMap(clean), p.style).map { $0.withFonts(map.kept) }
    }
}

private extension Document {
    func keeping(_ list: [Paragraph]) -> Document {
        var copy = self
        copy.paragraphs = list
        return copy
    }
}
