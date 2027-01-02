import CEdu
import CoreBase
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 面板和窗口：列出哪些行，改一行以后文档变成什么样；还有查找、格式刷、复制粘贴、标尺、导航
final class FormsTests: CoreTestCase {
    private var editor = Editor()
    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["wsd", "word", "symbols", "figures", "fonts", "page", "theme", "input", "search", "ornaments", "repair", "recognize", "calculate", "drawing", "styles"] {
            XCTAssertTrue((try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) } ?? false, name)
        }
    }
    override func setUp() { super.setUp(); editor = Editor(); Settings.shared.writes = [] }

    private struct Row { var id: String, kind: String, all: [String: Any] }
    private func form(_ name: String) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("form." + name))) as? [String: Any]) }
    private func rows(_ name: String) throws -> [Row] {
        try XCTUnwrap(form(name)["groups"] as? [[String: Any]]).flatMap { $0["rows"] as! [[String: Any]] }.map { Row(id: $0["id"] as! String, kind: $0["kind"] as! String, all: $0) }
    }
    private func buttons(_ name: String) throws -> [[String: Any]] {
        let form = try form(name)
        return (form["footer"] as! [[String: Any]]) + (try rows(name)).flatMap { $0.all["buttons"] as? [[String: Any]] ?? [] }
    }
    /// 按标题点按钮
    private func press(_ title: String, in name: String = "sheet", file: StaticString = #filePath, line: UInt = #line) throws {
        let b = try XCTUnwrap(buttons(name).first { $0["title"] as? String == title }, "没有按钮 \(title)", file: file, line: line)
        XCTAssertEqual(b["isEnabled"] as? Bool, true, title, file: file, line: line)
        XCTAssertTrue(editor.set("form.\(name).\(b["id"] as! String)", ""), title, file: file, line: line)
    }
    private func value(_ id: String, in name: String) throws -> String? { try XCTUnwrap(rows(name).first { $0.id == id }, id).all["value"] as? String }
    private func set(_ id: String, _ value: String, in name: String = "sheet", file: StaticString = #filePath, line: UInt = #line) { XCTAssertTrue(editor.set("form.\(name).\(id)", value), id, file: file, line: line) }
    @discardableResult private func run(_ name: String) -> Bool { Commands.run(name, in: editor, extend: false) }
    private func message() -> String { editor.query("message").map { String(decoding: $0, as: UTF8.self) } ?? "" }
    private func fill(_ lines: String...) { editor.type(lines.joined(separator: "\n")) }
    private var texts: [String] { editor.document.paragraphs.map(\.plainText) }

    /// 各页、各窗口都能列出来，编号不重复，小图画得出来
    func testEveryForm() throws {
        fill("1. 已知集合A，则（ ）", "A. 1 B. 2 C. 3 D. 4", "2. 计算____")
        for sheet in ["", "style.manager", "layout.tabs", "question.boxes", "insert.answers", "show.hidden", "file.print", "question.batch", "search.organize"] {
            if !sheet.isEmpty { XCTAssertTrue(run(sheet), sheet) }
            for name in sheet.isEmpty ? ["paragraph", "document", "template"] : ["sheet"] {
                let rows = try rows(name), ids = rows.map(\.id) + (try buttons(name)).map { $0["id"] as! String }
                XCTAssertFalse(rows.isEmpty, sheet + name)
                XCTAssertEqual(Set(ids).count, ids.count, sheet + name)
                XCTAssertEqual(editor.query("form." + name), editor.query("form." + name), "同样的内容两次要一样")
                for i in rows.compactMap({ ($0.all["picture"] as? [String: Any])?["index"] as? Int }).prefix(3) {
                    let p = try XCTUnwrap(editor.form(name)?.picture(i)), canvas = Canvas()
                    p.draw(canvas)
                    XCTAssertTrue(p.size.width > 10 && p.size.height > 5 && !canvas.finish().isEmpty, "\(sheet)\(name) 图 \(i)")
                }
            }
            if !sheet.isEmpty { run("sheet.close"); XCTAssertNil(editor.query("form.sheet")) }
        }
    }

    func testParagraphPane() throws {
        fill("一段文字")
        for row in try rows("paragraph") where row.kind == "number" {
            let old = Double(row.all["value"] as! String)!, step = row.all["step"] as! Double, before = editor.document
            set(row.id, "\(old + step)", in: "paragraph")
            XCTAssertNotEqual(editor.document, before, row.id)
            XCTAssertEqual(Double(try XCTUnwrap(value(row.id, in: "paragraph")))!, old + step, accuracy: 0.011, row.id)
            XCTAssertTrue(run("edit.undo"))
            XCTAssertEqual(editor.document, before, row.id)
        }
        // 超出范围的收回来，不是数的不理
        let size = try XCTUnwrap(rows("paragraph").first { $0.id.hasSuffix("字号") })
        set(size.id, "100000", in: "paragraph")
        XCTAssertEqual(Double(try XCTUnwrap(value(size.id, in: "paragraph"))), size.all["upper"] as? Double)
        set(size.id, "abc", in: "paragraph")
        XCTAssertFalse(editor.set("form.paragraph.没有这行", "1"))
        XCTAssertFalse(editor.set("form.sheet.没有窗口", "1"))
    }

    func testPagePane() throws {
        set("页边距/上", "31", in: "document")
        XCTAssertEqual(editor.document.page.top, 31)
        XCTAssertEqual(try value("页边距/上", in: "document"), "31")
        let big = try XCTUnwrap((rows("document").first { $0.id == "纸张/大小" }?.all["options"] as? [String])?.firstIndex { $0.hasPrefix("A3") })
        set("纸张/大小", "\(big)", in: "document")
        XCTAssertEqual(editor.document.page.width, 297)
        set("纸张/方向", "1", in: "document")
        XCTAssertEqual(editor.document.page.width, 420)
        // 连着改同一项算一次撤销
        let count = editor.undos.count
        set("页边距/左", "11", in: "document"); set("页边距/左", "12", in: "document")
        XCTAssertEqual(editor.undos.count, count + 1)
    }

    func testAnswerBoxesAndSheet() throws {
        fill("1. 已知集合A，则（ ）", "A. 1 B. 2 C. 3 D. 4", "答案：B", "2. 计算1+1的值", "答案：2")
        run("question.batch")
        try press("转成试题")
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(Set(editor.document.paragraphs.compactMap { $0.question?.id }).count, 2)
        XCTAssertTrue(message().contains("2 道试题"))
        run("insert.answers")
        try press("插入")
        XCTAssertNotNil(editor.document.answerSheetRange)
        XCTAssertEqual(editor.document.edition.answers, .hidden)
        run("insert.answers")
        XCTAssertEqual(try form("sheet")["title"] as? String, "更新答案和解析")
        try press("取消")
        XCTAssertNil(editor.sheet)
    }

    func testAnswerBoxes() throws {
        fill("空集是任何集合的子集")
        run("question.toggle")
        run("question.boxes")
        XCTAssertEqual(try buttons("sheet").first { $0["title"] as? String == "加上" }?["isEnabled"] as? Bool, false, "没有选项也没有横线")
        set("加哪些/其余只有一段题目的题加判断框", "1")
        try press("加上")
        _ = message()
        XCTAssertTrue(editor.document.paragraphs[0].content.contains { if case .choice = $0 { true } else { false } })
    }

    func testImposition() throws {
        run("file.print")
        let pages = try XCTUnwrap(form("sheet")["pages"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(pages["count"] as! Int, 1)
        XCTAssertFalse(editor.drawSheet(page: 0).isEmpty)
        XCTAssertTrue(editor.drawSheet(page: 99).isEmpty)
        let before = editor.document
        set("排列/对齐", "1")
        set("打印纸/四周留边", "12")
        XCTAssertEqual(try value("打印纸/四周留边", in: "sheet"), "12")
        XCTAssertEqual(editor.document, before, "拼版不改文档")
    }

    func testTabsAndRuler() throws {
        fill("甲\t乙")
        run("layout.tabs")
        try press("添加")
        XCTAssertEqual(editor.paragraph.style.tabs.map(\.position), [20])
        set("第 1 个/位置", "3.5")
        XCTAssertEqual(editor.paragraph.style.tabs.map(\.position), [35])
        run("sheet.close")
        XCTAssertTrue(editor.set("ruler.kind", "1"))
        XCTAssertTrue(editor.set("ruler.add", "\(60 * pointsPerMM)"))
        XCTAssertEqual(editor.paragraph.style.tabs.map(\.position), [35, 60])
        XCTAssertEqual(editor.paragraph.style.tabs[1].kind, TabStop.Kind.allCases[1])
        let count = editor.undos.count
        for mm in [61.0, 62, 63.1] { XCTAssertTrue(editor.set("ruler.move", "1 \(mm * pointsPerMM)")) }
        XCTAssertEqual(editor.paragraph.style.tabs[1].position, 63)
        XCTAssertEqual(editor.undos.count, count + 1, "拖一次算一次撤销")
        XCTAssertTrue(editor.set("ruler.remove", "0"))
        XCTAssertEqual(editor.paragraph.style.tabs.map(\.position), [63])
        XCTAssertFalse(editor.set("ruler.remove", "5"))
        XCTAssertNotNil(editor.query("ruler"))
    }

    func testFormula() throws {
        XCTAssertTrue(editor.set("table.insert", "2 3"))
        let place = editor.text.head
        editor.type("3")
        editor.move(editor.document.moved(editor.text.head, forward: true), extend: false) ? () : ()
        editor.type("4")
        editor.move(editor.document.moved(editor.text.head, forward: true), extend: false) ? () : ()
        XCTAssertNotEqual(editor.text.head, place)
        XCTAssertEqual(editor.mode, .normal, "格子里照常打字")
        editor.insert(markup: #"$\frac{\slot}{\slot}$"#)
        XCTAssertEqual(editor.mode, .math)
        run("edit.undo")
        run("table.formula")
        // 点前两格，把地址拼进去
        let cells = try XCTUnwrap(rows("sheet").first { $0.kind == "cells" })
        set(cells.id, "0")
        set("公式/=", try XCTUnwrap(value("公式/=", in: "sheet")) + "+B1")
        XCTAssertEqual(try value("公式/=", in: "sheet"), "A1+B1")
        XCTAssertEqual(try rows("sheet").first { $0.id.hasPrefix("结果/") }?.all["detail"] as? String, "7")
        try press("确定")
        XCTAssertTrue(editor.document.paragraphs.contains { $0.plainText.contains("7") })
        run("table.formula")
        set("公式/=", "SUM(")
        XCTAssertEqual(try rows("sheet").first { $0.id.hasPrefix("结果/") }?.kind, "notice")
        XCTAssertEqual(try buttons("sheet").first { $0["title"] as? String == "确定" }?["isEnabled"] as? Bool, false)
    }

    func testStyleManager() throws {
        fill("第一段", "第二段")
        run("style.manager")
        let before = editor.document
        try press("编辑")
        XCTAssertEqual(try form("sheet")["title"] as? String, "编辑样式")
        let size = try XCTUnwrap(rows("sheet").first { $0.id.hasSuffix("字号") }).id
        set(size, "20")
        try press("确定")
        XCTAssertEqual(try form("sheet")["title"] as? String, "段落样式管理器", "关掉上面的窗口，回到下面的")
        XCTAssertEqual(editor.document, before, "点完成以前不写进文档")
        try press("应用到所有类似段落")
        XCTAssertEqual(editor.document.paragraphs.map(\.style.size), [20, 20])
        set("整张表/设为我的默认", "1")
        try press("完成")
        let write = try XCTUnwrap(editor.query("writes"))
        XCTAssertTrue(String(decoding: write, as: UTF8.self).contains("样式"))
        XCTAssertNil(editor.query("writes"), "取走就没有了")
        XCTAssertEqual(Editor().paragraph.style.size, 20, "新文档用我的默认")
        Settings.shared.remove("样式", "我的默认样式")
        XCTAssertNotEqual(Editor().paragraph.style.size, 20)
    }

    /// LaTeX 字形的分式上下两行挨着时不能叠上
    func testFractionRows() throws {
        // 用自己的一份，不动大家共用的设置
        var engine = Settings.shared.engine, fonts = MathFonts()
        (fonts.variable, fonts.upright, fonts.symbol) = ("PaperSmithMath-Italic", "PaperSmithMath", "PaperSmithMath-Symbol")
        engine.mathFamilies["LaTeX"] = fonts
        for text in ["\\frac{3}{5}", "\\frac{16}{25}", "\\frac{y}{g}", "\\frac{\\frac{1}{2}}{3}"] {
            editor.edit { d, _ in
                d.paragraphs = (0..<2).map { _ in var p = Paragraph(kind: .body, content: engine.markup.parse("$" + text + "$"), style: ParagraphStyle()); p.style.mathFont = "LaTeX"; return p }
                return CaretSelection(Caret(paragraph: 0))
            }
            let ink = engine.layout(editor.document).pages[0].lines.map { line -> (top: CGFloat, bottom: CGFloat) in
                let all = line.ops.compactMap { op -> CGRect? in if case .glyphs(let run, let at, _) = op { Host.services.ink(run).offsetBy(dx: at.x, dy: at.y + line.baseline) } else { nil } }
                return (all.map(\.minY).min() ?? 0, all.map(\.maxY).max() ?? 0)
            }
            XCTAssertGreaterThan(ink[1].top - ink[0].bottom, 0.8, text)
        }
    }

    func testMathLook() throws {
        let json = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../qt/resources/mathlook.json")
        XCTAssertTrue(Settings.shared.load("mathlook", try Data(contentsOf: json)))
        for sample in Settings.shared.math.samples.values {
            let text = Settings.shared.engine.markup.parse(sample.replacingOccurrences(of: "\n", with: ""))
            XCTAssertFalse(text.contains { $0.run?.text.contains("\\") == true }, "预览的公式都认得出来")
        }
        fill("第一段")
        run("text.style")
        set("是文字的百分之几/上标和下标", "70")
        set("间距/矩阵左右两列之间", "60")
        XCTAssertEqual(editor.document.mathLook, MathLook(), "点确定以前不写进文档")
        set("/segments", "1")
        set("外形/积分号", "1")
        set("这些地方的分式自动用小号/根号里的分式", "1")
        set("里面上下不一样高时，括号怎么画/花括号", "3")
        set("/segments", "2")
        set("各类字符的字体/带箭头的向量", "1")
        let sample = try XCTUnwrap(rows("sheet").first { $0.kind == "sample" })
        XCTAssertNotNil(sample.all["picture"])
        set("整套换掉/设为我的默认", "1")
        try press("确定")
        let look = editor.document.mathLook
        XCTAssertEqual([look.script.first, look.matrixColumn, look.fit(.curly).rawValue], [70, 60, 3])
        XCTAssertTrue(look.uprightIntegral && look.shrinks == [.root] && look.faces[.vector]?.font != nil)
        XCTAssertEqual(Editor().document.mathLook, look, "新文档用我的默认")
        run("edit.undo")
        XCTAssertEqual(editor.document.mathLook, MathLook(), "一次撤销还原")
        Settings.shared.remove("样式", "我的公式样式")
        XCTAssertEqual(Editor().document.mathLook, Settings.shared.math.standard)
        XCTAssertNotNil(Settings.shared.math.standard.family, "新文档用 LaTeX 的字形")
        run("text.style")
        try press("EE 原始设置")
        try press("确定")
        XCTAssertEqual(editor.document.mathLook.integral, .init(200, 180))
        run("text.style")
        set("/segments", "2")
        set("整份文档/数学字体", String(Settings.shared.fonts.mathFamilies.firstIndex { $0.name == "LaTeX" }!))
        try press("矩阵紧一点")
        try press("确定")
        XCTAssertEqual(editor.document.mathLook.family, "LaTeX", "换一套大小，字体留着")
    }

    func testOrnaments() throws {
        fill("标题")
        XCTAssertGreaterThan(Settings.shared.ornaments.count, 2)
        try press("选择装饰…", in: "paragraph")
        let card = try XCTUnwrap(rows("sheet").first { $0.kind == "card" })
        set(card.id, "")
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(editor.paragraph.style.ornament, Settings.shared.ornaments[0])
        try press("调整…", in: "paragraph")
        let board = try XCTUnwrap(rows("sheet").first { $0.kind == "board" })
        let number = try XCTUnwrap(value("编号/左右位置", in: "sheet"))
        set(board.id, "0 33")
        XCTAssertNotEqual(try value("编号/左右位置", in: "sheet"), number)
        try press("应用")
        XCTAssertNotEqual(editor.paragraph.style.ornament, Settings.shared.ornaments[0])
        try press("收藏", in: "paragraph")
        XCTAssertEqual(editor.myOrnaments.count, 1)
        editor.myOrnaments.forEach { Settings.shared.remove("标题装饰", $0.name) }
        try press("清除", in: "paragraph")
        XCTAssertNil(editor.paragraph.style.ornament)
    }

    /// 题号标签：光标在题目下面也能打开；能写字、换颜色；画成图的字写不了时换成能写字的
    func testLabel() throws {
        try run("question.new.choice")
        let title = try XCTUnwrap(editor.labelled)
        XCTAssertEqual(editor.document.paragraphs[title].kind, .questionTitle)
        editor.select(CaretSelection(Caret(paragraph: title + 1, offset: 0)))
        XCTAssertNotEqual(editor.paragraph.kind, .questionTitle)
        try run("style.ornament")
        XCTAssertEqual(editor.selection.lowerBound, title)
        let plain = try XCTUnwrap(Settings.shared.ornaments.first { !$0.takesText })
        set(try XCTUnwrap(rows("sheet").first { $0.kind == "card" && $0.all["title"] as? String == plain.name }).id, "")
        XCTAssertNotNil(editor.sheet, "换了样子还能接着改")
        XCTAssertEqual(editor.paragraph.style.ornament?.name, plain.name)
        set(try XCTUnwrap(rows("sheet").first { $0.kind == "color" }).id, "#C00000")
        XCTAssertEqual(editor.paragraph.style.ornament?.mainColor, "#C00000")
        set(try XCTUnwrap(rows("sheet").first { $0.all["title"] as? String == "标签上的字" }).id, "练")
        XCTAssertEqual(editor.paragraph.style.ornament?.takesText, true)
        XCTAssertEqual(editor.paragraph.style.ornament?.mainColor, "#C00000", "颜色留着")
        XCTAssertEqual(editor.document.numbering()[editor.paragraph.id], "练1")
        // 点在标签上
        let line = try XCTUnwrap(editor.layout.firstLine(of: title)), x = Double(line.line.spots.map(\.x).min()!)
        func label(_ x: Double) -> Bool { String(decoding: editor.spot("\(line.page) \(x) \(line.line.frame.midY) 3") ?? Data(), as: UTF8.self).contains("\"label\":true") }
        XCTAssertTrue(label(x - 10))
        XCTAssertFalse(label(x + 5))
        try press("不用标签")
        XCTAssertNil(editor.paragraph.style.ornament)
        XCTAssertFalse(label(x - 10))
        try press("完成")
        XCTAssertNil(editor.sheet)
    }

    // MARK: 查找、格式刷、复制粘贴

    private struct Found: Decodable { var count: Int, current: Int?, problem: String? }
    private func found() throws -> Found { try JSONDecoder().decode(Found.self, from: XCTUnwrap(editor.query("search"))) }

    func testSearch() throws {
        fill("一二一", "二一", "其他")
        editor.select(CaretSelection(Caret(paragraph: 0)))
        run("edit.find")
        XCTAssertTrue(editor.set("search.query", #"{"pattern":"一","replacement":"壹","isRegex":false,"matchesCase":false,"matchesWidth":true,"wholeWord":false,"isWordList":false}"#))
        XCTAssertEqual(try found().count, 3)
        run("edit.findNext")
        XCTAssertEqual(try found().current, 0)
        run("edit.findPrevious")
        XCTAssertEqual(try found().current, 2, "到头了从另一头接着找")
        XCTAssertFalse(editor.matchRects(page: 0).isEmpty)
        run("search.replaceOne")
        XCTAssertEqual(texts, ["一二一", "二壹", "其他"])
        XCTAssertEqual(try found().count, 2)
        run("search.replaceAll")
        XCTAssertEqual(texts, ["壹二壹", "二壹", "其他"])
        XCTAssertTrue(message().contains("2 处"))
        run("edit.undo")
        XCTAssertEqual(try found().count, 2, "撤销以后重新找")
        XCTAssertTrue(editor.set("search.keep", ""))
        XCTAssertEqual(editor.ownPresets.map(\.title), ["一 → 壹"])
        editor.ownPresets = []
        XCTAssertTrue(editor.set("search.query", #"{"pattern":"(","replacement":"","isRegex":true,"matchesCase":false,"matchesWidth":true,"wholeWord":false,"isWordList":false}"#))
        XCTAssertNotNil(try found().problem)
        run("search.close")
        XCTAssertTrue(editor.matchRects(page: 0).isEmpty)
    }

    func testPainter() {
        fill("红字普通", "第二段")
        func pick(_ p: Int, _ r: Range<Int>) { editor.select(CaretSelection(anchor: Caret(paragraph: p, offset: r.lowerBound), head: Caret(paragraph: p, offset: r.upperBound))) }
        pick(0, 0..<2)
        XCTAssertTrue(editor.set("text.color", "#FF0000"))
        run("edit.formatPainter")
        pick(1, 0..<2)
        XCTAssertTrue(run("painter.apply"))
        XCTAssertEqual(editor.look(\.color, \.color), "#FF0000")
        XCTAssertTrue(run("painter.stop"))
        XCTAssertFalse(run("painter.apply"))
        // 没选字时刷整段的样式
        editor.select(CaretSelection(Caret(paragraph: 0)))
        run("align.center"); run("edit.formatPainter")
        editor.select(CaretSelection(Caret(paragraph: 1)))
        run("painter.apply")
        XCTAssertEqual(editor.paragraph.style.align, .center)
    }

    func testCopyPaste() throws {
        fill("分式")
        editor.insert(markup: #"$\frac{1}{2}$"#)
        run("edit.selectAll")
        let rich = String(decoding: try XCTUnwrap(editor.query("copy.fragment")), as: UTF8.self)
        XCTAssertTrue(String(decoding: try XCTUnwrap(editor.query("copy.latex")), as: UTF8.self).contains(#"\frac{1}{2}"#))
        let other = Editor()
        XCTAssertTrue(other.set("paste.fragment", rich))
        XCTAssertEqual(other.document.paragraphs[0].content, editor.document.paragraphs[0].content)
        XCTAssertFalse(other.set("paste.fragment", "不是"))
        let third = Editor()
        XCTAssertTrue(third.set("paste.text", #"解 $\sqrt{x}$"#))
        XCTAssertTrue(third.document.paragraphs[0].content.contains { $0.run == nil }, "认出了根号")
        XCTAssertTrue(third.set("paste.text", "两行\r\n文字"))
        XCTAssertEqual(third.document.paragraphs.count, 2)
    }

    // MARK: 导航、鼠标、导出

    func testOutlineAndSpot() throws {
        fill("章标题", "正文")
        editor.select(CaretSelection(Caret(paragraph: 0)))
        run("para.heading1")
        let outline = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("outline"))) as? [String: Any])
        XCTAssertEqual((outline["entries"] as? [[String: Any]])?.count, 1)
        XCTAssertTrue(editor.set("outline.go", "1"))
        XCTAssertEqual(editor.text.head.paragraph, 1)
        XCTAssertTrue(editor.set("outline.toggle", "2"))
        XCTAssertFalse(editor.outlineCategories.contains(.two))
        XCTAssertNotNil(editor.query("status"))

        // 答题括号：点中后列出字母，选了就写进去
        editor.replaceSelection(with: [.choice("")])
        let list = editor.document.paragraphs[1].content
        let caret = Caret(paragraph: 1, offset: try XCTUnwrap((0..<list.length).first { if case .choice? = list.unit(at: $0) { true } else { false } }))
        let box = try XCTUnwrap(editor.layout.rects(of: CaretRange(caret, caret.at(caret.offset + 1)), page: 0).first)
        let at = "0 \(box.midX) \(box.midY)"
        let spot = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("spot \(at) 3"))) as? [String: Any])
        XCTAssertEqual((spot["answers"] as? [[String: Any]])?.first?["title"] as? String, "A")
        XCTAssertTrue(editor.set("answer", "\(at) 1"))
        XCTAssertTrue(editor.document.paragraphs[1].content.contains(.choice("B")))
        XCTAssertTrue(editor.set("answer", "\(at) 0"))
        XCTAssertTrue(editor.document.paragraphs[1].content.contains(.choice("AB")), "字母可以多选")
        // 左侧空白按行选
        editor.click(page: 0, at: CGPoint(x: 5, y: box.midY), .line)
        XCTAssertFalse(editor.text.isEmpty)
    }

    func testExport() throws {
        fill("题", "答案段")
        run("question.batch"); run("sheet.close")
        XCTAssertTrue(editor.set("export", "pdf"))
        let cards = try rows("sheet").filter { $0.kind == "card" }
        XCTAssertEqual(cards.count, 2)
        set(cards[1].id, "")
        _ = editor.query("form.sheet")
        XCTAssertEqual(editor.exportEdition, .student)
        let button = try XCTUnwrap(buttons("sheet").first { ($0["id"] as! String).hasPrefix("export:pdf:") })
        XCTAssertTrue((button["id"] as! String).contains("学生卷"))
        set(button["id"] as! String, "")
        XCTAssertNil(editor.exportEdition, "导出完回到文档自己的版本")
        XCTAssertEqual(editor.document.edition, .all)
    }

    func testPicture() throws {
        // 1×1 的 PNG
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        XCTAssertTrue(editor.set("insert.picture", "96 \(png)"))
        XCTAssertEqual(editor.document.pictures.count, 1)
        XCTAssertEqual(editor.document.usedFigures.count, 1)
        XCTAssertFalse(editor.set("insert.picture", "96 AAAA"))
        XCTAssertFalse(message().isEmpty)
    }
}
