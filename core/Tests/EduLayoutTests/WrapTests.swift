import CoreBase
import HostMac
import XCTest
@testable import EduCore
@testable import EduLayout

/// 图的几种环绕，以及学科网出的卷子里常见的写法。数字都是用自造文件在 EE 里量的
final class WrapTests: CoreTestCase {
    private let long = String(repeating: "环绕方式的对照文字写长一些好折行。", count: 14)
    private var options: [Inline] { ["30", "50", "60", "75"].flatMap { [Inline.option, .text($0, .normal)] } }
    private func p(_ content: [Inline], _ kind: ParagraphKind = .body, _ q: QuestionRef? = nil) -> Paragraph {
        var p = Paragraph(kind: kind, content: content, style: ParagraphStyle())
        p.question = q
        return p
    }
    private func figure(_ beside: Figure.Beside?, _ offset: [Double], _ side: TextAlign = .left) -> Figure {
        var f = Figure(width: 90, height: 60, shapes: [.init(kind: .rect, points: [[0, 0], [90, 60]])])
        (f.offset, f.side, f.wraps, f.beside) = (offset, side, true, beside)
        return f
    }
    private func doc(_ figure: Figure, _ paragraphs: [Paragraph]) -> Document {
        var d = Document(name: "图", styles: ParagraphStyleTable())
        (d.figures, d.paragraphs) = (["图": figure], paragraphs)
        return d
    }
    private func map() throws -> WsdMap {
        try JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources/wsd.json")))
    }
    /// 写成 .wsd 再读回来
    private func reopened(_ d: Document, _ change: (inout [UInt8]) throws -> Void = { _ in }) throws -> Document {
        var bytes = [UInt8](try d.wsdData(map: map()))
        try change(&bytes)
        return try Document.wsd(Data(bytes), name: "图", map: map())
    }
    private func lines(_ l: DocumentLayout, _ i: Int) -> [(page: Int, line: LaidLine)] { l.pages.indices.flatMap { n in l.pages[n].lines.filter { $0.paragraph == i }.map { (n, $0) } } }

    /// 字只排在图的一边，或者两边都不排；存成 .wsd 再打开还是原来那种
    func testSides() throws {
        for beside in [nil, .left, .right, Figure.Beside.none] as [Figure.Beside?] {
            let d = doc(figure(beside, [-45, 8], .center), [p([.figure("图"), .text(long, .normal)]), p(options)])
            for d in [d, try reopened(d)] {
                let l = LayoutEngine().layout(d), place = try XCTUnwrap(l.figurePlaces.first).frame
                XCTAssertEqual(d.figures.values.first?.beside, beside)
                let near = lines(l, 0).map(\.line).filter { $0.frame.minY + 4 < place.maxY && $0.frame.maxY - 4 > place.minY }
                let xs = near.flatMap(\.spots).map(\.x)
                if beside == Figure.Beside.none { XCTAssertTrue(near.isEmpty); continue }
                XCTAssertGreaterThan(near.count, 3)
                XCTAssertEqual(xs.contains { $0 < place.minX }, beside != .right)
                XCTAssertEqual(xs.contains { $0 > place.maxX }, beside != .left)
            }
        }
    }

    /// 上下型的图在段落中间：上面排满，越过图接着排，图不跟着往下跑
    func testBandInsideParagraph() throws {
        for d in [doc(figure(Figure.Beside.none, [20, 33]), [p([.figure("图"), .text(long, .normal)])])] { for d in [d, try reopened(d)] {
            let l = LayoutEngine().layout(d), place = try XCTUnwrap(l.figurePlaces.first).frame, all = lines(l, 0).map(\.line)
            XCTAssertEqual(all.filter { $0.frame.maxY < place.minY + 6 }.count, 2)
            XCTAssertTrue(all.allSatisfy { $0.frame.maxY < place.minY + 6 || $0.frame.minY > place.maxY - 1 })
            XCTAssertEqual(place.minY - all[0].frame.minY, 33, accuracy: 6)
        } }
    }

    /// 页底：图放得下、选项放不下时只把选项挪到下一页；图也放不下时图去下一页，后面的字让开它
    func testBandAtPageBottom() throws {
        func paper(_ count: Int) throws -> DocumentLayout {
            LayoutEngine().layout(try reopened(doc(figure(Figure.Beside.none, [20, 2]), (0..<count).map { p([.text("第\($0)行", .normal)]) } + [p([.figure("图")] + options), p([.text("后面一段。", .normal)])])))
        }
        var l = try paper(40)
        XCTAssertEqual(l.figurePlaces.first?.page, 0)
        XCTAssertEqual(lines(l, 40).map(\.page), [1])
        XCTAssertEqual(try XCTUnwrap(l.figurePlaces.first).frame.maxY, 781, accuracy: 2)
        l = try paper(43)
        let place = try XCTUnwrap(l.figurePlaces.first)
        XCTAssertEqual([lines(l, 43)[0].page, place.page, lines(l, 44)[0].page], [0, 1, 1])
        XCTAssertGreaterThan(lines(l, 44)[0].line.frame.minY, place.frame.maxY)
    }

    /// 图挂在第二行时从第二行量，第一、二行不用让
    func testAnchorLine() throws {
        let d = doc(figure(.left, [-100, 20], .right), [p([.text(String(long.prefix(50)), .normal), .figure("图"), .text(long, .normal)])])
        for d in [d, try reopened(d)] {
            let l = LayoutEngine().layout(d), place = try XCTUnwrap(l.figurePlaces.first).frame, all = lines(l, 0).map(\.line)
            XCTAssertEqual(place.minY - all[1].frame.minY, 20, accuracy: 6)
            let ends = all.map { $0.spots.map(\.x).max() ?? 0 }
            XCTAssertGreaterThan(ends[1], place.minX)
            XCTAssertLessThan(ends[2], place.minX)
        }
    }

    /// 题间空和段前取大的那个，不相加
    func testQuestionGap() throws {
        func step(_ gap: UInt8) throws -> Double {
            var paragraphs = (0..<2).map { _ in p([.text("题目", .normal)], .questionTitle, QuestionRef(category: .one)) }
            for i in 0..<2 { paragraphs[i].style.before = 5.67 }
            let d = try reopened(doc(figure(nil, [0, 0]), paragraphs)) { bytes in bytes[try XCTUnwrap(WsdFile(Data(bytes)).styles.examFlagsAt) - 10] = gap }
            let l = LayoutEngine().layout(d)
            return Double(lines(l, 1)[0].line.frame.minY - lines(l, 0)[0].line.frame.minY)
        }
        let none = try step(0)
        XCTAssertEqual(try step(20), none, accuracy: 0.2)
        XCTAssertEqual(try step(60), none + 11.34, accuracy: 0.2)
    }
}
