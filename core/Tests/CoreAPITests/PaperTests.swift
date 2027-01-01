import XCTest
import CoreBase
@testable import CoreAPI
@testable import EduCore

/// 在编辑器里组卷：放进题库的题、挪动、拿掉
final class PaperTests: CoreTestCase {
    private func sheet(_ stems: [String]) -> String {
        let questions = stems.map { #"{"number": 1, "body": {"kind": "choice", "stem": "\#($0)", "options": [{"label": "A", "text": "甲"}, {"label": "B", "text": "乙"}], "answer": ["A"], "solution": "因为\#($0)"}}"# }
        return #"{"title": "", "subtitle": "", "sections": [{"title": "", "questions": [\#(questions.joined(separator: ","))]}], "answers": {"place": "each", "detail": "full"}}"#
    }
    /// 每道题的题干，按文档里的次序
    private func stems(_ e: Editor) -> [String] {
        var out: [String] = [], last: UUID?
        for p in e.document.paragraphs {
            if let id = p.question?.id, id != last { out.append(String(p.plainText.prefix(2))) }
            last = p.question?.id
        }
        return out
    }

    func testInsertContinues() throws {
        let e = Editor()
        XCTAssertTrue(e.set("questions.insert", sheet(["一一", "二二"])))
        XCTAssertEqual(stems(e), ["一一", "二二"])
        XCTAssertNotNil(e.document.paragraphs[0].question, "空白文档不多出一段")
        // 光标在第一道题里，新的放在它后面
        XCTAssertTrue(e.set("outline.go", "1"))
        XCTAssertTrue(e.set("questions.insert", sheet(["三三"])))
        XCTAssertEqual(stems(e), ["一一", "三三", "二二"])
        // 接着放，接在刚放的后面
        XCTAssertTrue(e.set("questions.insert", sheet(["四四"])))
        XCTAssertEqual(stems(e), ["一一", "三三", "四四", "二二"])
        XCTAssertTrue(Commands.run("edit.undo", in: e, extend: false))
        XCTAssertEqual(stems(e), ["一一", "三三", "二二"], "一次放进来的一步撤销")
        // 答案、解析跟着来
        XCTAssertEqual(e.document.paragraphs.filter { $0.kind == .analysis }.count, 3)
        XCTAssertFalse(e.set("questions.insert", "{}"))
        XCTAssertFalse(e.set("questions.insert", sheet([])))
    }
    /// 选择题、填空题各数各的，放进来、挪动、拿掉以后整份仍连着排
    func testNumbersRun() {
        func numbers(_ e: Editor) -> [String] { let n = e.document.numbering(); return e.document.paragraphs.filter { $0.kind == .questionTitle }.compactMap { n[$0.id] } }
        let fill = #"{"title": "", "sections": [{"title": "", "questions": [{"number": 1, "body": {"kind": "fill", "stem": "填空{{blank:1}}", "answer": ["1"]}}]}], "answers": {"place": "each", "detail": "full"}}"#
        let e = Editor()
        XCTAssertTrue(e.set("questions.insert", sheet(["一一", "二二"])))
        XCTAssertTrue(e.set("questions.insert", fill))
        XCTAssertTrue(e.set("questions.insert", fill))
        XCTAssertEqual(numbers(e), ["1.", "2.", "3.", "4."])
        XCTAssertTrue(e.set("questions.move", "3 0"))
        XCTAssertEqual(numbers(e), ["1.", "2.", "3.", "4."])
        XCTAssertTrue(e.set("questions.remove", "1"))
        XCTAssertEqual(numbers(e), ["1.", "2.", "3."])
    }
    /// 一份两个大题的卷，scores 是每题几分
    private func paper(_ titles: [String], _ scores: [[Double]], kind: String = "choice") throws -> Editor {
        var n = 0
        let sections = zip(titles, scores).map { title, list in
            let questions = list.map { v in n += 1; return #"{"number": \#(n), "score": \#(v), "body": {"kind": "\#(kind)", "stem": "题\#(n)"}}"# }
            return #"{"title": "\#(title)", "questions": [\#(questions.joined(separator: ","))]}"#
        }
        let json = #"{"title": "小测", "sections": [\#(sections.joined(separator: ","))], "answers": {"place": "each"}}"#
        return Editor(Settings.shared.bankKit.document(try JSONDecoder().decode(BankPaper.self, from: Data(json.utf8))).0)
    }
    private func lines(_ e: Editor) -> [String] { e.document.paragraphs.map(\.plainText).filter { !$0.isEmpty } }
    private func values(_ e: Editor) -> [Double] { let s = e.document.scores(); return e.document.paragraphs.filter { $0.kind == .questionTitle }.map { s[$0.question!.id] ?? 0 } }

    /// 分值写在卷面上，读得回来；改分值、加题、拿掉、换题以后，大题标题和副标题跟着改
    func testScores() throws {
        let e = try paper(["选择题", "解答题"], [[5, 5], [12, 14]])
        XCTAssertEqual(lines(e), ["小测", "4 题　共 36 分", "选择题（每题 5 分，共 10 分）", "题1", "题2", "解答题（共 26 分）".replacingOccurrences(of: "共 ", with: ""), "（12 分）题3", "（14 分）题4"])
        XCTAssertEqual(values(e), [5, 5, 12, 14])
        // 放进每题 5 分的大题，也给 5 分
        XCTAssertTrue(e.set("outline.go", "4"))
        XCTAssertTrue(e.set("questions.insert", sheet(["新新"])))
        XCTAssertEqual(values(e), [5, 5, 5, 12, 14])
        XCTAssertEqual(lines(e)[1], "5 题　共 41 分")
        XCTAssertEqual(lines(e)[2], "选择题（每题 5 分，共 15 分）")
        // 换题分值不变；拿掉后重算
        XCTAssertTrue(e.set("questions.replace", "3\n" + sheet(["换换"])))
        XCTAssertEqual(values(e), [5, 5, 5, 12, 14])
        XCTAssertTrue(lines(e).contains { $0.hasPrefix("（12 分）换换") })
        XCTAssertFalse(lines(e).contains { $0.hasSuffix("题3") })
        XCTAssertTrue(e.set("questions.remove", "0"))
        XCTAssertEqual(lines(e)[1...2], ["4 题　共 36 分", "选择题（每题 5 分，共 10 分）"])
        // 选择题放进解答题里，不跟着得十几分
        let other = try paper(["解答题"], [[12, 12]], kind: "solution")
        XCTAssertTrue(other.set("questions.insert", sheet(["新新"])))
        XCTAssertEqual(values(other), [12, 12, 0])
        // 改分值：不一样时写到题目前面，又一样时收回标题上；一步撤销
        XCTAssertTrue(e.set("questions.score", "6 0"))
        XCTAssertEqual(values(e), [6, 5, 12, 14])
        XCTAssertEqual(lines(e)[2], "选择题（11 分）")
        XCTAssertTrue(e.set("questions.score", "6 0 1"))
        XCTAssertEqual(lines(e)[2], "选择题（每题 6 分，共 12 分）")
        XCTAssertFalse(lines(e)[3].contains("分）"))
        XCTAssertTrue(Commands.run("edit.undo", in: e, extend: false))
        XCTAssertEqual(values(e), [6, 5, 12, 14])
        XCTAssertTrue(e.set("questions.score", "0 0 1 2 3"))
        XCTAssertEqual(values(e), [0, 0, 0, 0])
        XCTAssertEqual(lines(e)[1...2], ["4 题", "选择题"])
        for bad in ["", "5", "x 0", "5 9", "-1 0", "5 a"] { XCTAssertFalse(e.set("questions.score", bad), bad) }
        for bad in ["", "0", "9\n" + sheet(["一一"]), "0\n{}"] { XCTAssertFalse(e.set("questions.replace", bad), bad) }
    }
    /// 老师自己写的标题：数对得上的只换数字，对不上的、写在题目开头的不动
    func testOwnWords() throws {
        func check(_ title: String, _ scores: [Double], _ wanted: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let e = try paper([title], [scores])
            XCTAssertTrue(e.set("outline.go", "3"))
            XCTAssertTrue(e.set("questions.insert", sheet(["新新"])))
            XCTAssertEqual(lines(e)[2], wanted, file: file, line: line)
        }
        try check("选择题：本题共 2 小题，每小题 5 分，共 10 分", [0, 0], "选择题：本题共 3 小题，每小题 5 分，共 15 分")
        try check("选择题：本题共 8 小题，每小题 5 分，共 40 分", [0, 0], "选择题：本题共 8 小题，每小题 5 分，共 40 分")
        try check("例题", [0, 0], "例题")
        let e = try paper(["解答题"], [[0]])
        XCTAssertTrue(e.set("outline.go", "3"))
        e.type("（本题满分 12 分）")
        XCTAssertEqual(values(e), [12])
        XCTAssertTrue(e.set("questions.insert", sheet(["新新"])))
        XCTAssertEqual(lines(e)[2], "解答题")
        XCTAssertTrue(e.set("questions.score", "15 0"))
        XCTAssertTrue(lines(e).contains { $0.contains("（本题满分 15 分）") })
    }
    /// 光标在卷子标题上时放到最后，不插在标题和副标题中间
    func testInsertFromTitle() throws {
        let paper = sheet(["一一", "二二"]).replacingOccurrences(of: #""title": "", "subtitle": "", "#, with: #""title": "小测", "subtitle": "共两题", "#)
        let e = Editor(Settings.shared.bankKit.document(try JSONDecoder().decode(BankPaper.self, from: Data(paper.utf8))).0)
        XCTAssertTrue(e.set("questions.insert", sheet(["三三"])))
        XCTAssertEqual(stems(e), ["一一", "二二", "三三"])
    }
    func testInsertAfterText() {
        let e = Editor()
        e.type("大题标题")
        XCTAssertTrue(e.set("questions.insert", sheet(["一一"])))
        XCTAssertEqual(e.document.paragraphs[0].plainText, "大题标题")
        XCTAssertNil(e.document.paragraphs[0].question)
        XCTAssertEqual(stems(e), ["一一"])
    }
    func testMoveAndRemove() {
        let e = Editor()
        XCTAssertTrue(e.set("questions.insert", sheet(["一一", "二二", "三三"])))
        XCTAssertTrue(e.set("questions.move", "0 3"))
        XCTAssertEqual(stems(e), ["二二", "三三", "一一"])
        XCTAssertTrue(e.set("questions.move", "2 0"))
        XCTAssertEqual(stems(e), ["一一", "二二", "三三"])
        XCTAssertTrue(e.set("questions.move", "1 0"))
        XCTAssertEqual(stems(e), ["二二", "一一", "三三"])
        XCTAssertTrue(e.set("questions.remove", "1"))
        XCTAssertEqual(stems(e), ["二二", "三三"])
        XCTAssertTrue(e.set("questions.remove", "0"))
        XCTAssertTrue(e.set("questions.remove", "0"))
        XCTAssertEqual(e.document.paragraphs.count, 1)
        for bad in ["5", "x", "", "-1"] { XCTAssertFalse(e.set("questions.remove", bad), bad) }
        for bad in ["0 9", "9 0", "0", "a b"] { XCTAssertFalse(e.set("questions.move", bad), bad) }
    }
}
