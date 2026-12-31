import CoreGraphics
import EduCore
import CoreBase
import HostMac
import XCTest
@testable import EduLayout

/// 拼版的页序、位置，以及隐藏内容、分节页码的排版
final class ImpositionTests: CoreTestCase {
    private let a4 = CGSize(width: 210 * pointsPerMM, height: 297 * pointsPerMM)
    private func a3(_ change: (inout Imposition) -> Void = { _ in }) -> Imposition {
        var i = Imposition(name: "A3", width: 420, height: 297)
        i.margin = 0
        change(&i)
        return i
    }

    func testPageOrder() {
        XCTAssertEqual(a3().sides(pages: 5), [[0, 1], [2, 3], [4, nil]])
        XCTAssertEqual(a3 { ($0.rows, $0.columns) = (2, 2) }.sides(pages: 5), [[0, 1, 2, 3], [4, nil, nil, nil]])
        XCTAssertEqual(a3 { ($0.rows, $0.columns, $0.order) = (2, 2, .columns) }.sides(pages: 4), [[0, 2, 1, 3]])
        XCTAssertEqual(a3 { $0.order = .repeated }.sides(pages: 2), [[0, 0], [1, 1]])
        XCTAssertEqual(a3 { $0.order = .booklet }.sides(pages: 8), [[7, 0], [1, 6], [5, 2], [3, 4]])
        XCTAssertEqual(a3 { $0.order = .booklet }.sides(pages: 5), [[nil, 0], [1, nil], [nil, 2], [3, 4]])
        XCTAssertEqual(a3().sides(pages: 0), [])
    }

    func testTwoA4OnA3() {
        let frames = a3().frames(side: 0, page: a4)
        XCTAssertEqual(frames[0].minX, 0, accuracy: 0.01)
        XCTAssertEqual(frames[1].minX, a4.width, accuracy: 0.01)
        XCTAssertEqual(a3().scale(page: a4), 1, accuracy: 0.0001)
    }

    /// 装订区单面在左，双面时背面换到右边；留出以后页面等比缩小
    func testGutter() {
        let duplex = a3 { ($0.gutter, $0.isDuplex, $0.align) = (20, true, .topLeft) }
        let front = duplex.frames(side: 0, page: a4), back = duplex.frames(side: 1, page: a4), k = pointsPerMM
        XCTAssertEqual(front[0].minX, 20 * k, accuracy: 0.01)
        XCTAssertEqual(front[1].maxX, 420 * k, accuracy: 0.01)
        XCTAssertEqual(back[0].minX, 0, accuracy: 0.01)
        XCTAssertEqual(back[1].maxX, 400 * k, accuracy: 0.01)
        XCTAssertEqual(front[0].width / front[0].height, a4.width / a4.height, accuracy: 0.0001)
        var single = duplex
        single.isDuplex = false
        XCTAssertEqual(single.frames(side: 1, page: a4)[0].minX, 20 * k, accuracy: 0.01)
    }

    func testEnlargesOnlyWhenAsked() {
        let one = a3 { $0.columns = 1 }
        XCTAssertEqual(one.scale(page: CGSize(width: 100, height: 100)), 1)
        XCTAssertGreaterThan(a3 { ($0.columns, $0.enlarges) = (1, true) }.scale(page: CGSize(width: 100, height: 100)), 8)
    }

    // MARK: 隐藏

    private func p(_ kind: ParagraphKind, _ text: String, _ q: QuestionRef?) -> Paragraph {
        var p = Paragraph(kind: kind, content: [.text(text, .normal)], style: ParagraphStyle())
        p.question = q
        return p
    }
    private func paper() -> Document {
        var d = Document(name: "卷", styles: ParagraphStyleTable())
        let q = QuestionRef(category: .three)
        d.paragraphs = [p(.questionTitle, "求值", q), p(.answer, "答案文字", q), p(.analysis, "解析文字", q), p(.body, "后面", nil)]
        d.paragraphs[0].content.append(.choice("B"))
        return d
    }
    private func y(_ l: DocumentLayout, _ i: Int) -> CGFloat? { l.pages[0].lines.first { $0.paragraph == i }?.frame.minY }

    /// 留位隐藏时后面的内容不动，完全隐藏时上移；学生卷留着空括号
    func testBlankKeepsRoom() throws {
        let d = paper(), engine = LayoutEngine()
        let all = engine.layout(d, edition: .all), blank = engine.layout(d, edition: Edition(answers: .blank, analysis: .blank)), hidden = engine.layout(d, edition: .student)
        XCTAssertEqual(try XCTUnwrap(y(blank, 3)), try XCTUnwrap(y(all, 3)), accuracy: 0.01)
        XCTAssertLessThan(try XCTUnwrap(y(hidden, 3)), try XCTUnwrap(y(all, 3)))
        XCTAssertNil(y(hidden, 1))
        XCTAssertEqual(try XCTUnwrap(y(engine.layout(d, edition: Edition(analysis: .hidden)), 1)), try XCTUnwrap(y(all, 1)), accuracy: 0.01, "只隐藏解析时答案照常显示")
    }

    // MARK: 和 EE 对照量出来的间距

    /// 连着的空格每个半格，单个的按字体；段首左括号收半格，折到行首的不收
    func testSpacesAndOpeningBrackets() throws {
        func width(_ s: String) -> CGFloat {
            var d = Document(name: "", styles: ParagraphStyleTable())
            d.paragraphs = [p(.body, s, nil)]
            let line = LayoutEngine().layout(d).pages[0].lines[0]
            return (line.spots.map(\.x).max() ?? 0) - line.origin
        }
        let size = ParagraphStyle().size
        XCTAssertEqual(width("汉  字") - width("汉字"), size, accuracy: 0.01)
        XCTAssertEqual(width("汉   字") - width("汉字"), size * 1.5, accuracy: 0.01)
        XCTAssertLessThan(width("汉 字") - width("汉字"), size * 0.4)
        XCTAssertEqual(width("汉（字）") - width("（字）"), size * 1.5, accuracy: 0.01)
        XCTAssertEqual(width("汉“字”") - width("“字”"), size * 1.5, accuracy: 0.01)
    }

    /// 共几页写的是最后一页的页码
    func testTotalIsLastNumber() {
        var d = Document(name: "节", styles: ParagraphStyleTable())
        d.paragraphs = ["一", "二", "三"].map { p(.body, $0, nil) }
        d.page.footer = "{总页数}"
        d.breakSection(at: 1)
        d.changeSection(at: 1) { $0.startNumber = 98 }
        d.breakSection(at: 2)
        let engine = LayoutEngine(), l = engine.layout(d)
        XCTAssertEqual(l.pages.count, 3)
        XCTAssertEqual(engine.lastNumber(d, l), 99)
    }

    // MARK: 分节

    func testSectionPagesAndMargins() throws {
        var d = Document(name: "节", styles: ParagraphStyleTable())
        d.paragraphs = (["封面"] + (1...120).map { "第\($0)行" } + ["答案"]).map { p(.body, $0, nil) }
        d.breakSection(at: 1)
        d.changeSection(at: 0) { $0.number = nil }
        d.changeSection(at: 1) { s in
            (s.startNumber, s.margins, s.isMirrored) = (1, [40, 20, 10, 20], true)
            s.number = .init(text: "{页码}", side: .center, gap: 10, size: 10)
        }
        d.breakSection(at: 121)
        d.changeSection(at: 121) { ($0.columns, $0.columnGap) = (2, 10) }
        let l = LayoutEngine().layout(d), k = pointsPerMM
        func left(_ page: Int) -> CGFloat { l.pages[page].lines[0].frame.minX }
        XCTAssertEqual(left(1), 40 * k, accuracy: 0.01, "正文第 1 页，装订侧在左")
        XCTAssertEqual(left(2), 10 * k, accuracy: 0.01, "正文第 2 页，装订侧在右")
        let last = l.pages.count - 1
        XCTAssertEqual(l.pages[last].lines.map(\.paragraph), [121], "答案另起一页")
        // 换成单栏、改边距都不影响前面的节
        let before = l.pages.dropLast().map { $0.lines.map(\.frame) }
        d.changeSection(at: 121) { ($0.columns, $0.margins) = (1, nil) }
        XCTAssertEqual(LayoutEngine().layout(d).pages.dropLast().map { $0.lines.map(\.frame) }, before)
    }
}
