import CoreBase
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 图片裁剪与颜色调整窗口：调整、撤销合并、恢复原图、存档读回、选区与矢量图拒绝
final class PictureSheetTests: CoreTestCase {
    private var editor: Editor!

    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "styles", "drawing", "picture"] {
            XCTAssertTrue((try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) } ?? false, name)
        }
    }

    override func setUp() {
        super.setUp()
        editor = Editor()
    }

    private func samplePNG(width: Int = 40, height: Int = 20) throws -> Data {
        let canvas = Canvas()
        canvas.setFillColor(Color(hex: "#C06030"))
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(Host.services.png(canvas.finish(), width: width, height: height))
    }

    private func setupSinglePicture(_ data: Data) {
        editor.edit { d, _ in
            var fig = Figure(width: 120, height: 80)
            fig.pictures = [.init(name: "照片", frame: [10, 20, 100, 50])]
            d.figures["图1"] = fig
            d.pictures["照片"] = data
            d.paragraphs[0].content = [.figure("图1")]
            return CaretSelection(Caret(paragraph: 0, offset: 0))
        }
    }

    private func isEnabled(_ id: String) -> Bool { Commands.all[id]?.isEnabled(editor) ?? false }
    @discardableResult private func run(_ id: String) -> Bool { Commands.run(id, in: editor, extend: false) }
    private func picture(_ index: Int = 0) -> Figure.Picture? { editor.document.figures["图1"]?.pictures?[index] }

    func testAdjustUndoRestoreAndRoundTrip() throws {
        // 没有图片时两条命令不可用
        XCTAssertFalse(isEnabled("parts.crop"))
        XCTAssertFalse(isEnabled("parts.adjust"))

        let png = try samplePNG()
        setupSinglePicture(png)
        XCTAssertTrue(isEnabled("parts.crop"))
        XCTAssertTrue(isEnabled("parts.adjust"))

        // 打开窗口，检查标题和预设卡片
        XCTAssertTrue(run("parts.adjust"))
        XCTAssertTrue(editor.sheet is PictureSheet)
        let sheetJSON = String(decoding: try XCTUnwrap(editor.query("form.sheet")), as: UTF8.self)
        XCTAssertTrue(sheetJSON.contains("调整图片"))
        for title in ["灰度", "怀旧", "淡化", "加深"] { XCTAssertTrue(sheetJSON.contains(title), title) }

        // 连续改同一个数并成一次撤销
        let undosBefore = editor.undos.count
        XCTAssertTrue(editor.set("form.sheet.裁剪/左", "10"))
        XCTAssertEqual(editor.undos.count, undosBefore + 1)
        XCTAssertTrue(editor.set("form.sheet.裁剪/左", "20"))
        XCTAssertEqual(editor.undos.count, undosBefore + 1, "同一个数连着改算一次撤销")

        XCTAssertTrue(editor.set("form.sheet.裁剪/上", "10"))
        XCTAssertTrue(editor.set("form.sheet.裁剪/右", "30"))
        XCTAssertTrue(editor.set("form.sheet.裁剪/下", "10"))

        let cropped = try XCTUnwrap(picture())
        XCTAssertEqual(cropped.original, "照片")
        XCTAssertTrue(cropped.name.hasPrefix("照片·调整"))
        XCTAssertEqual(cropped.look?.crop, [0.2, 0.1, 0.3, 0.1])
        for (a, b) in zip(cropped.frame, [30.0, 25.0, 50.0, 40.0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertEqual(editor.document.pictures.count, 2, "旧调整结果已清理，只留原图和当前结果")

        // 亮度、着色与预设
        let undosBeforeBright = editor.undos.count
        XCTAssertTrue(editor.set("form.sheet.颜色/亮度", "25"))
        XCTAssertTrue(editor.set("form.sheet.颜色/亮度", "40"))
        XCTAssertEqual(editor.undos.count, undosBeforeBright + 1)
        XCTAssertTrue(editor.set("form.sheet.颜色/重新着色", "#336699"))
        XCTAssertEqual(picture()?.look?.tint, "#336699")
        XCTAssertTrue(editor.set("form.sheet.颜色/重新着色", ""))
        XCTAssertNil(picture()?.look?.tint)
        XCTAssertTrue(editor.set("form.sheet.预设/灰度", ""))
        XCTAssertEqual(picture()?.look?.saturation, -100)
        XCTAssertNil(picture()?.look?.tint)
        XCTAssertEqual(picture()?.look?.crop, [0.2, 0.1, 0.3, 0.1], "应用预设保留裁剪")

        // 存成 .edudoc 再读回，保留 look、original 与 frame
        let adjusted = try XCTUnwrap(picture())
        let saved = try DocumentFile(editor.document, markup: Settings.shared.engine.markup).data(markup: Settings.shared.engine.markup)
        let loaded = try DocumentFile.read(saved, markup: Settings.shared.engine.markup)
        let loadedPic = try XCTUnwrap(loaded.figures["图1"]?.pictures?[0])
        XCTAssertEqual(loadedPic.name, adjusted.name)
        XCTAssertEqual(loadedPic.original, "照片")
        XCTAssertEqual(loadedPic.look, adjusted.look)
        XCTAssertEqual(loadedPic.frame, adjusted.frame)
        XCTAssertNotNil(loaded.pictures[loadedPic.name])
        XCTAssertNotNil(loaded.pictures["照片"])

        // 恢复原图：名字、frame 还原，original 和 look 清掉
        XCTAssertTrue(editor.set("form.sheet.底部/恢复原图", ""))
        let restored = try XCTUnwrap(picture())
        XCTAssertEqual(restored.name, "照片")
        XCTAssertNil(restored.original)
        XCTAssertNil(restored.look)
        for (a, b) in zip(restored.frame, [10.0, 20.0, 100.0, 50.0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertEqual(Set(editor.document.pictures.keys), ["照片"])

        // 撤销恢复原图回到调整后，继续撤销到底回到最初状态
        XCTAssertTrue(run("edit.undo"))
        XCTAssertEqual(picture()?.look, adjusted.look)
        while editor.undos.count > undosBefore { XCTAssertTrue(run("edit.undo")) }
        let back = try XCTUnwrap(picture())
        XCTAssertEqual(back.name, "照片")
        XCTAssertNil(back.original)
        XCTAssertNil(back.look)
        for (a, b) in zip(back.frame, [10.0, 20.0, 100.0, 50.0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }

        XCTAssertTrue(editor.set("form.sheet.底部/完成", ""))
        XCTAssertNil(editor.sheet)
    }

    func testCanvasSelectionAndVectorRejection() throws {
        let png = try samplePNG()
        editor.edit { d, _ in
            var fig = Figure(width: 200, height: 100)
            fig.shapes = [.init(kind: .rect, points: [[0, 0], [10, 10]])]
            fig.pictures = [
                .init(name: "图A", frame: [0, 0, 50, 40], layer: 0),
                .init(name: "图B", frame: [60, 0, 50, 40], layer: 1),
            ]
            d.figures["图1"] = fig
            d.pictures["图A"] = png
            d.pictures["图B"] = png
            d.paragraphs[0].content = [.figure("图1")]
            return CaretSelection(Caret(paragraph: 0, offset: 0))
        }
        // 两张图且未选中时不可用
        XCTAssertFalse(isEnabled("parts.adjust"))
        editor.beginDrawing(try XCTUnwrap(editor.places.first))
        XCTAssertFalse(isEnabled("parts.adjust"))

        // Figure.elements 次序：layer 0 的图A（0）、shape（1）、layer 1 的图B（2）
        editor.pick([2])
        XCTAssertTrue(isEnabled("parts.crop"))
        XCTAssertTrue(run("parts.crop"))
        XCTAssertTrue(editor.sheet is PictureSheet)
        XCTAssertTrue(editor.set("form.sheet.颜色/亮度", "30"))
        XCTAssertNil(picture(0)?.look)
        XCTAssertEqual(picture(1)?.look?.brightness, 30)
        editor.sheet = nil
        editor.finishDrawing()

        // EMF 矢量图不支持，提示“矢量图不能调整”
        var emf = [UInt8](repeating: 0, count: 44)
        emf[0] = 1
        emf[40] = 0x20; emf[41] = 0x45; emf[42] = 0x4D; emf[43] = 0x46
        let vector = Data(emf)
        XCTAssertTrue(Metafile.recognizes(vector))
        editor = Editor()
        setupSinglePicture(vector)
        XCTAssertTrue(isEnabled("parts.adjust"))
        XCTAssertTrue(run("parts.adjust"))
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(editor.query("message").map { String(decoding: $0, as: UTF8.self) }, "矢量图不能调整")
    }
}
