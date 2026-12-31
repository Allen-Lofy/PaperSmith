import CoreBase
import HostMac
import XCTest
@testable import EduLayout
@testable import EduCore

final class PaginationTests: CoreTestCase {
    private let styles = ParagraphStyleTable(definitions: [])
    private let markup = Markup(symbols: ["infty": "∞", "cup": "∪"])

    private func paragraph(_ kind: ParagraphKind, _ text: String, in ref: QuestionRef? = nil) -> Paragraph {
        var p = Paragraph(kind: kind, content: markup.parse(text), style: ParagraphStyle())
        p.question = ref
        return p
    }

    private func document(_ paragraphs: [Paragraph]) -> Document { Document(name: "测试", paragraphs: paragraphs, styles: styles) }

    private func question(parts: Int = 1, answer: Bool = true) -> [Paragraph] {
        let ref = QuestionRef(category: .one)
        return [paragraph(.questionTitle, "题目", in: ref)] + (0..<parts).map { _ in paragraph(.stem, "题干", in: ref) }
            + (answer ? [paragraph(.answer, "【答案】甲", in: ref), paragraph(.analysis, "【解析】乙", in: ref)] : [])
    }

    private func pages(_ layout: DocumentLayout, _ range: Range<Int>) -> Set<Int> {
        Set(layout.pages.indices.filter { page in layout.pages[page].lines.contains { range.contains($0.paragraph) } })
    }

    private var longOptions: Paragraph {
        paragraph(.options, "\\opt $(-\\infty,2]$\\opt $(-\\infty,-1)\\cup(-1,2]$\\opt $[-1,2]$\\opt $(-1,2]$")
    }

    /// 每一项的墨迹右边不越过下一列的起点
    private func assertNoOverlap(_ layout: DocumentLayout, columns: Int, slack: CGFloat = 1.5, file: StaticString = #filePath, line: UInt = #line) {
        for laid in layout.pages[0].lines {
            var starts: [CGFloat] = [], ends: [CGFloat] = []
            for op in laid.ops {
                guard case .glyphs(let text, let origin, _) = op else { continue }
                starts.append(origin.x)
                ends.append(origin.x + FontCache.shared.width(text))
            }
            let order = starts.indices.sorted { starts[$0] < starts[$1] }
            for (a, b) in zip(order, order.dropFirst()) { XCTAssertLessThanOrEqual(ends[a], starts[b] + slack, "压字", file: file, line: line) }
        }
    }

    /// 审核第 2 项：四列加四号字以前会压字
    func testOptionsNeverOverlap() {
        for size in [10.5, 14, 18, 24, 36] {
            for columns in [nil, 1, 2, 3, 4, 6] as [Int?] {
                var p = longOptions
                p.style.size = size
                p.optionColumns = columns
                let layout = LayoutEngine().layout(document([p]))
                // 公式里负号和 ∞ 的字框本来就略有重叠，按字号放宽
                assertNoOverlap(layout, columns: columns ?? 4, slack: max(1.5, size * 0.045))
                XCTAssertTrue(layout.pages[0].lines.allSatisfy { $0.frame.maxX <= layout.content.maxX + 1 }, "\(size) 磅 \(columns ?? 0) 列超出版心")
            }
        }
    }

    /// 默认列数按内容自动减少，指定的列数尽量保留
    func testColumnChoice() {
        func rows(_ size: Double, _ columns: Int?) -> (Int, [LayoutNotice]) {
            var p = longOptions
            p.style.size = size
            p.optionColumns = columns
            let layout = LayoutEngine().layout(document([p]))
            return (layout.pages[0].lines.count, layout.notices)
        }
        XCTAssertEqual(rows(9, nil).0, 1)
        XCTAssertEqual(rows(14, nil).0, 2, "自动列数从 4 列直接退到 2 列，不排成 3+1")
        XCTAssertTrue(rows(14, 4).1.isEmpty, "四列能折行放下，不用提示")
        XCTAssertFalse(rows(48, 6).1.isEmpty)
    }

    /// 审核“题目和选项被翻到两页”：不管前面有多少行，题目都和后面的内容在一起
    func testQuestionStaysTogether() {
        for lead in 36...50 {
            let q = question(parts: 2)
            let layout = LayoutEngine().layout(document((0..<lead).map { _ in paragraph(.body, "正文") } + q))
            XCTAssertEqual(pages(layout, lead..<(lead + q.count)).count, 1, "前面 \(lead) 行")
        }
    }

    /// 超过半页的题可以跨页，但题目不能单独留在页末；标题跟着后面的题走
    func testLongQuestionAndHeading() {
        for lead in 30...50 {
            let head = (0..<lead).map { _ in paragraph(.body, "正文") } + [paragraph(.heading1, "选择题")]
            let layout = LayoutEngine().layout(document(head + question(parts: 60)))
            XCTAssertEqual(pages(layout, lead..<(lead + 3)).count, 1, "前面 \(lead) 行")
            XCTAssertLessThanOrEqual(layout.pages.count, 4)
        }
    }

    func testForcedBreaks() {
        var a = question(), b = question()
        for i in a.indices { a[i].question?.breaksAfter = true }
        XCTAssertEqual(LayoutEngine().layout(document(a)).pages.count, 1, "最后一题不多出空白页")
        XCTAssertEqual(LayoutEngine().layout(document(a + b)).pages.count, 2)
        for i in a.indices { a[i].question?.breaksAfter = false }
        b[0].startsPage = true
        XCTAssertEqual(LayoutEngine().layout(document(a + b)).pages.count, 2)
    }

    /// 换栏：还有下一栏就到下一栏，没有就到下一页（和 EE 导出的一样）
    func testColumnBreaks() {
        var d = document((0..<3).map { _ in paragraph(.body, "文字") })
        d.paragraphs[1].startsColumn = true
        XCTAssertEqual(LayoutEngine().layout(d).pages.count, 2)
        d.page.columns = 2
        var layout = LayoutEngine().layout(d)
        XCTAssertEqual(layout.pages.count, 1)
        XCTAssertGreaterThan(layout.firstLine(of: 1)!.line.frame.minX, layout.firstLine(of: 0)!.line.frame.maxX)
        XCTAssertEqual(layout.firstLine(of: 1)!.line.frame.minY, layout.firstLine(of: 0)!.line.frame.minY, accuracy: 0.01)
        d.paragraphs[2].startsColumn = true
        layout = LayoutEngine().layout(d)
        XCTAssertEqual(pages(layout, 2..<3), [1])
        d.paragraphs[0].startsColumn = true
        XCTAssertEqual(pages(LayoutEngine().layout(d), 0..<1), [0], "第一段换栏不留空栏")
    }

    /// 学生卷不排答案和解析，题目之间不留空，题号不变；答题空间只在学生卷出现
    func testStudentEdition() {
        var a = question()
        let b = question()
        let engine = LayoutEngine()
        func gap(_ edition: Edition) -> CGFloat {
            let layout = engine.layout(document(a + b), edition: edition)
            return layout.firstLine(of: 4)!.line.frame.minY - layout.firstLine(of: 1)!.line.frame.maxY
        }
        let layout = engine.layout(document(a + b), edition: .student)
        XCTAssertEqual(layout.pages[0].lines.map(\.paragraph), [0, 1, 4, 5])
        XCTAssertEqual(gap(.student), 0, accuracy: 0.01)
        let teacher = gap(.teacher)
        for i in a.indices { a[i].question?.answerSpace = 30 }
        XCTAssertEqual(gap(.student), 30 * pointsPerMM, accuracy: 0.01)
        XCTAssertEqual(gap(.teacher), teacher, accuracy: 0.01)
    }

    /// 选项折行后，每个光标位置仍能显示和点回
    func testWrappedOptionCarets() throws {
        var p = longOptions
        p.style.size = 18
        p.optionColumns = 4
        let d = document([p]), layout = LayoutEngine().layout(d)
        XCTAssertGreaterThan(layout.pages[0].lines.count, 1)
        var caret = d.start(of: 0)
        while true {
            let (page, rect) = try XCTUnwrap(layout.rect(of: caret), "没有落点：\(caret)")
            let hit = try XCTUnwrap(layout.caret(at: CGPoint(x: rect.minX, y: rect.midY), page: page))
            XCTAssertEqual(try XCTUnwrap(layout.rect(of: hit)).rect.minX, rect.minX, accuracy: 0.6)
            let next = d.moved(caret, forward: true)
            if next.isSamePlace(caret) { break }
            caret = next
        }
    }

    /// 竖着合并的格里有字跨过行线时，几行并成一块画，每格的框仍只占自己的行
    func testMergedCells() throws {
        func cell(_ c: Range<Int>, _ r: Range<Int>, _ content: [Inline]) -> Table.Cell {
            .init(column: c.lowerBound, row: r.lowerBound, columnEnd: c.upperBound, rowEnd: r.upperBound, paragraphs: [Paragraph(kind: .body, content: content, style: ParagraphStyle())])
        }
        func text(_ s: String) -> [Inline] { [.text(s, .normal)] }
        let table = Table(widths: [100, 100, 80], heights: [30, 30], cells: [cell(0..<2, 0..<1, text("横")), cell(2..<3, 0..<2, text("竖")), cell(0..<1, 1..<2, text("甲")), cell(1..<2, 1..<2, text("乙"))])
        let d = Document(name: "测", paragraphs: [Paragraph(kind: .body, content: [.table(table)], style: ParagraphStyle())], styles: styles)
        // 一格可能分几块画，合起来应正好是它占的行和列
        var frames: [Int: CGRect] = [:]
        for zone in LayoutEngine().layout(d).pages[0].lines.flatMap(\.zones) { frames[zone.slots.lowerBound] = (frames[zone.slots.lowerBound] ?? zone.frame).union(zone.frame) }
        let origin = try XCTUnwrap(frames[0]?.origin)
        for (slot, expected) in [CGRect(x: 0, y: 0, width: 200, height: 30), CGRect(x: 200, y: 0, width: 80, height: 60), CGRect(x: 0, y: 30, width: 100, height: 30), CGRect(x: 100, y: 30, width: 100, height: 30)].enumerated() {
            let frame = try XCTUnwrap(frames[slot]).offsetBy(dx: -origin.x, dy: -origin.y)
            for (a, b) in [(frame.minX, expected.minX), (frame.minY, expected.minY), (frame.width, expected.width), (frame.height, expected.height)] { XCTAssertEqual(a, b, accuracy: 0.01, "第 \(slot) 格") }
        }
    }
}

extension PaginationTests {
    func testEERepeatedSectionAndDivider() throws {
        var a = paragraph(.body, "甲"), b = paragraph(.body, "乙"), c = paragraph(.body, "丙")
        a.section = "同一母版"
        b.startsPage = true
        c.section = a.section
        var section = PageSection()
        section.number = .init(text: "{页码}", side: .inner)
        section.columns = 2
        section.divider = .init(width: 0, kind: 3, color: "#0000FF")
        var d = document([a, b, c])
        d.sections["同一母版"] = section
        let pages = LayoutEngine().layout(d).pages
        XCTAssertEqual(pages.count, 3)
        for (i, page) in pages.enumerated() {
            guard case let .glyphs(_, point, _)? = page.furniture.first else { return XCTFail("缺页码") }
            XCTAssertEqual(point.x < page.content.midX, i != 1)
            guard case let .stroke(path, width, ink, _, _, _)? = page.backdrop.last else { return XCTFail("缺分栏线") }
            XCTAssertEqual(path.boundingBox.midX, page.content.midX, accuracy: 0.01)
            XCTAssertEqual(ink.hex, "#0000FF")
            XCTAssertGreaterThan(width, 0)
        }
    }

    func testEEChoiceTabAndNumberWrap() throws {
        var choice = paragraph(.stem, "题干")
        choice.content += [.tab, .choice("A")]
        let engine = LayoutEngine()
        let line = try XCTUnwrap(engine.layout(document([choice])).pages.first?.lines.first)
        XCTAssertEqual(line.frame.maxX, line.limit, accuracy: 0.01)
        choice.style.tabs = [TabStop(30)]
        let tab = try XCTUnwrap(engine.layout(document([choice])).pages.first?.lines.first)
        XCTAssertLessThan(tab.frame.maxX, tab.limit - 10)
        var p = paragraph(.stem, String(repeating: "中", count: 100))
        p.item = .number
        p.style.leftIndent = 2
        p.style.firstLineIndent = -2
        for prefix in ["", "这是一个宽编号"] {
            p.style.numberFormat.prefix = prefix
            let lines = engine.layout(document([p])).pages[0].lines
            let expected = max(2 * p.style.size, Double(engine.numberWidth(of: p, prefix + "1.")))
            XCTAssertGreaterThan(lines.count, 1)
            // 编号比悬挂的距离宽时，只有第一行往右让，折行仍回到悬挂的位置
            for (n, row) in lines.enumerated() {
                let start = try XCTUnwrap(row.spots.first)
                XCTAssertEqual(start.x - row.origin, n == 0 ? expected : 2 * p.style.size, accuracy: 0.01)
            }
        }
    }
}
