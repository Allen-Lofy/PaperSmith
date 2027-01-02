import CoreBase
import HostMac
import XCTest
import ImageIO
@testable import EduLayout
@testable import EduCore

/// Word 导出里靠排版引擎量的部分。
final class WordExportTests: CoreTestCase {
    private func options(_ texts: [String]) -> Paragraph {
        Paragraph(kind: .options, content: texts.flatMap { [Inline.option, .text($0, .normal)] }, style: ParagraphStyle())
    }

    private func parts(_ d: Document) -> String {
        // 未压缩的内容才能直接找，所以只看文件名
        String(decoding: LayoutEngine().docx(d).data, as: UTF8.self)
    }

    func testPictures() {
        var d = Document(name: "测", paragraphs: [Paragraph(kind: .body, content: [.figure("图")], style: ParagraphStyle())], styles: ParagraphStyleTable())
        XCTAssertFalse(parts(d).contains("word/media/image1.png"))
        XCTAssertFalse(LayoutEngine().docx(d).notes.isEmpty, "找不到的图要说明")
        d.figures["图"] = Figure(width: 40, height: 30)
        XCTAssertTrue(parts(d).contains("word/media/image1.png"))
        XCTAssertTrue(LayoutEngine().docx(d).notes.isEmpty)
    }

    /// 旁边有图、排成两列的选项，Word 里也排两列；空选项不出错
    func testNarrowedOptions() throws {
        func rows(_ d: Document) throws -> Int { String(decoding: try XCTUnwrap(Unzip(LayoutEngine().docx(d).data).file("word/document.xml")), as: UTF8.self).components(separatedBy: "<w:p>").count - 1 }
        var d = Document(name: "测", paragraphs: [Paragraph(kind: .body, content: [.text("题干", .normal)], style: ParagraphStyle()), options(["(2,4)", "(-2,-4)", "(2,-4)", "(-4,-2)"])], styles: ParagraphStyleTable())
        XCTAssertEqual(try rows(d), 2)
        d.paragraphs[0].content.insert(.figure("图"), at: 0)
        let counts = try stride(from: 200.0, through: 340, by: 20).map { width -> Int in
            var f = Figure(width: width, height: 90)
            (f.offset, f.side, f.wraps) = ([-width, 0], .right, true)
            d.figures["图"] = f
            return try rows(d)
        }
        XCTAssertTrue(counts.contains(3), "\(counts)")
        d.paragraphs[1].content = [.option]
        XCTAssertNoThrow(try rows(d))
        d.paragraphs[1].content = []
        XCTAssertNoThrow(try rows(d))
    }

    /// 题号标签：图形垫在文字后面，编号还是自动编号，位置和本软件一样；几道题共用一张图
    func testLabels() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources/ornaments.json")
        let ornament = try XCTUnwrap(JSONDecoder().decode([Ornament].self, from: Data(contentsOf: url)).first)
        var d = Document(name: "测", styles: ParagraphStyleTable())
        d.paragraphs = (0..<3).map { _ in
            var p = Paragraph(kind: .questionTitle, content: [.text("题目", .normal)], style: ParagraphStyle())
            (p.item, p.question) = (.number, QuestionRef(category: .one))
            p.style.setOrnament(ornament)
            return p
        }
        let engine = LayoutEngine(), made = engine.docx(d)
        XCTAssertEqual(made.notes, [])
        let files = try Unzip(made.data), xml = String(decoding: try XCTUnwrap(files.file("word/document.xml")), as: UTF8.self), numbering = String(decoding: try XCTUnwrap(files.file("word/numbering.xml")), as: UTF8.self)
        XCTAssertEqual(xml.components(separatedBy: "behindDoc=\"1\"").count - 1, 3)
        XCTAssertNotNil(try files.file("word/media/image1.png"))
        XCTAssertNil(try files.file("word/media/image2.png"))
        XCTAssertEqual(xml.components(separatedBy: "<w:numPr>").count - 1, 3)
        XCTAssertTrue(numbering.contains("<w:suff w:val=\"tab\"/>"))
        // 这种标签不显示编号后面的点
        XCTAssertTrue(numbering.contains("<w:lvlText w:val=\"%1\"/>"))
        // 段前算在上一段里，第一行有高公式时图跟着往下
        let drops = { (xml: String) in xml.components(separatedBy: "relativeFrom=\"line\"><wp:posOffset>").dropFirst().compactMap { Double($0.prefix { $0 != "<" }) } }
        XCTAssertEqual(drops(xml)[1], drops(xml)[2])
        var tall = d
        tall.paragraphs[2].content.append(.fraction([.text("1", .math)], [.text("2", .math)]))
        let moved = drops(String(decoding: try XCTUnwrap(Unzip(engine.docx(tall).data).file("word/document.xml")), as: UTF8.self))
        XCTAssertEqual(moved[1], drops(xml)[1])
        XCTAssertGreaterThan(moved[2], moved[1])
        // 文字从标签右边开始
        let line = try XCTUnwrap(engine.layout(d).firstLine(of: 0)).line, start = Double((line.spots.map(\.x).min() ?? 0) - line.origin) * 20
        let stops = xml.components(separatedBy: "w:pos=\"").dropFirst().compactMap { Double($0.prefix { $0 != "\"" }) }
        XCTAssertEqual(stops.first ?? 0, start, accuracy: 10)
    }

    /// 无 placeable 头的 WMF，左上角红色。检查跨文档同名换图和两条输出路径。
    func testMetafileOutput() throws {
        func image(_ color: UInt16) -> Data {
            let body: [UInt16] = [5,0,0x20c,100,100, 7,0,0x2fc,0,color,0,0, 4,0,0x12d,0, 7,0,0x41b,45,45,5,5, 3,0,0]
            let header: [UInt16] = [1,9,0x300,UInt16(body.count + 9),0,1,7,0,0]
            return Data((header + body).flatMap { [UInt8($0 & 255),UInt8($0 >> 8)] })
        }
        let engine = LayoutEngine()
        var d = Document(name: "图", paragraphs: [Paragraph(kind: .body, content: [.figure("图")], style: ParagraphStyle())], styles: ParagraphStyleTable())
        var f = Figure(width: 100, height: 100)
        f.pictures = [.init(name: "原图", frame: [0,0,100,100])]
        d.figures["图"] = f
        d.pictures["原图"] = image(255)
        func vector() -> Metafile? {
            for op in engine.layout(d).pages[0].lines.flatMap(\.ops) {
                if case .pdf(let result, _, _) = op { return result }
            }
            return nil
        }
        let first = try XCTUnwrap(vector())
        XCTAssertFalse(first.commands.contains { if case .image = $0 { true } else { false } })
        let output = engine.docx(d)
        let png = try XCTUnwrap(Unzip(output.data).file("word/media/image1.png"))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let bitmap = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertGreaterThan(bitmap.width, 400)
        let c = try XCTUnwrap(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(bitmap, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        let bytes = Data(bytes: c.data!, count: 40000)
        XCTAssertGreaterThan(bytes[20 * 400 + 20 * 4], 220)
        XCTAssertEqual(bytes[80 * 400 + 20 * 4 + 3], 0)
        d.pictures["原图"] = image(0xff00)
        XCTAssertFalse(try XCTUnwrap(vector()) === first)
    }

    /// 导出时问到的列数和正文排版一致
    func testOptions() {
        let engine = LayoutEngine(), long = String(repeating: "很长的选项", count: 6)
        XCTAssertEqual(engine.optionColumns(options(["1", "2", "3", "4"]), room: 450), 4)
        XCTAssertEqual(engine.optionColumns(options([long, long, long, long]), room: 450), 1)
    }
}
