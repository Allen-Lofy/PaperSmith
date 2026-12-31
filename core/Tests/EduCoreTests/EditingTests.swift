import CoreBase
import HostMac
import XCTest
@testable import EduCore

final class EditingTests: CoreTestCase {
    private func style(_ color: String) -> ParagraphStyle { var s = ParagraphStyle(); s.color = color; return s }

    private func document(_ kinds: [ParagraphKind], table: [StyleDefinition] = []) -> Document {
        Document(name: "测试", paragraphs: kinds.enumerated().map { Paragraph(kind: $1, content: [.text("第\($0)段", .normal)], style: ParagraphStyle()) },
                 styles: ParagraphStyleTable(definitions: table))
    }

    /// EE-06-01、EE-06-11、EE-06-12
    func testF9CreatesSplitsAndDissolves() {
        var d = document([.body, .body, .body])
        d.toggleQuestion(in: 0...2)
        XCTAssertEqual(d.paragraphs.map(\.kind), [.questionTitle, .stem, .stem])
        XCTAssertEqual(d.questionRange(at: 1), 0...2)

        d.toggleQuestion(in: 1...1)
        XCTAssertEqual(d.paragraphs.map(\.kind), [.questionTitle, .questionTitle, .stem])
        XCTAssertEqual(d.questionRange(at: 0), 0...0)
        XCTAssertEqual(d.questionRange(at: 2), 1...2)

        d.toggleQuestion(in: 1...1)
        XCTAssertEqual(d.paragraphs.map(\.kind), [.questionTitle, .body, .body])
        XCTAssertEqual(d.paragraphs[2].plainText, "第2段")
    }

    /// EE-06-10：上方二类、下方三类，取二类
    func testNewQuestionLearnsCategoryFromAbove() {
        var d = document([.body, .body, .body])
        d.setCategory(.two, in: 0...0)
        d.setCategory(.three, in: 2...2)
        d.toggleQuestion(in: 1...1)
        XCTAssertEqual(d.paragraphs[1].question?.category, .two)
    }

    /// EE-06-14：题内改类作用于整题
    func testCategoryChangesWholeQuestion() {
        var d = document([.body, .body])
        d.toggleQuestion(in: 0...1)
        d.setCategory(.three, in: 1...1)
        XCTAssertEqual(d.paragraphs.map { $0.question?.category }, [.three, .three])
    }

    /// EE-05-03、EE-05-04：先上、后下、再查表
    func testNearestStyleOrder() {
        var d = document([.heading1, .body, .heading1], table: [StyleDefinition(feature: StyleFeature(kind: .heading1), style: style("表"))])
        d.paragraphs[0].style = style("上")
        d.paragraphs[2].style = style("下")
        let feature = StyleFeature(kind: .heading1)
        XCTAssertEqual(d.learnedStyle(for: feature, at: 1).color, "上")
        d.paragraphs[0].kind = .body
        XCTAssertEqual(d.learnedStyle(for: feature, at: 1).color, "下")
        d.paragraphs[2].kind = .body
        XCTAssertEqual(d.learnedStyle(for: feature, at: 1).color, "表")
    }

    /// EE-07-12、EE-07-14：F3 只影响同类，保留各段对齐方式
    func testSpreadKeepsAlignmentAndOtherKinds() {
        var d = document([.body, .body, .heading1])
        d.paragraphs[0].style.color = "红"
        d.paragraphs[1].style.align = .center
        XCTAssertEqual(d.spreadStyle(from: 0...0), 1)
        XCTAssertEqual(d.paragraphs[1].style.color, "红")
        XCTAssertEqual(d.paragraphs[1].style.align, .center)
        XCTAssertNotEqual(d.paragraphs[2].style.color, "红")
        XCTAssertEqual(d.styles.definitions.count, 1)
    }

    /// EE-07-16、EE-07-17：没有定义时借用题目的框，有了独立定义就不再跟随
    func testQuestionPartsBorrowFrameUntilDefined() {
        var d = document([.body, .body])
        d.toggleQuestion(in: 0...1)
        d.toggleRole(.answer, in: 1...1)
        d.paragraphs[0].style.fill = "灰"
        d.spreadStyle(from: 0...0)
        XCTAssertEqual(d.paragraphs[1].style.fill, "灰")

        d.paragraphs[1].style.fill = nil
        d.spreadStyle(from: 1...1)
        d.paragraphs[0].style.fill = "绿"
        d.spreadStyle(from: 0...0)
        XCTAssertNil(d.paragraphs[1].style.fill)
    }

    func testNumberingContinuesAcrossHeadings() {
        var d = document([.heading1, .body, .heading1, .body])
        d.paragraphs[0].item = .number
        d.paragraphs[2].item = .number
        d.toggleQuestion(in: 1...1)
        d.toggleQuestion(in: 3...3)
        let numbers = d.numbering()
        XCTAssertEqual(d.paragraphs.map { numbers[$0.id] }, ["1.", "1.", "2.", "2."])
        XCTAssertEqual(NumberFormat(numerals: .chinese, suffix: "、").text(12), "十二、")
    }

    /// EE-05-13：标题2 挂在标题1 下，副标题不进导航
    func testOutlineDepth() {
        let d = document([.bigTitle, .subtitle, .heading1, .heading2, .heading1])
        XCTAssertEqual(d.outline(showing: []).map(\.depth), [0, 0, 1, 0])
    }

    func testMarkup() {
        let m = Markup(symbols: ["le": "≤"])
        XCTAssertEqual(m.parse("若 $x\\le 0$"), [.text("若 ", .normal), .text("x≤0", .math)])
        XCTAssertEqual(m.parse("$\\frac{1}{x^2}$"), [.fraction([.text("1", .math)], [.text("x", .math), .script(sup: [.text("2", .math)], sub: nil)])])
        XCTAssertEqual(m.parse("$\\interval{\\{}{\\}}{a}$"), [.fence(left: "{", right: "}", rows: [[.text("a", .math)]])])
        XCTAssertEqual(m.parse("$\\cases{a\\tab b;c}$"), [.fence(left: "{", right: "", rows: [[.text("a", .math), .tab, .text("b", .math)], [.text("c", .math)]])])
    }
}
