import XCTest
import EduCore

final class HtmlTests: XCTestCase {
    private let markup = Markup()

    private func grid(_ html: String) throws -> (Int, Int, [MarkedText.Cell]) {
        let grids = HtmlText.blocks(in: html, markup).compactMap { block -> (Int, Int, [MarkedText.Cell])? in
            if case .grid(let rows, let columns, let cells) = block { return (rows, columns, cells) }
            return nil
        }
        return try XCTUnwrap(grids.first, "没有读出表格")
    }

    private func text(_ content: [Inline]) -> String {
        content.map { $0 == .softBreak ? "\n" : $0.plainText }.joined()
    }

    func testAlignmentAndFormatting() throws {
        let (rows, columns, cells) = try grid("""
        <TABLE align=center><THEAD><TR><TH align=left style="color:red; TEXT-ALIGN: right !important">甲<br />乙</TH>
        <TH><em>丙</em></TH></TR></THEAD><TBODY><TR style='text-align:left'>
        <TD>H<sub>2</sub>O</TD><TD><b>x</b><sup>2</sup> 和 <i>y</i></TD></TR></TBODY></TABLE>
        """)
        XCTAssertEqual(rows, 2)
        XCTAssertEqual(columns, 2)
        XCTAssertEqual(cells.map(\.align), [.right, .center, .left, .left])
        XCTAssertEqual(cells.map { text($0.content) }, ["甲\n乙", "丙", "H₂O", "x² 和 y"])
        XCTAssertEqual(cells[0].content.first?.run?.format.bold, true)
        XCTAssertEqual(cells[1].content.first?.run?.format.bold, true)
        XCTAssertEqual(cells[1].content.first?.run?.format.italic, true)
        XCTAssertEqual(cells[3].content.last?.run?.format.italic, true)
    }

    func testSpansAndNestedTable() throws {
        let (rows, columns, cells) = try grid("""
        <table><thead><tr><th colspan="3">标题</th></tr></thead><tbody>
        <tr><td rowspan="0">甲</td><td colspan="2">乙</td></tr>
        <tr><td>丙<table><tr><td>子</td><td>表</td></tr></table>丁</td><td>戊</td></tr>
        </tbody><tbody><tr><td>己</td></tr></tbody></table>
        """)
        XCTAssertEqual(rows, 4)
        XCTAssertEqual(columns, 3)
        XCTAssertEqual(cells.map(\.rows), [0..<1, 1..<3, 1..<2, 2..<3, 2..<3, 3..<4, 3..<4, 3..<4])
        XCTAssertEqual(cells.map(\.columns), [0..<3, 0..<1, 1..<3, 1..<2, 2..<3, 0..<1, 1..<2, 2..<3])
        XCTAssertEqual(cells.map { text($0.content) }, ["标题", "甲", "乙", "丙\n子 表\n丁", "戊", "己", "", ""])
    }

    func testEntitiesAndMissingEndTags() throws {
        let (rows, columns, cells) = try grid("""
        <table><tr><th>甲 &amp; 乙<th> &nbsp;&#x221E;&#8730;&quot;&apos;&lt;&gt;&未知;
        <tr><td><strong>2 &lt; 3<td>&amp;lt; &#x110000; &noSuchEntity;
        """)
        XCTAssertEqual(rows, 2)
        XCTAssertEqual(columns, 2)
        XCTAssertEqual(cells.map { text($0.content) }, ["甲 & 乙", "\u{A0}∞√\"'<>&未知;", "2 < 3", "&lt; � &noSuchEntity;"])
        XCTAssertEqual(cells[2].content.first?.run?.format.bold, true)
        XCTAssertNil(cells[3].content.first?.run?.format.bold)
    }

    func testMath() throws {
        let html = #"""
        <div>前<span class="katex"><span class="katex-mathml"><math><semantics><mtext>重复</mtext>
        <annotation encoding="application/x-tex">x^2 &lt; 4</annotation></semantics></math></span>
        <span class="katex-html">重复</span></span>后</div>
        <div class="katex-display"><span class="katex"><annotation encoding="application/x-tex">\frac{3}{5}</annotation>
        <span class="katex-html">重复</span></span></div>
        <table><tr><td><mjx-container>重复</mjx-container> <script type="math/tex">y_1</script></td>
        <td><mjx-container data-latex="a^3">重复</mjx-container></td>
        <td><mjx-container><math alttext="\(b^4\)">重复</math></mjx-container></td>
        <td><mjx-container>可见</mjx-container><span class="katex"><span class="katex-mathml">重复</span><span class="katex-html">文字</span></span></td></tr><tr></tr></table>
        <mjx-container>重复</mjx-container><script type="math/tex; mode=display">z^5</script>
        """#
        let blocks = HtmlText.blocks(in: html, markup)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks.first, .text([.text("前", .normal), .text("x", .math),
                                           .script(sup: [.text("2", .math)], sub: nil), .text("<4", .math), .text("后", .normal)]))
        let formulas = blocks.compactMap { if case .formula(let items) = $0 { items } else { nil } }
        XCTAssertEqual(formulas.map(text), ["3/5", "z⁵"])
        let (_, _, cells) = try grid(html)
        XCTAssertEqual(cells.prefix(4).map { text($0.content) }, ["y₁", "a³", "b⁴", "可见文字"])
        let clipped = """
        <table><tr><td><span class="katex-mathml"><math><annotation encoding="application/x-tex">c^6</annotation>
        </math></span> <span class="katex-html">重复</span></td><td>丁</td></tr><tr></tr></table>
        """
        XCTAssertEqual(try grid(clipped).2.map { text($0.content) }, ["c⁶", "丁", "", ""])
    }

    /// 网页拿来排版的表格拆成文字：上下两格的分数、一行选项、套在外面的一格；里面真的表格还认得
    func testLayoutTables() throws {
        func kinds(_ html: String) -> [String] { HtmlText.blocks(in: html, markup).map { if case .text(let t) = $0 { text(t) } else if case .grid(let r, let c, _) = $0 { "表\(r)x\(c)" } else { "?" } } }
        XCTAssertEqual(kinds("<p>概率是<table><tr><td>1</td></tr><tr><td>2</td></tr></table></p>"), ["概率是", "1", "2"])
        XCTAssertEqual(kinds("<table><tr><td>A．1</td><td>B．2</td><td>C．3</td></tr></table>"), ["A．1 B．2 C．3"])
        XCTAssertEqual(kinds("<table><tr><td>题目<table><tr><td>x</td><td>1</td></tr><tr><td>y</td><td>2</td></tr></table></td></tr></table>"), ["题目", "表2x2"])
        // 套得极深也很快
        let deep = String(repeating: "<table><tr><td>", count: 20_000) + "内" + String(repeating: "</td></tr></table>", count: 20_000)
        XCTAssertFalse(HtmlText.blocks(in: deep, markup).isEmpty)
    }

    func testNoTableAndIgnoredContent() {
        let blocks = HtmlText.blocks(in: """
        <head><title>丢掉</title><table><tr><td>丢掉</td></tr></table></head>
        <script>let t = "<table><tr><td>丢掉</td></tr></table>";</script>
        <style>table { display: block }</style><!-- <table><tr><td>丢掉</td></tr></table> -->
        <h6>标题</h6><ol><li>一<li><em>二</em></ol><ul><li>点</ul><p>看 &lt;table&gt;。
        """, markup)
        var italic = TextFormat()
        italic.italic = true
        XCTAssertEqual(blocks, [.heading(3, [.text("标题", .normal)]), .number([.text("一", .normal)]),
                                .number([.styled("二", .normal, italic)]), .bullet([.text("点", .normal)]),
                                .text([.text("看 <table>。", .normal)])])
    }

    func testDeepNestingAndLargeFragment() throws {
        let deep = String(repeating: "<div><span><b>", count: 10_000)
        let end = String(repeating: "</b></span></div>", count: 10_000)
        let words = String(repeating: "内容 &amp; text ", count: 110_000)
        let (_, _, cells) = try grid(deep + "<table><tr><td>" + words + "</td><td>乙</td></tr><tr></tr></table>" + end)
        XCTAssertEqual(text(cells[0].content), String(String(repeating: "内容 & text ", count: 110_000).dropLast()))
    }
}
