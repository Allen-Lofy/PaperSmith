import CoreBase
import EduCore
import EduLayout

// 出卷用的窗口，以及制表位、表格公式

/// 批量加答题框
final class AnswerBoxesSheet: Sheet {
    private var boxes = Document.AnswerBoxes(), onlySelected: Bool?
    override func build(_ form: Form, _ e: Editor) {
        guard let rules = Settings.shared.recognize else { return }
        let picked = e.selectedQuestions, isPart = onlySelected ?? (picked != nil), ids = isPart ? picked : nil
        var copy = e.document
        let count = copy.addAnswerBoxes(boxes, to: ids, rules: rules)
        (form.title, form.width) = ("批量加答题框", 420)
        form.group("加哪些") {
            form.toggle("有选项的题加选择框", boxes.choices) { self.boxes.choices = $0 }
            form.toggle("手打的横线换成填空框", boxes.blanks) { self.boxes.blanks = $0 }
            form.toggle("其余只有一段题目的题加判断框", boxes.judges) { self.boxes.judges = $0 }
            form.caption("题目里手打的空括号会直接换掉，没有括号时加在题目最后。已经有答题框的题不重复加。")
        }
        form.group("范围") {
            form.choice("", [(false, "全部试题"), (true, "选中的 \(picked?.count ?? 0) 道题")], isPart, isInline: true, isEnabled: picked != nil) { self.onlySelected = $0 }
            form.label(count > 0 ? "会改动 \(count) 道题" : "没有需要加的题")
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("加上", isEnabled: count > 0, isMain: true) {
            e.sheet = nil
            e.change { document, _ in _ = document.addAnswerBoxes(self.boxes, to: ids, rules: rules) }
            e.say("给 \(count) 道题加了答题框")
        }])
    }
}

/// 插入答案和解析
final class AnswerSheetSheet: Sheet {
    private var sheet = Document.AnswerSheet(), atCaret = false, hidesInBody = true
    override func build(_ form: Form, _ e: Editor) {
        let document = e.document, isUpdate = document.answerSheetRange != nil
        let count = Set(document.answerParagraphs(sheet.content).filter { $0.item == .label }.map(\.id)).count
        let last = atCaret ? max(e.selection.lowerBound - 1, 0) : document.paragraphs.count - 1
        let changesColumns = sheet.columns != document.section(at: last)?.columns ?? document.page.columns
        (form.title, form.width) = (isUpdate ? "更新答案和解析" : "插入答案和解析", 440)
        form.group("内容") { form.choice("", Document.AnswerSheet.Content.allCases.map { ($0, $0.title) }, sheet.content, isInline: true) { self.sheet.content = $0 } }
        if isUpdate {
            form.group("") { form.caption("文档里已经有一处答案，会在原处按现在的题目和题号重新生成，位置、分栏和字体照旧。手工改过的答案文字会被换掉。") }
        } else {
            form.group("放在哪里") {
                form.choice("位置", [(false, "文档末尾"), (true, "光标所在的题前面")], atCaret) { self.atCaret = $0 }
                form.text("标题", sheet.heading, prompt: "不要标题") { self.sheet.heading = $0 }
                form.choice("栏数", (1...4).map { ($0, $0 == 1 ? "不分栏" : "\($0) 栏") }, sheet.columns) { self.sheet.columns = $0 }
                form.choice("始于", Document.AnswerSheet.Start.allCases.map { ($0, $0.title) }, sheet.start, isEnabled: !changesColumns) { self.sheet.start = $0 }
                if changesColumns { form.caption("栏数和正文不同，会另起一节，从新的一页开始。前面的版面不变。") }
            }
        }
        form.group("输出") {
            form.toggle("输出时隐藏题目后面的答案和解析", hidesInBody) { self.hidesInBody = $0 }
            form.label(count > 0 ? "共 \(count) 道题有\(sheet.content.title)" : "没有找到\(sheet.content.title)")
        }
        form.footer([.init("取消") { e.sheet = nil }, .init(isUpdate ? "更新" : "插入", isEnabled: count > 0, isMain: true) {
            e.sheet = nil
            var place: ClosedRange<Int>?
            e.edit { document, selection in
                place = document.insertAnswerSheet(self.sheet, at: self.atCaret ? selection.range.paragraphs.lowerBound : nil)
                if place != nil, self.hidesInBody { (document.edition.answers, document.edition.analysis) = (.hidden, .hidden) }
                return place.map { CaretSelection(document.start(of: $0.lowerBound)) } ?? selection
            }
            guard let place else { return e.say("没有找到\(self.sheet.content.title)") }
            e.say(isUpdate ? "已按现在的题号更新答案" : "已插入 \(place.count) 段")
        }])
    }
}

/// 单独隐藏了的几种段落
final class HiddenKindsSheet: Sheet {
    override func build(_ form: Form, _ e: Editor) {
        let kinds = e.document.edition.kinds.sorted { ($0.category?.rawValue ?? 0, $0.title) < ($1.category?.rawValue ?? 0, $1.title) }
        (form.title, form.width) = ("隐藏的段落", 380)
        form.group("") {
            if kinds.isEmpty { form.caption("没有单独隐藏的段落。点“隐藏类似段落”，可以隐藏和光标所在段落同类的全部段落。") }
            for kind in kinds {
                form.card(kind.title, detail: "\(e.document.paragraphs.filter { Edition.Kind($0) == kind }.count) 段", buttons: [.init("恢复显示") { e.show { $0.kinds.remove(kind) } }])
            }
        }
        form.footer([.init("全部恢复", isEnabled: !kinds.isEmpty) { e.show { $0.kinds = [] } }, .init("完成", isMain: true) { e.sheet = nil }])
    }
}

/// 拼版打印
final class ImpositionSheet: Sheet {
    private var setup: Imposition, layout: DocumentLayout
    init(_ e: Editor) { (setup, layout) = (Settings.shared.impositions.first ?? Imposition(name: "A4", width: 210, height: 297), e.outputLayout) }

    override func build(_ form: Form, _ e: Editor) {
        let sides = setup.sides(pages: layout.pages.count), setup = setup, layout = layout, isDouble = setup.isDuplex || setup.order == .booklet
        (form.title, form.width, form.height) = ("拼版打印", 920, 620)
        form.note = "\(e.document.edition.title)，正文 \(layout.pages.count) 页，印 \(sides.count) 面"
        form.pages = .init(count: sides.count, width: setup.paper.width, height: setup.paper.height, captions: sides.enumerated().map { side, pages in
            (isDouble ? "第 \(side / 2 + 1) 张\(side % 2 == 0 ? "正面" : "背面")" : "第 \(side + 1) 张") + "：" + pages.map { $0.map { "第 \($0 + 1) 页" } ?? "空" }.joined(separator: "、")
        })
        form.drawPage = { setup.draw(side: $0, of: layout, in: $1) }
        func set<T>(_ path: WritableKeyPath<Imposition, T>) -> (T) -> Void { { self.setup[keyPath: path] = $0 } }
        func whole(_ title: String, _ path: WritableKeyPath<Imposition, Int>) { form.number(title, Double(setup[keyPath: path]), step: 1, 1...8) { self.setup[keyPath: path] = max(Int($0), 1) } }
        form.group("方案") {
            form.choice("", Settings.shared.impositions.map { ($0.name, $0.name) }, setup.name) { name in if let new = Settings.shared.impositions.first(where: { $0.name == name }) { self.setup = new } }
        }
        form.group("打印纸") {
            e.paperFields(form, width: setup.width, height: setup.height) { _, width, height in (self.setup.width, self.setup.height) = (width, height) }
            form.number("四周留边", setup.margin, unit: "毫米", step: 1, 0...50, set(\.margin))
        }
        form.group("排列") {
            form.choice("页序", Imposition.Order.allCases.map { ($0, $0.title) }, setup.order, set(\.order))
            if setup.order == .booklet { form.caption("双面打印，选“短边翻转”，叠好后从中间对折装订。") } else {
                whole("行", \.rows)
                whole("列", \.columns)
                form.number("装订区", setup.gutter, unit: "毫米", step: 1, 0...60, set(\.gutter))
                form.toggle("双面打印，背面装订区换边", setup.isDuplex, set(\.isDuplex))
            }
            form.number("页间距", setup.gap, unit: "毫米", step: 1, 0...50, set(\.gap))
            form.choice("对齐", Imposition.Align.allCases.map { ($0, $0.title) }, setup.align, set(\.align))
            form.toggle("地方大时放大页面", setup.enlarges, set(\.enlarges))
            form.toggle("画出每页的边线", setup.showsEdges, set(\.showsEdges))
            form.caption("页面按 \(Int((setup.scale(page: layout.pageSize) * 100).rounded()))% 打印。只影响打印，正文的分页不变。")
        }
        form.footer([.init("取消") { e.sheet = nil }])
        form.footer(form.system("存为 PDF…", command: "sheet.pdf"))
        form.footer(form.system("打印…", command: "sheet.print", isMain: true))
    }
}

/// 制表位（EE-05-19）。改动直接作用于选中的段落，可以撤销
final class TabStopsSheet: Sheet {
    override func build(_ form: Form, _ e: Editor) {
        let tabs = e.paragraph.style.tabs
        (form.title, form.note, form.width) = ("制表位", "默认间距 \(Form.text(TabStop.step / 10)) 厘米", 400)
        if tabs.isEmpty { form.group("") { form.caption("还没有制表位。点“添加”，或直接点横标尺。") } }
        for stop in tabs {
            func set<T>(_ path: WritableKeyPath<TabStop, T>) -> (T) -> Void { { new in var next = stop; next[keyPath: path] = new; e.replaceTab(stop, with: next) } }
            form.group("第 \(tabs.firstIndex(of: stop)! + 1) 个") {
                form.number("位置", stop.position / 10, unit: "厘米", step: 0.25, 0.05...100) { set(\.position)($0 * 10) }
                form.choice("对齐方式", TabStop.Kind.allCases.map { ($0, $0.title) }, stop.kind, set(\.kind))
                form.choice("前导线", TabStop.Leader.allCases.map { ($0, $0 == .none ? "无前导线" : $0.title) }, stop.leader, set(\.leader))
                form.buttons([.init("删除这个") { e.changeTabs { $0.removeAll { $0 == stop } } }])
            }
        }
        form.footer([.init("全部清除", isEnabled: !tabs.isEmpty) { e.changeTabs { $0 = [] } }, .init("添加") { e.addTab(TabStop((tabs.last?.position ?? 0) + 20, e.tabKind)) }, .init("完成", isMain: true) { e.sheet = nil }])
    }
}

extension Editor {
    // MARK: 制表位。标尺和窗口都走这里，选中几段就一起改几段（B01 00:44）

    func changeTabs(merging key: String? = nil, _ body: (inout [TabStop]) -> Void) {
        change(merging: key) { document, range in
            for i in range {
                body(&document.paragraphs[i].style.tabs)
                document.paragraphs[i].style.tabs.sort { $0.position < $1.position }
            }
        }
    }
    func addTab(_ stop: TabStop) { changeTabs { $0.removeAll { abs($0.position - stop.position) < 0.01 }; $0.append(stop) } }
    /// 连续的移动并成一次撤销；选中的各段里位置和类型都相同的一起走
    func replaceTab(_ stop: TabStop, with new: TabStop, merging key: String? = nil) {
        changeTabs(merging: key) { tabs in if let i = tabs.firstIndex(of: stop) { tabs[i] = new } }
    }

    /// 选中了几道题就只处理这几道，否则处理全部
    var selectedQuestions: Set<UUID>? {
        guard selection.count > 1 else { return nil }
        let ids = Set(document.paragraphs[selection].compactMap { $0.question?.id })
        return ids.isEmpty ? nil : ids
    }
}

/// 表格公式。上面是表格的样子，点格子把地址填进公式
final class FormulaSheet: Sheet {
    private var text: String, digits: Int
    init(_ e: Editor) {
        let old = e.formulaTarget.flatMap { $0.table.cells[$0.cells[0]].formula }
        (text, digits) = (old?.text ?? "", old?.digits ?? Settings.shared.calculate.tableDigits)
    }
    override func build(_ form: Form, _ e: Editor) {
        guard let (table, cells) = e.formulaTarget, let first = cells.first else { return }
        let settings = Settings.shared.calculate
        (form.title, form.width) = ("表格公式", 540)
        form.note = "填在 \(table.address(of: first))" + (cells.count > 1 ? " 等 \(cells.count) 格" : "")
        form.group("") {
            // 第一行、第一列写行号和列名，点它们没有反应
            let names = table.widths.indices.map { Form.Cell(title: Table.columnName($0), row: 0, column: $0 + 1, rows: 1, columns: 1, isPicked: false) }
                + table.heights.indices.map { Form.Cell(title: "\($0 + 1)", row: $0 + 1, column: 0, rows: 1, columns: 1, isPicked: false) }
            form.cells(table.cells.enumerated().map { i, c in
                Form.Cell(title: c.paragraphs.map(\.plainText).joined(separator: " "), row: c.row + 1, column: c.column + 1, rows: c.rowEnd - c.row, columns: c.columnEnd - c.column, isPicked: cells.contains(i))
            } + names) { if table.cells.indices.contains($0) { self.text += table.address(of: $0) } }
        }
        form.group("公式") {
            form.text("=", text, prompt: "例如 SUM(B2:D2)") { self.text = $0 }
            form.buttons(settings.quick.map { item in .init(item.title) { self.text = item.text.swapping("{}", for: "LEFT") } } + settings.examples.map { item in .init(item.title, help: item.text) { self.text = item.text } })
            form.number("最多几位小数", Double(digits), step: 1, 0...8) { self.digits = Int($0) }
        }
        var isRight = false
        form.group("结果") {
            if text.trimmed().isEmpty { form.caption("LEFT、ABOVE 是左边、上面的数，遇到文字停下。选了几格时地址依次挪动，不想动的前面加 $。") } else {
                do { form.label(try table.value(of: text, in: first).decimal(digits: digits)); isRight = true } catch { form.notice((error as? LocalizedError)?.errorDescription ?? "公式不对") }
            }
        }
        form.footer([.init("去掉公式", isEnabled: cells.contains { table.cells[$0].formula != nil }) { e.setFormula(nil, digits: self.digits); e.sheet = nil }, .init("取消") { e.sheet = nil },
                     .init("确定", isEnabled: isRight, isMain: true) { e.setFormula(self.text, digits: self.digits); e.sheet = nil }])
    }
}
