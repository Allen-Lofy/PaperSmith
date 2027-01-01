import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 页面背景：排在哪几页、存盘读回、和密封线一起用
final class PageStampTests: CoreTestCase {
    private var editor: Editor!
    override func setUpWithError() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "fonts", "page", "theme", "input", "styles", "wsd", "word"] { XCTAssertTrue(Settings.shared.load(name, try Data(contentsOf: folder.appendingPathComponent(name + ".json")))) }
        editor = Editor()
        editor.edit { d, _ in
            var p = Paragraph(kind: .body, content: [.text("第一页", .normal)], style: ParagraphStyle())
            var list = [p]
            for n in 2...4 { p.id = UUID(); p.content = [.text("第 \(n) 页", .normal)]; p.startsPage = true; list.append(p) }
            d.paragraphs = list
            return CaretSelection(Caret(paragraph: 0))
        }
    }
    private func again(_ d: Document) throws -> Document { try Document.wsd(d.wsdData(map: Settings.shared.map), name: "", map: Settings.shared.map) }
    private func counts(_ d: Document) -> [Int] { Settings.shared.engine.layout(d).pages.map(\.backdrop.count) }
    private var backdrop: PageBackdrop { var b = PageBackdrop(); b.color = "#F4F8FF"; b.mark = .init(); b.edge = .init(); return b }

    func testPages() throws {
        XCTAssertEqual(counts(editor.document), [0, 0, 0, 0])
        editor.edit { d, s in d.page.backdrop = self.backdrop; return s }
        let all = counts(editor.document)
        XCTAssertGreaterThan(all[0], 2)
        XCTAssertEqual(Set(all).count, 1)
        editor.edit { d, s in d.page.backdrop!.hidesFirst = true; return s }
        XCTAssertEqual(counts(editor.document), [0] + all.dropFirst())
        // 密封线只在第一页，背景只在其余各页
        editor.edit { d, s in d.page.seal = PageSeal(); return s }
        let both = counts(editor.document)
        XCTAssertGreaterThan(both[0], 5)
        XCTAssertEqual(both.dropFirst(), all.dropFirst())
        let read = try again(editor.document)
        XCTAssertEqual(read.page.backdrop, editor.document.page.backdrop)
        XCTAssertEqual(read.page.seal, PageSeal())
        XCTAssertEqual(counts(read), both)
        // 再改一次、再去掉，不会越积越多
        var next = read
        next.page.backdrop!.hidesFirst = false
        next.page.seal = nil
        let second = try again(next)
        XCTAssertEqual(counts(second), all)
        next = second
        next.page.backdrop = nil
        XCTAssertEqual(counts(try again(next)), [0, 0, 0, 0])
    }
    /// 各节页边距不同时，边框仍贴着纸边
    func testSections() throws {
        editor.edit { d, s in
            var section = PageSection()
            section.margins = [40, 30, 30, 30]
            d.paragraphs[2].section = d.addSection(section)
            d.page.backdrop = self.backdrop
            return s
        }
        for d in [editor.document, try again(editor.document)] {
            let pages = Settings.shared.engine.layout(d).pages
            let boxes: [CGRect] = pages.compactMap { page in
                for op in page.backdrop { if case .stroke(let path, _, _, _, _, _) = op { return path.boundingBox } }
                return nil
            }
            XCTAssertEqual(boxes.count, 4)
            for b in boxes { XCTAssertEqual(b.minX, 10 * 72 / 25.4, accuracy: 0.1); XCTAssertEqual(b.minY, 10 * 72 / 25.4, accuracy: 0.1) }
        }
    }
    func testPhoto() throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP4z8DAwMDAxMDAwMDAAAANHQEDasKb6QAAAABJRU5ErkJggg==")!
        editor.setBackdropPhoto(png.base64EncodedString())
        XCTAssertNotNil(editor.document.page.backdrop?.photo)
        let read = try again(editor.document), photo = try XCTUnwrap(read.page.backdrop?.photo)
        XCTAssertNotNil(read.pictures[photo.name])
        XCTAssertEqual(counts(read), counts(editor.document))
        XCTAssertFalse(try editor.data(.word).isEmpty)
        let file = try JSONDecoder().decode(PageSetup.self, from: JSONEncoder().encode(editor.document.page))
        XCTAssertEqual(file.backdrop, editor.document.page.backdrop)
    }
    func testSheet() throws {
        editor.sheet = BackdropSheet()
        XCTAssertNotNil(editor.form("sheet"))
        XCTAssertTrue(editor.set("form.sheet.水印/写水印", "1"))
        XCTAssertEqual(editor.document.page.backdrop?.mark?.text, "内部资料")
    }
}
