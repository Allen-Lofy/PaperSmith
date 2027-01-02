import CoreBase
import HostMac
import XCTest
@testable import EduCore

final class StylingAndFileTests: CoreTestCase {
    private func part(_ kind: ParagraphKind, _ ref: QuestionRef) -> Paragraph {
        var p = Paragraph(kind: kind, content: [.text(kind.title, .normal)], style: ParagraphStyle())
        p.question = ref
        p.item = kind == .questionTitle ? .number : .none
        return p
    }

    private func exam() -> Document {
        var d = Document(name: "卷", styles: ParagraphStyleTable())
        for category in [QuestionClass.one, .one, .three] {
            let ref = QuestionRef(category: category)
            d.paragraphs += [part(.questionTitle, ref), part(.stem, ref), part(.answer, ref)]
        }
        return d
    }

    /// 审核第 3 项：一类答案改字号并 F3，三类题新建的答案不受影响
    func testClassesDoNotLeak() {
        var d = exam()
        d.paragraphs[8].kind = .stem
        d.paragraphs[2].style.size = 18
        d.spreadStyle(from: 2...2)
        XCTAssertEqual(d.paragraphs[5].style.size, 18)
        d.toggleRole(.answer, in: 8...8)
        XCTAssertEqual(d.paragraphs[8].style.size, ParagraphStyle().size)
    }

    /// EE-06-06：去掉题号后 F3，同类题号都消失，之后新建的同类题也没有题号
    func testNumberSpreads() {
        var d = exam()
        d.setItem(.number, in: 0...0)
        d.spreadStyle(from: 0...0)
        XCTAssertEqual(d.paragraphs[3].item, .none)
        XCTAssertEqual(d.paragraphs[6].item, .number, "三类题不变")
        XCTAssertNotNil(d.paragraphs[3].question)
        let caret = d.nextQuestion(from: 0)!
        XCTAssertEqual(d.paragraphs[caret.paragraph].item, .none)
    }

    /// 四种范围各改到哪些段，且只动改的那一项
    func testScopes() {
        func changed(_ scope: StyleScope) -> [Int] {
            var d = exam()
            d.paragraphs[5].style.color = "#FF0000"
            d.changeStyle(in: scope, from: 2...2) { $0.size = 20 }
            XCTAssertEqual(d.paragraphs[5].style.color, "#FF0000")
            return d.paragraphs.indices.filter { d.paragraphs[$0].style.size == 20 }
        }
        XCTAssertEqual(changed(.selection), [2])
        XCTAssertEqual(changed(.question), [0, 1, 2])
        XCTAssertEqual(changed(.similar), [2, 5])
        XCTAssertEqual(changed(.role), [2, 5, 8])
        var d = exam()
        d.changeStyle(in: .similar, from: 2...2) { $0.size = 20 }
        XCTAssertEqual(d.styles.resolve(StyleFeature(kind: .answer, category: .one)).size, 20)
        d.changeQuestions(in: .similar, from: 0...0) { $0.breaksAfter = true }
        XCTAssertEqual(d.paragraphs.map { $0.question!.breaksAfter }, [true, true, true, true, true, true, false, false, false])
    }

    func testTemplate() {
        var source = exam(), target = exam()
        source.changeStyle(in: .similar, from: 0...0) { $0.size = 16; $0.numberFormat.prefix = "例 " }
        source.page.width = 297
        target.paragraphs[0].style.align = .center
        target.apply(source.template(named: "学校"))
        XCTAssertEqual(target.paragraphs[3].style.size, 16)
        XCTAssertEqual(target.paragraphs[0].style.align, .center, "单独调过的对齐保留")
        XCTAssertEqual(target.page.width, 297)
        XCTAssertEqual(target.numbering()[target.paragraphs[0].id], "例 1.")
    }

    /// F9 从中间拆题时，题后分页跟着后半部分
    func testSplitMovesBreak() {
        var d = exam()
        d.changeQuestions(in: .question, from: 0...0) { $0.breaksAfter = true }
        d.toggleQuestion(in: 1...1)
        XCTAssertEqual(d.paragraphs[0...2].map { $0.question!.breaksAfter }, [false, true, true])
    }

    private let markup = Markup(symbols: ["le": "≤", "infty": "∞", "deg": "°", "alpha": "α", "times": "×"])

    func testStandardLatex() {
        for (old, standard) in [
            ("$\\cases{x+1,\\tab x\\le 0;2x,\\tab x>0}$", "$\\begin{cases}x+1, & x\\le 0 \\\\ 2x, & x>0\\end{cases}$"),
            ("$\\abs{x}$", "$\\left| x\\right| $"),
            ("$(1,2]$", "$(1,2]$"),
            ("$\\vec{AB}$", "$\\overrightarrow{AB}$"),
            ("$\\interval{[}{)}{0,1}$", "$\\left[ 0,1\\right) $"),
        ] {
            XCTAssertEqual(markup.source(of: markup.parse(old)), standard)
            XCTAssertEqual(markup.parse(standard).normalized, markup.parse(old).normalized)
        }
        let nested = "$\\left(\\begin{pmatrix}\\frac{1}{2} & \\left[a\\right] \\\\ \\begin{cases}a\\\\b\\end{cases} & c\\end{pmatrix}\\right)$"
        XCTAssertTrue(markup.canWrite(markup.parse(nested)))
        XCTAssertTrue(markup.canWrite(markup.parse("$\\frac{\\text{路程 $x$}}{\\text{时间}}$")))
    }

    /// 随机内容存取前后完全一致，写不成标记的也不能丢
    func testRandomRoundTrip() throws {
        var random = SystemRandomNumberGenerator()
        let texts = ["x", "12.5", "中文，", "a b", "$", "\\", "{", "}", "&", "^_", "≤", "°", "]", "-", "\\\\", "∞y", ";", ".", "|", "\\frac"]
        func list(_ depth: Int, slot: Bool) -> [Inline] {
            let out = (0..<Int.random(in: 1...4, using: &random)).map { _ in inline(depth) }
            return slot && Bool.random() ? [.slot] : out
        }
        func inline(_ depth: Int) -> Inline {
            let text = Inline.text(texts.randomElement()!, [.math, .normal, .math, .normal, .custom].randomElement()!)
            guard depth > 0 else { return text }
            switch Int.random(in: 0..<12) {
            case 0: return .fraction(list(depth - 1, slot: true), list(depth - 1, slot: true))
            case 1: return .root(index: Bool.random() ? list(depth - 1, slot: true) : nil, body: list(depth - 1, slot: true))
            case 2: return .script(sup: Bool.random() ? list(depth - 1, slot: true) : nil, sub: list(depth - 1, slot: true))
            case 3: return .fence(left: ["(", "{", "|", ""].randomElement()!, right: [")", "}", "", "]"].randomElement()!, rows: (0..<Int.random(in: 1...3)).map { _ in list(depth - 1, slot: true) })
            case 4: return .accent([.arrow, .bar, .arc].randomElement()!, list(depth - 1, slot: true))
            case 5: return [.tab, .softBreak, .option, .blank(6), .blank(2.5), .slot].randomElement()!
            case 6: return .function(["sin", "log", "foo"].randomElement()!)
            default: return text
            }
        }
        var written = 0
        for _ in 0..<1500 {
            let content = list(3, slot: false)
            var d = Document(name: "随机", styles: ParagraphStyleTable())
            d.paragraphs = [Paragraph(kind: .body, content: content, style: ParagraphStyle())]
            let back = try DocumentFile.read(DocumentFile(d, markup: markup).data(markup: markup), markup: markup)
            XCTAssertEqual(back.paragraphs[0].content.normalized, content.normalized)
            if markup.canWrite(content) { written += 1 }
        }
        XCTAssertGreaterThan(written, 300)
    }

    func testFileKeepsEverything() throws {
        var d = exam()
        d.page.footer = "第 {页码} 页"
        d.changeStyle(in: .similar, from: 0...0) { $0.fill = "#EEEEEE"; $0.mathFont = "Times"; $0.optionGap = 2 }
        d.changeStyle(in: .selection, from: 1...1) { $0.size = 30; $0.hangsNumber = true }
        d.changeQuestions(in: .question, from: 6...6) { $0.breaksAfter = true; $0.answerSpace = 40 }
        d.paragraphs[4].optionColumns = 3
        d.paragraphs[4].startsPage = true
        d.paragraphs[3].startsColumn = true
        d.paragraphs[4].level = 2
        d.paragraphs[4].figure = "图"
        d.figures["图"] = Figure(width: 10, height: 10, shapes: [], labels: [])
        let back = try DocumentFile.read(DocumentFile(d, markup: markup).data(markup: markup), markup: markup)
        XCTAssertEqual(back.page, d.page)
        XCTAssertEqual(back.figures, d.figures)
        XCTAssertEqual(back.styles.definitions.map(\.style), d.styles.definitions.map(\.style))
        for (a, b) in zip(back.paragraphs, d.paragraphs) {
            var a = a
            a.id = b.id
            XCTAssertEqual(a, b)
        }
    }

    func testBadFiles() throws {
        XCTAssertThrowsError(try DocumentFile.read(Data("{}".utf8), markup: markup))
        let newer = try XCTUnwrap(String(data: DocumentFile(exam(), markup: markup).data(markup: markup), encoding: .utf8)).replacingOccurrences(of: "文档 格式2", with: "文档 格式9")
        XCTAssertThrowsError(try DocumentFile.read(Data(newer.utf8), markup: markup)) { XCTAssertTrue($0.localizedDescription.contains("更新")) }
    }
}

extension StylingAndFileTests {
    /// 文字、公式照原样写在一行里，外观只写不同的几项；手工改过的也能读
    func testReadableText() throws {
        var d = exam()
        d.paragraphs[0].content = [.text("设 ", .normal), .fraction([.text("1", .math)], [.text("x", .math)], nil)]
        d.paragraphs[0].style.size = 33
        var red = TextFormat(); red.color = "#FF0000"
        d.paragraphs[1].content = [.text("看", .normal), .styled("红字", .normal, red)]
        var table = Table(rows: 1, columns: 2, width: 100, style: ParagraphStyle())
        table.cells[1].paragraphs[0].content = [.text("格", .normal), .fraction([.text("a", .math)], [.text("b", .math)], nil)]
        d.paragraphs[2].content = [.table(table)]
        let data = try DocumentFile(d, markup: markup).data(markup: markup), text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("设 $\\frac{1}{x}$\n  样式 "), String(text.prefix(900)))
        XCTAssertTrue(text.contains("\"size\": 33"))
        XCTAssertTrue(text.contains(##"["看", {"text": "红字", "format": {"color": "#FF0000"}}]"##), String(text.prefix(1500)))
        XCTAssertTrue(text.contains(#""text": "格$\\frac{a}{b}$""#))
        let back = try DocumentFile.read(data, markup: markup)
        XCTAssertEqual(back.paragraphs.map(\.style), d.paragraphs.map(\.style))
        XCTAssertEqual(back.paragraphs[1].content, d.paragraphs[1].content)
        guard case .table(let same)? = back.paragraphs[2].content.first else { return XCTFail() }
        XCTAssertEqual(same.cells[1].paragraphs[0].content, table.cells[1].paragraphs[0].content)
        XCTAssertEqual(same.cells.map { $0.paragraphs.map(\.style) }, table.cells.map { $0.paragraphs.map(\.style) })
        XCTAssertTrue(text.hasPrefix("EduPaper 文档 格式2\n"), String(text.prefix(60)))
        // 从题库来的题记着来源，没有的不写这一节
        XCTAssertFalse(text.contains("题库来源"))
        var bank = d
        let marked = bank.paragraphs.indices.filter { bank.paragraphs[$0].question != nil }
        XCTAssertFalse(marked.isEmpty)
        for i in marked { bank.paragraphs[i].question!.source = "abc-1 23ef" }
        let kept = try DocumentFile(bank, markup: markup).data(markup: markup)
        XCTAssertTrue(String(decoding: kept, as: UTF8.self).contains("\n【题库来源】\n题1 \"abc-1 23ef\"\n"))
        XCTAssertEqual(try DocumentFile.read(kept, markup: markup).paragraphs.map { $0.question?.source }, bank.paragraphs.map { $0.question?.source })
        // 手工写的，软件还叫 PaperSmith 时的开头，换行是 Windows 的，编号、版面都没写
        let own = try DocumentFile.read(Data("PaperSmith 文档 格式2\r\n【正文】\r\n〔标题1〕集合\r\n\r\n〔题干 题1 二类〕求 $x^2$\r\n〔答案 题1 二类〕略\r\n".utf8), markup: markup)
        XCTAssertEqual(own.paragraphs.map(\.plainText), ["集合", "求 x²", "略"])
        XCTAssertEqual(own.paragraphs[1].question?.id, own.paragraphs[2].question?.id)
        XCTAssertEqual(own.paragraphs[1].question?.category, .two)
        // 没写样式表时用出厂的，再存一遍，正文仍然是干净的几行；空的样式表存了再读还是空的
        let factory = ParagraphStyleTable.factory
        defer { ParagraphStyleTable.factory = factory }
        var big = ParagraphStyle(); big.size = 20
        ParagraphStyleTable.factory = [.init(feature: StyleFeature(kind: .body), style: ParagraphStyle()), .init(feature: StyleFeature(kind: .bigTitle), style: big)]
        let plain = try DocumentFile.read(Data("EduPaper 文档 格式2\n【正文】\n〔大标题〕集合\n〔正文〕略\n".utf8), markup: markup)
        XCTAssertEqual(plain.paragraphs[0].style.size, 20)
        XCTAssertTrue(String(decoding: try DocumentFile(plain, markup: markup).data(markup: markup), as: UTF8.self).contains("〔大标题〕集合\n〔正文〕略\n"))
        var none = plain; none.styles.definitions = []
        XCTAssertTrue(try DocumentFile.read(DocumentFile(none, markup: markup).data(markup: markup), markup: markup).styles.definitions.isEmpty)
        for (line, why) in [("〔没有〕x", "没有"), ("正文", "〔段落种类〕"), ("〔正文 乱写〕x", "乱写"), ("〔正文〕x\n  样式 {\"size\": }", "第 4 行")] {
            XCTAssertThrowsError(try DocumentFile.read(Data("EduPaper 文档 格式2\n【正文】\n\(line)\n".utf8), markup: markup)) { XCTAssertTrue($0.localizedDescription.contains(why), $0.localizedDescription) }
        }
    }

    func testDamagedFileNamesThePlace() {
        let text = #"{"format":"edueditor","version":1,"name":"","page":{},"styles":{"definitions":[]},"paragraphs":[{"kind":"body","text":""},{"kind":"没有","text":""}]}"#
        XCTAssertThrowsError(try DocumentFile.read(Data(text.utf8), markup: Markup())) { XCTAssertTrue($0.localizedDescription.contains("paragraphs 第 2 项 kind"), $0.localizedDescription) }
    }
}
