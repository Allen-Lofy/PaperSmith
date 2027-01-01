import CEdu
import CoreBase
import GeoKernel
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout
@testable import EduSketch

/// GeoSketch 构造脚本 → 题库可编辑图形（edu_script / edu_script_guide）
final class ScriptTests: CoreTestCase {
    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "drawing", "styles", "recognize", "page"] {
            _ = (try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) }
        }
    }

    private struct OkPayload: Decodable {
        var figure: BankKit.Packed
        var skipped: [String]
        var width: Double
        var height: Double
    }
    private struct ErrPayload: Decodable {
        var errors: [String]
    }
    private final class Box { var data = Data() }

    private func callScript(_ raw: Data) -> (code: Int32, data: Data) {
        let box = Box()
        let code = raw.withUnsafeBytes { buf in
            edu_script(buf.baseAddress, Int64(buf.count), Unmanaged.passUnretained(box).toOpaque()) { sink, bytes, count in
                guard let sink, let bytes, count > 0 else { return }
                Unmanaged<Box>.fromOpaque(sink).takeUnretainedValue().data = Data(bytes: bytes, count: Int(count))
            }
        }
        return (code, box.data)
    }

    private func callScript(_ script: String, width: Double? = nil) throws -> (code: Int32, data: Data) {
        struct Req: Encodable { var script: String; var width: Double? }
        return callScript(try JSONEncoder().encode(Req(script: script, width: width)))
    }

    private func callGuide() -> String {
        let box = Box()
        edu_script_guide(Unmanaged.passUnretained(box).toOpaque()) { sink, bytes, count in
            guard let sink, let bytes, count > 0 else { return }
            Unmanaged<Box>.fromOpaque(sink).takeUnretainedValue().data = Data(bytes: bytes, count: Int(count))
        }
        return String(decoding: box.data, as: UTF8.self)
    }

    private func assertValidFigure(_ ok: OkPayload, label: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let figure = ok.figure.figure
        XCTAssertEqual(ok.figure.papersmith, "figure", label, file: file, line: line)
        XCTAssertFalse(figure.elements.isEmpty, label, file: file, line: line)
        XCTAssertTrue(ok.width.isFinite && ok.width > 0, label, file: file, line: line)
        XCTAssertTrue(ok.height.isFinite && ok.height > 0, label, file: file, line: line)
        XCTAssertEqual(figure.width / pointsPerMM, ok.width, accuracy: 0.05, label, file: file, line: line)
        XCTAssertEqual(figure.height / pointsPerMM, ok.height, accuracy: 0.05, label, file: file, line: line)
        // 四周不留空
        if let b = Figure.bounds(of: figure.elements) {
            XCTAssertTrue(b.allSatisfy(\.isFinite), label, file: file, line: line)
            if b[2] - b[0] >= 0.5 {
                XCTAssertEqual(b[0], 0, accuracy: 0.1, label, file: file, line: line)
                XCTAssertEqual(b[2], figure.width, accuracy: 0.1, label, file: file, line: line)
            }
            if b[3] - b[1] >= 0.5 {
                XCTAssertEqual(b[1], 0, accuracy: 0.1, label, file: file, line: line)
                XCTAssertEqual(b[3], figure.height, accuracy: 0.1, label, file: file, line: line)
            }
        } else {
            XCTFail("缺少元素边界：\(label)", file: file, line: line)
        }
        // 所有坐标均有限
        for el in figure.elements {
            XCTAssertEqual(el.group, 1, label, file: file, line: line)
            XCTAssertTrue(el.bounds.allSatisfy(\.isFinite), label, file: file, line: line)
            switch el {
            case .shape(let s):
                XCTAssertTrue(s.points.allSatisfy { $0.allSatisfy(\.isFinite) }, label, file: file, line: line)
                if let r = s.radius { XCTAssertTrue(r.isFinite, label, file: file, line: line) }
                if let p = s.path {
                    XCTAssertFalse(p.lowercased().contains("nan"), label, file: file, line: line)
                    XCTAssertFalse(p.lowercased().contains("inf"), label, file: file, line: line)
                }
            case .text(let t):
                XCTAssertTrue(t.frame.allSatisfy(\.isFinite), label, file: file, line: line)
            case .picture(let p):
                XCTAssertTrue(p.frame.allSatisfy(\.isFinite), label, file: file, line: line)
            }
        }
        // 带可编辑的 GeoSketch 来源
        let link = figure.links?.first
        XCTAssertNotNil(link, label, file: file, line: line)
        if let link {
            XCTAssertEqual(link.group, 1, label, file: file, line: line)
            XCTAssertTrue(link.unit.isFinite && link.unit > 0, label, file: file, line: line)
            XCTAssertTrue(link.origin.allSatisfy(\.isFinite), label, file: file, line: line)
            XCTAssertNotNil(try? Sketch(json: link.sketch), label, file: file, line: line)
        }
    }

    private func renderOk(_ script: String, width: Double? = nil, label: String = "", file: StaticString = #filePath, line: UInt = #line) throws -> OkPayload {
        let (code, data) = try callScript(script, width: width)
        XCTAssertEqual(code, 1, "\(label) 失败：\(String(decoding: data, as: UTF8.self))", file: file, line: line)
        let ok = try JSONDecoder().decode(OkPayload.self, from: data)
        assertValidFigure(ok, label: label, file: file, line: line)
        return ok
    }

    private func renderErr(_ script: String, width: Double? = nil, label: String = "", file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        let (code, data) = try callScript(script, width: width)
        XCTAssertEqual(code, 0, "\(label) 应该报错却成功了", file: file, line: line)
        let err = try JSONDecoder().decode(ErrPayload.self, from: data)
        XCTAssertFalse(err.errors.isEmpty, label, file: file, line: line)
        return err.errors
    }

    // MARK: 典型图形

    /// 三角形加垂足和直角标记；默认尺寸在 25~70 mm，指定 width 按它画，双击重算一致
    func testTriangleFootAndRightAngle() throws {
        let script = """
        A = point(1, 3.5)
        B = point(0, 0)
        C = point(5, 0)
        triangle(A, B, C)
        D = foot(A, BC)
        AD = segment(A, D) [dash=dashed]
        r = angleMark(A, D, C)
        """
        let ok = try renderOk(script, label: "三角形垂足")
        let longSide = max(ok.width, ok.height)
        XCTAssertGreaterThanOrEqual(longSide, 25)
        XCTAssertLessThanOrEqual(longSide, 70)
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.dash != nil }, "虚线高")
        let labels = Set((ok.figure.figure.texts ?? []).map { $0.paragraphs.map(\.plainText).joined() })
        XCTAssertTrue(labels.isSuperset(of: ["A", "B", "C", "D"]))

        // 指定宽度 55 毫米
        let wide = try renderOk(script, width: 55, label: "指定宽 55mm")
        XCTAssertEqual(wide.width, 55, accuracy: 1.5)

        // 用 Editor 按 link 重算，和画出来的元素重合
        let link = try XCTUnwrap(ok.figure.figure.links?.first)
        let editor = Editor()
        let again = try XCTUnwrap(editor.render(link)).elements
        let b1 = try XCTUnwrap(Figure.bounds(of: ok.figure.figure.elements))
        let b2 = try XCTUnwrap(Figure.bounds(of: again))
        for (x, y) in zip(b1, b2) { XCTAssertEqual(x, y, accuracy: 0.5) }
    }

    /// 圆和切线
    func testCircleAndTangent() throws {
        let script = """
        O = point(0, 0)
        A = point(2, 0)
        c = circle(O, A)
        P = point(4, 2)
        t = tangent(c, P, 0) [hidden]
        T = tangentPoint(t)
        PT = segment(P, T)
        OT = segment(O, T) [dash=dashed]
        r = angleMark(O, T, P)
        """
        let ok = try renderOk(script, label: "圆和切线")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.kind == .circle && ($0.radius ?? 0) > 5 })
        XCTAssertGreaterThanOrEqual(max(ok.width, ok.height), 25)
        XCTAssertLessThanOrEqual(max(ok.width, ok.height), 70)
    }

    /// 坐标轴加二次函数（带刻度）
    func testAxesAndQuadraticWithTicks() throws {
        let script = """
        ax = axes(xMin=-2, xMax=4, yMin=-4, yMax=5, ticks=true, numbers=true)
        f = function("x^2-2x-3", xMin=-1.5, xMax=3.5)
        V = point(1, -4)
        """
        let ok = try renderOk(script, label: "坐标轴二次函数")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.kind == .arrow }, "坐标轴箭头")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.kind == .path }, "二次函数曲线")
        let texts = (ok.figure.figure.texts ?? []).map { $0.paragraphs.map(\.plainText).joined() }
        XCTAssertTrue(texts.contains("x") && texts.contains("y"), "轴名")
        XCTAssertTrue(texts.contains("1") || texts.contains("2"), "刻度数字")
    }

    /// 没写范围的坐标轴只画需要的一段，不带网格、刻度和数字；坐标再小，字也是正常大小
    func testBareAxesFit() throws {
        let ok = try renderOk("""
        ax = axes()
        f = function("x^2", xMin=-0.2, xMax=0.4)
        A = point(0.3, 0.09) [dot=false]
        """, label: "小范围")
        XCTAssertEqual(max(ok.width, ok.height), 40, accuracy: 3)
        let texts = (ok.figure.figure.texts ?? []).map { $0.paragraphs.map(\.plainText).joined() }
        XCTAssertEqual(Set(texts), ["x", "y", "O", "A"])
        // 横向只有两根轴和一条曲线：没有网格线
        XCTAssertLessThan(ok.figure.figure.shapes.count, 6)
        // 写了范围，但箭头会压到 B 的，伸长一点
        let tight = try renderOk("ax = axes(xMin=0, xMax=4, yMin=0, yMax=4)\nB = point(0,4)\nA = point(4,0)\nAB = segment(A,B)", label: "轴写短了")
        for o in try Sketch(json: XCTUnwrap(tight.figure.figure.links?.first).sketch).objects { if case .axes(let a) = o.definition { XCTAssertEqual(a.yMax, 4.48, accuracy: 0.01); XCTAssertEqual(a.xMax, 4.48, accuracy: 0.01) } }
        let wide = try renderOk("ax = axes()\nf = function(\"x^2\", xMin=-20, xMax=20)", width: 60, label: "给了宽度")
        XCTAssertEqual(wide.width, 60, accuracy: 3)
        let kept = try renderOk("ax = axes(ticks=true, numbers=true)\nf = function(\"x\", xMin=-3, xMax=3)", label: "写了刻度")
        XCTAssertTrue((kept.figure.figure.texts ?? []).contains { $0.paragraphs.map(\.plainText).joined() == "2" }, "刻度隔多少写一个由大小定")
    }

    /// 选择题的几个选项：坐标轴一样长、画框一样大、原点对在同一处；没有坐标轴的比例一样、各自居中
    func testScriptsShareScale() throws {
        struct Output: Decodable { var figures: [OkPayload] }
        func run(_ scripts: [String]) throws -> [OkPayload] {
            let (code, data) = callScript(try JSONEncoder().encode(["scripts": scripts]))
            XCTAssertEqual(code, 1, String(decoding: data, as: UTF8.self))
            return try JSONDecoder().decode(Output.self, from: data).figures
        }
        func spec(_ p: OkPayload) throws -> AxesSpec {
            for o in try Sketch(json: XCTUnwrap(p.figure.figure.links?.first).sketch).objects { if case .axes(let a) = o.definition { return a } }
            throw NSError(domain: "没有坐标轴", code: 0)
        }
        let all = try run(["ax = axes()\nf = function(\"x^2\", xMin=0, xMax=2)", "ax = axes()\nf = function(\"x^0.5\", xMin=0, xMax=3)", "ax = axes(xMin=-1, xMax=2, yMin=-1, yMax=2)\nf = function(\"1-x\", xMin=0, xMax=1)"])
        XCTAssertEqual(all.count, 3)
        for p in all {
            XCTAssertEqual(p.width, all[0].width)
            XCTAssertEqual(p.height, all[0].height)
            XCTAssertEqual(p.figure.figure.links?.first?.origin, all[0].figure.figure.links?.first?.origin)
            XCTAssertEqual(p.figure.figure.links?.first?.unit, all[0].figure.figure.links?.first?.unit)
            let (a, b) = (try spec(p), try spec(all[0]))
            XCTAssertEqual([a.xMin, a.xMax, a.yMin, a.yMax], [b.xMin, b.xMax, b.yMin, b.yMax])
            XCTAssertLessThanOrEqual(a.xMin, -1)
            XCTAssertGreaterThan(a.yMax, 4)
        }
        let plain = try run(["A = point(0,0)\nB = point(4,0)\nAB = segment(A,B)", "A = point(20,0)\nB = point(22,0)\nAB = segment(A,B)"])
        XCTAssertEqual(plain[0].width, plain[1].width)
        XCTAssertLessThan(plain[0].width, 50)
        XCTAssertEqual(plain[0].figure.figure.links?.first?.unit, plain[1].figure.figure.links?.first?.unit)
        let (code, data) = callScript(try JSONEncoder().encode(["scripts": ["A = point(0,0)", "B = nope(1)"]]))
        XCTAssertEqual(code, 0)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("第 2 个脚本"))
    }

    /// 多边形没写 fill 就只画边，不带底色；写了的照涂
    func testPolygonFill() throws {
        let corners = "A = point(0,0)\nB = point(4,0)\nC = point(4,3)\n"
        func opacity(_ line: String) throws -> Double {
            let ok = try renderOk(corners + line)
            return try XCTUnwrap(Sketch(json: XCTUnwrap(ok.figure.figure.links?.first).sketch).objects.first { $0.name == "g" }).style.fillOpacity
        }
        XCTAssertEqual(try opacity("g = polygon(A,B,C)"), 0)
        XCTAssertEqual(try opacity("g = polygon(A,B,C) [showLabel=false]"), 0)
        XCTAssertEqual(try opacity("g = polygon(A,B,C) [showLabel=false, fill=0.3]"), 0.3, accuracy: 0.001)
    }

    /// 说明书里给 AI 看的内置构造，照着写都要画得出来
    func testBuiltinConstructions() throws {
        let base = "A = point(0,0)\nB = point(4,0)\nC = point(1,3)\nAB = segment(A,B)\nBC = segment(B,C)\nCA = segment(C,A)\n"
        for (name, script) in [
            ("四心", base + "O = triangleCenter(A,B,C,circumcenter)\nc = circle3(A,B,C)\nk = incircle(A,B,C)"),
            ("垂足、平行、角平分线", base + "H = foot(C,A,B)\nh = segment(C,H) [dash=dashed]\nr = angleMark(C,H,B)\nb = angleBisector(A,B,C)"),
            ("旋转、对称、平移、位似", base + "D = rotate(A,B,\"60\")\nE = reflect(A,BC)\nF = translate(C,A,B)\nG = dilate(C,A,\"2\")"),
            ("切线", "O = point(0,0)\nc = circleRadius(O,\"2\")\nP = point(4,1)\nt = tangent(c,P,0)"),
            ("椭圆", "ax = axes()\nk = conic(ellipse,\"3\",\"2\")"),
            ("双曲线", "ax = axes(xMin=-5, xMax=5, yMin=-4, yMax=4)\nk = conic(hyperbola,\"2\",\"1\")"),
            ("曲边面积", "ax = axes()\nf = function(\"x^2\", xMin=-1, xMax=2)\nS = region(f,\"0\",\"1\")"),
            ("隐函数", "ax = axes()\nk = implicit(\"x^2+y^2=4\")"),
            ("方格纸", "gr = grid(0,0,8,6)\nA = point(1,1)\nB = point(5,4)\nAB = segment(A,B)"),
            ("长方体和截面", "S = solid(cuboid, width=4, depth=3, height=3)"),
            ("圆锥", "S = solid(cone)"), ("棱锥", "S = solid(pyramid)"), ("球", "S = solid(sphere)"),
            ("一行画正方形", "A = point(0,0)\nB = point(3,0)\nsquare(A,B,C,D)"),
        ] { _ = try renderOk(script, label: name) }
    }

    /// 韦恩图带阴影
    func testVennDiagramWithShading() throws {
        let script = """
        O1 = point(-1, 0) [dot=false, showLabel=false]
        O2 = point(1, 0) [dot=false, showLabel=false]
        c1 = circleRadius(O1, "2") [label="A", showLabel=true]
        c2 = circleRadius(O2, "2") [label="B", showLabel=true]
        S = fillIntersection(c1, c2) [color=blue, fill=0.25, pattern=hatch]
        """
        let ok = try renderOk(script, label: "韦恩图带阴影")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.fill != nil }, "带阴影填充")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.pattern == .hatch }, "斜线阴影")
    }

    /// 平面画板里的立体 solid(cuboid...)
    func testSolidCuboid() throws {
        let script = """
        S = solid(cuboid, width=4, depth=3, height=3)
        M = midpoint(A, B)
        s = segment(M, C_1) [color=blue]
        """
        let ok = try renderOk(script, label: "长方体")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.dash != nil }, "挡住的棱画成虚线")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.dash == nil && $0.kind == .line }, "看得见的棱画成实线")
    }

    /// ScriptExamples.examples 里每一条（立体脚本除外）都能画出来
    func testAllScriptExamples() throws {
        var tested = 0, skippedSpace: [String] = []
        for (i, item) in ConstructionScript.examples.enumerated() {
            if ConstructionScript.isSpace(item.script) {
                skippedSpace.append("#\(i + 1) \(item.ask)")
                continue
            }
            let ok = try renderOk(item.script, label: "示例 \(i + 1)：\(item.ask)")
            let longSide = max(ok.width, ok.height)
            XCTAssertGreaterThanOrEqual(longSide, 25, "示例 \(i + 1)")
            XCTAssertLessThanOrEqual(longSide, 70, "示例 \(i + 1)")
            tested += 1
        }
        XCTAssertEqual(tested, ConstructionScript.examples.count - skippedSpace.count)
        XCTAssertGreaterThanOrEqual(tested, 8)
    }

    // MARK: 预处理、坏输入、诊断、立体拦截

    /// 代码围栏与中文标点自动清理后可正常出图
    func testCodeFenceAndChinesePunctuation() throws {
        let fenced = """
        ```geosketch
        A ＝ point（0， 0）
        B ＝ point（4， 0）
        C ＝ point（1， 3）
        s ＝ segment（A， B）【color＝red， dash＝dashed】
        t ＝ segment（B， C）
        u ＝ segment（C， A）
        T ＝ text（2， －1）【label＝“点（1，2）”】
        ```
        """
        let ok = try renderOk(fenced, label: "围栏与中文标点")
        XCTAssertTrue(ok.figure.figure.shapes.contains { $0.dash != nil })
        let texts = (ok.figure.figure.texts ?? []).map { $0.paragraphs.map(\.plainText).joined() }
        XCTAssertTrue(texts.contains { $0.contains("（1，2）") }, "引号内的中文标点应保留：\(texts)")
    }

    /// 立体脚本报错说明
    func testSpaceScriptRejected() throws {
        let space = """
        A = point3(0, 0, 0)
        c = cube(A, 2)
        """
        let errors = try renderErr(space, label: "立体脚本")
        XCTAssertTrue(errors.contains("立体图暂时画不了"), "\(errors)")
    }

    /// 各类坏输入都不崩，并给出错误
    func testBadInputsNeverCrash() throws {
        // 空字节、乱码 JSON、无 script 字段
        for raw in [Data(), Data("not json".utf8), Data([0xFF, 0xFE, 0x00, 0x80]), Data("{}".utf8)] {
            let (code, data) = callScript(raw)
            XCTAssertEqual(code, 0)
            let err = try JSONDecoder().decode(ErrPayload.self, from: data)
            XCTAssertFalse(err.errors.isEmpty)
        }

        // 空脚本、纯注释、全部隐藏（没有画出任何东西）
        _ = try renderErr("", label: "空脚本")
        _ = try renderErr("   \n# 注释\n// 还是注释\n```\n```", label: "纯注释")
        _ = try renderErr("A = point(0, 0) [hidden]\nB = point(3, 0) [hidden]", label: "全隐藏")

        // 几千行（合法和乱码都不能崩、不卡死）
        let manyLines = (1...3000).map { "P\($0) = point(\($0), 0)" }.joined(separator: "\n")
        _ = try renderErr(manyLines, label: "三千行脚本")
        let manyBad = String(repeating: "??? 乱码 (((\n", count: 2000)
        _ = try renderErr(manyBad, label: "两千行乱码")

        // 乱码字符与 NUL
        _ = try renderErr("A = point(0, 0)\0B = point(1, 1)", label: "含 NUL")
        _ = try renderErr("@#$%^&*!~", label: "乱码")

        // 循环引用
        let cycle = """
        A = point(0, 0)
        B = point("x(A)+1", "0")
        A = point("x(B)+1", "0")
        """
        _ = try renderErr(cycle, label: "循环引用")
        _ = try renderErr("A = point(\"x(A)+1\", \"0\")", label: "自引用")

        // 除以零
        _ = try renderErr("A = point(1/0, 0)", label: "数值除以零")
        _ = try renderErr("A = point(\"1/0\", \"0\")", label: "表达式除以零")

        // 缺括号、不存在的构造（多处错误一次报全）
        let multiErr = """
        A = point(0, 0
        B = noSuchCtor(1, 2)
        C = point(3, 0)
        """
        let errors = try renderErr(multiErr, label: "多处语法错误")
        XCTAssertGreaterThanOrEqual(errors.count, 2, "应一次报全多处错误：\(errors)")
        XCTAssertTrue(errors[0].contains("第 1 行"), "\(errors)")

        // 解不出来的对象（两条平行线求交点 / 圆内一点作切线）
        let unsolvable = """
        A = point(0, 0)
        B = point(4, 0)
        C = point(0, 2)
        l1 = line(A, B)
        l2 = parallel(l1, C)
        X = intersection(l1, l2)
        """
        let solveErrs = try renderErr(unsolvable, label: "平行线无交点")
        XCTAssertTrue(solveErrs.joined().contains("X"), "\(solveErrs)")

        // 坐标上亿：不崩；无论成功或报错，若成功则全部坐标必须有限
        for huge in [
            "A = point(1e9, 0)\nB = point(1e9 + 4, 0)\nC = point(1e9 + 2, 3)\ntriangle(A, B, C)",
            "A = point(0, 0)\nB = point(1e9, 0)\ns = segment(A, B)",
            "A = point(1e308, 0)\nB = point(-1e308, 0)\ns = segment(A, B)",
            "ax = axes(xMin=-1e20, xMax=1e20, yMin=-1e20, yMax=1e20, ticks=true, numbers=true)",
        ] {
            let (code, data) = try callScript(huge)
            if code == 1 {
                let ok = try JSONDecoder().decode(OkPayload.self, from: data)
                assertValidFigure(ok, label: "大坐标")
            } else {
                let err = try JSONDecoder().decode(ErrPayload.self, from: data)
                XCTAssertFalse(err.errors.isEmpty)
            }
        }
    }

    // MARK: Packed 解包与 BankPaper 排版

    /// 存下来的 Packed 能再解开，放进 BankPaper 排版能画出绘图指令
    func testPackedRoundTripAndBankPaperLayout() throws {
        let script = """
        A = point(0, 0)
        B = point(4, 0)
        C = point(1, 3)
        triangle(A, B, C)
        H = foot(C, AB)
        CH = segment(C, H) [dash=dashed]
        r = angleMark(C, H, B)
        """
        let ok = try renderOk(script, label: "Packed 排版")
        let packedData = try JSONEncoder().encode(ok.figure)

        // 能再解开，并且带回完整的 links 与图形
        let unpacked = try XCTUnwrap(BankKit.unpacked(packedData))
        XCTAssertEqual(unpacked.papersmith, "figure")
        XCTAssertEqual(unpacked.figure.links?.count, 1)
        XCTAssertEqual(unpacked.figure.shapes.count, ok.figure.figure.shapes.count)

        // 放进 BankPaper 排版并渲染
        let paperJSON: [String: Any] = [
            "width": 120,
            "pictures": ["fig1": packedData.base64EncodedString()],
            "sections": [[
                "questions": [[
                    "number": 1,
                    "body": [
                        "kind": "solve",
                        "stem": "如图，在 $\\triangle ABC$ 中，$CH \\perp AB$ 于 $H$。",
                        "figures": [["asset": "fig1", "width": 0.45]]
                    ]
                ]]
            ]]
        ]
        let rawPaper = try JSONSerialization.data(withJSONObject: paperJSON)
        let drawn = try XCTUnwrap(bankDrawing(rawPaper))
        XCTAssertGreaterThan(drawn.size.width, 0)
        XCTAssertGreaterThan(drawn.size.height, 0)
        XCTAssertFalse(drawn.commands.isEmpty)

        // 同时验证放进 BankKit.document 后图里仍保留 GeoSketch 来源
        let paper = try JSONDecoder().decode(BankPaper.self, from: rawPaper)
        let (doc, _) = Settings.shared.bankKit.document(paper)
        XCTAssertEqual(doc.figures["fig1"]?.links?.count, 1)
    }

    // MARK: 说明书

    /// edu_script_guide 包含 quick、exampleText 和 FigureGuide.recognition
    func testScriptGuide() {
        let guide = callGuide()
        XCTAssertTrue(guide.contains(ConstructionScript.quick))
        XCTAssertTrue(guide.contains(ConstructionScript.exampleText))
        XCTAssertTrue(guide.contains(FigureGuide.recognition))
    }
}
