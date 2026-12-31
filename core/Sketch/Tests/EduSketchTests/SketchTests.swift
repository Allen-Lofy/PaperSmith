import CoreBase
import EduCore
import EduSketch
import GeoKernel
import HostMac
import XCTest
@testable import EduCore
@testable import EduSketch

final class SketchTests: CoreTestCase {
    private let look = SketchDrawing.Look(unit: 20, line: 0.6, label: 10.5, point: 1.2)

    private func draw(_ sketch: Sketch) -> SketchDrawing {
        SketchDrawing(sketch, look: look) { latex, size, color in
            var p = Paragraph(kind: .body, content: [.text(latex, .normal)], style: ParagraphStyle())
            if !color.isEmpty { p.style.color = color }
            return (p, CGSize(width: Double(min(latex.count, 3)) * size / 2, height: size))
        }
    }
    private func sketch(_ definitions: [Definition], axes: Bool = true) -> Sketch {
        var s = axes ? Sketch.axes(x: -4...4, y: -3...3) : Sketch()
        for d in definitions { s.add(d, label: LabelSpec(visible: false)) }
        return s
    }
    private func shapes(_ d: SketchDrawing) -> [Figure.Shape] { d.elements.compactMap { if case .shape(let s) = $0 { s } else { nil } } }
    private func texts(_ d: SketchDrawing) -> [String] { d.elements.compactMap { if case .text(let t) = $0 { t.paragraphs[0].plainText } else { nil } } }

    /// 路径上均匀取的点，换回画板坐标
    private func points(_ s: Figure.Shape) -> [[Double]] {
        var out: [[Double]] = [], last = [0.0, 0.0]
        for step in Figure.Shape.steps(of: s.path ?? "") {
            if step.command == "C" {
                let p = [last] + step.points
                for i in 0...10 {
                    let t = Double(i) / 10, u = 1 - t, w = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
                    out.append([0, 1].map { axis in zip(w, p).reduce(0) { $0 + $1.0 * $1.1[axis] } })
                }
            } else { out += step.points }
            last = step.points.last ?? last
        }
        return out.map { [$0[0] / look.unit, -$0[1] / look.unit] }
    }
    private func curves(_ s: Sketch) -> [Figure.Shape] { shapes(draw(s)).filter { $0.path?.contains("C") == true } }

    func testCurveStaysOnTheFunction() {
        for (text, f) in [("x^2-2", { $0 * $0 - 2 }), ("sin(2x)", { sin(2 * $0) }), ("exp(x)/4", { exp($0) / 4 })] as [(String, (Double) -> Double)] {
            let found = curves(sketch([.function(expr: text, xMin: nil, xMax: nil)])).flatMap(points)
            XCTAssertGreaterThan(found.count, 20, text)
            for p in found { XCTAssertLessThan(abs(p[1] - f(p[0])) / max(1, abs(f(p[0] + 0.001) - f(p[0])) * 1000), 0.02, "\(text) \(p)") }
            XCTAssertLessThanOrEqual(found.map { $0[1] }.max()!, 3.01)
        }
    }

    func testBreaksAtAsymptotesAndJumps() {
        XCTAssertEqual(curves(sketch([.function(expr: "tan(x)", xMin: nil, xMax: nil)])).count, 3)
        XCTAssertEqual(curves(sketch([.function(expr: "1/x", xMin: nil, xMax: nil)])).count, 2)
        // 每一段是水平线，跳的地方不连
        for s in shapes(draw(sketch([.function(expr: "floor(x)", xMin: -2, xMax: 2)]))) where s.color != nil && s.path != nil {
            let y = points(s).map { $0[1] }
            XCTAssertLessThan(y.max()! - y.min()!, 0.01)
        }
    }

    func testDomainAndHalfDefinedFunctions() {
        let limited = curves(sketch([.function(expr: "x^2", xMin: 0, xMax: 1)])).flatMap(points).map { $0[0] }
        XCTAssertEqual(limited.min()!, 0, accuracy: 0.01)
        XCTAssertEqual(limited.max()!, 1, accuracy: 0.01)
        XCTAssertEqual(curves(sketch([.function(expr: "sqrt(x)", xMin: nil, xMax: nil)])).flatMap(points).map { $0[0] }.min()!, 0, accuracy: 0.01)
    }

    func testAxes() {
        var s = Sketch.axes(x: -2...3, y: -1...2)
        XCTAssertEqual(Set(texts(draw(s))), ["x", "y", "O"])
        XCTAssertEqual(shapes(draw(s)).count, 2)
        guard case .axes(var spec) = s.objects[0].definition else { return XCTFail() }
        (spec.showTicks, spec.showNumbers) = (true, true)
        spec.setStep(axis: 0, .pi / 2, "pi/2")
        s.objects[0].definition = .axes(spec)
        let found = texts(draw(s))
        XCTAssertTrue(found.contains { $0.contains("\\pi") }, "\(found)")
        XCTAssertTrue(found.contains("1"))
        let b = Figure.bounds(of: draw(s).elements)!
        XCTAssertEqual(b[2] - b[0], 5 * look.unit, accuracy: 40)
    }

    func testShapesBecomeEditableShapes() {
        var s = Sketch()
        let a = s.add(.freePoint(x: 0, y: 0)), b = s.add(.freePoint(x: 4, y: 0)), c = s.add(.freePoint(x: 0, y: 3))
        s.add(.lineThrough(a: a, b: b, kind: .segment))
        s.add(.circle(center: a, through: c))
        s.add(.polygon(points: [a, b, c]))
        let d = draw(s), all = shapes(d)
        XCTAssertTrue(all.contains { $0.kind == .line && $0.points == [[0, 0], [80, 0]] })
        XCTAssertTrue(all.contains { $0.kind == .circle && $0.radius == 60 })
        XCTAssertTrue(all.contains { $0.kind == .polygon && $0.points.count == 3 })
        XCTAssertEqual(d.skipped, [])
    }

    /// 配图 → GeoSketch → 配图，位置和大小不变
    func testRoundTripThroughGeoSketch() throws {
        let label = Paragraph(kind: .body, content: [.text("A", .normal)], style: ParagraphStyle())
        let old: [Figure.Element] = [
            .shape(.init(kind: .line, points: [[10, 20], [90, 20]], width: 0.6, color: "#1A1A1A")),
            .shape(.init(kind: .line, points: [[90, 20], [40, 70]], width: 0.6, color: "#D03030")),
            .shape(.init(kind: .circle, points: [[50, 40]], radius: 15, width: 0.6, color: "#1A1A1A")),
            .shape(.init(kind: .polygon, points: [[10, 20], [90, 20], [40, 70]], width: 0.6, color: "#1A1A1A")),
            .text(.init(frame: [2, 10], paragraphs: [label], pin: [0.5, 0.5])),
        ]
        let out = SketchExport(old, pictures: [:], look: look, origin: [50, 40]) { $0.plainText }
        XCTAssertEqual(out.skipped, [])
        let sketch = try Sketch(json: Sketch(objects: out.objects).json)
        XCTAssertTrue(sketch.objects.contains { $0.name == "A" && $0.kind == .point })
        let new = shapes(draw(sketch)).filter { $0.kind != .circle || $0.radius ?? 0 > 5 }
        func near(_ p: [Double], _ q: [Double]) -> Bool { abs(p[0] - 50 - q[0]) < 0.05 && abs(p[1] - 40 - q[1]) < 0.05 }
        XCTAssertTrue(new.contains { $0.kind == .line && $0.color == "#D03030" && near([90, 20], $0.points[0]) && near([40, 70], $0.points[1]) })
        XCTAssertTrue(new.contains { $0.kind == .circle && near([50, 40], $0.points[0]) && abs($0.radius! - 15) < 0.05 })
        XCTAssertTrue(new.contains { $0.kind == .polygon && $0.points.count == 3 })
    }

    func testFragmentAndBadData() throws {
        let s = sketch([.function(expr: "x", xMin: nil, xMax: nil)])
        XCTAssertEqual(Sketch(fragment: s.fragment)?.objects.count, 2)
        XCTAssertNil(Sketch(fragment: "{}"))
        XCTAssertNil(Sketch(fragment: "不是数据"))
        XCTAssertThrowsError(try Sketch(json: "不是数据"))
        XCTAssertEqual(try Sketch(json: s.json).json, s.json)
    }

    /// EE 自带的坐标轴接上的画板数据：解得开，重画出来和原来的轴重合，π 的刻度还是 π
    func testNativeAxesCanBeEdited() throws {
        var work = WsdImport(file: WsdFile(version: 0x2000837, styles: WsdStyles()), map: WsdMap(), stamp: 1), figure = Figure(width: 200, height: 200)
        var a = WsdAxes(), shape = WsdShape(kind: 0x320b)
        a.x = .init(flags: 1 << 1 | 2 << 4 | 1 << 8, step: 40, parts: 10, increment: 0x8001_0002)
        a.y = .init(flags: 2 << 4 | 1 << 8, step: 40, parts: 10)
        (shape.stroke, shape.width, shape.endArrow) = (0xff33_33d9, 80, 0x302)
        work.axes(a, [.init(x: 20000, y: 30000), .init(x: 7000, y: 17000), .init(x: 34000, y: 39000)], of: shape, group: 1, isAlone: true, scale: 1, cover: { _ in }, into: &figure)
        let link = try XCTUnwrap(figure.links?.first), sketch = try Sketch(json: link.sketch)
        XCTAssertTrue(sketch.isWellFormed)
        guard case .axes(let spec)? = sketch.objects.first?.definition else { return XCTFail("没有坐标轴") }
        XCTAssertEqual(spec.tickStep, .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(spec.xExact?.latex(3), "\\frac{3\\pi}{2}")
        let drawing = SketchDrawing(sketch, look: .init(unit: link.unit, line: 0.6, label: 10.5, point: 1.2)) { _, size, _ in (Paragraph(kind: .body, content: [], style: ParagraphStyle()), CGSize(width: size / 2, height: size)) }
        let old = figure.shapes.filter { $0.kind == .arrow }.map(\.points), new = shapes(drawing).filter { $0.kind == .arrow }.map { $0.points.map { [$0[0] + link.origin[0], $0[1] + link.origin[1]] } }
        XCTAssertEqual(new.count, 2)
        for (p, q) in zip(old.joined().joined().sorted(), new.joined().joined().sorted()) { XCTAssertEqual(p, q, accuracy: 0.01) }
    }
}

extension SketchTests {
    func testImageAngleAndBounds() throws {
        for angle in [0.0, 30, 90, -135, 180] {
            let spec = ImageSpec(center: Vec2(3, -1), width: 5, height: 2, data: Data([1]), angle: angle)
            let s = sketch([.image(spec)], axes: false), range = SketchDrawing.range(of: s)
            let result = draw(s)
            let item = try XCTUnwrap(result.elements.first)
            guard case .picture(let p) = item else { return XCTFail() }
            XCTAssertEqual(p.transform == nil, angle == 0)
            for (got, want) in zip(item.bounds, [range.lo.x, -range.hi.y, range.hi.x, -range.lo.y]) {
                XCTAssertEqual(got, want * look.unit, accuracy: 0.001)
            }
            let out = SketchExport(result.elements, pictures: result.pictures, look: look, origin: [0, 0]) { $0.plainText }
            guard case .image(let image) = out.objects.first?.definition else { return XCTFail() }
            XCTAssertEqual(image.data, spec.data)
            for (a, b) in zip(ImageGeom(image).corners, ImageGeom(spec).corners) {
                XCTAssertEqual((a - b).length, 0, accuracy: 0.0001)
            }
        }
    }

    func testReflectedImageAndHollowPoint() throws {
        var s = Sketch()
        let id = s.add(.image(.init(center: Vec2(3, 0), width: 4, height: 2, data: Data([7]), angle: 30)))
        let a = s.add(.freePoint(x: 0, y: 0)), b = s.add(.freePoint(x: 0, y: 1))
        let axis = s.add(.lineThrough(a: a, b: b, kind: .line))
        s.add(.transformed(source: id, transform: .reflectLine(line: axis), kind: .image))
        s.objects[0].hidden = true
        s.objects[1].style.hollow = true
        s.objects[1].style.pointOutline = RGBA(1, 0, 0)
        let result = draw(s)
        XCTAssertTrue(shapes(result).contains { $0.fill == "#FFFFFF" && $0.color == "#FF0000" })
        guard case .picture(let pic) = result.elements.first else { return XCTFail() }
        let t = try XCTUnwrap(pic.transform)
        XCTAssertEqual(t[0] * t[3] - t[1] * t[2], -1, accuracy: 1e-8)
        XCTAssertEqual(result.pictures[pic.name], Data([7]))
        let out = SketchExport([.picture(pic)], pictures: result.pictures, look: look, origin: [0, 0]) { $0.plainText }
        XCTAssertTrue(out.objects.isEmpty)
        XCTAssertEqual(out.skipped, ["镜像或斜切的图片"])
    }
}
