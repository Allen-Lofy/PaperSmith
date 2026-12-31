import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// 读 Word 文件。样本都在这里现造，不用真实试卷。
final class DocxImportTests: CoreTestCase {
    private let markup = Markup(symbols: ["sum": "∑", "int": "∫", "to": "→", "ge": "≥", "le": "≤", "cdot": "·", "alpha": "α", "in": "∈"])
    private let namespaces = #"xmlns:w="w" xmlns:m="m" xmlns:r="r" xmlns:mc="mc" xmlns:wp="wp" xmlns:a="a" xmlns:pic="pic" xmlns:wps="wps" xmlns:v="v" xmlns:o="o""#

    private func package(_ body: String, styles: String = "", numbering: String = "", relations: String = "", files: [String: Data] = [:]) -> Data {
        var zip = Zip()
        zip.add("word/document.xml", Data("<w:document \(namespaces)><w:body>\(body)</w:body></w:document>".utf8))
        if !styles.isEmpty { zip.add("word/styles.xml", Data("<w:styles \(namespaces)>\(styles)</w:styles>".utf8)) }
        if !numbering.isEmpty { zip.add("word/numbering.xml", Data("<w:numbering \(namespaces)>\(numbering)</w:numbering>".utf8)) }
        if !relations.isEmpty { zip.add("word/_rels/document.xml.rels", Data("<Relationships>\(relations)</Relationships>".utf8)) }
        for (name, data) in files { zip.add(name, data) }
        return zip.data
    }

    private func read(_ data: Data) throws -> (document: Document, notes: [String]) {
        var map = WordMap()
        map.fonts = ["Songti SC": "宋体", "Heiti SC": "黑体"]
        return try Document.docx(data, name: "测", styles: ParagraphStyleTable(), map: map)
    }
    private func lines(_ body: String) throws -> [String] { try read(package(body)).document.paragraphs.map { markup.source(of: $0.content) } }
    private func p(_ runs: String, _ properties: String = "") -> String { "<w:p>\(properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>")\(runs)</w:p>" }
    private func r(_ text: String, _ look: String = "") -> String { "<w:r>\(look.isEmpty ? "" : "<w:rPr>\(look)</w:rPr>")<w:t xml:space=\"preserve\">\(text)</w:t></w:r>" }

    /// 导出再读回，公式不变
    func testFormulasSurviveWord() throws {
        let formulas = [#"\frac{1}{2}+\sqrt[3]{x+1}+\sqrt{2}"#, #"x^{2}+y^{2}_{1}+f'(x)"#, #"\sum_{i=1}^{n}{(x_{i}-\overline{x})^{2}}+1"#, #"\int_{0}^{1}{x\, \mathrm{d}x}"#, #"\lim_{x\to 0}\frac{\sin x}{x}"#,
                        #"\begin{cases}x^{2}, & x>0 \\ 0, & x\le 0\end{cases}"#, #"\begin{aligned}a & =b+c \\  & =d\end{aligned}"#, #"\left( \begin{matrix}1 & 2 \\ 3 & 4\end{matrix}\right) "#, #"\overrightarrow{AB}+\hat{y}+\underline{x}"#,
                        #"\overbrace{a+b}^{n}+\underbrace{b}_{2}"#, #"\left[ 0,1\right) +\left| x\right| "#, #"\mathbf{a}+\boldsymbol{b}+\mathrm{e}"#, #"\boxed{x=1}"#, #"\log _{2}8+\ln x"#]
        for formula in formulas {
            let content = markup.parse("$\(formula)$"), source = Document(name: "", paragraphs: [Paragraph(kind: .body, content: content, style: ParagraphStyle())], styles: ParagraphStyleTable())
            XCTAssertEqual(try read(source.docx().data).document.paragraphs.map { markup.source(of: $0.content) }, [markup.source(of: content)])
        }
    }

    func testTextAndLooks() throws {
        let look = #"<w:sz w:val="21"/><w:rFonts w:eastAsia="宋体"/>"#
        let body = p(r("正文文字很多很多很多", look) + r("红字", look + #"<w:color w:val="FF0000"/><w:b/>"#) + r("不加粗", look + #"<w:b w:val="0"/>"#) + r("藏起来", look + "<w:vanish/>") + r("大号黑体", #"<w:sz w:val="32"/><w:rFonts w:eastAsia="黑体"/>"#))
            + p(r("设", look) + r("x", look + "<w:i/>") + r("2", look + #"<w:vertAlign w:val="superscript"/>"#) + r("和 ", look) + r("apple", look + "<w:i/>") + "<w:del>" + r("删掉") + "</w:del><w:ins>" + r("新增", look) + "</w:ins>",
                #"<w:jc w:val="center"/><w:ind w:firstLineChars="200" w:firstLine="420"/><w:tabs><w:tab w:val="right" w:pos="5669"/></w:tabs>"#)
        let (document, notes) = try read(package(body))
        let first = document.paragraphs[0].content
        XCTAssertEqual(first.count, 4)
        XCTAssertEqual(first[0], .text("正文文字很多很多很多", .normal), "用得最多的样子就是正文，不留局部格式")
        XCTAssertEqual(first[1].run?.format.color, "#FF0000")
        XCTAssertEqual(first[1].run?.format.bold, true)
        XCTAssertEqual(first[2], .text("不加粗", .normal))
        XCTAssertEqual(first[3].run?.format.size, 16)
        XCTAssertEqual(first[3].run?.format.cjkFont, "Heiti SC")
        let second = document.paragraphs[1]
        XCTAssertEqual(markup.source(of: second.content), #"设$x^{2}$和 \textit{apple}新增"#, "斜体的单个字母是数学里的量，单词不是")
        XCTAssertEqual(second.style.align, .center)
        XCTAssertEqual(second.style.firstLineIndent, 2)
        XCTAssertEqual(second.style.tabs, [TabStop(100, .right)])
        XCTAssertEqual(notes, ["修订中删除的内容没有读入"])
    }

    func testNumberingBreaksAndBlanks() throws {
        let numbering = #"<w:abstractNum w:abstractNumId="7"><w:lvl w:ilvl="0"><w:start w:val="3"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1．"/></w:lvl><w:lvl w:ilvl="1"><w:numFmt w:val="upperLetter"/><w:lvlText w:val="%1.%2"/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="7"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="7"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="1"/></w:lvlOverride></w:num>"#
        func list(_ id: Int, _ level: Int = 0) -> String { #"<w:numPr><w:ilvl w:val="\#(level)"/><w:numId w:val="\#(id)"/></w:numPr>"# }
        let body = p(r("甲"), list(1)) + p(r("乙"), list(1, 1)) + p(r("丙"), list(1)) + p(r("丁"), list(2)) + p(r("戊") + #"<w:r><w:br w:type="page"/></w:r>"# + r("己") + "<w:r><w:br/></w:r>" + r("庚"))
            + p(r("填") + r("      ", #"<w:u w:val="single"/>"#) + r("空"))
        let paragraphs = try read(package(body, numbering: numbering)).document.paragraphs
        XCTAssertEqual(paragraphs.map { markup.source(of: $0.content).replacingOccurrences(of: " ", with: "") }, ["3．甲", "3.A乙", "4．丙", "1．丁", "戊", #"己\br庚"#, #"填\blank{3}空"#])
        XCTAssertEqual(paragraphs.map(\.startsPage), [false, false, false, false, false, true, false])
    }

    /// 换栏：和文字在一段里的从那里断开，单独占一段的记在后面那段上（本软件导出时这样写）
    func testColumnBreaks() throws {
        let mark = #"<w:r><w:br w:type="column"/></w:r>"#
        let paragraphs = try read(package(p(r("甲") + mark + r("乙")) + p(mark) + p(r("丙")) + p(r("丁")))).document.paragraphs
        XCTAssertEqual(paragraphs.map(\.plainText), ["甲", "乙", "丙", "丁"])
        XCTAssertEqual(paragraphs.map(\.startsColumn), [false, true, true, false])
        XCTAssertFalse(paragraphs.contains(where: \.startsPage))
    }

    /// EQ 域、目录、页码以外的域只取结果
    func testFields() throws {
        func field(_ code: String, _ result: String) -> String {
            #"<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve">\#(code)</w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r>\#(r(result))<w:r><w:fldChar w:fldCharType="end"/></w:r>"#
        }
        XCTAssertEqual(try lines(p(r("值") + field(#"eq \f(1,\r(3))"#, "旧") + field(" HYPERLINK x ", "链接"))), [#"值$\frac{1}{\sqrt{3}}$链接"#])
        for (code, expected) in [(#"eq \r(3,x+1)"#, #"$\sqrt[3]{x+1}$"#), (#"eq a\o\al(2,n)"#, "$a^{2}_{n}$"), (#"eq \o(AB,\s\up6(→))"#, #"$\overrightarrow{AB}$"#), (#"eq \x\to(x)"#, #"$\overline{x}$"#), (#"eq x－1＝0"#, "$x-1=0$"),
                                 (#"eq \b\lc\{\rc\ (\a\vs4\al\co1(x=1,y=2))"#, #"$\begin{cases}x=1 \\ y=2\end{cases}$"#), (#"eq \b\bc\[(\f(1,2))"#, #"$\left[ \frac{1}{2}\right] $"#), (#"eq f(x)=\f(f(1),2)"#, #"$f(x)=\frac{f(1)}{2}$"#)] {
            XCTAssertEqual(try lines(p(field(code, ""))), [expected], code)
        }
    }

    /// EQ 域里只用格式写的平方和下标；公式里套的域只留结果
    func testScriptsInsideFields() throws {
        func code(_ text: String, _ align: String = "") -> String { "<w:r>\(align.isEmpty ? "" : "<w:rPr><w:vertAlign w:val=\"\(align)\"/></w:rPr>")<w:instrText xml:space=\"preserve\">\(text)</w:instrText></w:r>" }
        func mark(_ type: String) -> String { "<w:fldChar w:fldCharType=\"\(type)\"/>" }
        let begin = "<w:r>\(mark("begin"))</w:r>", end = "<w:r>\(mark("end"))</w:r>"
        XCTAssertEqual(try lines(p(begin + code("eq \\f(x") + code("2", "superscript") + code(",a") + code("2)", "superscript") + end)), [#"$\frac{x^{2}}{a^{2}}$"#])
        XCTAssertEqual(try lines(p(begin + code("eq x\\o\\al(") + code("2,", "superscript") + code("1", "subscript") + code(")") + end)), ["$x^{2}_{1}$"])
        XCTAssertEqual(try lines(p(begin + code("eq x\\s\\up6(") + code("2", "superscript") + code(")") + end)), ["$x^{2}$"])
        let nested = "<m:r>\(mark("begin"))</m:r><m:r><m:t> = 1 \\* GB3 </m:t></m:r><m:r>\(mark("separate"))</m:r><m:r><m:t>①</m:t></m:r><m:r>\(mark("end"))</m:r>"
        XCTAssertEqual(try lines(p("<m:oMath><m:r><m:t>x=1</m:t></m:r>\(nested)<m:r><m:t>+y</m:t></m:r></m:oMath>")).map { $0.replacingOccurrences(of: "$", with: "").filter { $0 != " " } }, ["x=1①+y"])
    }

    func testTableAndTextBox() throws {
        func cell(_ text: String, _ property: String = "") -> String { "<w:tc><w:tcPr>\(property)</w:tcPr>\(p(r(text)))</w:tc>" }
        let table = #"<w:tbl><w:tblPr><w:tblBorders><w:top w:val="single"/><w:left w:val="single"/><w:insideH w:val="single"/></w:tblBorders></w:tblPr><w:tblGrid><w:gridCol w:w="1000"/><w:gridCol w:w="2000"/><w:gridCol w:w="1000"/></w:tblGrid>"#
            + "<w:tr>" + cell("高", #"<w:vMerge w:val="restart"/>"#) + cell("宽", #"<w:gridSpan w:val="2"/><w:shd w:fill="DDEEFF"/>"#) + "</w:tr><w:tr>" + cell("", "<w:vMerge/>") + cell("一") + cell("二") + "</w:tr></w:tbl>"
        let box = "<w:r><mc:AlternateContent><mc:Choice><w:drawing><wp:inline><a:graphic><wps:txbx><w:txbxContent>\(p(r("框里")))</w:txbxContent></wps:txbx></a:graphic></wp:inline></w:drawing></mc:Choice><mc:Fallback>\(r("旧"))</mc:Fallback></mc:AlternateContent></w:r>"
        let (document, _) = try read(package(p(r("前") + box) + table))
        XCTAssertEqual(document.paragraphs.prefix(2).map(\.plainText), ["前", "框里"])
        XCTAssertEqual(document.paragraphs[1].kind, .special)
        guard case .table(let read)? = document.paragraphs[2].content.first else { return XCTFail("没有表格") }
        XCTAssertEqual(read.widths, [50, 100, 50])
        XCTAssertEqual(read.cells.map { [$0.column, $0.row, $0.columnEnd, $0.rowEnd] }, [[0, 0, 1, 2], [1, 0, 3, 1], [1, 1, 2, 2], [2, 1, 3, 2]])
        XCTAssertEqual(read.cells[1].fill, "#DDEEFF")
        XCTAssertEqual(read.cells[0].borders, [true, true, false, true])
        XCTAssertEqual(read.cells[1].borders, [false, true, false, true])
    }

    /// 图片照尺寸放，读不了的留空框并提示
    func testPictures() throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        func drawing(_ id: String, _ place: String = "inline", _ more: String = "") -> String {
            #"<w:r><w:drawing><wp:\#(place)>\#(more)<wp:extent cx="1270000" cy="635000"/><a:graphic><pic:pic><a:blip r:embed="\#(id)"/></pic:pic></a:graphic></wp:\#(place)></w:drawing></w:r>"#
        }
        let relations = #"<Relationship Id="a" Target="media/1.png"/><Relationship Id="b" Target="media/2.emf"/>"#
        let body = p(r("图") + drawing("a")) + p(drawing("b")) + p(r("旁边") + drawing("a", "anchor", #"<wp:positionH><wp:align>right</wp:align></wp:positionH><wp:wrapSquare/>"#))
        let (document, notes) = try read(package(body, relations: relations, files: ["word/media/1.png": png, "word/media/2.emf": Data([1, 2, 3])]))
        XCTAssertEqual(notes, ["EMF 格式的图片不能显示，留了空框"])
        XCTAssertEqual(document.pictures.count, 1, "同一张图只存一份")
        guard case .figure(let name)? = document.paragraphs[0].content.last, let figure = document.figures[name] else { return XCTFail("没有图") }
        XCTAssertEqual([figure.width, figure.height], [100, 50])
        XCTAssertEqual(document.pictures[figure.pictures![0].name], png)
        XCTAssertNotNil(document.paragraphs[2].figure, "靠右绕排的图放在段落右侧")
    }

    // MARK: MathType

    /// 第 5 版的一行公式，body 为各条记录
    private func mtef(_ body: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [5, 1, 0, 6, 9]
        out += Array("DSMT6".utf8)
        out += [0, 0, 10, 1, 0]
        return out + body + [0, 0]
    }
    private func char(_ c: Character, _ face: Int = 3) -> [UInt8] {
        let v = c.unicodeScalars.first!.value, low = UInt8(v & 255), high = UInt8(v >> 8)
        return [2, 0, UInt8(128 + face), low, high]
    }
    private func line(_ body: [UInt8]) -> [UInt8] { [1, 0] + body + [0] }
    private func template(_ kind: UInt8, _ variation: UInt8 = 0, _ slots: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = [3, 0, kind, variation, 0]
        slots.forEach { out += $0 }
        return out + [0]
    }
    private let none: [UInt8] = [1, 1]
    private func formula(_ body: [UInt8]) -> String? { MathType.formula(mtef: mtef(body)).map { markup.source(of: $0.content) } }

    func testMathType() {
        let x = line(char("x")), two = line(char("2", 8))
        XCTAssertEqual(formula(template(11, 0, [x, two])), #"$\frac{x}{2}$"#)
        XCTAssertEqual(formula(char("x") + template(29, 0, [two, x])), "$x^{x}_{2}$")
        XCTAssertEqual(formula(char("x") + template(28, 0, [none, two])), "$x^{2}$")
        XCTAssertEqual(formula(template(10, 1, [x, two])), #"$\sqrt[2]{x}$"#)
        XCTAssertEqual(formula("sin".flatMap { char($0, 2) } + char("α", 4)), #"$\sin \alpha $"#)
        let below: [UInt8] = line(char("i") + char("=", 6) + char("1", 8)), sum: [UInt8] = template(16, 0x70, [x, below, line(char("n")), char("∑", 22)])
        XCTAssertEqual(formula(char("x") + sum), #"$x\sum_{i=1}^{n} x$"#)
        let head: [UInt8] = [4, 0, 1, 1], end: [UInt8] = [0], pile: [UInt8] = head + x + two + end
        XCTAssertEqual(formula(template(2, 1, [line(pile), char("{", 22)])), #"$\begin{cases}x \\ 2\end{cases}$"#)
        let shape: [UInt8] = [5, 0, 1, 1, 1, 2, 2, 0, 0], cells: [UInt8] = x + two + two + x, matrix: [UInt8] = shape + cells + end
        XCTAssertEqual(formula(template(1, 3, [line(matrix), char("(", 22), char(")", 22)])), #"$\left( \begin{matrix}x & 2 \\ 2 & x\end{matrix}\right) $"#)
        XCTAssertEqual(formula(template(31, 2, [line(char("A") + char("B"))])), #"$\overrightarrow{AB}$"#)
        let ruler: [UInt8] = [1, 2, 1, 0, 0x30, 0x18], ruled: [UInt8] = ruler + char("x") + end
        XCTAssertEqual(formula(ruled), "$x$", "带标尺的行")
        XCTAssertEqual(MathType.formula(mtef: mtef(template(99, 0, [x])))?.problems, ["少见的公式结构"])
        XCTAssertNil(MathType.formula(mtef: Array(mtef(template(11, 0, [x, two])).prefix(20))), "数据不全时不猜")
        // 第 3 版：选项在类型的高 4 位
        let old: [UInt8] = [3, 1, 1, 3, 0, 10, 1, 3, 14, 0, 0, 1, 0x12, 0x83, 0x78, 0, 0, 1, 2, 0x88, 0x32, 0, 0, 0, 0, 0]
        XCTAssertEqual(MathType.formula(mtef: old).map { markup.source(of: $0.content) }, #"$\frac{x}{2}$"#)
    }

    /// 嵌入对象是复合文件，公式藏在里面的小数据流里
    func testMathTypeObject() throws {
        let lead: [UInt8] = [28, 0] + [UInt8](repeating: 0, count: 26), stream: [UInt8] = lead + mtef(template(11, 0, [line(char("x")), line(char("2", 8))]))
        func u32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * $0) & 255) } }
        func pad(_ b: [UInt8], _ n: Int = 512, _ fill: UInt8 = 0) -> [UInt8] { b + [UInt8](repeating: fill, count: n - b.count) }
        func entry(_ name: String, _ type: UInt8, _ start: UInt32, _ size: Int) -> [UInt8] {
            let letters = name.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }
            var out = pad(pad(letters, 64) + [UInt8(letters.count + 2), 0, type], 116)
            out += u32(start)
            out += u32(UInt32(size))
            return pad(out, 128)
        }
        var head: [UInt8] = pad([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1], 24)
        head += pad([0x3e, 0, 3, 0, 0xfe, 0xff, 9, 0, 6, 0], 20)
        for v: UInt32 in [1, 1, 0, 4096, 2, 1, 0xfffffffe, 0, 0] { head += u32(v) }
        // 依次为扇区表、目录、小扇区表、小数据流
        var table: [UInt8] = []
        for v: UInt32 in [0xfffffffd, 0xfffffffe, 0xfffffffe, 0xfffffffe] { table += u32(v) }
        let directory = entry("Root Entry", 5, 3, 512) + entry("Equation Native", 2, 0, stream.count), small = u32(1) + u32(0xfffffffe)
        var sectors = pad(table, 512, 0xff)
        sectors += pad(directory)
        sectors += pad(small, 512, 0xff)
        sectors += pad(stream)
        let object = Data(pad(head, 512, 0xff) + sectors)
        XCTAssertGreaterThan(stream.count, 64, "跨两个小扇区")
        XCTAssertEqual(MathType.formula(object: object).map { markup.source(of: $0.content) }, #"$\frac{x}{2}$"#)

        let body = p(r("求") + #"<w:r><w:object><v:shape style="width:10pt;height:20pt"><v:imagedata r:id="i"/></v:shape><o:OLEObject ProgID="Equation.DSMT4" r:id="x"/></w:object></w:r>"#)
        let relations = #"<Relationship Id="x" Target="embeddings/1.bin"/><Relationship Id="i" Target="media/1.wmf"/>"#
        let good = try read(package(body, relations: relations, files: ["word/embeddings/1.bin": object]))
        XCTAssertEqual(good.document.paragraphs.map { markup.source(of: $0.content) }, [#"求$\frac{x}{2}$"#])
        XCTAssertEqual(good.notes, [])
        let bad = try read(package(body, relations: relations, files: ["word/embeddings/1.bin": Data([1, 2, 3])]))
        XCTAssertEqual(bad.document.figures.count, 1, "读不懂时留一个框，不悄悄丢掉")
        XCTAssertEqual(bad.notes.count, 2)
    }

    func testDamagedFiles() {
        let good = package(p(r("甲")))
        XCTAssertThrowsError(try read(Data("不是压缩包".utf8)))
        XCTAssertThrowsError(try read(Data(good.prefix(good.count / 2))))
        // 改坏任意一处都只能报错或照读，不能崩溃
        for at in stride(from: 0, to: good.count, by: 3) {
            var bytes = good
            bytes[at] ^= 0xff
            _ = try? read(bytes)
        }
        for n in 0..<40 { _ = MathType.formula(mtef: Array(mtef(template(11, 0, [line(char("x")), line(char("2"))])).prefix(n))) }
    }
}

// MARK: 分节和下划线

extension DocxImportTests {
    private func section(_ properties: String = "") -> String { "<w:sectPr>\(properties)</w:sectPr>" }

    func testSingleSectionStillUsesPage() throws {
        let settings = #"<w:pgSz w:w="16838" w:h="11906"/><w:pgMar w:left="1440" w:gutter="720"/><w:cols w:num="2" w:space="360"/><w:pgNumType w:start="7"/><w:titlePg/><w:headerReference w:type="default" r:id="h"/>"#
        let (d, notes) = try read(package(p(r("甲")) + p("") + section(settings), relations: #"<Relationship Id="h" Target="header.xml"/>"#,
                                          files: ["word/header.xml": Data("<w:hdr xmlns:w=\"w\">\(p(r("卷首")))</w:hdr>".utf8)]))
        var page = PageSetup()
        (page.name, page.width, page.height, page.left, page.gutter, page.columns, page.columnGap, page.header) = ("A4 横向", 297, 210, 25.4, 12.7, 2, 6.4, "卷首")
        XCTAssertEqual(d.page, page)
        XCTAssertTrue(d.sections.isEmpty)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["甲", ""])
        XCTAssertTrue(d.paragraphs.allSatisfy { $0.section == nil && !$0.startsPage })
        XCTAssertEqual(notes, [])
    }

    func testSectionLayoutAndNumbers() throws {
        let one = #"<w:pgSz w:w="11906" w:h="16838" w:orient="landscape"/><w:cols w:num="2" w:space="720" w:sep="true"/><w:pgNumType w:start="5" w:fmt="upperRoman"/>"#
        let two = #"<w:type w:val="evenPage"/><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:left="720" w:top="1440" w:right="360" w:bottom="1800" w:gutter="360"/><w:cols w:num="1" w:sep="0"/><w:pgNumType w:start="8" w:fmt="lowerLetter"/>"#
        let body = "<w:sdt><w:sdtContent>" + p(r("前") + #"<w:r><w:br w:type="page"/></w:r>"# + r("后"), section(one)) + "</w:sdtContent></w:sdt>" + p(r("新节")) + section(two)
        let (d, notes) = try read(package(body))
        XCTAssertEqual(d.page.name, "A4 横向")
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["前", "后", "新节"])
        XCTAssertEqual(d.sectionStarts, [0, 2])
        XCTAssertEqual(d.paragraphs.map(\.startsPage), [false, true, true])
        let a = try XCTUnwrap(d.section(at: 1)), b = try XCTUnwrap(d.section(at: 2))
        XCTAssertEqual(a.columns, 2)
        XCTAssertEqual(a.columnGap, 12.7)
        XCTAssertNotNil(a.divider)
        XCTAssertEqual(a.startNumber, 5)
        XCTAssertNil(a.number, "没有地方印页码时不凭空加一个")
        XCTAssertTrue(notes.contains { $0.contains("第 1 节") && $0.contains("页码格式") })
        XCTAssertEqual(b.columns, 1)
        XCTAssertNil(b.divider)
        XCTAssertEqual(b.startsOn, .even)
        XCTAssertEqual(b.startNumber, 8)
        XCTAssertEqual(b.margins, [19.1, 25.4, 6.4, 31.8])
        XCTAssertTrue(notes.contains { $0.contains("第 2 节") && $0.contains("方向") })
        XCTAssertTrue(notes.contains { $0.contains("第 2 节") && $0.contains("装订线") })
    }

    /// 一行带页码的页脚换成单独放的页码，数字格式才写得进 .wsd
    func testPageNumberFormat() throws {
        let footer = Data("<w:ftr xmlns:w=\"w\">\(p(r("第") + #"<w:fldSimple w:instr=" PAGE "/>"# + r("页")))</w:ftr>".utf8), ref = #"<w:footerReference w:type="default" r:id="f"/>"#
        let body = p(r("前言"), section(ref + #"<w:pgNumType w:fmt="upperRoman"/>"#)) + p(r("正文")) + section(#"<w:cols w:num="2" w:space="720" w:sep="1"/><w:pgNumType w:start="1"/>"#)
        let (d, notes) = try read(package(body, relations: #"<Relationship Id="f" Target="f.xml"/>"#, files: ["word/f.xml": footer]))
        XCTAssertEqual(notes, [])
        XCTAssertEqual(d.section(at: 0)?.number?.text, "第{页码}页")
        XCTAssertEqual(d.section(at: 0)?.number?.numerals, .roman)
        XCTAssertNil(d.section(at: 1)?.number)
        XCTAssertEqual(d.section(at: 1)?.footer.flatMap(PageSection.RunningText.init)?.text, "第{页码}页")

        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources/wsd.json")
        let map = try JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: url)), back = try Document.wsd(d.wsdData(map: map), name: "测", map: map)
        XCTAssertEqual(back.section(at: 0)?.number?.numerals, .roman)
        XCTAssertNil(back.section(at: 0)?.divider)
        XCTAssertEqual(back.section(at: 1)?.divider, d.section(at: 1)?.divider, "栏间的线")
        var plain = back
        plain.changeSection(at: 1) { $0.divider = nil }
        XCTAssertNil(try Document.wsd(plain.wsdData(map: map), name: "测", map: map).section(at: 1)?.divider)
    }

    func testEmptySectionsAndBreakTypes() throws {
        let unequal = section(#"<w:cols w:equalWidth="0"><w:col w:w="1000" w:space="720"/><w:col w:w="2000"/></w:cols>"#)
        let body = p("", section()) + p(r("正文")) + p("") + p("", unequal) + p("", section(#"<w:type w:val="nextColumn"/>"#)) + section(#"<w:type w:val="oddPage"/>"#)
        let (d, notes) = try read(package(body))
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["", "正文", "", "", ""])
        XCTAssertEqual(d.sectionStarts, [0, 1, 3, 4])
        XCTAssertEqual(d.section(at: 1)?.columns, 2)
        XCTAssertEqual(d.section(at: 1)?.columnGap, 12.7)
        XCTAssertEqual(d.section(at: 4)?.startsOn, .odd)
        XCTAssertTrue(notes.contains { $0.contains("第 2 节") && $0.contains("等宽") })
        XCTAssertTrue(notes.contains { $0.contains("第 3 节") && $0.contains("下一栏") })
    }

    /// 连续分节并成一节，不拆页，版面取文字多的那部分
    func testContinuousSectionsStayTogether() throws {
        let one = section(#"<w:cols w:num="1"/><w:pgNumType w:start="3"/>"#), two = #"<w:type w:val="continuous"/><w:cols w:num="2" w:space="720"/>"#
        let (paper, notes) = try read(package(p(r("期末试卷")) + p("", one) + p(r("一、选择题")) + p(r("下面这些题都排成两栏")) + section(two)))
        XCTAssertTrue(paper.sections.isEmpty)
        XCTAssertEqual(paper.page.columns, 2)
        XCTAssertEqual(paper.paragraphs.map(\.plainText), ["期末试卷", "一、选择题", "下面这些题都排成两栏"])
        XCTAssertFalse(paper.paragraphs.contains(where: \.startsPage))
        XCTAssertEqual(notes.filter { $0.contains("栏数") }.count, 1)

        let (d, _) = try read(package(p(r("标题"), one) + p(r("正文正文正文"), section(two)) + p(r("附页")) + section(#"<w:cols w:num="1"/>"#)))
        XCTAssertEqual(d.sectionStarts, [0, 2])
        XCTAssertEqual(d.paragraphs.map(\.startsPage), [false, false, true])
        XCTAssertEqual(d.section(at: 0)?.columns, 2)
        XCTAssertEqual(d.section(at: 0)?.startNumber, 3)
        XCTAssertEqual(d.section(at: 2)?.columns, 1)

        let wide = section(#"<w:type w:val="continuous"/><w:pgSz w:w="16838" w:h="11906"/>"#)
        XCTAssertEqual(try read(package(p(r("甲"), section(#"<w:pgSz w:w="11906" w:h="16838"/>"#)) + p(r("乙")) + wide)).document.sectionStarts, [0, 1], "纸张不同时 Word 也换页")
    }

    func testTableAtSectionEnd() throws {
        let table = "<w:tbl><w:tr><w:tc>" + p(r("格"), section()) + "</w:tc></w:tr></w:tbl>"
        let body = table + p("", section()) + p(r("下一节")) + table + section()
        let d = try read(package(body)).document
        for doc in [d, try read(d.docx().data).document] {
            XCTAssertEqual(doc.sectionStarts, [0, 1])
            XCTAssertEqual(doc.paragraphs.map(\.plainText), ["格", "下一节", "格"])
        }
    }

    func testHeaderFooterInheritance() throws {
        let refs = #"<w:headerReference w:type="default" r:id="a"/><w:headerReference w:type="first" r:id="b"/><w:headerReference w:type="even" r:id="c"/><w:footerReference w:type="default" r:id="d"/>"#
        let change = #"<w:headerReference w:type="default" r:id="e"/><w:titlePg/>"#
        let body = p(r("甲"), section(refs)) + p(r("乙"), section(change)) + p(r("丙"), section(#"<w:titlePg w:val="off"/>"#)) + p(r("丁")) + section("<w:titlePg/>")
        let rels = ["a", "b", "c", "d", "e"].map { #"<Relationship Id="\#($0)" Target="\#($0).xml"/>"# }.joined()
        var files: [String: Data] = [:]
        for (id, text) in ["a": "普通", "b": "首页", "c": "偶数", "d": "第", "e": "新页眉"] {
            let tag = id == "d" ? "w:ftr" : "w:hdr", field = id == "d" ? #"<w:fldSimple w:instr=" PAGE "/>"# : ""
            files["word/\(id).xml"] = Data("<\(tag) xmlns:w=\"w\">\(p(r(text) + field))</\(tag)>".utf8)
        }
        for even in [false, true] {
            files["word/settings.xml"] = Data(#"<w:settings xmlns:w="w"><w:evenAndOddHeaders w:val="\#(even)"/><w:mirrorMargins/></w:settings>"#.utf8)
            let (d, notes) = try read(package(body, relations: rels, files: files))
            XCTAssertEqual(notes, [])
            for i in 0..<4 {
                let s = try XCTUnwrap(d.section(at: i))
                XCTAssertEqual(s.isMirrored, true)
                let h = try XCTUnwrap(s.header.flatMap(PageSection.RunningText.init))
                XCTAssertEqual(h.text, i == 0 ? "普通" : "新页眉")
                XCTAssertEqual(h.first, i % 2 == 0 ? nil : "首页")
                XCTAssertEqual(h.even, even ? "偶数" : nil)
                let f = try XCTUnwrap(s.footer.flatMap(PageSection.RunningText.init))
                XCTAssertEqual(f.text, "第{页码}")
                XCTAssertEqual(f.first, i % 2 == 0 ? nil : "")
                XCTAssertEqual(f.even, even ? "" : nil)
            }
        }
    }

    func testSectionRoundTrip() throws {
        var source = try read(package(p(r("开头")) + p(r("正文")) + p(r("结尾")))).document
        source.page.gutter = 5
        source.page.footer = "第 {页码} 页，共 {总页数} 页"
        let header = PageSection.RunningText("单页", first: "", even: "双页", side: .outer, hasRule: true)
        source.changeSection(at: 0) { $0.header = header.running(isHeader: true) }
        source.breakSection(at: 1)
        source.changeSection(at: 1) {
            $0.margins = [35, 25, 15, 25]
            ($0.columns, $0.columnGap, $0.startsOn, $0.startNumber) = (2, 8, .odd, 7)
            $0.divider = .init(width: 0, kind: 0, color: "#000000")
            $0.number = .init(text: "- {页码} -", side: .outer, hidesFirst: true, gap: 12, inset: 3, size: 12, numerals: .smallRoman)
        }
        let (d, notes) = try read(source.docx().data)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["开头", "正文", "结尾"])
        XCTAssertEqual(d.sectionStarts, [0, 1])
        XCTAssertEqual(d.page.gutter, 5)
        let a = try XCTUnwrap(d.section(at: 0)), b = try XCTUnwrap(d.section(at: 2))
        XCTAssertEqual(a.header.flatMap(PageSection.RunningText.init), header)
        XCTAssertEqual(b.header.flatMap(PageSection.RunningText.init)?.even, "双页")
        XCTAssertEqual(b.footer.flatMap(PageSection.RunningText.init)?.text, source.page.footer)
        XCTAssertEqual(b.margins, [35, 25, 15, 25])
        XCTAssertEqual(b.columns, 2)
        XCTAssertEqual(b.columnGap, 8)
        XCTAssertNotNil(b.divider)
        XCTAssertEqual(b.startsOn, .odd)
        XCTAssertEqual(b.startNumber, 7)
        XCTAssertEqual(b.number, source.section(at: 1)?.number)
        XCTAssertEqual(notes, [])
    }

    func testAllUnderlines() throws {
        let names = ["single", "double", "thick", "dotted", "dottedHeavy", "dash", "dashedHeavy", "dashLong", "dashLongHeavy",
                     "dotDash", "dashDotHeavy", "dotDotDash", "dashDotDotHeavy", "wave", "wavyHeavy", "wavyDouble", "words", "none"]
        let body = names.map { p(r("字", #"<w:u w:val="\#($0)" w:color="aB01cd"/>"#)) }.joined()
        let d = try read(package(body)).document
        for doc in [d, try read(d.docx().data).document] {
            XCTAssertEqual(doc.paragraphs.count, names.count)
            for (i, paragraph) in doc.paragraphs.enumerated() {
                let f = try XCTUnwrap(paragraph.content.first?.run?.format)
                XCTAssertEqual(f.underline, i == 17 ? nil : true)
                XCTAssertEqual(f.underlineStyle, (1...15).contains(i) ? UInt8(i) : nil)
                XCTAssertEqual(f.underlineColor, i == 17 ? nil : "#AB01CD")
            }
        }
    }

    func testUnderlineInheritanceAndBlanks() throws {
        let styles = #"<w:docDefaults><w:rPrDefault><w:rPr><w:u w:val="thick"/></w:rPr></w:rPrDefault></w:docDefaults><w:style w:styleId="a"><w:rPr><w:u w:val="wave" w:color="112233"/></w:rPr></w:style><w:style w:styleId="b"><w:basedOn w:val="a"/></w:style><w:style w:styleId="c"><w:basedOn w:val="b"/><w:rPr><w:u w:val="none"/></w:rPr></w:style>"#
        let base = #"<w:rStyle w:val="b"/>"#, none = #"<w:u w:val="none"/>"#
        let body = p(r("甲")) + p(r("乙") + r("丙", none) + r("　　"), #"<w:pStyle w:val="b"/>"#) + p(r("丁", base) + r("戊", #"<w:rStyle w:val="c"/>"#) + r("己", base + #"<w:u w:val="double" w:color="auto"/>"#) + "<w:r><w:rPr>\(base)</w:rPr><w:tab/></w:r>")
        let ps = try read(package(body, styles: styles)).document.paragraphs
        XCTAssertEqual(ps[0].content.first?.run?.format.underlineStyle, 2)
        for row in ps.dropFirst() {
            XCTAssertEqual(row.content.first?.run?.format.underlineStyle, 13)
            XCTAssertEqual(row.content.first?.run?.format.underlineColor, "#112233")
            XCTAssertEqual(row.content.dropFirst().first?.run?.format, TextFormat())
        }
        XCTAssertEqual(ps[1].content.last, .blank(2))
        XCTAssertEqual(ps[2].content.dropLast().last?.run?.format.underlineStyle, 1)
        XCTAssertNil(ps[2].content.dropLast().last?.run?.format.underlineColor)
        XCTAssertEqual(ps[2].content.last, .blank(4))
    }

    func testFirstOnlyPageNumber() throws {
        let first = section(#"<w:footerReference w:type="first" r:id="f"/><w:titlePg/>"#)
        let field = #"<w:fldSimple w:instr="PAGE"/>"#, frame = #"<w:framePr w:vAnchor="margin" w:x="0" w:y="100" w:w="200"/>"#
        let footer = Data("<w:ftr xmlns:w=\"w\">\(p(field, frame))</w:ftr>".utf8)
        let (d, notes) = try read(package(p(r("甲"), first) + p(r("乙")) + section(), relations: #"<Relationship Id="f" Target="footer.xml"/>"#, files: ["word/footer.xml": footer]))
        XCTAssertEqual(d.section(at: 0)?.footer?.first?.cells.first?.paragraphs.first?.plainText, "{页码}")
        XCTAssertNil(d.section(at: 1)?.footer?.first)
        XCTAssertTrue(notes.contains { $0.contains("第 1 节") && $0.contains("页脚") })
    }

    func testDamagedSections() throws {
        let invalid = #"<w:pgSz w:w="1e999" w:h="NaN"/><w:pgMar w:left="9223372036854775807" w:right="-500" w:gutter="inf"/><w:pgNumType w:start="9223372036854775807" w:fmt="upperRoman"/><w:cols w:num="9223372036854775807" w:space="1e308"/><w:headerReference w:type="default" r:id="bad"/>"#
        let grid = #"<w:tbl><w:tr><w:trPr><w:gridBefore w:val="9223372036854775807"/></w:trPr><w:tc><w:tcPr><w:gridSpan w:val="9223372036854775807"/></w:tcPr>"# + p(r("表")) + "</w:tc></w:tr></w:tbl>"
        let text = p(r("后", #"<w:u w:val="未知" w:color="GGGGGG"/>"#), #"<w:outlineLvl w:val="-1"/>"#)
        let body = p(r("前"), section(invalid)) + grid + text + section(#"<w:pgNumType w:start="-999" w:fmt="未知"/><w:cols w:num="-1"/>"#)
        let data = package(body, relations: #"<Relationship Id="bad" Target="header.xml"/>"#, files: ["word/header.xml": Data("<w:hdr xmlns:w=\"w\"><w:p>".utf8)])
        let (d, notes) = try read(data)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["前", "表", "后"])
        XCTAssertTrue(d.page.width.isFinite && d.page.textWidth > 0 && d.page.columnGap.isFinite)
        XCTAssertEqual(d.page.columns, 4)
        XCTAssertNil(d.section(at: 0)?.startNumber)
        XCTAssertEqual(d.section(at: 1)?.columns, 1)
        XCTAssertNil(d.paragraphs.last?.content.first?.run?.format.underlineColor)
        XCTAssertTrue(notes.contains { $0.contains("第 1 节") && $0.contains("页眉") })
        XCTAssertTrue(notes.contains { $0.contains("第 2 节") && $0.contains("页码格式") })
        XCTAssertThrowsError(try read(data.dropLast(10)))
        XCTAssertThrowsError(try read(package("<w:p><w:pPr><w:sectPr>")))
    }
}
