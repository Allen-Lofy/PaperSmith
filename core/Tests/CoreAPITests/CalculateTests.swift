import CoreBase
import XCTest
@testable import CoreAPI
@testable import EduCore

/// 计算结果，从旧版的 CalculateTests 搬来
final class CalculateTests: CoreTestCase {
    private var model = Editor()
    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "calculate"] { XCTAssertTrue((try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) } ?? false, name) }
    }

    private func result(_ latex: String) -> String {
        let content = Settings.shared.engine.markup.parse("$" + latex + "$")
        do {
            let r = try model.calculate(content)
            return r.sign + r.value.map { if case .fraction(let a, let b, _) = $0 { (a[0].run?.text ?? "") + "/" + (b[0].run?.text ?? "") } else { ($0.run?.text ?? "?") } }.joined()
        } catch { return (error as? CalculationError)?.errorDescription ?? "?" }
    }

    func testExpressions() {
        let list = [
            ("1+2\\times 3", "=7"), ("\\frac{1}{2}+\\frac{1}{3}", "=5/6"), ("1-\\frac{4}{3}", "=-1/3"), ("0.1+0.2", "=0.3"), ("1\\div 3", "=1/3"), ("1.0\\div 3", "≈0.3333"),
            ("2\\frac{1}{2}\\times 2", "=5"), ("-2^2", "=-4"), ("(-2)^2", "=4"), ("2^{10}", "=1024"), ("2^{-2}", "=1/4"), ("4^{\\frac{1}{2}}", "=2"), ("(-8)^{\\frac{1}{3}}", "=-2"),
            ("\\sqrt{2}", "≈1.4142"), ("\\sqrt{\\frac{4}{9}}", "=2/3"), ("\\sqrt[3]{27}", "=3"), ("\\sin 30°", "=1/2"), ("\\sin^{2}30°+\\cos^{2}30°", "=1"), ("\\tan 45°", "=1"),
            ("\\log_{2}8", "=3"), ("\\log_{3}9+\\lg 100", "=4"), ("\\ln e", "=1"), ("\\abs{1-\\sqrt{4}}", "=1"), ("\\left(1+2\\right)\\left(3+4\\right)", "=21"), ("2\\pi", "≈6.2832"),
            ("5!", "=120"), ("50\\%", "=1/2"), ("x=1+2", "=3"), ("1+2=", "=3"),
        ]
        for (latex, expected) in list { XCTAssertEqual(result(latex), expected, latex) }
        XCTAssertEqual(result("1\\div 0"), CalculationError.undefined.errorDescription)
        XCTAssertEqual(result("\\sqrt{-1}"), CalculationError.undefined.errorDescription)
        XCTAssertEqual(result("x+1"), CalculationError.unknown("x").errorDescription)
        XCTAssertEqual(result("1+"), CalculationError.unfinished.errorDescription)
        // 大到放不下整数时退回小数，不溢出
        XCTAssertEqual(try Settings.shared.engine.markup.parse("$99^{60}$").calculated().number / pow(99, 60), 1, accuracy: 1e-9)
    }

    /// 根式写成最简，已经最简的写小数
    func testSimplifiedRoots() {
        let list = [
            ("\\sqrt{8}", "2\\sqrt{2}"), ("\\sqrt{12}+\\sqrt{27}", "5\\sqrt{3}"), ("\\frac{1}{\\sqrt{2}}", "\\frac{\\sqrt{2}}{2}"), ("\\frac{2}{\\sqrt{5}-1}", "\\frac{1+\\sqrt{5}}{2}"),
            ("\\sqrt{\\frac{2}{3}}", "\\frac{\\sqrt{6}}{3}"), ("\\sqrt{2}\\times\\sqrt{6}", "2\\sqrt{3}"), ("\\left(1+\\sqrt{2}\\right)^2", "3+2\\sqrt{2}"), ("\\sqrt{3+2\\sqrt{2}}", "1+\\sqrt{2}"),
            ("\\sqrt[3]{16}", "2\\sqrt[3]{2}"), ("\\sqrt[3]{-16}", "-2\\sqrt[3]{2}"), ("8^{\\frac{1}{2}}", "2\\sqrt{2}"), ("\\sqrt{2}\\times\\sqrt{2}", "2"), ("\\left(\\sqrt{5}+2\\right)\\left(\\sqrt{5}-2\\right)", "1"),
            ("\\sin 45°", "\\frac{\\sqrt{2}}{2}"), ("\\cos 30°", "\\frac{\\sqrt{3}}{2}"), ("\\tan 30°", "\\frac{\\sqrt{3}}{3}"), ("\\sin\\frac{\\pi}{3}", "\\frac{\\sqrt{3}}{2}"), ("\\sin 15°", "\\frac{\\sqrt{6}-\\sqrt{2}}{4}"),
            ("\\abs{1-\\sqrt{2}}", "\\sqrt{2}-1"), ("\\frac{\\pi}{2}+\\frac{\\pi}{4}", "\\frac{3\\pi}{4}"), ("\\ln 2+\\ln 5", "\\ln 10"), ("\\sqrt{12}=", "2\\sqrt{3}"),
        ]
        for (latex, expected) in list {
            guard let r = try? model.calculate(Settings.shared.engine.markup.parse("$" + latex + "$")) else { XCTFail(latex); continue }
            XCTAssertEqual(r.sign, "=", latex)
            XCTAssertEqual(r.value, Settings.shared.engine.markup.parse("$" + expected + "$"), latex)
        }
        // 已经最简、不是特殊角、换底、式子里有小数
        for (latex, expected) in [("2\\sqrt{2}", "≈2.8284"), ("\\sqrt{2}+1", "≈2.4142"), ("\\frac{\\sqrt{2}}{2}", "≈0.7071"), ("\\sin 10°", "≈0.1736"), ("\\log_{2}3", "≈1.585"), ("2^{\\sqrt{2}}", "≈2.6651"), ("1.5\\sqrt{8}", "≈4.2426")] {
            XCTAssertEqual(result(latex), expected, latex)
        }
    }

    func testCalculateSelection() {
        model = Editor()
        model.insert(markup: "$\\frac{1}{2}+\\frac{1}{3}=$")
        let end = model.document.end(of: 0)
        model.select(CaretSelection(anchor: Caret(paragraph: 0, offset: 0), head: end))
        model.calculateSelection()
        XCTAssertEqual(model.document.paragraphs[0].content.last, .fraction([.text("5", .math)], [.text("6", .math)]))
        _ = model.undo()
        XCTAssertEqual(model.document.end(of: 0), end)
        model = Editor()
        model.insert(markup: "$\\sqrt{2}=$")
        model.select(CaretSelection(anchor: Caret(paragraph: 0, offset: 0), head: model.document.end(of: 0)))
        model.calculateSelection()
        XCTAssertTrue(model.document.paragraphs[0].plainText.hasSuffix("≈1.4142"))
        XCTAssertFalse(model.document.paragraphs[0].plainText.contains("="))
    }
}
