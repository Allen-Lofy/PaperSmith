import CoreBase
import EduCore
import EduLayout

// 标题装饰（EE-09）

extension Ornament {
    /// 打开或关掉一项。要撑开就得有切割线，没有时一起补上
    mutating func set(_ item: Option, _ on: Bool) {
        if on { options.insert(item) } else { options.remove(item) }
        guard on else { return }
        if item == .widensNumber { options.insert(.cutsAtNumber) }
        if item == .widensText, options.isDisjoint(with: [.cutsTextLeft, .cutsTextRight, .usesExtraCuts]) { options.insert(.cutsTextRight) }
    }
}

extension Editor {
    var myOrnaments: [Ornament] { Settings.shared.stored(in: "标题装饰") }
    /// 文档里正在用、又不是内置和收藏里的装饰，例如打开 .wsd 带来的
    var documentOrnaments: [Ornament] {
        let known = Settings.shared.ornaments + myOrnaments
        var out: [Ornament] = []
        for p in document.paragraphs { if let o = p.style.ornament, !out.contains(o), !known.contains(o) { out.append(o) } }
        return out
    }
    /// 还没人用的名字
    func freeOrnamentName(_ base: String) -> String {
        let used = Set((Settings.shared.ornaments + myOrnaments).map(\.name))
        guard used.contains(base) else { return base }
        var n = 2
        while used.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
    /// 题号标签在哪一段：光标这段没有编号时，用这道题的题目那段
    var labelled: Int? {
        let at = selection.lowerBound
        if document.paragraphs[at].item != .none { return at }
        return document.questionRange(at: at)?.first { document.paragraphs[$0].item != .none }
    }
    /// 打开改题号标签的窗口
    func editLabel() {
        guard let at = labelled else { return }
        if at != selection.lowerBound { select(CaretSelection(Caret(paragraph: at, offset: 0))) }
        sheet = OrnamentGallerySheet(paragraph.style.ornament, isLabel: true) { [unowned self] in pickOrnament($0) }
    }
    /// 标签上写自己的字。现在的标签写不下字时，换成写得下的那种，颜色不变
    func setLabelText(_ text: String) {
        guard let now = paragraph.style.ornament else { return }
        var wanted = now
        if !now.takesText, let other = Settings.shared.ornaments.first(where: \.takesText) {
            wanted = other
            if let color = now.mainColor { wanted.tint(color) }
        }
        changeStyle("标签文字") {
            if $0.ornament != wanted { $0.setOrnament(wanted) }
            ($0.numberFormat.prefix, $0.numberFormat.suffix) = (text, "")
        }
    }
    func pickOrnament(_ ornament: Ornament?) {
        let scope = ownScope
        change { $0.setOrnament(ornament, in: scope, from: $1) }
    }

    /// 装饰套在一行标题上的样子
    func ornamentSample(_ ornament: Ornament, title: String = "标题", number: Int = 1, width: Double) -> (size: CGSize, draw: (Canvas) -> Void) {
        var style = ParagraphStyle()
        style.setOrnament(ornament)
        (style.size, style.lineSpacing, style.numberFormat.suffix) = (10.5, 1, "")
        // 前后缀要显示的装饰，编号处一般留着“例”之类的字
        if ornament.takesText { style.numberFormat.prefix = "例" }
        return styleSample(StyleFeature(kind: .heading1, item: .number), style, text: title, start: number, width: width)
    }

    /// 样式面板里的“标题装饰”一组。pick 换成另一个，nil 为去掉；change 改现在这个
    func ornamentFields(_ form: Form, _ style: ParagraphStyle, canAdjust: Bool, pick: @escaping (Ornament?) -> Void, change: @escaping (String?, @escaping (inout Ornament) -> Void) -> Void) {
        form.group("标题装饰") {
            guard let ornament = style.ornament else { return form.buttons([.init("选择装饰…") { self.sheet = OrnamentGallerySheet(nil, pick: pick) }]) }
            form.sample(ornamentSample(ornament, width: 200))
            // 以图里最鲜明的颜色为准
            form.color("整体换色", ornament.mainColor ?? "#1E3F7A") { new in if let new { change("装饰换色") { $0.tint(new) } } }
            // 取色时颜色一直在变，按位置找
            for (i, color) in ornament.colors.prefix(6).enumerated() { form.color("颜色 \(i + 1)", color) { new in if let new { change("装饰颜色\(i)") { if $0.colors.indices.contains(i) { $0.replace($0.colors[i], with: new) } } } } }
            for (item, title) in [(Ornament.Option.fillsWidth, "占满整行"), (.widensNumber, "编号变宽时撑开"), (.widensText, "标题变长时撑开"), (.hidesAffixes, "隐藏编号的前后缀")] {
                form.toggle(title, ornament.options.contains(item)) { on in change(nil) { $0.set(item, on) } }
            }
            form.buttons([.init("更换…") { self.sheet = OrnamentGallerySheet(ornament, pick: pick) }]
                + (canAdjust ? [.init("调整…") { self.sheet = OrnamentSheet(ornament) }] : [])
                + [.init("收藏") {
                    let name = self.freeOrnamentName(ornament.name.isEmpty ? "收藏的装饰" : ornament.name)
                    Settings.shared.store("标题装饰", name, ornament)
                    self.say("已收藏为「\(name)」")
                }, .init("清除") { pick(nil) }])
        }
    }
}

/// 选用装饰：内置、收藏、本文档用到的
final class OrnamentGallerySheet: Sheet {
    private let given: Ornament?, isLabel: Bool, pick: (Ornament?) -> Void
    /// isLabel 表示改的是光标所在那一段，可以连着改字和颜色
    init(_ current: Ornament?, isLabel: Bool = false, pick: @escaping (Ornament?) -> Void) { (given, self.isLabel, self.pick) = (current, isLabel, pick) }
    override func build(_ form: Form, _ e: Editor) {
        let current = isLabel ? e.paragraph.style.ornament : given
        (form.title, form.width, form.height) = (isLabel ? "题号标签" : "标题装饰", 460, isLabel ? 600 : 520)
        if isLabel {
            form.group("改哪些") { e.scopeFields(form) }
            if let current {
                form.group("现在的标签") {
                    form.sample(e.sample([e.paragraph], width: 400))
                    form.text("标签上的字", current.takesText ? e.paragraph.style.numberFormat.prefix : "", prompt: "例如 例、练、变式") { e.setLabelText($0) }
                    if !current.takesText { form.caption("写了字就换成能写字的标签，颜色不变。画在图形里的字（例如“练”）不能直接改，在这里重写就行") }
                    form.color("颜色", current.mainColor ?? "#1E3F7A") { new in if let new { e.changeStyle("装饰换色") { $0.changeOrnament { $0.tint(new) } } } }
                }
            }
        }
        func section(_ title: String, _ list: [Ornament], isMine: Bool = false) {
            form.group(title, columns: 2) {
                for ornament in list {
                    form.card(ornament.name, isPicked: ornament == current, sample: e.ornamentSample(ornament, width: 190),
                              buttons: isMine ? [.init("调整…") { e.sheet = nil; e.sheet = OrnamentSheet(ornament) }, .init("删除", help: "移到废纸篓，用着它的段落不受影响") { Settings.shared.remove("标题装饰", ornament.name) }] : []) {
                        if !self.isLabel { e.sheet = nil }
                        self.pick(ornament)
                    }
                }
            }
        }
        section(isLabel ? "换一种" : "内置", Settings.shared.ornaments)
        section("收藏", e.myOrnaments, isMine: true)
        section("本文档", e.documentOrnaments)
        if isLabel {
            return form.footer([.init("细调位置…", isEnabled: current != nil) { if let current { e.sheet = nil; e.sheet = OrnamentSheet(current) } }, .init("不用标签", isEnabled: current != nil) { self.pick(nil) }, .init("完成", isMain: true) { e.sheet = nil }])
        }
        form.footer([.init("不用装饰", isEnabled: current != nil) { e.sheet = nil; self.pick(nil) }, .init("取消") { e.sheet = nil }])
    }
}

/// 调整装饰：编号、标题、切割线各在哪里（EE-09-06、10、12、15–17）。图上的线可以直接拖
final class OrnamentSheet: Sheet {
    private var ornament: Ornament
    /// 图上显示的范围：图形和原来的边界。拖边界时不跟着变，线才不会从鼠标底下跑开
    private let shown: [Double]
    init(_ ornament: Ornament) {
        self.ornament = ornament
        shown = ornament.shapes.map { Figure.Element.shape($0).bounds }.filter { $0.count == 4 }.reduce(ornament.frame) { [min($0[0], $1[0]), min($0[1], $1[1]), max($0[2], $1[2]), max($0[3], $1[3])] }
    }

    override func build(_ form: Form, _ e: Editor) {
        let o = ornament, f = o.frame, board = CGSize(width: 640, height: 190), settings = Settings.shared
        let v = [min(shown[0], f[0]), min(shown[1], f[1]), max(shown[2], f[2]), max(shown[3], f[3])]
        let scale = min((board.width - 60) / max(v[2] - v[0], 1), (board.height - 80) / max(v[3] - v[1], 1), 6)
        let x0 = (board.width - (v[2] - v[0]) * scale) / 2 - v[0] * scale, y0 = (board.height - (v[3] - v[1]) * scale) / 2 - v[1] * scale
        func set<T>(_ path: WritableKeyPath<Ornament, T>) -> (T) -> Void { { self.ornament[keyPath: path] = $0 } }
        func number(_ title: String, _ value: Double, _ path: WritableKeyPath<Ornament, Double>) { form.number(title, value, unit: "磅", step: 0.5, -500...1000, set(path)) }
        func option(_ item: Ornament.Option) { form.toggle(item.title, o.options.contains(item)) { self.ornament.set(item, $0) } }
        (form.title, form.width, form.height) = ("调整标题装饰", 700, 700)

        // 编号、标题左右、排版边界左右、附加切割线，次序和下面拖动时的一致
        var guides = [Form.Guide(x: x0 + o.number[0] * scale, title: "编号", color: settings.hex("class2")), .init(x: x0 + o.text[0] * scale, title: "标题左", color: settings.hex("accent")), .init(x: x0 + o.text[1] * scale, title: "标题右", color: settings.hex("accent"))]
        guides += [.init(x: x0 + f[0] * scale, title: "左边界", color: settings.hex("mark")), .init(x: x0 + f[2] * scale, title: "右边界", color: settings.hex("mark"))]
        if o.options.contains(.usesExtraCuts) { guides += o.cuts.map { .init(x: x0 + $0 * scale, title: "切割线", color: settings.hex("redPen")) } }
        form.group("") {
            form.board(board, guides: guides, { canvas in
                canvas.saveGState()
                canvas.translateBy(x: x0, y: y0)
                canvas.scaleBy(x: scale, y: scale)
                settings.engine.draw(Figure(width: 0, height: 0, shapes: o.shapes), of: Document(name: "", styles: ParagraphStyleTable()), in: canvas)
                canvas.restoreGState()
                canvas.setStrokeColor(settings.color("mark"))
                canvas.setLineWidth(1)
                canvas.stroke(CGRect(x: x0 + f[0] * scale, y: y0 + f[1] * scale, width: (f[2] - f[0]) * scale, height: (f[3] - f[1]) * scale))
                canvas.stroke(CGRect(x: x0 + f[0] * scale, y: y0 + o.baseline * scale, width: (f[2] - f[0]) * scale, height: 0))
            }) { i, x in
                let at = ((x - x0) / scale * 2).rounded() / 2
                switch i {
                case 0: self.ornament.number[0] = at
                case 1: self.ornament.text[0] = min(at, o.text[1])
                case 2: self.ornament.text[1] = max(at, o.text[0])
                case 3: self.ornament.frame[0] = min(max(at, v[0]), f[2] - 1)
                case 4: self.ornament.frame[2] = max(min(at, v[2]), f[0] + 1)
                default: if o.cuts.indices.contains(i - 5) { self.ornament.cuts[i - 5] = at }
                }
            }
        }
        form.group("套在标题上", columns: 2) {
            form.card("短的", sample: e.ornamentSample(o, title: "短", width: 300))
            form.card("长的", sample: e.ornamentSample(o, title: "长一些的标题用来看撑开", number: 128, width: 300))
        }
        form.group("编号") {
            number("左右位置", o.number[0], \.number[0])
            form.number("预留宽度", o.numberRoom, unit: "字", step: 0.1, 0...30, set(\.numberRoom))
            option(.widensNumber); option(.hidesAffixes); option(.sharesBaseline)
            if !o.options.contains(.sharesBaseline) { number("编号基线", o.number[1], \.number[1]) }
        }
        form.group("标题") {
            number("左边", o.text[0], \.text[0]); number("右边", o.text[1], \.text[1]); number("基线", o.baseline, \.baseline)
            form.choice("对齐", [(TextAlign.left, "左"), (.center, "中"), (.right, "右")], o.align, isInline: true, set(\.align))
        }
        /// 编号、标题各自的字体，不设的照段落的
        func font(_ title: String, _ path: WritableKeyPath<Ornament, TextFormat?>) {
            form.toggle(title + "用自己的字体", o[keyPath: path] != nil) { self.ornament[keyPath: path] = $0 ? TextFormat() : nil }
            guard let f = o[keyPath: path] else { return }
            let same = "照段落"
            func set(_ change: @escaping (inout TextFormat) -> Void) { var new = f; change(&new); self.ornament[keyPath: path] = new }
            form.choice(title + "中文", [("", same)] + settings.fonts.families.map { ($0.name, $0.title) }, f.cjkFont ?? "", detail: f.cjkFont) { new in set { $0.cjkFont = new.isEmpty ? nil : new } }
            form.choice(title + "西文", [("", same)] + settings.fonts.latinFamilies.map { ($0.name, $0.title) }, f.latinFont ?? "", detail: f.latinFont) { new in set { $0.latinFont = new.isEmpty ? nil : new } }
            form.color(title + "颜色", f.color, clearTitle: same) { new in set { $0.color = new } }
            form.toggle(title + "加粗", f.bold == true) { new in set { $0.bold = new } }
        }
        form.group("字体") { font("编号", \.numberFont); font("标题", \.textFont) }
        form.group("撑开") {
            option(.widensText); option(.fillsWidth); option(.cutsTextLeft); option(.cutsTextRight)
            form.number("附加切割线", Double(o.cuts.count), unit: "条", step: 1, 0...10) { new in
                while self.ornament.cuts.count > Int(new) { self.ornament.cuts.removeLast() }
                while self.ornament.cuts.count < Int(new) { self.ornament.cuts.append((o.text[0] + o.text[1]) / 2) }
                if self.ornament.cuts.isEmpty { self.ornament.options.remove(.usesExtraCuts) } else { self.ornament.options.insert(.usesExtraCuts) }
            }
            form.caption("切割线右边的图形整块往右移，花纹不变形。标题区以外的附加切割线只在占满整行时起作用。")
        }
        form.group("大小") {
            form.number("设计字号", o.size, unit: "磅", step: 0.5, 5...100, set(\.size))
            for (i, title) in ["左边界", "上边界", "右边界", "下边界"].enumerated() { number(title, f[i], \.frame[i]) }
            form.caption("边界是排版时占的地方，左右两条可以在图上拖。往里收，图形就悬到外面；左边界往里收，标签会探出正文左边。")
        }
        form.group("收藏") {
            form.text("名称", o.name) { self.ornament.name = $0 }
            form.buttons([.init("收藏", isEnabled: !o.name.trimmed().isEmpty) {
                guard !settings.ornaments.contains(where: { $0.name == o.name }) else { return e.say("「\(o.name)」是内置装饰的名字，换一个") }
                settings.store("标题装饰", o.name, o)
                e.say("已收藏「\(o.name)」")
            }])
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("应用", isEnabled: f[2] > f[0] && f[3] > f[1] && o.text[1] >= o.text[0], isMain: true) { e.sheet = nil; e.pickOrnament(self.ornament) }])
    }
}
