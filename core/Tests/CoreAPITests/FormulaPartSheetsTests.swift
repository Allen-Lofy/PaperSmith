import XCTest
import CoreBase
@testable import CoreAPI
@testable import EduCore

final class FormulaPartSheetsTests: CoreTestCase {
    private var editor: Editor!
    private var resources: URL {
        URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
    }

    override func setUpWithError() throws {
        for name in ["fonts", "styles", "wsd", "chemistry"] {
            XCTAssertTrue(Settings.shared.load(name, try Data(contentsOf: resources.appendingPathComponent(name + ".json"))))
        }
        editor = Editor()
        editor.edit { document, _ in
            document.paragraphs[0].content = [.text("甲乙", .normal)]
            return CaretSelection(Caret(paragraph: 0, offset: 1))
        }
    }

    private func action(_ id: String, _ value: String = "") -> Bool {
        _ = editor.query("form.sheet")
        return editor.set("form.sheet." + id, value)
    }

    private func form() throws -> [String: Any] {
        let data = try XCTUnwrap(editor.query("form.sheet"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func canInsert() throws -> Bool {
        let buttons = try XCTUnwrap(try form()["footer"] as? [[String: Any]])
        return try XCTUnwrap(buttons.first { $0["title"] as? String == "插入" }?["isEnabled"] as? Bool)
    }

    private func checkInsertion(_ content: [Inline], selection: CaretSelection, undoCount: Int) throws -> (Figure, Figure) {
        XCTAssertTrue(action("底部/插入"))
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(editor.undos.count, undoCount + 1)
        let (name, figure) = try XCTUnwrap(editor.document.figures.first)
        XCTAssertEqual(editor.document.paragraphs[0].content, [.text("甲", .normal), .figure(name), .text("乙", .normal)])
        let map = Settings.shared.map
        let file = try editor.document.wsdData(map: map), restored = try Document.wsd(file, name: "公式图", map: map)
        let saved = try XCTUnwrap(restored.figures.values.first)
        XCTAssertTrue(restored.paragraphs[0].content.contains { if case .figure = $0 { return true }; return false })
        XCTAssertEqual(saved.shapes.count, figure.shapes.count)
        XCTAssertEqual(saved.texts?.map { $0.paragraphs[0].plainText }.sorted(), figure.texts?.map { $0.paragraphs[0].plainText }.sorted())
        XCTAssertTrue(saved.elements.allSatisfy { $0.group != nil })
        XCTAssertTrue(editor.undo())
        XCTAssertEqual(editor.undos.count, undoCount)
        XCTAssertEqual(editor.document.paragraphs[0].content, content)
        XCTAssertEqual(editor.text, selection)
        XCTAssertTrue(editor.document.figures.isEmpty)
        return (figure, saved)
    }

    func testColumnCommandPreviewInsertionAndUndo() throws {
        let content = editor.document.paragraphs[0].content, selection = editor.text, undoCount = editor.undos.count
        XCTAssertTrue(Commands.run("formula.column", in: editor, extend: false))
        XCTAssertTrue(editor.sheet is ColumnArithmeticSheet)
        XCTAssertFalse(try canInsert())
        XCTAssertTrue(action("算式/输入算式", "1/0"))
        let groups = try XCTUnwrap(try form()["groups"] as? [[String: Any]])
        let preview = try XCTUnwrap(groups.first { $0["title"] as? String == "预览" }?["rows"] as? [[String: Any]])
        XCTAssertEqual(preview.first?["detail"] as? String, "除数不能为零")
        _ = action("底部/插入")
        XCTAssertTrue(editor.document.figures.isEmpty)
        XCTAssertTrue(action("算式/输入算式", "144/12"))
        XCTAssertTrue(action("算式/数字带框", "1"))
        XCTAssertTrue(try canInsert())

        let sample = try XCTUnwrap(editor.picture(0, in: "sheet"))
        let canvas = Canvas()
        sample.draw(canvas)
        let texts = canvas.finish().compactMap { command -> (String, Double, Double)? in
            if case .text(let line, _, let t) = command { return (line.text, Double(t.tx), Double(t.ty)) }
            return nil
        }
        XCTAssertEqual(texts.count, 14)
        let (figure, saved) = try checkInsertion(content, selection: selection, undoCount: undoCount)
        let boxes = try XCTUnwrap(figure.texts)
        // 预览按窗口大小放大过
        let k = texts.map(\.1).max()! / boxes.map { $0.frame[0] }.max()!
        for (placed, box) in zip(texts, boxes) {
            XCTAssertEqual(placed.0, box.paragraphs[0].plainText)
            XCTAssertEqual(placed.1 / k, box.frame[0], accuracy: 0.4)
            XCTAssertEqual(placed.2 / k, box.frame[1], accuracy: 0.4)
        }
        XCTAssertTrue(figure.shapes.contains { $0.kind == .quad })
        XCTAssertTrue(saved.shapes.contains { $0.kind == .quad || $0.kind == .path })
    }

    func testChemistryPresetsAndMultilineInsertion() throws {
        let content = editor.document.paragraphs[0].content, selection = editor.text, undoCount = editor.undos.count
        XCTAssertTrue(Commands.run("formula.chemistry", in: editor, extend: false))
        XCTAssertTrue(editor.sheet is ChemicalStructureSheet)
        XCTAssertFalse(try canInsert())
        let presets = try XCTUnwrap(Settings.shared.chemistry?.presets)
        XCTAssertEqual(presets.map(\.title), ["甲烷", "乙烷", "乙烯", "乙炔", "乙醇", "乙醛", "乙酸", "甲醛", "水", "氨", "二氧化碳", "过氧化氢"])
        for preset in presets {
            XCTAssertTrue(action("常用结构/" + preset.title))
            XCTAssertTrue(try canInsert(), preset.title)
        }
        XCTAssertTrue(action("常用结构/甲烷"))
        XCTAssertTrue(action("结构式/内容", "H - C\n    |"))
        XCTAssertFalse(try canInsert())
        XCTAssertTrue(action("常用结构/甲烷"))
        XCTAssertTrue(try canInsert())
        let (figure, saved) = try checkInsertion(content, selection: selection, undoCount: undoCount)
        XCTAssertEqual(figure.shapes.count, 4)
        XCTAssertEqual(saved.texts?.map { $0.paragraphs[0].plainText }.sorted(), ["C", "H", "H", "H", "H"])
        XCTAssertTrue(Commands.run("formula.chemistry", in: editor, extend: false))
        XCTAssertTrue(action("底部/取消"))
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(editor.undos.count, undoCount)
    }
}
