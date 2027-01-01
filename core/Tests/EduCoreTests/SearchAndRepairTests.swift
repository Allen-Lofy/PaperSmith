import CoreBase
import HostMac
import XCTest
@testable import EduCore

final class SearchAndRepairTests: CoreTestCase {
    private let markup = Markup()
    private let rules = RepairRules(punctuation: [",": "，", ";": "；", ":": "：", "?": "？", "!": "！", "(": "（", ")": "）"], fullStops: ["。", "．"], sentenceEnds: "。．！？；",
                                    functions: ["sin", "cos", "log", "ln"], units: ["cm", "m", "s"], symbols: ["<=": "≤", ">=": "≥"])

    private func document(_ texts: String..., kind: ParagraphKind = .body) -> Document {
        Document(name: "测试", paragraphs: texts.map { Paragraph(kind: kind, content: markup.parse($0), style: ParagraphStyle()) }, styles: ParagraphStyleTable(definitions: []))
    }
    private func content(_ d: Document, _ i: Int = 0) -> [Inline] { d.paragraphs[i].content }

    private func replaced(_ text: String, _ pattern: String, _ replacement: String, regex: Bool = true, _ change: (inout TextSearch) -> Void = { _ in }) throws -> [Inline] {
        var d = document(text), s = TextSearch(pattern: pattern, replacement: replacement, isRegex: regex)
        change(&s)
        d.replace(try s.matches(in: d), with: s, markup: markup)
        return content(d)
    }

    func testPlainSearchOptions() throws {
        let d = document("Cat 和 cat，concat，Ｃａｔ")
        func count(_ change: (inout TextSearch) -> Void) throws -> Int { var s = TextSearch(pattern: "cat"); change(&s); return try s.matches(in: d).count }
        XCTAssertEqual(try count { _ in }, 3)
        XCTAssertEqual(try count { $0.matchesCase = true }, 2)
        XCTAssertEqual(try count { $0.wholeWord = true }, 2)
        XCTAssertEqual(try count { $0.matchesWidth = false }, 4)
        // 不用正则时，特殊符号按原样找
        XCTAssertEqual(try TextSearch(pattern: "a.c").matches(in: document("abc a.c")).count, 1)
        // 找半角括号时也能找到全角的，正则里也一样
        var wide = TextSearch(pattern: "(1)")
        wide.matchesWidth = false
        XCTAssertEqual(try wide.matches(in: document("（1）和(1)")).count, 2)
        wide = TextSearch(pattern: "（\\d）", isRegex: true)
        wide.matchesWidth = false
        XCTAssertEqual(try wide.matches(in: document("（1）和(1)")).count, 2)
        XCTAssertThrowsError(try TextSearch(pattern: "(", isRegex: true).matches(in: d))
    }

    /// 公式各格、表格单元格和正文按文档次序列出
    func testSearchGoesIntoFormulasAndTables() throws {
        var d = document("x 设 $\\frac{x}{y+x}$ 得 x", "x")
        d.paragraphs[1].content = [.table(Table(widths: [40, 40], heights: [20], cells: ["甲x", "$x$"].enumerated().map { i, text in
            .init(column: i, row: 0, columnEnd: i + 1, rowEnd: 1, paragraphs: [Paragraph(kind: .body, content: markup.parse(text), style: ParagraphStyle())])
        }))]
        let found = try TextSearch(pattern: "x").matches(in: d)
        XCTAssertEqual(found.map(\.range.start.path.count), [0, 1, 1, 0, 1, 1])
        XCTAssertEqual(found.map(\.range.start.paragraph), [0, 0, 0, 0, 1, 1])
        for pair in zip(found, found.dropFirst()) { XCTAssertFalse(pair.1.range.start.isBefore(pair.0.range.start)) }
        // 全部换掉，结构不变
        var s = TextSearch(pattern: "x", replacement: "ab")
        XCTAssertEqual(d.replace(found, with: s, markup: markup), 6)
        XCTAssertEqual(content(d), markup.parse("ab 设 $\\frac{ab}{y+ab}$ 得 ab"))
        s.pattern = "ab"
        XCTAssertEqual(try s.matches(in: d).count, 6)
    }

    func testScopeLimitsMatches() throws {
        let d = document("甲甲甲甲", "甲甲", "甲"), s = TextSearch(pattern: "甲")
        XCTAssertEqual(try s.matches(in: d, scope: CaretRange(Caret(paragraph: 0, offset: 1), Caret(paragraph: 0, offset: 3))).count, 2)
        XCTAssertEqual(try s.matches(in: d, scope: CaretRange(Caret(paragraph: 0, offset: 3), Caret(paragraph: 1, offset: 1))).count, 2)
    }

    /// EE 的说明：段首、段尾、上标、其他公式
    func testSpecialPatterns() throws {
        var d = document("1. 面积为 5cm$^{2}$", "2. 已知 $\\frac{1}{2}$ 的倒数")
        XCTAssertEqual(try TextSearch(pattern: "cm\\x02", isRegex: true).matches(in: d).count, 1)
        XCTAssertEqual(try TextSearch(pattern: "\\x08", isRegex: true).matches(in: d).map(\.range.start.paragraph), [1])
        XCTAssertEqual(try TextSearch(pattern: "倒数\\r", isRegex: true).matches(in: d).count, 1)
        let s = TextSearch(pattern: "\\p\\d+\\.\\s*", isRegex: true)
        XCTAssertEqual(d.replace(try s.matches(in: d), with: s, markup: markup), 2)
        XCTAssertEqual(d.paragraphs[1].plainText.prefix(2), "已知")
        // 只有编号段落才有 \v；段首加字
        d.paragraphs[0].item = .number
        XCTAssertEqual(try TextSearch(pattern: "\\p\\v", isRegex: true).matches(in: d).map(\.range.start.paragraph), [0])
        let add = TextSearch(pattern: "\\p", replacement: "解：", isRegex: true)
        d.replace(try add.matches(in: d), with: add, markup: markup)
        XCTAssertTrue(d.paragraphs.allSatisfy { $0.plainText.hasPrefix("解：") })
        // \p{…} 仍然是正则自己的写法
        XCTAssertEqual(try TextSearch(pattern: "\\p{Han}+", isRegex: true).matches(in: document("ab中文cd")).map(\.text), ["中文"])
    }

    func testReplacementReferencesAndCase() throws {
        XCTAssertEqual(try replaced("张三 李四", "(\\S+) (\\S+)", "\\2、\\1"), markup.parse("李四、张三"))
        XCTAssertEqual(try replaced("ab cd", "(\\w)(\\w*)", "\\u\\1\\2"), markup.parse("Ab Cd"))
        XCTAssertEqual(try replaced("ab", ".+", "\\U\\0\\E\\tx"), [.text("AB", .normal), .tab, .text("x", .normal)])
        // 不用正则时反斜杠就是反斜杠
        XCTAssertEqual(try replaced("a", "a", "\\1", regex: false), [.text("\\1", .normal)])
    }

    /// 替换成公式；括号里原来是公式的照原样搬
    func testReplacementMakesFormulas() throws {
        XCTAssertEqual(try replaced("约 1/2 和 3/4", "(\\d+)/(\\d+)", "$\\frac{\\1}{\\2}$"), markup.parse("约 $\\frac{1}{2}$ 和 $\\frac{3}{4}$"))
        XCTAssertEqual(try replaced("值为 $\\sqrt{2}$ 元", "值为 (\\x08) 元", "【\\1】"), markup.parse("【$\\sqrt{2}$】"))
        XCTAssertEqual(try replaced("价格 5 元", "5", "$5", regex: false), markup.parse("价格 ").joined(with: [.text("$5 元", .normal)]))
    }

    /// 新字跟着原来的格式；选项字母和表格不会被换掉
    func testReplacementKeepsFormatAndStructure() throws {
        var red = TextFormat()
        red.color = "#FF0000"
        var d = document("甲")
        d.paragraphs[0].content = [.option, .text("前", .normal), .styled("答案", .normal, red), .option, .text("后", .normal)]
        let s = TextSearch(pattern: "答案", replacement: "解"), all = TextSearch(pattern: ".+", replacement: "", isRegex: true)
        d.replace(try s.matches(in: d), with: s, markup: markup)
        XCTAssertEqual(content(d), [.option, .text("前", .normal), .styled("解", .normal, red), .option, .text("后", .normal)])
        d.replace(try all.matches(in: d), with: all, markup: markup)
        XCTAssertEqual(content(d), [.option, .option])
    }

    /// 一次找几个词：空格、顿号隔开，长的先认；替换一一对应，或都换成一个
    func testWordList() throws {
        var s = TextSearch(pattern: "函数 函数值、定义域")
        s.isWordList = true
        var d = document("求函数的函数值和定义域")
        XCTAssertEqual(try s.matches(in: d).map(\.text), ["函数", "函数值", "定义域"])
        s.replacement = "f y D"
        XCTAssertNil(s.replacementProblem)
        XCTAssertEqual(d.replace(try s.matches(in: d), with: s, markup: markup), 3)
        XCTAssertEqual(d.paragraphs[0].plainText, "求f的y和D")
        // 只写一个都换成它；不写就是删掉
        func all(_ new: String) throws -> String {
            var d = document("甲乙丙"), s = TextSearch(pattern: "甲 丙", replacement: new)
            s.isWordList = true
            d.replace(try s.matches(in: d), with: s, markup: markup)
            return d.paragraphs[0].plainText
        }
        XCTAssertEqual(try all("丁"), "丁乙丁")
        XCTAssertEqual(try all(""), "乙")
        // 个数对不上时不换，并说明原因
        XCTAssertEqual(try all("一 二 三"), "甲乙丙")
        s.replacement = "x y"
        XCTAssertNotNil(s.replacementProblem)
        // 公式里的空格不拆；特殊符号按原样找；半角也能找到全角的
        (s.pattern, s.replacement, s.matchesWidth) = ("(1) a.c", "$\\frac{1}{ 2 }$ b", false)
        XCTAssertNil(s.replacementProblem)
        d = document("（1）和a.c和abc")
        d.replace(try s.matches(in: d), with: s, markup: markup)
        XCTAssertEqual(content(d), markup.parse("$\\frac{1}{2}$和b和abc"))
        // 只有分隔符时什么都不找；正则里这个开关不起作用
        s.pattern = " 、"
        XCTAssertEqual(try s.matches(in: d).count, 0)
        (s.pattern, s.isRegex) = ("a b", true)
        XCTAssertEqual(try s.matches(in: document("a b")).count, 1)
    }

    private func box(_ text: String, group: Int? = nil) -> Figure.TextBox {
        .init(frame: [0, 0, 40, 12], paragraphs: [Paragraph(kind: .body, content: markup.parse(text), style: ParagraphStyle())], group: group)
    }

    /// 配图里的字也查，次序跟着图的位置；换了以后正文不动
    func testSearchInFigures() throws {
        var d = document("点A在", "A")
        var f = Figure(width: 50, height: 50)
        f.texts = [box("$\\frac{A}{2}$"), box("B"), box("AA")]
        d.figures["图"] = f
        d.paragraphs[0].content.append(.figure("图"))
        d.paragraphs[0].content.append(.text("A", .normal))
        var s = TextSearch(pattern: "A", replacement: "C")
        let found = try s.matches(in: d)
        XCTAssertEqual(found.map { $0.inner?.text }, [nil, 0, 2, 2, nil, nil])
        XCTAssertEqual(found.map(\.range.start.offset), [1, 3, 3, 3, 4, 0])
        XCTAssertEqual(s.result(for: found[1], in: d, markup: markup).map(\.plainText), ["C"])
        XCTAssertEqual(d.replace([found[1], found[3]], with: s, markup: markup), 2)
        XCTAssertEqual(d.figures["图"]?.texts?.map { $0.paragraphs[0].content }, [markup.parse("$\\frac{C}{2}$"), markup.parse("B"), markup.parse("AC")])
        XCTAssertEqual(d.paragraphs[0].plainText.filter { $0 == "A" }.count, 2)
        // 限定范围时只查范围里的图
        XCTAssertEqual(try s.matches(in: d, scope: CaretRange(d.start(of: 1), d.end(of: 1))).count, 1)
        // 整幅图换掉时，图里的不再单独换
        s = TextSearch(pattern: "\\x0E", replacement: "略", isRegex: true)
        let outer = try s.matches(in: d), inner = try TextSearch(pattern: "A").matches(in: d).filter { $0.inner != nil }
        XCTAssertEqual(d.replace(outer + inner, with: s, markup: markup), 1)
        XCTAssertFalse(d.paragraphs[0].content.contains(.figure("图")))
    }

    /// 用了两次的图只换一遍，两处都变；表格里的图也查；算出来的字只找不换
    func testFigureTextLimits() throws {
        var d = document("x", "x"), f = Figure(width: 50, height: 50)
        f.texts = [box("甲"), box("甲", group: 3)]
        f.links = [.init(group: 3, sketch: "{}", origin: [0, 0], unit: 1)]
        d.figures["图"] = f
        d.paragraphs[0].content = [.figure("图")]
        d.paragraphs[1].content = [.table(Table(widths: [40], heights: [20], cells: [.init(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [Paragraph(kind: .body, content: [.figure("图")], style: ParagraphStyle())])]))]
        let s = TextSearch(pattern: "甲", replacement: "乙"), found = try s.matches(in: d)
        XCTAssertEqual(found.map(\.isFixed), [false, true, false, true])
        XCTAssertEqual(found.map(\.range.start.path.count), [0, 0, 1, 1])
        XCTAssertEqual(d.replace(found, with: s, markup: markup), 1)
        let name = try XCTUnwrap(d.usedFigures.first)
        XCTAssertEqual(d.uses(of: name), 2)
        XCTAssertEqual(d.figures[name]?.texts?.map { $0.paragraphs[0].plainText }, ["乙", "甲"])
    }

    // MARK: 综合修正

    func testPunctuation() {
        var d = document("已知,a>0,则(如图)面积是3.14,共1,000个.", "f(x)=1,g(2)", "他说:\"对.\"")
        XCTAssertEqual(d.fixPunctuation(rules: rules), 10)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["已知，a>0，则（如图）面积是3.14，共1,000个。", "f(x)=1,g(2)", "他说：“对。”"])
        XCTAssertEqual(d.fixPunctuation(rules: rules), 0)
        // 题号、选项和省略号不动；公式里的标点不动
        d = document("1.已知", "A.正确", "等等...", "设$(a,b)$为点")
        XCTAssertEqual(d.fixPunctuation(rules: rules), 0)
    }

    func testSpaces() {
        var d = document("  已知  a b  是 数 ", "in the  box", "选（   ）")
        XCTAssertGreaterThan(d.removeSpaces(), 0)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["已知a b是数", "in the box", "选（   ）"])
        XCTAssertEqual(d.removeSpaces(), 0)
    }

    func testLineBreaks() {
        var d = document("", "$1$")
        d.paragraphs[0].content = [.text("第一句。", .normal), .softBreak, .text("第二", .normal), .softBreak, .text("句", .normal)]
        XCTAssertEqual(d.joinLines(rules: rules), 2)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["第一句。", "第二句", "1"])
    }

    func testMathize() {
        var d = document("已知x+1>=0且sinx=1,则函数f(x)在word里长5cm，共3个", "A.正确", "约50%")
        XCTAssertEqual(d.mathize(rules: rules, markup: markup), 3)
        XCTAssertEqual(content(d), markup.parse("已知$x+1≥0$且$\\sin x=1$,则函数$f(x)$在word里长5cm，共3个"))
        XCTAssertEqual(content(d, 1), markup.parse("A.正确"))
        XCTAssertEqual(d.mathize(rules: rules, markup: markup), 0)
    }

    /// 连续字母共用的箭头不动，再转回来和原来一样
    func testVectors() {
        var d = document("$\\vec{a}+\\frac{\\vec{b}}{2}=\\vec{AB}$")
        let old = d
        XCTAssertEqual(d.convertVectors(VectorRule(task: .bold)), 2)
        XCTAssertNotEqual(d, old)
        XCTAssertEqual(d.convertVectors(VectorRule(task: .arrow)), 2)
        XCTAssertEqual(content(d), content(old))
    }

    /// 只改选中的部分
    func testRepairRange() {
        var d = document("甲,乙,丙", "丁,戊")
        XCTAssertEqual(d.fixPunctuation(in: CaretRange(Caret(paragraph: 0, offset: 2), Caret(paragraph: 0, offset: 5)), rules: rules), 1)
        XCTAssertEqual(d.paragraphs.map(\.plainText), ["甲,乙，丙", "丁,戊"])
    }

    /// 换页、换栏只属于原来那一段
    func testNewParagraphDoesNotRepeatBreaks() {
        var d = document("甲乙")
        (d.paragraphs[0].startsPage, d.paragraphs[0].startsColumn, d.paragraphs[0].startNumber) = (true, true, 5)
        _ = d.insertNewline(at: Caret(paragraph: 0, offset: 1))
        XCTAssertEqual(d.paragraphs.map(\.startsPage), [true, false])
        XCTAssertEqual(d.paragraphs.map(\.startsColumn), [true, false])
        XCTAssertEqual(d.paragraphs.map(\.startNumber), [5, nil])
    }
}
