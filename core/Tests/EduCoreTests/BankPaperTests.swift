import CoreBase
@testable import EduCore
import XCTest

final class BankPaperTests: CoreTestCase {
    private var kit: BankKit { BankKit(markup: Markup(symbols: ["le": "≤", "pi": "π"]), styles: ParagraphStyleTable(), rules: nil, page: PageSetup()) }
    private func paper(_ body: String, _ more: String = "") throws -> BankPaper {
        try JSONDecoder().decode(BankPaper.self, from: Data(("{\"sections\":[{\"title\":\"\",\"questions\":[{\"body\":" + body + "}]}]" + more + "}").utf8))
    }

    /// 改题时打开再取回，没动过的每一项都和原来一样
    func testEditingKeepsEverything() throws {
        let body = #"{"kind":"solution","stem":"已知 $x>0$。\n\n第二段**重点**\n\n| $x$ | 1 |\n|---|---|\n| $y$ | 2 |","answer":"$1$","solution":"略","parts":[{"stem":"求 $x$","answer":"$2$","solution":""},{"stem":"说明","answer":"","solution":"因为"}]}"#
        let paper = try paper(body, ",\"isEditing\":true"), (document, paths) = kit.document(paper), q = paper.sections[0].questions[0].body
        let changes = Dictionary(uniqueKeysWithValues: kit.changes(in: document, paths, q).map { ($0.path.joined(separator: "/"), $0.text) })
        XCTAssertEqual(changes["stem"], "已知 $x>0$。\n\n第二段\\textbf{重点}\n\n| $x$ | 1 |\n|---|---|\n| $y$ | 2 |")
        XCTAssertEqual(changes["parts/0/stem"], "求 $x$")
        XCTAssertEqual(changes["parts/0/answer"], "$2$")
        XCTAssertEqual(changes["parts/0/solution"], "")
        XCTAssertEqual(changes["parts/1/solution"], "因为")
    }
    /// 回车分出来的段落算在原来那一项里；选项加一个、删光都认得
    func testEditedParagraphs() throws {
        let paper = try paper(#"{"kind":"choice","stem":"选（　　）","options":[{"label":"A","text":"$1$"},{"label":"B","text":"$2$"}],"answer":["A"],"solution":"甲"}"#, ",\"isEditing\":true")
        var (document, paths) = kit.document(paper)
        let i = document.paragraphs.firstIndex { $0.kind == .analysis }!
        document.paragraphs.insert(Paragraph(kind: .analysis, content: [.text("乙", .normal)], style: ParagraphStyle()), at: i + 1)
        let o = document.paragraphs.firstIndex { $0.kind == .options }!
        document.paragraphs[o].content += [.option, .text("丙", .normal)]
        let changes = kit.changes(in: document, paths, paper.sections[0].questions[0].body)
        XCTAssertEqual(changes.first { $0.path == ["solution"] }?.text, "甲\n\n乙")
        XCTAssertEqual(changes.first { $0.path == ["options"] }?.options, ["$1$", "$2$", "丙"])
        XCTAssertEqual(changes.first { $0.path == ["answer"] }?.text, "A")
    }
    /// 题号跨题型连着编，答案放哪各有各的样子
    func testNumbersAndAnswers() throws {
        func make(_ place: String, _ detail: String = "full") throws -> Document {
            let one = #"{"body":{"kind":"choice","stem":"甲","options":[{"label":"A","text":"1"},{"label":"B","text":"2"}],"answer":["B"],"solution":"长","brief":"短"}}"#
            let two = #"{"body":{"kind":"fill","stem":"乙{{blank:1}}","blanks":[{"answer":"$3$"}],"solution":"丁"},"lines":4}"#
            let json = "{\"title\":\"卷\",\"answers\":{\"place\":\"\(place)\",\"detail\":\"\(detail)\"},\"sections\":[{\"title\":\"选择\",\"questions\":[\(one),\(one)]},{\"title\":\"填空\",\"questions\":[\(two)]}]}"
            return kit.document(try JSONDecoder().decode(BankPaper.self, from: Data(json.utf8))).0
        }
        let none = try make("none")
        XCTAssertFalse(none.paragraphs.contains { $0.kind == .answer || $0.kind == .analysis })
        XCTAssertTrue(none.edition.isStudent)
        XCTAssertEqual(none.paragraphs.first { $0.question?.category == .two }?.startNumber, 3)
        let each = try make("each", "brief")
        XCTAssertEqual(each.paragraphs.filter { $0.kind == .analysis }.map(\.plainText), ["【解析】短", "【解析】短", "【解析】丁"])
        let end = try make("end"), at = end.paragraphs.firstIndex { $0.startsPage }!
        XCTAssertEqual(end.paragraphs[at].plainText, "参考答案")
        XCTAssertFalse(end.paragraphs[..<at].contains { $0.kind == .answer })
        XCTAssertTrue(end.paragraphs[at...].contains { $0.style.numberFormat.prefix.hasPrefix("3") })
        // 只要答案，几道题的排成表
        XCTAssertTrue(try make("only", "answer").paragraphs.contains { if case .table = $0.content.first { true } else { false } })
        XCTAssertFalse(try make("only").paragraphs.contains { $0.kind == .questionTitle })
    }

    func testSvg() throws {
        let svg = ##"<svg viewBox="10 0 100 50"><defs><path id="a" d="M0 0h4v4z"/></defs><g stroke="#222" fill="none" transform="translate(10 0) scale(2)"><path d="M0 0 l5 5-3-1q1 1 2 0" stroke-width="1.5"/><use href="#a" x="3" y="1"/></g><circle cx="20" cy="20" r="5" style="fill:rgb(255,0,0)"/><text x="60" y="30" font-size="12">O</text><image/></svg>"##
        let figure = try XCTUnwrap(Svg.figure(Data(svg.utf8)))
        XCTAssertEqual([figure.width, figure.height], [100, 50])
        XCTAssertEqual(figure.shapes.count, 3)
        XCTAssertTrue(figure.shapes[0].path!.hasPrefix("M 0.0 0.0 L 10.0 10.0 L 4.0 8.0 C"), figure.shapes[0].path!)
        XCTAssertEqual(figure.shapes[0].width, 3)
        XCTAssertTrue(figure.shapes[1].path!.hasPrefix("M 6.0 2.0 L 14.0 2.0"), figure.shapes[1].path!)
        XCTAssertEqual(figure.shapes[2].fill, "#FF0000")
        XCTAssertEqual(figure.texts?.first?.frame[0], 50)
        XCTAssertEqual(figure.isPartial, true)
        XCTAssertNil(Svg.figure(Data("<html/>".utf8)))
        // 半圆弧从 (0,0) 到 (10,0)，最低点在 (5,±5)
        guard case .curve(_, _, let middle)? = Svg.steps("M0 0a5 5 0 01 10 0").dropFirst().first else { return XCTFail() }
        XCTAssertEqual(middle[0], 5, accuracy: 1e-9)
        XCTAssertEqual(middle[1], -5, accuracy: 1e-9)
    }
    func testChemistry() {
        let text = Markup().parse("$\\ce{2H2O + Ca^2+ -> CO2 ^}$")
        XCTAssertEqual(text.filter { if case .script = $0 { true } else { false } }.count, 3)
        XCTAssertEqual(text.map(\.plainText).joined().filter { $0 != " " }, "2H₂O+Ca^2+→CO₂↑")
    }
    /// 画的图形整个存起来，取出来一样；收试题时文字、选项、答案、旁边的图都在
    func testCollect() throws {
        var document = Document(name: "", paragraphs: [], styles: ParagraphStyleTable())
        let one = QuestionRef(category: .one), two = QuestionRef(category: .two)
        func add(_ kind: ParagraphKind, _ content: [Inline], _ q: QuestionRef? = nil, figure: String? = nil) { var p = Paragraph(kind: kind, content: content, style: ParagraphStyle()); p.question = q; p.figure = figure; document.paragraphs.append(p) }
        var figure = Figure(width: 60, height: 40, shapes: [Figure.Shape(kind: .line, points: [[0, 0], [60, 40]])])
        figure.pictures = [Figure.Picture(name: "p", frame: [0, 0, 9, 9])]
        document.figures["图"] = figure
        document.pictures["p"] = Data([1, 2, 3])
        add(.bigTitle, [.text("小测", .normal)])
        add(.heading1, [.text("选择题", .normal)])
        add(.questionTitle, [.text("甲", .normal), .choice("")], one, figure: "图")
        add(.options, [.option, .text("1", .normal), .tab, .option, .text("2", .normal)], one)
        add(.answer, [.text("【答案】B", .normal)], one)
        add(.questionTitle, [.text("乙", .normal), .blank(6)], two)
        add(.stem, [.text("丙", .normal), .blank(6)], two)
        let out = kit.collect(document)
        XCTAssertEqual(out.title, "小测")
        XCTAssertEqual(out.questions.map(\.stem), ["![](asset:图)甲（　　）", "乙{{blank:1}}\n\n丙{{blank:2}}"])
        XCTAssertEqual(out.questions[0].options, ["1", "2"])
        XCTAssertEqual([out.questions[0].answer, out.questions[0].section], ["B", "选择题"])
        XCTAssertEqual(kit.collect(document, in: 5...5).questions.map(\.number), [2])
        // 放回去
        let data = try XCTUnwrap(out.pictures["图"]).base64EncodedString()
        let back = kit.document(try paper(#"{"kind":"solution","stem":"![](asset:k)甲"}"#, ",\"pictures\":{\"k\":\"\(data)\"}")).0
        let f = try XCTUnwrap(back.figures["k"])
        XCTAssertEqual([f.shapes, f.wraps == true ? figure.shapes : []], [figure.shapes, figure.shapes])
        XCTAssertEqual(back.pictures[f.pictures?.first?.name ?? ""], Data([1, 2, 3]))
    }
    /// 改题时挪动过“配图”一栏里的图，就挪进文字里，位置留得住；没动的不出现在文字里
    func testMovedFigure() throws {
        let svg = Data(##"<svg viewBox="0 0 10 10"><path d="M0 0L9 9" stroke="#000"/></svg>"##.utf8).base64EncodedString()
        let paper = try paper(#"{"kind":"solution","stem":"甲\n\n乙","figures":[{"asset":"k","width":0.2,"wrap":"right","at":0},{"asset":"k","width":0.2}]}"#, ",\"isEditing\":true,\"pictures\":{\"k\":\"\(svg)\"}")
        let (document, paths) = kit.document(paper), body = paper.sections[0].questions[0].body
        func stem(_ redrawn: Set<String>) -> String? { kit.changes(in: document, paths, body, redrawn: redrawn).first { $0.path == ["stem"] }?.text }
        XCTAssertEqual(stem([]), "甲\n\n乙")
        XCTAssertEqual(stem(["k#2"]), "![](asset:k#2)甲\n\n乙")
        XCTAssertEqual(stem(["k#3"]), "甲\n\n乙\n\n![](asset:k#3)")
    }
}
