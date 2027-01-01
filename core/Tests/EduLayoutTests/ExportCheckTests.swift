import CoreBase
import HostMac
import XCTest
@testable import EduCore
@testable import EduLayout

final class ExportCheckTests: CoreTestCase {
    private let engine = LayoutEngine()

    private func doc(_ paragraphs: [Paragraph], edition: Edition = .all) -> Document {
        var d = Document(name: "测", paragraphs: paragraphs, styles: ParagraphStyleTable())
        d.edition = edition
        return d
    }

    private func body(_ text: String) -> Paragraph {
        Paragraph(kind: .body, content: text.isEmpty ? [] : [.text(text, .normal)], style: ParagraphStyle())
    }

    private func questionTitle(_ text: String, id: UUID = UUID(), start: Int? = nil, level: Int = 0, prefix: String = "", continues: Bool? = nil, extra: [Inline] = []) -> Paragraph {
        var style = ParagraphStyle()
        style.numberFormat.prefix = prefix
        style.numberFormat.continues = continues
        var p = Paragraph(kind: .questionTitle, content: (text.isEmpty ? [] : [.text(text, .normal)]) + extra, style: style)
        p.question = QuestionRef(id: id, category: .one)
        p.item = .number
        p.level = level
        p.startNumber = start
        return p
    }

    private func answerPara(_ text: String, id: UUID) -> Paragraph {
        var p = Paragraph(kind: .answer, content: [.text("【答案】" + text, .normal)], style: ParagraphStyle())
        p.question = QuestionRef(id: id, category: .one)
        return p
    }

    private func validPng() -> Data {
        Host.services.png([.fill(DrawPath(rect: CGRect(x: 0, y: 0, width: 12, height: 12)), Color(red: 0.2, green: 0.3, blue: 0.6), .winding)], width: 12, height: 12) ?? Data()
    }

    private func run(_ document: Document, edition: Edition? = nil, layoutEdition: Edition? = nil, writingHints: Set<Int> = []) -> [ExportIssue] {
        let laid = engine.layout(document, edition: layoutEdition ?? edition ?? document.edition)
        return ExportCheck.check(document: document, layout: laid, edition: edition, layoutEdition: layoutEdition, writingHints: writingHints)
    }

    // MARK: 1. 缺字形

    func testMissingGlyphReportedAndMergedPerParagraph() {
        // 同一段多个未分配/私用区缺字合成一条严重问题
        let d = doc([body("正常文字\u{E123}和\u{0378}还有\u{E123}")])
        let issues = run(d).filter { $0.kind == .missingGlyph }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .severe)
        XCTAssertEqual(issues[0].paragraph, 0)
        XCTAssertTrue(issues[0].message.contains("\u{E123}"))
        XCTAssertTrue(issues[0].message.contains("\u{0378}"))
    }

    func testCommonChineseAndMathNoMissingGlyph() {
        let math = engine.markup.parse("已知 $x^2 + \\frac{1}{2} \\le \\pi$，且 $\\sum_{i=1}^{n} a_i \\ne 0$（　　）。")
        let d = doc([Paragraph(kind: .body, content: math, style: ParagraphStyle())])
        XCTAssertTrue(run(d).filter { $0.kind == .missingGlyph }.isEmpty)
    }

    func testMissingGlyphInHiddenStudentAnswerNotReported() {
        let id = UUID()
        let q = questionTitle("请选择正确项", id: id, extra: [.choice("\u{E123}")])
        let ans = answerPara("\u{0378}", id: id)
        let d = doc([q, ans], edition: .student)
        // 复用教师卷排版结果检查学生卷，隐藏答案里的缺字不报
        let issues = run(d, edition: .student, layoutEdition: .all).filter { $0.kind == .missingGlyph }
        XCTAssertTrue(issues.isEmpty)
    }

    // MARK: 2. 图片与图形损坏或宽高为零

    func testEmptyPictureDataReportedAsSevere() {
        var d = doc([Paragraph(kind: .body, content: [.figure("图1")], style: ParagraphStyle())])
        var fig = Figure(width: 80, height: 60)
        fig.pictures = [.init(name: "空图", frame: [0, 0, 80, 60])]
        d.figures["图1"] = fig
        d.pictures["空图"] = Data()
        let issues = run(d).filter { $0.kind == .brokenPicture }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .severe)
        XCTAssertEqual(issues[0].paragraph, 0)
    }

    func testCorruptPictureDataReportedAsSevere() {
        var d = doc([Paragraph(kind: .body, content: [.figure("图1")], style: ParagraphStyle())])
        var fig = Figure(width: 80, height: 60)
        fig.pictures = [.init(name: "坏图", frame: [0, 0, 80, 60])]
        d.figures["图1"] = fig
        d.pictures["坏图"] = Data([0x01, 0x02, 0x03, 0x04])
        let issues = run(d).filter { $0.kind == .brokenPicture }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .severe)
    }

    func testZeroSizeFigureReportedAsSevere() {
        var d = doc([Paragraph(kind: .body, content: [.figure("零图")], style: ParagraphStyle())])
        d.figures["零图"] = Figure(width: 0, height: 50)
        let issues = run(d).filter { $0.kind == .brokenPicture }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .severe)
    }

    func testZeroSizePictureFrameReportedAsSevere() {
        var d = doc([Paragraph(kind: .body, content: [.figure("图框零")], style: ParagraphStyle())])
        var fig = Figure(width: 80, height: 60)
        fig.pictures = [.init(name: "正常图", frame: [0, 0, 80, 0])]
        d.figures["图框零"] = fig
        d.pictures["正常图"] = validPng()
        let issues = run(d).filter { $0.kind == .brokenPicture }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .severe)
    }

    func testMissingFigureEntryReportedAsSevere() {
        let d = doc([Paragraph(kind: .body, content: [.figure("不存在的图")], style: ParagraphStyle())])
        let issues = run(d).filter { $0.kind == .brokenPicture }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .severe)
    }

    func testValidPictureAndShapeNotReported() {
        let png = validPng()
        XCTAssertFalse(png.isEmpty)
        var d = doc([Paragraph(kind: .body, content: [.figure("好图")], style: ParagraphStyle())])
        var fig = Figure(width: 60, height: 40, shapes: [.init(kind: .line, points: [[0, 20], [60, 20]])])
        fig.pictures = [.init(name: "正常图", frame: [0, 0, 60, 40])]
        d.figures["好图"] = fig
        d.pictures["正常图"] = png
        XCTAssertTrue(run(d).filter { $0.kind == .brokenPicture }.isEmpty)
    }

    // MARK: 3. 模板未填完

    func testUnfinishedHintsMergedIntoOneNotice() {
        let id = UUID()
        let title = Paragraph(kind: .bigTitle, content: [], style: ParagraphStyle())
        let emptyQ = questionTitle("", id: id, extra: [.choice("")])
        let emptyAns = answerPara("", id: id)
        let d = doc([title, emptyQ, emptyAns])
        let issues = run(d, writingHints: [0]).filter { $0.kind == .unfinished }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .notice)
        XCTAssertEqual(issues[0].paragraph, 0)
        XCTAssertTrue(issues[0].message.contains("3 处"))
    }

    func testStudentChoiceBracketsNotReportedAsUnfinished() {
        let id = UUID()
        let q1 = questionTitle("下列正确的是（　　）", id: id)
        let id2 = UUID()
        let q2 = questionTitle("下列错误的是", id: id2, extra: [.choice("")])
        let d = doc([q1, q2], edition: .student)
        XCTAssertTrue(run(d).filter { $0.kind == .unfinished }.isEmpty)
    }

    func testHiddenEmptyAnswerNotReportedInStudentEdition() {
        let id = UUID()
        let q = questionTitle("求证三角形全等。", id: id)
        let emptyAns = answerPara("", id: id)
        let d = doc([q, emptyAns], edition: .student)
        XCTAssertTrue(run(d).filter { $0.kind == .unfinished }.isEmpty)
    }

    // MARK: 4. 教师卷缺少答案

    func testMissingAnswersReportedInTeacherEdition() {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let d = doc([
            questionTitle("第一题", id: id1), answerPara("A", id: id1),
            questionTitle("第二题", id: id2), answerPara("", id: id2),
            questionTitle("第三题", id: id3),
        ], edition: .teacher)
        let issues = run(d).filter { $0.kind == .missingAnswer }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .notice)
        XCTAssertEqual(issues[0].paragraph, 2)
        XCTAssertEqual(issues[0].question, "2")
        XCTAssertTrue(issues[0].message.contains("2、3"))
    }

    func testMissingAnswersNotReportedInStudentEdition() {
        let id = UUID()
        let d = doc([questionTitle("第一题", id: id)], edition: .student)
        XCTAssertTrue(run(d).filter { $0.kind == .missingAnswer }.isEmpty)
    }

    func testChoiceAndFillAnswersCountAsAnswered() {
        let id1 = UUID(), id2 = UUID()
        let d = doc([
            questionTitle("选择题", id: id1, extra: [.choice("B")]),
            questionTitle("填空题", id: id2, extra: [.fill(6, [.text("42", .normal)])]),
        ], edition: .teacher)
        XCTAssertTrue(run(d).filter { $0.kind == .missingAnswer }.isEmpty)
    }

    // MARK: 5. 题号重复或跳号

    func testQuestionNumberJumpReported() {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let d = doc([
            questionTitle("题一", id: id1), answerPara("1", id: id1),
            questionTitle("题二", id: id2), answerPara("2", id: id2),
            questionTitle("题四", id: id3, start: 4), answerPara("4", id: id3),
        ])
        let issues = run(d).filter { $0.kind == .questionNumber }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .notice)
        XCTAssertEqual(issues[0].paragraph, 4)
        XCTAssertEqual(issues[0].question, "4")
        XCTAssertTrue(issues[0].message.contains("跳号"))
    }

    func testQuestionNumberDuplicateReported() {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let d = doc([
            questionTitle("题一", id: id1), answerPara("1", id: id1),
            questionTitle("题二", id: id2), answerPara("2", id: id2),
            questionTitle("又题二", id: id3, start: 2), answerPara("2", id: id3),
        ])
        let issues = run(d).filter { $0.kind == .questionNumber }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .notice)
        XCTAssertTrue(issues[0].message.contains("重复"))
    }

    func testExamplesVariantsAndManualHeadingsNotReported() {
        let idEx = UUID(), idVar = UUID(), id1 = UUID(), id2 = UUID()
        let h1 = Paragraph(kind: .heading1, content: [.text("一、例题讲解", .normal)], style: ParagraphStyle())
        let h2 = Paragraph(kind: .smallTitle, content: [.text("3. 拓展思考", .normal)], style: ParagraphStyle())
        let d = doc([
            h1,
            questionTitle("例题一", id: idEx, level: 1, prefix: "例"), answerPara("解", id: idEx),
            questionTitle("变式一", id: idVar, level: 2, prefix: "变式"), answerPara("解", id: idVar),
            h2,
            questionTitle("练习一", id: id1, start: 15), answerPara("A", id: id1),
            questionTitle("练习二", id: id2), answerPara("B", id: id2),
        ])
        XCTAssertTrue(run(d).filter { $0.kind == .questionNumber }.isEmpty)
    }

    func testRestartingSectionWithExplicitNonContinueNotReported() {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let h1 = Paragraph(kind: .heading1, content: [.text("一、选择题", .normal)], style: ParagraphStyle())
        let h2 = Paragraph(kind: .heading1, content: [.text("二、填空题", .normal)], style: ParagraphStyle())
        let d = doc([
            h1,
            questionTitle("选一", id: id1), answerPara("A", id: id1),
            questionTitle("选二", id: id2), answerPara("B", id: id2),
            h2,
            questionTitle("填一", id: id3, start: 1, continues: false), answerPara("1", id: id3),
        ])
        XCTAssertTrue(run(d).filter { $0.kind == .questionNumber }.isEmpty)
    }

    // MARK: 6. 超出纸面

    func testWideTableOverflowReported() {
        var table = Table(rows: 1, columns: 2, width: 560, height: 24, style: ParagraphStyle())
        // 固定列宽的表格略超版心且右边距很窄时，实际画出区域超出 A4 纸右边（595.28pt）
        table.origin = "wsd"
        table.widths = [280, 280]
        let p = Paragraph(kind: .body, content: [.table(table)], style: ParagraphStyle())
        var d = doc([p])
        d.page.left = 20
        d.page.right = 2
        let issues = run(d).filter { $0.kind == .overflow }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.severity, .notice)
        XCTAssertTrue(issues.first?.message.contains("表格") == true)
    }

    func testTallTableRowOverflowReported() {
        let table = Table(rows: 1, columns: 1, width: 200, height: 900, style: ParagraphStyle())
        let d = doc([Paragraph(kind: .body, content: [.table(table)], style: ParagraphStyle())])
        let issues = run(d).filter { $0.kind == .overflow }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.severity, .notice)
        XCTAssertTrue(issues.first?.message.contains("表格") == true)
    }

    func testFloatingFigureOverflowReported() {
        var fig = Figure(width: 120, height: 80, shapes: [.init(kind: .rect, points: [[0, 0], [120, 80]])])
        fig.offset = [560, 0]
        fig.side = .left
        var d = doc([Paragraph(kind: .body, content: [.text("旁白", .normal), .figure("超图")], style: ParagraphStyle())])
        d.figures["超图"] = fig
        let issues = run(d).filter { $0.kind == .overflow }
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].severity, .notice)
    }

    func testTextBoxOverflowReported() {
        var fig = Figure(width: 100, height: 60)
        fig.texts = [Figure.TextBox(frame: [520, 0, 120, 40], paragraphs: [body("超出的文本框")])]
        var d = doc([Paragraph(kind: .body, content: [.figure("超框")], style: ParagraphStyle())])
        d.figures["超框"] = fig
        let issues = run(d).filter { $0.kind == .overflow }
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(issues[0].message.contains("文本框"))
    }

    func testContentInsidePaperNotReportedAsOverflow() {
        let table = Table(rows: 2, columns: 3, width: 360, height: 24, style: ParagraphStyle())
        var fig = Figure(width: 100, height: 60, shapes: [.init(kind: .rect, points: [[0, 0], [100, 60]])])
        fig.texts = [Figure.TextBox(frame: [10, 10, 80, 30], paragraphs: [body("框内")])]
        var d = doc([
            Paragraph(kind: .body, content: [.table(table)], style: ParagraphStyle()),
            Paragraph(kind: .body, content: [.figure("内图")], style: ParagraphStyle()),
        ])
        d.figures["内图"] = fig
        XCTAssertTrue(run(d).filter { $0.kind == .overflow }.isEmpty)
    }

    // MARK: 7. 性能测试（200 页，调试版 1 秒以内；平时约 0.3 秒，用户用的优化版更快）

    func testPerformanceOn200Pages() {
        var paras: [Paragraph] = []
        paras.reserveCapacity(9200)
        for n in 1...2300 {
            let id = UUID()
            paras.append(questionTitle("第\(n)题：已知函数 f(x) = x + \(n)，求 f(1) 的值。", id: id))
            var stem = Paragraph(kind: .stem, content: [.text("说明：这是用于检验长卷性能的补充题干文字，长度足以占满一整行。", .normal)], style: ParagraphStyle())
            stem.question = QuestionRef(id: id, category: .one)
            paras.append(stem)
            paras.append(answerPara("\(n + 1)", id: id))
            paras.append(body("解析步骤：将 x = 1 代入表达式即可直接得到结果 \(n + 1)。"))
        }
        let d = doc(paras, edition: .teacher)
        let laid = engine.layout(d, edition: .teacher)
        XCTAssertGreaterThanOrEqual(laid.pages.count, 200)

        // 别的程序正忙时会慢一点，取三次里最快的
        var issues: [ExportIssue] = [], elapsed = Double.infinity
        for _ in 0..<3 {
            let start = CFAbsoluteTimeGetCurrent()
            issues = ExportCheck.check(document: d, layout: laid, edition: .teacher, layoutEdition: .teacher)
            elapsed = min(elapsed, CFAbsoluteTimeGetCurrent() - start)
        }
        XCTAssertTrue(issues.isEmpty, "意外报出：\(issues)")
        XCTAssertLessThan(elapsed, 1, "200 页文档（\(laid.pages.count) 页）检查耗时 \(elapsed) 秒，超过 1 秒上限")
    }
}
