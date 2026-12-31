import CEdu
import CoreBase
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 编辑会话和命令。前几项从旧版的按键测试搬来
final class EditorTests: CoreTestCase {
    private let markup = Markup(symbols: [:])
    private var editor = Editor()
    override func setUp() { super.setUp(); editor = Editor() }

    private func run(_ names: String..., extend: Bool = false) { for name in names { _ = Commands.run(name, in: editor, extend: extend) } }
    private var lines: [String] { editor.document.paragraphs.map(\.plainText) }

    /// EE-02-07、EE-02-08：空格依次走分子、分母、外侧，再按退出数学
    func testFractionBySpaceBar() {
        editor.replaceSelection(with: markup.parse("$\\frac{\\slot}{\\slot}$"))
        editor.select(CaretSelection(Caret(paragraph: 0, path: [CaretStep(offset: 0, slot: 0)])))
        XCTAssertEqual(editor.mode, .math)
        for key in ["a", "b"] { editor.type(key); run("space.tap") }
        editor.mode = .math
        editor.type("+"); editor.type("c")
        XCTAssertEqual(lines, ["a/b+c"])
        run("space.tap")
        XCTAssertEqual(editor.mode, .normal)
        XCTAssertEqual(lines, ["a/b+c"], "退出数学不留空格")
        run("space.tap")
        XCTAssertEqual(lines, ["a/b+c "])
    }

    /// 数学里打 ^、_：管一个字母或一个数，写完自动出来；花括号、圆括号里写一串
    func testTypingScripts() {
        func typed(_ keys: String) -> [Inline] {
            editor = Editor()
            run("mode.math")
            keys.forEach { editor.type(String($0)) }
            return editor.document.paragraphs[0].content
        }
        func same(_ keys: String, _ source: String, line: UInt = #line) { XCTAssertEqual(typed(keys), markup.parse("$\(source)$"), keys, line: line) }
        same("x^2+1", "x^{2}+1")
        XCTAssertEqual(editor.mode, .math)
        same("a^2b^10=c", "a^{2}b^{10}=c")
        same("x_1^2+y", "x_{1}^{2}+y")
        same("x^2_1+y", "x_{1}^{2}+y")
        same("x^{n+1}y", "x^{n+1}y")
        same("x^(n+1)+1", "x^{(n+1)}+1")
        same("x^-1.5+1", "x^{-1.5}+1")
        same("2^x^2", "2^{x}^{2}")
        same("a_{n+1}^2=1", "a_{n+1}^{2}=1")
        // 常规文字里就是普通字符；整串粘贴进数学时一次认出来
        editor = Editor()
        "x^2".forEach { editor.type(String($0)) }
        XCTAssertEqual(lines, ["x^2"])
        editor = Editor()
        run("mode.math")
        editor.type("x^2+\\sqrt{3}")
        XCTAssertEqual(editor.document.paragraphs[0].content, markup.parse("$x^{2}+\\sqrt{3}$"))
        // 连着打的并成一次撤销
        _ = typed("x^2+1")
        XCTAssertEqual(editor.undos.count, 1)
    }

    /// 公式模板：选中的内容放进第一个空位
    func testTemplates() {
        run("mode.math")
        editor.type("a")
        run("edit.selectAll")
        editor.insert(markup: "$\\frac{\\slot}{\\slot}$")
        editor.type("b")
        XCTAssertEqual(lines, ["a/b"])
    }

    /// 组字只显示不入文档，确认后写入；一次撤销退回整串
    func testComposition() {
        editor.compose("shu", caret: 3)
        XCTAssertEqual(lines, [""])
        XCTAssertEqual(editor.visibleCaret.offset, 3)
        XCTAssertFalse(editor.compositionRects(page: 0).isEmpty)
        XCTAssertFalse(editor.isModified)
        editor.type("数"); editor.type("学")
        XCTAssertNil(editor.composition)
        XCTAssertEqual(lines, ["数学"])
        run("edit.undo")
        XCTAssertEqual(lines, [""])
        run("edit.redo")
        XCTAssertEqual(lines, ["数学"])
        // 组字时点别处，正在组的字原样写进去
        editor.compose("ab", caret: 1)
        editor.click(page: 0, at: CGPoint(x: 0, y: 0), .place)
        XCTAssertEqual(lines, ["数学ab"])
        // 选中的字被组的字替换，取消组字时已经删掉的可以撤销
        run("edit.selectAll")
        editor.compose("x", caret: 1); editor.compose("", caret: 0)
        XCTAssertEqual(lines, [""])
        run("edit.undo")
        XCTAssertEqual(lines, ["数学ab"])
    }

    /// 点进公式自动用数学，点出来恢复常规
    func testModeFollowsCaret() {
        editor.type("甲")
        editor.replaceSelection(with: markup.parse("$\\frac{1}{2}$"))
        editor.select(CaretSelection(Caret(paragraph: 0, path: [CaretStep(offset: 1, slot: 0)], offset: 1)))
        XCTAssertEqual(editor.mode, .math)
        run("move.documentStart")
        XCTAssertEqual(editor.mode, .normal)
    }

    /// 从题干录入一道选择题：回车、Tab 选项
    func testTypingAChoiceQuestion() {
        editor.type("题目")
        editor.edit { d, s in d.paragraphs[0].kind = .stem; return s }
        run("insert.newline")
        for option in ["甲", "乙"] { run("insert.tab"); editor.type(option) }
        XCTAssertEqual(editor.document.paragraphs.last?.content, [.option, .text("甲", .normal), .option, .text("乙", .normal)])
    }

    /// 上下移动记着原来的横向位置；左右移动后重新算
    func testVerticalMove() {
        editor.type("一二三四五六\n一\n一二三四五六")
        run("move.documentStart", "move.right", "move.right", "move.right", "move.right", "move.down")
        XCTAssertEqual(editor.text.head.offset, 1)
        run("move.down")
        XCTAssertEqual(editor.text.head, Caret(paragraph: 2, offset: 4))
        run("move.up", "move.left", "move.down")
        XCTAssertEqual(editor.text.head.offset, 0)
        run("move.lineEnd", extend: true)
        XCTAssertEqual(editor.plainSelection, "一二三四五六")
        XCTAssertFalse(editor.selectionRects(page: 0).isEmpty)
        run("delete.backward")
        XCTAssertEqual(lines, ["一二三四五六", "一", ""])
    }

    /// 双击选词，点过的位置再打字能连着撤销
    func testClicks() throws {
        editor.type("abc 甲乙丙")
        let (page, rect) = try XCTUnwrap(editor.layout.rect(of: Caret(paragraph: 0, offset: 1)))
        editor.click(page: page, at: CGPoint(x: rect.minX, y: rect.midY), .place)
        XCTAssertEqual(editor.text.head.offset, 1)
        editor.type("x"); editor.type("y")
        XCTAssertEqual(lines, ["axybc 甲乙丙"])
        run("edit.undo")
        XCTAssertEqual(lines, ["abc 甲乙丙"])
        editor.click(page: page, at: CGPoint(x: rect.minX, y: rect.midY), .word)
        XCTAssertEqual(editor.plainSelection.trimmed(), "abc")
        editor.click(page: page, at: CGPoint(x: rect.minX, y: rect.midY), .paragraph)
        XCTAssertEqual(editor.plainSelection, "abc 甲乙丙")
        XCTAssertEqual(editor.undos.count, 1)
    }

    func testSurrounding() {
        editor.type("𝑥甲")
        run("move.left")
        XCTAssertEqual(editor.surrounding.caret, 2)
        XCTAssertEqual(editor.surrounding.text, "𝑥甲")
    }

    /// 经 C 接口走一遍：打开、改、存、取绘图指令。量字也走一遍回调
    func testThroughC() throws {
        editor.type("题目 x")
        let file = try editor.data(.native)
        var reason = Received()
        let e = try XCTUnwrap(file.withUnsafeBytes { openDocument($0.baseAddress!, Int64($0.count), nil, nil) })
        defer { closeDocument(e) }
        XCTAssertNil(Data("不是文档".utf8).withUnsafeBytes { openDocument($0.baseAddress!, Int64($0.count), Unmanaged.passUnretained(reason).toOpaque(), receive) })
        XCTAssertFalse(try String(units: XCTUnwrap(reason.data)).isEmpty)
        var state = EduState()
        CoreAPI.state(e, &state)
        XCTAssertEqual(state.pages, 1); XCTAssertEqual(state.isModified, 0); XCTAssertEqual(state.canUndo, 0)
        let units = Array("字".utf16)
        CoreAPI.type(e, units, 1)
        XCTAssertEqual("edit.selectAll".withCString { command(e, $0, 0) }, 1)
        XCTAssertEqual("没有这条".withCString { command(e, $0, 0) }, 0)
        CoreAPI.state(e, &state)
        XCTAssertEqual(state.isModified, 1); XCTAssertEqual(state.hasSelection, 1); XCTAssertGreaterThan(state.caret.height, 5)
        saved(e)
        CoreAPI.state(e, &state)
        XCTAssertEqual(state.isModified, 0)
        reason = Received()
        CoreAPI.copy(e, Unmanaged.passUnretained(reason).toOpaque(), receive)
        XCTAssertEqual(String(units: reason.data!), "字题目 x")
        let d = try XCTUnwrap(page(e, 0, 8))
        defer { freeDrawing(d) }
        var count: Int64 = 0
        let bytes = try XCTUnwrap(drawingBytes(d, &count))
        XCTAssertEqual(bytes.loadUnaligned(as: Int32.self), 5, "第一条是写字")
        XCTAssertGreaterThan(count, 100)
    }
}
