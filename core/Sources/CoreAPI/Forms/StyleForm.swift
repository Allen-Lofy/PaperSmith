import CoreBase
import EduCore
import EduLayout

/// 一种段落外观的各项设置，样式面板和样式管理器共用。改动交给 change，key 相同的连续修改并成一次撤销
struct StyleFields {
    let form: Form, style: ParagraphStyle, kind: ParagraphKind
    /// 整份文档的数学字体，段落没有指定时显示它
    var family: String?
    let change: (_ key: String?, _ body: @escaping (inout ParagraphStyle) -> Void) -> Void
    private var fonts: Fonts { Settings.shared.fonts }

    private func set<T>(_ key: String?, _ path: WritableKeyPath<ParagraphStyle, T>) -> (T) -> Void { { new in change(key) { $0[keyPath: path] = new } } }
    private func number(_ title: String, _ path: WritableKeyPath<ParagraphStyle, Double>, unit: String, step: Double, _ range: ClosedRange<Double>, help: String? = nil) {
        form.number(title, style[keyPath: path], unit: unit, step: step, range, help: help, set(title, path))
    }

    func text() {
        form.group("文字") {
            form.choice("中文", fonts.families.map { ($0.name, $0.title) }, style.cjkFont, detail: style.cjkFont, set(nil, \.cjkFont))
            form.choice("西文", fonts.latinFamilies.map { ($0.name, $0.title) }, style.latinFont, detail: style.latinFont, set(nil, \.latinFont))
            form.choice("数学", fonts.mathFamilies.map { ($0.name, $0.title) }, style.mathFont ?? family ?? fonts.mathFamilies.first?.name) { new in change(nil) { $0.mathFont = new } }
            number("字号", \.size, unit: "磅", step: 0.5, 5...72)
            form.color("颜色", style.color) { new in if let new { change("颜色") { $0.color = new } } }
            form.toggle("加粗", style.bold, set(nil, \.bold))
        }
    }

    func spacing() {
        form.group("间距与缩进") {
            // 改了行距，读文件时带来的最小行距就不再起作用
            form.number("行距", style.lineSpacing, unit: "倍", step: 0.1, 0.8...5) { new in change("行距") { ($0.lineSpacing, $0.minimumSpacing) = (new, nil) } }
            // 题与题之间的距离就是题目段的段前
            number(kind == .questionTitle ? "题间距" : "段前", \.before, unit: "磅", step: 1, 0...200)
            number("段后", \.after, unit: "磅", step: 1, 0...200)
            number("左缩进", \.leftIndent, unit: "字符", step: 0.5, 0...30)
            number("首行缩进", \.firstLineIndent, unit: "字符", step: 0.5, -30...30, help: "负数为悬挂：第一行往左伸出去")
            form.choice("对齐", [(TextAlign.left, "左"), (.center, "中"), (.right, "右"), (.justify, "两端")], style.align, isInline: true, set(nil, \.align))
        }
    }

    /// 编号怎么数
    private enum Counting { case auto, going, fixed }

    /// 编号的样子，写在外面的分组里。start 是这一段从几开始；改样式表时没有这一项，setStart 传 nil
    func numbering(_ item: ItemKind, start: Int? = nil, setStart: ((Int?) -> Void)? = nil) {
        func set<T>(_ key: String?, _ path: WritableKeyPath<NumberFormat, T>) -> (T) -> Void { { new in change(key) { $0.numberFormat[keyPath: path] = new } } }
        let format = style.numberFormat
        if item == .label || item == .bullet {
            form.text(item == .label ? "标签文字" : "符号", format.prefix, prompt: item == .label ? "例如 典型例题" : "例如 ●", set("前缀", \.prefix))
        } else {
            form.choice("数字", NumberFormat.Numerals.allCases.map { kind in (kind, (1...3).map { NumberFormat.numeral($0, kind) }.joined(separator: "  ")) }, format.numerals, set(nil, \.numerals))
            form.text("前面加", format.prefix, prompt: "例如 例", set("前缀", \.prefix))
            form.text("后面加", format.suffix, prompt: "例如 .", set("后缀", \.suffix))
            let usual = NumberFormat.continuesByDefault(kind), going = format.continues ?? usual
            let ways = [(Counting.auto, "自动"), (.going, "接着数")] + (setStart == nil ? [] : [(.fixed, "指定")])
            form.choice("计数", ways, start != nil ? .fixed : going ? .going : .auto, isInline: true, help: "自动：遇到更高级别的段落就从 1 重数。接着数：总是接着前面同级的数。指定：这一段从给定的数开始") { new in
                if new == .fixed { setStart?(start ?? 1); return }
                if start != nil { setStart?(nil) }
                let wanted = (new == .going) == usual ? nil : new == .going
                if wanted != format.continues { change(nil) { $0.numberFormat.continues = wanted } }
            }
            if let start, let setStart { form.number("从几开始", Double(start), step: 1, 1...9999) { setStart(max(1, Int($0))) } }
            if item == .multiNumber {
                form.choice("在多级里", NumberFormat.Role.allCases.map { ($0, $0.title) }, format.role, help: "第一级：不带上级的数。中间级：带上级的数，也供下级使用。最末级：带上级的数，下级不带它", set(nil, \.role))
                form.choice("显示几级", (0...3).map { ($0, $0 == 0 ? "全部" : "最后 \($0) 级") }, format.depth, set(nil, \.depth))
            }
        }
        if style.ornament == nil { form.number("离正文", format.gap, unit: "字", step: 0.1, 0...2.5, set("离正文", \.gap)) }
        if style.ornament != nil || style.firstLineIndent < 0 {
            form.choice("编号靠", [(NumberFormat.Align.left, "左"), (.center, "中"), (.right, "右")], format.align, isInline: true, help: "在装饰的编号区，或悬挂缩进让出的地方里靠哪边", set(nil, \.align))
        }
        form.color("编号颜色", style.numberColor ?? style.color, clearTitle: style.numberColor == nil ? nil : "随文字") { new in change("编号颜色") { $0.numberColor = new } }
        form.toggle("折行对齐到编号后面", style.hangsNumber) { new in change(nil) { $0.hangsNumber = new } }
    }

    func box() {
        form.group("底色与边框") {
            form.toggle("底色", style.fill != nil) { on in change(nil) { $0.fill = on ? "#F4F5F8" : nil } }
            if let fill = style.fill { form.color("底色颜色", fill) { new in if let new { change("底色") { $0.fill = new } } } }
            form.toggle("边框", style.frame != nil) { on in change(nil) { $0.frame = on ? Frame() : nil } }
            if let frame = style.frame {
                form.color("边框颜色", frame.color) { new in if let new { change("边框颜色") { $0.frame?.color = new } } }
                form.number("线宽", frame.width, unit: "磅", step: 0.1, 0.1...6) { new in change("线宽") { $0.frame?.width = new } }
                form.number("圆角", frame.radius, unit: "磅", step: 1, 0...30) { new in change("圆角") { $0.frame?.radius = new } }
                form.toggle("虚线", frame.dashed) { new in change(nil) { $0.frame?.dashed = new } }
                form.toggle("阴影", frame.hasShadow == true) { new in change(nil) { $0.frame?.hasShadow = new ? true : nil } }
                form.toggle("上边线对齐首行中间", frame.startsInLine == true, help: "标题标签压在边框上时用") { new in change(nil) { $0.frame?.startsInLine = new ? true : nil } }
                form.toggle("下边线对齐末行中间", frame.endsInLine == true) { new in change(nil) { $0.frame?.endsInLine = new ? true : nil } }
            }
            if style.frame != nil || style.fill != nil {
                number("左右内边距", \.padding, unit: "磅", step: 1, 0...40)
                form.number("上下内边距", style.paddingY ?? style.padding, unit: "磅", step: 1, 0...40) { new in change("上下内边距") { $0.paddingY = new } }
            }
        }
    }
}

extension Editor {
    /// 题外没有“本题”，退回当前段
    var ownScope: StyleScope { styleScope == .question && paragraph.question == nil ? .selection : styleScope }

    /// 按右侧栏选的范围改段落样式
    func changeStyle(_ key: String?, _ body: @escaping (inout ParagraphStyle) -> Void) {
        let scope = ownScope
        change(merging: key.map { "样式.\($0).\(scope)" }) { $0.changeStyle(in: scope, from: $1, body) }
    }

    /// 改动用到哪些段落
    func scopeFields(_ form: Form) {
        form.choice("", StyleScope.allCases.filter { $0 != .question || paragraph.question != nil }.map { ($0, $0.title) }, ownScope, isInline: true, help: "同类：同一类试题里的同一种段落。整卷：全卷的同一种段落，不分类别") { self.styleScope = $0 }
        let targets = document.targets(of: ownScope, from: selection), questions = Set(targets.compactMap { document.paragraphs[$0].question?.id }).count
        form.caption(questions > 0 ? "改动会用到 \(questions) 道题的 \(targets.count) 段" : "改动会用到 \(targets.count) 段")
    }

    func paragraphForm(_ form: Form) {
        let p = paragraph, scope = ownScope
        let fields = StyleFields(form: form, style: p.style, kind: p.kind, family: document.mathLook.family) { [unowned self] in changeStyle($0, $1) }
        form.group("") {
            form.label([p.question?.category.title, p.kind.title].compactMap { $0 }.joined(separator: "的"))
            scopeFields(form)
            for notice in layout.notices where selection.contains(notice.paragraph) { form.notice(notice.text) }
        }
        if p.kind == .options {
            form.group("选项排列") {
                form.choice("列数", (0...6).map { ($0, $0 == 0 ? "自动" : "\($0) 列") }, p.optionColumns ?? 0) { new in
                    self.change { document, range in
                        for i in document.targets(of: scope, from: range) where document.paragraphs[i].kind == .options { document.paragraphs[i].optionColumns = new == 0 ? nil : new }
                    }
                }
                form.number("列间至少空", p.style.optionGap, unit: "字符", step: 0.5, 0...10) { new in self.changeStyle("列间") { $0.optionGap = new } }
            }
        }
        fields.text()
        fields.spacing()
        if p.item != .none || p.kind.isTitleLike {
            form.group("编号") {
                if p.kind.isTitleLike {
                    form.choice("类型", [ItemKind.none, .number, .multiNumber, .label].map { ($0, $0 == .none ? "不编号" : $0.title) }, p.item) { new in self.change { $0.changeItem(in: scope, from: $1, to: new) } }
                }
                if p.item != .none {
                    // 起号只记在选中的段落上，不跟着范围走
                    fields.numbering(p.item, start: p.startNumber) { new in
                        self.change(merging: "起号") { document, range in for i in range where document.paragraphs[i].item == p.item { document.paragraphs[i].startNumber = new } }
                    }
                    if p.item == .number || p.item == .multiNumber, let text = document.numbers()[p.id]?.text { form.caption("这一段显示为 \(text)") }
                }
            }
        }
        ornamentFields(form, p.style, canAdjust: true, pick: pickOrnament) { key, body in self.changeStyle(key) { $0.changeOrnament(body) } }
        if let question = p.question {
            func change(_ key: String, _ body: @escaping (inout QuestionRef) -> Void) { self.change(merging: "\(key).\(scope)") { $0.changeQuestions(in: scope, from: $1, body) } }
            form.group("整题") {
                form.toggle("题后分页", question.breaksAfter) { on in change("题后分页") { $0.breaksAfter = on } }
                form.number("学生卷答题空间", question.answerSpace, unit: "毫米", step: 5, 0...250) { new in change("答题空间") { $0.answerSpace = new } }
            }
        }
        fields.box()
    }
}
