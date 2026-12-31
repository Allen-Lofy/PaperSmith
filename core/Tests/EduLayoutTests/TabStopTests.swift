import CoreBase
import HostMac
import XCTest
@testable import EduLayout
@testable import EduCore

/// 制表位和多行等号对齐。
final class TabStopTests: CoreTestCase {
    private let mm = pointsPerMM

    private func document(_ texts: [String], _ stops: [TabStop], change: (inout Paragraph) -> Void = { _ in }) -> Document {
        Document(name: "测", paragraphs: texts.map {
            var p = Paragraph(kind: .body, content: Markup().parse($0), style: ParagraphStyle())
            p.style.tabs = stops
            change(&p)
            return p
        }, styles: ParagraphStyleTable())
    }

    /// 第 n 段里某个位置的横坐标，从版心左边算起
    private func x(_ d: Document, _ paragraph: Int, _ offset: Int) throws -> CGFloat {
        let layout = LayoutEngine().layout(d)
        return try XCTUnwrap(layout.rect(of: Caret(paragraph: paragraph, offset: offset))).rect.minX - layout.pages[0].content.minX
    }

    /// 不同宽度的左边，等号落在同一竖线；同一段用换行分行时也一样（B01）
    func testEquals() throws {
        let d = document(["\\tab $S=a$", "\\tab $\\frac{1}{2}abc=d$", "\\tab $=e$", "\\tab $x=1$\\br \\tab $=2$"], [TabStop(40, .equals)])
        for (p, offset) in [(0, 2), (1, 5), (2, 1), (3, 2), (3, 6)] {
            XCTAssertEqual(try x(d, p, offset), 40 * mm, accuracy: 0.01, "第 \(p) 段")
        }
        // 几个等号时对齐第一个
        XCTAssertEqual(try x(document(["\\tab $a=b=c$"], [TabStop(40, .equals)]), 0, 2), 40 * mm, accuracy: 0.01)
    }

    func testOtherKinds() throws {
        let text = "\\tab 12.5\\tab 甲乙"
        XCTAssertEqual(try x(document([text], [TabStop(20), TabStop(60)]), 0, 6), 60 * mm, accuracy: 0.01)
        XCTAssertEqual(try x(document([text], [TabStop(20, .decimal), TabStop(60)]), 0, 3), 20 * mm, accuracy: 0.01)
        XCTAssertEqual(try x(document([text], [TabStop(20), TabStop(60, .right)]), 0, 8), 60 * mm, accuracy: 0.01)
        let d = document([text], [TabStop(20), TabStop(60, .center)])
        XCTAssertEqual((try x(d, 0, 6) + x(d, 0, 8)) / 2, 60 * mm, accuracy: 0.01)
        // 竖线不接制表符
        XCTAssertEqual(try x(document([text], [TabStop(10, .bar), TabStop(20)]), 0, 1), 20 * mm, accuracy: 0.01)
    }

    /// 没有等号、放不下、用完了，都按默认间距
    func testFallback() throws {
        XCTAssertEqual(try x(document(["\\tab 说明"], [TabStop(40, .equals)]), 0, 1), TabStop.step * mm, accuracy: 0.01)
        XCTAssertEqual(try x(document(["\\tab 说明"], [TabStop(40, .equals), TabStop(50)]), 0, 1), 50 * mm, accuracy: 0.01)
        XCTAssertEqual(try x(document(["\\tab $abcdefghijklmnopqrst=1$"], [TabStop(5, .equals)]), 0, 1), TabStop.step * mm, accuracy: 0.01)
    }

    /// 一键对齐算出的位置，每行都放得下；有编号和缩进时也是
    func testAutomaticPosition() throws {
        var d = document(["$S=a$", "$\\frac{1}{2}abc+d=d$\\br $=e$", "没有等号"], [])
        d.paragraphs[0].item = .number
        d.paragraphs[1].style.leftIndent = 2
        let position = try XCTUnwrap(LayoutEngine().equalsPosition(for: 0...2, in: d))
        XCTAssertNil(LayoutEngine().equalsPosition(for: 2...2, in: d))
        for i in 0...1 {
            d.paragraphs[i].content = d.paragraphs[i].content.tabbedAtRelations
            d.paragraphs[i].style.tabs = [TabStop(position, .equals)]
        }
        for (p, offset) in [(0, 2), (1, 7), (1, 11)] { XCTAssertEqual(try x(d, p, offset), position * mm, accuracy: 0.01) }
    }

    /// aligned 环境：等号在同一竖线
    func testAlignedFormula() throws {
        let d = document(["$\\begin{aligned}a+b+c&=d\\\\x&=e\\end{aligned}$"], []), layout = LayoutEngine().layout(d)
        let xs = try [(0, 6), (1, 2)].map { slot, offset in
            try XCTUnwrap(layout.rect(of: Caret(paragraph: 0, path: [CaretStep(offset: 0, slot: slot)], offset: offset))).rect.minX
        }
        XCTAssertEqual(xs[0], xs[1], accuracy: 0.01)
    }

    /// 有制表位时每个光标位置仍能显示和点回
    func testCarets() throws {
        let d = document(["甲\\tab $S=a$\\tab 12.5\\tab 末\\br \\tab $=2$"], [TabStop(30, .equals), TabStop(60, .right, leader: .dots), TabStop(70, .bar), TabStop(80, .center)]), layout = LayoutEngine().layout(d)
        for offset in 0...d.paragraphs[0].content.length {
            let (page, rect) = try XCTUnwrap(layout.rect(of: Caret(paragraph: 0, offset: offset)))
            let hit = try XCTUnwrap(layout.caret(at: CGPoint(x: rect.minX, y: rect.midY), page: page))
            XCTAssertEqual(hit.offset, offset)
        }
    }
}
