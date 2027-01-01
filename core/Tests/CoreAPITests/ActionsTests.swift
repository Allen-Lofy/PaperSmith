import CEdu
import CoreBase
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore

/// 功能区里的命令：做了什么、按钮亮不亮、能不能点
final class ActionsTests: CoreTestCase {
    private var editor = Editor()
    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "repair", "recognize", "calculate", "drawing", "styles"] {
            XCTAssertTrue((try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) } ?? false, name)
        }
    }
    override func setUp() { super.setUp(); editor = Editor() }

    @discardableResult private func run(_ name: String) -> Bool { Commands.run(name, in: editor, extend: false) }
    private func isOn(_ name: String) -> Bool { Commands.all[name]!.isOn(editor) }
    private func isEnabled(_ name: String) -> Bool { Commands.all[name]!.isEnabled(editor) }
    private func message() -> String? { editor.query("message").map { String(decoding: $0, as: UTF8.self) } }
    private func select(_ range: Range<Int>, paragraph: Int = 0) { editor.select(CaretSelection(anchor: Caret(paragraph: paragraph, offset: range.lowerBound), head: Caret(paragraph: paragraph, offset: range.upperBound))) }
    private struct Look: Decodable { var font: String?, size: Double?, color: String?, cell: String?, hides: Bool }
    private func look() throws -> Look { try JSONDecoder().decode(Look.self, from: XCTUnwrap(editor.query("look"))) }

    func testTextLook() throws {
        editor.type("加粗两字")
        XCTAssertFalse(isEnabled("text.underline"), "没有选字")
        XCTAssertFalse(run("text.underline"))
        // 选一部分只改这些字，不选改整段
        select(0..<2)
        run("text.bold"); run("text.underline")
        XCTAssertTrue(isOn("text.bold") && isOn("text.underline"))
        XCTAssertFalse(editor.paragraph.style.bold)
        select(2..<4)
        XCTAssertFalse(isOn("text.bold"))
        editor.select(CaretSelection(Caret(paragraph: 0, offset: 1)))
        run("text.bold")
        XCTAssertTrue(editor.paragraph.style.bold)
        XCTAssertTrue(run("edit.undo"))
        XCTAssertFalse(editor.paragraph.style.bold)

        select(0..<2)
        XCTAssertTrue(editor.set("text.color", "#C8372D"))
        XCTAssertEqual(try look().color, "#C8372D")
        select(0..<4)
        XCTAssertNil(try look().color, "颜色不一致")
        XCTAssertTrue(editor.set("text.font", "Kaiti SC"))
        XCTAssertEqual(try look().font, "Kaiti SC")
        XCTAssertFalse(editor.set("text.size", "很大") || editor.set("没有这项", "1"))
    }

    /// 连点几次增大字号，一次撤销就回到原来
    func testSizeStepsJoin() throws {
        editor.type("字")
        let size = try XCTUnwrap(look().size)
        for _ in 0..<3 { run("text.larger") }
        XCTAssertEqual(try look().size, size + 3)
        run("edit.undo")
        XCTAssertEqual(try look().size, size)
        XCTAssertEqual(editor.document.paragraphs[0].plainText, "字")
    }

    func testQuestion() {
        editor.type("1+1=")
        XCTAssertFalse(isEnabled("question.answer"))
        run("question.toggle")
        XCTAssertEqual(message(), "已设为试题")
        XCTAssertNil(message(), "取走就没有了")
        XCTAssertTrue(isOn("question.toggle") && isOn("question.class1"))
        run("question.class2")
        XCTAssertTrue(isOn("question.class2") && !isOn("question.class1"))
        editor.select(CaretSelection(editor.document.end(of: 0)))
        run("insert.newline")
        editor.type("2")
        run("question.answer")
        XCTAssertTrue(isOn("question.answer"))
        run("edition.student")
        XCTAssertTrue(editor.document.edition.isStudent && isOn("show.answers") && isEnabled("show.all"))
        run("show.all")
        XCTAssertTrue(isOn("edition.teacher"))
    }

    func testParagraphs() {
        for text in ["一", "二"] { editor.type(text); run("insert.newline") }
        select(0..<1, paragraph: 1)
        run("para.heading2"); run("align.right"); run("insert.pageBreak")
        let p = editor.document.paragraphs
        XCTAssertEqual(p.map(\.kind), [.body, .heading2, .body])
        XCTAssertTrue(p[1].style.align == .right && p[1].startsPage && p[0].style.align != .right)
        XCTAssertTrue(isOn("para.heading2") && isOn("align.right") && !isOn("align.left"))
        run("layout.columns.2")
        XCTAssertEqual(editor.document.page.columns, 2)
        XCTAssertFalse(isEnabled("level.down"))
        run("level.up")
        XCTAssertTrue(isEnabled("level.down"))
    }

    func testRepair() {
        editor.type("因为,所以")
        run("edit.fixPunctuation")
        XCTAssertEqual(editor.document.paragraphs[0].plainText, "因为，所以")
        XCTAssertEqual(message(), "已纠正标点 1 处（全文），可以撤销")
        run("edit.fixPunctuation")
        XCTAssertEqual(message(), "没有要改的地方")
    }

    func testTable() throws {
        XCTAssertFalse(isEnabled("table.delete"))
        XCTAssertFalse(editor.set("table.insert", "0 3"))
        XCTAssertTrue(editor.set("table.insert", "2 3"))
        func table() throws -> Table { try XCTUnwrap(editor.document.cells(for: editor.text).flatMap { editor.document.table(at: $0.place) }) }
        XCTAssertEqual(try table().cells.count, 6)
        XCTAssertEqual(try look().cell, "表格 A1")
        editor.type("3")
        run("table.insertBelow")
        XCTAssertEqual(try table().heights.count, 3)
        XCTAssertEqual(try look().cell, "表格 A2")
        run("table.formula.sum")
        XCTAssertEqual(try look().cell, "表格 A2 = SUM(ABOVE)")
        run("table.insertRight"); run("table.header")
        XCTAssertTrue(try table().widths.count == 4 && isOn("table.header"))
        XCTAssertTrue(editor.set("table.fill", "#F2F2F2"))
        XCTAssertEqual(try table().cells.filter { $0.fill == "#F2F2F2" }.count, 1)
        run("table.deleteRow"); run("table.delete")
        XCTAssertFalse(isEnabled("table.delete"))
        XCTAssertNil(try look().cell)
    }

    /// 界面拿到的位和小图
    func testBridge() {
        let e = OpaquePointer(Unmanaged.passUnretained(editor).toOpaque())
        XCTAssertEqual(commandState(e, "text.bold"), 3)
        XCTAssertEqual(commandState(e, "table.delete"), 1)
        XCTAssertEqual(commandState(e, "没有"), 0)
        XCTAssertEqual(commandState(e, "mode.normal"), 7)
        var box = [0.0, 0.0]
        let markup = Array("$\\frac{\\slot}{2}$".utf16)
        let small = snippet(markup, Int32(markup.count), 13, "#1D1D1F", &box)
        XCTAssertNotNil(small)
        XCTAssertTrue(box[0] > 5 && box[1] > 13, "\(box)")
        small.map(freeDrawing)
    }
}
