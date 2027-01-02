import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// 导出 Word。只检查文件内容，版面在 Word 里看。
final class DocxTests: CoreTestCase {
    private let markup = Markup(symbols: ["sum": "∑", "int": "∫", "infty": "∞", "to": "→", "ge": "≥"])

    private func paragraph(_ text: String, _ kind: ParagraphKind = .body, _ change: (inout Paragraph) -> Void = { _ in }) -> Paragraph {
        var p = Paragraph(kind: kind, content: markup.parse(text), style: ParagraphStyle())
        change(&p)
        return p
    }

    private func document(_ paragraphs: [Paragraph]) -> Document { Document(name: "测", paragraphs: paragraphs, styles: ParagraphStyleTable()) }

    /// 用系统的 unzip 读，同时核对校验码
    private func unzip(_ data: Data, _ arguments: [String]) throws -> (status: Int32, text: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".docx")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = [arguments[0], file.path] + arguments.dropFirst()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: out, as: UTF8.self))
    }

    private func body(_ d: Document, _ edition: Edition = .teacher, parts: WordParts = WordParts(), file: String = "word/document.xml") throws -> String {
        try unzip(d.docx(edition: edition, parts: parts).data, ["-p", file]).text
    }

    private func body(_ text: String) throws -> String { try body(document([paragraph(text)])) }

    private func count(_ s: String, _ part: String) -> Int { s.components(separatedBy: part).count - 1 }

    func testPackage() throws {
        let d = document([paragraph("正文 $x^2$ <&> \"引号\""), paragraph("标题", .heading1)]), data = d.docx().data
        let test = try unzip(data, ["-t"])
        XCTAssertEqual(test.status, 0, test.text)
        for name in ["[Content_Types].xml", "_rels/.rels", "word/document.xml", "word/styles.xml", "word/settings.xml"] {
            let text = try unzip(data, ["-p", name.replacingOccurrences(of: "[", with: "\\[")]).text
            XCTAssertNoThrow(try XMLDocument(xmlString: text), name)
        }
        XCTAssertEqual(data, d.docx().data, "同样的内容导出结果相同")
    }

    func testFormulas() throws {
        for (source, tags) in [(#"$\frac{1}{2}$"#, ["m:f"]), (#"$\sqrt[3]{x}$"#, ["m:rad", "m:deg"]), (#"$x_1^2$"#, ["m:sSubSup"]), (#"$\sum_{i=1}^{n}a$"#, ["m:nary"]),
                               (#"$\left\{\begin{aligned}x&=1\\y&=2\end{aligned}\right.$"#, ["m:d", "m:eqArr"]), (#"$\begin{pmatrix}1&2\\3&4\end{pmatrix}$"#, ["m:m", "m:mr"])] {
            let xml = try body(source)
            for tag in tags { XCTAssertTrue(xml.contains("<\(tag)>"), "\(source) 缺 \(tag)") }
        }
        // 独占一行的公式后面有字，Word 才按行内公式排
        XCTAssertTrue(try body("$x$").contains("</m:oMath><w:r>"))
        // 尖括号写成会随内容拉高的那种
        XCTAssertTrue(try body(#"$\left\langle a\right\rangle$"#).contains("⟨"))
        // 英文的撇号不用全角
        XCTAssertFalse(try body("it’s").contains("eastAsia\""))
        XCTAssertTrue(try body("“中文”").contains("w:hint=\"eastAsia\""))
    }

    /// Word 会缩小行内分式，字号调大补回来
    func testFractionSize() throws {
        let d = document([paragraph(#"$\frac{a}{b}$"#) { $0.style.size = 10 }])
        var map = WordMap()
        map.fractionScale = 1.4
        func xml() throws -> String { try unzip(d.docx(map: map).data, ["-p", "word/document.xml"]).text }
        XCTAssertTrue(try xml().contains("<w:sz w:val=\"28\"/>"))
        map.fractionScale = 1
        XCTAssertFalse(try xml().contains("<w:sz "))
    }

    /// 选项段开头挂着的图放进第一个选项；上下型、只排一边写成 Word 里对应的环绕
    func testWraps() throws {
        for (beside, tag) in [(Figure.Beside.none, "<wp:wrapTopAndBottom/>"), (.left, "wrapText=\"left\""), (nil, "wrapText=\"bothSides\"")] as [(Figure.Beside?, String)] {
            var d = document([paragraph("", .stem) { $0.content = [.figure("图")] + ["30", "50", "60", "75"].flatMap { [Inline.option, .text($0, .normal)] } }])
            var f = Figure(width: 60, height: 40, shapes: [.init(kind: .rect, points: [[3, 3], [57, 37]])])
            (f.offset, f.side, f.wraps, f.beside) = ([10, 2], .left, true, beside)
            d.figures["图"] = f
            let xml = try body(d, parts: WordParts(picture: { _, _ in .init(data: Data([1, 2, 3]), width: 60, height: 40) }))
            XCTAssertTrue(xml.contains(tag), tag)
            for text in ["A.", "B.", "C.", "D.", "75"] { XCTAssertEqual(xml.components(separatedBy: ">" + text).count, 2, text) }
            // 选项排成表格时图在表格外面，不会把第一格撑开
            var crowded = WordParts(picture: { _, _ in .init(data: Data([1, 2, 3]), width: 60, height: 40) })
            crowded.optionColumns = { p, _ in XCTAssertEqual(p.content.first, .option); return (2, false) }
            let grid = try body(d, parts: crowded)
            XCTAssertEqual(grid.components(separatedBy: "<wp:anchor").count, 2)
            XCTAssertLessThan(try XCTUnwrap(grid.range(of: "<wp:anchor")).lowerBound, try XCTUnwrap(grid.range(of: "<w:tbl>")).lowerBound)
        }
    }

    func testStudentEdition() throws {
        let d = document([paragraph("", .stem) { $0.content = [.text("填空", .normal), .fill(6, [.text("甲乙", .normal)]), .text("和", .normal), .fill(6, [.fraction([.text("7", .math)], [.text("9", .math)])]), .choice("C")] }, paragraph("答案文字", .answer), paragraph("解析文字", .analysis)])
        let teacher = try body(d), student = try body(d, .student)
        for text in ["甲乙", "（ C ）", "答案文字", "解析文字", "<m:f>"] {
            XCTAssertTrue(teacher.contains(text), text)
            XCTAssertFalse(student.contains(text), text)
        }
        XCTAssertTrue(student.contains("<w:u "))
        // 行尾的空格也要画出下划线
        XCTAssertTrue(try body(d, .student, file: "word/settings.xml").contains("w:ulTrailSpace"))
    }

    /// 连着的题用同一个列表；从别的数开始时另起一个
    func testNumbering() throws {
        func numbered(_ start: Int? = nil) -> Paragraph { paragraph("题", .questionTitle) { $0.item = .number; $0.startNumber = start } }
        let d = document([numbered(), numbered(), numbered(8), numbered()])
        XCTAssertEqual(d.paragraphs.compactMap { d.numbers()[$0.id]?.value }, [1, 2, 8, 9])
        let ids = try body(d).components(separatedBy: "<w:numId w:val=\"").dropFirst().map { $0.prefix { $0 != "\"" } }
        XCTAssertEqual(ids, ["1", "1", "2", "2"])
        XCTAssertTrue(try body(d, file: "word/numbering.xml").contains("<w:startOverride w:val=\"8\"/>"))
    }

    /// 等号对齐换成两个制表位，等号前多一个制表符
    func testEqualsTab() throws {
        let xml = try body(document([paragraph(#"\tab $S=a$"#) { $0.style.tabs = [TabStop(40, .equals)] }]))
        XCTAssertEqual(count(xml, "<w:tab w:val="), 2)
        XCTAssertEqual(count(xml, "<w:tab/>"), 2)
        XCTAssertLessThan(try XCTUnwrap(xml.range(of: ">S<")).lowerBound, try XCTUnwrap(xml.range(of: "<w:tab/>", options: .backwards)).lowerBound)
    }

    func testTable() throws {
        func cell(_ c: Range<Int>, _ r: Range<Int>, _ s: String) -> Table.Cell { .init(column: c.lowerBound, row: r.lowerBound, columnEnd: c.upperBound, rowEnd: r.upperBound, paragraphs: [paragraph(s)]) }
        let table = Table(widths: [50, 50, 50], heights: [20, 20], cells: [cell(0..<2, 0..<1, "横"), cell(2..<3, 0..<2, "竖"), cell(0..<1, 1..<2, "甲"), cell(1..<2, 1..<2, "乙")])
        let xml = try body(document([paragraph("") { $0.content = [.table(table)] }]))
        XCTAssertEqual(count(xml, "<w:gridSpan w:val=\"2\"/>"), 1)
        XCTAssertEqual(count(xml, "<w:vMerge w:val=\"restart\"/>"), 1)
        XCTAssertEqual(count(xml, "<w:vMerge w:val=\"continue\"/>"), 1)
        XCTAssertTrue(xml.contains("</w:tbl><w:p>"), "表格后面必须有一段")
    }

    /// 选项里的表格跟着字母导出，一列、几列都是
    func testTableInOption() throws {
        let table = Table(rows: 1, columns: 2, width: 60, height: 20, style: ParagraphStyle())
        for columns in [1, 2] {
            let p = paragraph("", .options) { $0.content = [.option, .text("甲", .normal), .table(table), .option, .text("乙", .normal)]; $0.optionColumns = columns }
            let made = document([p]).docx(edition: .teacher), xml = try body(document([p]))
            XCTAssertEqual(made.notes, [])
            XCTAssertEqual(count(xml, "<w:tbl>"), columns)
            XCTAssertFalse(xml.contains("</w:tbl></w:tc>"), "单元格最后必须是一段")
            XCTAssertLessThan(try XCTUnwrap(xml.range(of: "甲")).lowerBound, try XCTUnwrap(xml.range(of: "w:tblBorders", options: .backwards) ?? xml.range(of: "w:tcBorders")).lowerBound)
            XCTAssertTrue(xml.contains("乙"))
        }
    }

    /// 几行的框写成表格；和文字在一起的仍是公式里的框
    func testFramedLines() throws {
        let box = Inline.boxed([[.text("第一行", .normal)], [.text("第二行", .normal)]])
        let alone = try body(document([paragraph("") { $0.content = [box] }]))
        XCTAssertTrue(alone.contains("<w:tbl>"))
        XCTAssertFalse(alone.contains("m:borderBox"))
        XCTAssertTrue(try body(document([paragraph("") { $0.content = [.text("见", .normal), box] }])).contains("<m:borderBox>"))
    }
}
