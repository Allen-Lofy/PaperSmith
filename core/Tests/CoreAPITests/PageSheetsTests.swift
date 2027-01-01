import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 插入整页、母版页、主题颜色
final class PageSheetsTests: CoreTestCase {
    private var editor: Editor!
    override func setUpWithError() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "fonts", "page", "theme", "input", "styles", "wsd", "word", "drawing", "palettes", "ornaments"] { XCTAssertTrue(Settings.shared.load(name, try Data(contentsOf: folder.appendingPathComponent(name + ".json")))) }
        editor = Editor()
        editor.edit { d, _ in
            let p = Paragraph(kind: .body, content: [.text("甲乙丙丁", .normal)], style: ParagraphStyle())
            var q = p; q.id = UUID(); q.content = [.text("第二段", .normal)]
            d.paragraphs = [p, q]
            return CaretSelection(Caret(paragraph: 0))
        }
    }
    private func again(_ d: Document) throws -> Document { try Document.wsd(d.wsdData(map: Settings.shared.map), name: "", map: Settings.shared.map) }
    private func pages(_ d: Document) -> Int { Settings.shared.engine.layout(d).pages.count }
    private func texts(_ d: Document) -> [String] { d.paragraphs.map { $0.content.map(\.plainText).joined() } }

    func testTextPage() throws {
        // 前、后、光标处
        for (place, at, expected) in [(PagePlace.before, Caret(paragraph: 0), ["", "甲乙丙丁", "第二段"]), (.after, Caret(paragraph: 0), ["甲乙丙丁", "第二段", ""]),
                                      (.caret, Caret(paragraph: 0, offset: 2), ["甲乙", "", "丙丁", "第二段"]), (.caret, Caret(paragraph: 0, offset: 4), ["甲乙丙丁", "", "第二段"])] {
            let e = Editor()
            e.edit { d, _ in d = self.editor.document; return CaretSelection(at) }
            e.insertPage(.text, place)
            XCTAssertEqual(texts(e.document), expected, "\(place)")
            XCTAssertEqual(pages(e.document), place == .caret ? 3 : 2)
            XCTAssertEqual(e.selection.lowerBound, expected.firstIndex(of: ""))
            let read = try again(e.document)
            XCTAssertEqual(texts(read), expected)
            XCTAssertEqual(read.sectionStarts, e.document.sectionStarts)
            e.undo()
            XCTAssertEqual(e.document.paragraphs, editor.document.paragraphs)
        }
        editor.insertPage(.text, .after, startsOn: .odd)
        XCTAssertEqual(try again(editor.document).section(at: 2)?.startsOn, .odd)
    }

    func testTableAndDrawing() throws {
        editor.insertPage(.table, .after, rows: 3, columns: 2)
        XCTAssertEqual(pages(editor.document), 2)
        XCTAssertNotNil(editor.document.tablePlace(at: editor.text.head))
        XCTAssertEqual(pages(try again(editor.document)), 2)
        editor.insertPage(.drawing, .after)
        XCTAssertTrue(editor.isDrawing)
        XCTAssertEqual(pages(editor.document), 3)
        let place = try XCTUnwrap(editor.activePlace), body = editor.layout.pages[2].content
        XCTAssertEqual(place.page, 2)
        XCTAssertEqual(place.frame.minX, body.minX, accuracy: 0.5)
        XCTAssertEqual(place.frame.minY, body.minY, accuracy: 0.5)
        // 没画东西的画布收起时去掉，留下空白的一页
        XCTAssertEqual(pages(try again(editor.settledDocument)), 3)
        editor.edit { d, s in d.figures[place.name]!.shapes = [.init(kind: .rect, points: [[50, 60], [300, 400]])]; return s }
        let read = try again(editor.settledDocument), spot = try XCTUnwrap(Settings.shared.engine.layout(read).figurePlaces.first)
        XCTAssertEqual(pages(read), 3)
        XCTAssertEqual(spot.page, 2)
        XCTAssertEqual(spot.frame.minX, body.minX + 50, accuracy: 4)
        XCTAssertEqual(spot.frame.minY, body.minY + 60, accuracy: 4)
        if let folder = ProcessInfo.processInfo.environment["PAGE_OUT"] { try editor.settledDocument.wsdData(map: Settings.shared.map).write(to: URL(fileURLWithPath: folder + "/pages.wsd")) }
    }

    /// 图形放进背景、取回；存盘读回还在每一页
    func testMaster() throws {
        editor.edit { d, s in
            var figure = Figure(width: 60, height: 40)
            figure.shapes = [.init(kind: .rect, points: [[5, 5], [55, 35]])]
            d.figures["图1"] = figure
            d.paragraphs[0].content.append(.figure("图1"))
            var p = d.paragraphs[1]; p.id = UUID(); p.startsPage = true; d.paragraphs.append(p)
            return s
        }
        func box(_ d: Document) throws -> [Double] { try XCTUnwrap(Figure.bounds(of: XCTUnwrap(d.figures[XCTUnwrap(d.backing(.every, at: 0)?.first)]).elements)) }
        editor.beginDrawing(try XCTUnwrap(editor.places.first))
        let old = try XCTUnwrap(editor.activePlace).frame, body = editor.layout.pages[0].content
        editor.sheet = MasterSheet()
        _ = editor.query("form.sheet")
        XCTAssertTrue(editor.set("form.sheet.放进去/放进「每页都有」", ""))
        XCTAssertEqual(editor.document.backing(.every, at: 0)?.count, 1)
        XCTAssertFalse(editor.document.paragraphs[0].content.contains(.figure("图1")))
        let placed = try box(editor.document)
        XCTAssertEqual(placed[0], Double(old.minX - body.minX) + 5, accuracy: 0.6)
        XCTAssertEqual(editor.layout.pages.map { $0.backdrop.isEmpty }, [false, false])
        let read = try again(editor.document)
        XCTAssertEqual(read.backing(.every, at: 0)?.count, 1)
        for (a, b) in zip(try box(read), placed) { XCTAssertEqual(a, b, accuracy: 0.3) }

        // 读回来的再加一个、去掉原来的；首页单独一份
        var next = read
        var second = try XCTUnwrap(read.figures[read.backing(.every, at: 0)![0]])
        second.elements = second.elements.map { var e = $0; e.apply(.move(100, 200)); return e }
        next.addBacking(second, .every, at: 0)
        next.removeBacking(.every, 0, at: 0)
        next.separateFirst(true, at: 0)
        next.removeBacking(.first, 0, at: 0)
        let third = try again(next)
        XCTAssertEqual(third.backing(.every, at: 0)?.count, 1)
        XCTAssertEqual(third.backing(.first, at: 0)?.count, 0)
        XCTAssertEqual(try box(third)[1], placed[1] + 200, accuracy: 0.3)
        if let folder = ProcessInfo.processInfo.environment["PAGE_OUT"] { try third.wsdData(map: Settings.shared.map).write(to: URL(fileURLWithPath: folder + "/master.wsd")) }
        var last = third
        last.separateFirst(false, at: 0)
        last.removeBacking(.every, 0, at: 0)
        XCTAssertEqual(Settings.shared.engine.layout(try again(last)).pages.map { $0.backdrop.count }, [0, 0])

        // 取回正文，位置不变
        editor.takeFromMaster(.every, 0)
        XCTAssertEqual(editor.document.backing(.every, at: 0)?.count, 0)
        let back = try XCTUnwrap(editor.activePlace).frame, figure = try XCTUnwrap(editor.activeFigure), now = try XCTUnwrap(Figure.bounds(of: figure.elements))
        XCTAssertEqual(Double(back.minX - body.minX) + now[0], placed[0], accuracy: 1)
    }

    func testTheme() throws {
        editor.edit { d, s in
            d.paragraphs[0].kind = .heading1
            d.paragraphs[1].style.fill = "#DCE4F2"
            d.paragraphs[1].style.numberColor = "#1E3F7A"
            var f = TextFormat(); f.color = "#C8372D"
            d.paragraphs[1].content = [.styled("红字", .normal, f)]
            return s
        }
        XCTAssertEqual(Set(editor.document.usedColors().map(\.hex)), ["#DCE4F2", "#1E3F7A", "#C8372D"])
        editor.sheet = ThemeSheet()
        _ = editor.query("form.sheet")
        XCTAssertTrue(editor.set("form.sheet.换一套/紫", ""))
        let p = editor.document.paragraphs
        XCTAssertEqual(p[0].style.color, "#5B3A8E")
        XCTAssertEqual(p[1].style.numberColor, "#5B3A8E")
        XCTAssertEqual(p[1].content.first?.run?.2.color, "#C2447A")
        // 浅底色跟着变成浅紫，仍旧很浅
        let fill = try XCTUnwrap(p[1].style.fill)
        XCTAssertNotEqual(fill, "#DCE4F2")
        XCTAssertGreaterThan(Int(fill.dropFirst().prefix(2), radix: 16)!, 200)
        // 换回来差不多还是原来的
        XCTAssertTrue(editor.set("form.sheet.换一套/藏青", ""))
        XCTAssertEqual(editor.document.paragraphs[1].style.numberColor, "#1E3F7A")
        // 只换表格时别处不动
        let before = editor.document.paragraphs
        for row in ["标题、编号、装饰、底色和边框", "正文里的彩色字", "图形和页面背景"] { XCTAssertTrue(editor.set("form.sheet.换哪些地方/" + row, "0")) }
        XCTAssertTrue(editor.set("form.sheet.换一套/紫", ""))
        XCTAssertEqual(editor.document.paragraphs, before)
    }

    /// 上下边线穿过首行、末行文字的中间：基线往上 0.3 个字高，边线自己的粗细不占高度。0.1 磅以内（EE 里量的）
    func testFrameThroughText() throws {
        let style = { (starts: Bool, ends: Bool) -> Document in
            var d = Document(name: "", styles: ParagraphStyleTable())
            d.paragraphs = ["上文", "首行文字", "第二段", "末行文字", "下文"].enumerated().map { i, t in
                var p = Paragraph(kind: .body, content: [.text(t, .normal)], style: ParagraphStyle())
                if (1...3).contains(i) {
                    p.style.frame = Frame(); p.style.paddingY = 8.5; p.style.size = 21
                    (p.style.frame!.startsInLine, p.style.frame!.endsInLine, p.style.frame!.hasShadow) = (starts ? true : nil, ends ? true : nil, starts ? true : nil)
                }
                return p
            }
            return d
        }
        let plain = Settings.shared.engine.layout(style(false, false)).pages[0]
        for (starts, ends) in [(true, false), (false, true), (true, true)] {
            let d = style(starts, ends), page = Settings.shared.engine.layout(d).pages[0], box = try XCTUnwrap(page.panels.first).frame
            XCTAssertEqual(page.panels.count, 1)
            if starts { XCTAssertEqual(box.minY, page.lines[1].baseline - 6.3, accuracy: 0.1) } else { XCTAssertEqual(box.minY, plain.panels[0].frame.minY, accuracy: 0.01) }
            if ends { XCTAssertEqual(box.maxY, page.lines[3].baseline - 6.3, accuracy: 0.1) } else { XCTAssertGreaterThan(box.maxY, page.lines[3].frame.maxY + 8) }
            // 少了一条或两条线宽
            XCTAssertEqual(plain.lines[4].baseline - page.lines[4].baseline, 0.7 * (starts && ends ? 2 : 1), accuracy: 0.25)
            XCTAssertEqual(try again(d).paragraphs[1].style.frame, { var f = d.paragraphs[1].style.frame!; f.color = try! again(d).paragraphs[1].style.frame!.color; f.width = try! again(d).paragraphs[1].style.frame!.width; return f }())
        }
        // 首行带标签：标签压在边线上，往左探出
        var d = style(true, false)
        for i in 1...3 { d.paragraphs[i].style.size = 10.5; d.paragraphs[i].style.frame!.radius = 6; d.paragraphs[i].style.frame!.color = "#1E3F7A" }
        d.paragraphs[1].content = [.text("故事 1", .normal)]
        d.paragraphs[1].item = .label
        d.paragraphs[1].style.setOrnament(try XCTUnwrap(Settings.shared.ornaments.first { $0.name == "跨线标签" }))
        d.paragraphs[1].style.before = 6
        let page = Settings.shared.engine.layout(d).pages[0]
        XCTAssertEqual(page.panels.count, 1)
        XCTAssertGreaterThan(page.panels[0].frame.minY, page.lines[1].frame.minY + 6)
        if let folder = ProcessInfo.processInfo.environment["PAGE_OUT"] { try d.wsdData(map: Settings.shared.map).write(to: URL(fileURLWithPath: folder + "/标签.wsd")) }
    }
}
