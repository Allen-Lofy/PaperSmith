import CoreBase
import HostMac
import XCTest
@testable import EduLayout
@testable import EduCore

/// 按 EE 画面量出来的排版规则。
final class AlignmentTests: CoreTestCase {
    private func paragraph(_ text: String, _ kind: ParagraphKind = .body, change: (inout ParagraphStyle) -> Void = { _ in }) -> Paragraph {
        var p = Paragraph(kind: kind, content: Markup().parse(text), style: ParagraphStyle())
        change(&p.style)
        return p
    }
    private func document(_ paragraphs: [Paragraph]) -> Document { Document(name: "测", paragraphs: paragraphs, styles: ParagraphStyleTable()) }
    private func x(_ layout: DocumentLayout, _ paragraph: Int, _ offset: Int) throws -> CGFloat {
        try XCTUnwrap(layout.rect(of: Caret(paragraph: paragraph, offset: offset))).rect.minX
    }

    /// 同一对前后参照行之间只换一个公式，对照 EE 导出 PDF 的基线。
    func testVectorSpacing() throws {
        for size in [10.5, 14.0] {
            func row(_ body: Inline) -> Paragraph {
                var p = paragraph("") { $0.size = size; $0.lineSpacing = 1.5; $0.isCompact = false }
                p.content = [.text("中", .normal), body, .text("文", .normal)]
                return p
            }
            let a = Inline.text("a", .math), vector = Inline.accent(.arrow, [a])
            let pair = Inline.accent(.arrow, [.text("AB", .math)])
            let cases: [(Inline, Double, Double)] = [
                (vector, 1.09, 0.18), (.accent(.bar, [a]), 0.921, 0.18), (.accent(.hat, [a]), 0.971, 0.18),
                (.fence(left: "|", right: "|", rows: [[vector]]), 1.09, 0.38),
                (.fence(left: "(", right: ")", rows: [[vector]]), 1.09, 0.38),
                (.fence(left: "|", right: "|", rows: [[pair]]), 0.977, 0.38),
            ]
            for (body, up, down) in cases {
                let doc = document([row(a), row(body), row(a)])
                let page = try XCTUnwrap(LayoutEngine().layout(doc, edition: doc.edition).pages.first)
                let y = page.lines.map(\.baseline)
                guard y.count == 3 else { return XCTFail("参照行数不符") }
                XCTAssertEqual((y[1] - y[0]) / size, up + 0.68, accuracy: 0.004)
                XCTAssertEqual((y[2] - y[1]) / size, down + 1.374, accuracy: 0.006)
            }
        }
    }

    /// 2024 模板跟踪训练 1.1 只去掉箭头，EE 导出的基线前移 2.26 磅。
    func testLabelDoesNotClipVector() {
        var style = ParagraphStyle()
        (style.size, style.lineSpacing, style.isCompact) = (10.5, 1.5, false)
        var line = Box(width: 80, ascent: 10.5 * 0.874, descent: 1.89)
        line.label = (11.6, 3.8)
        let plain = line.placement(in: style)
        line.ascent = 10.5 * 1.09
        let vector = line.placement(in: style)
        XCTAssertEqual(vector.baseline - plain.baseline, 2.26, accuracy: 0.02)
        XCTAssertEqual(vector.height - plain.height, 2.26, accuracy: 0.02)
    }

    /// 默认数学字体。参照 EE 的导出页分别检查分子、分母和嵌套分式。
    func testFractionMeasurements() {
        let setter = MathTypesetter(style: ParagraphStyle(), hex: "#000000")
        let a = Inline.text("a", .math), b = Inline.text("b", .math), y = Inline.text("y", .math)
        let fraction = Inline.fraction([a], [b])
        let cases: [(Inline, Double, Double)] = [
            (fraction, 1.180, 0.613), (.fraction([y], [a]), 1.324, 0.577),
            (.fraction([a], [y]), 1.180, 0.732), (.fraction([fraction], [a]), 2.211, 0.577),
            (.fraction([a], [fraction]), 1.180, 1.619),
            (.fence(left: "(", right: ")", rows: [[fraction]]), 1.211, 0.613),
        ]
        for size in [10.5, 14.0, 20.0] {
            for (body, up, down) in cases {
                let box = setter.box([body], size: size)
                XCTAssertEqual(box.ascent / size, up, accuracy: 0.005)
                XCTAssertEqual(box.descent / size, down, accuracy: 0.005)
            }
            let bars = setter.box([.fence(left: "|", right: "|", rows: [[a]])], size: size)
            XCTAssertEqual(bars.descent / size, 0.223, accuracy: 0.003)
        }
    }

    func testLongFractionRule() {
        let setter = MathTypesetter(style: ParagraphStyle(), hex: "#000000")
        let box = setter.box([.fraction([.text("12", .math)], [.text("34", .math)])], size: 20)
        guard case .rule(let rect, _)? = box.ops.last else { return XCTFail("没有分数线") }
        XCTAssertEqual(rect.minX, 2, accuracy: 0.01)
        XCTAssertEqual(rect.width, 26, accuracy: 0.01)
        XCTAssertEqual(rect.midY, -6, accuracy: 0.01)
        XCTAssertEqual(rect.height, 0.8, accuracy: 0.01)
    }

    /// 由标号后的第一个光标位置检查 3:1、1:3 和跨格制表位。
    func testOptionColumnStarts() throws {
        func positions(_ lengths: [Int], tab: Bool = false) throws -> [CGFloat] {
            var p = paragraph("", .options), offsets: [Int] = []
            p.content = []
            for (i, length) in lengths.enumerated() {
                p.content.append(.option)
                offsets.append(p.content.length)
                if tab && i == 0 { p.content += [.text("文", .normal), .tab] }
                p.content.append(.text(String(repeating: "2", count: length), .math))
            }
            let layout = LayoutEngine().layout(document([p]))
            let cell = (layout.pages[0].content.width - 10) / 4
            let first = try x(layout, 0, offsets[0])
            return try offsets.map { (try x(layout, 0, $0) - first) / cell }
        }
        for (values, expected) in [([38,1,1,1], [0,3,0,3]), ([1,41,1,1], [0,1,0,1]), ([1,1,1,19], [0,2,0,2])] {
            XCTAssertEqual(try positions(values).map { Int($0.rounded()) }, expected)
        }
        XCTAssertEqual(try positions([6,1,1,1], tab: true).map { Int($0.rounded()) }, [0,2,3,0])
    }

    /// 对照“出书模板”第 9 页末尾的右引号。数学逗号和普通逗号的留空不同。
    func testCompressedQuoteBeforeMath() {
        var style = ParagraphStyle()
        style.cjkFont = "Songti SC"
        style.latinFont = "Songti SC"
        var setter = MathTypesetter(style: style, hex: "#000000")
        func width(_ text: String) -> CGFloat {
            setter.box(Markup().parse(text), size: 10).width
        }
        setter.metrics.halfPunctuation = true
        let comma = width("甲”$,$乙")
        XCTAssertEqual(comma, 35.32, accuracy: 0.05)
        XCTAssertEqual(width("甲”,乙"), 30.48, accuracy: 0.05)
        XCTAssertEqual(width("甲。“乙"), 35.6, accuracy: 0.05)
        XCTAssertEqual(width("甲。”乙"), 30.48, accuracy: 0.05)
        XCTAssertEqual(width("甲”$A$乙"), 36.74, accuracy: 0.05)
        setter.metrics.halfPunctuation = false
        XCTAssertEqual(width("甲”$,$乙"), comma, accuracy: 0.01)
        XCTAssertEqual(width("甲”,乙"), 35, accuracy: 0.05)
    }

    func testCompressedTitleMarks() throws {
        let fonts = [("STFangsong",0.525,0.533), ("Kaiti SC",0.599,0.596)].filter { MacHost.shared.face($0.0, bold: false, italic: false).isExact }
        // 这两种字体要在“字体册”里另外下载，不是每台 Mac 都有
        try XCTSkipIf(fonts.isEmpty, "没装华文仿宋、楷体")
        for (family, open, close) in fonts {
            var style = ParagraphStyle()
            style.cjkFont = family
            var setter = MathTypesetter(style: style, hex: "#000000")
            setter.metrics.halfPunctuation = true
            for (text, factor) in [("《",open),("》",close)] {
                XCTAssertEqual(setter.box([.text(text,.normal)], size: 14).width, 14 * factor, accuracy: 0.01)
            }
        }
    }

    func testMathDotsAndMinusWidths() {
        let setter = MathTypesetter(style: ParagraphStyle(), hex: "#000000")
        func width(_ s: String) -> CGFloat { setter.box([.text(s, .math)], size: 10).width }
        XCTAssertEqual(width("A∙B") - width("A·B"), 3.6, accuracy: 0.01)
        XCTAssertEqual(width("A⋅B") - width("A·B"), 3.65, accuracy: 0.01)
        XCTAssertEqual(width("A-B") - width("A−B"), 0.31, accuracy: 0.01)
        // 小数点在 FS Math Type 里宽 0.323 个字
        XCTAssertEqual(width("0.3"), 13.23, accuracy: 0.01)
        XCTAssertEqual(setter.box(Markup().parse("甲$.$乙"), size: 10).width, 25.03, accuracy: 0.05)
    }

    /// 行内连续波浪线合并为单条路径（无字符接缝），跨行后第二行相位归零且首折向上
    func testWavePhaseAcrossCharacters() {
        var fmt = TextFormat()
        (fmt.underline, fmt.underlineStyle, fmt.underlineColor) = (true, 13, "#E02020")
        var p = paragraph("")
        p.content = [.styled(String(repeating: "甲乙丙丁戊己庚辛", count: 8), .normal, fmt)]
        let lines = LayoutEngine().layout(document([p])).pages[0].lines
        XCTAssertGreaterThanOrEqual(lines.count, 2)
        for line in lines.prefix(2) {
            let strokes = line.ops.compactMap { op -> (DrawPath, CGFloat)? in
                guard case .stroke(let path, let w, let ink, _, _, _) = op, ink.hex == "#E02020" else { return nil }
                return (path, w)
            }
            XCTAssertEqual(strokes.count, 1, "同一行连续下划线应合并为 1 条路径")
            var pts: [CGPoint] = []
            for step in strokes[0].0.steps { switch step { case .move(let p), .line(let p): pts.append(p); default: break } }
            XCTAssertGreaterThan(pts.count, 10)
            XCTAssertLessThan(pts[1].y, pts[0].y, "每行波浪线应相位归零并先向上折")
        }
    }

    /// 16 种下划线笔宽整数截断、同行 `< 1 pt` 合并 / `>= 1 pt` 断开，以及编号留空与标点压缩
    func testUnderlineRoundingMergingAndNumberingGap() {
        let unit: CGFloat = 400.0 * 25.4 / 72.0
        func penOf(_ style: UInt8, size: CGFloat) -> CGFloat {
            var b = Box(width: 40)
            b.underline(style, size: size, ink: Ink("#E02020"))
            guard case .stroke(_, let w, _, _, _, _)? = b.ops.first else { return -1 }
            return w
        }
        // 7.5pt: H=750, w1=50; 粗线 round(50*1.8)=90, 细波浪 50>>1=25
        XCTAssertEqual(penOf(0, size: 7.5), 50 / unit, accuracy: 0.0005)
        XCTAssertEqual(penOf(2, size: 7.5), 90 / unit, accuracy: 0.0005)
        XCTAssertEqual(penOf(13, size: 7.5), 25 / unit, accuracy: 0.0005)
        // 24pt: H=2400, w1=160; 粗线 288
        XCTAssertEqual(penOf(0, size: 24), 160 / unit, accuracy: 0.0005)
        XCTAssertEqual(penOf(2, size: 24), 288 / unit, accuracy: 0.0005)

        // 同行混排字号：10.5pt + 11.0pt（差 0.5pt < 1pt）合并为 1 段；10.5pt + 11.5pt（差 1.0pt）拆为 2 段
        func mixSegCount(_ bSize: Double) -> Int {
            var f1 = TextFormat(); (f1.underline, f1.underlineStyle, f1.underlineColor) = (true, 0, "#E02020")
            var f2 = f1; f2.size = bSize
            var p = paragraph("")
            p.content = [.styled("甲乙", .normal, f1), .styled("丙丁", .normal, f2)]
            return LayoutEngine().layout(document([p])).pages[0].lines[0].ops.filter {
                if case .stroke(_, _, let ink, _, _, _) = $0 { return ink.hex == "#E02020" } else { return false }
            }.count
        }
        XCTAssertEqual(mixSegCount(11.0), 1)
        XCTAssertEqual(mixSegCount(11.5), 2)

        // 编号留空不叠加中西文间距，且编号内全角标点始终走压缩
        let engine = LayoutEngine()
        var p0 = paragraph("甲乙丙")
        p0.item = .number
        p0.style.numberFormat = NumberFormat(numerals: .arabic, prefix: "", suffix: ".")
        p0.style.numberFormat.gap = 0
        var p20 = p0; p20.style.numberFormat.gap = 0.2
        XCTAssertEqual(engine.numberWidth(of: p20, "1.") - engine.numberWidth(of: p0, "1."), 10.5 * 0.2, accuracy: 0.02)
        // 全角括号编号在非半角标点文档下也应压缩（宽 < 2.5 em）
        var pp = paragraph("甲乙丙")
        pp.item = .number
        pp.style.numberFormat = NumberFormat(numerals: .arabic, prefix: "（", suffix: "）")
        pp.style.numberFormat.gap = 0
        XCTAssertLessThan(engine.numberWidth(of: pp, "（1）"), 10.5 * 1.65)
    }

    /// 紧凑时高的公式先占用行距，否则行距总是另加
    func testCompactLineHeight() {
        var style = ParagraphStyle()
        (style.size, style.lineSpacing) = (10, 1.5)
        let text = Box(width: 10, ascent: 8.6, descent: 1.4), tall = Box(width: 10, ascent: 10.6, descent: 3.4)
        XCTAssertEqual(tall.height(in: style), text.height(in: style), accuracy: 0.8)
        style.isCompact = false
        // 行高按 1/400 毫米的整数算，会少一两个单位
        XCTAssertEqual(text.height(in: style), 15, accuracy: 0.02)
        XCTAssertEqual(tall.height(in: style), 19, accuracy: 0.02)
    }

    /// 最小行高分上下两半，各自按 64 个单位向下取整。数据来自 EE 里汉字和公式混排的行
    func testMinimumHeightGrid() {
        let line = Box(width: 10, ascent: 8, descent: 1, rise: Rise.union(.standard, .math))
        for (units, steps) in [(2700, 43), (2800, 44), (2870, 45), (2960, 47), (3060, 48), (3120, 49), (2880, 45)] as [(Double, Double)] {
            var style = ParagraphStyle()
            (style.size, style.lineSpacing, style.minimumHeight) = (10, 1, units / 400 * 72 / 25.4)
            XCTAssertEqual(line.height(in: style), steps * 64 / 400 * 72 / 25.4, accuracy: 0.001, "\(units)")
        }
    }

    /// 比文字高的花边撑开一行：先减去一行字的行距，再按整个高度加行距，上下各按 0.16 毫米取整（在 EE 里量过 16、30 磅高，四种行距）
    func testLabelHeight() {
        var style = ParagraphStyle()
        (style.size, style.lineSpacing, style.isCompact) = (10, 1.5, false)
        var line = Box(width: 10, ascent: 8.74, descent: 1.26)
        let plain = line.height(in: style)
        line.label = (6, 3)
        XCTAssertEqual(line.height(in: style), plain, accuracy: 0.02)
        line.label = (20, 10)
        XCTAssertEqual(line.height(in: style), 82 * 0.16 * 72 / 25.4, accuracy: 0.01)
    }

    /// 目录：页码靠右，中间是点线
    func testEndTab() throws {
        let p = paragraph("甲\\tab 12") { $0.endTab = .dots }
        let layout = LayoutEngine().layout(document([p, paragraph("甲\\tab 12"), paragraph("甲\\tab 12", .contents)]))
        let edge = layout.pages[0].content.maxX
        XCTAssertEqual(try x(layout, 0, 4), edge, accuracy: 0.6)
        XCTAssertLessThan(try x(layout, 1, 4), edge - 100)
        XCTAssertEqual(try x(layout, 2, 4), edge, accuracy: 0.6)
        XCTAssertGreaterThan(layout.pages[0].lines[0].ops.count, layout.pages[0].lines[1].ops.count)
    }

    private func table(_ change: (inout Table) -> Void = { _ in }) -> Paragraph {
        let cells = [0, 1].map { Table.Cell(column: $0, row: 0, columnEnd: $0 + 1, rowEnd: 1, paragraphs: [paragraph("格")]) }
        var table = Table(widths: [100, 100], heights: [10], cells: cells)
        change(&table)
        var p = Paragraph(kind: .body, content: [.table(table)], style: ParagraphStyle())
        p.style.lineSpacing = 1
        return p
    }

    /// 表格的内外边距、靠右、占满一行
    func testTableSpacing() {
        func row(_ change: @escaping (inout Table) -> Void) -> LaidLine { LayoutEngine().layout(document([table(change)])).pages[0].lines[0] }
        let plain = row { ($0.padding, $0.margins) = ([5, 2, 5, 2], [0, 0, 0, 0]) }, content = LayoutEngine().layout(document([table()])).pages[0].content
        XCTAssertEqual(row { ($0.padding, $0.margins) = ([5, 4, 5, 6], [0, 0, 0, 0]) }.frame.height, plain.frame.height + 6, accuracy: 0.01)
        XCTAssertEqual(row { ($0.padding, $0.margins) = ([5, 2, 5, 2], [0, 3, 0, 4]) }.frame.height, plain.frame.height + 7, accuracy: 0.01)
        XCTAssertEqual(row { $0.fillsWidth = true }.frame.width, content.width, accuracy: 0.01)
        XCTAssertEqual(row { $0.align = .right }.frame.width, content.width, accuracy: 0.01)
        XCTAssertEqual(row { $0.padding = [5, 2, 5, 2] }.frame.height, plain.frame.height + 2 * 72 / 25.4, accuracy: 0.01, "没写外边距时上下各 1 毫米")
    }

    /// 紧凑行距时，行高比字多出来的部分留在表格下面。数据是 EE 里相邻两张表的间隔
    func testSpaceBelowTable() {
        for (size, spacing, height, compact, gap) in [(10.5, 1.5, 0.0, true, 7.77), (21, 1.5, 0, true, 13.14), (10.5, 1, 0, true, 5.67), (10.5, 2, 0, true, 12.76),
                                                       (10.5, 1.5, 0, false, 5.67), (10.5, 1.5, 20, true, 11.85), (10.5, 1.5, 40, true, 31.81), (21, 1.5, 40, true, 21.31)] {
            var p = table { $0.heights = [40] }
            (p.style.size, p.style.lineSpacing, p.style.minimumHeight, p.style.isCompact) = (size, spacing, height, compact)
            XCTAssertEqual(LayoutEngine().layout(document([p])).pages[0].lines[0].frame.height - 40, gap, accuracy: 0.4, "\(size) \(spacing) \(height)")
        }
    }

    /// 整页的表撑到版心底部
    func testTableFillsPage() {
        let layout = LayoutEngine().layout(document([table { $0.fillsPage = true }]))
        XCTAssertEqual(layout.pages.count, 1)
        XCTAssertEqual(layout.pages[0].lines.last!.frame.maxY, layout.pages[0].content.maxY, accuracy: 0.6)
    }

    /// 靠右的图旁边，文字绕开，图的下面恢复整行
    func testWrap() {
        var figure = Figure(width: 200, height: 60)
        (figure.offset, figure.side, figure.wraps) = ([-200, 0], .right, true)
        let text = String(repeating: "绕着图排的文字", count: 40)
        var p = paragraph(text)
        p.content.insert(.figure("图"), at: 0)
        var d = document([p])
        d.figures["图"] = figure
        let page = LayoutEngine().layout(d).pages[0]
        XCTAssertLessThan(page.lines[0].frame.maxX, page.content.maxX - 200)
        XCTAssertGreaterThan(page.lines[page.lines.count - 2].frame.maxX, page.content.maxX - 20)
        XCTAssertFalse(page.lines[0].frame.minY + 60 < page.lines.first { $0.frame.maxX > page.content.maxX - 20 }!.frame.minY - 20)
    }

    /// 同一行的几张浮动图，标了在上层的后画
    func testFigureOrder() throws {
        func figure(_ hex: String, front: Bool?) -> Figure {
            var f = Figure(width: 10, height: 10, shapes: [.init(kind: .path, path: "M 0 0 L 10 0 L 10 10 Z", fill: hex)])
            (f.offset, f.side, f.isInFront) = ([0, 0], .left, front)
            return f
        }
        var p = paragraph("字")
        p.content += [.figure("上"), .figure("下")]
        var d = document([p])
        d.figures = ["上": figure("#FF0000", front: true), "下": figure("#0000FF", front: nil)]
        let drawn = LayoutEngine().layout(d).pages[0].figures.compactMap { ops in
            ops.compactMap { op -> String? in if case .fill(_, let ink, _) = op { ink.hex } else { nil } }.first
        }
        XCTAssertEqual(drawn, ["#0000FF", "#FF0000"])
    }

    /// 纯汉字的行比混排的行矮
    func testPlainLineIsShorter() {
        var style = ParagraphStyle()
        (style.size, style.lineSpacing, style.minimumHeight) = (10, 1, 2700.0 / 400 * 72 / 25.4)
        let plain = Box(width: 10, ascent: 8, descent: 1, rise: .standard), mixed = Box(width: 10, ascent: 8, descent: 1, rise: Rise.union(.standard, .math))
        XCTAssertEqual(mixed.height(in: style) - plain.height(in: style), 2 * 64.0 / 400 * 72 / 25.4, accuracy: 0.001)
    }

    /// 花括号里各行之间空 1 毫米，和字号无关；分类框空 0.333 个字高
    func testCasesPitch() {
        var style = ParagraphStyle()
        style.size = 10
        let setter = MathTypesetter(fonts: LayoutEngine().fonts, metrics: MathMetrics(), style: style, hex: "#000000")
        func height(_ rows: Int, _ left: String) -> CGFloat {
            setter.box([.fence(left: left, right: "", rows: Array(repeating: [.text("x", .math)], count: rows))], size: 10).height
        }
        XCTAssertEqual(height(4, "{") - height(3, "{"), 10 + 72 / 25.4, accuracy: 0.05)
        XCTAssertEqual(height(4, Inline.classMark) - height(3, Inline.classMark), 13.33, accuracy: 0.05)
    }

    /// 同一段里相邻两行，先把上一行的下半和这一行的上半加起来，再和最小行高比
    func testLinesShareSpareRoom() {
        var style = ParagraphStyle()
        (style.size, style.lineSpacing, style.minimumHeight) = (10, 1.5, 19.84)
        style.isCompact = false
        let plain = Box(width: 10, ascent: 8.74, descent: 1.26, rise: .standard)
        var tall = Box(width: 10, ascent: 11.8, descent: 5.8, rise: .standard)
        let apart = tall.height(in: style)
        tall.tuck(under: plain, in: style)
        // 单独一段时往上多占的地方，接在同一段的普通行下面时收回去
        XCTAssertEqual(apart - tall.height(in: style), 11.8 + 2.5 - plain.placement(in: style).baseline, accuracy: 0.01)
        var next = plain
        next.tuck(under: tall, in: style)
        XCTAssertEqual(tall.height(in: style) - tall.placement(in: style).baseline + next.placement(in: style).baseline, max(5.8 + 8.74 + 5, plain.height(in: style)), accuracy: 0.02)
        // 都不高时没有东西可收
        var same = plain
        same.tuck(under: plain, in: style)
        XCTAssertEqual(same.tucked, 0, accuracy: 0.001)
    }

    /// 上下标的位置：上标低于主体的顶 0.35，单独的分式后面不抬高，括号后面抬高
    func testScriptsFollowTheirBase() {
        let setter = MathTypesetter(fonts: LayoutEngine().fonts, metrics: MathMetrics(), style: ParagraphStyle(), hex: "#000000")
        func top(_ base: Inline) -> CGFloat {
            let content: [Inline] = [base, .script(sup: [.text("2", .math)], sub: nil)], box = setter.box(content, size: 10)
            return box.spots.filter { !$0.path.isEmpty && $0.path[0].offset == base.length }.map(\.top).min() ?? 0
        }
        let half = Inline.fraction([.text("1", .math)], [.text("2", .math)]), x = top(.text("x", .math))
        XCTAssertEqual(x - top(.text("b", .math)), 0.36, accuracy: 0.02)
        XCTAssertEqual(top(half), x, accuracy: 0.01)
        XCTAssertEqual(x - top(.fence(left: "(", right: ")", rows: [[half]])), 4.36, accuracy: 0.1)
    }

    /// 颜色末两位为不透明度
    func testHexWithOpacity() {
        XCTAssertEqual(Color(hex: "#11223380").alpha, 128 / 255, accuracy: 0.01)
        XCTAssertEqual(Color(hex: "#112233").alpha, 1)
    }

    /// 用中文字体的字母、数字每个占半格
    func testHalfWidthLetters() {
        var style = ParagraphStyle()
        (style.size, style.cjkFont, style.latinFont) = (20, "Songti SC", "Songti SC")
        let setter = MathTypesetter(fonts: LayoutEngine().fonts, metrics: MathMetrics(), style: style, hex: "#000000")
        XCTAssertEqual(setter.box([.text("Wi1", .normal)], size: 20).width, 30, accuracy: 0.01)
    }

    /// 花边行的最小行高按倍数算时，乘的是这一行本来的高度
    func testLabelMinimumSpacing() {
        var style = ParagraphStyle(), line = Box(width: 10, ascent: 8.74, descent: 1.26)
        (style.size, style.lineSpacing) = (10, 1)
        line.label = (20, 10)
        let plain = line.height(in: style)
        style.minimumSpacing = 1.5
        XCTAssertEqual(line.height(in: style), plain * 1.5, accuracy: 0.16 * 72 / 25.4)
    }

    /// 与下段同页：放不下时两段一起移到下一页
    func testKeepsNext() {
        var body = (0..<200).map { _ in paragraph("行") }
        let count = LayoutEngine().layout(document(body)).pages[0].lines.count
        body[count - 1].keepsNext = true
        let pages = LayoutEngine().layout(document(body)).pages
        XCTAssertEqual(pages[0].lines.count, count - 1)
        XCTAssertEqual(pages[1].lines.first?.paragraph, count - 1)
        // 下一段放不全时，连同它一起挪走
        body[count - 1].keepsNext = false
        body[count - 3].keepsNext = true
        body[count - 2].content = [.text(String(repeating: "字", count: 200), .normal)]
        let moved = LayoutEngine().layout(document(body)).pages
        XCTAssertEqual(moved[0].lines.count, count - 3)
        XCTAssertEqual(moved[1].lines.first?.paragraph, count - 3)
    }

    /// 公式后面的西文句点紧跟公式，也不单独跑到行首
    func testStopFollowsFormula() {
        func line(_ content: [Inline]) -> DocumentLayout { var p = paragraph(""); p.content = content; return LayoutEngine().layout(document([p])) }
        func width(_ content: [Inline]) -> CGFloat { line(content).pages[0].lines[0].frame.width }
        for stop in [".", "．"] {
            XCTAssertEqual(width([.text("x", .math), .text(stop, .normal)]), width([.text("x", .math)]) + width([.text(stop, .normal)]), accuracy: 0.01, stop)
            for n in 30...60 {
                let content: [Inline] = [.text(String(repeating: "字", count: n), .normal), .text("C", .math), .text(stop, .normal)]
                // 句点单独一行时，这一行只有一个落点
                for row in line(content).pages[0].lines.dropFirst() { XCTAssertGreaterThan(row.spots.count, 2, "\(stop) \(n)") }
            }
        }
    }

    /// 绕排的图在哪边，哪边的文字让开；图下面的行恢复整栏
    func testWrapSides() {
        for side in [TextAlign.left, .right] {
            var figure = Figure(width: 100, height: 40, shapes: [.init(kind: .polygon, points: [[0, 0], [100, 0], [100, 40], [0, 40]])])
            (figure.offset, figure.side, figure.wraps) = ([side == .left ? 0 : -100, 0], side, true)
            var p = paragraph(String(repeating: "字", count: 160)), engine = LayoutEngine()
            p.content.insert(.figure("图"), at: 0)
            engine.figures = ["图": figure]
            let lines = engine.layout(document([p])).pages[0].lines
            let (first, last) = (lines[0].frame, lines[lines.count - 2].frame)
            XCTAssertEqual(first.minX - last.minX, side == .left ? 100 + 72 / 25.4 : 0, accuracy: 0.01)
            XCTAssertLessThan(first.width, last.width - 90)
        }
    }

    /// 行内图两侧各留 0.05 个字；旁边是西文或公式时再加它们和汉字之间的空
    func testFigureGap() {
        var engine = LayoutEngine()
        engine.figures = ["图": Figure(width: 40, height: 10, shapes: [.init(kind: .line, points: [[0, 0], [40, 10]])])]
        func width(_ content: [Inline]) -> CGFloat { var p = paragraph(""); p.content = content; return engine.layout(document([p])).pages[0].lines[0].frame.width }
        let size = ParagraphStyle().size
        for (side, gap) in [(Inline.text("字", .normal), 0.0), (.text("PNG", .normal), 0.18), (.text("x", .math), 0.18)] {
            XCTAssertEqual(width([side, .figure("图")]) - width([side]), 40 + size * (0.1 + gap), accuracy: 0.05)
            XCTAssertEqual(width([.figure("图"), side]) - width([side]), 40 + size * (0.1 + gap), accuracy: 0.05)
        }
    }

    /// 图案跟着图走，不随它在页面上的位置变
    func testPatternPhase() {
        let shade = Shade(fill: "#000000", pattern: .hatch, phase: CGPoint(x: 3, y: 4))
        guard case .shade(_, let moved) = Op.shade(DrawPath(rect: .zero), shade).moved(10, 20) else { return XCTFail() }
        XCTAssertEqual(moved.phase, CGPoint(x: 13, y: 24))
    }

    /// 段落的缩进对表格算两次；太宽的顶着右边往左伸
    func testTableIndent() {
        func left(_ width: Double, _ align: TextAlign) -> CGFloat {
            var p = paragraph("") { $0.leftIndent = 2 }
            var table = Table(widths: [width], heights: [20], cells: [Table.Cell(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [paragraph("甲")])])
            table.align = align
            p.content = [.table(table)]
            let line = LayoutEngine().layout(document([p])).pages[0].lines[0]
            return line.ops.compactMap { if case .rule(let r, _) = $0 { r.minX } else { nil } }.min()! - line.frame.minX
        }
        let d = document([]), column = (d.page.width - d.page.left - d.page.right) * 72 / 25.4, indent = ParagraphStyle().size * 2
        XCTAssertEqual(left(100, .left), indent * 2, accuracy: 0.5)
        XCTAssertEqual(left(100, .center), indent * 2 + (column - indent * 2 - 100) / 2, accuracy: 0.5)
        XCTAssertEqual(left(100, .right), column - 100, accuracy: 0.5)
        XCTAssertEqual(left(column - indent * 1.5, .left), indent * 1.5, accuracy: 0.5)
    }

    /// 表格每条边用自己的颜色和粗细
    func testTableLines() {
        var cell = Table.Cell(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [paragraph("甲")], borders: [true, false, true, true])
        cell.lines = [.init(color: "#7030A0", width: 0.3), nil, nil, nil]
        var p = paragraph("")
        p.content = [.table(Table(widths: [80], heights: [20], cells: [cell]))]
        let rules = LayoutEngine().layout(document([p])).pages[0].lines.flatMap(\.ops).compactMap { op -> String? in
            guard case .rule(let rect, let ink) = op else { return nil }
            return "\(ink.hex) \(String(format: "%.3f", min(rect.width, rect.height)))"
        }
        XCTAssertEqual(rules, ["#7030A0 0.300", "#1A1A1A 0.567", "#1A1A1A 0.567"])
    }

    /// 07b：非页首锚点下绕排/浮于文字上方/衬于文字下方统一执行单次 400 单位整毫米对齐，且通栏绕排图不自推锚点段
    func testWsdFloatNonTopSnapAndModes() throws {
        let mm = CGFloat(72.0 / 25.4)
        let unit = 400.0 / mm
        func snap400(_ pt: CGFloat) -> CGFloat {
            var v = Int((pt * unit).rounded())
            if v % 400 > 200 { v += 200 }
            return CGFloat((v / 400) * 400) / unit
        }
        func minStrokeY(_ ops: [Op]) -> CGFloat? {
            ops.compactMap { op -> CGFloat? in
                if case .stroke(let p, _, _, _, _, _) = op { return p.boundingBoxOfPath.minY }
                return nil
            }.min()
        }
        func figureY(wraps: Bool?, front: Bool?, width: Double = 100) throws -> CGFloat {
            var f = Figure(width: width, height: 40, shapes: [.init(kind: .rect, points: [[1, 1], [width - 1, 39]], color: "#FF0000")])
            (f.offset, f.side, f.wraps, f.isInFront) = ([width > 400 ? 0 : -width, 5.5], width > 400 ? .left : .right, wraps, front)
            var lead = paragraph("前导段落") { $0.lineSpacing = 1.4 }
            lead.style.size = 10.5
            var anchor = paragraph(String(repeating: "文", count: 80)) { $0.lineSpacing = 1.4 }
            anchor.style.size = 10.5
            anchor.content.insert(.figure("f"), at: 0)
            var d = document([lead, anchor])
            d.figures["f"] = f
            let map = WsdMap()
            let roundtripped = try Document.wsd(d.wsdData(map: map), name: "t", map: map)
            let page = LayoutEngine().layout(roundtripped).pages[0]
            return try XCTUnwrap(page.figures.compactMap(minStrokeY).first)
        }
        let wrapY = try figureY(wraps: true, front: nil)
        let frontY = try figureY(wraps: nil, front: true)
        let behindY = try figureY(wraps: nil, front: nil)
        // 三种浮动模式单次 snap400 后纵坐标完全一致，且画布原点贴在 400 单位格线上
        XCTAssertEqual(wrapY, frontY, accuracy: 0.01)
        XCTAssertEqual(wrapY, behindY, accuracy: 0.01)
        XCTAssertEqual(wrapY - 1, snap400(wrapY - 1), accuracy: 0.02)

        // 满栏宽浮动图不能把自己的锚点段往下推（否则锚点图会跟着下移整张图高）
        let wideY = try figureY(wraps: true, front: nil, width: 453.54)
        XCTAssertEqual(wideY, wrapY, accuracy: 0.02)
    }

    /// 07b：浮动图触底上推（底边留 1mm）与半高跨页搬移（outlineH = height + 2mm）及表内浮动图整毫米对齐
    func testWsdFloatCarryPushUpAndInCell() throws {
        let mm = CGFloat(72.0 / 25.4)
        func minStrokeY(_ ops: [Op]) -> CGFloat? {
            ops.compactMap { op -> CGFloat? in
                if case .stroke(let p, _, _, _, _, _) = op { return p.boundingBoxOfPath.minY }
                return nil
            }.min()
        }
        func runCarry(dy: Double) throws -> (pageIndex: Int, figTop: CGFloat, contentTop: CGFloat, contentBottom: CGFloat) {
            var f = Figure(width: 110, height: 80, shapes: [.init(kind: .rect, points: [[0, 0], [110, 80]], color: "#FF0000")])
            (f.offset, f.side, f.wraps) = ([-110, dy], .right, true)
            let spacer = Table(widths: [180], heights: [610], cells: [Table.Cell(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [paragraph("占位")])])
            var p0 = paragraph(""); p0.content = [.table(spacer)]
            var p1 = paragraph("锚" + String(repeating: "文", count: 200))
            p1.content.insert(.figure("f"), at: 0)
            var d = document([p0, p1])
            d.figures["f"] = f
            let map = WsdMap()
            let roundtripped = try Document.wsd(d.wsdData(map: map), name: "c", map: map)
            let pages = LayoutEngine().layout(roundtripped).pages
            for (idx, pg) in pages.enumerated() {
                if let fy = pg.figures.compactMap(minStrokeY).first {
                    return (idx, fy, pg.content.minY, pg.content.maxY)
                }
            }
            XCTFail("未找到浮动图")
            return (-1, 0, 0, 0)
        }
        // dy = 50：底边超栏底但未过半高 -> 留在本页并上推至底边留 1mm（允许单格 snap400 误差）
        let pushed = try runCarry(dy: 50)
        XCTAssertEqual(pushed.pageIndex, 0)
        XCTAssertEqual(pushed.contentBottom - (pushed.figTop + 80), mm, accuracy: mm)
        // dy = 72：超过 outlineH/2 -> 搬移至下一页顶 + 1mm
        let carried = try runCarry(dy: 72)
        XCTAssertEqual(carried.pageIndex, 1)
        XCTAssertEqual(carried.figTop - carried.contentTop, mm, accuracy: mm)

        // 表内浮动图应从单元格内容顶下移 1mm 并经 snap400 对齐
        var cf = Figure(width: 60, height: 30, shapes: [.init(kind: .rect, points: [[0, 0], [60, 30]], color: "#FF0000")])
        (cf.offset, cf.side, cf.wraps) = ([-60, 4], .right, true)
        var cp = paragraph(String(repeating: "格", count: 40))
        cp.content.insert(.figure("cf"), at: 0)
        let tbl = Table(widths: [260], heights: [70], cells: [Table.Cell(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [cp])])
        var tp = paragraph(""); tp.content = [.table(tbl)]
        var doc = document([tp]); doc.figures["cf"] = cf
        let map = WsdMap()
        let roundtripped = try Document.wsd(doc.wsdData(map: map), name: "cell", map: map)
        let page = LayoutEngine().layout(roundtripped).pages[0]
        let fy = try XCTUnwrap(page.figures.compactMap(minStrokeY).first, "表内浮动图应透传到页级 figures 并按 WSD 规则定位")
        let unit = 400.0 / mm
        var v = Int((fy * unit).rounded()); if v % 400 > 200 { v += 200 }
        XCTAssertEqual(fy, CGFloat((v / 400) * 400) / unit, accuracy: 0.02)
    }

    /// 分式变体的排版规则（小号、斜分式、无线、0x8000 宽间距、0x0800 自动缩小）
    func testFractionVariantLayoutRules() {
        var style = ParagraphStyle(); style.size = 12
        let a: [Inline] = [.text("a", .math)], b: [Inline] = [.text("b", .math)]
        let setter = MathTypesetter(style: style, hex: "#000000")

        // 1. 普通横分式 vs 小号横分式（80% 字号、笔宽 0.04 * 0.80）
        let normal = setter.box([.fraction(a, b)], size: 12)
        let small = setter.box([.fraction(a, b, FractionStyle(scale: .small))], size: 12)
        XCTAssertLessThan(small.width, normal.width)
        XCTAssertLessThan(small.height, normal.height)
        let normalRule = normal.ops.compactMap { if case .rule(let r, _) = $0 { r } else { nil } }.first
        let smallRule = small.ops.compactMap { if case .rule(let r, _) = $0 { r } else { nil } }.first
        XCTAssertEqual(normalRule?.height ?? 0, 12 * 0.04, accuracy: 0.005)
        XCTAssertEqual(smallRule?.height ?? 0, 12 * 0.80 * 0.04, accuracy: 0.005)

        // 2. 无线分式（0x04）不画分数线
        let barless = setter.box([.fraction(a, b, FractionStyle(isBarless: true))], size: 12)
        XCTAssertTrue(barless.ops.allSatisfy { if case .rule = $0 { false } else { true } })

        // 3. 错位斜分式（0x01）与行内斜分式（0x02）：无横线、有斜线 stroke，且斜率不同（1:2 vs 1:3）
        let bevel = setter.box([.fraction(a, b, FractionStyle(kind: .beveled))], size: 12)
        let slash = setter.box([.fraction(a, b, FractionStyle(kind: .slash))], size: 12)
        func strokeBounds(_ box: Box) -> CGRect? {
            box.ops.compactMap { if case .stroke(let p, _, _, _, _, _) = $0 { p.boundingBoxOfPath } else { nil } }.first
        }
        let bevelRect = strokeBounds(bevel), slashRect = strokeBounds(slash)
        XCTAssertEqual(bevelRect?.width ?? 0, 12 * 0.50, accuracy: 0.05) // 2 * (12/4)
        XCTAssertEqual(slashRect?.width ?? 0, 12 / 3.0, accuracy: 0.05)  // 2 * (12/6)
        XCTAssertEqual(bevelRect?.height ?? 0, 12.0, accuracy: 0.05)
        XCTAssertEqual(slashRect?.height ?? 0, 12.0, accuracy: 0.05)

        // 4. fontSheet 0x8000 位（wideFractionGap）使分母下移 +0.075 * size
        var wideMetrics = MathMetrics(); wideMetrics.wideFractionGap = true
        let wide = MathTypesetter(metrics: wideMetrics, style: style, hex: "#000000").box([.fraction(a, b)], size: 12)
        XCTAssertEqual(wide.descent - normal.descent, 12 * 0.075, accuracy: 0.02)

        // 5. fontSheet 0x0800 位（autoShrinkNestedFraction）使嵌套普通分式自动缩小
        let nestedInline: Inline = .fraction([.fraction(a, b)], [.text("c", .math)])
        let nestedPlain = setter.box([nestedInline], size: 12)
        var autoMetrics = MathMetrics(); autoMetrics.autoShrinkNestedFraction = true
        let nestedAuto = MathTypesetter(metrics: autoMetrics, style: style, hex: "#000000").box([nestedInline], size: 12)
        XCTAssertLessThan(nestedAuto.ascent, nestedPlain.ascent - 1.0)
        XCTAssertLessThan(nestedAuto.width, nestedPlain.width - 1.0)
    }

    /// 选项多列回退顺序与末列宽度判定
    func testOptionFallbackAndLastColumnTryLayout() {
        var engine = LayoutEngine()
        engine.metrics.optionReserve = 21.0
        engine.metrics.optionFontSize = 10.5
        var style = ParagraphStyle()
        style.size = 10.5
        style.optionGap = 1.0

        // 5 项选项在 4 列放不下、3 列放得下时，应落到 3 列而非跳过 3 列直接降 2 列
        let five = Paragraph(kind: .options, content: (0..<5).flatMap { _ in
            [Inline.option, .text(String(repeating: "2", count: 19), .math)]
        }, style: style)
        XCTAssertEqual(engine.optionColumns(five, room: 453.54), 3)

        // 4 项选项：当 reserve (21 pt) > gap (10.5 pt) 时，末列可用宽度为 full - gap - 3*cell = cell + 10.5 pt
        // cell = (453.54 - 21) / 4 = 108.135 pt；18 个 10.5pt 数学 2 + 标号 ≈ 111.5 pt，超过 cell 但 <= cell + 10.5
        let fourLastWide = Paragraph(kind: .options, content: [
            .option, .text("2", .math),
            .option, .text("2", .math),
            .option, .text("2", .math),
            .option, .text(String(repeating: "2", count: 18), .math),
        ], style: style)
        XCTAssertEqual(engine.optionColumns(fourLastWide, room: 453.54), 4)
    }

    /// 段中表格锚定行高度与页底空白
    func testInlineTableAnchorHeightAndPageBottomBlank() {
        var style = ParagraphStyle()
        style.size = 10
        style.lineSpacing = 1.5
        style.minimumHeight = 26
        style.isCompact = false

        var anchor = Box(width: 20, ascent: 10 * Rise.standard.ascent, descent: 10 * Rise.standard.descent)
        anchor.anchorsInlineTable = true
        let anchored = anchor.fullPlacement(in: style)
        // 文字行自己的高度 = size * 1.5 = 15.0 pt（按最小行高算的上半约 16.33 pt，不用它）
        XCTAssertEqual(anchored.height, 15.0, accuracy: 0.02)
        XCTAssertGreaterThan(anchored.baseline, anchored.height)

        // 非紧凑且 minimumHeight=26 时：rowDesc = 1.26 + 2.5 = 3.76，antDesc = floor_64(13 - 3.74) ≈ 9.07，blank = antDesc - rowDesc
        let normal = Box(width: 20, ascent: 10 * Rise.standard.ascent, descent: 10 * Rise.standard.descent)
        let normalPlace = normal.fullPlacement(in: style)
        XCTAssertEqual(normalPlace.height - normalPlace.blank, normalPlace.baseline + (10 * Rise.standard.descent + 2.5), accuracy: 0.01)

        // 紧凑行距时：rowDesc = 纯字形 descent = 1.26（不再额外夹紧 0.14 * size）
        style.isCompact = true
        let compactPlace = normal.fullPlacement(in: style)
        XCTAssertEqual(compactPlace.height - compactPlace.blank, compactPlace.baseline + 10 * Rise.standard.descent, accuracy: 0.01)
    }

    /// 非堆叠上下标右侧 0.15、根号右侧 0.08（嵌套内减半）
    func testScriptAndRootAdjacentGapsMatchDLL() {
        var style = ParagraphStyle()
        style.size = 10
        let ts = MathTypesetter(style: style, hex: "#000000")
        let atoms = ts.atoms([.text("x", .math), .script(sup: [.text("2", .math)], sub: nil), .text("+y", .math)], size: 10)
        // x, ^2, +, y：^2 后的 '+' 用 0.15 * 10 = 1.5 pt，'+' 后的 'y' 用 0.18 * 10 = 1.8 pt
        XCTAssertEqual(atoms[2].lead, 1.5, accuracy: 0.001)
        XCTAssertEqual(atoms[3].lead, 1.8, accuracy: 0.001)

        let rootAtoms = ts.atoms([.root(index: nil, body: [.text("2", .math)]), .text("x", .math)], size: 10)
        XCTAssertEqual(rootAtoms[1].lead, 0.8, accuracy: 0.001)
    }

    /// 求和、积分的大小按文件的缩放表，占的高度是缩放比例的一次式（EE 2.0.8 四种比例、二十多种写法量得）
    func testBigOperatorsFollowFileScale() {
        func box(_ sum: Double, _ integral: Double, _ op: Inline) -> Box {
            var metrics = MathMetrics()
            (metrics.sum, metrics.integral) = (sum, integral)
            return MathTypesetter(metrics: metrics, style: ParagraphStyle(), hex: "#000000").box([op], size: 10)
        }
        func sum(_ under: String) -> Inline { .operation("∑", over: nil, under: [.text(under, .math)], body: [], stacked: true) }
        for scale in [1.0, 1.3, 1.5, 2] {
            let one = box(scale, 2.3, sum("i=1"))
            XCTAssertEqual(one.ascent, 10 * (scale / 2 + 0.32), accuracy: 0.05)
            XCTAssertEqual(one.descent, 10 * (scale / 2 - 0.32 + 0.15 + 0.42 + 0.032), accuracy: 0.05)
            // 关系符的笔画比数字低，但不撑高这一行
            XCTAssertEqual(box(scale, 2.3, sum("1≤i≤n")).height, one.height, accuracy: 0.01)
        }
        let area = Inline.operation("∫", over: [.text("n", .math)], under: [.text("i", .math)], body: [], stacked: false)
        for scale in [1.5, 2, 2.3, 3] {
            let one = box(1.5, scale, area)
            XCTAssertEqual(one.ascent, 10 * (scale / 2 + 0.32), accuracy: 0.05)
            XCTAssertEqual(one.descent, 10 * (scale / 2 - 0.32), accuracy: 0.05)
        }
    }

    /// 新建的题号和正文之间留 0.2 个字，和 EE 不写这一项时一样
    func testNewNumberKeepsDefaultGap() {
        XCTAssertEqual(ParagraphStyle().numberFormat.gap, 0.2)
        var p = Paragraph(kind: .body, content: [.text("甲", .normal)], style: ParagraphStyle())
        p.item = .number
        var tight = p
        tight.style.numberFormat.gap = 0
        let engine = LayoutEngine()
        XCTAssertEqual(engine.numberWidth(of: p, "1.") - engine.numberWidth(of: tight, "1."), p.style.size * 0.2, accuracy: 0.05)
    }
}
