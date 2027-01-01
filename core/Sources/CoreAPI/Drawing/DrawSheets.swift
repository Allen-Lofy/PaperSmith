import CoreBase
import EduCore
import EduLayout
import EduSketch
import GeoKernel

// 坐标轴和函数、旋转角度两个窗口

/// “坐标轴和函数”：左边改，右边看。输入框里的数都可以写成式子，如 pi/2、sqrt(2)
final class SketchSheet: Sheet {
    struct Curve {
        var id = UUID()
        var text = "", lo = "", hi = "", color = "#1A1A1A", width = 1.0, isDashed = false
        /// 分段函数、参数方程等：只能改样子和删除，式子到 GeoSketch 里改
        var fixed: String?
    }
    private let link: Figure.Link, sketch: Sketch
    /// 1 个单位多长，毫米
    private var unit: Double
    private var hasAxes: Bool, axes: AxesSpec
    private var x = ["", ""], y = ["", ""], step = ["", ""]
    private var curves: [Curve]

    init(_ link: Figure.Link, _ sketch: Sketch, addsCurve: Bool) {
        (self.link, self.sketch, unit) = (link, sketch, (link.unit / pointsPerMM * 100).rounded() / 100)
        let own = sketch.objects.lazy.compactMap { o -> AxesSpec? in if case .axes(let s) = o.definition { s } else { nil } }.first
        hasAxes = own != nil
        var spec = own ?? AxesSpec()
        if own == nil, case .axes(let s) = Sketch.axes(x: -4...4, y: -3...3).objects[0].definition { spec = s }
        if own != nil {
            // 没有尽头的轴，按现在画出来的范围定下来
            let (lo, hi) = SketchDrawing.range(of: sketch)
            if !spec.xFinite { (spec.xMin, spec.xMax, spec.xFinite) = (lo.x.rounded(), hi.x.rounded(), true) }
            if !spec.yFinite { (spec.yMin, spec.yMax, spec.yFinite) = (lo.y.rounded(), hi.y.rounded(), true) }
        }
        axes = spec
        x = [spec.xMin, spec.xMax].map(Self.text)
        y = [spec.yMin, spec.yMax].map(Self.text)
        step = [spec.tickText.isEmpty ? Self.text(spec.tickStep) : spec.tickText, spec.yTickText.isEmpty ? Self.text(spec.yTickStep) : spec.yTickText].map { $0 == "0" ? "" : $0 }
        curves = sketch.objects.filter { $0.kind == .function && !$0.hidden }.map { o in
            var c = Curve(id: o.id, color: o.style.color.hex, width: o.style.lineWidth / 2, isDashed: o.style.dash != .solid)
            switch o.definition {
            case .function(let e, let a, let b): (c.text, c.lo, c.hi) = (e, a.map(Self.text) ?? "", b.map(Self.text) ?? "")
            case .implicit(let e, false): c.text = e
            case .piecewise: c.fixed = "分段函数"
            case .parametric(let x, let y, _, _): c.fixed = "参数方程 (\(x), \(y))"
            case .polarCurve(let e, _, _): c.fixed = "极坐标 ρ = \(e)"
            default: c.fixed = "曲线 \(o.name)"
            }
            return c
        }
        if addsCurve { curves.append(Curve()) }
    }

    /// 最多四位小数，末尾的 0 不写
    private static func text(_ v: Double) -> String {
        var s = Substring(fixedText(v, 4))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : String(s)
    }
    static func value(_ text: String) -> Double? {
        let t = text.trimmed().swapping("，", for: ".").swapping("π", for: "pi")
        guard !t.isEmpty, let e = try? ExprParser.parse(t), let v = try? e.evaluate(EvalContext()), v.isFinite else { return nil }
        return v
    }

    /// 输入的式子对应的图象；认不出来为 nil。写了别的等号的按曲线方程，如 x^2/4+y^2=1
    static func definition(_ c: Curve) -> Definition? {
        var text = c.text.trimmed().swapping("＝", for: "=").swapping("（", for: "(").swapping("）", for: ")")
        /// 单独的字母 y，不是函数名里的
        func hasY(_ s: some StringProtocol) -> Bool {
            let all = Array(s)
            func isLetter(_ c: Character) -> Bool { c.isASCII && c.isLetter }
            return all.indices.contains { i in all[i] == "y" && (i == 0 || !isLetter(all[i - 1]) && all[i - 1] != "\\") && (i + 1 == all.count || !isLetter(all[i + 1])) }
        }
        // y=、f(x)= 开头的，后面就是函数的式子
        if let equal = text.firstIndex(of: "=") {
            let head = text[..<equal].filter { !$0.isWhitespace }, rest = text[text.index(after: equal)...]
            if head == "y" || head.count == 4 && head.hasSuffix("(x)") && head.first!.isASCII && head.first!.isLetter, !hasY(rest) { text = String(rest) }
        }
        guard !text.trimmed().isEmpty else { return nil }
        let d: Definition = text.contains("=") || hasY(text) ? .implicit(equation: text, polar: false) : .function(expr: text, xMin: value(c.lo), xMax: value(c.hi))
        let o = GeoObject(name: "f", definition: d)
        return Solver.evaluate(Sketch(objects: [o]))[o.id]?.isDefined == true ? d : nil
    }

    private func problem(_ c: Curve) -> String? {
        if c.fixed != nil || c.text.trimmed().isEmpty { return nil }
        if Self.definition(c) == nil { return "看不懂这个式子" }
        if !c.lo.isEmpty && Self.value(c.lo) == nil || !c.hi.isEmpty && Self.value(c.hi) == nil { return "范围要写数" }
        if let a = Self.value(c.lo), let b = Self.value(c.hi), a >= b { return "左端要比右端小" }
        return nil
    }
    private var problem: String? {
        if unit < 0.5 || unit > 100 { return "单位长度要在 0.5 到 100 毫米之间" }
        guard hasAxes else { return nil }
        for (name, r) in [("横轴", x), ("纵轴", y)] {
            guard let a = Self.value(r[0]), let b = Self.value(r[1]) else { return name + "的范围要写数" }
            if b - a < 0.1 { return name + "的左端（下端）要比右端（上端）小" }
            if b - a > 400 { return name + "太长了" }
        }
        return nil
    }

    /// 改完的画板
    private var result: Sketch {
        var out = sketch
        let at = out.objects.firstIndex { if case .axes = $0.definition { true } else { false } }
        if hasAxes {
            var s = axes
            (s.xMin, s.xMax, s.xFinite) = (Self.value(x[0]) ?? s.xMin, Self.value(x[1]) ?? s.xMax, true)
            (s.yMin, s.yMax, s.yFinite) = (Self.value(y[0]) ?? s.yMin, Self.value(y[1]) ?? s.yMax, true)
            for i in 0...1 { if let v = Self.value(step[i]), v > 0 { s.setStep(axis: i, v, Double(step[i]) == nil ? step[i] : "") } else { s.setStep(axis: i, 0, "") } }
            if let at { out.objects[at].definition = .axes(s) } else { out.objects.insert(GeoObject(name: "axes", definition: .axes(s), style: Style(color: .black, lineWidth: 1)), at: 0) }
        } else if let at { _ = out.remove([out.objects[at].id]) }
        for o in sketch.objects where o.kind == .function && !o.hidden && !curves.contains(where: { $0.id == o.id }) { _ = out.remove([o.id]) }
        for c in curves {
            let i = out.objects.firstIndex { $0.id == c.id }, d = c.fixed == nil ? Self.definition(c) : i.map { out.objects[$0].definition }
            guard let d, problem(c) == nil else { continue }
            var o = i.map { out.objects[$0] } ?? GeoObject(id: c.id, name: Self.freeName(in: out), definition: d, label: LabelSpec(visible: false))
            o.definition = d
            (o.style.color, o.style.lineWidth, o.style.dash) = (RGBA(hex: c.color), c.width * 2, c.isDashed ? .dashed : .solid)
            if let i { out.objects[i] = o } else { out.objects.append(o) }
        }
        return out
    }
    private static func freeName(in s: Sketch) -> String {
        let used = Set(s.objects.map(\.name))
        return (["f", "g", "h"] + (1...200).map { "f_{\($0)}" }).first { !used.contains($0) } ?? "f"
    }

    private func save(_ e: Editor) {
        e.sheet = nil
        guard e.onlyLink?.group == link.group else { return }
        let (new, unit) = (result, unit * pointsPerMM)
        e.updateLinks { ($0, $1.unit) = (new, unit) }
    }

    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("坐标轴和函数", 780, 520)
        form.note = problem
        form.group("坐标轴", columns: 4, isSide: true) {
            form.toggle("坐标轴", hasAxes) { self.hasAxes = $0 }
            guard hasAxes else { return }
            form.toggle("刻度", axes.showTicks) { self.axes.showTicks = $0 }
            form.toggle("数字", axes.showNumbers) { self.axes.showNumbers = $0 }
            form.toggle("箭头", axes.showArrows) { self.axes.showArrows = $0 }
            form.toggle("网格", axes.showGrid) { self.axes.showGrid = $0 }
            form.toggle("原点", axes.showOrigin) { self.axes.showOrigin = $0 }
            if axes.showOrigin { form.text("写作", axes.originLabel) { self.axes.originLabel = $0 } }
        }
        if hasAxes {
            form.group("横轴", columns: 4, isSide: true) {
                form.text("从", x[0]) { self.x[0] = $0 }
                form.text("到", x[1]) { self.x[1] = $0 }
                form.text("每格", step[0], prompt: "自动") { self.step[0] = $0 }
                form.text("名称", axes.xLabel) { self.axes.xLabel = $0 }
            }
            form.group("纵轴", columns: 4, isSide: true) {
                form.text("从", y[0]) { self.y[0] = $0 }
                form.text("到", y[1]) { self.y[1] = $0 }
                form.text("每格", step[1], prompt: "自动") { self.step[1] = $0 }
                form.text("名称", axes.yLabel) { self.axes.yLabel = $0 }
            }
        }
        form.group("大小", isSide: true) { form.number("单位长度", unit, unit: "毫米", step: 0.5, 0.5...100) { self.unit = $0 } }
        for (i, c) in curves.enumerated() {
            form.group("曲线 \(i + 1)", isSide: true) {
                if let fixed = c.fixed { form.label(fixed) } else {
                    form.text("y =", c.text, prompt: "如 x^2-2x、sin(2x+pi/3)、x^2/4+y^2=1") { self.curves[i].text = $0 }
                    form.text("x 从", c.lo, prompt: "−∞") { self.curves[i].lo = $0 }
                    form.text("x 到", c.hi, prompt: "+∞") { self.curves[i].hi = $0 }
                }
                form.choice("粗细", [(0.75, "细"), (1.0, "普通"), (1.75, "粗")], c.width, detail: Form.text(c.width) + " 倍") { self.curves[i].width = $0 }
                form.color("颜色", c.color) { if let new = $0 { self.curves[i].color = new } }
                form.toggle("虚线", c.isDashed) { self.curves[i].isDashed = $0 }
                if let problem = problem(c) { form.notice(problem) }
                form.buttons([.init("删除这条曲线") { self.curves.remove(at: i) }])
            }
        }
        form.group("", isSide: true) { form.buttons([.init("再加一条曲线") { self.curves.append(Curve()) }]) }

        let link = Figure.Link(group: 1, sketch: result.json, origin: [0, 0], unit: unit * pointsPerMM)
        let figure = problem == nil ? e.render(link).flatMap { made -> Figure? in
            var f = Figure(width: 1, height: 1)
            f.elements = made.elements
            return f.fitted()
        } : nil
        form.group("样子") {
            guard let figure else { return form.caption(problem ?? "还没有可以画的东西") }
            let room = CGSize(width: 360, height: 380), k = min(room.width / figure.width, room.height / figure.height, 2.2), document = e.document
            form.sample((CGSize(width: figure.width * k, height: figure.height * k), { canvas in
                canvas.scaleBy(x: k, y: k)
                Settings.shared.engine.draw(figure, of: document, in: canvas)
            }))
            form.caption("印出来 \(Int(figure.width / pointsPerMM)) × \(Int(figure.height / pointsPerMM)) 毫米")
        }
        form.footer(form.system("在 GeoSketch 中编辑", command: "command:draw.geosketch", isEnabled: problem == nil) { _ in self.save(e) })
        form.footer([.init("取消") { e.sheet = nil }, .init("确定", isEnabled: problem == nil, isMain: true) { self.save(e) }])
    }
}

/// 旋转指定角度
final class RotationSheet: Sheet {
    private var angle = 30.0, copies = false
    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width) = ("旋转", 320)
        form.group("") {
            form.number("角度", angle, unit: "度", step: 15, -360...360, help: "顺时针为正") { self.angle = $0 }
            form.toggle("复制一份再转，原来的不动", copies) { self.copies = $0 }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("确定", isMain: true) { e.sheet = nil; e.turnSelected(copying: self.copies) { .rotate(self.angle, around: $0) } }])
    }
}
