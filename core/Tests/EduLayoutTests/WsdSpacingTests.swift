import CoreBase
import HostMac
import XCTest
@testable import EduLayout
@testable import EduCore

/// 2026-12 对照真实文档定下的行高、字宽和折行规则。数值都来自 EE 2.0.8 导出的 PDF（audit/ee-symbols、audit/ee-wrap-gaps）。
final class WsdSpacingTests: CoreTestCase {
    private let grid = 0.16 * 72 / 25.4
    private static let map: WsdMap = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources/wsd.json")
        return try! JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: url))
    }()
    private func paragraph(_ content: [Inline], _ change: (inout ParagraphStyle) -> Void = { _ in }) -> Paragraph {
        var p = Paragraph(kind: .body, content: content, style: ParagraphStyle())
        (p.style.size, p.style.lineSpacing, p.style.isCompact) = (10, 1, false)
        change(&p.style)
        return p
    }
    /// 存成 .wsd 再打开，行号对应的规则才会用上
    private func reopened(_ paragraphs: [Paragraph]) throws -> Document {
        let doc = Document(name: "测", paragraphs: paragraphs, styles: ParagraphStyleTable())
        return try Document.wsd(doc.wsdData(map: Self.map), name: "测", map: Self.map)
    }
    private func width(_ content: [Inline], _ change: (inout ParagraphStyle) -> Void = { _ in }) -> Double {
        var style = ParagraphStyle()
        change(&style)
        return Double(MathTypesetter(style: style, hex: "#000000").box(content, size: 10).width)
    }
    private func math(_ s: String) -> [Inline] { [.text(s, .math)] }
    private func fence(_ s: [Inline], _ l: String = "{", _ r: String = "}") -> [Inline] { [.fence(left: l, right: r, rows: [s])] }

    /// 括号里直接有汉字，下面多 0.054 个字；嵌在里面的不算
    func testFenceWithHan() {
        let han: [Inline] = [.text("甲", .normal)], setter = MathTypesetter(style: ParagraphStyle(), hex: "#000000")
        for size in [10.0, 14, 20] {
            func low(_ c: [Inline]) -> Double { Double(setter.box(c, size: size).descent) / size }
            let plain = low(fence(math("x")))
            for (l, r) in [("{", "}"), ("(", ")"), ("[", "]"), ("|", "|")] { XCTAssertEqual(low(fence(han, l, r)) - plain, 0.054, accuracy: 0.003, l) }
            XCTAssertEqual(low(fence(math("x") + han)) - plain, 0.054, accuracy: 0.003)
        }
    }

    /// 微软雅黑按自己的字宽表排，不跟替代字体走
    func testYaheiWidths() {
        let text = { (s: String) in self.width([.text(s, .normal)]) { ($0.cjkFont, $0.latinFont) = ("PingFang SC", "Helvetica Neue") } }
        XCTAssertEqual(text("0123456789"), 58.6, accuracy: 0.01)
        XCTAssertEqual(text("AB"), 13.31, accuracy: 0.01)
        XCTAssertEqual(text("i"), 2.66, accuracy: 0.01)
    }

    /// 公式里小数点宽 0.323，空格宽 0.18，连着几个也一样；正文里连着的空格每个半格
    func testMathDotAndSpace() {
        XCTAssertEqual(width(math("0.3")) - width(math("03")), 3.23, accuracy: 0.01)
        XCTAssertEqual(width(math("a b")) - width(math("ab")), 1.8, accuracy: 0.01)
        XCTAssertEqual(width(math("a   b")) - width(math("a  b")), 1.8, accuracy: 0.01)
        XCTAssertEqual(width([.text("甲   乙", .normal)]) - width([.text("甲  乙", .normal)]), 5, accuracy: 0.01)
    }

    /// 居中时首行缩进不算，悬挂缩进算进左边界
    func testCenterIgnoresIndent() throws {
        func left(_ indent: Double) throws -> Double {
            let doc = try reopened([paragraph([.text("国国", .normal)]) { ($0.align, $0.firstLineIndent) = (.center, indent) }])
            return Double(try XCTUnwrap(LayoutEngine().layout(doc).rect(of: Caret(paragraph: 0, offset: 0))).rect.minX)
        }
        XCTAssertEqual(try left(2), try left(0), accuracy: 0.01)
        XCTAssertEqual(try left(4), try left(0), accuracy: 0.01)
    }

    /// 关系符后面放得下字、放不下它自带的空时也要折行
    func testTrailingGapMustFit() throws {
        let page = PageSetup(), room = (page.width - page.left - page.right) * 72 / 25.4 / 10
        func first(_ slack: Double) throws -> Int {
            let doc = try reopened([paragraph([.text(String(repeating: "国", count: 20), .normal), .text("x∈N", .math), .text("人人", .normal)]) {
                ($0.latinFont, $0.rightIndent) = ("Times New Roman", room - 20 - slack)
            }])
            let page = LayoutEngine().layout(doc).pages[0]
            return try XCTUnwrap(page.lines.first).spots.map(\.offset).max() ?? 0
        }
        XCTAssertLessThanOrEqual(try first(0.5), 20, "x 也放不下")
        XCTAssertEqual(try first(4), 24, "全放得下")
        let steps = try stride(from: 0.4, through: 3, by: 0.1).map { try first($0) }
        XCTAssertEqual(steps, steps.sorted(), "越宽放得越多")
        XCTAssertTrue(steps.contains(21) || steps.contains(22), "公式能在关系符前后折开")
    }

    /// 编号和后面的字合成一组，按行距或最小行高补足；有最小行高时上下都取整到 0.16 毫米
    func testNumberedRowHeight() {
        for (spacing, least) in [(1.0, 0.0), (1.5, 0), (1.5, 19.84), (1.25, 24.75)] {
            var p = paragraph([.text("国", .normal)]) { ($0.lineSpacing, $0.minimumHeight) = (spacing, least) }
            p.item = .number
            let doc = Document(name: "测", paragraphs: [p, p, p], styles: ParagraphStyleTable())
            let rows = LayoutEngine().layout(doc).pages[0].lines.map { Double($0.baseline) }, step = rows[2] - rows[1]
            XCTAssertEqual(step, max(10 * spacing, least), accuracy: grid * 2, "\(spacing) \(least)")
            if least > 0 { XCTAssertEqual((step / grid).rounded(), step / grid, accuracy: 0.02) }
        }
    }

    /// 空段落按自己的中文字体定高低：微软雅黑的空标题和有字的一样高
    func testEmptyNumberedRow() {
        func rows(_ text: String) -> [Double] {
            var p = paragraph(text.isEmpty ? [] : [.text(text, .normal)]) { ($0.cjkFont, $0.latinFont, $0.lineSpacing) = ("PingFang SC", "Helvetica Neue", 1.5) }
            p.item = .number
            let doc = Document(name: "测", paragraphs: [p, p, p], styles: ParagraphStyleTable())
            return LayoutEngine().layout(doc).pages[0].lines.map { Double($0.baseline) }
        }
        XCTAssertEqual(rows(""), rows("国"))
    }

    /// 花边里的编号不参与行高，用什么字体都一样
    func testOrnamentNumberKeepsRow() throws {
        func height(_ font: String) -> Double {
            var p = paragraph([.text("国", .normal)]) { $0.lineSpacing = 1.5 }
            p.item = .number
            var format = TextFormat()
            (format.cjkFont, format.latinFont) = (font, font)
            p.style.numberFont = format
            var ornament = Ornament()
            (ornament.size, ornament.frame, ornament.number, ornament.text, ornament.baseline) = (10, [0, 0, 20, 12], [7, 9], [14, 18], 9)
            p.style.ornament = ornament
            let doc = Document(name: "测", paragraphs: [p], styles: ParagraphStyleTable())
            return Double(LayoutEngine().layout(doc).pages[0].lines[0].frame.height)
        }
        XCTAssertEqual(height("STIX Two Text"), height("Songti SC"), accuracy: 0.001)
        XCTAssertEqual(height("PingFang SC"), height("Songti SC"), accuracy: 0.001)
    }

    /// 花边撑开的紧凑行：上下只取整后的值，不和未取整的比
    func testCompactLabelRow() {
        var style = ParagraphStyle(), line = Box(width: 10, ascent: 8.74, descent: 1.26)
        (style.size, style.lineSpacing, style.isCompact) = (10, 1.5, true)
        line.label = (12, 6)
        let compact = line.placement(in: style)
        XCTAssertEqual((compact.baseline / grid).rounded(), compact.baseline / grid, accuracy: 0.01)
        XCTAssertEqual((compact.height / grid).rounded(), compact.height / grid, accuracy: 0.01)
    }

    /// 单行方框的高度按方框自己的字号：上面 0.88、下面 0.22，加上下内边距
    func testBoxedHeight() {
        var look = BoxLook()
        (look.paddingX, look.paddingY) = (4, 3)
        for size in [11.0, 16, 22] {
            let one = MathTypesetter(style: ParagraphStyle(), hex: "#000000").box([.boxed([[.text("国", .normal)]], look)], size: size)
            XCTAssertEqual(Double(one.height), size * 1.1 + 6, accuracy: 0.05, "\(size)")
        }
    }

    /// 平行号用 EE 自己的字符写出，读回来不变；前面是汉字、字母都一样
    func testParallelRoundTrip() throws {
        for content in [[Inline.text("a⫽b", .math)], [.text("直线", .normal), .text("⫽", .math), .text("平面", .normal)]] as [[Inline]] {
            let doc = try reopened([paragraph(content)])
            XCTAssertEqual(doc.paragraphs[0].content.map(\.plainText).joined(), content.map(\.plainText).joined())
            let data = try doc.wsdData(map: Self.map)
            XCTAssertEqual(try Document.wsd(data, name: "测", map: Self.map).wsdData(map: Self.map), data)
            let atoms = try XCTUnwrap(doc.source?.origins[doc.paragraphs[0].id]).line.atoms
            XCTAssertTrue(atoms.contains { if case .char(let c, _) = $0 { c == 0x23B3 } else { false } }, "写成 EE 的平行号")
        }
    }

    /// 占满一页的表格四边不空，除了最后一行正文都上下居中
    func testFullPageTable() throws {
        func table(_ fills: Bool) -> Paragraph {
            let cells = [0, 1].map { Table.Cell(column: 0, row: $0, columnEnd: 1, rowEnd: $0 + 1, paragraphs: [paragraph([.text("格", .normal)])]) }
            var t = Table(widths: [300], heights: [60, 60], cells: cells)
            t.fillsPage = fills ? true : nil
            return paragraph([.table(t)])
        }
        let doc = Document(name: "测", paragraphs: [table(true)], styles: ParagraphStyleTable()), layout = LayoutEngine().layout(doc)
        let caret = Caret(paragraph: 0, path: [CaretStep(offset: 0, slot: 0)], offset: 0)
        let first = try XCTUnwrap(layout.rect(of: caret)).rect.midY, top = layout.pages[0].content.minY
        XCTAssertGreaterThan(Double(first - top), 20, "第一行居中，不贴着上边")
    }
}
