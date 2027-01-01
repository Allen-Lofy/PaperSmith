import XCTest
@testable import EduCore
@testable import EduLayout

/// 公式样式：存盘、写进 .wsd，和各项怎么影响排版
final class MathLookTests: CoreTestCase {
    private func t(_ s: String) -> [Inline] { [.text(s, .math)] }
    private func f(_ a: [Inline], _ b: [Inline]) -> [Inline] { [.fraction(a, b)] }
    private func box(_ content: [Inline], _ change: (inout MathLook) -> Void = { _ in }) -> Box {
        var metrics = MathMetrics()
        change(&metrics.look)
        return MathTypesetter(metrics: metrics, style: ParagraphStyle(), hex: "#000000").box(content, size: 10)
    }

    /// 数学字体的斜体字母：占宽加上伸出的部分，下标往回收，上标不动
    func testAlphabet() {
        var fonts = MathFonts()
        fonts.corrections = ["V": 0.2]
        let setter = MathTypesetter(fonts: fonts, style: ParagraphStyle(), hex: "#000000")
        func width(_ s: String) -> CGFloat { setter.box(t(s), size: 10).width }
        func x(_ box: Box) -> CGFloat { box.ops.compactMap { if case .glyphs(let line, let p, _) = $0, line.text == "1" { p.x } else { nil } }.first ?? -1 }
        XCTAssertEqual(x(setter.box(t("V") + [.script(sup: t("1"), sub: nil)], size: 10)), width("V"), accuracy: 0.01)
        XCTAssertEqual(x(setter.box(t("V") + [.script(sup: nil, sub: t("1"))], size: 10)), width("V") - 2, accuracy: 0.01)
    }

    /// LaTeX 的逗号紧跟前面，空都留在后面；EE 的字体两边都空
    func testComma() {
        var fonts = MathFonts()
        func gaps(_ s: String) -> [CGFloat] {
            let setter = MathTypesetter(fonts: fonts, style: ParagraphStyle(), hex: "#000000"), a = setter.box(t("1"), size: 10).width, c = setter.box(t(","), size: 10).width
            let places = setter.box(t(s), size: 10).ops.compactMap { if case .glyphs(_, let p, _) = $0 { p.x } else { nil } }
            return places.count == 3 ? [places[1] - places[0] - a, places[2] - places[1] - c] : []
        }
        let even = gaps("1,2")
        XCTAssertEqual(even.count, 2)
        XCTAssertGreaterThan(even.first ?? 0, 1)
        fonts.hugsComma = true
        let after = gaps("1,2")
        XCTAssertEqual(after.first ?? 1, 0, accuracy: 0.01)
        XCTAssertGreaterThan(after.last ?? 0, 1)
    }

    private var busy: MathLook {
        var look = MathLook()
        (look.integral, look.sum, look.root, look.script, look.limit, look.small) = (.init(210, 190), .init(140, 120), .init(50, 55), .init(65, 70), .init(61, 62), .init(70, 71))
        (look.arrow, look.matrixColumn, look.matrixRow, look.tolerance) = (300, 40, 90, 35)
        (look.uprightIntegral, look.lowRootIndex, look.levelMarks, look.compactFraction) = (true, true, true, false)
        (look.shrinks, look.fits) = ([.rows, .blank], [.even, .centered, .snug, .short])
        return look
    }

    func testSavesInBothFormats() throws {
        let map = try JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources/wsd.json")))
        var d = Document(name: "测", paragraphs: [Paragraph(kind: .body, content: t("x"), style: ParagraphStyle())], styles: ParagraphStyleTable())
        let plain = String(decoding: try DocumentFile(d, markup: Markup()).data(markup: Markup()), as: UTF8.self)
        XCTAssertFalse(plain.contains("【公式】"), "没改过就不写")
        d.mathLook = busy
        d.mathLook.faces = [.vector: .init(font: "Arial", bold: true), .number: .init(italic: true)]
        let data = try DocumentFile(d, markup: Markup()).data(markup: Markup())
        XCTAssertEqual(try DocumentFile.read(data, markup: Markup()).mathLook, d.mathLook)
        XCTAssertThrowsError(try d.wsdData(map: map), "各类字符的字体只有这里认识")
        d.mathLook.faces = [:]
        var back = try Document.wsd(d.wsdData(map: map), name: "测", map: map)
        XCTAssertEqual(back.mathLook, busy)
        XCTAssertEqual(try back.wsdData(), back.source!.data, "没改就照抄")
        // 整份换了数学字体：自己的格式记得住，.wsd 里没有地方写，存出去不受影响
        back.mathLook.family = "LaTeX"
        XCTAssertEqual(try DocumentFile.read(DocumentFile(back, markup: Markup()).data(markup: Markup()), markup: Markup(), map: map).mathLook, back.mathLook)
        XCTAssertEqual(try Document.wsd(back.wsdData(map: map), name: "测", map: map).mathLook, busy)
        // 改回出厂后存成自己的格式，再打开仍是出厂的，不是带着的原文件里的
        back.mathLook = MathLook()
        XCTAssertEqual(try DocumentFile.read(DocumentFile(back, markup: Markup()).data(markup: Markup()), markup: Markup(), map: map).mathLook, MathLook())
        XCTAssertEqual(try Document.wsd(back.wsdData(), name: "", map: map).mathLook, MathLook())
    }

    func testBadNumbersAreLimited() throws {
        let look = try JSONDecoder().decode(MathLook.self, from: Data(#"{"script": [5, 900], "arrow": -4, "fits": [0], "faces": {"别的": {"bold": true}, "number": {}}}"#.utf8))
        XCTAssertEqual(look.script, .init(30, 100))
        XCTAssertEqual(look.arrow, 0)
        XCTAssertEqual(look.fits, MathLook().fits)
        XCTAssertEqual(look.faces, [:])
    }

    /// 百分比都按字号算，改多少变多少（在 EE 里各量过两种值）
    func testSpacing() {
        let matrix: [Inline] = [.fence(left: "(", right: ")", rows: [t("a") + [.tab] + t("b"), t("c") + [.tab] + t("d")])]
        let plain = box(matrix)
        XCTAssertEqual(box(matrix) { $0.matrixColumn = 250 }.width - plain.width, 15, accuracy: 0.01)
        let tall = box(matrix) { $0.matrixRow = 200 }
        XCTAssertEqual(tall.ascent + tall.descent - plain.ascent - plain.descent, 15, accuracy: 0.01)
        let arrow: [Inline] = [.limits(base: [.text("→", .math)], over: t("x"), under: nil, stacked: true)]
        XCTAssertEqual(box(arrow) { $0.arrow = 400 }.width - box(arrow).width, 20, accuracy: 0.01)
        let long: [Inline] = [.limits(base: [.text("→", .math)], over: t("abcdefghijk"), under: nil, stacked: true)]
        XCTAssertEqual(box(long) { $0.arrow = 100 }.width, box(long).width, accuracy: 0.01, "字比最短的长时按字")
    }

    func testSizesAreSeparate() {
        let root: [Inline] = [.root(index: t("123456"), body: t("x"))], script: [Inline] = [.script(sup: t("123456"), sub: nil)]
        XCTAssertGreaterThan(box(root) { $0.root.first = 100 }.width, box(root).width + 5)
        XCTAssertEqual(box(root) { $0.script.first = 100 }.width, box(root).width, accuracy: 0.01)
        XCTAssertGreaterThan(box(script) { $0.script.first = 100 }.width, box(script).width + 5)
        XCTAssertEqual(box(script) { $0.root.first = 100 }.width, box(script).width, accuracy: 0.01)
        func integral(stacked: Bool) -> [Inline] { [.operation("∫", over: t("123456"), under: nil, body: t("x"), stacked: stacked)] }
        XCTAssertGreaterThan(box(integral(stacked: false)) { $0.limit.first = 100 }.width, box(integral(stacked: false)).width + 5)
        XCTAssertEqual(box(integral(stacked: true)) { $0.limit.first = 100 }.width, box(integral(stacked: true)).width, accuracy: 0.01, "写在正上方的和上下标一档")
        XCTAssertEqual(box(integral(stacked: false)).width - box(integral(stacked: false)) { $0.uprightIntegral = true }.width, 23 * 0.17, accuracy: 0.01)
    }

    func testFractionsShrinkOnlyWhereAsked() {
        let half = f(t("1"), t("2"))
        let places: [(MathLook.Place, [Inline])] = [(.fraction, f(half, t("3"))), (.root, [.root(index: nil, body: half)]), (.rows, [.fence(left: "{", right: "", rows: [half, t("x")])])]
        for (place, content) in places {
            for other in MathLook.Place.allCases {
                let new = box(content) { $0.shrinks = [other] }, height = new.ascent + new.descent, old = box(content).ascent + box(content).descent
                if other == place { XCTAssertLessThan(height, old - 1, "\(place)") } else { XCTAssertEqual(height, old, accuracy: 0.01, "\(place) 不受 \(other) 影响") }
            }
        }
        let matrix: [Inline] = [.fence(left: "(", right: ")", rows: [half + [.tab] + t("b"), t("c") + [.tab] + t("d")])]
        XCTAssertEqual(box(matrix) { $0.shrinks = [.rows] }.ascent, box(matrix).ascent, accuracy: 0.01, "矩阵不算多行式（在 EE 里看过）")
    }

    /// 四种对齐。up 比 down 高出容差时才有区别
    func testFenceFits() {
        let tall = f(f(t("a"), t("b")), t("c")), low = f(t("c"), f(t("a"), t("b")))
        func fence(_ content: [Inline], _ fit: MathLook.Fit, tolerance: Int = 20) -> Box {
            box([.fence(left: "[", right: "]", rows: [content])]) { $0.setFit(.square, fit); $0.tolerance = tolerance }
        }
        let even = fence(tall, .even), snug = fence(tall, .snug), short = fence(tall, .short), centered = fence(tall, .centered)
        XCTAssertEqual(even.ascent - 3, even.descent + 3, accuracy: 0.05, "以分数线为中心对称")
        XCTAssertEqual(snug.ascent, even.ascent, accuracy: 0.05)
        XCTAssertLessThan(snug.descent, even.descent - 5)
        XCTAssertEqual([short.ascent, short.descent], [snug.ascent, snug.descent], "占的高度一样，只是括号画得短")
        XCTAssertEqual(centered.ascent - 3, centered.descent + 3, accuracy: 0.05)
        XCTAssertLessThan(centered.ascent, even.ascent - 4)
        let little: [Inline] = t("a") + [.script(sup: f(t("b"), t("c")), sub: nil)]
        XCTAssertGreaterThan(fence(little, .even).descent, fence(little, .snug).descent + 1)
        XCTAssertEqual(fence(little, .snug, tolerance: 100).descent, fence(little, .even).descent, accuracy: 0.05, "差得不超过容差时都对称")
        XCTAssertGreaterThan(fence(low, .even).ascent, fence(low, .snug).ascent + 5, "下面高时上边放长")
        XCTAssertEqual(box([.fence(left: "(", right: ")", rows: [tall])]) { $0.setFit(.square, .even) }.descent, snug.descent, accuracy: 0.05, "圆括号不归方括号那一项管")
    }

    func testFacesAreSeparate() {
        func fonts(_ content: [Inline], _ change: (inout MathLook) -> Void = { _ in }) -> [String] {
            box(content, change).ops.compactMap { if case .glyphs(let line, _, _) = $0 { line.font.name } else { nil } }
        }
        let content = t("2x") + [.accent(.arrow, t("a")), .function("sin")] + t("αΔ")
        let plain = fonts(content)
        guard plain.count >= 5 else { return XCTFail("\(plain)") }
        for (letters, count) in [(MathLook.Letters.number, 1), (.variable, 2), (.vector, 1), (.function, 3), (.smallGreek, 1), (.capitalGreek, 1)] {
            XCTAssertEqual(fonts(content) { $0.faces = [letters: .init(font: "Arial")] }.filter { $0 == "Arial" }.count, count, "\(letters)")
        }
    }
}
