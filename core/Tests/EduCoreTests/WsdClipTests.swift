import CoreBase
import XCTest
@testable import EduCore

/// 和 EduEditer 互相复制粘贴。样本是在它里面打开自造的文档、选中、复制得到的，末尾多出来的字节已去掉
final class WsdClipTests: CoreTestCase {
    private let map: WsdMap = {
        var map = WsdMap()
        map.fonts = ["宋体": .init(cjk: "Songti SC"), "Times New Roman": .init(latin: "Times New Roman"), "FS Math Type": .init(latin: "STIX Two Text"), "黑体": .init(cjk: "Heiti SC")]
        map.mathFonts = ["FS Math Type"]
        return map
    }()
    private func sample(_ text: String) throws -> Data { try XCTUnwrap(Data(base64Encoded: text.filter { !$0.isWhitespace })) }
    private func open(_ text: String) throws -> Document { try Document.wsdClip(sample(text), map: map) }
    private func tables(_ d: Document) -> [Table] { d.paragraphs.flatMap(\.content).compactMap { if case .table(let t) = $0 { t } else { nil } } }

    /// 一段正文、一道带分式的选择题和解析、一张表、一张图
    func testReads() throws {
        for text in [Self.lines, Self.pages] {
            let d = try open(text)
            XCTAssertEqual(d.paragraphs.map(\.kind), [.body, .questionTitle, .analysis, .body, .body, .body])
            XCTAssertEqual(d.paragraphs[0].plainText, "第一段正文")
            XCTAssertEqual(d.paragraphs[1].question?.category, .one)
            XCTAssertEqual(d.paragraphs[2].question?.id, d.paragraphs[1].question?.id)
            guard case .fraction(let top, let bottom, _) = d.paragraphs[1].content[1] else { return XCTFail("分式没有读成公式") }
            XCTAssertEqual([top, bottom].map { Paragraph(kind: .body, content: $0, style: ParagraphStyle()).plainText }, ["1", "x"])
            XCTAssertEqual(d.paragraphs[1].content.last, .choice("C"))
            XCTAssertEqual(tables(d).first?.cells.map { $0.paragraphs[0].plainText }, ["格0", "格1", "格2", "格3"])
            XCTAssertEqual(d.figures.count, 1)
            XCTAssertEqual(d.figures.values.first?.shapes.count, 1)
            XCTAssertTrue(d.sections.isEmpty && d.paragraphs.allSatisfy { $0.section == nil } && d.source == nil)
        }
    }

    func testReadsPart() throws {
        let d = try open(Self.part)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["段正文", "设1/x大"])
    }

    func testReadsCells() throws {
        let t = try XCTUnwrap(tables(open(Self.cells)).first)
        XCTAssertEqual(t.cells.map { [$0.column, $0.row, $0.columnEnd, $0.rowEnd] }, [[0, 0, 1, 1], [1, 0, 2, 1], [0, 1, 1, 2], [1, 1, 2, 2]])
        XCTAssertEqual(t.cells.map { $0.paragraphs[0].plainText }, ["格0", "格1", "格2", "格3"])
        for (a, b) in zip(t.widths + t.heights, [80.0, 80, 24, 24]) { XCTAssertEqual(a, b, accuracy: 0.05) }
    }

    /// 写出去再读回来不变；最后一段选没选到段尾记在它自己的字节里
    func testWrites() throws {
        for text in [Self.lines, Self.pages, Self.part, Self.cells] {
            let d = try open(text), whole = try d.wsdClip(map: map, isInline: false), part = try d.wsdClip(map: map, isInline: true)
            let back = try Document.wsdClip(whole, map: map)
            XCTAssertEqual(back.paragraphs.map(\.plainText), d.paragraphs.map(\.plainText))
            XCTAssertEqual(back.paragraphs.map(\.kind), d.paragraphs.map(\.kind))
            XCTAssertEqual(back.figures.count, d.figures.count)
            XCTAssertEqual(tables(back).map(\.cells.count), tables(d).map(\.cells.count))
            XCTAssertEqual(zip(whole, part).filter { $0 != $1 }.map { [$0, $1] }, [[1, 3]])
        }
    }

    /// 多出来的字节不影响；缺一截、认不得的都报错，不能崩
    func testDamaged() throws {
        for text in [Self.lines, Self.pages, Self.part, Self.cells] {
            let data = try sample(text), count = try open(text).paragraphs.count
            XCTAssertEqual(try Document.wsdClip(data + Data([1, 2, 3, 0, 0]), map: map).paragraphs.count, count)
            for size in 0..<data.count { XCTAssertThrowsError(try Document.wsdClip(Data(data.prefix(size)), map: map)) }
            for i in stride(from: 0, to: data.count, by: 3) {
                var bad = [UInt8](data)
                bad[i] ^= 0xff
                _ = try? Document.wsdClip(Data(bad), map: map)
            }
        }
    }

    private static let lines = """
        BTcIAAL1IwAA9SMAAAEAAQABAAYAAAAAAAAAAGQAAAAAAAAAZABkAAYAAwBiAQ0A//7/AotbU0///v8GUwBpAG0AUwB1AG4AhAD//v8MRgBTACAATQBhAHQAaAAgAFQAeQBwAGUA//7/AEEB//7/D1QAaQBtAGUA
        cwAgAE4AZQB3ACAAUgBvAG0AYQBuAP/+/wAFAAAAAAgNAIQAAQAACA0AQQECAAQIDQAaGhr/QQEDAAYMhAACAAYAGhoa/w0AQQEEAAYMhAAAAAQAGhoa/w0AQQEFAAQEQQEaGhr/DQABAAIAAgCdAAECAf8AAAEA
        AAAAAAABAAAAAAAAAQAAAAAAMAAAAMgAAQAAAAAAAAABAAAAAAAEAgMABAACAAAAAAAAAwAACAABAAQAAAoAAAAGAQD6AAAGAAAABAACAAUAAAAsewBOtWtja4dlBQACAAIAATIAlgAAAAAAAAQAAgAIAAAAvosI
        ACdZjk72lgz/CZAIAAYAAgARAAMAAAACAAABAAAAAwABAAAAMQABAAQAAAD//8gAAAABAAAAAwABAAAAeAABAAMAAAD//8gAJgAFAAAAHgAAAUMAAwABMgCWAAAAAAACAQAEAAIABAAAAOOJkGeHZVdbBAACAAQA
        ATIAlgAAAAAAAAQAAgABAAAABgBQAAQAAAACAAIAEAABAAAAAgACAAAAPGgwAAEAAgABAAUAAgAyAJYAAAAAAAD//wAAAAAAAAABAAEAAgAQAAEAAAACAAIAAAA8aDEAAQACAAEABQACADIAlgAAAAAAAP//AAAA
        AQAAAAIAAQACABAAAQAAAAIAAgAAADxoMgABAAIAAQAFAAIAMgCWAAAAAAAA//8AAAAAAAEAAQACAAIAEAABAAAAAgACAAAAPGgzAAEAAgABAAUAAgAyAJYAAAAAAAD//wAAAAEAAQACAAIAAgAAAAAAwgIaAcIC
        GgEAABksAAAZLAAAOw0AADsNAAABAAAAAAAAAAAAgAAAIAOQASADkAH//wIAATIAlgAAAAAAAAQAAgADAAAAC3f+VggAAgACAEAAAQAAACAg//8QAAEAAAAAAAAAAAAAAAAAABAAAAAAAAABAAAADzPPEAcE//8a
        Ghr/AAAAAHEAAAAQAQABAAAAAkcAAwCQAQAAkAEAACYoAACQAQAAJigAAJwXAAAB/4CAgP9k2xQAAJYMAADbFAAAlgwAAAAAAAAAAgABMgCWAAAAAAAABAACAAQAAAAAZw5UAE61awQAAgACAAEyAJYAAAAAAAA=
        """
    private static let pages = """
        JTcIAAL1IwAA9SMAAAEAAQABAAYAAAAAAAAAAGQAAAAAAAAAZABkAAYAAwBiAQ0A//7/AotbU0///v8GUwBpAG0AUwB1AG4AhAD//v8MRgBTACAATQBhAHQAaAAgAFQAeQBwAGUA//7/AEEB//7/D1QAaQBtAGUA
        cwAgAE4AZQB3ACAAUgBvAG0AYQBuAP/+/wAFAAAAAAgNAIQAAQAACA0AQQECAAQIDQAaGhr/QQEDAAYMhAACAAYAGhoa/w0AQQEEAAYMhAAAAAQAGhoa/w0AQQEFAAQEQQEaGhr/DQACAAIAAAAAAAIAnQABAgH/
        AAABAAAAAAAAAQAAAAAAAAEAAAAAADAAAADIAAEAAAAAAAAAAQAAAAAABAIEAAUAAgAAAAAAAAMAAAgAAQAEAAAKAAAABQABAAAAAOQRBgEAAAAAAAC4CwAAAAQAAgAFAAAALHsATrVrY2uHZQUAAgACAAEyAJYA
        AAAAAAAEAAIACAAAAL6LCAAnWY5O9pYM/wmQCAAGAAIAEQADAAAAAgAAAQAAAAMAAQAAADEAAQAEAAAA///IAAAAAQAAAAMAAQAAAHgAAQADAAAA///IACYABQAAAB4AAAFDAAMAATIAlgAAAAAAAgEABAACAAQA
        AADjiZBnh2VXWwQAAgAEAAEyAJYAAAAAAAAEAAIAAQAAAAYAUAAEAAAAAgACABAAAQAAAAIAAgAAADxoMAABAAIAAQAFAAIAMgCWAAAAAAAA//8AAAAAAAAAAQABAAIAEAABAAAAAgACAAAAPGgxAAEAAgABAAUA
        AgAyAJYAAAAAAAD//wAAAAEAAAACAAEAAgAQAAEAAAACAAIAAAA8aDIAAQACAAEABQACADIAlgAAAAAAAP//AAAAAAABAAEAAgACABAAAQAAAAIAAgAAADxoMwABAAIAAQAFAAIAMgCWAAAAAAAA//8AAAABAAEA
        AgACAAIAAAAAAMICGgHCAhoBAAAZLAAAGSwAADsNAAA7DQAAAQAAAAAAAAAAAIAAACADkAEgA5AB//8CAAEyAJYAAAAAAACAAwYBAAAAAAAAuAsAAAAEAAIAAwAAAAt3/lYIAAIAAgBAAAEAAAAgIP//EAABAAAA
        AAAAAAAAAAAAAAAQAAAAAAAAAQAAAA8zzxAHBP//Ghoa/wAAAABxAAAAEAEAAQAAAAJHAAMAkAEAAJABAAAmKAAAkAEAACYoAACcFwAAAf+AgID/ZNsUAACWDAAA2xQAAJYMAAAAAAAAAAUAATIAlgAAAAAAAAQA
        AgAEAAAAAGcOVABOtWsEAAIAAgABMgCWAAAAAAAAAAA=
        """
    private static let part = """
        BTcIAALlIwAA5SMAAAEAAQABAAYAAAAAAAAAAGQAAAAAAAAAZABkAAQAAwBiAQ0A//7/AotbU0///v8GUwBpAG0AUwB1AG4AhAD//v8MRgBTACAATQBhAHQAaAAgAFQAeQBwAGUA//7/AEEB//7/D1QAaQBtAGUA
        cwAgAE4AZQB3ACAAUgBvAG0AYQBuAP/+/wAEAAAAAAgNAIQAAgAECA0AGhoa/0EBAwAGDIQAAgAGABoaGv8NAEEBBAAGDIQAAAAEABoaGv8NAEEBAQAAAAAAAAEAAAAAAAABAAAAAAAwAAAAyAABAAAAAAAAAAEA
        AAAAAAQCAgADAAIAAAAAAAADAAAIAAEABgEA+gAAAgAAAAQAAgADAAAAtWtja4dlAwACAAIAATIAlgAAAAAAAAQAAgADAAAAvosIACdZAgACABEAAwAAAAIAAAEAAAADAAEAAAAxAAEABAAAAP//yAAAAAEAAAAD
        AAEAAAB4AAEAAwAAAP//yAADAAMyAJYAAAAAAAIBAA==
        """
    private static let cells = """
        FTcIAAL0IwAA9CMAAAMAAwBiAQ0A//7/AotbU0///v8GUwBpAG0AUwB1AG4AhAD//v8MRgBTACAATQBhAHQAaAAgAFQAeQBwAGUA//7/AEEB//7/D1QAaQBtAGUAcwAgAE4AZQB3ACAAUgBvAG0AYQBuAP/+/wAF
        AAAAAAgNAIQAAgAECA0AGhoa/0EBBQAEBEEBGhoa/w0AAQACAAIAnQABAgH/AAABAAAAAAAAAQAAAAAAAAEAAAAAADAAAADIAAEAAAAAAAAAAQAAAAAABAIBAAIAAgAAAAAAAIAAAAAAAAAAAAAAAAIAAgAEAAAA
        AAAAABksAAAyWAAAAAAAADsNAAB2GgAAAAABAAAAAQAQAAIAAAABAAAABAACAAIAAAA8aDAAAQACAAEABQACAAEyAJYAAAAAAAAAAAEAAQACABAAAgAAAAEAAAAEAAIAAgAAADxoMQABAAIAAQAFAAIAATIAlgAA
        AAAAAAEAAgAAAAEAEAACAAAAAQAAAAQAAgACAAAAPGgyAAEAAgABAAUAAgABMgCWAAAAAAAAAQACAAEAAgAQAAIAAAABAAAABAACAAIAAAA8aDMAAQACAAEABQACAAEyAJYAAAAAAAA=
        """
}
