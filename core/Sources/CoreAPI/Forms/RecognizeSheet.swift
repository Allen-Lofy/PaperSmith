import CoreBase
import EduCore
import EduLayout

/// 识别试题的预览：左边是找到的题，右边逐段核对，确认后才改文档
final class RecognizeSheet: Sheet {
    /// 左边的一项：一道题、大题标题、连续的题外内容
    private enum Item {
        case question(QuestionScan.Question), section(QuestionScan.Line), outside([QuestionScan.Line])
        var id: Int { switch self { case .question(let q): q.id; case .section(let line): line.id; case .outside(let lines): lines[0].id } }
    }
    private var scan: QuestionScan, selected: Int?, showsResult = false, onlyConcerns = false
    /// 识别的范围；nil 为整份文档
    private let range: ClosedRange<Int>?, document: Document, rules: RecognizeRules

    init(_ e: Editor, _ rules: RecognizeRules) {
        (document, self.rules) = (e.document, rules)
        range = e.selection.count > 1 ? e.selection : nil
        scan = QuestionScan(document, range: range, rules: rules)
        super.init()
        let items = items
        selected = items.first { if case .question = $0 { true } else { false } }?.id ?? items.first?.id
    }

    private var items: [Item] {
        let starts = Dictionary(scan.questions.map { ($0.lines.lowerBound, $0) }) { a, _ in a }
        var out: [Item] = [], loose: [QuestionScan.Line] = [], n = 0
        func flush() { if !loose.isEmpty { out.append(.outside(loose)) }; loose = [] }
        while n < scan.lines.count {
            if let q = starts[n] { flush(); out.append(.question(q)); n = q.lines.upperBound; continue }
            let line = scan.lines[n]
            if line.role == .section { flush(); out.append(.section(line)) } else if line.role != .empty, line.role != .merged { loose.append(line) }
            n += 1
        }
        flush()
        return out
    }
    /// 一项里的各段，空行不列
    private func lines(of item: Item) -> [QuestionScan.Line] {
        switch item {
        case .question(let q): scan.lines[q.lines].filter { $0.role != .empty }
        case .section(let line): [line]
        case .outside(let lines): lines
        }
    }
    private static func text(_ line: QuestionScan.Line, dropsNumber: Bool = false) -> String {
        let text = line.content.prefix(40).map(\.plainText).joined().trimmed().swapping("\n", for: " ")
        return String((dropsNumber ? String(text.drop { $0.isNumber || $0.isWhitespace || ".．、".contains($0) }) : text).prefix(60))
    }

    override func build(_ form: Form, _ e: Editor) {
        let items = items, questions = scan.questions, concerns = questions.filter { !$0.concerns.isEmpty }.count
        (form.title, form.width, form.height) = ("识别试题", 1000, 680)
        form.note = (range.map { "选中的 \($0.count) 段" } ?? "整份文档") + "，" + (questions.isEmpty ? "没有找到试题" : "找到 \(questions.count) 道题") + (concerns > 0 ? "，\(concerns) 道要看一下" : "")
        form.group("", isSide: true) {
            if concerns > 0 { form.toggle("只看要检查的", onlyConcerns) { self.onlyConcerns = $0 } }
            for item in items {
                let isPicked = item.id == selected, pick = { self.selected = item.id }
                switch item {
                case .question(let q):
                    guard !onlyConcerns || !q.concerns.isEmpty || isPicked else { continue }
                    let parts = [q.category.title] + (q.optionCount > 0 ? ["\(q.optionCount) 个选项"] : []) + (q.hasAnswer ? ["答案"] : []) + (q.hasAnalysis ? ["解析"] : [])
                    form.card((q.number.map { "\($0). " } ?? "— ") + Self.text(scan.lines[q.lines.lowerBound], dropsNumber: q.number != nil), detail: parts.joined(separator: " · "), warning: q.concerns.first, isPicked: isPicked, pick)
                case .section(let line): if !onlyConcerns { form.card(Self.text(line), isPicked: isPicked, pick) }
                case .outside(let lines): if !onlyConcerns { form.card("题外 \(lines.count) 段", detail: Self.text(lines[0]), isPicked: isPicked, pick) }
                }
            }
        }
        detail(form, e, items.first { $0.id == selected })
        form.group("转换") {
            form.toggle("删掉空行", scan.removesEmpty) { self.scan.removesEmpty = $0 }
            if let merged = scan.mergedAnswers {
                form.toggle("卷末答案并回各题", merged, help: "按题号放到每道题后面。题号对不上时不会移动") { on in
                    // 重新识别，手动改过的划分会丢掉
                    var new = QuestionScan(self.document, range: self.range, rules: self.rules, mergesAnswers: on)
                    new.removesEmpty = self.scan.removesEmpty
                    self.scan = new
                    if !self.items.contains(where: { $0.id == self.selected }) { self.selected = self.items.first?.id }
                }
            }
            form.caption("没有识别的段落保持原样，转换后可以一次撤销。")
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("转成试题", isEnabled: !questions.isEmpty, isMain: true) {
            e.sheet = nil
            let paragraphs = self.scan.result(), range = self.range ?? 0...(self.document.paragraphs.count - 1)
            guard !paragraphs.isEmpty else { return }
            e.edit { document, _ in document.paragraphs.replaceSubrange(range, with: paragraphs); return CaretSelection(document.start(of: range.lowerBound)) }
            e.say("已转成 \(self.scan.questions.count) 道试题，可以一次撤销")
        }])
    }

    private func detail(_ form: Form, _ e: Editor, _ item: Item?) {
        guard let item else {
            return form.group("") { form.caption("没有找到像试题的段落。题号写成“1.”“1、”“例1”，或者有“答案”“解析”字样时可以识别。") }
        }
        form.group("") {
            guard case .question(let q) = item else { return form.caption("这些段落保持原样。是试题的话，在段落前面的下拉框里选“新的一题”。") }
            form.choice("类别", QuestionClass.allCases.map { ($0, $0.title) }, q.category, isInline: true) { self.scan.set($0, question: q.id) }
            form.choice("显示", [(false, "逐段划分"), (true, "转换后")], showsResult, isInline: true) { self.showsResult = $0 }
            for concern in q.concerns { form.notice(concern) }
        }
        form.group("内容") {
            if showsResult, case .question(let q) = item { return form.sample(e.sample(scan.result(of: q), width: 640, sides: 2, top: 1)) }
            var style = Settings.shared.styles.resolve(StyleFeature(kind: .body))
            style.firstLineIndent = 0
            for line in lines(of: item) {
                let color = switch line.role { case .title: "accent"; case .options, .stem: "class2"; case .answer, .analysis: "redPen"; default: "" }
                // 按原文显示，不带样式里的缩进和间距
                form.line(QuestionScan.Role.choices.map { ($0, $0.title) }, line.role, color: color.isEmpty ? nil : Settings.shared.hex(color), sample: e.sample([Paragraph(kind: .body, content: line.content, style: style)], width: 520, sides: 2, top: 1)) { role in
                    self.scan.set(role, line: line.id)
                    // 改完以后跟着这一段走
                    let items = self.items
                    if let now = items.first(where: { $0.id == self.selected }), self.lines(of: now).contains(where: { $0.id == line.id }) { return }
                    self.selected = items.last { self.lines(of: $0).contains { $0.id == line.id } }?.id
                }
            }
        }
    }
}
