import CoreBase
import HostMac
import XCTest
@testable import EduCore

final class TextEditingTests: CoreTestCase {
    private func document(_ items: [(ParagraphKind, String)]) -> Document {
        var ref: QuestionRef?
        let markup = Markup()
        return Document(name: "测试", paragraphs: items.map { kind, text in
            if kind == .questionTitle { ref = QuestionRef(category: .one) } else if !kind.isQuestionPart { ref = nil }
            var p = Paragraph(kind: kind, content: markup.parse(text), style: ParagraphStyle())
            p.question = ref
            p.item = kind == .questionTitle ? .number : .none
            return p
        }, styles: ParagraphStyleTable(definitions: []))
    }

    private func type(_ text: String, _ mode: TextMode = .math, _ d: inout Document, _ caret: Caret) -> Caret {
        d.insert([.text(text, mode)], at: caret)
    }

    /// EE-02-07、EE-03-02：分子 → 分母 → 分式后，一次只越过一层
    func testSlotsStepOneLevelAtATime() throws {
        var d = document([(.body, "由")])
        let markup = Markup()
        var c = d.insertTemplate(markup.parse("$\\frac{\\slot}{\\slot}$"), at: d.end(of: 0))
        c = type("1", .math, &d, c)
        c = try XCTUnwrap(d.nextSlot(from: c))
        XCTAssertEqual(c.path, [CaretStep(offset: 1, slot: 1)])
        // 分母里再套一层分式
        c = d.insertTemplate(markup.parse("$\\frac{\\slot}{\\slot}$"), at: c)
        c = type("a", .math, &d, c)
        c = try XCTUnwrap(d.nextSlot(from: c))
        c = type("b", .math, &d, c)
        XCTAssertEqual(c.path.count, 2)
        c = try XCTUnwrap(d.nextSlot(from: c))
        XCTAssertEqual(c.path.count, 1)
        c = try XCTUnwrap(d.nextSlot(from: c))
        XCTAssertEqual(c, Caret(paragraph: 0, offset: 2))
        XCTAssertNil(d.nextSlot(from: c), "最外层由界面退出数学")
        XCTAssertEqual(d.paragraphs[0].plainText, "由1/(a/b)")
    }

    /// 上标模板：底数填完后下一站是指数，不是直接跳出
    func testScriptTemplateGoesToExponent() throws {
        var d = document([(.body, "")])
        var c = d.insertTemplate(Markup().parse("$\\slot^{\\slot}$"), at: d.end(of: 0))
        c = type("x", .math, &d, c)
        c = try XCTUnwrap(d.nextSlot(from: c))
        c = type("2", .math, &d, c)
        XCTAssertEqual(d.paragraphs[0].content, [.text("x", .math), .script(sup: [.text("2", .math)], sub: nil)])
        XCTAssertEqual(d.nextSlot(from: c), Caret(paragraph: 0, offset: 2))
    }

    /// 选中内容再点模板，内容进第一个槽
    func testTemplateWrapsSelection() {
        var d = document([(.body, "$a+b$")])
        let range = CaretRange(d.start(of: 0), d.end(of: 0))
        let selected = d.content(in: range)
        let c = d.insertTemplate(Markup().parse("$\\frac{\\slot}{\\slot}$"), at: d.delete(range), wrapping: selected)
        XCTAssertEqual(d.paragraphs[0].content, [.fraction([.text("a+b", .math)], [.slot])])
        XCTAssertEqual(c.path, [CaretStep(offset: 0, slot: 1)])
    }

    /// EE-03-03：框内回车加行，外层仍是一段；分子里不能回车
    func testReturnInsideFenceAddsRow() throws {
        var d = document([(.body, "$\\cases{ab;c}$"), (.body, "$\\frac{1}{2}$")])
        let c = try XCTUnwrap(d.insertNewline(at: Caret(paragraph: 0, path: [CaretStep(offset: 0, slot: 0)], offset: 1)))
        XCTAssertEqual(d.paragraphs.count, 2)
        XCTAssertEqual(d.paragraphs[0].content[0].groups, [[.text("a", .math)], [.text("b", .math)], [.text("c", .math)]])
        XCTAssertEqual(c.path.last?.slot, 1)
        XCTAssertEqual(d.deleteBackward(at: c).head.offset, 1)
        XCTAssertEqual(d.paragraphs[0].content[0].groups.count, 2)
        XCTAssertNil(d.insertNewline(at: Caret(paragraph: 1, path: [CaretStep(offset: 0, slot: 0)], offset: 1)))
    }

    /// 退格先选中填过内容的公式，空公式直接删掉
    func testBackspaceOnFormula() {
        var d = document([(.body, "甲$\\frac{1}{2}$"), (.body, "乙$\\frac{\\slot}{\\slot}$")])
        let selection = d.deleteBackward(at: d.end(of: 0))
        XCTAssertFalse(selection.isEmpty)
        d.delete(selection.range)
        XCTAssertEqual(d.paragraphs[0].plainText, "甲")
        let after = d.deleteBackward(at: Caret(paragraph: 1, path: [CaretStep(offset: 1, slot: 0)]))
        XCTAssertEqual(d.paragraphs[1].plainText, "乙")
        XCTAssertEqual(after.head, Caret(paragraph: 1, offset: 1))
    }

    /// 删空的槽要留下方框
    func testEmptiedSlotKeepsPlaceholder() {
        var d = document([(.body, "$\\frac{1}{2}$")])
        _ = d.deleteBackward(at: Caret(paragraph: 0, path: [CaretStep(offset: 0, slot: 0)], offset: 1))
        XCTAssertEqual(d.paragraphs[0].content, [.fraction([.slot], [.text("2", .math)])])
    }

    /// 选区跨两个槽时扩大到整个结构
    func testRangeCoversWholeStructure() {
        let a = Caret(paragraph: 0, path: [CaretStep(offset: 2, slot: 0)], offset: 1)
        let b = Caret(paragraph: 0, path: [CaretStep(offset: 2, slot: 1)], offset: 0)
        let range = CaretRange(b, a)
        XCTAssertEqual(range.start, Caret(paragraph: 0, offset: 2))
        XCTAssertEqual(range.end, Caret(paragraph: 0, offset: 3))
    }

    /// 左右键走遍每个位置，去和回经过的位置相同
    func testArrowsAreSymmetric() {
        let d = document([(.body, "甲$x^2+\\frac{a}{\\sqrt{b}}$"), (.questionTitle, "题"), (.options, "\\opt 1\\opt 2")])
        var forward = [d.start(of: 0)]
        while true {
            let next = d.moved(forward.last!, forward: true)
            if next.isSamePlace(forward.last!) { break }
            forward.append(next)
        }
        XCTAssertEqual(forward.last, d.end(of: 2))
        var back = [forward.last!]
        while true {
            let next = d.moved(back.last!, forward: false)
            if next.isSamePlace(back.last!) { break }
            back.append(next)
        }
        XCTAssertEqual(back.reversed(), forward)
    }

    /// A05 05:54：标题末尾回车回到正文；题目末尾回车是题内新段
    func testReturnChoosesNextKind() throws {
        var d = document([(.heading1, "标题"), (.questionTitle, "题"), (.answer, "答案")])
        _ = d.insertNewline(at: d.end(of: 0))
        XCTAssertEqual(d.paragraphs[1].kind, .body)
        _ = d.insertNewline(at: d.end(of: 2))
        XCTAssertEqual(d.paragraphs[3].kind, .stem)
        XCTAssertEqual(d.paragraphs[3].item, .none)
        XCTAssertEqual(d.questionRange(at: 3), 2...4)
    }

    /// EE-06-16：题干空段开头 Tab 连续插选项；空选项退格后回到题干
    func testTabMakesOptions() throws {
        var d = document([(.questionTitle, "题"), (.stem, "")])
        var c = try XCTUnwrap(d.insertOption(at: d.start(of: 1)))
        XCTAssertEqual(d.paragraphs[1].kind, .options)
        c = type("甲", .normal, &d, c)
        c = try XCTUnwrap(d.insertOption(at: c))
        XCTAssertEqual(d.paragraphs[1].content, [.option, .text("甲", .normal), .option])
        c = d.deleteBackward(at: c).head
        c = d.deleteBackward(at: c).head
        _ = d.deleteBackward(at: c)
        XCTAssertEqual(d.paragraphs[1].kind, .stem)
        XCTAssertEqual(d.paragraphs[1].content, [])
    }

    /// A03 12:47：编号段开头退格先取消编号，不合并上一段
    func testBackspaceCancelsNumberFirst() {
        var d = document([(.body, "一"), (.body, "二")])
        d.setItem(.number, in: 0...1)
        let c = d.deleteBackward(at: d.start(of: 1)).head
        XCTAssertEqual(d.paragraphs.map(\.item), [.number, .none])
        _ = d.deleteBackward(at: c)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["一二"])
    }

    /// 删掉题目段后，剩下的段落不能没有题目
    func testQuestionsAlwaysStartWithTitle() {
        var d = document([(.questionTitle, "甲"), (.stem, "干"), (.questionTitle, "乙"), (.answer, "答")])
        d.delete(CaretRange(d.end(of: 1), d.end(of: 2)))
        XCTAssertEqual(d.questionRange(at: 0), 0...2)

        var e = document([(.body, "正文"), (.questionTitle, "乙"), (.stem, "干")])
        e.delete(CaretRange(e.end(of: 0), e.end(of: 1)))
        XCTAssertEqual(e.paragraphs.map(\.kind), [.body, .questionTitle])
    }

    /// A04 16:13：空格 + 回车，从题中任意位置开始下一题
    func testNextQuestionGoesAfterWholeQuestion() throws {
        var d = document([(.questionTitle, "甲"), (.stem, "干"), (.answer, "答"), (.body, "正文")])
        let c = try XCTUnwrap(d.nextQuestion(from: 0))
        XCTAssertEqual(c.paragraph, 3)
        XCTAssertEqual(d.questionRange(at: 0), 0...2)
        XCTAssertEqual(d.questionRange(at: 3), 3...3)
        XCTAssertNil(d.nextQuestion(from: 4))
    }

    /// EE-05-06：普通粘贴学习目标样式，原样粘贴保留来源；粘贴的题是独立的新题
    func testPasteStyles() {
        var d = document([(.body, "目标")])
        var source = document([(.body, "头"), (.questionTitle, "题"), (.stem, "干")])
        for i in source.paragraphs.indices { source.paragraphs[i].style.color = "#FF0000" }
        let fragment = source.copy(CaretRange(source.start(of: 0), source.end(of: 2)))
        var kept = d
        let c = d.paste(fragment, at: d.end(of: 0))
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["目标头", "题", "干"])
        XCTAssertNotEqual(d.paragraphs[2].style.color, "#FF0000")
        XCTAssertNotEqual(d.paragraphs[1].question?.id, source.paragraphs[1].question?.id)
        XCTAssertEqual(d.questionRange(at: 1), 1...2)
        XCTAssertEqual(c, d.end(of: 2))
        _ = kept.paste(fragment, at: kept.end(of: 0), keepingStyle: true)
        XCTAssertEqual(kept.paragraphs[2].style.color, "#FF0000")
    }

    /// EE-02-03：只转换选中的部分；内容可以存成 JSON 再读回
    func testConvertAndCoding() throws {
        var d = document([(.body, "abcd$\\sqrt[3]{x}$")])
        d.convert(CaretRange(Caret(paragraph: 0, offset: 1), Caret(paragraph: 0, offset: 3)), to: .math)
        XCTAssertEqual(d.paragraphs[0].content.prefix(3), [.text("a", .normal), .text("bc", .math), .text("d", .normal)])
        let data = try JSONEncoder().encode(d.paragraphs)
        XCTAssertEqual(try JSONDecoder().decode([Paragraph].self, from: data), d.paragraphs)
    }

    /// 局部格式只写和段落不同的项；数学里直立的字不能因为改颜色变回斜体
    func testFormat() {
        var d = document([(.body, "中文$xy$")])
        var upright = TextFormat()
        upright.italic = false
        d.paragraphs[0].content = [.text("中文", .normal), .styled("e", .math, upright), .fraction([.text("a", .math)], [.text("b", .math)])]
        let all = CaretRange(d.start(of: 0), d.end(of: 0))
        d.format(all) { $0.color = "#FF0000" }
        XCTAssertEqual(d.runs(in: all).map(\.format.color), Array(repeating: "#FF0000", count: 4))
        XCTAssertEqual(d.runs(in: all)[1].format.italic, false)
        let own = d.paragraphs[0].style.color
        d.format(all) { $0.color = own }
        XCTAssertEqual(d.paragraphs[0].content, [.text("中文", .normal), .styled("e", .math, upright), .fraction([.text("a", .math)], [.text("b", .math)])])
        d.format(CaretRange(Caret(paragraph: 0, offset: 1), Caret(paragraph: 0, offset: 2))) { $0.bold = true }
        XCTAssertEqual(d.typingFormat(at: Caret(paragraph: 0, offset: 2), mode: .normal).bold, true, "接着打字跟左边")
        XCTAssertEqual(d.typingFormat(at: Caret(paragraph: 0, offset: 2), mode: .math), TextFormat(), "换了输入模式不跟")
    }
}
