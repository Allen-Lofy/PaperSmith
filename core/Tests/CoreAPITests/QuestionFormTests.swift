import XCTest
import CoreBase
@testable import CoreAPI
@testable import EduCore

/// 一键出题：空白模板、Tab 跳空、下一题、删题、补写答案和解析
final class QuestionFormTests: CoreTestCase {
    override class func setUp() {
        super.setUp()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        XCTAssertTrue(Settings.shared.load("recognize", try! Data(contentsOf: root.appendingPathComponent("mac-swift/app/Sources/EduEditor/Resources/recognize.json"))))
    }
    @discardableResult private func run(_ id: String, _ e: Editor) -> Bool { Commands.run(id, in: e, extend: false) }
    private func texts(_ e: Editor) -> [String] { e.document.paragraphs.map(\.plainText) }
    private func harvest(_ e: Editor) throws -> [[String: Any]] { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(e.query("questions"))) as? [String: Any])["questions"] as! [[String: Any]] }

    /// 从头到尾只用打字和 Tab 出一道选择题
    func testChoiceWithTab() throws {
        let e = Editor()
        run("question.new.choice", e)
        XCTAssertEqual(e.document.paragraphs.map(\.kind), [.questionTitle, .options, .answer, .analysis])
        for text in ["题干", "甲", "乙", "丙", "丁", "D", "因为"] { e.type(text); if text != "因为" { XCTAssertTrue(run("insert.tab", e), text) } }
        let q = try harvest(e)[0]
        XCTAssertEqual(q["stem"] as? String, "题干（　　）")
        XCTAssertEqual(q["options"] as? [String], ["甲", "乙", "丙", "丁"])
        XCTAssertEqual(q["answer"] as? String, "D")
        XCTAssertEqual(q["solution"] as? String, "因为")
        XCTAssertNil(e.document.paragraphs[1].optionColumns, "列数自动定")
    }
    /// 选项都填了，Tab 还是加一个选项
    func testTabStillAddsOption() {
        let e = Editor()
        run("question.new.choice", e)
        for text in ["题", "甲", "乙", "丙", "丁", "D", "解"] { e.type(text); run("insert.tab", e) }
        e.select(CaretSelection(e.document.end(of: 1)))
        run("insert.tab", e)
        XCTAssertEqual(e.document.paragraphs[1].content.filter { $0 == .option }.count, 5)
    }
    /// 上下键、鼠标落到空的“【答案】”里时停在括号后面；写过字的不管
    func testCaretStaysOutOfLabel() {
        let e = Editor()
        run("question.new.choice", e)
        run("move.down", e)
        for _ in 0..<2 where e.text.head.paragraph < 2 { run("move.down", e) }
        XCTAssertEqual(e.text.head, Caret(paragraph: 2, offset: 4))
        let box = e.layout.rect(of: Caret(paragraph: 3, offset: 1))!
        e.click(page: 0, at: CGPoint(x: box.rect.midX, y: box.rect.midY), .place)
        XCTAssertEqual(e.text.head, Caret(paragraph: 3, offset: 4))
        e.type("解析")
        e.click(page: 0, at: CGPoint(x: box.rect.midX, y: box.rect.midY), .place)
        XCTAssertLessThan(e.text.head.offset, 4)
    }
    /// 真打进括号里了也不丢
    func testTypedInsideLabel() throws {
        func unlabeled(_ text: String, _ name: String = "答案") -> String? { BankKit.unlabeled([.text(text, .normal)], name)?.map(\.plainText).joined() }
        XCTAssertEqual(unlabeled("【答C案】"), "C")
        XCTAssertEqual(unlabeled("【答案】C"), "C")
        XCTAssertEqual(unlabeled("【解析因为 x=3】", "解析"), "因为 x=3")
        XCTAssertNil(unlabeled("见【答案】"))
        XCTAssertNil(unlabeled("【答】C"))
        XCTAssertEqual(BankKit.unlabeled([.text("【答", .normal), .fraction([.text("1", .math)], [.text("2", .math)]), .text("案】", .normal)], "答案")?.count, 1)
        let e = Editor()
        run("question.new.choice", e)
        e.select(CaretSelection(Caret(paragraph: 2, offset: 2)))
        e.type("C")
        XCTAssertEqual(try harvest(e)[0]["answer"] as? String, "C")
    }

    /// 解答题带两个小问，Tab 依次过去；没写的小问不算写过
    func testSolutionParts() throws {
        let e = Editor()
        run("question.new.solution", e)
        XCTAssertEqual(texts(e), ["", "（1）", "（2）", "【答案】", "【解析】"])
        XCTAssertEqual(Set(e.document.paragraphs.map { $0.question?.id }).count, 1)
        for text in ["已知", "求甲", "求乙", "答", "解"] { e.type(text); if text != "解" { XCTAssertTrue(run("insert.tab", e), text) } }
        let q = try harvest(e)[0]
        XCTAssertEqual(q["stem"] as? String, "已知\n\n（1）求甲\n\n（2）求乙")
        XCTAssertEqual(q["answer"] as? String, "答")
        XCTAssertEqual(q["solution"] as? String, "解")
    }
    /// 空着的地方各是什么，写了字就不算空；正文、不在题里的“（1）”不管
    func testBlanks() {
        let e = Editor()
        func names() -> [[String]] { e.document.paragraphs.indices.map { e.document.blanks(in: $0).map(\.name.rawValue) } }
        XCTAssertEqual(names(), [[]])
        e.type("（1）")
        XCTAssertEqual(names(), [[]])
        run("edit.undo", e)
        run("question.new.choice", e)
        XCTAssertEqual(names(), [["stemChoice"], Array(repeating: "option", count: 4), ["answer"], ["analysis"]])
        run("question.new.multi", e)
        XCTAssertEqual(names()[0], ["stemChoice"])
        run("question.new.fill", e)
        XCTAssertEqual(names(), [["stemFill"], ["answer"], ["analysis"]])
        run("question.new.solution", e)
        XCTAssertEqual(names(), [["stem"], ["part"], ["part"], ["answer"], ["analysis"]])
        e.type("题")
        XCTAssertEqual(names()[0], [])
    }
    /// 几个空的填空题：答案写完一个按 Tab 接着写下一个，都写完了到解析
    func testManyGaps() throws {
        let e = Editor()
        func tab(_ text: String, _ next: String, _ letter: String? = nil) {
            if !text.isEmpty { e.type(text) }
            XCTAssertEqual(e.tip, .init(at: "blank", next: next, letter: letter), text)
            run("insert.tab", e)
        }
        run("question.new.fill", e)
        run("insert.blank", e)
        XCTAssertEqual(e.document.blanks(in: 0).map(\.name), [.stemFill])
        tab("最小值、最大值是", "answers")
        XCTAssertEqual(e.text.head.paragraph, 1)
        XCTAssertEqual(e.tip, .init(at: "gap", letter: "1"))
        tab("2", "gap", "2")
        XCTAssertEqual(texts(e)[1], "【答案】2；")
        XCTAssertEqual(e.tip, .init(at: "gap", letter: "2"))
        // 数学里写的逗号是答案的一部分，不算隔开
        run("mode.math", e)
        e.type("(1,3)")
        XCTAssertEqual(e.document.gapAnswer(at: e.text.head)?.number, nil)
        run("insert.tab", e)
        XCTAssertEqual(e.text.head.paragraph, 2)
        XCTAssertEqual(texts(e)[1], "【答案】2；(1,3)")
        // 自己一口气写完的，不再补分号
        let other = Editor()
        run("question.new.fill", other)
        run("insert.blank", other)
        other.type("题")
        run("insert.tab", other)
        other.type("1，2")
        run("insert.tab", other)
        XCTAssertEqual(other.text.head.paragraph, 2)
        XCTAssertEqual(texts(other)[1], "【答案】1，2")
        // 括号里的逗号是坐标；自己用逗号隔开的，接着补逗号
        for (gaps, typed, next, all) in [(2, "(1,2)", 2, "(1,2)；"), (3, "1，2", 3, "1，2，"), (3, "(1,2]、3", 3, "(1,2]、3、"), (3, "1，2；3", 3, "1，2；3；")] {
            let e = Editor()
            run("question.new.fill", e)
            for _ in 1..<gaps { run("insert.blank", e) }
            e.type("题")
            run("insert.tab", e)
            e.type(typed)
            run("insert.tab", e)
            XCTAssertEqual(texts(e)[1], "【答案】" + all)
            XCTAssertEqual(e.tip, .init(at: "gap", letter: String(next)), typed)
        }
        // 一个空的照旧
        let one = Editor()
        run("question.new.fill", one)
        one.type("题")
        run("insert.tab", one)
        one.type("1")
        XCTAssertEqual(one.tip, .init(at: "blank", next: "analysis"))
    }
    /// 提示字只画在编辑的屏幕上，关掉“试题范围”就没有，输出里没有
    func testPromptsStayOnScreen() {
        let e = Editor()
        run("question.new.solution", e)
        XCTAssertEqual(Settings.shared.prompts.count, 8)
        let shown = e.draw(page: 0, aid: true, marks: true, guides: true).count, kept = Settings.shared.prompts
        Settings.shared.prompts = [:]
        let bare = e.draw(page: 0, aid: true, marks: true, guides: true).count
        Settings.shared.prompts = kept
        XCTAssertGreaterThan(shown, bare)
        let output = e.drawOutput(page: 0).count, off = e.draw(page: 0, aid: false, marks: false, guides: false).count
        XCTAssertLessThan(output, shown)
        XCTAssertEqual(off, output)
    }
    /// 状态栏的一句话：光标在哪、接着按什么，说的和真按下去的一致
    func testFormulaTip() {
        for text in ["已知x^2", "函数f(x)=", "概率是1/2", "设\\alpha", "若a>0", "数列a_1"] {
            let e = Editor()
            e.type(text)
            XCTAssertEqual(e.tip, .init(at: "formula"), text)
            e.type("，")
            XCTAssertEqual(e.tip, .init(at: "body"), text)
        }
        for text in ["A", "共12", "He said", "x=1 ", "2026", "="] {
            let e = Editor()
            e.type(text)
            XCTAssertEqual(e.tip, .init(at: "body"), text)
        }
        let e = Editor()
        run("mode.math", e)
        e.type("x=1")
        XCTAssertEqual(e.tip, .init(at: "math"))
    }
    /// 提示里教的补救办法真的管用：按文字打的 x^2 选中后点“数学”，排成上标
    func testFormulaFix() {
        let e = Editor()
        e.type("设x^2+a_1=10")
        e.select(CaretSelection(anchor: Caret(paragraph: 0, offset: 1), head: e.document.end(of: 0)))
        run("mode.math", e)
        let list = e.document.paragraphs[0].content
        XCTAssertEqual(list.first, .text("设", .normal))
        XCTAssertEqual(list.filter { if case .script = $0 { true } else { false } }.count, 2)
        XCTAssertEqual(list.compactMap(\.run?.text).joined(), "设x+a=10")
        XCTAssertTrue(list.dropFirst().compactMap(\.run).allSatisfy { $0.mode == .math })
        XCTAssertFalse(e.text.isEmpty)
        run("edit.undo", e)
        XCTAssertEqual(texts(e), ["设x^2+a_1=10"])
        // 没有上下标写法的只换字体
        run("edit.selectAll", e)
        e.type("f(x)=^")
        run("edit.selectAll", e)
        run("mode.math", e)
        XCTAssertEqual(e.document.paragraphs[0].content, [.text("f(x)=^", .math)])
    }
    func testTips() {
        let e = Editor()
        XCTAssertEqual(e.tip, .init(at: "body"))
        run("question.new.choice", e)
        for (text, next, letter) in [("题", "option", "A"), ("甲", "option", "B"), ("乙", "option", "C"), ("丙", "option", "D"), ("丁", "answer", nil), ("D", "analysis", nil)] as [(String, String, String?)] {
            e.type(text)
            XCTAssertEqual(e.tip, .init(at: "blank", next: next, letter: letter), text)
            run("insert.tab", e)
        }
        e.type("解")
        XCTAssertEqual(e.tip, .init(at: "question"))
        run("edit.selectAll", e)
        XCTAssertEqual(e.tip, .init(at: "selected"))
        run("move.documentEnd", e)
        run("mode.math", e)
        XCTAssertEqual(e.tip, .init(at: "math"))
        e.insert(markup: "$\\frac{\\slot}{\\slot}$")
        XCTAssertEqual(e.tip, .init(at: "numerator", isSpace: true))
        e.type("1")
        run("space.tap", e)
        XCTAssertEqual(e.text.head.path.last?.slot, 1)
        XCTAssertEqual(e.tip, .init(at: "slotEnd", isSpace: true))
        e.type("2")
        run("space.tap", e)
        XCTAssertEqual(e.tip, .init(at: "math"))
        run("space.tap", e)
        XCTAssertEqual(e.tip, .init(at: "question"))
        XCTAssertTrue(e.set("table.insert", "2 2"))
        XCTAssertEqual(e.tip, .init(at: "cell"))
        run("move.documentEnd", e)
        run("insert.canvas", e)
        XCTAssertEqual(e.tip, .init(at: "drawing"))
    }
    func testBlankPaper() {
        let e = Editor()
        XCTAssertNotNil(e.query("blank"))
        e.type("字")
        XCTAssertNil(e.query("blank"))
        run("edit.undo", e)
        XCTAssertNotNil(e.query("blank"))
        run("question.toggle", e)
        XCTAssertNil(e.query("blank"))
    }

    /// 空的一题、没动过的模板会被换掉，写过的接在后面，题号连着
    func testReplacesEmpty() {
        let e = Editor()
        run("question.toggle", e)
        run("question.new.multi", e)
        XCTAssertEqual(e.text.head, Caret(paragraph: 0, offset: 4))
        run("question.new.fill", e)
        XCTAssertEqual(e.document.paragraphs.filter { $0.kind == .questionTitle }.count, 1)
        e.type("填空")
        run("question.new.solution", e)
        XCTAssertEqual(e.document.paragraphs.filter { $0.kind == .questionTitle }.map { e.document.numbering()[$0.id] }, ["1.", "2."])
        run("edit.undo", e)
        XCTAssertEqual(e.document.paragraphs.filter { $0.kind == .questionTitle }.count, 1)
    }
    func testForwardCancelRemove() {
        let e = Editor()
        run("question.new.multi", e)
        let empty = texts(e)
        run("question.forward", e)
        XCTAssertEqual(texts(e), empty, "空题不再往下加")
        e.type("一")
        run("question.forward", e)
        XCTAssertTrue(e.document.paragraphs[4].plainText.hasPrefix("（多选）"))
        e.type("二")
        e.select(CaretSelection(e.document.end(of: 2)))
        run("question.forward", e)
        XCTAssertEqual(e.text.head, Caret(paragraph: 4, offset: 5), "后面有题就过去")
        // 光标在题中间也是取消整题，不是拆开
        e.select(CaretSelection(e.document.end(of: 6)))
        run("question.cancel", e)
        XCTAssertEqual(e.document.paragraphs.filter { $0.question != nil }.count, 4)
        XCTAssertTrue(texts(e)[4].contains("二"))
        run("edit.undo", e)
        run("question.remove", e)
        XCTAssertEqual(e.document.paragraphs.count, 4)
        XCTAssertTrue(texts(e)[0].contains("一"))
        e.select(CaretSelection(e.document.end(of: 2)))
        run("question.remove", e)
        XCTAssertEqual(texts(e), [""])
    }

    private let solved = #"{"sections": [{"questions": [{"number": 1, "body": {"kind": "choice", "stem": "题（　　）", "options": [{}, {}], "answer": ["B"], "solution": "第一段\n\n第二段"}}]}], "answers": {"place": "each", "detail": "full"}}"#
    private func asked(_ e: Editor) throws -> [String] { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(e.query("question.asked"))) as? [String: Any])["ids"] as! [String] }
    func testFill() throws {
        let e = Editor()
        XCTAssertNil(e.query("question.asked"))
        run("question.new.choice", e)
        e.type("题")
        run("question.forward", e)
        e.type("二")
        let ids = try asked(e)
        XCTAssertEqual(ids.count, 1)
        run("edit.selectAll", e)
        let all = try asked(e)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[1], ids[0])
        // 写第一题时光标在第二题，光标跟着走
        e.select(CaretSelection(Caret(paragraph: 4, offset: 1)))
        XCTAssertTrue(e.set("question.fill", all[0] + "\n" + solved))
        XCTAssertEqual(texts(e)[2...4], ["【答案】B", "【解析】第一段", "第二段"])
        XCTAssertTrue(e.document.paragraphs[0].content.contains(.choice("B")))
        XCTAssertEqual(e.text.head, Caret(paragraph: 5, offset: 1))
        XCTAssertEqual(Set(e.document.paragraphs[0...4].map { $0.question?.id }).count, 1)
        // 已经写了的不动
        let now = e.document
        XCTAssertFalse(e.set("question.fill", all[0] + "\n" + solved))
        XCTAssertEqual(e.document, now)
        run("edit.undo", e)
        XCTAssertEqual(texts(e)[2...3], ["【答案】", "【解析】"])
        // 自己写了答案，只补解析
        e.select(CaretSelection(e.document.end(of: 2)))
        e.type("A")
        XCTAssertTrue(e.set("question.fill", all[0] + "\n" + solved))
        XCTAssertEqual(texts(e)[2...4], ["【答案】A", "【解析】第一段", "第二段"])
        XCTAssertFalse(e.set("question.fill", UUID().uuidString + "\n" + solved))
        XCTAssertFalse(e.set("question.fill", "乱写"))
    }
    /// 原来没有答案段的题，接在最后
    func testFillAppends() throws {
        let e = Editor()
        e.type("题目（　　）")
        run("question.toggle", e)
        XCTAssertTrue(e.set("question.fill", try asked(e)[0] + "\n" + solved))
        XCTAssertEqual(texts(e).dropFirst(), ["【答案】B", "【解析】第一段", "第二段"])
    }
}
