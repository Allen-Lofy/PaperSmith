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
