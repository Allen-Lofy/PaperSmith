import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// 标题装饰怎么撑开、换色、从图形做成。撑开的数值和 EE 的画面对照过
final class OrnamentTests: CoreTestCase {
    /// 编号区 0–30，标题区 30–70，总宽 80
    private func box(_ change: (inout Ornament) -> Void = { _ in }) -> Ornament {
        var o = Ornament()
        (o.frame, o.number, o.baseline, o.text, o.numberRoom, o.size) = ([0, 0, 80, 20], [15, 14], 14, [30, 70], 1, 10)
        o.shapes = [.init(kind: .path, path: "M 0 0 L 80 0 L 80 20 L 0 20 Z", width: 0, fill: "#1E3F7A")]
        change(&o)
        return o
    }
    private func right(_ p: Ornament.Placed) -> Double { FigureTrace(p.figure.shapes[0].path!).steps.flatMap(\.points).map { $0[0] }.max()! }

    func testStretch() throws {
        // 放得下时是原样；编号、标题各撑各的
        var p = try XCTUnwrap(box().placed(size: 10, numberWidth: 8, room: 400) { _ in 30 })
        XCTAssertEqual([right(p), p.numberX, p.textX, p.baseline], [80, 15, 30, 14])
        p = try XCTUnwrap(box().placed(size: 10, numberWidth: 26, room: 400) { _ in 30 })
        XCTAssertEqual([right(p), p.numberX, p.textX], [96, 23, 46])
        p = try XCTUnwrap(box().placed(size: 10, numberWidth: 8, room: 400) { _ in 100 })
        XCTAssertEqual([right(p), p.textX], [140, 30])
        // 编号不够宽时靠左、靠右；预留 10，编号 4
        XCTAssertEqual([NumberFormat.Align.left, .right].map { box().placed(size: 10, numberWidth: 4, numberAlign: $0, room: 400) { _ in 30 }?.numberX }, [12, 18])
        // 关掉以后不撑
        p = try XCTUnwrap(box { $0.options = [] }.placed(size: 10, numberWidth: 26, room: 400) { _ in 100 })
        XCTAssertEqual([right(p), p.textX], [80, 30])
        // 字号加倍，全部加倍
        p = try XCTUnwrap(box().placed(size: 20, numberWidth: 8, room: 400) { _ in 30 })
        XCTAssertEqual([right(p), p.textX, p.figure.height], [160, 60, 40])
        // 标题不能把它撑出这一行
        p = try XCTUnwrap(box().placed(size: 10, numberWidth: 8, room: 120) { _ in 300 })
        XCTAssertEqual(right(p), 120)
    }

    func testFullWidth() throws {
        var o = box { $0.options.insert(.fillsWidth) }
        var p = try XCTUnwrap(o.placed(size: 10, numberWidth: 8, room: 400) { _ in 30 })
        XCTAssertEqual([right(p), p.textX], [400, 30])
        // 标题在撑开以后的地方里靠右、居中
        o.align = .right
        XCTAssertEqual(o.placed(size: 10, numberWidth: 8, room: 400) { _ in 30 }?.textX, 360)
        o.align = .center
        XCTAssertEqual(o.placed(size: 10, numberWidth: 8, room: 400) { _ in 30 }?.textX, 195)
        // 左右各一条附加切割线：多出来的平分，标题留在中间
        o = box { $0.options.formUnion([.fillsWidth, .usesExtraCuts]); $0.cuts = [5, 75] }
        p = try XCTUnwrap(o.placed(size: 10, numberWidth: 8, room: 400) { _ in 30 })
        XCTAssertEqual([right(p), p.numberX, p.textX], [400, 175, 190])
    }

    func testColors() {
        var o = box { $0.shapes.append(.init(kind: .path, path: "M 0 0 L 1 1", width: 1, color: "#DCE4F2")); $0.shapes.append(.init(kind: .path, path: "M 0 0 L 1 1", width: 0, fill: "#FFFFFF")); $0.numberFont = TextFormat(); $0.numberFont?.color = "#1E3F7A" }
        XCTAssertEqual(o.colors, ["#1E3F7A", "#DCE4F2", "#FFFFFF"])
        o.replace("#1E3F7A", with: "#7A1E1E")
        XCTAssertEqual([o.colors[0], o.numberFont?.color], ["#7A1E1E", "#7A1E1E"])
        // 整体换色：主色就是选的颜色，浅的还是浅的，白的不动
        o.tint("#1E7A3F")
        XCTAssertEqual([o.colors[0], o.numberFont?.color, o.colors[2]], ["#1E7A3F", "#1E7A3F", "#FFFFFF"])
        XCTAssertNotEqual(o.colors[1], "#DCE4F2")
    }

    func testMaking() throws {
        var f = Figure(width: 0, height: 0, shapes: [.init(kind: .rect, points: [[10, 10], [110, 30]], width: 0, fill: "#1E3F7A"), .init(kind: .circle, points: [[20, 20]], radius: 5, width: 0, fill: "#FFFFFF")])
        let one = Paragraph(kind: .body, content: [.text("1", .normal)], style: ParagraphStyle())
        f.texts = [.init(frame: [15, 14, 10, 12], paragraphs: [one])]
        let o = try Ornament(name: "甲", figure: f, size: 10)
        XCTAssertEqual(o.frame, [0, 0, 100, 20])
        XCTAssertEqual(o.number[0], 10)
        XCTAssertTrue(o.shapes.allSatisfy { $0.kind == .path })
        XCTAssertTrue(o.text[0] > 15 && o.text[1] > o.text[0] && o.text[1] <= 100)
        XCTAssertThrowsError(try Ornament(name: "", figure: Figure(width: 1, height: 1), size: 10))
        let extra = f.texts![0]
        f.texts?.append(extra)
        XCTAssertThrowsError(try Ornament(name: "", figure: f, size: 10)) { XCTAssertEqual($0 as? Ornament.Problem, .tooManyNumbers) }
        f.texts = nil
        f.pictures = [.init(name: "图", frame: [0, 0, 1, 1])]
        XCTAssertThrowsError(try Ornament(name: "", figure: f, size: 10)) { XCTAssertEqual($0 as? Ornament.Problem, .unsupported("图片")) }
    }

    /// 没有编号的标题选用后变成带空标签的，去掉时变回来；前后缀藏起来但不丢
    func testApplying() {
        func p(_ kind: ParagraphKind, _ item: ItemKind) -> Paragraph { var p = Paragraph(kind: kind, content: [.text("甲", .normal)], style: ParagraphStyle()); p.item = item; return p }
        var d = Document(name: "", paragraphs: [p(.heading2, .none), p(.heading2, .none), p(.heading3, .number)], styles: ParagraphStyleTable())
        d.setOrnament(box { $0.numberFont = TextFormat(); $0.numberFont?.color = "#FFFFFF" }, in: .similar, from: 0...0)
        XCTAssertEqual(d.paragraphs.map(\.item), [.label, .label, .number])
        XCTAssertEqual(d.paragraphs[1].style.numberColor, "#FFFFFF")
        XCTAssertEqual(d.styles.definition(for: StyleFeature(kind: .heading2))?.style.ornament, d.paragraphs[0].style.ornament)
        d.setOrnament(nil, in: .similar, from: 0...0)
        XCTAssertEqual(d.paragraphs.map(\.item), [.none, .none, .number])
        XCTAssertNil(d.paragraphs[0].style.ornament)
        d.setOrnament(box { $0.options.insert(.hidesAffixes) }, in: .selection, from: 2...2)
        XCTAssertEqual(d.numbering()[d.paragraphs[2].id], "1")
        d.setOrnament(nil, in: .selection, from: 2...2)
        XCTAssertEqual(d.numbering()[d.paragraphs[2].id], "1.")
    }
}
