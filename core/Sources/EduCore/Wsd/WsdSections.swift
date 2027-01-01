import CoreBase
/// 分节写回 .wsd。文件里每一节是一个页面记录，栏数写在它的正文里，页码写在它用的版面里，纸张和页边距写在版面所属的母版里。
///
/// 原有的节只改变了的几处；新加的节照抄前一节的页面记录，换上自己的内容，和 EE 插入分节符的结果一样。
extension WsdExport {
    struct NewMaster { var id: UInt16, template: UInt16, margins: [Double], gaps: [Double], isMirrored: Bool, format: NewFormat }
    struct NewFormat: Equatable { var id: UInt16, template: UInt16, number: PageSection.PageNumber? }

    /// 一节对应的页面记录。isNew 时 page 是照抄的样子，加在 after 那一页后面
    struct SectionPlan { var page: Int, after: Int, isNew: Bool, range: Range<Int>, old: PageSection, new: PageSection }

    private struct Segment { var range: Range<Int>, name: String?, value: PageSection }
    private static func segments(_ d: Document) -> [Segment] {
        // 一段都不剩时没有节可分
        guard !d.paragraphs.isEmpty else { return [Segment(range: 0..<0, name: nil, value: PageSection())] }
        let starts = d.sectionStarts, ends = starts.dropFirst() + [d.paragraphs.count]
        return zip(starts, ends).map { start, end in
            let name = d.paragraphs[start].section
            return Segment(range: start..<end, name: name, value: name.flatMap { d.sections[$0] } ?? PageSection())
        }
    }

    /// 分节和打开时一样时返回 nil
    mutating func sectionPlans() -> [SectionPlan]? {
        let old = source.pageStarts.map { start -> (id: UUID, page: Int, name: String?, value: PageSection) in
            let name = source.paragraphs.first { $0.id == start.id }?.section
            return (start.id, start.page, name, name.flatMap { source.sections[$0] } ?? PageSection())
        }
        guard !old.isEmpty, !document.paragraphs.isEmpty else { return nil }
        let new = Self.segments(document)
        var out: [SectionPlan] = [], last = -1, isSame = new.count == old.count
        for (n, segment) in new.enumerated() {
            let ids = Set(document.paragraphs[segment.range].map(\.id))
            var found = old.indices.first { $0 > last && ids.contains(old[$0].id) } ?? old.indices.first { $0 > last && segment.name != nil && old[$0].name == segment.name }
            if found == nil, n == 0 { found = 0 }
            guard let k = found else {
                isSame = false
                let before = out.last!
                // 前一节是整页图形时，照抄离得最近的文字页
                guard let page = ([before.page] + old.map(\.page).sorted { abs($0 - before.page) < abs($1 - before.page) }).first(where: isPlain) else { issue("原文件里没有普通的文字页，分不了节"); return out }
                let like = old.first { $0.page == page }?.value ?? PageSection()
                out.append(.init(page: page, after: before.isNew ? before.after : before.page, isNew: true, range: segment.range, old: like, new: segment.value))
                continue
            }
            last = k
            // 第一段被删掉时，第一节仍用原来的版面
            let value = n == 0 && segment.name == nil ? old[k].value : segment.value
            if value != old[k].value { isSame = false }
            out.append(.init(page: old[k].page, after: old[k].page, isNew: false, range: segment.range, old: old[k].value, new: value))
        }
        return isSame ? nil : out
    }

    private func isPlain(_ page: Int) -> Bool {
        guard let body = source.file.pages[page].body else { return false }
        return body.columns <= 1 && body.cells.count == 1
    }

    mutating func sectionPatches(_ plans: [SectionPlan], _ flow: [(index: Int, paragraph: Paragraph)]) -> [Patch] {
        var out: [Patch] = [], added: [Int: [UInt8]] = [:], removed = Set(source.pageStarts.map(\.page))
        let wholeRoom = room
        defer { room = wholeRoom }
        for plan in plans {
            let page = source.file.pages[plan.page], part = flow.filter { plan.range.contains($0.index) }
            let margins = plan.new.margins ?? [document.page.textLeft, document.page.top, document.page.right, document.page.bottom]
            let width = document.page.width - margins[0] - margins[2], columns = plan.new.columns ?? document.page.columns, gap = plan.new.columnGap ?? document.page.columnGap
            var patches: [Patch] = []
            // 正文
            let cells = plan.isNew ? page.body!.cells.map(\.box) : source.cells.indices.filter { source.cellPages[$0] == plan.page }.map { source.cells[$0] }
            room = (width - Double(columns - 1) * gap) / Double(columns) * 72 / 25.4
            if cells.isEmpty {
                if !part.isEmpty { issue("整页图形后面接着写的文字，要先另起一节") }
            } else {
                let first = plan.isNew ? 0 : source.cellPages.firstIndex(of: plan.page)!, homes = homes(of: part.map(\.paragraph)).map { min(max($0 - first, 0), cells.count - 1) }
                for (n, cell) in cells.enumerated() {
                    let list = part.indices.filter { homes[$0] == n }.map { part[$0] }, before = source.paragraphs.filter { source.origins[$0.id]?.cell == first + n }
                    if !plan.isNew, list.map(\.paragraph) == before { continue }
                    let blank = (before.last ?? source.paragraphs.first).map { [(index: 0, paragraph: Self.emptied($0))] } ?? []
                    patches.append(Patch(range: cell.countAt..<cell.linesRange.upperBound, bytes: paragraphs(list.isEmpty ? blank : list)))
                }
            }
            // 分栏
            for cell in page.body?.cells ?? [] where page.body!.columns <= 1 {
                guard let at = cell.split, cell.columns != columns || columns > 1 && abs(Double(cell.gaps.first ?? 0) / 10 - gap) > 0.05 || columns > 1 && (plan.old.margins != plan.new.margins || plan.old.divider != plan.new.divider) else { continue }
                patches.append(Patch(range: at, bytes: split(cell, columns: columns, gap: gap, width: width * 10, divider: .some(plan.new.divider))))
            }
            room = width * 72 / 25.4
            patches += recordPatches(page, plan)
            guard plan.isNew else { out += patches; removed.remove(plan.page); continue }
            added[plan.after, default: []] += apply(patches, to: source.bytes, in: page.range)
        }
        for page in removed { out.append(Patch(range: source.file.pages[page].range, bytes: [])) }
        for (page, bytes) in added { let at = source.file.pages[page].range.upperBound; out.append(Patch(range: at..<at, bytes: bytes)) }
        let count = source.file.pages.count - removed.count + plans.filter(\.isNew).count
        if count != source.file.pages.count { out.append(Patch(range: source.file.pageCountAt..<source.file.pageCountAt + 2, bytes: [UInt8(count & 0xff), UInt8(count >> 8)])) }
        // 删掉的页里不再单独改别的
        return out.filter { patch in patch.bytes.isEmpty || !removed.contains { source.file.pages[$0].range.lowerBound < patch.range.lowerBound && patch.range.upperBound < source.file.pages[$0].range.upperBound } }
    }

    /// 页面记录开头的标志、版面、页眉页脚和起始页码
    private mutating func recordPatches(_ page: WsdPage, _ plan: SectionPlan) -> [Patch] {
        let old = plan.old, new = plan.new, version = source.file.version
        var out: [Patch] = []
        guard new.color == old.color else { issue("改过的页面底色"); return [] }
        let was = word32(page.bitsAt)
        var bits = was & ~3 | (new.startsOn == .odd ? 1 : new.startsOn == .even ? 2 : 0)
        if new.first == nil, old.first != nil { bits &= ~8 }
        if !plan.isNew, firstPages.contains(plan.page) { bits |= 8 }
        if new.even == nil, old.even != nil { bits &= ~0x10 }
        let header = running(new.header, isSame: !plan.isNew && new.header == old.header, page.headerRange, bits >> 6 & 7)
        let footer = running(new.footer, isSame: !plan.isNew && new.footer == old.footer, page.footerRange, bits >> 9 & 7)
        bits = bits & ~(7 << 6 | 7 << 9) | header.bits << 6 | footer.bits << 9
        // 新的一节不带名称、分组和画在页面上的图形，和 EE 一样
        let turn = turnBytes(page, new)
        bits = bits & ~4 | (turn == nil ? 0 : 4)
        if turn != page.turn { out.append(Patch(range: page.bitsAt + 4..<page.formatAt, bytes: turn ?? [])) }
        func patch(_ range: Range<Int>, _ write: (inout WsdWriter) -> Void) {
            var w = WsdWriter(version: version)
            write(&w)
            if w.bytes != Array(source.bytes[range]) { out.append(Patch(range: range, bytes: w.bytes)) }
        }
        patch(page.bitsAt..<page.bitsAt + 4) { $0.u32(bits) }
        let format = self.format(page.format, plan)
        patch(page.formatAt..<page.formatAt + 2) { $0.u16(format) }
        if plan.isNew {
            patch(page.formatAt + 4..<page.nameAt) { $0.u32(0) }
            patch(page.nameAt..<page.partsRange.lowerBound) { $0.u8(0) }
            if page.canvases.contains(where: { !$0.shapes.isEmpty }) { patch(page.canvasRange) { WsdBlank.canvas(&$0) } }
        }
        patch(page.partsRange) { $0.raw([(header.bytes.isEmpty ? 0 : 1) | (footer.bytes.isEmpty ? 0 : 2)] + header.bytes + footer.bytes) }
        patch(page.startAt..<page.startAt + 2) { $0.u16(UInt16(clamping: new.startNumber ?? 0)) }
        return out
    }

    private func word32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(source.bytes[at + $1]) << UInt32($1 * 8) } }

    /// 页眉或页脚：低位是首页不显示，后两位 0 接着前一节、1 不显示、2 自定义
    private mutating func running(_ running: PageSection.Running?, isSame: Bool, _ range: Range<Int>, _ bits: UInt32) -> (bits: UInt32, bytes: [UInt8]) {
        if isSame { return (bits, Array(source.bytes[range])) }
        guard let running else { return (0, []) }
        guard running.every != nil || running.first != nil || running.even != nil else { return (2, []) }
        // 首页留空就用标志，不另写一张空表
        let isHidden = running.hidesFirst
        var parts: UInt8 = 0, bytes: [UInt8] = []
        for (n, item) in [(running.every, UInt16(0x180)), (running.even, 0x380), (isHidden ? nil : running.first, 0x380)].enumerated() {
            guard var table = item.0 else { continue }
            for c in table.cells.indices { for p in table.cells[c].paragraphs.indices { table.cells[c].paragraphs[p].content = table.cells[c].paragraphs[p].content.flatMap(Self.tokens) } }
            parts |= 1 << UInt8(n)
            bytes += runningTable(table, kind: item.1)
        }
        return (4 | (isHidden ? 1 : 0), [parts] + bytes)
    }

    /// 文字里的 {页码}、{总页数} 换成会自动变的对象
    private static func tokens(_ inline: Inline) -> [Inline] {
        guard let (text, mode, format) = inline.run else { return [inline] }
        let hits: [(String, Range<String.Index>)] = WsdImport.autoTokens.values.compactMap { token in text.firstRange(of: token).map { (token, $0) } }
        guard let hit = hits.min(by: { $0.1.lowerBound < $1.1.lowerBound }) else { return [inline] }
        let before = String(text[..<hit.1.lowerBound]), after = String(text[hit.1.upperBound...])
        return (before.isEmpty ? [] : [.run(before, mode, format)]) + [.foreign(hit.0, hit.0)] + (after.isEmpty ? [] : tokens(.run(after, mode, format)))
    }

    // MARK: 母版和版面

    /// 这一节用哪个版面，没有合适的就新加
    private mutating func format(_ id: UInt16, _ plan: SectionPlan) -> UInt16 {
        let old = plan.old, new = plan.new, page = document.page, whole = [page.textLeft, page.top, page.right, page.bottom]
        let gaps = new.runningGaps ?? PageSection.defaultGaps, isMoved = (new.margins ?? whole) != (old.margins ?? whole) || gaps != old.runningGaps ?? PageSection.defaultGaps, isTurned = (new.isMirrored == true) != (old.isMirrored == true)
        guard isMoved || isTurned || new.number != old.number else { return id }
        guard let template = source.file.styles.formats[id], source.file.styles.masters[template.master]?.layoutAt != nil else { issue("这一节的页边距或页码"); return id }
        func next(_ used: some Collection<UInt16>, _ more: [UInt16]) -> UInt16 { (Array(used) + more).max()! + 1 }
        let wanted = NewFormat(id: next(source.file.styles.formats.keys, newFormats.map(\.id) + newMasters.map(\.format.id)), template: id, number: new.number)
        if isMoved || isTurned {
            let margins = new.margins ?? whole, isMirrored = new.isMirrored == true
            if let known = newMasters.first(where: { $0.template == template.master && $0.margins == margins && $0.gaps == gaps && $0.isMirrored == isMirrored && $0.format.template == id && $0.format.number == new.number }) { return known.format.id }
            newMasters.append(.init(id: next(source.file.styles.masters.keys, newMasters.map(\.id)), template: template.master, margins: margins, gaps: gaps, isMirrored: isMirrored, format: wanted))
        } else {
            if let known = newFormats.first(where: { $0.template == id && $0.number == new.number }) { return known.id }
            newFormats.append(wanted)
        }
        return wanted.id
    }

    /// 把新加的母版和版面写进样式表。patches 是已有的改动，母版照抄时要带上
    mutating func masterPatches(after patches: [Patch]) -> [Patch] {
        guard !newMasters.isEmpty || !newFormats.isEmpty else { return patches }
        let styles = source.file.styles
        guard let slot = styles.slots["母版"], let last = slot.last else { issue("原文件没有母版"); return patches }
        var out = patches
        func words(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
        for (id, list) in Dictionary(grouping: newFormats, by: { styles.formats[$0.template]!.master }) {
            let home = styles.masters[id]!, count = styles.formats.values.filter { $0.master == id }.count
            out.append(Patch(range: home.formatsAt..<home.formatsAt + 2, bytes: words(count + list.count)))
            let bytes = list.flatMap { words(Int($0.id)) + format($0) }
            // 最后一个母版的末尾也是新母版的位置，合成一处才不会颠倒
            if home.formatsEnd == slot.end { out.append(Patch(range: slot.end..<slot.end, bytes: bytes + newMasters.flatMap { master($0, patches) })) } else { out.append(Patch(range: home.formatsEnd..<home.formatsEnd, bytes: bytes)) }
        }
        if !newMasters.isEmpty {
            if !out.contains(where: { $0.range == slot.end..<slot.end }) { out.append(Patch(range: slot.end..<slot.end, bytes: newMasters.flatMap { master($0, patches) })) }
            out.append(Patch(range: slot.count..<slot.count + 2, bytes: words(styles.masters.count + newMasters.count)))
            out.append(Patch(range: last..<last + 2, bytes: words(Int(newMasters.last!.id))))
        }
        let highest = (newFormats.map(\.id) + newMasters.map(\.format.id)).max()!
        if let at = styles.formatLimitAt { out.append(Patch(range: at..<at + 2, bytes: words(Int(highest)))) }
        return out
    }

    private mutating func master(_ new: NewMaster, _ patches: [Patch]) -> [UInt8] {
        let old = source.file.styles.masters[new.template]!, page = document.page, numbers = old.range.lowerBound + 2..<old.range.lowerBound + 30, layout = old.layoutAt!
        var mine = patches.filter { old.range.lowerBound <= $0.range.lowerBound && $0.range.upperBound <= old.range.upperBound && !$0.range.overlaps(numbers) }
        let gutter = document.page.gutter == source.page.gutter ? Double(old.gutter) / 400 : document.page.gutter
        var w = WsdWriter(version: source.file.version)
        for mm in [page.width, page.height, new.margins[0] - gutter, new.margins[1], new.margins[2], new.margins[3]] { w.i32(Int((mm * 400).rounded())) }
        for mm in new.gaps { w.u16(UInt16(clamping: Int((mm * 400).rounded()))) }
        mine.append(Patch(range: numbers, bytes: w.bytes))
        w = WsdWriter(version: source.file.version)
        w.u32(old.layout & ~(7 << 3) | (new.isMirrored ? 1 << 3 : 0))
        mine.append(Patch(range: layout..<layout + 4, bytes: w.bytes))
        return [UInt8(new.id & 0xff), UInt8(new.id >> 8)] + apply(mine, to: source.bytes, in: old.range) + [1, 0, UInt8(new.format.id & 0xff), UInt8(new.format.id >> 8)] + format(new.format)
    }

    private mutating func format(_ new: NewFormat) -> [UInt8] {
        let old = source.file.styles.formats[new.template]!
        var w = WsdWriter(version: source.file.version)
        let words = old.pageNumber?.words ?? [0x27, 0, 50, 50]
        if let number = new.number {
            let sides: [PageSection.PageNumber.Side] = [.left, .center, .right, .inner, .outer], numerals = WsdImport.numerals.filter { $0.value == number.numerals ?? .arabic }.keys.min() ?? 0
            w.u16((number.hidesFirst ? 0 : 2) | (number.isTop ? 0 : 4) | UInt16(sides.firstIndex(of: number.side) ?? 1) << 5 | numerals << 8)
            var style = ParagraphStyle()
            style.size = number.size
            if let color = number.color { style.color = color }
            w.u16(font(0x4e00, WsdLook(0x4e00, .normal, style, TextFormat()), base: old.pageNumber.map { $0.words[1] } ?? base(.normal, near: [])))
            for mm in [number.gap, number.inset] { w.u16(UInt16(clamping: Int((mm * 10).rounded()))) }
            w.string(number.text.swapping("{页码}", for: "#n").swapping("{总页数}", for: "#c"))
        } else {
            w.u16(words[0] | 1)
            words.dropFirst().forEach { w.u16($0) }
            w.string(old.pageNumber?.text ?? "·#n·")
        }
        return apply([Patch(range: old.numberRange, bytes: w.bytes)], to: source.bytes, in: old.range)
    }

    // MARK: 核对

    /// 写出再读回来，各节的设置有没有不同
    static func sectionDifferences(_ a: Document, _ b: Document) -> [String] {
        let left = segments(a), right = segments(b)
        guard left.count == right.count else { return ["分节（应有 \(left.count) 节，写出 \(right.count) 节）"] }
        func close(_ u: [Double], _ v: [Double], _ by: Double) -> Bool { u.count == v.count && zip(u, v).allSatisfy { abs($0 - $1) < by } }
        func margins(_ s: PageSection, _ p: PageSetup) -> [Double] { s.margins ?? [p.textLeft, p.top, p.right, p.bottom] }
        func text(_ r: PageSection.Running?, _ isFirst: Bool) -> [String]? {
            guard let r else { return isFirst ? [] : nil }
            if let t = PageSection.RunningText(r) { return t == .init() ? [] : [t.text, t.first ?? "–", t.even ?? "–", t.side.rawValue, t.hasRule ? "线" : ""] }
            return [r.every, r.first, r.even].map { ($0?.cells ?? []).flatMap(\.paragraphs).map(\.plainText).joined(separator: "|") }
        }
        var out: [String] = []
        for (n, (x, y)) in zip(left, right).enumerated() {
            // 第一段删掉时名字跟着没了，写出时仍用原来的
            if n == 0, x.name == nil, y.name != nil { continue }
            let s = x.value, t = y.value, place = "第 \(n + 1) 节："
            let columns = (s.columns ?? a.page.columns, t.columns ?? b.page.columns)
            if columns.0 != columns.1 || columns.0 > 1 && abs((s.columnGap ?? a.page.columnGap) - (t.columnGap ?? b.page.columnGap)) > 0.06 { out.append(place + "分栏") }
            if columns.0 > 1, (s.divider == nil) != (t.divider == nil) || s.divider?.kind != t.divider?.kind || s.divider?.color.uppercased() != t.divider?.color.uppercased() { out.append(place + "栏间的线") }
            let edges = (margins(s, a.page), margins(t, b.page))
            if !close(edges.0, edges.1, 0.01) { out.append(place + "页边距") }
            if !close(s.runningGaps ?? PageSection.defaultGaps, t.runningGaps ?? PageSection.defaultGaps, 0.01) { out.append(place + "页眉页脚的距离") }
            if (s.isMirrored == true) != (t.isMirrored == true) { out.append(place + "左右页边距对调") }
            if s.startNumber != t.startNumber || s.startsOn != t.startsOn { out.append(place + "起始页码") }
            switch (s.number, t.number) {
            case (nil, nil): break
            case (let u?, let v?): if (u.text, u.side, u.isTop, u.hidesFirst) != (v.text, v.side, v.isTop, v.hidesFirst) || !close([u.gap, u.inset], [v.gap, v.inset], 0.06) || abs(u.size - v.size) > 0.3 { out.append(place + "页码") }
            default: out.append(place + "页码")
            }
            func turn(_ s: PageSection, _ d: Document) -> [UInt8]? { (s.turn ?? d.playback?.turn).flatMap { $0.effect.isEmpty && $0.wait == nil ? nil : $0.wsd } }
            if turn(s, a) != turn(t, b) { out.append(place + "换页效果") }
            if text(s.header, n == 0) != text(t.header, n == 0) { out.append(place + "页眉") }
            if text(s.footer, n == 0) != text(t.footer, n == 0) { out.append(place + "页脚") }
            // 首页、偶数页的背景和平常的一样时，有没有单独一份看不出区别
            func backdrops(_ s: PageSection) -> [Int] { [s.every, s.first ?? s.every, s.even ?? s.every].map(\.count) }
            if backdrops(s) != backdrops(t) { out.append(place + "背景") }
        }
        return out
    }
}

extension Document {
    /// .wsd 没有整份文档共用的页眉页脚文字，写进各节里。{卷名} 换成现在的名称
    mutating func settleRunning() {
        guard !paragraphs.isEmpty else { return }
        let texts = (page.header, page.footer)
        let isShared = sections.values.contains { $0.header?.usesDocument == true || $0.footer?.usesDocument == true }
        if !texts.0.isEmpty || !texts.1.isEmpty || isShared {
            for (n, i) in sectionStarts.enumerated() {
                changeSection(at: i) { s in
                    for (path, text, isHeader) in [(\PageSection.header, texts.0, true), (\.footer, texts.1, false)] {
                        guard s[keyPath: path]?.usesDocument == true || n == 0 && s[keyPath: path] == nil else { continue }
                        s[keyPath: path] = text.isEmpty ? .init() : PageSection.RunningText(text).running(isHeader: isHeader)
                    }
                }
            }
            (page.header, page.footer) = ("", "")
        }
        for (key, old) in sections {
            var new = old
            (new.header, new.footer) = (old.header.map(naming), old.footer.map(naming))
            if new != old { sections[key] = new }
        }
    }

    private func naming(_ running: PageSection.Running) -> PageSection.Running {
        func change(_ table: Table) -> Table {
            var table = table
            for c in table.cells.indices {
                table.cells[c].paragraphs = table.cells[c].paragraphs.map { p in
                    var p = p
                    p.content = p.content.map { $0.mapText { $0.swapping("{卷名}", for: name) } }
                    return p
                }
            }
            return table
        }
        var out = PageSection.Running(every: running.every.map(change), first: running.first.map(change), even: running.even.map(change))
        out.usesDocument = running.usesDocument
        return out
    }
}
