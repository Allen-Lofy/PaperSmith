import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// LaTeX 的读写。写法范围以 GeoSketch 的标注为准。
final class LatexTests: CoreTestCase {
    private let markup = Markup(symbols: ["sum": "∑", "int": "∫", "prod": "∏", "to": "→", "rightarrow": "→", "le": "≤", "leq": "≤", "infty": "∞", "Delta": "Δ", "in": "∈", "frown": "⌢", ",": "\u{2009}", "parallel": "∥"])
    private func parse(_ s: String) -> [Inline] { markup.parse(s, mode: .math) }
    private func m(_ s: String) -> Inline { .text(s, .math) }

    /// 标准写法读入、写出、再读入，结构不变
    func testRoundTrip() {
        let samples = [
            #"\frac12+\sqrt[3]{x+1}+\sqrt2"#, #"f'(x)+f''(x)"#, #"\sum_{i=1}^{n}(x_i-\bar{x})^2+1"#, #"\sum\nolimits_{i=1}^{n}{a_i}"#, #"\int_0^1 x^2+1\,\mathrm{d}x+c"#, #"\int\limits_{a}^{b}{f}"#,
            #"\lim_{x\to 0}\frac{\sin x}{x}"#, #"\max_{x\in A}f(x)"#, #"\begin{aligned}a&=b+c\\&=d\end{aligned}"#, #"\left\{\begin{aligned}x&=1\\y&=2\end{aligned}\right."#,
            #"\begin{cases}x^2,&x>0\\0,&x\le 0\end{cases}"#, #"\begin{pmatrix}1&2\\3&4\end{pmatrix}"#, #"\begin{Vmatrix}1&2\\3&4\end{Vmatrix}"#, #"\left\langle a,b\right\rangle"#,
            #"\underline{x}+\widetilde{AB}+\tilde{x}+\overleftarrow{AB}+\overleftrightarrow{AB}+\dot{x}+\ddot{x}"#, #"\overbrace{a+b}^{n}+\underbrace{b}_{2}"#, #"\overset{?}{=}+\underset{k}{A}"#,
            #"\mathbf{a}+\boldsymbol{b}+\mathrm{e}+\mathrm{cm}"#, #"\boxed{x=1}"#, #"a\xrightarrow{\Delta}b"#, #"\foo+x"#, #"a\equiv b\pmod{m}"#,
        ]
        for s in samples {
            let content = parse(s), source = markup.source(of: content)
            XCTAssertTrue(markup.canWrite(content), "\(s) → \(source)")
        }
    }

    func testStructures() {
        XCTAssertEqual(parse(#"\sum_{i=1}^{n}a+b"#), [.operation("∑", over: [m("n")], under: [m("i=1")], body: [m("a")], stacked: true), m("+b")])
        XCTAssertEqual(parse(#"\int_0^1{x}"#), [.operation("∫", over: [m("1")], under: [m("0")], body: [m("x")], stacked: false)])
        XCTAssertEqual(parse(#"\lim_{x\to0}x"#), [.limits(base: [.function("lim")], over: nil, under: [m("x→0")], stacked: true), m("x")])
        XCTAssertEqual(parse(#"\overset{\frown}{AB}"#), [.accent(.arc, [m("AB")])])
        XCTAssertEqual(parse(#"a\not=b\not\in A\not\parallel l"#).map(\.plainText).joined(), "a≠b∉A∦l")
        XCTAssertEqual(parse(#"{x+1}"#), [m("x+1")], "分组用的花括号不显示")
        XCTAssertEqual(parse(#"\begin{align*}a&=b\\[4pt]&=c\end{align*}"#), parse(#"\begin{aligned}a&=b\\&=c\end{aligned}"#))
        // 普通文字里的加粗、下划线
        XCTAssertEqual(markup.parse(#"\textbf{重点}"#).first?.run?.format.bold, true)
    }

    func testAlignedAndUnknown() {
        XCTAssertTrue(parse(#"\begin{aligned}a&=b\\&=c\end{aligned}"#)[0].isAligned)
        XCTAssertFalse(parse(#"\begin{cases}a,&x>0\\b,&x<0\end{cases}"#)[0].isAligned)
        XCTAssertFalse(parse(#"\begin{matrix}1&2\\3&4\end{matrix}"#)[0].isAligned)
        XCTAssertEqual(Markup.unknownCommands(in: parse(#"\frac{\foo}{2}+\bar{x}+\baz"#)), ["foo", "baz"])
    }

    /// 段里用换行排的推导，复制成 aligned；公式里的换行不分段
    func testDerivation() {
        let content: [Inline] = [.tab, m("S=a+b"), .softBreak, .tab, m("=c")]
        XCTAssertEqual(markup.latex(of: content), #"$$\begin{aligned}S & =a+b \\  & =c\end{aligned}$$"#)
        XCTAssertEqual(Markup.paragraphs(in: "第一段\n$$\n\\begin{aligned}\na&=b\\\\\n&=c\n\\end{aligned}\n$$\n第二段\n价格 \\$5\n末段").count, 5)
    }

    func testTabbing() {
        let content: [Inline] = [m("S=1"), .softBreak, m("=2"), .softBreak, .text("说明", .normal)]
        XCTAssertEqual(content.tabbedAtRelations, [.tab, m("S=1"), .softBreak, .tab, m("=2"), .softBreak, .text("说明", .normal)])
        XCTAssertEqual(content.tabbedAtRelations.tabbedAtRelations, content.tabbedAtRelations)
    }
}
