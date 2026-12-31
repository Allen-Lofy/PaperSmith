import CoreBase
import HostMac
import XCTest
@testable import EduLayout
@testable import EduCore

/// 字距、相邻留空和行高的规则。期望值都是从 EE 2.0.8 导出的 PDF 里量的，样本在 audit/ee-pairs，单位是字高或磅。
final class MeasuredRulesTests: CoreTestCase {
    private let mm = 72 / 25.4
    private static let map: WsdMap = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources/wsd.json")
        return try! JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: url))
    }()
    private func math(_ s: String) -> Inline { .text(s, .math) }
    private func text(_ s: String) -> Inline { .text(s, .normal) }
    private func vector(_ s: String) -> Inline { .accent(.arrow, [math(s)]) }
    private func paragraph(_ content: [Inline], _ change: (inout ParagraphStyle) -> Void = { _ in }) -> Paragraph {
        var p = Paragraph(kind: .body, content: content, style: ParagraphStyle())
        (p.style.size, p.style.lineSpacing, p.style.isCompact) = (10.5, 1.5, false)
        change(&p.style)
        return p
    }
    private func reopened(_ paragraphs: [Paragraph]) throws -> Document {
        try Document.wsd(Document(name: "测", paragraphs: paragraphs, styles: ParagraphStyleTable()).wsdData(map: Self.map), name: "测", map: Self.map)
    }
    private func lines(_ doc: Document) -> [LaidLine] { LayoutEngine().layout(doc, edition: doc.edition).pages.flatMap(\.lines) }
    /// 夹在“国”和“国”两行中间的一段，各行基线之间的距离
    private func gaps(_ p: Paragraph) throws -> [Double] {
        let y = try lines(reopened([paragraph([text("国")]) { $0 = p.style; ($0.before, $0.after, $0.frame, $0.fill) = (0, 0, nil, nil) }, p, paragraph([text("国")]) { $0 = p.style; ($0.before, $0.after, $0.frame, $0.fill) = (0, 0, nil, nil) }])).map { Double($0.baseline) }
        return zip(y.dropFirst(), y).map { $0 - $1 }
    }
    /// “中…文”从头到“文”的宽度
    private func width(_ content: [Inline]) -> Double {
        var style = ParagraphStyle()
        style.size = 20
        return Double(MathTypesetter(style: style, hex: "#000000").box([text("中")] + content + [text("文")], size: 20).width) / 20 - 1
    }
    private func check(_ cases: [(String, [Inline], Double)], _ accuracy: Double = 0.004, line: UInt = #line) {
        for (name, content, expected) in cases { XCTAssertEqual(width(content), expected, accuracy: accuracy, name, line: line) }
    }

    // MARK: 横向

    /// 斜体字母两两相连有字距；向量、上下标跟在伸出格子的字母后面时另外让开
    func testLetterPairs() {
        check([
            ("PA", [math("PA")], 2.697), ("VA", [math("VA")], 2.760), ("TA", [math("TA")], 2.721), ("AB", [math("AB")], 2.831), ("LT", [math("LT")], 2.621), ("DA", [math("DA")], 2.800),
            ("向量AB", [vector("AB")], 2.857), ("向量BC", [vector("BC")], 2.858), ("向量AM", [vector("AM")], 3.139), ("向量PA", [vector("PA")], 2.697),
            ("E²", [math("E"), .script(sup: [math("2")], sub: nil)], 2.435), ("V₁", [math("V"), .script(sup: nil, sub: [math("1")])], 2.231), ("P₁²", [math("P"), .script(sup: [math("2")], sub: [math("1")])], 2.356),
            ("aᵀ", [math("a"), .script(sup: [math("T")], sub: nil)], 2.333), ("N*", [math("N"), .script(sup: [math("*")], sub: nil)], 2.477),
        ])
    }

    /// 右括号后面再开括号留 0.18 字；正文里的半角括号贴着公式
    func testBracketNeighbors() {
        check([
            (")(", [math("x)(x")], 3.441), ("}{", [math("x}{x")], 3.679), (")a", [math("x)ax")], 3.413), ("|(", [math("x|(x")], 3.150), ("′(", [math("x′(x")], 3.310),
            ("a²(", [math("a"), .script(sup: [math("2")], sub: nil), math("(b)")], 3.432), ("√(", [.root(index: nil, body: [math("a")]), math("(a)")], 4.072),
            ("(A)", [text("("), math("A"), text(")")], 2.433), ("(-1)", [text("("), math("-1"), text(")")], 2.905), ("(A甲)", [text("("), math("A"), text("甲)")], 3.612), ("（A）", [text("（"), math("A"), text("）")], 3.767),
        ])
    }

    /// 填空线两边的空和公式的间距只算一次，标点紧跟着
    func testBlankNeighbors() {
        let blank = Inline.blank(3)
        check([
            ("8空", [math("8"), blank], 5.059), ("空8", [blank, math("8")], 5.059), ("=空", [math("a="), blank], 6.258), ("空，", [blank, text("，")], 5.379), ("，空", [text("，"), blank], 5.559),
            ("（空）", [text("（"), blank, text("）")], 6.200), ("(空)", [math("("), blank, math(")")], 5.337), ("空空", [blank, blank], 7.758), ("空分式", [blank, .fraction([math("1")], [math("2")])], 5.658), ("空.", [blank, math(".")], 4.882),
        ])
    }

    /// 单个字母上的符号大小固定，占宽只在字母很窄时变大；多个字母上的线不随字母高低变化
    func testLetterMarks() throws {
        let size = 10.0
        func rise(_ item: Inline) -> [Double] {
            func row(_ item: Inline) -> Paragraph { paragraph([text("中"), item, text("文")]) { ($0.size, $0.lineSpacing) = (size, 1) } }
            let y = try! lines(reopened([row(math("a")), row(item), row(math("a"))])).map { Double($0.baseline) / size }
            return [y[1] - y[0], y[2] - y[1]]
        }
        for c in ["a", "A", "f", "g", "i"] { XCTAssertEqual(rise(.accent(.bar, [math(c)]))[0], 1.10, accuracy: 0.004, c) }
        XCTAssertEqual(rise(.accent(.bar, [math("AB")]))[0], 1.155, accuracy: 0.004)
        XCTAssertEqual(rise(.accent(.bar, [math("xy")]))[0], 1.054, accuracy: 0.004)
    }

    /// 普通字体里、没有公式标志的 ∅、⊆ 是普通字符，两边不留空
    func testPlainSymbols() throws {
        var format = TextFormat()
        format.latinFont = nil
        let doc = try reopened([paragraph([math("∅"), text("和"), math("⊆")])])
        XCTAssertTrue(try XCTUnwrap(doc.source).plainSymbols(in: doc.paragraphs[0]).isEmpty, "自己写的公式符号带标志")
        var setter = MathTypesetter(style: ParagraphStyle(), hex: "#000000")
        let content = [text("国"), math("⊆"), text("国")], spaced = setter.box(content, size: 10).width
        setter.plainSymbols = [1]
        XCTAssertLessThan(setter.box(content, size: 10).width, spaced - 3)
    }

    /// 多重积分、带圈积分的占宽；没有上下限的求和号也是大号
    func testIntegralWidths() {
        func sign(_ s: String, _ over: String? = nil, _ under: String? = nil, _ stacked: Bool = false) -> [Inline] {
            [.operation(s, over: over.map { [math($0)] }, under: under.map { [math($0)] }, body: [math("m")], stacked: stacked)]
        }
        check([
            ("∫", sign("∫"), 3.235), ("∫旁", sign("∫", "b", "a"), 3.56), ("∬", sign("∬"), 3.533), ("∬旁", sign("∬", "b", "a"), 3.86), ("∮", sign("∮"), 3.435), ("∮旁", sign("∮", "b", "a"), 3.66),
            ("∑", sign("∑"), 3.70), ("∑叠", sign("∑", "b", "a", true), 3.70),
        ], 0.012)
    }

    // MARK: 竖向

    /// 段前、段后和底框的内边距连同线宽，都向下取整到 0.04 毫米
    func testSpacingGrid() throws {
        for (v, expected) in [(0.1, 15.96), (0.3, 16.53), (0.7, 17.66), (1.3, 19.36)] {
            XCTAssertEqual(try gaps(paragraph([text("丙")]) { $0.before = v * mm })[0], expected, accuracy: 0.03, "段前 \(v)")
            XCTAssertEqual(try gaps(paragraph([text("丙")]) { $0.after = v * mm })[1], expected, accuracy: 0.03, "段后 \(v)")
        }
        let framed = try gaps(paragraph([text("丙")]) { $0.frame = Frame(); ($0.frame!.width, $0.frame!.radius, $0.padding, $0.paddingY) = (0.2 * mm, 0, mm, 0.3 * mm) })
        XCTAssertEqual(framed[0], 17.10, accuracy: 0.03)
        XCTAssertEqual(framed[1], 17.09, accuracy: 0.03)
    }

    /// 存成 .wsd 时挑一个能落回同一格的百分数
    func testSpacingSurvivesFile() throws {
        for size in [9.0, 10.5, 14] {
            for v in stride(from: 0.3, through: 12, by: 0.7) {
                let doc = try reopened([paragraph([text("丙")]) { ($0.size, $0.before, $0.after) = (size, v, v) }])
                // 字大时一个百分点比一格还大，最多差一格
                XCTAssertEqual(LayoutEngine.gridded(doc.paragraphs[0].style.before), LayoutEngine.gridded(v), accuracy: size < 11.3 ? 0.001 : 0.114, "\(size) 磅字，段前 \(v)")
            }
        }
    }

    /// 选项字母也撑行高：并排时看每行，单列时看上一项最后一个字
    func testOptionRows() throws {
        func options(_ items: [[Inline]]) -> [Inline] { items.flatMap { [Inline.option] + $0 } }
        let half = String(repeating: "若", count: 12), long = String(repeating: "若", count: 30)
        let cases: [(String, [[Inline]], [Double])] = [
            ("四列字", [[text("若")], [text("丙")], [text("丁")], [text("戊")]], [15.74, 16.34]),
            ("四列向量", [[vector("a")], [vector("b")], [vector("c")], [vector("d")]], [17.99, 16.52]),
            ("两列字", [[text(half)], [text(half)], [text(half)], [text(half)]], [15.74, 16.33, 16.34]),
            ("两列首项向量", [[vector("a")], [text(half)], [vector("a")], [text(half)]], [17.99, 18.78, 16.34]),
            ("单列字", [[text(long)], [text(long)], [text(long)], [text(long)]], [15.74, 16.52, 15.74, 15.74, 15.74]),
        ]
        for (name, items, expected) in cases {
            let found = try gaps(paragraph(options(items)) { $0.latinFont = "Times New Roman" })
            XCTAssertEqual(found.count, expected.count, name)
            for (a, b) in zip(found, expected) { XCTAssertEqual(a, b, accuracy: 0.04, name) }
        }
    }

    /// 求和号下面、没有主体的嵌套下标各有自己的占高
    func testNestedScripts() throws {
        let one = Inline.script(sup: nil, sub: [math("1")])
        func sum(_ under: [Inline]) -> Inline { .operation("∑", over: nil, under: under, body: [math("S")], stacked: true) }
        for (name, item, expected) in [("i", [sum([math("i")])], 25.21), ("i₁", [sum([math("i"), one])], 26.71), ("p", [sum([math("p")])], 24.87)] {
            XCTAssertEqual(try gaps(paragraph([text("国")] + item))[1], expected, accuracy: 0.12, name)
        }
        XCTAssertEqual(try gaps(paragraph([text("国"), math("S"), .script(sup: nil, sub: [one])]) { $0.size = 10 })[1], 20.94, accuracy: 0.1)
    }

    /// 段尾接表格时，表格所在行的高度看表格前最后一个字
    func testTableAfterText() throws {
        func gap(_ content: [Inline]) throws -> Double {
            let cell = Table.Cell(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [paragraph([text("格")]) { ($0.size, $0.lineSpacing) = (10, 1) }])
            let y = try lines(reopened([paragraph([text("国")]) { $0.size = 10 }, paragraph(content + [.table(Table(widths: [100], heights: [20], cells: [cell]))]) { $0.size = 10 }, paragraph([text("国")]) { $0.size = 10 }]))
            return Double(y.last!.baseline - y[0].baseline)
        }
        XCTAssertEqual(try gap([text("甲")]) - gap([math("a")]), 0.54, accuracy: 0.6, "两种结尾只差一格左右")
        XCTAssertGreaterThan(try gap([text("甲"), .accent(.bar, [math("A")])]), try gap([math("a")]))
    }

    /// 居中、靠右的行里有制表符时，整行右移的量取整到 7.5 毫米
    func testCenteredTabs() throws {
        for (count, tabs) in [(3, 1), (5, 2), (8, 1)] {
            let p = paragraph([text(String(repeating: "国", count: count))] + Array(repeating: Inline.tab, count: tabs) + [text("格格格格")]) { $0.align = .center }
            var left = p
            left.style.align = .left
            let doc = try reopened([left, p]), layout = LayoutEngine().layout(doc, edition: doc.edition)
            func start(_ n: Int) throws -> Double { Double(try XCTUnwrap(layout.rect(of: Caret(paragraph: n, offset: 0))).rect.minX) }
            let shift = try start(1) - start(0), unit = 7.5 * mm
            XCTAssertGreaterThan(shift, unit)
            XCTAssertEqual(shift / unit, (shift / unit).rounded(), accuracy: 0.002)
        }
    }

    /// 仿宋没有粗体，加粗时把笔画描粗
    func testBoldWithoutBoldFace() throws {
        try XCTSkipUnless(isInstalled("STFangsong"), "没装华文仿宋")
        let cache = FontCache.shared
        XCTAssertGreaterThan(cache.font("STFangsong", 20, bold: true).thickness, 0)
        XCTAssertEqual(cache.font("STFangsong", 20).thickness, 0)
        XCTAssertEqual(cache.font("Songti SC", 20, bold: true).thickness, 0)
    }

    /// 小于等于、大于等于用斜线的字形，内容不变
    func testSlantedSigns() {
        XCTAssertEqual(MathTypesetter.drawn["≤"], "⩽")
        XCTAssertEqual(MathTypesetter.drawn["≥"], "⩾")
    }

    // MARK: 选项（样本在 audit/ee-options）

    private let grid = 0.16 * 72 / 25.4
    private func options(_ content: [Inline], columns: Int?, _ change: (inout ParagraphStyle) -> Void = { _ in }) -> Paragraph {
        var p = paragraph((0..<4).flatMap { _ in [Inline.option] + content }, change)
        p.optionColumns = columns
        return p
    }

    /// 紧凑时选项字母只按自己的字体补足；不紧凑的单列，全是公式就不按汉字垫高
    func testOptionRowHeights() throws {
        for (compact, columns, expected) in [(true, 4, [32.0, 36]), (true, 2, [32, 34, 36]), (false, 1, [33.4, 35.2, 34.7, 34.7, 35.9])] {
            let found = try gaps(options([math("2")], columns: columns) { $0.isCompact = compact })
            XCTAssertEqual(found.count, expected.count)
            for (a, b) in zip(found, expected) { XCTAssertEqual(a / grid, b, accuracy: 0.15, "紧凑 \(compact) \(columns) 列") }
        }
        // 有汉字的照旧
        for (a, b) in zip(try gaps(options([text("若")], columns: 2) { $0.isCompact = true }), [34.0, 36, 36]) { XCTAssertEqual(a / grid, b, accuracy: 0.15) }
    }

    /// 图的左边放得下第一个选项就排左边，放不下才去右边，和哪边宽无关
    func testOptionsPreferLeftOfFigure() throws {
        for (gap, count, isLeft) in [(20.0, 1, false), (24, 1, true), (40, 6, false), (50, 6, true), (60, 12, false), (80, 12, true)] {
            var figure = Figure(width: 90, height: 60, shapes: [.init(kind: .polygon, points: [[1, 1], [89, 1], [89, 59], [1, 59]])])
            (figure.offset, figure.side, figure.wraps) = ([gap, 18], .left, true)
            var doc = Document(name: "测", paragraphs: [Paragraph(kind: .body, content: [.figure("图"), text("题")], style: ParagraphStyle()),
                                                       Paragraph(kind: .options, content: (0..<4).flatMap { _ in [Inline.option, math(String(repeating: "2", count: count))] }, style: ParagraphStyle())], styles: ParagraphStyleTable())
            doc.figures["图"] = figure
            let found = lines(try Document.wsd(doc.wsdData(map: Self.map), name: "测", map: Self.map))
            XCTAssertEqual((found[1].spots.first?.x ?? 0) < found[1].origin + 30, isLeft, "左空 \(gap)，每项 \(count) 个数字")
        }
    }

    /// 几行留白到栏底只看第一行放不放得下，和总行数无关
    func testAnswerRoomIsCutAtColumnEnd() throws {
        func last(_ rest: Double, rows: Double) throws -> (page: Int, y: CGFloat) {
            var tall = paragraph([text("国")]), room = paragraph([]), end = paragraph([text("后")])
            tall.style.isCompact = true; end.style.isCompact = true
            (room.kind, room.style.lineSpacing, room.style.isCompact) = (.space, 1, true)
            (room.style.minimumHeight, room.style.firstRowRise) = (22 * rows, 15)
            var doc = Document(name: "测", paragraphs: [tall, room, end], styles: ParagraphStyleTable())
            tall.style.minimumHeight = (doc.page.height - doc.page.top - doc.page.bottom) * mm - rest
            doc.paragraphs[0] = tall
            let layout = LayoutEngine().layout(doc)
            let page = layout.pages.lastIndex { !$0.lines.isEmpty }!
            return (page, layout.pages[page].lines.last!.frame.minY)
        }
        for rows in [2.0, 3, 4] {
            let kept = try last(30, rows: rows), moved = try last(8, rows: rows)
            XCTAssertEqual(kept.page, 1)
            XCTAssertEqual(moved.page, 1)
            XCTAssertEqual(moved.y - kept.y, 22 * rows, accuracy: 1, "\(rows) 行")
        }
    }

    /// 横线每行一条，左右到栏的两边，存进 .wsd 再读回来不变
    func testRowLines() throws {
        let line = RowLine(color: "#A3A3A3", dash: [6, 3])
        var p = paragraph([text(String(repeating: "国", count: 60))]) { $0.leftIndent = 2 }
        p.style.rowLine = line
        let doc = try Document.wsd(Document(name: "测", paragraphs: [p], styles: ParagraphStyleTable()).wsdData(map: Self.map), name: "测", map: Self.map)
        XCTAssertEqual(doc.paragraphs[0].style.rowLine, line)
        XCTAssertEqual(try JSONDecoder().decode(ParagraphStyle.self, from: JSONEncoder().encode(p.style)).rowLine, line)
        let found = lines(doc)
        XCTAssertEqual(found.count, 2)
        for row in found {
            let strokes = row.ops.compactMap { op -> CGRect? in if case .stroke(let path, _, _, _, _, _) = op { path.boundingBox } else { nil } }
            XCTAssertEqual(strokes.count, 1)
            XCTAssertEqual(strokes[0].minY, row.frame.maxY, accuracy: 0.01)
            XCTAssertEqual(strokes[0].minX, row.origin, accuracy: 0.01)
        }
        // 去掉横线也写得回去
        var plain = doc
        plain.paragraphs[0].style.rowLine = nil
        XCTAssertNil(try Document.wsd(plain.wsdData(), name: "测", map: Self.map).paragraphs[0].style.rowLine)
    }

    /// 行高按 1/400 毫米的整数算，字号、半个行距各舍一次零头。数字是 EE 里相邻两行的距离，单位 1/400 毫米（audit/ee-fill 的 sizes）
    func testRowHeightInWholeUnits() {
        let measured: [(Double, Double)] = [(9, 1902.5), (10, 2114.5), (10.5, 2220.5), (12, 2538.6), (14, 2960.7), (16, 3384.8), (18, 3806.9), (20, 4232), (24, 5078.2), (36, 7617.8)]
        for (size, units) in measured {
            var style = ParagraphStyle()
            (style.size, style.lineSpacing, style.isCompact) = (size, 1.5, false)
            let box = Box(width: 10, ascent: size * Rise.standard.ascent, descent: size * Rise.standard.descent, rise: .standard)
            XCTAssertEqual(box.height(in: style) * 400 / mm, units, accuracy: 1, "\(size) 磅")
        }
    }

    /// 填空：横线高低固定，往下伸的答案整个抬高；填空按公式字体算行高（audit/ee-fill，10.5 磅，1.5 倍行距）
    func testBlanks() throws {
        let half = Inline.fraction([math("1")], [math("2")], nil)
        // 答案、和上一行的距离、和下一行的距离，单位磅
        for (name, answer, above, below) in [("空", [], 15.74, 16.3), ("分式", [half], 24.7, 15.88)] as [(String, [Inline], Double, Double)] {
            let gap = try gaps(paragraph([text("为"), .fill(3, answer), text("后")]))
            XCTAssertEqual(gap[0], above, accuracy: 0.1, name)
            XCTAssertEqual(gap[1], below, accuracy: 0.1, name)
        }
        for answer in [[math("2")], [half], [.root(index: nil, body: [half])]] as [[Inline]] {
            let line = try XCTUnwrap(lines(reopened([paragraph([text("为"), .fill(3, answer), text("后")])])).first)
            let rules = line.ops.compactMap { op -> CGRect? in if case .rule(let r, _) = op { r } else { nil } }
            let blank = try XCTUnwrap(rules.max { $0.midY < $1.midY })
            XCTAssertEqual((blank.midY - line.baseline) / 10.5, 0.172, accuracy: 0.003)
        }
    }

    /// 分子里的字母带不带上标，往下伸的部分都一样
    func testNumeratorDepthIgnoresScripts() throws {
        func rise(_ top: [Inline]) throws -> Double { try gaps(paragraph([text("为"), .fraction(top, [math("2")], nil)]))[0] }
        let square = Inline.script(sup: [math("2")], sub: nil)
        XCTAssertEqual(try rise([math("y"), square]) - rise([math("y")]), 0.12 * 10.5, accuracy: 0.05)
        XCTAssertEqual(try rise([math("x"), square]) - rise([math("x")]), 0.12 * 10.5, accuracy: 0.05)
    }
}
