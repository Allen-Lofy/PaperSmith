import CoreBase
/// 光标移动。只看文档结构，与行有关的上下移动在排版层。
public extension Document {
    func list(at caret: Caret) -> [Inline] {
        guard paragraphs.indices.contains(caret.paragraph) else { return [] }
        return paragraphs[caret.paragraph].content.list(at: caret.path) ?? []
    }

    /// 选项段的光标不能停在第一个选项字母之前。
    private func firstOffset(_ paragraph: Int) -> Int { paragraphs[paragraph].content.first == .option ? 1 : 0 }

    func start(of paragraph: Int) -> Caret { Caret(paragraph: paragraph, offset: firstOffset(paragraph)) }
    func end(of paragraph: Int) -> Caret { Caret(paragraph: paragraph, offset: paragraphs[paragraph].content.length) }

    /// 文档改动后把光标收回到有效位置。
    func clamped(_ caret: Caret) -> Caret {
        var c = caret
        c.paragraph = min(max(c.paragraph, 0), paragraphs.count - 1)
        while !c.path.isEmpty, paragraphs[c.paragraph].content.list(at: c.path) == nil {
            c.offset = c.path.removeLast().offset
        }
        c.offset = min(max(c.offset, c.path.isEmpty ? firstOffset(c.paragraph) : 0), list(at: c).editableLength)
        return c
    }

    private func enter(_ caret: Caret, unit offset: Int, slot: Int, atEnd: Bool) -> Caret {
        var c = Caret(paragraph: caret.paragraph, path: caret.path + [CaretStep(offset: offset, slot: slot)])
        if atEnd { c.offset = list(at: c).editableLength }
        return c
    }

    func moved(_ caret: Caret, forward: Bool) -> Caret {
        let list = list(at: caret)
        if forward {
            if caret.offset < list.editableLength {
                let unit = list.unit(at: caret.offset)!
                // 注文在页底，左右移动时从编号上越过去
                return unit.groups.isEmpty || unit.isNote ? caret.at(caret.offset + 1) : enter(caret, unit: caret.offset, slot: 0, atEnd: false)
            }
            if let step = caret.path.last {
                let outer = caret.leaving(after: false)
                let count = self.list(at: outer).unit(at: step.offset)?.groups.count ?? 0
                return step.slot + 1 < count ? enter(outer, unit: step.offset, slot: step.slot + 1, atEnd: false) : caret.leaving(after: true)
            }
            return caret.paragraph + 1 < paragraphs.count ? start(of: caret.paragraph + 1) : caret
        }
        if caret.offset > (caret.path.isEmpty ? firstOffset(caret.paragraph) : 0) {
            let unit = list.unit(at: caret.offset - 1)!
            return unit.groups.isEmpty || unit.isNote ? caret.at(caret.offset - 1) : enter(caret, unit: caret.offset - 1, slot: unit.groups.count - 1, atEnd: true)
        }
        if let step = caret.path.last {
            let outer = caret.leaving(after: false)
            return step.slot > 0 ? enter(outer, unit: step.offset, slot: step.slot - 1, atEnd: true) : outer
        }
        return caret.paragraph > 0 ? end(of: caret.paragraph - 1) : caret
    }

    /// 按词移动，公式结构算一个词。
    func movedByWord(_ caret: Caret, forward: Bool) -> Caret {
        let list = list(at: caret), length = list.editableLength
        guard forward ? caret.offset < length : caret.offset > (caret.path.isEmpty ? firstOffset(caret.paragraph) : 0) else {
            return moved(caret, forward: forward)
        }
        func kind(_ i: Int) -> Int {
            guard let c = list.unit(at: i)?.run?.text.first else { return -i - 10 }
            return c.isWhitespace ? 0 : c.isNumber || c.isLetter ? (c.isASCII ? 1 : 2) : 3
        }
        var i = caret.offset
        if forward {
            let first = kind(i)
            while i < length, kind(i) == first { i += 1 }
            while i < length, kind(i) == 0 { i += 1 }
        } else {
            let floor = caret.path.isEmpty ? firstOffset(caret.paragraph) : 0
            while i > floor, kind(i - 1) == 0 { i -= 1 }
            let first = i > floor ? kind(i - 1) : 0
            while i > floor, kind(i - 1) == first { i -= 1 }
        }
        return caret.at(i)
    }

    /// 短按空格或 Tab：下一个槽，没有就退一层，一次只越过一层（A01 10:11）。已在最外层时返回 nil。
    func nextSlot(from caret: Caret) -> Caret? {
        let list = list(at: caret)
        // 光标正停在没填的方框上，视为跳过它
        var i = caret.offset
        if !list.isPlaceholder, list.unit(at: i) == .slot { i += 1 }
        if !list.isPlaceholder, let unit = list.unit(at: i) {
            if unit == .slot { return caret.at(i) }
            // 模板里“式子 → 条件”之间的制表符直接越过
            if unit == .tab, list.unit(at: i + 1) == .slot { return caret.at(i + 1) }
            if let found = list.firstSlot(in: i..<(i + 1)) {
                return Caret(paragraph: caret.paragraph, path: caret.path + found.path, offset: found.offset)
            }
        }
        if i > caret.offset { return caret.at(i) }
        guard let step = caret.path.last else { return nil }
        let outer = caret.leaving(after: false)
        let count = self.list(at: outer).unit(at: step.offset)?.groups.count ?? 0
        return step.slot + 1 < count ? enter(outer, unit: step.offset, slot: step.slot + 1, atEnd: true) : caret.leaving(after: true)
    }

    func previousSlot(from caret: Caret) -> Caret? {
        guard let step = caret.path.last else { return nil }
        let outer = caret.leaving(after: false)
        return step.slot > 0 ? enter(outer, unit: step.offset, slot: step.slot - 1, atEnd: true) : outer
    }
}

/// 文字修改。都返回改完后的光标或选区，由界面层记录撤销。
public extension Document {

    // MARK: 插入

    /// 紧挨着的空方框会被新内容替换。返回新内容末尾。
    @discardableResult
    mutating func insert(_ content: [Inline], at caret: Caret) -> Caret {
        var end = caret.offset
        paragraphs[caret.paragraph].content.updateList(at: caret.path) { list in
            var lower = min(caret.offset, list.length), upper = lower
            if list.unit(at: lower) == .slot { upper += 1 } else if list.unit(at: lower - 1) == .slot { lower -= 1 }
            list = list.replacing(lower..<upper, with: content)
            end = lower + content.length
        }
        return caret.at(end)
    }

    /// 插入公式模板。selected 是原来选中的内容，放进第一个空槽。光标停在下一个空槽，没有空槽就停在末尾。
    mutating func insertTemplate(_ template: [Inline], at caret: Caret, wrapping selected: [Inline] = []) -> Caret {
        let end = insert(template, at: caret)
        let range = (end.offset - template.length)..<end.offset
        guard let slot = list(at: end).firstSlot(in: range) else { return end }
        let target = Caret(paragraph: caret.paragraph, path: caret.path + slot.path, offset: slot.offset)
        guard !selected.isEmpty else { return target }
        let filled = insert(selected, at: target)
        return nextSlot(from: filled) ?? filled
    }

    func content(in range: CaretRange) -> [Inline] {
        guard range.start.paragraph == range.end.paragraph else { return [] }
        return list(at: range.start).slice(range.start.offset..<range.end.offset)
    }

    /// 选区内的文字换成另一种类型（A01 07:43）。
    mutating func convert(_ range: CaretRange, to mode: TextMode) {
        for p in range.paragraphs {
            paragraphs[p].content.updateList(at: range.start.path) { list in
                let lower = p == range.start.paragraph ? range.start.offset : 0
                let upper = p == range.end.paragraph ? range.end.offset : list.length
                list = list.replacing(lower..<upper, with: list.slice(lower..<upper).converted(to: mode))
            }
        }
    }

    // MARK: 局部格式

    /// 选中的文字和各自所在的段落，公式里的也算。
    func runs(in range: CaretRange) -> [(format: TextFormat, style: ParagraphStyle)] {
        func collect(_ list: [Inline]) -> [TextFormat] { list.flatMap { inline in (inline.run.map { [$0.format] } ?? []) + inline.groups.flatMap(collect) } }
        let inner = range.start.path.isEmpty ? nil : innerParagraph(at: range.start).style
        return copy(range).flatMap { p in collect(p.content).map { ($0, inner ?? p.style) } }
    }

    /// 改选中文字的格式。和段落样式相同的项不写，段落样式以后改了仍跟着变。
    mutating func format(_ range: CaretRange, _ change: (inout TextFormat) -> Void) { format(range) { f, _ in change(&f) } }

    mutating func format(_ range: CaretRange, _ change: (inout TextFormat, TextMode) -> Void) {
        for p in range.paragraphs {
            let style = range.start.path.isEmpty ? paragraphs[p].style : innerParagraph(at: range.start).style
            paragraphs[p].content.updateList(at: range.start.path) { list in
                let lower = p == range.start.paragraph ? range.start.offset : 0
                let upper = p == range.end.paragraph ? range.end.offset : list.length
                list = list.replacing(lower..<upper, with: list.slice(lower..<upper).formatted { format, mode in
                    change(&format, mode)
                    format.drop(sameAs: style, mode: mode)
                })
            }
        }
    }

    /// 选区刚好是一个或几个完整的段落。
    func coversWholeParagraphs(_ range: CaretRange) -> Bool {
        range.start.path.isEmpty && range.start == start(of: range.start.paragraph) && range.end == end(of: range.end.paragraph)
    }

    /// 接着打字时用的格式：跟左边的字，行首跟右边的字；类型不同就不跟（自定规则）。
    func typingFormat(at caret: Caret, mode: TextMode) -> TextFormat {
        let list = list(at: caret)
        guard let near = (caret.offset > 0 ? list.unit(at: caret.offset - 1) : nil)?.run ?? list.unit(at: caret.offset)?.run, near.mode == mode else { return TextFormat() }
        return near.format
    }

    // MARK: 回车

    /// nil 表示这里不能换行（例如分式的分子里）。
    mutating func insertNewline(at caret: Caret) -> Caret? {
        guard caret.path.isEmpty else { return insertRow(at: caret) ?? splitCellParagraph(at: caret) }
        let i = caret.paragraph, old = paragraphs[i]
        let left = old.content.slice(0..<caret.offset), right = old.content.slice(caret.offset..<old.content.length)

        // 标题、题目的开头回车：在上面空出一段正文，原段不变（自定规则）
        if old.kind.isTitleLike, left.isEmpty, !right.isEmpty {
            paragraphs.insert(Paragraph(kind: .body, content: [], style: old.style), at: i)
            restyle(i)
            return Caret(paragraph: i + 1)
        }

        var new = old
        new.id = UUID()
        // 换页、换栏、换节和起始编号只属于原来那一段
        (new.figure, new.startsPage, new.startsColumn, new.section, new.startNumber) = (nil, false, false, nil, nil)
        new.content = right
        switch old.kind {
        case .questionTitle: new.kind = .stem; new.item = .none
        case .options where right.isEmpty: new.kind = .stem; new.optionColumns = nil
        case .options: new.content = right.first == .option ? right : [.option] + right
        case _ where old.kind.isTitleLike && right.isEmpty: new.kind = .body; new.item = .none; new.level = 0
        default: break
        }
        paragraphs[i].content = left
        paragraphs.insert(new, at: i + 1)
        // 类型不变就沿用本段外观，变了才去学习（A05 05:04、05:54）
        if new.feature != old.feature { restyle(i + 1) }
        tidyOptions(i)
        return start(of: i + 1)
    }

    /// 在最近的多行结构里加一行，外面仍是同一段（A02 01:13）。
    private mutating func insertRow(at caret: Caret) -> Caret? {
        guard let step = caret.path.last else { return nil }
        let outer = caret.leaving(after: false)
        if case .note(var note)? = list(at: outer).unit(at: step.offset) {
            let row = note.rows[step.slot], offset = min(caret.offset, row.length)
            note.rows[step.slot] = row.slice(0..<offset)
            note.rows.insert(row.slice(offset..<row.length), at: step.slot + 1)
            paragraphs[caret.paragraph].content.updateList(at: outer.path) { $0 = $0.replacing(step.offset..<(step.offset + 1), with: [.note(note)]) }
            return Caret(paragraph: caret.paragraph, path: outer.path + [CaretStep(offset: step.offset, slot: step.slot + 1)])
        }
        guard case .fence(let l, let r, var rows)? = list(at: outer).unit(at: step.offset) else { return nil }
        let row = rows[step.slot], offset = min(caret.offset, row.length)
        let tail = row.isPlaceholder ? [] : row.slice(offset..<row.length)
        let head = row.isPlaceholder ? [] : row.slice(0..<offset)
        rows[step.slot] = head.isEmpty ? [.slot] : head
        rows.insert(tail.isEmpty ? [.slot] : tail, at: step.slot + 1)
        paragraphs[caret.paragraph].content.updateList(at: outer.path) {
            $0 = $0.replacing(step.offset..<(step.offset + 1), with: [.fence(left: l, right: r, rows: rows)])
        }
        return Caret(paragraph: caret.paragraph, path: outer.path + [CaretStep(offset: step.offset, slot: step.slot + 1)])
    }

    /// 空格 + 回车：从题中任意位置开始下一题（A04 16:13）。
    mutating func nextQuestion(from paragraph: Int) -> Caret? {
        guard let range = questionRange(at: paragraph), let category = paragraphs[paragraph].question?.category else { return nil }
        var new = Paragraph(kind: .questionTitle, content: [], style: paragraphs[range.lowerBound].style)
        new.item = titleItem(category)
        new.question = QuestionRef(category: category)
        paragraphs.insert(new, at: range.upperBound + 1)
        restyle(range.upperBound + 1)
        return Caret(paragraph: range.upperBound + 1)
    }

    // MARK: 选项

    /// 题干开头或选项段里按 Tab，插入一个结构化选项（A04 19:40）。不适用时返回 nil。
    mutating func insertOption(at caret: Caret) -> Caret? {
        guard caret.path.isEmpty else { return nil }
        let p = paragraphs[caret.paragraph]
        guard p.kind == .options || (p.kind == .stem && caret.offset == 0) else { return nil }
        let end = insert([.option], at: caret)
        if p.kind == .stem {
            paragraphs[caret.paragraph].kind = .options
            restyle(caret.paragraph)
        }
        return end
    }

    /// 选项段必须以选项开头；一个选项都没有时回到题干。返回开头补了几个单位。
    @discardableResult
    private mutating func tidyOptions(_ i: Int) -> Int {
        guard paragraphs[i].kind == .options, paragraphs[i].content.first != .option else { return 0 }
        if paragraphs[i].content.contains(.option) {
            paragraphs[i].content.insert(.option, at: 0)
            return 1
        }
        paragraphs[i].kind = .stem
        paragraphs[i].optionColumns = nil
        restyle(i)
        return 0
    }

    // MARK: 删除

    @discardableResult
    mutating func delete(_ range: CaretRange) -> Caret {
        let (start, end) = (range.start, range.end)
        if start.paragraph == end.paragraph {
            paragraphs[start.paragraph].content.updateList(at: start.path) { $0 = $0.replacing(start.offset..<end.offset, with: []) }
            var caret = start
            if start.path.isEmpty { caret.offset += tidyOptions(start.paragraph) }
            return clamped(caret)
        }
        let left = paragraphs[start.paragraph].content.slice(0..<start.offset)
        let tail = paragraphs[end.paragraph].content
        // 整段删掉时，挂在段落右边的图跟着删；和下一段合并时，下一段的图留下
        if start.offset <= firstOffset(start.paragraph), left.length < paragraphs[start.paragraph].content.length { paragraphs[start.paragraph].figure = nil }
        if end.offset < tail.length, paragraphs[start.paragraph].figure == nil { paragraphs[start.paragraph].figure = paragraphs[end.paragraph].figure }
        paragraphs[start.paragraph].content = left.joined(with: tail.slice(end.offset..<tail.length))
        if end.offset == tail.length || start.offset == 0 { handOverSection(of: (start.paragraph + 1)...end.paragraph) }
        paragraphs.removeSubrange((start.paragraph + 1)...end.paragraph)
        // 选项并进普通段落后没有字母，改成制表符隔开（自定规则）
        if paragraphs[start.paragraph].kind != .options {
            paragraphs[start.paragraph].content = paragraphs[start.paragraph].content.map { $0 == .option ? .tab : $0 }
        }
        var caret = start
        caret.offset += tidyOptions(start.paragraph)
        repairQuestions()
        return clamped(caret)
    }

    /// 退格。遇到填过内容的公式先选中它，再按一次才删，避免一下删掉整个式子（自定规则）。
    /// 浮动的图看不出在文字的哪一边，光标旁边的都跳过去，免得退格时悄悄删掉（自定规则）；要删图就点中图再删。
    mutating func deleteBackward(at place: Caret) -> CaretSelection {
        let caret = skippingFloats(place, forward: false)
        if caret.offset > 0 {
            if let unit = list(at: caret).unit(at: caret.offset - 1), !unit.groups.isEmpty, !unit.isBlank {
                return CaretSelection(anchor: caret.at(caret.offset - 1), head: caret)
            }
            return CaretSelection(delete(CaretRange(caret.at(caret.offset - 1), caret)))
        }
        if let step = caret.path.last { return CaretSelection(deleteAtSlotStart(caret, step)) }

        let i = caret.paragraph
        // 编号段开头先取消编号（A03 12:47）；题号由试题结构决定，不在这里取消
        if paragraphs[i].item != .none, paragraphs[i].kind != .questionTitle {
            paragraphs[i].item = .none
            return CaretSelection(caret)
        }
        guard i > 0 else { return CaretSelection(caret) }
        // 上一段是空段：删掉空段，保留本段的类型和样式
        if paragraphs[i - 1].content.isEmpty, paragraphs[i - 1].kind != .questionTitle {
            handOverSection(of: (i - 1)...(i - 1))
            paragraphs.remove(at: i - 1)
            repairQuestions()
            return CaretSelection(Caret(paragraph: i - 1))
        }
        return CaretSelection(delete(CaretRange(end(of: i - 1), caret)))
    }

    private mutating func deleteAtSlotStart(_ caret: Caret, _ step: CaretStep) -> Caret {
        let outer = caret.leaving(after: false)
        guard let unit = list(at: outer).unit(at: step.offset) else { return caret }
        if case .table = unit { return joinCellParagraph(at: caret) ?? caret }
        // 整个结构都是空的：连同结构一起删
        if unit.isBlank { return delete(CaretRange(outer, outer.at(step.offset + 1))) }
        if case .note(var note) = unit {
            guard step.slot > 0 else { return caret }
            let above = note.rows[step.slot - 1], row = note.rows.remove(at: step.slot)
            note.rows[step.slot - 1] = above.joined(with: row)
            paragraphs[caret.paragraph].content.updateList(at: outer.path) { $0 = $0.replacing(step.offset..<(step.offset + 1), with: [.note(note)]) }
            return Caret(paragraph: caret.paragraph, path: outer.path + [CaretStep(offset: step.offset, slot: step.slot - 1)], offset: above.length)
        }
        // 多行结构：与上一行合并
        if case .fence(let l, let r, var rows) = unit, step.slot > 0 {
            let above = rows[step.slot - 1].isPlaceholder ? [] : rows[step.slot - 1]
            let row = rows.remove(at: step.slot)
            let merged = above.joined(with: row.isPlaceholder ? [] : row)
            rows[step.slot - 1] = merged.isEmpty ? [.slot] : merged
            paragraphs[caret.paragraph].content.updateList(at: outer.path) {
                $0 = $0.replacing(step.offset..<(step.offset + 1), with: [.fence(left: l, right: r, rows: rows)])
            }
            return Caret(paragraph: caret.paragraph, path: outer.path + [CaretStep(offset: step.offset, slot: step.slot - 1)], offset: above.length)
        }
        return moved(caret, forward: false)
    }

    private func skippingFloats(_ caret: Caret, forward: Bool) -> Caret {
        let list = list(at: caret)
        var out = caret
        while case .figure(let name)? = list.unit(at: forward ? out.offset : out.offset - 1), figures[name]?.offset != nil { out.offset += forward ? 1 : -1 }
        return out
    }

    /// 选区包住整段文字时，把挂在这一段的浮动图也算进去：点在段首时光标其实落在图的后面（自定规则）
    func includingFloats(_ range: CaretRange) -> CaretRange {
        guard range.start.path.isEmpty, range.end.path.isEmpty, !range.isEmpty else { return range }
        let first = skippingFloats(range.start, forward: false), last = skippingFloats(range.end, forward: true)
        let isWhole = first.offset <= firstOffset(first.paragraph) && (range.paragraphs.count > 1 || last.offset == paragraphs[last.paragraph].content.length)
        guard isWhole else { return range }
        return CaretRange(first, last.offset == paragraphs[last.paragraph].content.length ? last : range.end)
    }

    mutating func deleteForward(at place: Caret) -> CaretSelection {
        let caret = skippingFloats(place, forward: true)
        let list = list(at: caret)
        if caret.offset < list.editableLength {
            if let unit = list.unit(at: caret.offset), !unit.groups.isEmpty, !unit.isBlank {
                return CaretSelection(anchor: caret, head: caret.at(caret.offset + 1))
            }
            return CaretSelection(delete(CaretRange(caret, caret.at(caret.offset + 1))))
        }
        guard caret.path.isEmpty, caret.paragraph + 1 < paragraphs.count else { return CaretSelection(moved(caret, forward: true)) }
        return deleteBackwardMerging(caret)
    }

    private mutating func deleteBackwardMerging(_ caret: Caret) -> CaretSelection {
        let next = caret.paragraph + 1
        if paragraphs[caret.paragraph].content.isEmpty, paragraphs[caret.paragraph].kind != .questionTitle {
            handOverSection(of: caret.paragraph...caret.paragraph)
            paragraphs.remove(at: caret.paragraph)
            repairQuestions()
            return CaretSelection(start(of: caret.paragraph))
        }
        return CaretSelection(delete(CaretRange(caret, start(of: next))))
    }

    /// 合并、删除、粘贴后，保证每道题都以题目段开头：
    /// 失去题目的段落并入上一题，上面没有题时首段改作题目（自定规则）。
    private mutating func repairQuestions() {
        for i in paragraphs.indices {
            guard let ref = paragraphs[i].question, paragraphs[i].kind != .questionTitle,
                  i == 0 || paragraphs[i - 1].question?.id != ref.id else { continue }
            if i > 0, let above = paragraphs[i - 1].question {
                for j in questionRange(at: i)! {
                    paragraphs[j].question = above
                    if above.category != ref.category { restyle(j) }
                }
            } else {
                paragraphs[i].kind = .questionTitle
                paragraphs[i].item = titleItem(ref.category)
                paragraphs[i].content.removeAll { $0 == .option }
                restyle(i)
            }
        }
    }

    // MARK: 剪贴板

    func copy(_ range: CaretRange) -> [Paragraph] {
        range.paragraphs.map { i in
            var p = paragraphs[i]
            let list = i == range.start.paragraph ? self.list(at: range.start) : p.content
            let lower = i == range.start.paragraph ? range.start.offset : 0
            let upper = i == range.end.paragraph ? range.end.offset : list.length
            p.content = list.slice(lower..<upper)
            return p
        }
    }

    /// 粘贴。默认学习目标位置的样式，keepingStyle 时保留来源样式（A03 07:26、07:54）。
    mutating func paste(_ fragment: [Paragraph], at caret: Caret, keepingStyle: Bool = false, asParagraphs: Bool = false) -> Caret {
        guard let first = fragment.first, let last = fragment.last else { return caret }
        let i = caret.paragraph
        let startsOption = first.content.first == .option && paragraphs[i].content.isEmpty
        if !caret.path.isEmpty || (fragment.count == 1 && !startsOption && !asParagraphs) {
            var content = fragment.reduce([Inline]()) { $0.joined(with: $1.content) }
            if !caret.path.isEmpty || paragraphs[i].kind != .options { content.removeAll { $0 == .option } }
            return insert(content, at: caret)
        }

        let target = paragraphs[i]
        let left = target.content.slice(0..<caret.offset), right = target.content.slice(caret.offset..<target.content.length)
        var refs: [UUID: QuestionRef] = [:]
        // 从题目中间复制的段落归到目标所在的题
        if let ref = first.question, first.kind != .questionTitle, let own = target.question { refs[ref.id] = own }
        var new = fragment.map { source in
            var p = source
            p.id = UUID()
            if let ref = source.question {
                var own = refs[ref.id] ?? ref
                if refs[ref.id] == nil { own.id = UUID() }
                (p.question, refs[ref.id]) = (own, own)
            }
            if !keepingStyle { p.style = learnedStyle(for: p.feature, at: i) }
            return p
        }
        let end = Caret(paragraph: i + new.count - 1, offset: (new.count == 1 ? left.length : 0) + last.content.length)
        new[new.count - 1].content = new[new.count - 1].content.joined(with: right)
        if left.isEmpty {
            new[0].id = target.id
        } else {
            var merged = target
            merged.content = left.joined(with: new[0].content)
            new[0] = merged
        }
        paragraphs.replaceSubrange(i...i, with: new)
        for j in i..<(i + new.count) { tidyOptions(j) }
        repairQuestions()
        return clamped(end)
    }
}
