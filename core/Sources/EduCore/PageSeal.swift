import CoreBase
/// 试卷左边的密封线：一条写着“密封线内不要答题”的虚线，外侧是姓名、考号等填写项，字都转向左边。
/// EE 没有这个命令，模板里是在页面背景上画出来的；这里照样画成背景，样子是自定的。
public struct PageSeal: Codable, Hashable, Sendable {
    public var fields = ["学校", "班级", "姓名", "考号"]
    public var note = "密封线内不要答题"
    /// 每页都有，否则只在第一页
    public var everyPage = false
    public init() {}

    static let name = "密封线"
    static let keyword = "EduEditor-Seal"

    /// 画在左边的页边距和装订线里。坐标从版心左上角算，单位磅。
    func figure(on page: PageSetup) -> Figure {
        let k = 72 / 25.4, strip = page.textLeft * k, height = (page.height - page.top - page.bottom) * k, size = 10.5
        var figure = Figure(width: page.textWidth * k, height: height), texts: [Figure.TextBox] = []
        // 上下离纸边 8 毫米
        let bottom = height + (page.bottom - 8) * k, length = (page.height - 16) * k, lineX = -strip * 0.28, fieldX = -strip * 0.6
        func write(_ text: String, x: Double, y: Double, pin: [Double]) {
            var style = ParagraphStyle()
            (style.size, style.lineSpacing) = (size, 1)
            texts.append(.init(frame: [x, y, 0, 0], paragraphs: [Paragraph(kind: .body, content: [.text(text, .normal)], style: style)], pin: pin, transform: [0, -1, 1, 0], group: 1))
        }
        func line(from: Double, to: Double, x: Double, dashed: Bool) {
            guard from - to > 2 else { return }
            var s = Figure.Shape(kind: .line, points: [[x, from], [x, to]], dashed: dashed ? true : nil, width: 0.6, color: "#1A1A1A")
            s.group = 1
            figure.shapes.append(s)
        }
        // 字从下往上念，虚线在每个字的地方断开
        let letters = note.map(String.init), step = length / Double(letters.count + 1)
        var from = bottom
        for (i, c) in letters.enumerated() {
            let y = bottom - step * Double(i + 1)
            write(c, x: lineX, y: y, pin: [0.5, 0.5])
            line(from: from, to: y + size * 0.9, x: lineX, dashed: true)
            from = y - size * 0.9
        }
        line(from: from, to: bottom - length, x: lineX, dashed: true)
        let fields = fields.filter { !$0.isEmpty }
        // 填写项平分整条，每项最长 60 毫米
        let slot = min(length / Double(max(fields.count, 1)), 60 * k)
        var y = bottom - (length - slot * Double(fields.count)) / 2
        for field in fields {
            write(field + "：", x: fieldX, y: y, pin: [0, 0.5])
            line(from: y - size * Double(field.count + 1), to: y - slot + size, x: fieldX + size * 0.5, dashed: false)
            y -= slot
        }
        figure.texts = texts
        return figure
    }
}

public extension Document {
    /// 把密封线放进页面背景，排版和导出 Word 前用。
    func applyingSeal() -> Document {
        guard let seal = page.seal, !paragraphs.isEmpty else { return self }
        var copy = self
        copy.figures[PageSeal.name] = seal.figure(on: page)
        let own = paragraphs[0].section ?? PageSeal.name
        if copy.sections[own] == nil { copy.sections[own] = PageSection() }
        copy.paragraphs[0].section = own
        if seal.everyPage {
            for key in copy.sections.keys {
                copy.sections[key]!.every.append(PageSeal.name)
                copy.sections[key]!.first?.append(PageSeal.name)
                copy.sections[key]!.even?.append(PageSeal.name)
            }
        } else { copy.sections[own]!.first = (copy.sections[own]!.first ?? copy.sections[own]!.every) + [PageSeal.name] }
        return copy
    }
}
