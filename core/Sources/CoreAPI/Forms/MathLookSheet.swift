import CoreBase
import EduCore
import EduLayout

/// mathlook.json：新文档用的样子、几套现成的样子、每一页预览用的公式，和随程序带的数学字体
struct MathLookSettings: Decodable {
    struct Preset: Decodable { var title: String, look: MathLook }
    var samples: [String: String] = [:], presets: [Preset] = [], standard = MathLook(), families: [Fonts.Math] = []
}

/// 公式样式：小字多大、间距、积分号和根号的外形、括号怎么对齐、各类字符的字体。相当于 EE 的“文字样式”。
/// 改在副本上，预览跟着变，点确定才写进文档，一次撤销还原
final class MathLookSheet: Sheet {
    enum Page: String, CaseIterable {
        case size, shape, font
        var title: String { switch self { case .size: "大小和间距"; case .shape: "外形和对齐"; case .font: "字体" } }
    }
    private var draft: MathLook, page = Page.size, isDefault = false

    init(_ e: Editor) { draft = e.document.mathLook }

    override func build(_ form: Form, _ e: Editor) {
        let settings = Settings.shared
        (form.title, form.note, form.width, form.height) = ("公式样式", "整份文档的公式一起变", 640, 640)
        form.group("") { form.choice("", Page.allCases.map { ($0, $0.title) }, page, isInline: true) { self.page = $0 } }
        form.group("预览") {
            var style = settings.styles.resolve(StyleFeature(kind: .body))
            (style.size, style.align, style.before, style.leftIndent, style.firstLineIndent) = (15, .left, 0, 0, 0)
            let lines = (settings.math.samples[page.rawValue] ?? "").split(separator: "\n").map { Paragraph(kind: .body, content: settings.engine.markup.parse(String($0)), style: style) }
            form.sample(e.sample(lines, width: 560, top: 2, extra: 8, look: draft))
        }
        switch page {
        case .size: sizes(form)
        case .shape: shapes(form)
        case .font: fonts(form, settings)
        }
        form.group("整套换掉") {
            form.buttons(settings.math.presets.map { preset in 
                // 换一套大小和外形，数学字体留着
                var look = preset.look
                look.family = draft.family
                return .init(preset.title, isOn: draft == look) { self.draft = look }
            }
                + [.init("我的默认", isEnabled: settings.myMath != nil, isOn: settings.myMath.map { $0 == draft }) { if let mine = settings.myMath { self.draft = mine } }])
            form.toggle("设为我的默认", isDefault, help: "以后新建的文档用这一套，已有的文档不变") { self.isDefault = $0 }
        }
        form.footer([
            .init("取消") { e.sheet = nil },
            .init("确定", isMain: true) {
                e.sheet = nil
                if self.draft != e.document.mathLook { e.change { document, _ in document.mathLook = self.draft } }
                if self.isDefault { settings.store("样式", "我的公式样式", self.draft); e.say("以后新建的文档用这一套公式样式") }
            },
        ])
    }

    private func sizes(_ form: Form) {
        form.group("是文字的百分之几", columns: 2) {
            func pair(_ title: String, _ path: WritableKeyPath<MathLook, MathLook.Pair>, _ range: ClosedRange<Int>, help: String? = nil) {
                let now = draft[keyPath: path], limits = Double(range.lowerBound)...Double(range.upperBound)
                form.number(title, Double(now.first), unit: "%", step: 5, limits, help: help) { self.draft[keyPath: path].first = Int($0) }
                form.number("　再缩小时", Double(now.second), unit: "%", step: 5, limits, help: "已经在上标、上下限这些小字里面时") { self.draft[keyPath: path].second = Int($0) }
            }
            pair("积分号", \.integral, MathLook.bigRange)
            pair("求和、求积等大符号", \.sum, MathLook.bigRange)
            pair("上标和下标", \.script, MathLook.smallRange, help: "写在求和号上下、lim 下面的也用它")
            pair("积分号右边的上下限", \.limit, MathLook.smallRange)
            pair("根号的次数", \.root, MathLook.smallRange)
            pair("小号分式", \.small, MathLook.smallRange, help: "箭头上的字也用它")
        }
        form.group("间距", columns: 2) {
            func number(_ title: String, _ path: WritableKeyPath<MathLook, Int>, _ range: ClosedRange<Int>, step: Double = 10) {
                form.number(title, Double(draft[keyPath: path]), unit: "%", step: step, Double(range.lowerBound)...Double(range.upperBound)) { self.draft[keyPath: path] = Int($0) }
            }
            number("矩阵左右两列之间", \.matrixColumn, MathLook.matrixRange)
            number("矩阵上下两行之间", \.matrixRow, MathLook.matrixRange)
            number("带字箭头最短", \.arrow, MathLook.arrowRange)
        }
    }

    private func shapes(_ form: Form) {
        form.group("外形", columns: 2) {
            form.choice("积分号", [(false, "斜的"), (true, "正的")], draft.uprightIntegral, isInline: true) { self.draft.uprightIntegral = $0 }
            form.choice("根号的次数", [(false, "靠上"), (true, "靠下")], draft.lowRootIndex, isInline: true) { self.draft.lowRootIndex = $0 }
            form.choice("字母上的箭头", [(false, "随字母高低"), (true, "一样高")], draft.levelMarks, isInline: true) { self.draft.levelMarks = $0 }
            form.choice("分数线上下的空", [(true, "紧凑"), (false, "宽松")], draft.compactFraction, isInline: true) { self.draft.compactFraction = $0 }
        }
        form.group("这些地方的分式自动用小号", columns: 2) {
            for (place, title) in [(MathLook.Place.fraction, "分式里的分式"), (.rows, "方程组里的分式"), (.root, "根号里的分式"), (.blank, "填空答案里的分式")] {
                form.toggle(title, draft.shrinks.contains(place)) { on in if on { self.draft.shrinks.insert(place) } else { self.draft.shrinks.remove(place) } }
            }
        }
        form.group("里面上下不一样高时，括号怎么画") {
            for (fence, title) in [(MathLook.Fence.square, "方括号、竖线"), (.round, "圆括号"), (.angle, "尖括号"), (.curly, "花括号")] {
                form.choice(title, [(.even, "对称，按高的"), (.snug, "贴着内容"), (.short, "对称，按矮的"), (.centered, "内容挪到中间")], draft.fit(fence), isInline: true) { self.draft.setFit(fence, $0) }
            }
            form.number("相差不超过字号的", Double(draft.tolerance), unit: "%", step: 5, Double(MathLook.toleranceRange.lowerBound)...Double(MathLook.toleranceRange.upperBound), help: "差得这么少时一律画成对称的") { self.draft.tolerance = Int($0) }
        }
    }

    private func fonts(_ form: Form, _ settings: Settings) {
        let fonts = settings.fonts, names = [(String?.none, "同上")] + fonts.mathFamilies.map { ($0.name, $0.title) } + fonts.latinFamilies.filter { f in !fonts.mathFamilies.contains { $0.title == f.title } }.map { ($0.name, $0.title) }
        /// 粗细和倾斜合成一个选项
        let looks: [(MathLook.Face, String)] = [(.init(), "照惯例"), (.init(bold: false, italic: true), "斜体"), (.init(bold: false, italic: false), "正体"), (.init(bold: true, italic: true), "粗斜体"), (.init(bold: true, italic: false), "粗体")]
        form.group("整份文档") {
            form.choice("数学字体", fonts.mathFamilies.map { ($0.name, $0.title) }, draft.family ?? fonts.mathFamilies.first?.name) { new in self.draft.family = new == fonts.mathFamilies.first?.name ? nil : new }
        }
        form.group("各类字符的字体", columns: 2) {
            for (letters, title) in [(MathLook.Letters.variable, "变量"), (.number, "数字"), (.function, "函数名"), (.smallGreek, "小写希腊字母"), (.capitalGreek, "大写希腊字母"), (.vector, "带箭头的向量")] {
                let face = draft.faces[letters] ?? .init()
                form.choice(title, names, face.font) { new in self.draft.setFace(letters) { $0.font = new } }
                form.choice("　样子", looks, .init(bold: face.bold, italic: face.italic)) { new in self.draft.setFace(letters) { ($0.bold, $0.italic) = (new.bold, new.italic) } }
            }
        }
        form.group("") { form.caption("单独给某段公式设过的字体不受影响。这一页的设置只有本软件认识，设过以后不能存成 .wsd，可以存 .edudoc、导出 PDF；只换数学字体的可以存，EE 里打开仍是它自己的字体。") }
    }
}
