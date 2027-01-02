import CoreBase
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 目录、书签、脚注和尾注
final class ReferencesTests: CoreTestCase {
    private var editor = Editor()
    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "fonts", "page", "theme", "input", "repair", "styles", "wsd", "word", "notes", "latex", "drawing"] {
            XCTAssertTrue((try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) } ?? false, name)
        }
    }
    override func setUp() { super.setUp(); editor = Editor() }

    private func run(_ name: String) { XCTAssertTrue(Commands.run(name, in: editor, extend: false), name) }
    private func rows() throws -> [[String: Any]] {
        let form = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("form.sheet"))) as? [String: Any])
        return (form["groups"] as! [[String: Any]]).flatMap { $0["rows"] as! [[String: Any]] } + (form["footer"] as! [[String: Any]]).map { ["buttons": [$0]] }
    }
    private func press(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let b = try XCTUnwrap(rows().flatMap { $0["buttons"] as? [[String: Any]] ?? [] }.first { $0["title"] as? String == title }, "没有按钮 " + title, file: file, line: line)
        XCTAssertEqual(b["isEnabled"] as? Bool, true, title, file: file, line: line)
        XCTAssertTrue(editor.set("form.sheet.\(b["id"] as! String)", ""), file: file, line: line)
    }
    private func texts(_ range: Range<Int>) -> [String] { range.map { editor.document.paragraphs[$0].content.map { $0 == .tab ? "→" : $0.plainText }.joined() } }
    private static let filler = String(repeating: "这里是一段用来占地方的正文文字，写得长一点好让它折成几行。", count: 14)

    /// 大标题、空段、两级标题，中间隔着长正文
    private func makeBook() {
        for (kind, text) in [("bigTitle", "必修一"), ("body", ""), ("heading1", "集合"), ("body", Self.filler), ("heading2", "集合的概念"), ("body", Self.filler), ("subtitle", "副标题"),
                             ("heading1", "函数"), ("body", Self.filler), ("heading2", "$y=x^2$ 的图象"), ("body", Self.filler)] {
            run("para." + kind)
            if !text.isEmpty { editor.insert(markup: text) }
            editor.mode = .normal
            run("insert.newline")
        }
        editor.select(CaretSelection(Caret(paragraph: 1)))
    }
    private func again(_ d: Document) throws -> Document { try Document.wsd(d.wsdData(map: Settings.shared.map), name: "", map: Settings.shared.map) }

    // MARK: 目录

    /// 和 EE 插的目录比过：副标题不进，每级缩进 1.5 字，编号后面空一格，点线，页码不加粗
    func testContents() throws {
        makeBook()
        run("insert.toc")
        try press("插入")
        let range = try XCTUnwrap(editor.document.contentsRange(near: 0))
        XCTAssertEqual(range, 1..<6)
        XCTAssertEqual(texts(range).map { String($0.split(separator: "→")[0]) }, ["必修一", "一、 集合", "集合的概念", "二、 函数", "y=x² 的图象"])
        XCTAssertEqual(range.map { editor.document.paragraphs[$0].style.leftIndent }, [1, 2.5, 4, 2.5, 4])
        XCTAssertTrue(range.allSatisfy { editor.document.paragraphs[$0].style.endTab == .dots && editor.document.paragraphs[$0].kind == .special })
        // 页码和标题真在的那一页一样
        let layout = editor.outputLayout, labels = layout.pageLabels
        for i in range {
            let target = try XCTUnwrap(editor.document.heading(ofEntry: i))
            XCTAssertEqual(String(texts(i..<i + 1)[0].split(separator: "→")[1]), labels[layout.firstLine(of: target)!.page])
        }
        XCTAssertGreaterThan(layout.pages.count, 1)
        // 点目录跳到标题
        XCTAssertTrue(editor.follow(Caret(paragraph: 4)))
        XCTAssertEqual(editor.paragraph.plainText, "函数")
        // 改了标题再更新，还是那一份
        editor.select(CaretSelection(editor.document.end(of: editor.selection.lowerBound)))
        editor.type("初步")
        run("insert.toc.update")
        XCTAssertEqual(editor.document.contentsRange(near: 0), range)
        XCTAssertTrue(texts(range)[3].hasPrefix("二、 函数初步→"))
        // 自己不会列进去
        XCTAssertEqual(editor.document.headings().count, 5)
        XCTAssertTrue(editor.undo() && editor.undo())
        // 存成 .wsd 再打开还认得
        XCTAssertTrue(editor.redo())
        let read = try again(editor.document)
        XCTAssertEqual(read.contentsRange(near: 0), range)
        XCTAssertEqual(read.heading(ofEntry: 4), editor.document.heading(ofEntry: 4))
        XCTAssertEqual(read.paragraphs[2].style.leftIndent, 2.5, accuracy: 0.01)
    }
    /// 只列两级、不要页码；更新时照原来的选法
    func testContentsOptions() throws {
        makeBook()
        editor.placeContents(ContentsOptions(depth: 2, leader: .none, showsPages: false))
        XCTAssertEqual(texts(1..<4), ["必修一→", "一、 集合→", "二、 函数→"])
        let options = editor.document.contentsOptions(of: 1..<4)
        XCTAssertEqual(options, ContentsOptions(depth: 2, leader: .none, showsPages: false))
        run("insert.toc.update")
        XCTAssertEqual(texts(1..<4), ["必修一→", "一、 集合→", "二、 函数→"])
        // 没有标题时说明原因，文档不变
        editor = Editor()
        editor.placeContents(ContentsOptions())
        XCTAssertEqual(editor.document.paragraphs.count, 1)
        XCTAssertNotNil(editor.message)
    }

    // MARK: 书签

    func testBookmarks() throws {
        makeBook()
        editor.select(CaretSelection(Caret(paragraph: 3, offset: 5)))
        editor.addBookmark("定义")
        editor.select(CaretSelection(Caret(paragraph: 0, offset: 1)))
        editor.addBookmark("开头 a")
        XCTAssertEqual(editor.document.bookmarks.map(\.name), ["开头 a", "定义"])
        XCTAssertEqual(editor.document.paragraphs[0].plainText, "必修一")
        // 存成 .wsd 再打开，名字和位置都在；再加一个也写得回去
        var read = try again(editor.document)
        XCTAssertEqual(read.bookmarks.map(\.name), ["开头 a", "定义"])
        XCTAssertEqual(read.bookmarks[1].caret, Caret(paragraph: 3, offset: 5))
        read.paragraphs[5].content.insert(.bookmark("第三个"), at: 0)
        XCTAssertEqual(try again(read).bookmarks.map(\.name), ["开头 a", "定义", "第三个"])
        // 同名的挪过去；窗口里删除、清空、定位
        editor.select(CaretSelection(Caret(paragraph: 3, offset: 9)))
        editor.addBookmark("定义")
        XCTAssertEqual(editor.document.bookmarks.map(\.caret), [Caret(paragraph: 0, offset: 1), Caret(paragraph: 3, offset: 8)])
        run("insert.bookmark")
        XCTAssertTrue(editor.set("form.sheet.已有的书签/定义", ""))
        try press("定位")
        XCTAssertNil(editor.sheet)
        XCTAssertEqual(editor.text.head, Caret(paragraph: 3, offset: 9))
        run("insert.bookmark")
        XCTAssertTrue(editor.set("form.sheet.已有的书签/定义", ""))
        try press("删除")
        XCTAssertEqual(editor.document.bookmarks.map(\.name), ["开头 a"])
        try press("清空")
        XCTAssertTrue(editor.document.bookmarks.isEmpty)
        XCTAssertEqual(editor.document.paragraphs[3].plainText, Self.filler)
    }

    // MARK: 注释

    private func note(_ i: Int, _ offset: Int) -> Note? { if case .note(let n)? = editor.document.paragraphs[i].content.unit(at: offset) { n } else { nil } }

    /// 插入以后光标在页底，打字、回车、退格都在注文里；编号连着编，注文在页底
    func testFootnotes() throws {
        makeBook()
        editor.select(CaretSelection(Caret(paragraph: 3, offset: 6)))
        run("insert.footnote")
        editor.type("见课本第二页")
        XCTAssertEqual(note(3, 6)?.rows, [[.text("见课本第二页", .normal)]])
        run("insert.newline")
        editor.type("第二段")
        XCTAssertEqual(note(3, 6)?.rows.count, 2)
        XCTAssertEqual(editor.mode, .normal)
        // 光标在页底，比正文低
        let place = try XCTUnwrap(editor.layout.rect(of: editor.text.head)), page = editor.layout.pages[place.page]
        XCTAssertEqual(page.notes.count, 2)
        XCTAssertGreaterThan(place.rect.minY, page.lines.last!.frame.maxY)
        XCTAssertEqual(page.notes.last!.frame.maxY, page.content.maxY, accuracy: 0.01)
        XCTAssertLessThan(page.lines.last!.frame.maxY, page.notes[0].frame.minY)
        // 点注文回到注文里，上下键只在注文之间走
        let hit = try XCTUnwrap(editor.layout.caret(at: CGPoint(x: place.rect.minX, y: place.rect.midY), page: place.page))
        XCTAssertEqual(hit, editor.text.head)
        run("move.up")
        XCTAssertEqual(editor.text.head.path.last?.slot, 0)
        run("move.up")
        XCTAssertEqual(editor.text.head.path.last?.slot, 0)
        run("move.lineStart")
        XCTAssertEqual(editor.text.head.offset, 0)
        run("move.lineEnd")
        XCTAssertEqual(editor.text.head.offset, 6)
        // 合并回一段
        run("move.right")
        run("delete.backward")
        XCTAssertEqual(note(3, 6)?.rows, [[.text("见课本第二页第二段", .normal)]])
        // 跳回编号，再跳到注文
        XCTAssertTrue(editor.follow(editor.text.head))
        XCTAssertEqual(editor.text.head, Caret(paragraph: 3, offset: 7))
        XCTAssertTrue(editor.follow(editor.text.head))
        XCTAssertEqual(editor.text.head.path.count, 1)
        // 左右键从编号上越过去
        editor.select(CaretSelection(Caret(paragraph: 3, offset: 6)))
        run("move.right")
        XCTAssertEqual(editor.text.head, Caret(paragraph: 3, offset: 7))
        // 前面再加一个，后面的号往后挪
        editor.select(CaretSelection(Caret(paragraph: 2, offset: 1)))
        run("insert.footnote")
        editor.type("前面的")
        let numbered = editor.document.numberingNotes { _ in true }
        func labels(_ d: Document) -> [String] { d.paragraphs.flatMap(\.content).compactMap { if case .note(let n) = $0 { n.label } else { nil } } }
        XCTAssertEqual(labels(numbered), ["①", "②"])
        // 目录里的标题不带编号
        XCTAssertFalse(editor.document.outline(showing: []).contains { $0.title.contains("①") })
    }
    /// 尾注在正文后面，用小写罗马数字；和脚注各编各的
    func testEndnotes() throws {
        makeBook()
        editor.select(CaretSelection(Caret(paragraph: 3, offset: 6)))
        run("insert.endnote")
        editor.type("尾注的内容")
        editor.select(CaretSelection(Caret(paragraph: 3, offset: 9)))
        run("insert.footnote")
        editor.type("脚注的内容")
        let pages = editor.layout.pages
        XCTAssertEqual(pages.first { $0.lines.contains { $0.paragraph == 3 } }?.notes.count, 1)
        let last = try XCTUnwrap(pages.last?.notes.first)
        XCTAssertGreaterThan(last.frame.minY, pages.last!.lines.last!.frame.minY)
        XCTAssertLessThan(last.frame.maxY, pages.last!.content.maxY - 100)
    }
    /// 几页都有脚注，每页的正文和注文不重叠；一条特别长的接到下一页，不死循环
    func testManyFootnotes() {
        makeBook()
        for i in editor.document.paragraphs.indices where editor.document.paragraphs[i].plainText.count > 100 {
            for k in 0..<5 {
                editor.edit { d, _ in
                    d.paragraphs[i].content = d.paragraphs[i].content.replacing((60 * k + k)..<(60 * k + k), with: [.note(Note(rows: [[.text("第 \(k) 条注文" + String(repeating: "说明", count: k * 12), .normal)]]))])
                    return CaretSelection(Caret(paragraph: 0))
                }
            }
        }
        func check() {
            for page in editor.layout.pages {
                guard let first = page.notes.first else { continue }
                XCTAssertLessThanOrEqual(page.lines.last?.frame.maxY ?? 0, first.frame.minY + 6)
                XCTAssertLessThanOrEqual(page.notes.last!.frame.maxY, page.content.maxY + 0.01)
            }
        }
        check()
        XCTAssertGreaterThan(editor.layout.pages.count { !$0.notes.isEmpty }, 1)
        editor.edit { d, _ in
            d.paragraphs[3].content = [.text("开头", .normal), .note(Note(rows: [[.text(String(repeating: Self.filler, count: 9), .normal)]])), .text(Self.filler, .normal)]
            return CaretSelection(Caret(paragraph: 0))
        }
        check()
        let total = editor.layout.pages.flatMap(\.notes).flatMap(\.spots).filter { $0.path.first == CaretStep(offset: 2, slot: 0) && !$0.isLineEnd }.count
        XCTAssertEqual(total, Self.filler.count * 9 + 1, "注文没有丢字")
    }
    /// 隐藏了的段落里的注释不占号、不显示
    func testHiddenNotes() {
        makeBook()
        editor.select(CaretSelection(Caret(paragraph: 3, offset: 2)))
        run("insert.footnote")
        let hidden = editor.document.numberingNotes { $0.kind != .body }
        if case .note(let n)? = hidden.paragraphs[3].content.unit(at: 2) { XCTAssertEqual(n.number, 0) } else { XCTFail() }
    }
    /// 存成 .wsd、自己的格式，再打开都一样；注文里可以有公式
    func testNoteFiles() throws {
        makeBook()
        editor.edit { d, _ in
            d.paragraphs[3].content = [.text("甲", .normal), .note(Note(rows: [Settings.shared.engine.markup.parse("勾股 $a^2+b^2$ 定理"), [.text("第二段", .normal)]])), .text("乙", .normal), .note(Note(isEnd: true, rows: [[.text("尾注", .normal)]]))]
            return CaretSelection(Caret(paragraph: 0))
        }
        var read = try again(editor.document)
        XCTAssertEqual(read.paragraphs[3].content, editor.document.paragraphs[3].content)
        // 打开以后只改正文，注释照原样写回；改注文也写得回去
        guard case .note(var n) = read.paragraphs[3].content[1] else { return XCTFail() }
        read.paragraphs[3].content[0] = .text("甲改", .normal)
        XCTAssertEqual(try again(read).paragraphs[3].content, read.paragraphs[3].content)
        n.rows[1] = [.text("改过的第二段", .normal)]
        read.paragraphs[3].content[1] = .note(n)
        XCTAssertEqual(try again(read).paragraphs[3].content, read.paragraphs[3].content)
        let own = try DocumentFile.read(DocumentFile(editor.document, markup: Settings.shared.engine.markup).data(markup: Settings.shared.engine.markup), markup: Settings.shared.engine.markup, map: nil)
        XCTAssertEqual(own.paragraphs[3].content, editor.document.paragraphs[3].content)
    }
    /// 退格：空的注释一下删掉，有内容的先选中
    func testDeletingNote() {
        editor.type("正文")
        run("insert.footnote")
        editor.select(CaretSelection(Caret(paragraph: 0, offset: 3)))
        run("delete.backward")
        XCTAssertEqual(editor.document.paragraphs[0].plainText, "正文")
        XCTAssertFalse(editor.document.paragraphs[0].content.hasNote)
        run("insert.footnote")
        editor.type("内容")
        editor.select(CaretSelection(Caret(paragraph: 0, offset: 3)))
        run("delete.backward")
        XCTAssertTrue(editor.document.paragraphs[0].content.hasNote)
        run("delete.backward")
        XCTAssertFalse(editor.document.paragraphs[0].content.hasNote)
    }

    // MARK: Word

    /// 写成 Word 自己的脚注、尾注、书签和目录域，再读进来注文不丢
    func testWord() throws {
        makeBook()
        run("insert.toc")
        try press("插入")
        editor.edit { d, _ in
            d.paragraphs[7].content = [.text("甲", .normal), .note(Note(rows: [Settings.shared.engine.markup.parse("勾股 $a^2$ 定理"), [.text("第二段", .normal)]])), .bookmark("位置 1"), .text("乙", .normal), .note(Note(isEnd: true, rows: [[.text("尾注", .normal)]]))]
            return CaretSelection(Caret(paragraph: 0))
        }
        let data = try editor.data(.word), zip = try Unzip(data)
        func file(_ name: String) throws -> String { try String(decoding: XCTUnwrap(zip.file(name), name), as: UTF8.self) }
        let body = try file("word/document.xml")
        for part in ["TOC \\o", "w:fldCharType=\"end\"", "w:leader=\"dot\"", "<w:footnoteReference w:id=\"1\"/>", "<w:endnoteReference w:id=\"1\"/>", "w:name=\"位置_1\""] { XCTAssertTrue(body.contains(part), part) }
        XCTAssertTrue(try file("word/footnotes.xml").contains("第二段"))
        XCTAssertTrue(try file("word/settings.xml").contains("decimalEnclosedCircleChinese"))
        XCTAssertTrue(try file("[Content_Types].xml").contains("/word/endnotes.xml"))
        let read = try Document.docx(data, name: "", styles: Settings.shared.styles, map: Settings.shared.word, symbols: Settings.shared.map).document
        let notes = read.paragraphs.flatMap(\.content).compactMap { if case .note(let n) = $0 { n } else { nil } }
        XCTAssertEqual(notes.map(\.isEnd), [false, true])
        XCTAssertEqual(notes.map { $0.rows.map { $0.map(\.plainText).joined() } }, [["勾股 a² 定理", "第二段"], ["尾注"]])
    }
    /// 标记里写成 \footnote，读回来一样
    func testMarkup() {
        let markup = Settings.shared.engine.markup, content: [Inline] = [.text("甲", .normal), .note(Note(rows: [[.text("一", .normal)], [.text("二", .normal)]])), .note(Note(isEnd: true, rows: [[.text("三", .normal)]]))]
        XCTAssertEqual(markup.source(of: content), "甲\\footnote{一\\br 二}\\endnote{三}")
        XCTAssertEqual(markup.parse(markup.source(of: content)), content)
    }

    // MARK: 转换粘贴

    func testMarkedText() throws {
        let markup = Settings.shared.engine.markup
        let source = "# 标题 **一**\n正文 **粗 $a_1$** 和 *斜*，$x*y*z$ 2*3*4\n\n- 甲\n- 乙\n1. 丙\n> 引用\n---\n| 甲 | $|x|$ |\n|---|:-:|\n| 1 | 2 |\n\n\\[x^2\n+1\\]\n\\section{节}\\begin{enumerate}\\item 丁\\item 戊\\end{enumerate}"
        let blocks = MarkedText.blocks(in: source, markup)
        let kinds = blocks.map { switch $0 { case .text: "文"; case .heading(let n, _): "题\(n)"; case .bullet: "点"; case .number: "号"; case .formula: "式"; case .grid: "网表"; case .table(let r, _): "表\(r.count)x\(r[0].count)" } }
        XCTAssertEqual(kinds, ["题1", "文", "点", "点", "号", "文", "表2x2", "式", "题1", "号", "号"])
        guard case .text(let line) = blocks[1] else { return XCTFail() }
        XCTAssertEqual(line.map(\.plainText).joined(), "正文 粗 a₁ 和 斜，x*y*z 2*3*4")
        XCTAssertEqual(line.first { $0.plainText.contains("粗") }?.run?.format.bold, true)
        editor.edit { d, _ in d.paragraphs = [Paragraph(kind: .body, content: [], style: d.paragraphs[0].style)]; return CaretSelection(Caret(paragraph: 0)) }
        editor.paste(marked: source)
        // 没指定符号的项目符号也存得进 .wsd
        let bullet = try Document.wsd(editor.data(.wsd), name: "", map: Settings.shared.map).paragraphs.first { $0.item == .bullet }
        XCTAssertEqual(bullet?.style.numberFormat.prefix, "●")
        XCTAssertEqual(editor.document.paragraphs.prefix(11).map(\.kind).filter { $0 == .heading1 }.count, 2)
        XCTAssertTrue(editor.document.paragraphs.contains { $0.content.contains { if case .table(let t) = $0 { t.cells.count == 4 } else { false } } })
    }
    /// AI 回复里的表格：对齐、<br>、\|、公式里的竖线、单独的 $、两张表挨着
    func testMarkdownTables() throws {
        let markup = Settings.shared.engine.markup
        func tables(_ s: String) -> [([[String]], [TextAlign?])] {
            MarkedText.blocks(in: s, markup).compactMap { if case .table(let rows, let aligns) = $0 { (rows.map { $0.map { $0.map { $0 == .softBreak ? "/" : $0.plainText }.joined() } }, aligns) } else { nil } }
        }
        let first = "| 函数 | 定义域 | 备注 |\r\n|:---|:---:|--:|\r\n| $y=|x|$ | $\\mathbf{R}$ | **偶**<br>函数 |\r\n| a\\|b | 价格 $5 | |"
        let (rows, aligns) = try XCTUnwrap(tables(first).first)
        XCTAssertEqual(rows, [["函数", "定义域", "备注"], ["y=|x|", "R", "偶/函数"], ["a|b", "价格 $5", ""]])
        XCTAssertEqual(aligns, [.left, .center, .right])
        XCTAssertEqual(tables("见表：\n" + first + "\n\n甲 | 乙\n--- | ---\n1 | 2\n\n后文").map(\.0.count), [3, 2])
        XCTAssertEqual(tables("| 甲 | 乙 |\n|--|--|\n| 1 | 2 |\n| 丙 | 丁 |\n|--|--|\n| 3 | 4 |").map(\.0.count), [2, 2])
        for plain in ["设 |x|=1\n---\n解 |y|", "a | b", "|x|+|y|\n|x|-|y|", ""] { XCTAssertFalse(MarkedText.hasTable(in: plain), plain) }

        editor.type("前文")
        XCTAssertFalse(editor.set("paste.tables", "只有 | 竖线"))
        XCTAssertTrue(editor.set("paste.tables", "说明 $x^2$\n\n" + first + "\n\n完"))
        func made() -> [Table] { editor.document.paragraphs.flatMap(\.content).compactMap { if case .table(let t) = $0 { t } else { nil } } }
        let table = try XCTUnwrap(made().first)
        XCTAssertEqual(table.cells.count, 9)
        XCTAssertEqual(table.cells[3].paragraphs[0].style.align, .left)
        XCTAssertLessThanOrEqual(table.widths.reduce(0, +), editor.columnRoom + 0.01)
        XCTAssertEqual(editor.document.paragraphs.last?.plainText, "完")
        // 格子里不再套表格
        editor.edit { d, _ in
            let i = d.paragraphs.firstIndex { $0.content.contains { if case .table = $0 { true } else { false } } }!
            return CaretSelection(Caret(paragraph: i, path: [CaretStep(offset: 0, slot: 0)], offset: 0))
        }
        XCTAssertFalse(editor.set("paste.tables", first))
        // 一列很长时，短的列不被挤成一条
        let long = "| 序号 | 说明 |\n|---|---|\n| 1 | " + String(repeating: "很长的说明", count: 30) + " |"
        editor = Editor()
        XCTAssertTrue(editor.set("paste.tables", long))
        let wide = try XCTUnwrap(made().first)
        XCTAssertGreaterThan(wide.widths[0], 30)
        XCTAssertGreaterThan(wide.widths[1], wide.widths[0] * 3)
        XCTAssertEqual(wide.widths.reduce(0, +), editor.columnRoom, accuracy: 0.01)
    }
    func testHtmlTables() throws {
        let source = #"""
        <h2>表题</h2><table><tr><th colspan="2">函数</th></tr>
        <tr><td><mjx-container data-latex="x^2">重复</mjx-container></td><td style="text-align: right">值</td></tr></table><p>完</p>
        """#
        editor.type("前文")
        let before = editor.document.paragraphs
        editor.compose("组字", caret: 1)
        XCTAssertFalse(editor.set("paste.html", "<p>只有文字 &lt;table&gt;</p>"))
        XCTAssertEqual(editor.composition?.text, "组字")
        XCTAssertEqual(editor.document.paragraphs, before)
        editor.compose("", caret: 0)
        editor.mode = .math
        XCTAssertFalse(editor.set("paste.html", source))
        XCTAssertEqual(editor.document.paragraphs, before)
        editor.mode = .normal
        XCTAssertTrue(editor.set("paste.html", source))
        let index = try XCTUnwrap(editor.document.paragraphs.firstIndex { $0.content.contains { if case .table = $0 { true } else { false } } })
        guard case .table(let table)? = editor.document.paragraphs[index].content.first else { return XCTFail("没有粘贴出表格") }
        XCTAssertEqual(table.cells.count, 3)
        XCTAssertEqual(table.cells[0].columnEnd, 2)
        XCTAssertEqual(table.cells[0].paragraphs[0].content.first?.run?.format.bold, true)
        XCTAssertEqual(table.cells[1].paragraphs[0].plainText, "x²")
        XCTAssertEqual(table.cells[2].paragraphs[0].style.align, .right)
        XCTAssertLessThanOrEqual(table.widths.reduce(0, +), editor.columnRoom + 0.01)
        XCTAssertEqual(editor.document.paragraphs.last?.plainText, "完")
        editor.select(CaretSelection(Caret(paragraph: index, path: [CaretStep(offset: 0, slot: 0)])))
        XCTAssertFalse(editor.set("paste.html", source))
        XCTAssertTrue(editor.undo())
        XCTAssertEqual(editor.document.paragraphs, before)
        run("draw.line")
        XCTAssertTrue(editor.isDrawing)
        XCTAssertFalse(editor.set("paste.html", source))
    }
    /// 对照表里的名字都认得；新的字母符号存成标记、.wsd、Word 都不丢
    func testLatexNames() throws {
        let markup = Settings.shared.engine.markup
        for name in ["sqcup", "varGamma", "surd", "preceq", "leadsto", "nVDash", "uarr", "jmath", "coth", "oiint_{D}^{} x", "rightleftharpoons"] {
            XCTAssertEqual(Markup.unknownCommands(in: markup.parse("$\\" + name + "$")), [], name)
        }
        XCTAssertEqual(markup.parse("$\\surd$"), [.text("√", .math)])
        XCTAssertEqual(markup.parse("$\\textcolor{red}{x}$").first?.run?.format.color, "#FF0000")
        let marks = ["acute", "grave", "breve", "check", "mathring", "dddot"].map { "\\\($0){a}" } + ["underrightarrow", "underleftarrow", "underleftrightarrow"].map { "\\\($0){AB}" }
        let source = "$" + marks.joined() + "$", content = markup.parse(source)
        XCTAssertEqual(markup.source(of: content), source)
        editor.edit { d, _ in d.paragraphs = [Paragraph(kind: .body, content: content, style: d.paragraphs[0].style)]; return CaretSelection(Caret(paragraph: 0)) }
        func kinds(_ d: Document) -> [Inline.Accent] { d.paragraphs.flatMap(\.content).compactMap { if case .accent(let k, _) = $0 { k } else { nil } } }
        let s = Settings.shared
        editor.edit { d, _ in d.paragraphs[0].content = markup.parse("$a\\,b\\ c\\quad d$") + content; return CaretSelection(Caret(paragraph: 0)) }
        XCTAssertTrue(try Document.wsd(editor.data(.wsd), name: "", map: s.map).paragraphs[0].plainText.hasPrefix("a b c d"))
        XCTAssertEqual(kinds(try Document.wsd(editor.data(.wsd), name: "", map: s.map)), kinds(editor.document))
        XCTAssertEqual(kinds(try Document.docx(editor.data(.word), name: "", styles: s.styles, map: s.word, symbols: s.map).document).prefix(6), kinds(editor.document).prefix(6))
    }
}
