import CoreBase
import EduCore
import EduLayout

/// 右侧栏的“整卷”和“模板”
extension Editor {
    private func setPage<T>(_ key: String?, _ path: WritableKeyPath<PageSetup, T>) -> (T) -> Void { { new in self.change(merging: key.map { "页面.\($0)" }) { document, _ in document.page[keyPath: path] = new } } }

    func documentForm(_ form: Form) {
        let page = document.page, edition = document.edition
        func number(_ title: String, _ path: WritableKeyPath<PageSetup, Double>, _ upper: Double) { form.number(title, page[keyPath: path], unit: "毫米", step: 1, 0...upper, setPage(title, path)) }

        form.group("输出") {
            for (title, path) in [("答案", \Edition.answers), ("解析", \.analysis), ("留白", \.space)] {
                form.choice(title, Edition.Part.allCases.map { ($0, $0.title) }, edition[keyPath: path]) { new in self.show { $0[keyPath: path] = new } }
            }
            if !edition.kinds.isEmpty { form.buttons([.init("另外隐藏了 \(edition.kinds.count) 种段落…") { self.sheet = HiddenKindsSheet() }]) }
            form.caption("现在是\(edition.title)。隐藏只影响输出，编辑时仍能看到，原稿不会改动。")
        }
        form.group("纸张") {
            paperFields(form, width: page.width, height: page.height) { name, width, height in
                self.change { document, _ in (document.page.name, document.page.width, document.page.height) = ("\(name) \(width > height ? "横向" : "纵向")", width, height) }
            }
        }
        form.group("页边距") {
            number("上", \.top, 100); number("下", \.bottom, 100); number("左", \.left, 80); number("右", \.right, 80); number("装订线", \.gutter, 60)
            form.caption("装订线是左边另外多留的宽度，单双页对称时双页留在右边。")
        }
        form.group("密封线") {
            form.toggle("左边画密封线", page.seal != nil) { on in self.change { document, _ in document.page.seal = on ? PageSeal() : nil } }
            if let seal = page.seal {
                func change(_ body: @escaping (inout PageSeal) -> Void) { self.change(merging: "密封线") { document, _ in if document.page.seal != nil { body(&document.page.seal!) } } }
                form.text("填写项", seal.fields.joined(separator: " "), prompt: "用空格隔开") { new in change { $0.fields = new.split(omittingEmptySubsequences: false) { " 　、，,".contains($0) }.map(String.init) } }
                form.text("提示", seal.note, prompt: "不写") { new in change { $0.note = new } }
                form.toggle("每页都有", seal.everyPage) { new in change { $0.everyPage = new } }
                if page.textLeft < 24 { form.caption("左边只有 \(Form.text(page.textLeft)) 毫米，放不宽松，可以加一点装订线。") }
            }
        }
        form.group("分栏") {
            form.choice("栏数", (1...4).map { ($0, $0 == 1 ? "不分栏" : "\($0) 栏") }, page.columns, setPage(nil, \.columns))
            if page.columns > 1 { number("栏距", \.columnGap, 60) }
        }
        form.group("分页") {
            form.toggle("短题不拆到两页", page.keepsQuestions, setPage(nil, \.keepsQuestions))
            form.caption("半页以内的题放不下时整题移到下一页。更长的题可以跨页，题目不会单独留在页末。")
        }
        form.group("页眉页脚") {
            form.text("页眉", page.header, prompt: "不显示", setPage("页眉", \.header))
            form.text("页脚", page.footer, prompt: "不显示", setPage("页脚", \.footer))
            form.caption("可以写 {页码}、{总页数}、{卷名}。")
        }
        sectionFields(form)
        form.group("排版提示") {
            for notice in layout.notices.prefix(40) {
                form.notice("第 \(notice.paragraph + 1) 段：\(notice.text)") { self.select(CaretSelection(self.document.start(of: notice.paragraph))) }
            }
        }
    }

    /// 纸张大小和方向，页面和拼版共用
    func paperFields(_ form: Form, width: Double, height: Double, _ use: @escaping (_ name: String, _ width: Double, _ height: Double) -> Void) {
        let papers = Settings.shared.papers, isWide = width > height
        let paper = papers.first { min($0.width, $0.height) == min(width, height) && max($0.width, $0.height) == max(width, height) }
        func set(_ p: Paper, _ isWide: Bool) { use(p.name, isWide ? max(p.width, p.height) : min(p.width, p.height), isWide ? min(p.width, p.height) : max(p.width, p.height)) }
        form.choice("大小", papers.map { ($0, "\($0.name)　\(Form.text($0.width))×\(Form.text($0.height)) 毫米") }, paper, detail: "\(Form.text(width))×\(Form.text(height))") { set($0, isWide) }
        form.choice("方向", [(false, "纵向"), (true, "横向")], isWide, isInline: true) { set(paper ?? Paper(name: "自定义", width: width, height: height), $0) }
    }

    // MARK: 节

    /// 光标所在的一节
    private var section: PageSection { document.section(at: selection.lowerBound) ?? PageSection() }
    private func changeSection(_ key: String? = nil, _ body: @escaping (inout PageSection) -> Void) {
        var new = section
        body(&new)
        guard new != section else { return }
        change(merging: key.map { "节.\($0)" }) { document, range in document.changeSection(at: range.lowerBound, body) }
    }
    private static let sides: [(PageSection.PageNumber.Side, String)] = [(.left, "靠左"), (.center, "居中"), (.right, "靠右"), (.outer, "外侧"), (.inner, "内侧")]

    private func sectionFields(_ form: Form) {
        let page = document.page, section = section, starts = document.sectionStarts, start = document.sectionStart(at: selection.lowerBound)
        form.group("节") {
            form.label("第 \((starts.firstIndex(of: start) ?? 0) + 1) 节，共 \(starts.count) 节")
            form.buttons((start > 0 ? [.init("并入前一节") { self.change { $0.joinSection(at: $1.lowerBound) } }] : []) + [.init("从这里分节") { self.breakSection() }])
            form.caption("分节后，下面几项只改光标所在的这一节。")
            form.choice("栏数", (1...4).map { ($0, $0 == 1 ? "不分栏" : "\($0) 栏") }, section.columns ?? page.columns) { new in self.changeSection { $0.columns = new } }
            if section.columns ?? page.columns > 1 { form.number("栏距", section.columnGap ?? page.columnGap, unit: "毫米", step: 1, 0...60) { new in self.changeSection("栏距") { $0.columnGap = new } } }
            form.toggle("单独设页边距", section.margins != nil) { on in self.changeSection { $0.margins = on ? [page.textLeft, page.top, page.right, page.bottom] : nil } }
            for (n, value) in (section.margins ?? []).enumerated() where n < 4 { form.number(["左", "上", "右", "下"][n], value, unit: "毫米", step: 1, 0...100) { new in self.changeSection("边距\(n)") { $0.margins?[n] = new } } }
            form.toggle("偶数页左右边距对调", section.isMirrored == true) { on in self.changeSection { $0.isMirrored = on ? true : nil } }
        }
        form.group("这一节的页码") {
            form.toggle("从指定的数开始", section.startNumber != nil) { on in self.changeSection { $0.startNumber = on ? 1 : nil } }
            if let n = section.startNumber { form.number("起始页码", Double(n), step: 1, 1...999) { new in self.changeSection("起始") { $0.startNumber = Int(new) } } }
            form.choice("第一页", [(PageSection.Parity?.none, "不限"), (.some(.odd), "始于奇数页"), (.some(.even), "始于偶数页")], .some(section.startsOn)) { new in self.changeSection { $0.startsOn = new } }
            form.toggle("单独放页码", section.number != nil) { on in self.changeSection { $0.number = on ? .init(text: "{页码}") : nil; if on, $0.footer == nil { $0.footer = .init() } } }
            if let number = section.number {
                func set<T>(_ key: String, _ path: WritableKeyPath<PageSection.PageNumber, T>) -> (T) -> Void { { new in self.changeSection("页码\(key)") { $0.number?[keyPath: path] = new } } }
                form.text("文字", number.text, prompt: "{页码}", set("文字", \.text))
                form.choice("上下", [(true, "页面上方"), (false, "页面下方")], number.isTop, set("上下", \.isTop))
                form.choice("左右", Self.sides, number.side, help: "外侧：奇数页在右，偶数页在左", set("左右", \.side))
                form.number("距正文", number.gap, unit: "毫米", step: 1, 0...50, set("距离", \.gap))
                form.number("字号", number.size, unit: "磅", step: 0.5, 5...30, set("字号", \.size))
                form.toggle("第一页不显示页码", number.hidesFirst, set("首页", \.hidesFirst))
            }
        }
        runningFields(form, "这一节的页眉", isHeader: true, isFirst: start == 0)
        runningFields(form, "这一节的页脚", isHeader: false, isFirst: start == 0)
    }

    private enum Running { case follow, document, hidden, own }
    private func runningFields(_ form: Form, _ title: String, isHeader: Bool, isFirst: Bool) {
        let path: WritableKeyPath<PageSection, PageSection.Running?> = isHeader ? \.header : \.footer
        let running = section[keyPath: path], text = running.flatMap(PageSection.RunningText.init)
        let mode: Running = running.map { $0.usesDocument == true ? .document : $0 == .init() ? .hidden : .own } ?? (isFirst ? .document : .follow)
        form.group(title) {
            form.choice("内容", (isFirst ? [] : [(Running.follow, "接着前一节")]) + [(.document, "整份文档的"), (.hidden, "不显示"), (.own, "单独写")], mode) { new in
                self.changeSection {
                    switch new {
                    case .follow: $0[keyPath: path] = nil
                    case .document: var r = PageSection.Running(); r.usesDocument = true; $0[keyPath: path] = isFirst ? nil : r
                    case .hidden: $0[keyPath: path] = .init()
                    case .own: $0[keyPath: path] = PageSection.RunningText(isHeader ? "{卷名}" : "{页码}", side: .center, hasRule: isHeader).running(isHeader: isHeader)
                    }
                }
            }
            guard mode == .own else { return }
            let n = isHeader ? 0 : 1
            form.number("离正文", (section.runningGaps ?? PageSection.defaultGaps)[n], unit: "毫米", step: 0.5, 0...40) { new in
                self.changeSection(title + "距离") { var gaps = $0.runningGaps ?? PageSection.defaultGaps; gaps[n] = new; $0.runningGaps = gaps == PageSection.defaultGaps ? nil : gaps }
            }
            guard let text else { return form.caption("这里的内容比一行文字复杂，原样保留。改成别的选项后会被换掉。") }
            func change(_ key: String, _ body: @escaping (inout PageSection.RunningText) -> Void) {
                self.changeSection(title + key) { section in
                    guard var new = section[keyPath: path].flatMap(PageSection.RunningText.init) else { return }
                    body(&new)
                    section[keyPath: path] = new.running(isHeader: isHeader)
                }
            }
            form.text("文字", text.text, prompt: "可以写 {页码}、{卷名}") { new in change("文字") { $0.text = new } }
            form.choice("位置", Self.sides, text.side, help: "外侧：奇数页在右，偶数页在左") { new in change("位置") { $0.side = new } }
            form.toggle(isHeader ? "下面画一条线" : "上面画一条线", text.hasRule) { new in change("线") { $0.hasRule = new } }
            form.toggle("首页不同", text.first != nil) { on in change("首页") { $0.first = on ? "" : nil } }
            if let first = text.first { form.text("首页", first, prompt: "不显示") { new in change("首页文字") { $0.first = new } } }
            form.toggle("偶数页不同", text.even != nil) { on in change("偶数页") { $0.even = on ? $0.text : nil } }
            if let even = text.even { form.text("偶数页", even, prompt: "不显示") { new in change("偶数页文字") { $0.even = new } } }
        }
    }

    // MARK: 模板

    func templateForm(_ form: Form) {
        let settings = Settings.shared, own: [StyleTemplate] = settings.stored(in: "模板")
        func use(_ template: StyleTemplate) { change { document, _ in document.apply(template) }; say("已套用「\(template.name)」，可以撤销") }
        form.group("模板") {
            let usual = settings.builtInTemplate
            form.card(usual.name, detail: "\(usual.page.name)，内置", buttons: [.init("套用") { use(usual) }])
            for template in own {
                form.card(template.name, detail: template.page.name, buttons: [.init("套用") { use(template) }, .init("删除", help: "移到废纸篓，可以找回") { settings.remove("模板", template.name); self.say("「\(template.name)」已移到废纸篓") }])
            }
            form.caption("模板包含纸张、页眉页脚和样式表，不含题目。只改在当前段上的外观不会存进模板，要先用「同类」或「整卷」改。")
        }
        form.group("存为模板") {
            form.text("名称", templateName ?? "", prompt: "同名的会被替换") { self.templateName = $0 }
            let name = (templateName ?? "").trimmed()
            form.buttons([.init("保存", isEnabled: !name.isEmpty) {
                guard name != settings.builtInTemplate.name else { return self.say("「\(name)」是内置模板的名字，换一个") }
                settings.store("模板", name, self.document.template(named: name))
                self.templateName = nil
                self.say("已存为模板「\(name)」")
            }])
            form.caption("模板存在“模板”文件夹里，一个文件一份，直接复制文件就能给别人用。")
        }
    }
}
