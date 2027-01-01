import CoreBase
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore

/// 助记符和词典、样式保护、逐字修正、修饰、向量转换、特殊字符
final class WordsTests: CoreTestCase {
    private var editor = Editor()
    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "fonts", "page", "theme", "input", "repair", "styles", "words", "characters"] {
            XCTAssertTrue((try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) } ?? false, name)
        }
        let hints = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../qt/resources/hints.json")
        XCTAssertTrue((try? Data(contentsOf: hints)).map { Settings.shared.load("hints", $0) } ?? false)
    }
    override func setUp() {
        super.setUp()
        editor = Editor()
        clean()
    }
    override func tearDown() { clean(); super.tearDown() }
    /// 设置是共用的，别留给别的测试
    private func clean() {
        let s = Settings.shared
        s.wordSettings = WordSettings()
        s.protection = Protection()
        for b in s.myWords { s.removeWords(b.name) }
        s.remove("设置", "最近的公式")
        s.writes = []
    }

    private func run(_ name: String) { XCTAssertTrue(Commands.run(name, in: editor, extend: false), name) }
    private func type(_ text: String) { for c in text { editor.type(String(c)) } }
    private var content: [Inline] { editor.document.paragraphs[0].content }
    private func parse(_ text: String) -> [Inline] { Settings.shared.engine.markup.parse(text) }
    private var hits: [String] { editor.wordHits?.hits.map(\.word.key) ?? [] }
    private func rows() throws -> [[String: Any]] {
        let form = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("form.sheet"))) as? [String: Any])
        return (form["groups"] as! [[String: Any]]).flatMap { $0["rows"] as! [[String: Any]] } + (form["footer"] as! [[String: Any]]).map { ["buttons": [$0]] }
    }
    private func press(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let b = try XCTUnwrap(rows().flatMap { $0["buttons"] as? [[String: Any]] ?? [] }.first { $0["title"] as? String == title }, "没有按钮 " + title, file: file, line: line)
        XCTAssertEqual(b["isEnabled"] as? Bool, true, title, file: file, line: line)
        XCTAssertTrue(editor.set("form.sheet.\(b["id"] as! String)", ""), file: file, line: line)
    }
    private func fill(_ id: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) { XCTAssertTrue(editor.set("form.sheet." + id, value), id, file: file, line: line) }

    // MARK: 助记符

    /// 数学里打 sqrt，空格换成空根号，光标在槽里（EE-04-01）
    func testMnemonic() {
        run("mode.math")
        type("sqrt")
        XCTAssertEqual(hits, ["sqrt", "sqrt[]"])
        XCTAssertNotNil(editor.query("words"))
        XCTAssertTrue(editor.set("words", "space"))
        XCTAssertEqual(content, parse("$\\sqrt{\\slot}$"))
        XCTAssertEqual(editor.text.head.path.count, 1)
        XCTAssertNil(editor.query("words"))
        type("2")
        XCTAssertEqual(content, parse("$\\sqrt{2}$"))
        // 确认算一步撤销
        run("edit.undo"); run("edit.undo")
        XCTAssertEqual(editor.document.paragraphs[0].plainText, "sqrt")
    }
    /// 前面连着别的变量也认；没打全时空格不抢，用方向键挑过才换
    func testPicking() {
        run("mode.math")
        type("xalpha")
        XCTAssertEqual(hits.first, "alpha")
        XCTAssertTrue(editor.set("words", "return"))
        XCTAssertEqual(content, parse("$x\\alpha$"))
        type("sqr")
        XCTAssertFalse(editor.set("words", "space"))
        XCTAssertTrue(editor.set("words", "down"))
        XCTAssertTrue(editor.set("words", "space"))
        XCTAssertEqual(content, parse("$x\\alpha\\sqrt[\\slot]{\\slot}$"))
    }
    /// 常规里要先打反斜杠，一起换掉（EE-04-09）
    func testNormalNeedsBackslash() {
        type("alpha")
        XCTAssertEqual(hits, [])
        type(" \\alpha")
        XCTAssertEqual(hits, ["alpha"])
        XCTAssertTrue(editor.set("words", "space"))
        XCTAssertEqual(content, parse("alpha $\\alpha$"))
        Settings.shared.wordSettings.popups = [.normal]
        type(" beta")
        XCTAssertEqual(hits, ["beta"])
    }

    // MARK: 公式提示输入

    /// 只打反斜杠就列出常用的，用过的排到最前；\i 列出 i 开头的，多的往下翻
    func testBackslashOpens() {
        run("mode.math")
        type("\\")
        XCTAssertEqual(Array(hits.prefix(3)), ["frac", "sqrt", "sup"])
        XCTAssertGreaterThan(hits.count, WordHits.shown)
        XCTAssertFalse(editor.set("words", "space"), "什么都没打，空格不替人挑")
        type("i")
        XCTAssertTrue(hits.allSatisfy { $0.hasPrefix("i") || Settings.shared.hints.common.contains { $0.contains("|i") } }, "\(hits)")
        XCTAssertEqual(Array(hits.prefix(3)), ["in", "infty", "int"], "常用的在前")
        type("nt")
        XCTAssertEqual(hits.first, "int")
        XCTAssertTrue(editor.set("words", "return"))
        XCTAssertEqual(content, parse("$\\int_{\\slot}^{\\slot}{\\slot}$"))
        run("move.documentEnd"); run("mode.math")
        type("\\")
        XCTAssertEqual(hits.first, "int", "刚用过的在最前")
        for _ in 0..<9 { XCTAssertTrue(editor.set("words", "down")) }
        XCTAssertEqual(editor.wordHits!.picked, 9)
        XCTAssertEqual(editor.wordHits!.top, 10 - WordHits.shown)
        XCTAssertTrue(editor.set("words", "scroll:-99"))
        XCTAssertEqual([editor.wordHits!.top, editor.wordHits!.picked], [0, 9], "滚轮只翻，不换挑中的")
        XCTAssertTrue(editor.set("words", "close"))
        XCTAssertNil(editor.wordHits)
    }
    /// 一族一起给，左右键换，预览跟着变；直接打字母时左右键还是移动光标
    func testFamilies() {
        run("mode.math")
        type("\\int")
        XCTAssertEqual(editor.wordHits!.family.count, 4)
        XCTAssertTrue(editor.set("words", "right")); XCTAssertTrue(editor.set("words", "right"))
        XCTAssertTrue(editor.set("words", "space"))
        XCTAssertEqual(content, parse("$\\iint{\\slot}$"))
        run("edit.selectAll"); run("delete.backward"); run("mode.math")
        type("\\oint")
        XCTAssertEqual(editor.wordHits!.variant, 3, "从自己那一种开始")
        XCTAssertTrue(editor.set("words", "family:0"))
        XCTAssertEqual(content, parse("$\\int_{\\slot}^{\\slot}{\\slot}$"))
        run("edit.selectAll"); run("delete.backward"); run("mode.math")
        type("int")
        XCTAssertFalse(editor.set("words", "left"))
        // 每一族都认得出来，键码也都有
        let keys = Set(Settings.shared.words.flatMap(\.entries).map(\.key))
        for f in Settings.shared.hints.families {
            XCTAssertTrue(f.keys.allSatisfy(keys.contains), "\(f.keys)")
            for item in f.items { XCTAssertFalse(parse(item).contains { $0.run?.text.contains("\\") == true }, item) }
        }
        for line in Settings.shared.hints.common { XCTAssertTrue(keys.contains(line.split(separator: "|").first.map(String.init) ?? ""), line) }
    }
    /// 中文名、全拼、首字母都能找，只在反斜杠后面
    func testChinese() {
        for typed in ["积分", "jifen", "jf"] {
            run("mode.math")
            type("\\" + typed)
            XCTAssertEqual(hits.first, "int", typed)
            XCTAssertTrue(editor.set("words", "space"), typed)
            XCTAssertEqual(content, parse("$\\int_{\\slot}^{\\slot}{\\slot}$"), typed)
            run("edit.selectAll"); run("delete.backward")
        }
        run("mode.math")
        type("jf")
        XCTAssertEqual(hits, [])
    }
    /// 普通单词里的字母不弹；正在组字时不弹
    func testQuiet() {
        for word in ["the point", "main", "print"] { type(word); XCTAssertNil(editor.wordHits, word) }
        run("mode.math")
        type("midpoint")
        XCTAssertNil(editor.wordHits, "int 前面隔得远，oint 不常用")
        run("mode.normal")
        type("\\")
        XCTAssertNotNil(editor.wordHits)
        editor.compose("ji", caret: 2)
        editor.findWords()
        XCTAssertNil(editor.wordHits)
    }
    /// 像 LaTeX 那样接着打，没有空位的直接换掉
    func testSettles() {
        run("mode.math")
        type("\\alpha+\\beta=1")
        XCTAssertEqual(content, parse("$\\alpha+\\beta=1$"))
        run("edit.selectAll"); run("delete.backward"); run("mode.math")
        type("\\sqrt+")
        XCTAssertEqual(editor.document.paragraphs[0].plainText, "\\sqrt+", "有空位的要自己确认")
    }
    /// 一万条词典里找，不到 10 毫秒
    func testSpeed() {
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        Settings.shared.storeWords(WordBook(name: "大词典", kind: .formula, entries: (0..<10_000).map { i in Word(key: String([letters[i % 26], letters[i / 26 % 26], letters[i / 676 % 26]]) + "x\(i)", note: "第\(i)条", text: "$x$") }))
        _ = Settings.shared.lookup
        for (key, isEscaped) in [("", true), ("a", true), ("jf", true), ("积", true), ("ab", false)] {
            let clock = ContinuousClock(), best = (0..<5).map { _ in clock.measure { _ = Settings.shared.find(key, isEscaped: isEscaped) } }.min()!
            print("找 \(key)：\(best)")
            XCTAssertLessThan(best, .milliseconds(10), key)
        }
    }

    // MARK: 打字直接成形

    private func typed(_ text: String, _ shapes: Set<WordSettings.Shape>) -> [Inline] {
        editor = Editor()
        Settings.shared.wordSettings.shapes = shapes
        run("mode.math")
        type(text)
        return content
    }
    func testSymbols() {
        XCTAssertEqual(typed("a<=b>=c!=d", []), parse("$a<=b>=c!=d$"))
        XCTAssertEqual(WordSettings().shaping, [.symbols], "没设过时只开连写的符号")
        XCTAssertEqual(typed("a<=b", [.symbols]), parse("$a≤b$"))
        XCTAssertEqual(typed("a>=b!=c->d=>e+-f", [.symbols]), parse("$a≥b≠c→d⇒e±f$"))
        XCTAssertEqual(typed("a<=>b", [.symbols]), parse("$a⇔b$"))
        // 不想换就撤销一次
        XCTAssertEqual(typed("n!=", [.symbols]), parse("$n≠$"))
        run("edit.undo")
        XCTAssertEqual(content, parse("$n!=$"))
    }
    func testFraction() {
        XCTAssertEqual(typed("1/2", []), parse("$1/2$"))
        for (text, want) in [("1/2", "\\frac{1}{2}"), ("y=2x/3", "y=\\frac{2x}{3}"), ("1+(a+b)/2", "1+\\frac{a+b}{2}"), ("f(x)/2", "\\frac{f(x)}{2}"), ("(a)(b)/2", "\\frac{(a)(b)}{2}"), ("3.14/2", "\\frac{3.14}{2}")] {
            XCTAssertEqual(typed(text, [.fraction]), parse("$\(want)$"), text)
        }
        XCTAssertEqual(typed("x^2/3", [.fraction]), parse("$\\frac{x^{2}}{3}$"))
        // 前面没有东西就开一个空的，光标在分子
        XCTAssertEqual(typed("=/7", [.fraction]), parse("$=\\frac{7}{\\slot}$"))
    }
    func testPairs() {
        XCTAssertEqual(typed("f(", [.pairs]), parse("$f()$"))
        XCTAssertEqual(typed("f(x)+1", [.pairs]), parse("$f(x)+1$"))
        XCTAssertEqual(typed("(1,2]", [.pairs]), parse("$(1,2]$"), "区间照样写")
        XCTAssertEqual(typed("((a)(b))", [.pairs]), parse("$((a)(b))$"))
    }
    func testLeaving() {
        XCTAssertEqual(typed("1/2=x", [.fraction, .leaving]), parse("$\\frac{1}{2}=x$"))
        XCTAssertEqual(typed("1/2=x", [.fraction]), parse("$\\frac{1}{2=x}$"))
        XCTAssertEqual(typed("x_{i=1}", [.leaving]), parse("$x_{i=1}$"), "自己写了花括号的不走")
    }
    /// 回删后按剩下的字重新找，移动光标就收起
    func testStaleHits() {
        run("mode.math")
        type("sqrt")
        run("delete.backward")
        XCTAssertEqual(hits, ["sqrt", "sqrt[]"])
        XCTAssertFalse(editor.wordHits!.isReady)
        run("move.left")
        XCTAssertNil(editor.wordHits)
        type("p")
        run("edit.selectAll")
        XCTAssertNil(editor.wordHits)
    }
    /// 内置的每一条都认得出来：没有读不懂的标记，也没有重复的键码
    func testBuiltIn() {
        let all = Settings.shared.words.flatMap(\.entries)
        XCTAssertGreaterThan(all.count, 100)
        XCTAssertEqual(Set(all.map(\.key)).count, all.count, "\(Dictionary(grouping: all, by: \.key).filter { $1.count > 1 }.keys)")
        for word in all {
            let made = word.inlines(Settings.shared.engine.markup)
            XCTAssertFalse(made.isEmpty, word.key)
            XCTAssertFalse(made.contains { $0.run?.text.contains("\\") == true }, word.key)
        }
    }

    // MARK: 词典

    /// 选空根号，收成 gh，再打 gh 换出来（EE-04-02、03）
    func testCollect() throws {
        run("mode.math")
        editor.insert(markup: "$\\sqrt{\\slot}$")
        run("edit.selectAll")
        run("dict.add")
        XCTAssertNotNil(editor.sheet)
        fill("替换设置/关键字", "g")
        XCTAssertEqual(try rows().flatMap { $0["buttons"] as? [[String: Any]] ?? [] }.first { $0["title"] as? String == "确定" }?["isEnabled"] as? Bool, false)
        fill("替换设置/关键字", "gh")
        fill("替换设置/说明", "根号")
        fill("替换设置/设为默认词典", "1")
        try press("确定")
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(Settings.shared.myWords.map(\.name), ["我的词典"])
        XCTAssertEqual(Settings.shared.wordSettings.target, "我的词典")
        run("move.documentEnd")
        run("mode.math")
        type("gh")
        XCTAssertEqual(hits, ["gh"])
        XCTAssertTrue(editor.set("words", "space"))
        XCTAssertEqual(content, parse("$\\sqrt{\\slot}\\sqrt{\\slot}$"))
        // 停用以后不再匹配
        Settings.shared.wordSettings.off = ["我的词典"]
        type("gh")
        XCTAssertEqual(hits, [])
    }
    /// 跨段不收；重置字号、样式的四种组合（EE-04-04、07）
    func testCollectRules() {
        editor.type("甲\n乙")
        run("edit.selectAll")
        run("dict.add")
        XCTAssertNil(editor.sheet)
        var word = Word(key: "aa", content: [.run("字", .normal, { var f = TextFormat(); (f.size, f.color, f.bold) = (20, "#FF0000", true); return f }())])
        for (size, look) in [(true, true), (true, false), (false, true), (false, false)] {
            (word.resetsSize, word.resetsLook) = (size, look)
            let f = word.inlines(Markup())[0].run!.format
            XCTAssertEqual(f.size, size ? nil : 20)
            XCTAssertEqual(f.color, look ? nil : "#FF0000")
            XCTAssertEqual(f.bold, look ? nil : true)
        }
    }
    /// 管理窗口：新建时停用、改名、导出再导入、删除（EE-04-05、08）
    func testManager() throws {
        run("dict.manager")
        try press("新建…")
        fill("名称/名称", String(repeating: "长", count: 51))
        XCTAssertTrue(try rows().contains { ($0["detail"] as? String)?.contains("51") == true })
        fill("名称/名称", "几何")
        try press("确定")
        let card = try XCTUnwrap(rows().first { $0["title"] as? String == "几何" })
        XCTAssertEqual(card["isOn"] as? Bool, false)
        Settings.shared.storeWords(WordBook(name: "几何", entries: [Word(key: "dc", note: "垂直", content: parse("$\\perp$"))]))
        fill("词典/几何", "")
        try press("重命名…")
        fill("名称/名称", "几何二")
        try press("确定")
        XCTAssertEqual(Settings.shared.myWords.map(\.name), ["几何二"])
        fill("save:json:几何二", "几何二.json")
        let file = try XCTUnwrap(editor.query("exported"))
        fill("open:json:词典", file.base64EncodedString())
        XCTAssertEqual(Set(Settings.shared.myWords.map(\.name)), ["几何二", "几何二 2"])
        XCTAssertEqual(Settings.shared.myWords[0].entries, Settings.shared.myWords[1].entries)
        try press("删除")
        XCTAssertEqual(Settings.shared.myWords.map(\.name), ["几何二"])
        try press("确定")
        XCTAssertNil(editor.sheet)
    }
    func testListInserts() throws {
        run("dict.pane")
        fill("查找/键码或说明", "二次方根")
        let id = try XCTUnwrap(rows().first { $0["title"] as? String == "sqrt" }?["id"] as? String)
        fill(id, "")
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(content, parse("$\\sqrt{\\slot}$"))
    }

    // MARK: 样式保护

    /// 混选时数学的粗斜不变，颜色照改；单独选数学时照改（EE-02-18、19）
    func testProtection() {
        editor.insert(markup: "字$x$母末")
        func pick(_ a: Int, _ b: Int) { editor.select(CaretSelection(anchor: Caret(paragraph: 0, offset: a), head: Caret(paragraph: 0, offset: b))) }
        func format(_ i: Int) -> TextFormat { content.unit(at: i)!.run!.format }
        let old = editor.document
        pick(0, 3)
        run("text.bold")
        XCTAssertEqual(format(0).bold, true)
        XCTAssertNotEqual(format(1).bold, true)
        run("edit.undo")
        XCTAssertEqual(editor.document, old)
        pick(1, 2)
        run("text.bold")
        XCTAssertEqual(format(1).bold, true)
        run("edit.undo")
        // 只保护数学颜色
        run("text.protect.mathColor")
        pick(0, 3)
        XCTAssertTrue(editor.set("text.color", "#C00000"))
        XCTAssertEqual(format(0).color, "#C00000")
        XCTAssertNil(format(1).color)
        run("edit.undo")
        // 整段：样式改了，受保护的字留着原来的颜色
        run("edit.selectAll")
        let was = editor.paragraph.style.color
        XCTAssertTrue(editor.set("text.color", "#C00000"))
        XCTAssertEqual(editor.paragraph.style.color, "#C00000")
        XCTAssertEqual(format(1).color ?? "#C00000", was)
        XCTAssertNil(format(0).color)
        run("edit.undo")
        // 关掉总开关就都改
        run("text.protect")
        pick(0, 3)
        run("text.bold")
        XCTAssertEqual(format(1).bold, true)
    }

    // MARK: 逐字修正、修饰、向量

    /// 在 ab 后按两次，依次改 b、a，光标不动（EE-03-13）
    func testLetters() {
        run("mode.math")
        editor.type("ab")
        let head = editor.text.head
        run("letter.bold")
        XCTAssertEqual(content.unit(at: 1)!.run!.format.bold, true)
        XCTAssertNil(content.unit(at: 0)!.run!.format.bold)
        run("letter.bold")
        XCTAssertEqual(content.unit(at: 0)!.run!.format.bold, true)
        XCTAssertEqual(editor.text.head, head)
        XCTAssertEqual(editor.mode, .math)
        run("letter.bold")
        XCTAssertNotNil(editor.message)
        // 光标动过就重新从光标前数
        run("move.left"); run("move.right")
        run("letter.plain")
        XCTAssertNotEqual(content.unit(at: 1)!.run!.format.bold, true)
        run("letter.upright")
        XCTAssertEqual(content.unit(at: 0)!.run!.format.italic, false)
    }
    /// 箭头加在前一个字上，再加横线就叠起来；几个字的箭头另起一个框（EE-03-16、17）
    func testAccents() {
        run("mode.math")
        editor.type("a")
        editor.insert(markup: "$\\vec{\\slot}$")
        XCTAssertEqual(content, parse("$\\vec{a}$"))
        editor.insert(markup: "$\\bar{\\slot}$")
        XCTAssertEqual(content, [.accent(.bar, parse("$\\vec{a}$"))])
        run("edit.undo"); run("edit.undo")
        editor.insert(markup: "$\\vecbox{\\slot}$")
        XCTAssertEqual(content.length, 2)
        editor.type("AB")
        XCTAssertEqual(content, parse("$a\\vec{AB}$"))
    }
    func testVectorSheet() throws {
        editor.insert(markup: "$a+F+x+AB$")
        run("edit.vector")
        fill("字母范围/范围", "1")
        fill("字母范围/字母", "c-a")
        XCTAssertFalse(try rows().last!["buttons"].map { ($0 as! [[String: Any]])[0]["isEnabled"] as! Bool }!)
        fill("字母范围/字母", "a-c,F,A,B")
        fill("其他条件/只改粗体的字母", "0")
        fill("其他条件/连着的几个字母不改", "1")
        try press("确定")
        XCTAssertEqual(content, parse("$\\vec{a}+\\vec{F}+x+AB$"))
    }
    func testVectorRule() {
        XCTAssertEqual(VectorRule.letters("a-c,F，G"), ["a", "b", "c", "F", "G"])
        for bad in ["", "ab", "a-", "a-C", "1"] { XCTAssertNil(VectorRule.letters(bad), bad) }
    }

    /// 特殊字符：按编码找、插入、记住最近用过的（EE-03-09）
    func testCharacters() throws {
        run("insert.specialSymbol")
        fill("编码/十六进制", "24C9")
        try press("插入")
        XCTAssertEqual(editor.document.paragraphs[0].plainText, "Ⓣ")
        XCTAssertNotNil(editor.sheet)
        XCTAssertEqual(Settings.shared.read("设置", "最近的字符", as: [String].self), ["Ⓣ"])
        for g in Settings.shared.characters.groups { XCTAssertEqual(Set(g.text).count, g.text.count, g.title) }
    }
}
