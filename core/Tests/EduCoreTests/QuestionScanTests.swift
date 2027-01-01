import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// 识别试题。规则直接读随软件带的 recognize.json。
final class QuestionScanTests: CoreTestCase {
    private let markup = Markup(symbols: ["cdot": "·"])
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
    private func load<T: Decodable>(_ name: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(contentsOf: Self.folder.appendingPathComponent(name + ".json"))) }

    private func document(_ lines: [String]) throws -> Document {
        let styles: ParagraphStyleTable = try load("styles")
        return Document(name: "", paragraphs: lines.map { Paragraph(kind: .body, content: markup.parse($0), style: styles.resolve(StyleFeature(kind: .body))) }, styles: styles)
    }
    private func scan(_ lines: [String], _ range: ClosedRange<Int>? = nil, merges: Bool = true) throws -> QuestionScan { QuestionScan(try document(lines), range: range, rules: try load("recognize"), mergesAnswers: merges) }
    private func roles(_ scan: QuestionScan) -> [QuestionScan.Role] { scan.lines.map(\.role) }
    private func text(_ paragraphs: [Paragraph]) -> [String] { paragraphs.map { markup.source(of: $0.content) } }

    func testWholePaper() throws {
        let work = try scan(["一、选择题：本题共 2 小题", "1．函数 $x$ 是（　　）", "A．甲　　B．乙", "C．丙　　D．丁", "", "【答案】B", "【解析】略", "2.10名同学排队，有（    ）种", "A．1", "B．2", "C．3", "D．4", "答案：C",
                             "三、解答题", "3．（12 分）解方程", "（1）写出判别式；", "解：（1）略"])
        XCTAssertEqual(roles(work), [.section, .title, .options, .options, .empty, .answer, .analysis, .title, .options, .options, .options, .options, .answer, .section, .title, .stem, .analysis])
        XCTAssertEqual(work.questions.map(\.category), [.one, .one, .three])
        XCTAssertEqual(work.questions.flatMap(\.concerns), [])
        let result = work.result()
        XCTAssertEqual(text(result), ["选择题：本题共 2 小题", #"函数 $x$ 是（　B　）"#, #"\opt 甲\opt 乙\opt 丙\opt 丁"#, "【答案】B", "【解析】略", #"10名同学排队，有（　C　）种"#, #"\opt 1\opt 2\opt 3\opt 4"#, "答案：C",
                                      "解答题", "（12 分）解方程", "（1）写出判别式；", "解：（1）略"])
        XCTAssertEqual(result.map(\.kind), [.heading1, .questionTitle, .options, .answer, .analysis, .questionTitle, .options, .answer, .heading1, .questionTitle, .stem, .analysis])
        XCTAssertEqual(Set(result.compactMap(\.question?.id)).count, 3)
        // 编号变成自动的，数字和原来一样
        var whole = try document([])
        whole.paragraphs = result
        let numbers = whole.numbering()
        XCTAssertEqual(result.compactMap { numbers[$0.id] }, ["一、", "1.", "2.", "三、", "3."])
    }

    /// 解析里自己的 1、2、A、B 不算新题和选项
    func testListsInsideAnalysis() throws {
        let work = try scan(["1．求值（　　）", "A．1　B．2　C．3　D．4", "【答案】A", "【解析】分两步：", "1．先化简", "2．再代入", "A．对；B．错", "2．填空：____", "【答案】5"])
        XCTAssertEqual(work.questions.map(\.lines), [0..<7, 7..<9])
        XCTAssertEqual(text(work.result()).suffix(2), [#"填空：\blank{3}"#, "【答案】5"])
    }

    func testUnnumberedAndLabeled() throws {
        let work = try scan(["【典例分析】", "没有题号的题（　　）", "A．1　B．2　C．3　D．4", "【答案】A", "【例1】带标签的题", "【答案】略", "【变式演练】", "1．又一题", "【答案】略"])
        XCTAssertEqual(roles(work), [.outside, .title, .options, .answer, .title, .answer, .outside, .title, .answer])
        XCTAssertEqual(work.questions.map(\.concerns), [["没有题号"], [], []])
        XCTAssertEqual(text(work.result())[4], "【例1】带标签的题", "标签留在题目里")
    }

    /// 考生须知、普通讲义里的编号不是题
    func testNotQuestions() throws {
        let notice = try scan(["注意事项：", "1．答题前写好姓名．", "2．用黑色笔．", "一、填空题", "1．算：____"])
        XCTAssertEqual(notice.questions.map(\.lines), [4..<5])
        XCTAssertEqual(try scan(["普通文字", "3.14 是近似值", "一、近期的问题"]).questions.count, 0)
        XCTAssertEqual(text(try scan(["普通文字", "3.14 是近似值"]).result()), ["普通文字", "3.14 是近似值"])
    }

    func testAnswersAtTheEnd() throws {
        let paper = ["一、选择题", "1．甲（　　）", "A．1　B．2　C．3　D．4", "2．乙（　　）", "A．1　B．2　C．3　D．4", "二、解答题", "3．丙", "参考答案", "1．B　　2．D", "3．（1）第一问", "（2）第二问"]
        let work = try scan(paper)
        XCTAssertEqual(work.mergedAnswers, true)
        XCTAssertEqual(text(work.result()), ["选择题", #"甲（　B　）"#, #"\opt 1\opt 2\opt 3\opt 4"#, "【答案】B", #"乙（　D　）"#, #"\opt 1\opt 2\opt 3\opt 4"#, "【答案】D", "解答题", "丙", "（1）第一问", "（2）第二问"])
        XCTAssertEqual(work.questions.map(\.hasAnswer), [true, true, true])
        // 关掉以后原样留在卷末
        XCTAssertEqual(text(try scan(paper, merges: false).result()).suffix(4), Array(paper.suffix(4)))
        // 题号对不上时不动
        var wrong = paper
        wrong[9] = "9．多出来的"
        let kept = try scan(wrong)
        XCTAssertEqual(kept.mergedAnswers, false)
        XCTAssertEqual(text(kept.result()).suffix(4), Array(wrong.suffix(4)))
        // 连着写的一串
        XCTAssertEqual(text(try scan(Array(paper.prefix(8)) + ["1-2 BD"]).result()).filter { $0.hasPrefix("【答案】") }, ["【答案】B", "【答案】D"])
    }

    func testManualChanges() throws {
        var work = try scan(["1．第一题", "补充条件", "2．第二题", "无关的话"])
        work.set(.title, line: 1)
        work.set(.outside, line: 3)
        XCTAssertEqual(work.questions.map(\.lines), [0..<1, 1..<2, 2..<3])
        work.set(.stem, line: 1)
        work.set(.two, question: 0)
        let result = work.result()
        XCTAssertEqual(result.map { $0.question?.category }, [.two, .two, .three, nil])
        XCTAssertEqual(result.map(\.kind), [.questionTitle, .stem, .questionTitle, .body])
        // 只看选中的几段
        XCTAssertEqual(text(try scan(["1．第一题", "2．第二题", "3．第三题"], 1...2).result()), ["第二题", "第三题"])
        // 选项字母不连续时留着原文
        var broken = try scan(["1．题", "A．甲", "C．丙"])
        broken.set(.options, line: 1)
        broken.set(.options, line: 2)
        XCTAssertEqual(broken.questions[0].concerns, ["选项字母不连续"])
        XCTAssertEqual(text(broken.result()), ["题", "A．甲", "C．丙"])
    }

    /// 并回的答案比原来的段落多，后面又有空行
    func testMergeAddsLines() throws {
        let work = try scan(["1．甲（　　）", "A．1　B．2　C．3　D．4", "", "2．乙（　　）", "A．1　B．2　C．3　D．4", "参考答案", "1．A　2．B", ""])
        XCTAssertEqual(work.mergedAnswers, true)
        XCTAssertEqual(text(work.result()), ["甲（　A　）", #"\opt 1\opt 2\opt 3\opt 4"#, "【答案】A", "乙（　B　）", #"\opt 1\opt 2\opt 3\opt 4"#, "【答案】B"])
    }

    /// 随意拼起来的段落都不能崩溃，不并答案、不删空行时文字一段不少
    func testRandomPapers() throws {
        let pieces = ["", "一、选择题", "二、填空题", "三、解答题", "1．甲（　　）", "2．乙", "3．丙____", "4．丁", "A．1　B．2　C．3　D．4", "A．1", "B．2", "C．3", "【答案】B", "【解析】略", "解：略", "（1）小问", "普通文字",
                      "参考答案", "1．A　2．B", "1-3 ABC", "1．略", "2．（1）略", "【例1】例题", "【变式演练】", "注意事项："]
        let rules: RecognizeRules = try load("recognize")
        var random = SystemRandomNumberGenerator(), seed = UInt64.random(in: 1...UInt64.max, using: &random)
        for _ in 0..<1500 {
            let start = seed
            func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
            let papers = (0..<(1 + next(16))).map { _ in pieces[next(pieces.count)] }
            let source = try document(papers), low = next(papers.count), range = next(3) == 0 ? low...(low + next(papers.count - low)) : nil
            var work = QuestionScan(source, range: range, rules: rules)
            for question in work.questions { XCTAssertTrue(work.lines.indices.contains(question.lines.lowerBound) && question.lines.upperBound <= work.lines.count, "\(start) \(papers)") }
            if let line = work.lines.randomElement() { work.set(.title, line: line.id) }
            _ = work.result()
            var kept = QuestionScan(source, range: range, rules: rules, mergesAnswers: false)
            kept.removesEmpty = false
            XCTAssertEqual(kept.lines.count, range?.count ?? papers.count, "\(start) \(papers)")
            XCTAssertGreaterThanOrEqual(kept.result().count, kept.lines.filter { ![.options, .empty].contains($0.role) }.count, "\(start) \(papers)")
        }
    }

    /// 答案是数字时，“3．6”“4.0.5”是题号加答案；解析里的小数不是题号
    /// 一行里字母和别的答案混着写，哪道都不丢；后面没编号的段落跟着最后一道
    func testMixedAnswers() throws {
        let paper = ["1．甲（　　）", "A．1　B．2　C．3　D．4", "2．乙（　　）", "A．1　B．2　C．3　D．4", "3．丙：____", "4．丁：____，____", "5．戊：____", "参考答案"]
        func answers(_ end: [String]) throws -> [String] { text(try scan(paper + end).result()).filter { !$0.contains("甲") && !$0.contains("乙") && !$0.contains("丙") && !$0.contains("丁") && !$0.contains("戊") && !$0.contains(#"\opt"#) } }
        XCTAssertEqual(try answers(["1．B　2．AD　3．$6$　4．$4$；$2$　5．略", "补一句"]), ["【答案】B", "【答案】AD", "$6$", "$4$；$2$", "略", "补一句"])
        XCTAssertEqual(try answers(["1. B 2. D", "3. 0.5 4. 4;2 5. 第2.5题"]), ["【答案】B", "【答案】D", "0.5", "4;2", "第2.5题"])
        // 题号不连着的不当题号
        XCTAssertEqual(try answers(["1．B　2．D", "3．共 7．5 个"]), ["【答案】B", "【答案】D", "共 7．5 个"])
    }

    func testNumericAnswers() throws {
        let work = try scan(["1．甲：____", "2．乙：____", "3．丙：____", "4．丁：____", "参考答案", "1．（1）略", "2．6", "3.7", "4.0.5", "3.14"])
        XCTAssertEqual(work.mergedAnswers, true)
        XCTAssertEqual(text(work.result()), [#"甲：\blank{3}"#, "（1）略", #"乙：\blank{3}"#, "6", #"丙：\blank{3}"#, "7", #"丁：\blank{3}"#, "0.5", "3.14"])
        XCTAssertEqual(try scan(["1．甲：____", "【答案】略", "2.5>1 成立"]).questions.count, 1)
    }

    // MARK: 分出选择题

    private func split(_ lines: [String], _ range: ClosedRange<Int>, prepare: (inout Document) -> Void = { _ in }) throws -> (Document, ClosedRange<Int>)? {
        var d = try document(lines)
        prepare(&d)
        guard let done = d.splitChoices(in: range, rules: try load("recognize")) else { return nil }
        return (d, done.range)
    }

    /// 只有光标时只动这一题，光标放在题目或选项上都一样；题号接得上就用自动编号
    func testSplitAtCaret() throws {
        let lines = ["1．甲（　　）", "A．1　B．2", "C．3　D．4", "2．乙（　　）", "A．$x$", "B．$y$", "C．$z$", "3．丙", "普通文字"]
        for caret in 3...6 {
            let (d, range) = try XCTUnwrap(split(lines, caret...caret))
            XCTAssertEqual(text(d.paragraphs), Array(lines[..<3]) + ["乙（　　）", #"\opt $x$\opt $y$\opt $z$"#] + Array(lines[7...]))
            XCTAssertEqual(range, 3...4)
            XCTAssertEqual(d.paragraphs[3...4].map(\.kind), [.questionTitle, .options])
            XCTAssertEqual(d.numbering()[d.paragraphs[3].id], "2.", "前面的题还是手打题号，保留原来的数字")
        }
        var (d, _) = try XCTUnwrap(split(lines, 1...1))
        _ = d.splitChoices(in: 2...2, rules: try load("recognize"))
        XCTAssertEqual(d.paragraphs[2].kind, .questionTitle)
        XCTAssertNil(d.paragraphs[2].startNumber, "接上前一题，不另记题号")
        XCTAssertEqual(d.numbering()[d.paragraphs[2].id], "2.")
        XCTAssertNil(try split(lines, 8...8))
        XCTAssertNil(try split(lines, 7...7), "没有选项的题不动")
    }

    /// 没有题号、题目和选项在同一段、选中几段
    func testSplitLooseText() throws {
        var (d, _) = try XCTUnwrap(split(["说明", "", "没有题号的题（　　）", "A．1　B．2　C．3　D．4", "", "后文"], 3...3))
        XCTAssertEqual(text(d.paragraphs), ["说明", "", "没有题号的题（　　）", #"\opt 1\opt 2\opt 3\opt 4"#, "", "后文"])
        // 答案跟着题走，隔了空行的后文不算
        (d, _) = try XCTUnwrap(split(["说明", "1．甲（　　）", "A．1　B．2", "【答案】A", "【解析】略", "接着写", "", "后文"], 1...1))
        XCTAssertEqual(d.paragraphs.map(\.kind), [.body, .questionTitle, .options, .answer, .analysis, .analysis, .body, .body])
        (d, _) = try XCTUnwrap(split(["1．甲（　　）", "A．1　B．2", "后文"], 1...1))
        XCTAssertEqual(d.paragraphs.map(\.kind), [.questionTitle, .options, .body])
        (d, _) = try XCTUnwrap(split(["1．在同一段（　　） A．1　B．2　C．3　D．4"], 0...0))
        XCTAssertEqual(text(d.paragraphs), ["在同一段（　　）", #"\opt 1\opt 2\opt 3\opt 4"#])
        (d, _) = try XCTUnwrap(split(["前文", "1．甲（　　）", "A．1", "B．2", "2．乙（　　）", "A．3", "B．4", "后文"], 1...6))
        XCTAssertEqual(d.paragraphs.map(\.kind), [.body, .questionTitle, .options, .questionTitle, .options, .body])
    }

    /// 已经设为试题、选项手打的：答案、答题空间和题号都不动
    func testSplitInsideQuestion() throws {
        let lines = ["题目", "（1）看图（　　）", "A．1　B．2", "C．3　D．4", "【答案】A", "解析"]
        let (d, range) = try XCTUnwrap(split(lines, 2...2) { d in
            d.setCategory(.two, in: 0...5)
            d.paragraphs[4].kind = .answer
            d.paragraphs[5].kind = .space
            d.paragraphs[0].startNumber = 7
            d.paragraphs[3].figure = "图"
        })
        XCTAssertEqual(range, 0...4)
        XCTAssertEqual(text(d.paragraphs), ["题目", "（1）看图（　　）", #"\opt 1\opt 2\opt 3\opt 4"#, "【答案】A", "解析"])
        XCTAssertEqual(d.paragraphs.map(\.kind), [.questionTitle, .stem, .options, .answer, .space])
        XCTAssertEqual(Set(d.paragraphs.map(\.question)).count, 1)
        XCTAssertEqual(d.paragraphs[0].startNumber, 7)
        XCTAssertEqual(d.paragraphs[2].figure, "图")
        XCTAssertEqual(d.paragraphs[1].content.last, .choice(""))
        // 再按一次没有可分的
        var again = d
        XCTAssertNil(again.splitChoices(in: 2...2, rules: try load("recognize")))
        XCTAssertEqual(again, d)
        // 题目和选项同段
        let (one, _) = try XCTUnwrap(split(["题目（　　）A．1 B．2 C．3"], 0...0) { $0.setCategory(.one, in: 0...0) })
        XCTAssertEqual(one.paragraphs.map(\.kind), [.questionTitle, .options])
        XCTAssertEqual(one.numbering().count, 1)
    }

    /// 选项是图，字母写在图下面
    func testLabelsUnderPictures() throws {
        func scan(_ lines: [[Inline]]) throws -> QuestionScan {
            var d = try document(lines.map { _ in "" })
            for (i, content) in lines.enumerated() { d.paragraphs[i].content = content }
            return QuestionScan(d, rules: try load("recognize"))
        }
        func text(_ s: String) -> [Inline] { [.text(s, .normal)] }
        func row(_ names: String...) -> [Inline] { names.flatMap { [.figure($0), .text("　", .normal)] } }
        func pictures(_ work: QuestionScan) -> [[Inline]] { work.result().filter { $0.kind == .options }.map(\.content) }
        let four: [Inline] = [.option, .figure("甲"), .option, .figure("乙"), .option, .figure("丙"), .option, .figure("丁")]
        // 一排四个，字母的几种写法
        for labels in ["A　　B　　C　　D", "A．\tB．\tC．\tD．", "（A） （B） （C） （D）"] {
            let work = try scan([text("1．图象大致是（　　）"), row("甲", "乙", "丙", "丁"), text(labels), text("【答案】B"), text("2．下一题____"), text("【答案】1")])
            XCTAssertEqual(pictures(work), [four], labels)
            XCTAssertEqual(work.questions.map(\.optionCount), [4, 0], labels)
            XCTAssertEqual(work.questions.flatMap(\.concerns), [], labels)
        }
        // 两排，中间有空行；一个图一个字母
        XCTAssertEqual(pictures(try scan([text("1．图象大致是（　　）"), row("甲", "乙"), [], text("A　B"), row("丙", "丁"), text("C　D")])), [four])
        XCTAssertEqual(pictures(try scan([text("1．图象大致是（　　）"), row("甲"), text("A"), row("乙"), text("B"), row("丙"), text("C"), row("丁"), text("D")])), [four])
        // 题干的图在前，选项的图在后
        let both = try scan([text("1．如图（　　）"), row("题"), text("则图象是"), row("甲", "乙", "丙", "丁"), text("A　B　C　D")])
        XCTAssertEqual(pictures(both), [four])
        XCTAssertEqual(both.result().filter { $0.content.contains(.figure("题")) }.count, 1)
        // 个数对不上、不是题、字母不从 A 起的，原样留着，一张图也不少
        for lines in [[text("1．图象大致是（　　）"), row("甲", "乙", "丙"), text("A　B　C　D")], [text("说明"), row("甲", "乙"), text("A　B")], [text("1．图（　　）"), row("甲", "乙"), text("B　C")]] {
            let names = try scan(lines).result().flatMap(\.content).filter { if case .figure = $0 { true } else { false } }
            XCTAssertEqual(names.count, lines.flatMap { $0 }.filter { if case .figure = $0 { true } else { false } }.count)
        }
    }
}
