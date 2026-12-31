import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// 出卷：显示和隐藏、批量答题框、卷末答案、分节
final class PaperTests: CoreTestCase {
    private var map: WsdMap { get throws { try JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: Self.resource("wsd.json"))) } }
    private var rules: RecognizeRules { get throws { try JSONDecoder().decode(RecognizeRules.self, from: Data(contentsOf: Self.resource("recognize.json"))) } }
    private static func resource(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("../mac-swift/app/Sources/EduEditor/Resources/\(name)")
    }

    private func p(_ kind: ParagraphKind, _ content: [Inline], _ q: QuestionRef? = nil) -> Paragraph {
        var p = Paragraph(kind: kind, content: content, style: ParagraphStyle())
        p.question = q
        if kind == .questionTitle { p.item = .number }
        return p
    }
    private func t(_ s: String) -> Inline { .text(s, .normal) }

    /// 选择、填空、判断、解答各一题
    private func paper() -> Document {
        var d = Document(name: "卷", styles: ParagraphStyleTable())
        let q = [QuestionRef(category: .one), QuestionRef(category: .two), QuestionRef(category: .two), QuestionRef(category: .three)]
        d.paragraphs = [
            p(.questionTitle, [t("下列正确的是（  ）")], q[0]), p(.options, [.option, t("甲"), .option, t("乙")], q[0]), p(.answer, [t("A")], q[0]), p(.analysis, [t("因为甲对")], q[0]),
            p(.questionTitle, [t("最大值是____，最小值是____。")], q[1]),
            p(.questionTitle, [t("空集是任何集合的子集。")], q[2]),
            p(.questionTitle, [t("求单调区间。")], q[3]), p(.answer, [t("递增")], q[3]), p(.answer, [t("递减")], q[3]), p(.space, [], q[3]),
        ]
        return d
    }

    // MARK: 答题框

    func testAddsBoxesOnlyOnce() throws {
        var d = paper(), boxes = Document.AnswerBoxes()
        XCTAssertEqual(d.addAnswerBoxes(boxes, rules: try rules), 2)
        XCTAssertEqual(d.paragraphs[0].content, [t("下列正确的是"), .choice("")])
        XCTAssertEqual(d.paragraphs[4].content.filter { if case .blank = $0 { true } else { false } }.count, 2)
        XCTAssertEqual(d.paragraphs[5].content, [t("空集是任何集合的子集。")], "没选判断框时不动")
        let once = d
        XCTAssertEqual(d.addAnswerBoxes(boxes, rules: try rules), 0)
        XCTAssertEqual(d, once)
        boxes.judges = true
        XCTAssertEqual(d.addAnswerBoxes(boxes, rules: try rules), 1)
        XCTAssertEqual(d.paragraphs[5].content, [t("空集是任何集合的子集"), .choice(""), t("。")], "括号加在句号前面")
        XCTAssertEqual(d.addAnswerBoxes(boxes, rules: try rules), 0)
        XCTAssertEqual(d.paragraphs[6].content, [t("求单调区间。")], "有答案段的解答题不当作判断题")
    }

    func testAddsBoxesToChosenQuestionsWithoutBrackets() throws {
        var d = paper()
        d.paragraphs[0].content = [t("下列正确的是")]
        let id = d.paragraphs[0].question!.id
        XCTAssertEqual(d.addAnswerBoxes(.init(), to: [id], rules: try rules), 1)
        XCTAssertEqual(d.paragraphs[0].content, [t("下列正确的是"), .choice("")])
        XCTAssertEqual(d.paragraphs[4].content, [t("最大值是____，最小值是____。")])
    }

    // MARK: 答案汇总

    private func rows(_ d: Document, _ range: ClosedRange<Int>) -> [String] { d.paragraphs[range].map { ($0.item == .label ? $0.style.numberFormat.prefix : "") + $0.plainText } }

    func testAnswerSheet() throws {
        var d = paper()
        d.paragraphs[4].content = [t("最大值是"), .fill(5, [t("3")]), t("，最小值是"), .fill(5, [t("1")])]
        d.paragraphs[5].content = [t("空集"), .choice("√")]
        var sheet = Document.AnswerSheet()
        (sheet.content, sheet.heading) = (.answers, "")
        let range = try XCTUnwrap(d.insertAnswerSheet(sheet))
        let numbers = d.numbering(), n = d.paragraphs.filter { $0.kind == .questionTitle }.map { numbers[$0.id]! }
        XCTAssertEqual(rows(d, range), [n[0] + "A", n[1] + "3，1", n[2] + "√", n[3] + "递增", "递减"])
        XCTAssertTrue(d.paragraphs[range.lowerBound].startsPage)
        XCTAssertEqual(d.answerSheetRange, range)

        // 删掉第一题以后更新，题号跟着变，不另加一份
        d.paragraphs.removeSubrange(0..<4)
        let again = try XCTUnwrap(d.insertAnswerSheet(sheet)), new = d.numbering()
        XCTAssertEqual(again.lowerBound, range.lowerBound - 4)
        XCTAssertEqual(d.paragraphs.count, again.upperBound + 1)
        XCTAssertEqual(rows(d, again).first, new[d.paragraphs[0].id]! + "3，1")
        XCTAssertTrue(d.paragraphs[again.lowerBound].startsPage, "位置照旧")

        // 汇总的段落不受隐藏影响，题目后面的藏起来
        let hidden = d.paragraphs.filter { Edition.student.state(of: $0) == .hidden }
        XCTAssertEqual(hidden.map(\.plainText), ["递增", "递减"])
    }

    func testAnswerSheetWithoutAnswers() {
        var d = paper()
        d.paragraphs.removeAll { [.answer, .analysis].contains($0.kind) }
        let before = d
        XCTAssertNil(d.insertAnswerSheet(.init()))
        XCTAssertEqual(d, before)
    }

    func testAnswerSheetInColumnsKeepsSectionBefore() throws {
        var d = paper(), sheet = Document.AnswerSheet()
        sheet.columns = 2
        d.paragraphs.append(p(.body, [t("附录")]))
        let range = try XCTUnwrap(d.insertAnswerSheet(sheet, at: d.paragraphs.count - 1))
        XCTAssertEqual(d.paragraphs[range.lowerBound].plainText, "参考答案")
        XCTAssertEqual(d.section(at: range.lowerBound)?.columns, 2)
        XCTAssertNil(d.section(at: 0))
        XCTAssertNil(d.section(at: d.paragraphs.count - 1)?.columns, "后面换回原来的栏数")
        // 插在题目中间时放到这道题后面
        var other = paper()
        let place = try XCTUnwrap(other.insertAnswerSheet(sheet, at: 2))
        XCTAssertEqual(place.lowerBound, 4)
    }

    // MARK: 显示和隐藏

    func testEditionStates() {
        var e = Edition(answers: .blank, analysis: .hidden)
        let d = paper()
        XCTAssertEqual(d.paragraphs[0...3].map(e.state), [.shown, .shown, .blank, .hidden])
        XCTAssertTrue(e.hidesAnswers)
        e.kinds = [.init(d.paragraphs[0])]
        XCTAssertEqual(e.state(of: d.paragraphs[0]), .hidden)
        XCTAssertEqual(e.state(of: d.paragraphs[4]), .shown, "别的题类不受影响")
        XCTAssertEqual([Edition.teacher, .student, e].map(\.title), ["教师卷", "学生卷", "自选内容"])
    }

    func testEditionFlagsRoundTrip() {
        for answers in Edition.Part.allCases { for analysis in Edition.Part.allCases { for space in Edition.Part.allCases {
            var e = Edition(answers: answers, analysis: analysis, space: space)
            e.kinds = [.init(kind: .stem, category: .two, level: 1), .init(kind: .heading1), .init(kind: .body, level: 2)]
            let flags = e.flags(exam: 0x20, space: 0x41)
            XCTAssertEqual(flags.exam & ~0x1e, 0x20)
            XCTAssertEqual(flags.space & ~0x18, 0x41)
            XCTAssertEqual(Edition(exam: flags.exam, space: flags.space, table: e.table), e)
        } } }
        // EE「隐藏类似段落」用在正文上时写出的表
        var body = Edition(); body.kinds = [.init(kind: .body)]
        XCTAssertEqual(body.table, [1] + [UInt8](repeating: 0, count: 31))
    }

    // MARK: 分节

    private func booklet() -> Document {
        var d = Document(name: "分节", styles: ParagraphStyleTable())
        d.paragraphs = ["封面", "第一章", "正文", "答案", "一", "附录"].map { p(.body, [t($0)]) }
        d.breakSection(at: 1)
        d.changeSection(at: 0) { ($0.header, $0.footer) = (.init(), .init()) }
        d.changeSection(at: 2) { s in
            (s.startNumber, s.margins, s.isMirrored) = (1, [35, 25, 15, 25], true)
            s.header = PageSection.RunningText("奇数 {卷名}", first: "", even: "偶数", side: .outer, hasRule: true).running(isHeader: true)
            s.footer = PageSection.RunningText("第 {页码} 页，共 {总页数} 页").running(isHeader: false)
        }
        d.breakSection(at: 3)
        d.changeSection(at: 4) { s in
            (s.columns, s.columnGap, s.startsOn) = (2, 8, .odd)
            (s.number, s.footer) = (.init(text: "- {页码} -", side: .outer, hidesFirst: true, gap: 12, inset: 3, size: 12), .init())
        }
        d.breakSection(at: 5)
        d.changeSection(at: 5) { ($0.columns, $0.number) = (nil, nil) }
        return d
    }

    func testSectionEditing() {
        var d = booklet()
        XCTAssertEqual(d.sectionStarts, [0, 1, 3, 5])
        XCTAssertEqual(d.section(at: 4)?.margins, [35, 25, 15, 25], "新的一节照旧用前一节的边距")
        XCTAssertNil(d.section(at: 4)?.startNumber)
        d.joinSection(at: 4)
        XCTAssertEqual(d.sectionStarts, [0, 1, 5])
        XCTAssertNil(d.section(at: 4)?.columns)
        XCTAssertEqual(PageSection().firstNumber(after: 3), 4)
        var s = PageSection()
        s.startsOn = .odd
        XCTAssertEqual([s.firstNumber(after: 3), s.firstNumber(after: 4)], [5, 5])
        s.startNumber = 2
        XCTAssertEqual(s.firstNumber(after: 9), 3)
    }

    /// 删掉一节的第一段，后面一段接着用这节的设置；退格并进上一节才算去掉分节
    func testDeletingFirstParagraphKeepsSection() {
        let d = booklet(), name = d.paragraphs[1].section
        func end(_ i: Int) -> Caret { Caret(paragraph: i, offset: d.paragraphs[i].content.length) }
        var a = d
        a.delete(CaretRange(end(0), end(1)))
        XCTAssertEqual(a.paragraphs[1].plainText, "正文")
        XCTAssertEqual(a.paragraphs[1].section, name)
        XCTAssertTrue(a.paragraphs[1].startsPage)
        var b = d
        b.paragraphs[1].content = []
        _ = b.deleteForward(at: Caret(paragraph: 1))
        XCTAssertEqual(b.paragraphs[1].section, name)
        b = d
        b.paragraphs[1].content = []
        _ = b.deleteBackward(at: Caret(paragraph: 2))
        XCTAssertEqual(b.paragraphs[1].section, name)
        var c = d
        _ = c.deleteBackward(at: Caret(paragraph: 1))
        XCTAssertEqual(c.paragraphs[0].plainText, "封面第一章")
        XCTAssertNil(c.paragraphs[1].section)
        XCTAssertEqual(c.sectionStarts, [0, 2, 4])
    }

    func testRunningTextRoundTrip() {
        for text in [PageSection.RunningText("甲"), .init("甲", first: "", side: .left, hasRule: true), .init("甲", first: "首", even: "乙", side: .outer), .init("甲", side: .inner)] {
            XCTAssertEqual(PageSection.RunningText(text.running(isHeader: true)), text)
            XCTAssertEqual(PageSection.RunningText(text.running(isHeader: false)), text)
        }
        XCTAssertTrue(PageSection.RunningText("甲", first: "").running(isHeader: true).hidesFirst)
    }

    /// 分节写进 .wsd，再读回来，改一处再写一次
    func testSectionsInWsd() throws {
        let map = try map, d = booklet()
        var back = try Document.wsd(d.wsdData(map: map), name: "分节", map: map)
        XCTAssertEqual(back.sectionStarts, [0, 1, 3, 5])
        XCTAssertEqual(back.paragraphs.map(\.plainText), d.paragraphs.map(\.plainText))
        let body = try XCTUnwrap(back.section(at: 2)), answers = try XCTUnwrap(back.section(at: 3)), last = try XCTUnwrap(back.section(at: 5))
        XCTAssertEqual(back.section(at: 0)?.header, .init())
        XCTAssertEqual(body.margins, [35, 25, 15, 25])
        XCTAssertEqual(body.isMirrored, true)
        XCTAssertEqual(body.startNumber, 1)
        XCTAssertEqual(body.header.flatMap(PageSection.RunningText.init), .init("奇数 分节", first: "", even: "偶数", side: .outer, hasRule: true))
        XCTAssertEqual(body.footer.flatMap(PageSection.RunningText.init)?.text, "第 {页码} 页，共 {总页数} 页")
        XCTAssertEqual([answers.columns ?? 1, last.columns ?? 1], [2, 1])
        XCTAssertEqual(answers.startsOn, .odd)
        XCTAssertNil(answers.header)
        XCTAssertEqual(answers.number?.text, "- {页码} -")
        XCTAssertEqual(answers.number?.side, .outer)
        XCTAssertEqual(answers.number?.hidesFirst, true)
        XCTAssertNil(last.number)

        // 不改时照抄
        XCTAssertEqual(try back.wsdData(), back.source!.data)
        // 改设置、去掉一节、再加一节
        back.changeSection(at: 2) { $0.startNumber = 7; $0.margins = nil }
        back.joinSection(at: 5)
        back.paragraphs.insert(p(.body, [t("前言")]), at: 1)
        back.breakSection(at: 1)
        let third = try Document.wsd(back.wsdData(), name: "分节", map: map)
        XCTAssertEqual(third.sectionStarts, [0, 1, 2, 4])
        XCTAssertEqual(third.paragraphs.map(\.plainText), ["封面", "前言", "第一章", "正文", "答案", "一", "附录"])
        XCTAssertEqual(third.section(at: 2)?.startNumber, 7)
        XCTAssertNil(third.section(at: 2)?.margins)
        XCTAssertEqual(third.section(at: 4)?.margins, [35, 25, 15, 25])
    }

    /// 起始页码、从奇数页开始、奇偶页眉和首页不显示写进 Word
    func testSectionsInWord() throws {
        var d = booklet()
        d.page.header = "整份文档的页眉"
        let zip = try Unzip(d.docx().data)
        func file(_ name: String) throws -> String? { try zip.file(name).map { String(decoding: $0, as: UTF8.self) } }
        let body = try XCTUnwrap(file("word/document.xml"))
        let parts = body.components(separatedBy: "<w:sectPr>").dropFirst().map { $0.components(separatedBy: "</w:sectPr>")[0] }
        XCTAssertEqual(parts.count, 4)
        XCTAssertTrue(parts[1].contains(#"<w:pgNumType w:start="1"/><w:cols"#))
        XCTAssertFalse(parts[0].contains("pgNumType") || parts[2].contains("pgNumType"))
        XCTAssertTrue(parts[2].contains(#"<w:type w:val="oddPage"/>"#))
        XCTAssertTrue(parts[2].contains(#"<w:cols w:num="2""#))
        XCTAssertTrue(parts[1].contains("<w:titlePg/>"))
        XCTAssertTrue(try XCTUnwrap(file("word/settings.xml")).contains("<w:evenAndOddHeaders/>"))
        let headers = try (1...40).compactMap { try file("word/header\($0).xml") }
        XCTAssertTrue(headers.contains { $0.contains("奇数") } && headers.contains { $0.contains("偶数") })
        XCTAssertFalse(headers.contains { $0.contains("奇数") && $0.contains("整份文档的页眉") })
    }

    func testEditionInFiles() throws {
        let map = try map
        var d = booklet()
        d.edition = Edition(answers: .blank, analysis: .hidden, space: .blank)
        d.edition.kinds = [.init(kind: .body)] // 新文档原来没有「隐藏类似段落」的表
        var back = try Document.wsd(d.wsdData(map: map), name: "分节", map: map)
        XCTAssertEqual(back.edition, d.edition)
        back.edition = .all
        XCTAssertEqual(try Document.wsd(back.wsdData(), name: "", map: map).edition, .all)
    }

    /// 只留答题空间的题，写成 EE 的留白段落
    func testAnswerSpaceBecomesBlankParagraph() throws {
        let map = try map
        var d = paper()
        for i in 4...4 { d.paragraphs[i].question?.answerSpace = 30 }
        let back = try Document.wsd(d.wsdData(map: map), name: "", map: map)
        XCTAssertEqual(back.paragraphs[5].kind, .space)
        XCTAssertEqual(back.paragraphs[5].style.minimumHeight, 30 * 72 / 25.4, accuracy: 0.1)
        XCTAssertEqual(back.paragraphs[5].question?.id, back.paragraphs[4].question?.id)
    }
}
