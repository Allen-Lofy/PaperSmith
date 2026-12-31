import CoreBase
import HostMac
import XCTest
@testable import EduCore

final class FigureEditingTests: CoreTestCase {
    /// 曲线上的点带着两边的控制点走；封闭曲线的首尾是同一点
    func testMoveCurveNodes() {
        var s = Figure.Shape(kind: .path, path: "M 0 0 C 1 0 9 10 10 10 C 11 10 20 1 20 0")
        s.moveNode(3, to: [10, 15])
        XCTAssertEqual(s.nodes.map(\.point), [[0, 0], [1, 0], [9, 15], [10, 15], [11, 15], [20, 1], [20, 0]])
        s.moveNode(1, to: [2, 2])
        XCTAssertEqual(s.nodes[0].point, [0, 0], "控制点只动自己")
        var circle = Figure.Shape(kind: .circle, points: [[0, 0]], radius: 10)
        circle.loosen()
        circle.moveNode(0, to: [12, 0])
        let points = circle.nodes.map(\.point)
        XCTAssertEqual(points.first, points.last)
        XCTAssertEqual(points[0], [12, 0])
    }

    /// 圆等比缩放还是圆，压扁成椭圆，转 90 度后宽高互换；矩形斜着转成多边形
    func testTransformKinds() {
        var c = Figure.Shape(kind: .circle, points: [[10, 10]], radius: 5)
        c.apply(.scale(2, 2, around: [10, 10]))
        XCTAssertEqual(c.radius, 10)
        c.apply(.scale(1, 0.5, around: [10, 10]))
        XCTAssertEqual(c.kind, .ellipse)
        XCTAssertEqual(c.points, [[0, 5], [20, 15]])
        c.apply(.rotate(90, around: [10, 10]))
        XCTAssertEqual(Figure.Element.shape(c).bounds, [5, 0, 15, 20])
        var r = Figure.Shape(kind: .rect, points: [[0, 0], [10, 10]])
        r.apply(.rotate(45, around: [5, 5]))
        XCTAssertEqual(r.kind, .polygon)
        XCTAssertEqual(r.points[0][0], 5, accuracy: 1e-9)
    }

    /// 元素的次序和层号互相换算不变
    func testElementsKeepOrder() {
        var f = Figure(width: 10, height: 10, shapes: [.init(kind: .line, points: [[0, 0], [1, 1]]), .init(kind: .circle, points: [[5, 5]], radius: 2)])
        f.pictures = [.init(name: "图", frame: [0, 0, 5, 5], layer: 1)]
        f.texts = [.init(frame: [0, 0], paragraphs: [Paragraph(kind: .body, content: [.text("A", .normal)], style: ParagraphStyle())], pin: [0.5, 0.5], layer: 2)]
        let old = f
        f.elements = f.elements
        XCTAssertEqual(f, old)
    }

    /// 合并区域碰到已经合并的格时向外扩；在合并过的格中间插行，格变高
    func testTableStructure() {
        var t = Table(rows: 3, columns: 3, width: 90, style: ParagraphStyle())
        t.merge([0, 4])
        XCTAssertEqual(t.cells.count, 6)
        XCTAssertEqual(t.region([0, 5]).count, t.cells.count, "碰到大格就要整个包进来")
        t.insertRow(at: 1)
        XCTAssertEqual(t.cells[0].rowEnd, 3)
        XCTAssertEqual(t.heights.count, 4)
        t.removeRows(0...2)
        XCTAssertEqual(t.heights.count, 1)
        XCTAssertEqual(t.cells.count, 3)
        // 每个格子恰好被盖住一次
        for r in t.heights.indices { for c in t.widths.indices { XCTAssertEqual(t.cells.filter { $0.row <= r && $0.rowEnd > r && $0.column <= c && $0.columnEnd > c }.count, 1) } }
    }
}
