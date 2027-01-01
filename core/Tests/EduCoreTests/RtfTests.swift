import CoreBase
import HostMac
import XCTest
@testable import EduCore

final class RtfTests: CoreTestCase {
    private let markup = Markup(symbols: ["sum": "∑", "int": "∫", "to": "→", "le": "≤"])
    private let styles = ParagraphStyleTable()

    private func paragraph(_ text: String) -> Paragraph {
        Paragraph(kind: .body, content: markup.parse(text), style: ParagraphStyle())
    }

    private func read(_ rtf: String) throws -> Document {
        try Document.rtf(Data(rtf.utf8), name: "", styles: styles).document
    }

    private func check(_ source: Document, parts: WordParts = WordParts(), save: String? = nil) throws -> (Document, Document) {
        let docx = source.docx(edition: source.edition, parts: parts).data
        let rtf = try Rtf.fromDocx(docx)
        XCTAssertTrue(rtf.allSatisfy { $0 < 128 })
        _ = try RtfTokens(rtf)
        if let save, let folder = ProcessInfo.processInfo.environment["EDU_RTF_SAMPLES"] {
            try rtf.write(to: URL(fileURLWithPath: folder).appendingPathComponent(save + ".rtf"))
        }
        let modern = try Document.docx(docx, name: "", styles: styles).document
        let rich = try Document.rtf(rtf, name: "", styles: styles).document
        return (modern, rich)
    }

    func testFormulasAndUnicode() throws {
        let lines = [
            "中文 English 𠮷 🙂",
            #"分数 $\frac{1}{2}$ 与根式 $\sqrt[3]{x+1}$"#,
            #"上下标 $x^{2}_{1}$ 与求和 $\sum_{i=1}^{n}{x_i}$"#,
            #"矩阵 $\left(\begin{matrix}1&2\\3&4\end{matrix}\right)$"#,
            #"分段 $\begin{cases}x^2,&x>0\\0,&x\le0\end{cases}$"#,
            #"向量 $\overrightarrow{AB}$ 与区间 $\left[0,1\right)$"#,
            #"函数 $\sin x+\log_{2}x$，化学式 $\mathrm{H}_{2}\mathrm{SO}_{4}$"#,
        ]
        var doc = Document(name: "", paragraphs: lines.map(paragraph), styles: styles)
        doc.paragraphs[0].style.align = .center
        doc.paragraphs[0].style.tabs = [TabStop(41, .right)]
        doc.paragraphs[1].style.firstLineIndent = 2
        let (word, rich) = try check(doc, save: "公式与中英文")
        XCTAssertEqual(word.paragraphs.map(\.content), rich.paragraphs.map(\.content))
        XCTAssertEqual(word.paragraphs.map(\.style), rich.paragraphs.map(\.style))
        XCTAssertEqual(rich.paragraphs.first?.plainText, lines.first)
    }

    func testTableAndPicture() throws {
        var cells = [Table.Cell(column: 0, row: 0, columnEnd: 1, rowEnd: 2, paragraphs: [paragraph("纵向合并")]),
                     Table.Cell(column: 1, row: 0, columnEnd: 3, rowEnd: 1, paragraphs: [paragraph("横向合并")]),
                     Table.Cell(column: 1, row: 1, columnEnd: 2, rowEnd: 2, paragraphs: [paragraph("左")]),
                     Table.Cell(column: 2, row: 1, columnEnd: 3, rowEnd: 2, paragraphs: [paragraph("右")])]
        cells[1].fill = "#CCEEFF"
        cells[0].borders = [true, true, false, true]
        let table = Table(widths: [64, 72, 80], heights: [20, 22], cells: cells)
        var first = paragraph("合并表格与配图"), second = paragraph("图后文字")
        first.content.append(.table(table))
        second.content.insert(.figure("配图"), at: 0)
        let canvas = Canvas()
        canvas.setFillColor(Color(hex: "#293F63"))
        canvas.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        canvas.setFillColor(Color(hex: "#CCE5FF"))
        canvas.fillEllipse(in: CGRect(x: 33, y: 16, width: 174, height: 88))
        let image = try XCTUnwrap(Host.services.png(canvas.finish(), width: 240, height: 120))
        let doc = Document(name: "", paragraphs: [first, second], styles: styles)
        let (word, rich) = try check(doc, parts: WordParts(picture: { _, _ in .init(data: image, width: 40, height: 20) }), save: "合并表格与配图")
        func grid(_ value: Document) throws -> Table {
            for p in value.paragraphs { for item in p.content { if case .table(let table) = item { return table } } }
            throw Rtf.Failure.damaged
        }
        let a = try grid(word), b = try grid(rich)
        XCTAssertEqual(a.widths, b.widths)
        XCTAssertEqual(a.heights, b.heights)
        XCTAssertEqual(a.cells.map { [$0.column, $0.row, $0.columnEnd, $0.rowEnd] }, b.cells.map { [$0.column, $0.row, $0.columnEnd, $0.rowEnd] })
        XCTAssertEqual(a.cells.map(\.fill), b.cells.map(\.fill))
        XCTAssertEqual(a.cells.map(\.borders), b.cells.map(\.borders))
        XCTAssertEqual(a.cells.map { $0.paragraphs.map(\.content) }, b.cells.map { $0.paragraphs.map(\.content) })
        XCTAssertEqual(word.paragraphs.map(\.plainText), rich.paragraphs.map(\.plainText))
        XCTAssertEqual(word.pictures, rich.pictures)
        XCTAssertEqual(rich.pictures.count, 1)
    }

    func testQuestions() throws {
        let json = #"""
        {"answers":{"place":"each"},"sections":[{"questions":[
          {"body":{"kind":"choice","stem":"请选择（　　）","options":[{"label":"A","text":"甲"},{"label":"B","text":"乙"}],"answer":["A"],"solution":"选择题解析"}},
          {"body":{"kind":"fill","stem":"填写 {{blank:1}}","answers":["$2$"],"solution":"填空题解析"}},
          {"body":{"kind":"solve","stem":"求 $x^2$","solution":"解答题解析"}}
        ]}]}
        """#
        let paper = try JSONDecoder().decode(BankPaper.self, from: Data(json.utf8))
        let doc = BankKit(markup: markup, styles: styles, rules: nil, page: PageSetup()).document(paper).0
        let (word, rich) = try check(doc, save: "三类题目与答案")
        XCTAssertEqual(word.paragraphs.map(\.content), rich.paragraphs.map(\.content))
        XCTAssertTrue(rich.paragraphs.allSatisfy { $0.question == nil })
        for value in ["请选择", "填写", "解答题解析"] { XCTAssertTrue(rich.paragraphs.contains { $0.plainText.contains(value) }) }
    }

    func testWordDestinationsAndEncodings() throws {
        let value = try read(#"""
        {\rtf1\ansi\ansicpg936\uc1\deff0
        {\fonttbl{\f0\fnil\fcharset134 SimSun;}{\f1\fnil\fcharset0\cpg1252 Arial;}}
        {\*\mmathPr{\*\mmathFont1}}{\*\ignore hidden}
        \pard{\pntext 1.\tab}\f0\'d6\'d0\'ce\'c4 {\f1 caf\'e9} \u-10179?\u-8638?\par
        \pard{\listtext 2.\tab}{\mmath{\*\moMathPara{\*\moMath{\*\mf{\*\mnum{\mr 1}}{\*\mden{\mr 2}}}}}}\par
        \pard{\field{\*\fldinst EQ \\f(3,4)}{\fldrslt 旧公式}}\par}
        """#)
        XCTAssertEqual(value.paragraphs[0].plainText, "1. 中文 café 🙂")
        XCTAssertEqual(markup.source(of: value.paragraphs[1].content), #"2. $\frac{1}{2}$"#)
        XCTAssertEqual(markup.source(of: value.paragraphs[2].content), #"$\frac{3}{4}$"#)
    }

    /// Word 2007 以后存出来的写法：每段字外面套一组字体，属性的值是文字，中文用 \\dbch 标出来
    func testFormulasAsWordWritesThem() throws {
        func run(_ text: String, _ sty: Int = 2) -> String { #"{\rtlch\fcs1 \af1 \ltrch\fcs0 \i\f1\insrsid84 \hich\af1\dbch\af2\loch\f1 {\mr\mscr0\msty"# + "\(sty) \(text)}}" }
        let none = #"{\rtlch\fcs1 \af1 \ltrch\fcs0 \f1\insrsid84 }"#, control = #"{\mctrlPr\loch\af1\hich\af1\dbch\af2 }"#
        let sum = #"{\mnary{\mnaryPr{\mchr \u8721 ?}{\mlimLoc undOvr}{\mgrow on}"# + control + "}{\\msub" + run("i=1") + none + "}{\\msup" + run("n") + "}{\\me" + run("i") + "}}"
        let choose = #"{\mf{\mfPr{\mtype noBar}"# + control + "}{\\mnum" + run("n") + "}{\\mden" + run("k") + "}}"
        let root = #"{\mrad{\mradPr{\mdegHide on}"# + control + "}{\\mdeg" + none + "}{\\me" + run("x") + "}}"
        let value = try read(#"{\rtf1\ansi\ansicpg936\uc2\deff0{\fonttbl{\f0\fnil\fcharset0 Times New Roman;}{\f1\fnil Cambria Math;}{\f2\fnil\fcharset134 SimSun;}}\pard {\rtlch\fcs1 \af0 \ltrch\fcs0 \loch\af0\hich\af0\dbch\f2 \'d6\'d0\'ce\'c4}{\mmath{\*\moMathPara{\*\moMath"# + none + sum + run("+", 0) + choose + root + "}}}\\par}")
        XCTAssertEqual(value.paragraphs[0].plainText.prefix(2), "中文")
        let items = value.paragraphs.flatMap(\.content)
        XCTAssertTrue(items.contains { if case .operation("∑", let over?, let under?, let body, stacked: true) = $0 { !over.isEmpty && !under.isEmpty && !body.isEmpty } else { false } }, "\(items)")
        XCTAssertTrue(items.contains { if case .root(index: nil, let body) = $0 { !body.isEmpty } else { false } }, "\(items)")
        XCTAssertTrue(items.contains { if case .fence(left: "", right: "", let rows) = $0 { rows.count == 2 && rows.allSatisfy { !$0.isEmpty } } else { false } }, "\(items)")
    }

    /// 写出来的也要是 Word 的写法
    func testWritesWhatWordReads() throws {
        let doc = Document(name: "", paragraphs: [paragraph(#"中文 abc $\sqrt{x}+\sum_{i=1}^{n}{i}$"#)], styles: styles)
        let text = String(decoding: try Rtf.fromDocx(doc.docx(edition: doc.edition, parts: WordParts()).data), as: UTF8.self)
        for part in ["{\\mdegHide on}", "{\\mlimLoc undOvr}", "{\\*\\moMath ", "{\\mr\\mscr0\\msty2 ", "\\dbch\\f"] { XCTAssertTrue(text.contains(part), "没有 \(part)：\(text)") }
        XCTAssertFalse(text.contains("\\*\\mf"))
    }

    func testNestedTable() throws {
        let doc = try read(#"""
        {\rtf1\ansi
        \trowd\cellx3000\cellx6000
        \pard\intbl\itap1 outer\par
        \pard\intbl\itap2 one\nestcell two\nestcell
        {\*\nesttableprops\trowd\cellx1000\cellx2000\nestrow}{\nonesttables\par}
        \pard\intbl\itap1\cell right\cell\row
        \pard end\par}
        """#)
        guard case .table(let outer)? = doc.paragraphs.first?.content.first,
              case .table(let inner)? = outer.cells[0].paragraphs.last?.content.first else { return XCTFail("没有读出嵌套表格") }
        XCTAssertEqual(inner.cells.map { $0.paragraphs.first?.plainText }, ["one", "two"])
        XCTAssertEqual(outer.cells.last?.paragraphs.first?.plainText, "right")
        XCTAssertEqual(doc.paragraphs.last?.plainText, "end")
    }

    func testBinaryPicturesAndOle() throws {
        func hex(_ data: Data) -> String { data.map { hexText(Int($0), 2) }.joined() }
        func words(_ values: [Int]) -> Data { Data(values.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }) }
        func longs(_ values: [Int]) -> Data { words(values.flatMap { [$0, $0 >> 16] }) }
        let em = longs([1, 88, 0, 0, 100, 100, 0, 0, 0, 0, 0x464d4520, 0x10000, 132, 3, 16, 0, 0, 0, 960, 960, 254, 254,
                        43, 24, 10, 10, 40, 40, 14, 20, 0, 0, 20])
        var wm = words([1, 9, 0x300])
        wm.append(longs([19]))
        wm.append(words([16]))
        wm.append(longs([7]))
        wm.append(words([0]))
        wm.append(longs([7]))
        wm.append(words([0x41b, 40, 40, 10, 10]))
        wm.append(longs([3]))
        wm.append(words([0]))
        let png = try XCTUnwrap(Host.services.png([], width: 12, height: 8))
        let jpeg = Data([0xff, 0xd8, 0xff, 0xc0, 0, 7, 8, 0, 8, 0, 12, 0xff, 0xd9])
        var rtf = Data(#"{\rtf1 {\pict\pngblip\picwgoal240\pichgoal160"#.utf8)
        rtf.append(Data("\\bin\(png.count) ".utf8))
        rtf.append(png)
        rtf.append(Data(#"}{\pict\jpegblip "#.utf8) + Data(hex(jpeg).utf8))
        rtf.append(Data(("}{\\pict\\emfblip " + hex(em) + "}{\\pict\\wmetafile8 " + hex(wm) + "}}").utf8))
        let files = try RtfReader(rtf).wordFiles()
        for (name, original) in [("1.png", png), ("2.jpg", jpeg), ("3.emf", em), ("4.wmf", wm)] {
            XCTAssertEqual(files["word/media/rId" + name], original)
        }
        let doc = try Document.rtf(rtf, name: "", styles: styles).document
        XCTAssertTrue(doc.pictures.values.contains(png))
        XCTAssertTrue(doc.pictures.values.contains(em))
        XCTAssertTrue(doc.pictures.values.contains(wm))

        var native = Data([28, 0]) + Data(repeating: 0, count: 26)
        native.append(contentsOf: [5, 1, 0, 6, 9, 68, 83, 77, 84, 54, 0, 0, 10, 1, 0, 2, 0, 131, 120, 0, 0, 0])
        let kind = Data("Equation.DSMT4".utf8) + Data([0])
        var object = longs([0x501, 2, kind.count])
        object.append(kind)
        object.append(longs([0, 0, native.count]))
        object.append(native)
        func withObject(_ payload: String) throws -> Document {
            let first = #"{\rtf1{\object{\*\objclass Equation.DSMT4}{\*\objdata "#
            let last = #"}{\result{\pict\pngblip "# + hex(png) + "}}}}"
            return try read(first + payload + last)
        }
        let imported = try withObject(hex(object))
        XCTAssertEqual(markup.source(of: imported.paragraphs[0].content), "$x$")
        let fallback = try withObject("0000")
        XCTAssertEqual(fallback.pictures.values.first, png)
    }

    func testMalformedInputs() throws {
        let cases = [
            "", "text", "{}", #"{\rtf2 a}"#, #"{\rtf1 a"#, #"{\rtf1 a}}"#, #"{\rtf1 a}{b}"#, "{\\rtf1 a\\",
            #"{\rtf1 \'x0}"#, #"{\rtf1 \'a}"#, #"{\rtf1 \bin-1 a}"#, #"{\rtf1 \bin}"#, #"{\rtf1 \bin20 a}"#,
            #"{\rtf1 \bin2147483647 a}"#, #"{\rtf1 \bin2147483648 a}"#, #"{\rtf1 \bin99999999999999999 a}"#,
            "{\\rtf1 " + String(repeating: "{", count: 400) + String(repeating: "}", count: 401),
            "{\\rtf1{\\pict\\pngblip " + String(repeating: "0", count: 26 << 20) + "}}",
            "{\\rtf1{\\pict\\pngblip\\bin8388609 " + String(repeating: "0", count: (8 << 20) + 1) + "}}",
        ]
        for (i, input) in cases.enumerated() { XCTAssertThrowsError(try read(input), "坏输入 \(i + 1)") }
        XCTAssertEqual(try read(#"{\rtf1 {\*\skip{\bin3 {x}}}ok\par}"#).paragraphs.first?.plainText, "ok")
        XCTAssertEqual(try read(#"{\rtf1 a{\pict\pngblip 00z}b\par}"#).paragraphs.first?.plainText, "ab")
        print("坏输入 \(cases.count) 种均已拒绝，另核对未知组和坏图可跳过")
    }
}
