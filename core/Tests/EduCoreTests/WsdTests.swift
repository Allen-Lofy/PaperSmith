import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// .wsd 的读写。数据都是自己造的，不用 EE 自带的文件，也不用真实试卷。
final class WsdTests: CoreTestCase {
    private let map: WsdMap = {
        var map = WsdMap()
        map.fonts = ["宋体": .init(cjk: "Songti SC"), "Times New Roman": .init(latin: "Times New Roman"), "FS Math Type": .init(latin: "STIX Two Text")]
        // 界面测试先运行时，改为一级标题会用出厂样式的黑体。
        map.fonts["黑体"] = .init(cjk: "Heiti SC")
        map.mathFonts = ["FS Math Type"]
        return map
    }()

    private func open(_ data: Data) throws -> Document { try Document.wsd(data, name: "测", map: map) }

    /// 三段正文：第一段有两种字体，第二段是一个分式，第三段是二类试题的题目
    private func sample() -> WsdBlank {
        var blank = WsdBlank()
        var red = WsdBlank.plainFont, math = WsdBlank.plainFont
        red.color = 0xffff_0000
        math.family = 3
        math.effects = 0x60002
        blank.fonts[1] = red
        blank.fonts[4] = math
        blank.paragraphs[2] = .init(attributes: 0x2_0418)
        func chars(_ s: String, _ font: UInt16) -> [WsdAtom] { s.utf16.map { .char($0, font: font) } }
        var first = WsdBlank.emptyLine, second = first, third = first
        first.atoms = chars("已知条件", 0) + chars("重点", 1)
        func box(_ s: String) -> WsdBox {
            var line = WsdLine()
            (line.font, line.atoms) = (4, chars(s, 4))
            return WsdBox(flags: 0, lines: [line], tail: [0xff, 0xff, 0, 0])
        }
        var fraction = WsdObject(kind: 0x11)
        (fraction.font, fraction.marker, fraction.boxes) = (4, 8, [box("a"), box("b")])
        second.atoms = chars("x", 4) + [.object(fraction)]
        third.style = 2
        third.atoms = chars("求值", 0)
        blank.lines = [first, second, third]
        return blank
    }

    // MARK: 读

    func testVersions() throws {
        for version in [0x2000634, 0x2000735, 0x2000837] as [UInt32] {
            var blank = sample()
            blank.version = version
            let data = blank.data(), file = try WsdFile(data)
            XCTAssertEqual(file.leftover, 0, String(version, radix: 16))
            let d = try open(data)
            XCTAssertEqual(d.paragraphs.map(\.plainText), ["已知条件重点", "xa/b", "求值"])
            XCTAssertEqual(try d.wsdData(), data, "没改过的要逐字节相同")
        }
    }

    /// 制表位：新加、共用、清除
    func testTabs() throws {
        var d = try open(sample().data())
        let tabs = [TabStop(32.5, .equals), TabStop(73.25, .center), TabStop(146.5, .right, leader: .middleDots)]
        for i in 0...1 { d.paragraphs[i].style.tabs = tabs }
        d = try open(d.wsdData())
        XCTAssertEqual(d.paragraphs.map(\.style.tabs), [tabs, tabs, []])
        XCTAssertEqual(d.source?.file.styles.tabs.count, 2, "相同的只存一份")
        d.paragraphs[0].style.tabs = []
        XCTAssertEqual(try open(d.wsdData()).paragraphs.map(\.style.tabs), [[], tabs, []])
    }

    func testContent() throws {
        let d = try open(sample().data())
        XCTAssertEqual(d.paragraphs[0].content.compactMap(\.run).map(\.format.color), [nil, "#FF0000"])
        XCTAssertEqual(d.paragraphs[1].content, [.text("x", .math), .fraction([.text("a", .math)], [.text("b", .math)])])
        XCTAssertEqual(d.paragraphs[2].question?.category, .two)
        XCTAssertEqual([d.page.left, d.page.right, d.page.top, d.page.bottom], [26, 24, 22, 20])
    }

    /// 09：旧版（1.x）与新版（2.0）文件尾分流校验；2.0 规则不套到 1.x，异常/额外字节原样保留且写回时只读保护
    func testOldEnding() throws {
        func check(_ version: UInt32, _ bytes: [UInt8], size: Int = 100) throws -> (WsdFile.Ending, Int) {
            var r = WsdReader(Data(bytes))
            r.version = version
            let kind = try r.ending(size: size)
            return (kind, r.remaining)
        }
        // 1.x：合法为 EOF 或 4 字节 0；非 0 的 4 字节视为损坏；不套 2.0 8 字节规则
        XCTAssertEqual(try check(0x109092d, []).0, .none)
        XCTAssertEqual(try check(0x109092d, [0, 0, 0, 0]).0, .legacyZero)
        XCTAssertEqual(try check(0x109092d, [0, 0, 0, 0]).1, 0)
        XCTAssertThrowsError(try check(0x109092d, [1, 0, 0, 0]))
        XCTAssertEqual(try check(0x109092d, [1, 2]).0, .extra(2))
        XCTAssertEqual(try check(0x109092d, [1, 2]).1, 2)
        XCTAssertEqual(try check(0x109092d, [100, 0, 0, 0, 0xff, 0xff, 0xff, 0xff]).0, .extra(8), "1.x 不应套用 2.0 的 8 字节文件尾规则")

        // 2.0：必须同时满足 总长 == size 且 尾标志 == 0xFFFFFFFF，否则不消费字节并记为 .extra / .none
        XCTAssertEqual(try check(0x2000837, [100, 0, 0, 0, 0xff, 0xff, 0xff, 0xff]).0, .lengthMarker)
        XCTAssertEqual(try check(0x2000837, [100, 0, 0, 0, 0xff, 0xff, 0xff, 0xff]).1, 0)
        XCTAssertEqual(try check(0x2000837, [99, 0, 0, 0, 0xff, 0xff, 0xff, 0xff]).0, .extra(8))
        XCTAssertEqual(try check(0x2000837, [99, 0, 0, 0, 0x00, 0x00, 0x00, 0x00]).0, .extra(8), "总长错且后 4 字节为 0 时不得落入 1.x 的 4 字节 0 分支")
        XCTAssertEqual(try check(0x2000837, [100, 0, 0, 0, 0x78, 0x56, 0x34, 0x12]).0, .extra(8), "尾标志非 0xFFFFFFFF 必须判为异常")
        XCTAssertEqual(try check(0x2000837, []).0, .none)
        XCTAssertEqual(try check(0x2000837, [0, 0, 0, 0]).0, .extra(4), "2.0 不应把 4 字节 0 视为合法 1.x 尾")
    }

    /// 1.9.7.42 和更早的文件把段落模板写在样式表后面，每项带名字；1.8.3.24 以前没有名字
    func testOldTemplates() throws {
        var w = WsdWriter(version: 0x109072a)
        for i in 1...2 as ClosedRange<UInt16> { w.u16(i); w.u16(i + 10); w.u16(0); w.string("标题"); w.i16(20); w.i16(150) }
        var r = WsdReader(Data(w.bytes))
        r.version = w.version
        let templates = try r.oldTemplates(2)
        XCTAssertEqual(templates.map(\.paragraph), [1, 2])
        XCTAssertEqual(templates.map(\.font), [11, 12])
        XCTAssertEqual(templates.map(\.leading), [20, 20])
        XCTAssertEqual(r.remaining, 0)
        r = WsdReader(Data([1, 0, 2, 0]))
        r.version = 0x1080318
        XCTAssertEqual(try r.oldTemplates(1).first?.font, 2)
    }

    /// 截断或乱改的文件只报错，不能崩溃，也不能读出半份
    func testDamaged() {
        let good = [UInt8](sample().data())
        for end in stride(from: 0, to: good.count - 9, by: 7) { XCTAssertThrowsError(try open(Data(good[..<end]))) }
        for i in stride(from: 12, to: good.count, by: 3) {
            var bad = good
            bad[i] ^= 0xff
            _ = try? open(Data(bad))
        }
        XCTAssertThrowsError(try open(Data("不是文档".utf8)))
    }

    // MARK: 写回

    /// 只重写改过的段落，其余段落的字节原样还在
    func testRewritesOnlyChanged() throws {
        let data = sample().data()
        var d = try open(data)
        let source = try XCTUnwrap(d.source)
        let kept = d.paragraphs.map { p in Data(source.bytes[source.origins[p.id]!.line.range]) }
        d.insert([.text("新", .normal)], at: Caret(paragraph: 0, offset: 4))
        let out = try d.wsdData(), back = try open(out)
        XCTAssertEqual(back.paragraphs.map(\.plainText), ["已知条件新重点", "xa/b", "求值"])
        XCTAssertNil(out.range(of: kept[0]))
        XCTAssertNotNil(out.range(of: kept[1]))
        XCTAssertNotNil(out.range(of: kept[2]))
        // 再改回去，又和原文件一样
        _ = d.delete(CaretRange(Caret(paragraph: 0, offset: 4), Caret(paragraph: 0, offset: 5)))
        XCTAssertEqual(try d.wsdData(), data)
    }

    func testEdits() throws {
        let edits: [(String, (inout Document) -> Void)] = [
            ("公式里打字", { $0.insert([.text("2", .math)], at: Caret(paragraph: 1, path: [CaretStep(offset: 1, slot: 1)], offset: 1)) }),
            ("插公式", { $0.insert([.root(index: nil, body: [.text("x", .math)]), .script(sup: [.text("2", .math)], sub: nil)], at: Caret(paragraph: 0, offset: 2)) }),
            ("填空和选择", { $0.insert([.fill(6, [.text("甲", .normal)]), .choice("B")], at: Caret(paragraph: 2, offset: 2)) }),
            ("标色", { $0.format(CaretRange(Caret(paragraph: 0, offset: 0), Caret(paragraph: 0, offset: 2))) { $0.color = "#2F73D9"; $0.underline = true } }),
            ("加粗整段", { $0.paragraphs[2].style.bold = true }),
            ("行距和缩进", { $0.paragraphs[0].style.lineSpacing = 2; $0.paragraphs[0].style.firstLineIndent = 2 }),
            ("拆段", { _ = $0.insertNewline(at: Caret(paragraph: 0, offset: 3)) }),
            ("删段", { $0.paragraphs.remove(at: 1) }),
            ("换序", { $0.paragraphs.swapAt(0, 1) }),
            ("页边距", { $0.page.left = 30; $0.page.top = 15 }),
            ("改类型", { $0.setKind(.heading1, in: 0...0) }),
        ]
        for (name, edit) in edits {
            var d = try open(sample().data())
            edit(&d)
            let back = try open(d.wsdData())
            XCTAssertEqual(back.paragraphs.map(\.plainText), d.paragraphs.map(\.plainText), name)
            XCTAssertEqual(WsdExport.differences(d, back), [], name)
        }
    }

    /// 新建各种公式：标志和 EE 2.0.8 自己转换出来的一致，读回来要一样，改过再写也一样
    func testDeducedFormulas() throws {
        func object(_ d: Document) throws -> WsdObject {
            let source = try XCTUnwrap(d.source)
            for case .object(let o) in source.file.pages[0].body!.cells[0].box.lines[0].atoms { return o }
            throw XCTSkip("没有公式")
        }
        let matrix: (WsdObject) -> WsdObject? = { if case .object(let o)? = $0.boxes[0].lines[0].atoms.first { o } else { nil } }
        let cases: [(String, UInt16, UInt16, [UInt16])] = [
            (#"\frac{a}{b}"#, 0x11, 0, [0, 0]), (#"\frac{1}{\frac{2}{3}}"#, 0x11, 0, [0, 0]),
            (#"\left|a\right|"#, 0x13, 0x35b5, [8]), (#"\left(\frac{a}{b}\right)"#, 0x13, 0x44c4, [8]),
            (#"\begin{matrix}a&b&c\\d&e&f\end{matrix}"#, 0x17, 0x123, Array(repeating: 0x10, count: 6)),
            (#"\begin{pmatrix}a&b\\c&d\end{pmatrix}"#, 0x13, 0x44c4, [8]),
            (#"\begin{matrix}a&b\\c\end{matrix}"#, 0x17, 0x122, Array(repeating: 0x10, count: 4)),
            (#"\begin{aligned}y&=x+1\\2y&=3\end{aligned}"#, 0x17, 0x121, [0x30, 0x30]),
            (#"\begin{aligned}y&=x+1\\&=3\end{aligned}"#, 0x17, 0x121, [0x30, 0x30]),
            (#"\begin{cases}a&x<1\\b&c\end{cases}"#, 0x13, 0x1100, [8]),
            (#"\dot{x}"#, 0x22, 1, []), (#"\ddot{x}"#, 0x22, 1, []), (#"\vec{x}"#, 0x22, 1, []), (#"\bar{x}"#, 0x22, 1, []), (#"\overrightarrow{AB}"#, 0x14, 0x4011, [0x8018]),
            (#"\lim_{x\to 0}"#, 0x18, 0x201, [0x8093]), (#"\sum_{i=1}^{n}{a}"#, 0x19, 0x383, [0x8093, 0x8093, 0]), (#"\bigcup_{i=1}^{n}{A}"#, 0x19, 0xc383, [0x8093, 0x8093, 0]),
            (#"\int_{0}^{1}{x}"#, 0x19, 0x1cc3, [0x8094, 0x8094, 0]), (#"\left⌊x\right⌋"#, 0x13, 0x2aaa, [8]), (#"\left〈x\right〉"#, 0x13, 0x38b8, [8]),
            (#"\overbrace{a+b}"#, 0x14, 0x2001, [0x8018]), (#"\underbrace{a+b}"#, 0x14, 0xa001, [0x8018]),
            (#"\overbrace{a+b}^{n}"#, 0x1a, 1, [0x10, 0x13]), (#"\underbrace{a+b}_{n}"#, 0x1a, 2, [0x10, 0x13]),
            (#"\xrightarrow{t}"#, 0x15, 0x101, [0x15]), (#"\xleftarrow{t}"#, 0x15, 0x1500, [0x15]), (#"\xRightarrow[s]{t}"#, 0x15, 0x33a, [0x15, 0x15]),
        ]
        let markup = Markup(symbols: ["sum": "∑", "bigcup": "⋃", "int": "∫", "to": "→"])
        for (latex, kind, flags, boxes) in cases {
            var d = try open(sample().data())
            d.paragraphs[0].content = markup.parse("$" + latex + "$")
            let formula = try XCTUnwrap(d.paragraphs[0].content.first)
            var back = try open(d.wsdData())
            XCTAssertEqual(WsdExport.differences(d, back), [], latex)
            let o = try object(back)
            XCTAssertEqual(o.kind, kind, latex)
            XCTAssertEqual(o.flags, flags, latex)
            XCTAssertEqual(o.boxes.map(\.flags), boxes, latex)
            XCTAssertEqual(o.boxes.count, boxes.count, latex)
            // 改其中一处再写
            let last = try XCTUnwrap(back.paragraphs[0].content.first).groups.count - 1
            back.paragraphs[0].content = [formula.replacingGroup(last, with: (formula.groups.last ?? []) + (kind == 0x22 ? [] : [.text("z", .math)]))]
            let again = try open(back.wsdData())
            XCTAssertEqual(WsdExport.differences(back, again), [], latex)
            XCTAssertEqual(try object(again).kind, kind, latex)
        }
        // 括号里的矩阵
        for (latex, flags, align) in [(#"\begin{pmatrix}a&b\\c&d\end{pmatrix}"#, 0x122, 0x10), (#"\begin{cases}a&b\\c&d\end{cases}"#, 0x122, 0)] as [(String, UInt16, UInt16)] {
            var d = try open(sample().data())
            d.paragraphs[0].content = Markup().parse("$" + latex + "$")
            let inner = try XCTUnwrap(matrix(object(open(d.wsdData()))))
            XCTAssertEqual(inner.kind, 0x17)
            XCTAssertEqual(inner.flags, flags)
            XCTAssertEqual(Set(inner.boxes.map(\.flags)), [align])
        }
        // 矩阵从左到右、从上到下存
        var d = try open(sample().data())
        d.paragraphs[0].content = Markup().parse(#"$\begin{matrix}a&b\\c&d\end{matrix}$"#)
        let texts = try object(open(d.wsdData())).boxes.map { box in box.lines[0].atoms.compactMap { if case .char(let c, _) = $0 { Character(Unicode.Scalar(c)!) } else { nil } } }
        XCTAssertEqual(texts, [["a"], ["b"], ["c"], ["d"]])
        // 点加在几个字母上写不了
        d.paragraphs[0].content = Markup().parse(#"$\dot{xy}$"#)
        XCTAssertThrowsError(try d.wsdData())
    }

    /// 写不进去的内容要说清位置，并且不给出结果
    /// EE 的公式字体分两种，字母数字和其他符号各用一种，用错了显示不出来；只有字母是斜体
    func testFormulaFonts() throws {
        var d = try open(sample().data())
        d.paragraphs[0].content = Markup().parse(#"$x+12≥(α)$"#)
        let file = try XCTUnwrap(open(d.wsdData()).source).file
        var got: [String] = []
        for case .char(let c, let id) in file.pages[0].body!.cells[0].box.lines[0].atoms {
            let font = try XCTUnwrap(file.styles.fonts[id])
            got.append("\(Character(Unicode.Scalar(c)!)) \(file.styles.fontName(font.family)) \(font.isItalic)")
        }
        let letters = "FS Math Type", symbols = "PM Extra"
        XCTAssertEqual(got, ["x \(letters) true", "+ \(symbols) false", "1 \(letters) false", "2 \(letters) false", "≥ \(symbols) false", "( \(symbols) false", "α \(letters) true", ") \(symbols) false"])
    }

    /// 罗马数字有两套编号，写回时用原来那套
    func testNumerals() throws {
        XCTAssertEqual(NumberFormat(numerals: .wideArabic, suffix: "").text(12), "１２")
        XCTAssertEqual(NumberFormat(numerals: .stemBranch, suffix: "").text(3), "丙寅")
        for mark in [6, 8] as [UInt16] {
            var d = try open(sample().data())
            d.paragraphs[1].item = .number
            d.paragraphs[1].startNumber = 3
            d.paragraphs[1].style.numberFormat = NumberFormat(numerals: .roman, suffix: "）")
            var data = try d.wsdData()
            // 新写的用 6，另一种改字节得到
            func bytes(_ mark: UInt16) throws -> Data {
                var b = try XCTUnwrap(try open(data).source).file.styles.bullets.values.first { $0.suffix == "）" }!, w = WsdWriter(version: 0x2000735)
                b.mark = mark
                w.bullet(b)
                return Data(w.bytes)
            }
            let place = try XCTUnwrap(data.range(of: bytes(6)))
            data.replaceSubrange(place, with: try bytes(mark))
            d = try open(data)
            XCTAssertEqual(d.paragraphs[1].style.numberFormat.numerals, .roman)
            d.paragraphs[1].style.numberFormat.suffix = "、"
            let bullets = try XCTUnwrap(open(d.wsdData()).source).file.styles.bullets.values
            XCTAssertEqual(bullets.filter { $0.suffix == "、" }.map(\.mark), [mark])
        }
    }

    /// 特殊符号显示成对应的字，不提示；写回时原样保留
    func testSpecialCharacters() throws {
        var known = map
        known.symbols = ["PM Extra": ["F09E": "—"]]
        var blank = sample()
        var o = WsdObject(kind: 0x25)
        (o.marker, o.tail) = (8, [0x9e, 0xf0])
        blank.lines[0].atoms.append(.object(o))
        let data = blank.data(), d = try Document.wsd(data, name: "测", map: known)
        guard case .foreign(_, "—")? = d.paragraphs[0].content.last else { return XCTFail("\(d.paragraphs[0].content)") }
        XCTAssertEqual(d.source?.notes, [])
        XCTAssertEqual(try d.wsdData(map: known), data)
    }

    /// 填空线的长度写在对象的标志里，EE 只看它
    func testBlankLength() throws {
        var d = try open(sample().data())
        d.paragraphs[1].content = [.fill(4.5, [.text("甲", .normal)])]
        let back = try open(d.wsdData())
        guard case .object(let o)? = back.source?.origins[back.paragraphs[1].id]?.line.atoms.first else { return XCTFail() }
        XCTAssertEqual(o.flags, 45)
        XCTAssertEqual(back.paragraphs[1].content, [.fill(4.5, [.text("甲", .normal)])])
    }

    func testRefuses() throws {
        var d = try open(sample().data())
        d.paragraphs[2].style.frame = Frame()
        d.paragraphs[2].style.frame?.dashed = true
        XCTAssertThrowsError(try d.wsdData()) { XCTAssertTrue($0.localizedDescription.contains("第 3 段"), $0.localizedDescription) }
        d = try open(sample().data())
        XCTAssertThrowsError(try Document(name: "新", styles: ParagraphStyleTable()).wsdData()) { XCTAssertEqual($0 as? WsdWriteError, .noSource) }
    }

    /// 栏数、栏距和换栏能写回原文件
    func testColumns() throws {
        let data = sample().data()
        var d = try open(data)
        (d.page.columns, d.page.columnGap) = (2, 8)
        d.paragraphs[1].startsColumn = true
        d.paragraphs[2].startsPage = true
        let two = try d.wsdData()
        var back = try open(two)
        XCTAssertEqual([back.page.columns, Int(back.page.columnGap)], [2, 8])
        XCTAssertEqual(back.paragraphs.map(\.startsColumn), [false, true, false])
        XCTAssertEqual(back.paragraphs.map(\.startsPage), [false, false, true])
        back.page.columns = 3
        XCTAssertEqual(try open(back.wsdData()).page.columns, 3)
        // 改回一栏，段落也还原
        back = try open(two)
        back.page.columns = 1
        back.paragraphs[1].startsColumn = false
        back.paragraphs[2].startsPage = false
        back = try open(back.wsdData())
        XCTAssertEqual(back.page.columns, 1)
        XCTAssertFalse(back.paragraphs.contains { $0.startsColumn || $0.startsPage })
    }

    /// 1×1 的 PNG
    private let dot = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private func body(_ content: [Inline], _ align: TextAlign = .left) -> Paragraph {
        var p = Paragraph(kind: .body, content: content, style: ParagraphStyle())
        p.style.align = align
        return p
    }

    private func grid() -> Table {
        func cell(_ c: Int, _ r: Int, _ ce: Int, _ re: Int, _ text: String) -> Table.Cell { Table.Cell(column: c, row: r, columnEnd: ce, rowEnd: re, paragraphs: [body([.text(text, .normal)], .center)]) }
        var table = Table(widths: [80, 100], heights: [22, 40], cells: [cell(0, 0, 2, 1, "表头"), cell(0, 1, 1, 2, "甲"), cell(1, 1, 2, 2, "乙")])
        table.cells[0].fill = "#DDE6F5"
        table.cells[1].lines = [Table.Cell.Line(color: "#C00000", width: 1.5), nil, nil, nil]
        table.cells[2].borders = [true, false, true, false]
        table.cells[2].paragraphs = [body([.fraction([.text("1", .math)], [.text("x", .math)])]), body([.text("第二段", .normal)])]
        return table
    }

    /// 新建的表格：合并、线条、底色、对齐、占满整行都留得住；改过行列的旧表格也照新的写
    func testNewTables() throws {
        var d = Document(name: "新", styles: ParagraphStyleTable()), full = grid()
        full.fillsWidth = true
        d.paragraphs = [body([.table(grid())]), body([.table(grid())], .center), body([.table(grid())], .right), body([.text("前", .normal), .table(full), .text("后", .normal)])]
        var back = try open(d.wsdData(map: map))
        func tables(_ d: Document) -> [Table] { d.paragraphs.flatMap(\.content).compactMap { if case .table(let t) = $0 { t } else { nil } } }
        let read = tables(back)
        XCTAssertEqual(read.map(\.align), [.left, .center, .right, .left])
        XCTAssertEqual(read.map { $0.fillsWidth ?? false }, [false, false, false, true])
        for (a, b) in zip(read[0].widths + read[0].heights, [80.0, 100, 22, 40]) { XCTAssertEqual(a, b, accuracy: 0.01) }
        XCTAssertEqual(read[0].cells.map { [$0.column, $0.row, $0.columnEnd, $0.rowEnd] }, [[0, 0, 2, 1], [0, 1, 1, 2], [1, 1, 2, 2]])
        XCTAssertEqual(read[0].cells[0].fill, "#DDE6F5")
        XCTAssertEqual(read[0].cells[1].line(0)?.color, "#C00000")
        XCTAssertEqual(read[0].cells[1].line(1), .standard)
        XCTAssertEqual(read[0].cells[2].borders, [true, false, true, false])
        XCTAssertEqual(read[0].cells[2].paragraphs.map(\.plainText), grid().cells[2].paragraphs.map(\.plainText))

        // 旧表格加一行
        var more = read[0]
        more.heights.append(30)
        more.cells.append(Table.Cell(column: 0, row: 2, columnEnd: 2, rowEnd: 3, paragraphs: [body([.text("新行", .normal)])]))
        back.paragraphs[0].content = [.table(more)]
        let again = try tables(open(back.wsdData(map: map)))
        XCTAssertEqual(again[0].heights.count, 3)
        XCTAssertEqual(again[0].cells[3].paragraphs[0].plainText, "新行")
        XCTAssertEqual(again[1].cells.count, 3)
    }

    /// 新插入的配图：行内的按图形范围四周加 1 毫米，照片保持原大小，右侧的绕排
    func testNewFigures() throws {
        var d = Document(name: "新", styles: ParagraphStyleTable())
        var drawing = Figure(width: 120, height: 90, shapes: [
            .init(kind: .polygon, points: [[10, 20], [90, 20], [90, 80]], fill: "#808080"),
            .init(kind: .circle, points: [[50, 50]], radius: 20, dashed: true),
            .init(kind: .path, path: "M 10 40 C 20 20 40 20 50 40 L 60 40 Z"), .init(kind: .arrow, points: [[10, 80], [90, 20]])])
        drawing.shapes[0].pattern = .hatch
        drawing.shapes[0].spacing = 3.5 * 72 / 25.4
        drawing.texts = [.init(frame: [50, 50], paragraphs: [body([.text("A", .math)])], pin: [0.5, 0.5])]
        var photo = Figure(width: 60, height: 40)
        photo.pictures = [.init(name: "照片", frame: [0, 0, 60, 40])]
        d.pictures = ["照片": dot]
        d.figures = ["图": drawing, "照片": photo]
        d.paragraphs = [body([.text("看", .normal), .figure("图"), .figure("照片")]), body([.text("题目", .normal)])]
        d.paragraphs[1].figure = "照片"
        var back = try open(d.wsdData(map: map))
        func names(_ p: Paragraph) -> [String] { p.content.compactMap { if case .figure(let n) = $0 { n } else { nil } } }
        let read = try names(back.paragraphs[0]).map { try XCTUnwrap(back.figures[$0]) }
        XCTAssertEqual(read[0].width, 80 + 2 * 400 / 141.1, accuracy: 0.1)
        XCTAssertEqual(read[0].height, 60 + 2 * 400 / 141.1, accuracy: 0.1)
        XCTAssertEqual(read[0].shapes.map(\.kind), [.path, .path, .path, .path, .arrow])
        XCTAssertEqual(read[0].shapes[0].pattern, .hatch)
        XCTAssertEqual(read[0].shapes[0].spacing ?? 0, 3.5 * 72 / 25.4, accuracy: 0.01)
        XCTAssertEqual(read[0].shapes[1].dashed, true)
        XCTAssertEqual(read[0].texts?.first?.paragraphs[0].plainText, "A")
        XCTAssertEqual([read[1].width, read[1].height].map { ($0 * 10).rounded() / 10 }, [60, 40])
        XCTAssertEqual(read[1].pictures?.first.flatMap { back.pictures[$0.name] }, dot)

        let side = try XCTUnwrap(names(back.paragraphs[1]).first.flatMap { back.figures[$0] })
        XCTAssertEqual([side.wraps, side.isInFront], [true, nil])
        XCTAssertEqual(side.side, .right)
        XCTAssertEqual(side.offset?[0] ?? 0, -60, accuracy: 0.05)

        // 再存一次：没动过的原样写回，同一张照片不重复存
        back.paragraphs[1].content.append(.text("改", .normal))
        let data = try back.wsdData(map: map)
        XCTAssertEqual(try names(open(data).paragraphs[0]).count, 2)
        var count = 0, from = data.startIndex
        while let hit = data.range(of: dot, in: from..<data.endIndex) { (count, from) = (count + 1, hit.upperBound) }
        XCTAssertEqual(count, 1)
    }

    /// 图案间距的编号：6 以下每级半毫米，以上每级 1 毫米
    func testPatternSpacing() {
        XCTAssertEqual([0, 1, 5, 6, 7, 8, 20].map(WsdStyles.spacing), [1, 1.5, 3.5, 4, 5, 6, 18])
    }

    /// 旧版本存的 .edudoc，配图位置按旧算法，打开后仍能存回 .wsd
    func testOldArchiveFigures() throws {
        var d = Document(name: "新", styles: ParagraphStyleTable())
        d.figures = ["图": Figure(width: 30, height: 20, shapes: [.init(kind: .line, points: [[0, 0], [30, 20]])])]
        d.paragraphs = [body([.text("题", .normal)])]
        d.paragraphs[0].figure = "图"
        var old = try open(d.wsdData(map: map))
        let key = try XCTUnwrap(old.source?.figures.keys.first)
        old.figures[key]?.offset?[0] += 2.8
        var back = try DocumentFile.read(DocumentFile(old, markup: Markup()).data(markup: Markup()), markup: Markup(), map: map)
        XCTAssertEqual(back.figures[key], old.source?.figures[key])
        back.paragraphs[0].content.append(.text("改", .normal))
        XCTAssertNoThrow(try back.wsdData(map: map))
    }

    /// 丢不起的东西写不出时要拒绝，不能悄悄少掉
    func testRefusesLostFigures() throws {
        var d = Document(name: "新", styles: ParagraphStyleTable())
        d.paragraphs = [body([.figure("没有")])]
        XCTAssertThrowsError(try d.wsdData(map: map))
        var broken = Figure(width: 10, height: 10)
        broken.pictures = [.init(name: "缺", frame: [0, 0, 10, 10])]
        d.figures = ["没有": broken]
        XCTAssertThrowsError(try d.wsdData(map: map))
    }

    /// 新建的文档写在空白底稿上，分栏和页码一起带过去
    func testNewDocument() throws {
        var d = Document(name: "新", styles: ParagraphStyleTable())
        var title = Paragraph(kind: .questionTitle, content: [.text("设", .normal), .text("x", .math), .choice("C")], style: ParagraphStyle())
        title.question = QuestionRef(category: .one)
        d.paragraphs = [title, Paragraph(kind: .body, content: [.fraction([.text("1", .math)], [.text("2", .math)])], style: ParagraphStyle())]
        (d.page.columns, d.page.columnGap, d.page.left, d.page.footer) = (2, 8, 20, "第 {页码} 页")
        let back = try open(d.wsdData(map: map))
        XCTAssertEqual(back.paragraphs.map(\.plainText), d.paragraphs.map(\.plainText))
        XCTAssertEqual(back.page.columns, 2)
        XCTAssertEqual(back.page.columnGap, 8)
        XCTAssertEqual(back.page.left, 20)
        let number = try XCTUnwrap(back.sections.values.first?.number)
        XCTAssertEqual(number.text, "第 {页码} 页")
        XCTAssertFalse(number.isTop)
        XCTAssertFalse(number.hidesFirst)
        XCTAssertEqual(number.side, .center)
        // 页眉页脚都有时写成这一节自己的表格
        d.page.header = "校名"
        let both = try XCTUnwrap(open(d.wsdData(map: map)).section(at: 0))
        XCTAssertNil(both.number)
        XCTAssertEqual(both.header.flatMap(PageSection.RunningText.init)?.text, "校名")
        XCTAssertEqual(both.footer.flatMap(PageSection.RunningText.init)?.text, "第 {页码} 页")
        // 选项里只有公式时，字母的外观也要写进去
        d.page.header = ""
        d.paragraphs[1].kind = .options
        d.paragraphs[1].question = title.question
        d.paragraphs[1].content = [.option, .text("2", .math), .option, .text("4", .math)]
        (d.paragraphs[1].style.size, d.paragraphs[1].style.color) = (14, "#2F73D9")
        let options = try open(d.wsdData(map: map)).paragraphs[1]
        XCTAssertEqual(options.kind, .options)
        XCTAssertEqual(options.style.size, 14)
        XCTAssertEqual(options.style.color, "#2F73D9")
        // 对象里的字体编号也要对，EE 按它画字母；再改一次颜色，原有的字母跟着变
        d = try open(d.wsdData(map: map))
        for color in ["#2F73D9", "#C8372D"] {
            d.paragraphs[1].style.color = color
            let source = try XCTUnwrap(open(d.wsdData()).source), line = source.file.pages[0].body!.cells[0].box.lines[1]
            for case .object(let o) in line.atoms {
                XCTAssertEqual(source.file.styles.fonts[o.font]?.size, 1400)
                XCTAssertEqual(source.file.styles.fonts[o.font]?.color, WsdStyles.value(color))
                XCTAssertNotEqual(source.file.styles.fonts[o.font].map { $0.effects & 0x40000 }, 0x40000)
            }
        }
    }

    /// EE 读列表时要求编号不超过表头写的上限，超过就拒绝打开；新建和新增字体名都要满足
    func testNumbersWithinLimits() throws {
        func check(_ data: Data, _ name: String) throws {
            let styles = try XCTUnwrap(open(data).source).file.styles
            XCTAssertLessThan(try XCTUnwrap(styles.fontNames.keys.max()), styles.fontNameLimit, name)
        }
        try check(WsdBlank().data(), "空白")
        var d = Document(name: "新", styles: ParagraphStyleTable())
        d.paragraphs = [Paragraph(kind: .body, content: [.text("字", .normal), .text("x", .math)], style: ParagraphStyle())]
        d.paragraphs[0].style.cjkFont = "Heiti SC"
        try check(d.wsdData(map: map), "新建")
        // 早先写的文件上限少 1，改动后保存时改正
        var old = [UInt8](WsdBlank().data())
        let at = try XCTUnwrap(open(Data(old)).source?.file.styles.slots["字体"]).count + 4
        old[at] -= 1
        d = try open(Data(old))
        d.insert([.text("改", .normal)], at: Caret(paragraph: 0, offset: 0))
        try check(d.wsdData(), "早先的文件")
    }

    /// 存成 .edudoc 再打开，仍能写回 .wsd
    func testCarriesSource() throws {
        let data = sample().data(), markup = Markup()
        var d = try open(data)
        d = try DocumentFile.read(DocumentFile(d, markup: markup).data(markup: markup), markup: markup, map: map)
        XCTAssertEqual(try d.wsdData(), data)
        d.insert([.text("改", .normal)], at: Caret(paragraph: 2, offset: 0))
        d = try DocumentFile.read(DocumentFile(d, markup: markup).data(markup: markup), markup: markup, map: map)
        XCTAssertEqual(try open(d.wsdData()).paragraphs[2].plainText, "改求值")
    }

    // MARK: 学生卷检查

    func testStudentCheck() {
        let check = StudentCheck(marks: ["【答案】"], hues: [[0, 20], [330, 360]], saturation: 0.5)
        var red = TextFormat(), blue = TextFormat()
        (red.color, blue.color) = ("#C8372D", "#2F73D9")
        func p(_ kind: ParagraphKind, _ content: [Inline]) -> Paragraph { Paragraph(kind: kind, content: content, style: ParagraphStyle()) }
        var d = Document(name: "", styles: ParagraphStyleTable())
        d.paragraphs = [p(.stem, [.text("题干", .normal), .fill(4, [.styled("甲", .normal, red)]), .choice("B")]), p(.answer, [.text("【答案】", .normal)]), p(.body, [.styled("蓝字", .normal, blue)])]
        XCTAssertEqual(check.concerns(in: d), [], "会自动去掉的不用提醒")
        d.paragraphs += [p(.body, [.text("【答案】5", .normal)]), p(.stem, [.fraction([.styled("7", .math, red)], [.text("2", .math)])]), p(.stem, [.foreign("x", "书签")])]
        let found = check.concerns(in: d)
        XCTAssertEqual(found.count, 3)
        var whole = p(.stem, [.text("5 元", .normal)])
        whole.style.color = "#FF0000"
        d.paragraphs = [whole]
        XCTAssertEqual(check.concerns(in: d).count, 1, "整段红字也要提醒")
        d.paragraphs[0].kind = .analysis
        XCTAssertEqual(check.concerns(in: d), [])
        for (text, place) in zip(found, ["第 4 段", "第 5 段", "第 6 段"]) { XCTAssertTrue(text.contains(place), text) }
    }
}

extension WsdTests {
    func testEEExamVisibilityAndBlankRule() throws {
        let data = sample().data()
        let position = try XCTUnwrap(data.range(of: Data([0x00, 0x0a, 0x43, 1, 5, 10, 10, 10, 30, 0]))).upperBound
        XCTAssertEqual(data[position], 0x20)
        for flags: UInt8 in [0x20, 0x22, 0x24, 0x2c, 0x32] {
            var changed = data
            changed[position] = flags
            changed[position + 2] = 8
            let document = try open(changed)
            let shown: [UInt8: (Edition.Part, Edition.Part)] = [0x20: (.shown, .shown), 0x22: (.blank, .shown), 0x24: (.shown, .hidden), 0x2c: (.hidden, .hidden), 0x32: (.blank, .blank)]
            XCTAssertEqual(document.edition, Edition(answers: shown[flags]!.0, analysis: shown[flags]!.1, space: .hidden))
            XCTAssertEqual(try document.wsdData(), changed)
        }
    }

    func testEEHangingBitsAndNumberFont() throws {
        var file = try WsdFile(sample().data())
        file.styles.indents[1] = [-200, -100, 0, 0, 0, 0]
        file.styles.paragraphs[1]?.indent = 1
        file.styles.bullets[1] = .init(mark: 0)
        for flags: UInt16 in 0...3 {
            for bullet: UInt16 in 0...1 {
                file.styles.paragraphs[1]?.flags = flags
                file.styles.paragraphs[1]?.bullet = bullet
                var reader = WsdImport(file: file, map: map, stamp: 0)
                let style = reader.paragraph(WsdBlank.emptyLine).style
                XCTAssertEqual(style.leftIndent, flags < 2 ? 1 : 3)
                XCTAssertEqual(style.firstLineIndent, flags < 2 ? 2 : bullet == 0 ? 0 : -2)
                XCTAssertFalse(style.hangsNumber)
            }
        }
        var d = try open(sample().data()), face = TextFormat()
        (face.bold, face.italic, face.size, face.latinFont) = (true, true, 15, "Times New Roman")
        d.paragraphs[0].item = .number
        d.paragraphs[0].style.numberFont = face
        d.paragraphs[0].style.numberColor = "#0000FF"
        d.paragraphs[0].style.hangsNumber = true
        let written = try d.wsdData(numberWidth: { p, _ in p.style.size * 1.25 })
        let p = try open(written).paragraphs[0]
        XCTAssertEqual(p.style.firstLineIndent, -1.25)
        XCTAssertEqual(p.style.leftIndent, 1.25)
        XCTAssertFalse(p.style.hangsNumber)
        XCTAssertEqual(p.style.numberFont?.bold, true)
        XCTAssertEqual(p.style.numberFont?.italic, true)
        XCTAssertEqual(p.style.numberFont?.size, 15)
        XCTAssertEqual(p.style.numberColor, "#0000FF")
        XCTAssertTrue(d.paragraphs[0].style.hangsNumber)
    }

    func testEEFrameAndLabelKey() throws {
        var d = try open(sample().data()), frame = Frame()
        frame.radius = WsdStyles.Block.roundedRadius
        d.paragraphs[0].style.frame = frame
        var back = try open(d.wsdData())
        XCTAssertEqual(back.paragraphs[0].style.frame?.radius, frame.radius)
        back.paragraphs[0].style.frame?.radius = 0
        XCTAssertEqual(try open(back.wsdData()).paragraphs[0].style.frame?.radius, 0)
        var p = d.paragraphs[2]
        p.question = .init(category: .one)
        p.kind = .answer
        p.level = 1
        XCTAssertEqual(p.wsdLabelKey, 0x2109)
    }

    func testEEEdgePath() throws {
        var w = WsdWriter(version: 0x2000837)
        w.u8(1); w.u16(1); w.u8(2); w.u16(0x3000); w.u32(0xff0000ff); w.u16(80)
        w.u8(1); w.u8(255); w.u32(0xffff0000)
        w.u16(4)
        for v in [0, 0, 50, 0, 100, 50, 100, 100] { w.i32(v) }
        w.raw([0, 3, 3, 0x83])
        w.u8(0); w.u16(0x2270); w.i32(1200); w.u16(50)
        for v in [400, 900, 900, 800, 2000, 0, 0, 3200, 1100, 0] { w.i32(v) }
        w.u16(1); w.i32(1500)
        var r = WsdReader(Data(w.bytes))
        let edge = try r.edge()
        XCTAssertEqual(r.remaining, 0)
        XCTAssertEqual(edge.numberX, 400)
        XCTAssertEqual(edge.textX, 800)
        XCTAssertEqual(edge.paths.first?.types, [0, 3, 3, 0x83])
        XCTAssertEqual(edge.paths.first?.fill?.color, 0xffff0000)
        XCTAssertEqual(edge.cuts, [1500])
        var short = WsdReader(Data(w.bytes.dropLast()))
        XCTAssertThrowsError(try short.edge())
    }
}

/// 和 EE 画面对齐时读出来的设置
extension WsdTests {
    /// 段落标志 0x100 为紧凑排列
    func testCompactFlag() throws {
        var blank = sample()
        blank.paragraphs[1] = .init(attributes: 0x400, flags: 0xe4)
        let d = try open(blank.data())
        XCTAssertFalse(d.paragraphs[0].style.isCompact)
        XCTAssertTrue(d.paragraphs[2].style.isCompact)
    }

    /// 制表符字体里的 0x8000 为跳到行末，低位为中间的线
    func testTabToLineEnd() throws {
        func leader(_ mode: UInt16?) throws -> TabStop.Leader? {
            var blank = sample(), font = WsdBlank.plainFont
            if let mode { font.parts.set(0x40, word: mode) }
            blank.fonts[7] = font
            blank.lines[0].atoms.append(.char(9, font: 7))
            blank.lines[0].atoms.append(.char(0x31, font: 0))
            return try open(blank.data()).paragraphs[0].style.endTab
        }
        XCTAssertNil(try leader(nil))
        XCTAssertEqual(try leader(0x8000), TabStop.Leader.none)
        XCTAssertEqual(try leader(0xc001), .dots)
    }

    /// 文档样式里选项的三个间距
    func testOptionSpacing() throws {
        var data = sample().data()
        let at = try XCTUnwrap(data.range(of: Data([0x00, 0x0a, 0x43, 1, 5, 10, 10, 10, 30, 0]))).lowerBound
        (data[at + 1], data[at + 6], data[at + 7]) = (20, 5, 30)
        let d = try open(data), source = try XCTUnwrap(d.source)
        // 默认选项基准字体（font 0）为 10.5 pt，optionReserve=20 即 2.0 倍基准字高
        XCTAssertEqual(source.optionChoiceFontSize, Double(Int(1050.0 * 1.41111111)) / WsdStyles.unitsPerPoint, accuracy: 0.001)
        XCTAssertEqual(source.optionReserve, Double(20 * Int(1050.0 * 1.41111111) / 10) / WsdStyles.unitsPerPoint, accuracy: 0.001)
        XCTAssertEqual(source.optionMargin, 3 * 72 / 25.4, accuracy: 0.001)
        XCTAssertEqual(d.paragraphs[0].style.optionGap, 0.5)
        XCTAssertFalse(d.page.keepsQuestions, "打开的 .wsd 按行分页")

        // 选项基准字体改成自定义 14 pt 时，optionReserve 与 optionChoiceFontSize 同步跟随该字体
        var custom = sample()
        var f14 = WsdBlank.plainFont
        f14.size = 1400
        custom.fonts[7] = f14
        var customData = custom.data()
        let at2 = try XCTUnwrap(customData.range(of: Data([0x00, 0x0a, 0x43, 1, 5, 10, 10, 10, 30, 0]))).lowerBound
        customData[at2 + 1] = 20
        customData[at2 + 18] = 7
        customData[at2 + 19] = 0
        let d2 = try open(customData), source2 = try XCTUnwrap(d2.source)
        XCTAssertEqual(source2.optionChoiceFontSize, Double(Int(1400.0 * 1.41111111)) / WsdStyles.unitsPerPoint, accuracy: 0.001)
        XCTAssertEqual(source2.optionReserve, Double(20 * Int(1400.0 * 1.41111111) / 10) / WsdStyles.unitsPerPoint, accuracy: 0.001)
    }

    /// 正文两格之间的空等于上下内边距之和
    func testCellPadding() throws {
        let source = try XCTUnwrap(try open(sample().data()).source)
        XCTAssertGreaterThanOrEqual(source.cellPadding.top, 0)
        XCTAssertEqual(source.cellGap, source.cellPadding.top + source.cellPadding.bottom)
    }

    /// 分类框的树状线写出去再读回来还是树状线
    func testTreeRoundTrip() throws {
        var d = try open(sample().data())
        let tree = Inline.fence(left: Inline.treeMark, right: "", rows: [[.text("甲", .normal)], [.text("乙", .normal)]])
        d.paragraphs[0].content = [.text("分为", .normal), tree]
        let back = try open(d.wsdData())
        guard case .fence(let left, _, let rows)? = back.paragraphs[0].content.last else { return XCTFail("没有读回分类框") }
        XCTAssertEqual(left, Inline.treeMark)
        XCTAssertEqual(rows.count, 2)
    }

    /// 从效果位造 16 个字体。只换线型也要重写字体，不能靠原始字节透传。
    func testUnderlineStyles() throws {
        var blank = WsdBlank(), line = WsdBlank.emptyLine
        for n in 0..<16 {
            var font = WsdBlank.plainFont
            font.effects = 0x1001 | UInt32(n) << 8
            font.underlineColor = 0xffe36c09
            blank.fonts[UInt16(n + 1)] = font
            line.atoms.append(.char(UInt16(0x4e00 + n), font: UInt16(n + 1)))
        }
        blank.lines = [line]
        let original = try blank.data()
        var d = try open(original)
        XCTAssertEqual(try d.wsdData(), original)
        func range(_ i: Int) -> CaretRange { CaretRange(Caret(paragraph: 0, offset: i), Caret(paragraph: 0, offset: i + 1)) }
        for i in 0..<16 {
            let f = try XCTUnwrap(d.runs(in: range(i)).first?.format)
            XCTAssertEqual(f.underline, true)
            XCTAssertEqual(f.underlineStyle ?? 0, UInt8(i))
            d.format(range(i)) { $0.underlineStyle = i == 15 ? nil : UInt8(i + 1) }
        }
        var changed = try open(d.wsdData())
        for i in 0..<16 {
            let f = try XCTUnwrap(changed.runs(in: range(i)).first?.format)
            XCTAssertEqual(f.underlineStyle ?? 0, UInt8((i + 1) % 16))
            XCTAssertEqual(f.underline, true)
            XCTAssertEqual(f.underlineColor, "#E36C09")
            XCTAssertTrue(f.bold ?? changed.paragraphs[0].style.bold)
        }
        changed.format(range(0)) { $0.underline = false }
        let plain = try open(changed.wsdData())
        let f = try XCTUnwrap(plain.runs(in: range(0)).first?.format)
        XCTAssertNil(f.underline)
        XCTAssertNil(f.underlineStyle)
        XCTAssertNil(f.underlineColor)
        XCTAssertTrue(f.bold ?? plain.paragraphs[0].style.bold)
    }

    /// 与下段同页、分类框的大括号、底框上下内边距、下划线颜色写出去再读回来不变
    func testAlignmentSettingsRoundTrip() throws {
        var d = try open(sample().data())
        d.paragraphs[0].keepsNext = true
        d.format(CaretRange(Caret(paragraph: 0, offset: 0), Caret(paragraph: 0, offset: 2))) { ($0.underline, $0.underlineColor) = (true, "#E36C09") }
        d.paragraphs[1].content = [.fence(left: Inline.classMark, right: "", rows: [[.text("甲", .normal)], [.text("乙", .normal)]])]
        d.paragraphs[2].style.fill = "#EEF2FA"
        d.paragraphs[2].style.paddingY = 6
        let back = try open(d.wsdData())
        XCTAssertEqual(back.paragraphs.map(\.keepsNext), [true, false, false])
        XCTAssertEqual(back.paragraphs[0].content.first?.run?.format.underlineColor, "#E36C09")
        guard case .fence(Inline.classMark, _, let rows)? = back.paragraphs[1].content.first else { return XCTFail("没有读回分类框") }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(try XCTUnwrap(back.paragraphs[2].style.paddingY), 6, accuracy: 0.01)
        XCTAssertEqual(WsdExport.differences(d, back), [])
    }

    /// 多行括号的行距和对象的字体从原文件里取：花括号固定 1 毫米，新建的分类框跟着字号走
    func testFormulaDetails() throws {
        let map = try open(sample().data()).source!.map, two: [[Inline]] = [[.text("甲", .normal)], [.text("乙", .normal)]]
        var style = ParagraphStyle(), d = Document(name: "", styles: ParagraphStyleTable())
        style.size = 10
        d.paragraphs = [Paragraph(kind: .body, content: [.text("中", .normal), .fence(left: "{", right: "", rows: two), .text("文", .normal), .fence(left: Inline.classMark, right: "", rows: two)], style: style)]
        let back = try Document.wsd(d.wsdData(map: map), name: "", map: map)
        var p = back.paragraphs[0]
        let found = back.source!.formulas(in: p)
        XCTAssertEqual(found.map(\.offset), [1, 3])
        XCTAssertEqual(try XCTUnwrap(found[0].rowGap), 72 / 25.4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(found[1].rowGap), 470.0 / 400 * 72 / 25.4, accuracy: 0.001)
        // 删掉一个对象以后对不上，不再给
        p.content.removeLast()
        XCTAssertTrue(back.source!.formulas(in: p).isEmpty)
    }

    /// 公式里单独指定的西文字体（Times）读出来、写回去都在
    func testMathLatinFont() throws {
        let map = try open(sample().data()).source!.map
        var times = TextFormat(), d = Document(name: "", styles: ParagraphStyleTable())
        times.latinFont = "Times New Roman"
        d.paragraphs = [Paragraph(kind: .body, content: [.text("设", .normal), .styled("A", .math, times), .text("=B", .math)], style: ParagraphStyle())]
        let back = try Document.wsd(d.wsdData(map: map), name: "", map: map)
        XCTAssertEqual(back.paragraphs[0].content, d.paragraphs[0].content)
    }

    /// EE 只按主字体画字：换字体要写进主字体；公式里的汉字和中文标点不能用公式字体，否则画成小圆圈
    func testWritesMainFont() throws {
        var d = try open(sample().data())
        d.paragraphs[0].content = [.text("甲ab", .normal), .text("x中，①", .math)]
        d.paragraphs[0].style.latinFont = "Times New Roman"
        let back = try open(d.wsdData()), file = try XCTUnwrap(back.source).file
        var got: [String] = []
        for case .char(let c, let id) in file.pages[0].body!.cells[0].box.lines[0].atoms {
            got.append("\(Character(Unicode.Scalar(c)!)) " + file.styles.fontName(try XCTUnwrap(file.styles.fonts[id]).family))
        }
        XCTAssertEqual(got, ["甲 宋体", "a Times New Roman", "b Times New Roman", "x FS Math Type", "中 宋体", "， 宋体", "① 宋体"])
        XCTAssertEqual(back.paragraphs[0].plainText, "甲abx中，①")
    }

    /// 新加的题沿用原来的编号样式，EE 才会连续编号；没有编号的段落不能悬挂，按整段缩进写
    func testSharedNumberAndPlainHanging() throws {
        var d = try open(sample().data())
        d.paragraphs[2].item = .number
        d.paragraphs[2].style.leftIndent = 2
        d.paragraphs[2].style.firstLineIndent = -2
        d = try open(d.wsdData())
        var next = d.paragraphs[2]
        next.id = UUID()
        next.question = QuestionRef(category: .two)
        d.paragraphs.insert(next, at: 2)
        d.paragraphs[0].style.leftIndent = 3
        d.paragraphs[0].style.firstLineIndent = -2
        let back = try open(d.wsdData()), file = try XCTUnwrap(back.source).file
        let bullets = file.pages[0].body!.cells[0].box.lines.map { file.styles.paragraphs[$0.style]?.bullet ?? 0 }
        XCTAssertNotEqual(bullets[2], 0)
        XCTAssertEqual(bullets[2], bullets[3])
        XCTAssertEqual(back.paragraphs[0].style.leftIndent, 3, accuracy: 0.01)
        XCTAssertEqual(back.paragraphs[0].style.firstLineIndent, 0)
    }

    /// 坐标轴、函数背后的数据：图形没动过、整体平移缩放都接得回来，改过一个点或颜色就不接
    func testLinkedGroupsAreRecognized() throws {
        var f = Figure(width: 100, height: 100, shapes: [.init(kind: .line, points: [[10, 50], [90, 50]], width: 0.6, color: "#1A1A1A"), .init(kind: .path, path: "M 10 80 C 30 10 60 10 90 80", width: 0.6, color: "#D03030")])
        for i in 0...1 { f.shapes[i].group = 1 }
        let (picture, png) = try XCTUnwrap(WsdLink.stamp(.init(group: 1, sketch: "{}", origin: [50, 50], unit: 20), in: f))
        func restored(_ change: (inout Figure) -> Void) -> (Figure, [String: Data]) {
            var figures = ["图": f], pictures = [picture.name: png, "别的": Data([1])]
            change(&figures["图"]!)
            figures["图"]!.pictures = [picture]
            WsdLink.restore(&figures, &pictures)
            return (figures["图"]!, pictures)
        }
        let (same, left) = restored { _ in }
        XCTAssertEqual(same.links, f.links ?? [.init(group: 1, sketch: "{}", origin: [50, 50], unit: 20)])
        XCTAssertNil(same.pictures)
        XCTAssertEqual(Array(left.keys), ["别的"])
        XCTAssertEqual(restored { $0.move(5, 7) }.0.links?.first?.origin, [55, 57])
        XCTAssertNil(restored { $0.shapes[0].points[1][0] = 80 }.0.links)
        XCTAssertNil(restored { $0.shapes[1].color = "#2166D9" }.0.links)
        XCTAssertNil(restored { $0.shapes.removeLast() }.0.links)
    }

    /// EE 自带的坐标轴：一条 0x5006 线段。数字、刻度的位置对照 EE 2.0.8 导出的 PDF
    private func axes(x: (flags: UInt16, step: UInt16, inc: UInt32), y: (flags: UInt16, step: UInt16, inc: UInt32), names: [String] = ["O", "x", "y"]) throws -> (Figure, [String: Int]) {
        var w = WsdWriter(version: 0x2000837)
        w.u16(0x320b); w.u32(0x4_0700b7); w.u16(0xffff); w.u16(0x5006)
        w.u8(0); w.u16(3)
        for v in [20000, 30000, 7000, 17000, 34000, 39000] { w.i32(v) }
        for h in [x, y] { w.u16(h.flags); w.u16(h.step); w.i32(10); w.u32(h.inc) }
        w.u8(0)
        for v in [400, 80, 40] as [UInt16] { w.u16(v) }
        w.u32(0xff01); w.u32(0xff01)
        for _ in 0..<3 { w.u16(40) }
        w.raw([0, 0, 0])
        for v in [0xffcc_cccc, 0xffee_eeee, 0xffdc_dcdc, 0] as [UInt32] { w.u32(v) }
        w.u8(1); w.float(1); w.float(1)
        w.u16(4)
        for v in [-400.0, 400, 0, 100, -400, 0] { w.float(v) }
        w.u8(names.enumerated().reduce(UInt8(0)) { $1.element.isEmpty ? $0 : $0 | 1 << UInt8($1.offset) })
        for name in names where !name.isEmpty {
            w.raw([8, 0, 1, 0, 0, 0, 0, 0])
            w.i32(name.utf16.count)
            name.utf16.forEach { w.u16($0) }
            w.u16(UInt16(name.utf16.count)); w.u16(4); w.u16(0); w.raw([0xff, 0xff, 0, 0])
        }
        w.u32(0xffd9_3333); w.i32(0); w.i32(80); w.u16(0x400); w.u16(0x302)
        var r = WsdReader(Data(w.bytes))
        r.version = 0x2000837
        let shape = try r.shape(try r.u16())
        XCTAssertEqual(r.remaining, 0)
        var canvas = WsdCanvas(), work = WsdImport(file: try WsdFile(sample().data()), map: map, stamp: 0)
        canvas.shapes = [shape]
        return (work.figure(canvas, name: "轴", isAnchored: true), work.issues)
    }

    func testNativeAxes() throws {
        // 数字在下、左，刻度朝上、右，一级网格，一格 10 毫米
        let flags: UInt16 = 2 << 4 | 1 << 6 | 1 << 8, unit = WsdStyles.unitsPerPoint
        let (f, issues) = try axes(x: (flags, 40, 10000), y: (flags, 4000, 10000))
        XCTAssertTrue(issues.isEmpty && f.isPartial == nil, "能改")
        let link = try XCTUnwrap(f.links?.first)
        XCTAssertEqual(link.unit, 4000 / unit, accuracy: 0.01)
        XCTAssertEqual(f.shapes.map(\.kind), [.path, .path, .arrow, .arrow])
        XCTAssertTrue(f.elements.allSatisfy { $0.group == link.group })
        XCTAssertEqual(f.shapes[3].points[0], [link.origin[0] - 13000 / unit, link.origin[1]])
        XCTAssertEqual(f.shapes[3].color, "#D93333")
        // 离端点太近的 -3、3 不写
        XCTAssertEqual(Set((f.texts ?? []).map { $0.paragraphs[0].plainText }), ["−2", "−1", "1", "2", "O", "x", "y"])
        XCTAssertTrue(link.sketch.contains("\"showGrid\":true") && link.sketch.contains("\"xMax\":3.5") && link.sketch.contains("\"yMin\":-2.25"))
    }

    func testNativeAxesOfPi() throws {
        // 单位 π、一格 π/2：间距小于 400 时另乘 π/2
        let flags: UInt16 = 1 << 1 | 2 << 4 | 1 << 8, plain: UInt16 = 2 << 4 | 1 << 8
        let (f, _) = try axes(x: (flags, 40, 0x8001_0002), y: (plain, 40, 10000), names: ["", "t", "s"])
        let texts = (f.texts ?? []).map { $0.paragraphs[0] }
        XCTAssertTrue(texts.contains { $0.content.contains { if case .fraction(let a, let b, _) = $0 { a.map(\.plainText).joined() == "π" && b.map(\.plainText).joined() == "2" } else { false } } })
        XCTAssertFalse(texts.contains { $0.plainText == "O" })
        let link = try XCTUnwrap(f.links?.first)
        XCTAssertEqual(link.unit, 4000 / WsdStyles.unitsPerPoint, accuracy: 0.01)
        XCTAssertTrue(link.sketch.contains("\"tickText\":\"\\\\frac{\\\\pi}{2}\""), link.sketch)
        // 横纵不一样长、反向的照样画，只是不能当坐标轴改
        let uneven = try axes(x: (plain, 40, 10000), y: (plain, 40, 20000)).0
        XCTAssertNil(uneven.links)
        XCTAssertGreaterThan(uneven.shapes.count, 2)
        XCTAssertNil(try axes(x: (plain | 1, 40, 10000), y: (plain, 40, 10000)).0.links)
    }

    /// 对照真 EE 的画面：正多边形的个数多算一个；封闭路径自动连上最后一条；组合末尾的矩阵不起作用
    /// 刻度从原点数，离两头不到 5 mm 的不画；高低、数字、弹簧的折数都照 EE 2.0.8
    func testMarksLikeEE() throws {
        func marks(_ kind: UInt16, _ points: [(Double, Double)], _ numbers: [Double], _ flag: UInt16 = 0) -> WsdMarks? {
            var s = WsdSegment(kind: kind, points: points.map { .init(x: $0.0, y: $0.1) })
            (s.numbers, s.flag) = (numbers, flag)
            return WsdMarks(s)
        }
        func heights(_ flag: UInt16) -> [Double] { marks(0x5002, [(10000, 5000), (1000, 21000)], [400, 400], flag)?.lines.map { $0[1].y - $0[0].y } ?? [-1] }
        XCTAssertEqual(heights(1), [400, 400, 400, 400])
        XCTAssertEqual(heights(0), [])
        XCTAssertEqual(heights(5).count, 40)
        XCTAssertEqual(heights(9).filter { $0 == 200 }.count, 4)
        XCTAssertEqual(heights(13).filter { $0 == 300 }.count, 4)
        XCTAssertEqual(marks(0x600a, [(0, 0), (-8000, 8000)], [0, 400, 3, 50])?.labels.map(\.text), ["−0.9", "−0.4", "0", "0.5", "1"])
        XCTAssertEqual(marks(0x600b, [(0, 0), (-8000, 8000)], [0, 400, 0, 100])?.labels.map(\.text), ["2", "1", "0", "−1", "−2"])
        // 弧线刻度总是顺时针数，两头对调也一样
        let arc = [(-3000.0, 0.0), (0, -3000), (3000, 0)]
        XCTAssertEqual(marks(0x6009, arc, [500, 10], 5)?.lines, marks(0x6009, arc.reversed(), [500, 10], 5)?.lines)
        // 弹簧 3 圈：两头各一段引线，中间 6 个折点
        XCTAssertEqual(marks(0x410b, [(0, 0), (10000, 0)], [600, 800, 3])?.lines.first?.count, 10)
        // 半虚椭圆：上半边一条、下半边一条实线
        let half = marks(0x4a8a, [(0, 0), (4000, 2000)], [])
        XCTAssertTrue(half?.curves.first?.allSatisfy { $0.y <= 1000.001 } == true && half?.solids.first?.allSatisfy { $0.y >= 999.999 } == true)
        // 表面：带子在弧里还是弧外
        let bent = [(0.0, 0.0), (3000, -1000), (6000, 0)]
        func top(_ flag: UInt16) -> Double { marks(0x480f, bent, [500], flag)?.region.joined().map(\.y).min() ?? 0 }
        XCTAssertLessThan(top(0), top(1) - 400)
        // 复杂表面：直角拐弯处带子的内角、外角都接得上
        let steps = [(0.0, 0.0), (3000, 0), (3000, 3000)]
        XCTAssertTrue(marks(0x4c0e, steps, [500], 0)?.region.joined().contains { hypot($0.x - 2500, $0.y - 500) < 1e-6 } == true)
        XCTAssertEqual(marks(0x4c0e, steps, [500], 1)?.region.joined().map(\.x).max() ?? 0, 3500, accuracy: 1e-6)
        XCTAssertEqual(marks(0x6010, [(0, 0), (4000, 0)], [100], 1)?.lines.map { $0[0].y }, [-500, 500])
        XCTAssertNil(marks(0x4701, bent, []))
        XCTAssertNil(marks(0x5001, [], []))
        // 环：0 三角形、2 五边形、4 也是六边形；0x20 换一头画，环就到了另一侧
        XCTAssertEqual([0x40, 0x42, 0x43, 0x44, 0x45].map { marks(0x6010, [(0, 0), (2500, 0)], [100], $0)?.lines[0].count }, [4, 6, 7, 7, 9])
        XCTAssertEqual(marks(0x6010, [(0, 0), (2500, 0)], [100], 0x40)?.lines[0][2].y ?? 0, -2165, accuracy: 1)
        XCTAssertEqual(marks(0x6010, [(0, 0), (2500, 0)], [100], 0x60)?.lines[0][2].y ?? 0, 2165, accuracy: 1)
        XCTAssertEqual(marks(0x6010, [(0, 0), (4000, 0)], [100], 17)?.lines[1], [.init(x: 500, y: -1000), .init(x: 3500, y: -1000)])
        // 光线：平常只有分出来的点上有箭头，最高位为 1 时小段末尾都有
        XCTAssertEqual([0, 1, 3, 0x80, 0x82].map { marks(0x5004, bent, [], $0)?.arrows.count }, [1, 2, 6, 2, 6])
        // 发散体和同心圆：最后一个数是里圈的半径，两个半径哪个大都行
        XCTAssertEqual(marks(0x5005, [(0, 0)], [3000, 0, 0, 8, 1500], 1)?.arrows.first, [.init(x: 0, y: -3000), .init(x: 0, y: -1500)])
        XCTAssertEqual([(2000.0, 400.0, 1000.0), (2000, 300, 500), (1000, 300, 2000), (2000, 400, 100)].map { marks(0x6003, [(0, 0)], [$0.0, 0, 0, $0.1, $0.2], 1)?.curves.count }, [4, 6, 5, 5])
        // 火柴人：头在胯的正上方；四肢直的只有折线，圆的是曲线
        let turns = [0.0, 0, 0, 2.5, -0.5, -2.5, 0.5, 3, 0, -3, 0, -1.047, 1.047], sizes = [300.0, 400, 500, 550, 600, 550, 600, 650, 650, 650, 650, 250, 250]
        let man = marks(0x600e, [(0, 0)], [0, 4000] + turns + sizes)
        XCTAssertEqual(man?.dots.first?.at.y ?? 0, -1614, accuracy: 2)
        XCTAssertEqual(man?.dots.first?.radius ?? 0, 384, accuracy: 1)
        XCTAssertEqual([0, 0x0100_0000, 0x0300_0000].map { marks(0x600e, [(0, 0)], [$0, 4000] + turns + sizes)?.curves.count }, [1, 5, 5])
        XCTAssertNil(marks(0x600e, [(0, 0)], [0, 4000]))
        // 坏文件里离谱的数不能让程序停不下来或者崩掉
        for n: Double in [.infinity, -.infinity, .nan, 1e30, -1e30] {
            for kind: UInt16 in [0x5005, 0x6003] { for flag: UInt16 in [0, 1] { _ = marks(kind, [(0, 0)], [2000, n, 0, 8, 100], flag); _ = marks(kind, [(0, 0)], [2000, 0, 1, 8, n], flag) } }
            _ = marks(0x600e, [(0, 0)], [0, 4000] + Array(repeating: n, count: 26))
        }
    }

    /// 标注的线、箭头、文字的位置都对照 EE 2.0.8 导出的 PDF。单位 1/400 毫米，字宽按每个数字半个字算
    func testDimensionsLikeEE() throws {
        func text(_ s: String) -> WsdBox { var line = WsdLine(); line.atoms = s.utf16.map { .char($0, font: 0) }; return WsdBox(lines: [line]) }
        func measure(_ box: WsdBox) -> (width: Double, height: Double, size: Double) { (Double(box.lines[0].atoms.count) * 740.85, 1303.9, 1481.7) }
        func item(_ s: String, to x: Double, _ level: Double = 0, _ y: Double = 0) -> WsdDimension.Item { .init(box: text(s), place: .init(), end: .init(x: x, y: y), level: level) }
        func draw(_ kind: UInt16, _ points: [(Double, Double)], _ numbers: [Double] = [], _ d: WsdDimension, _ options: UInt32 = 0x280050) throws -> WsdDimensionDrawing {
            var s = WsdSegment(kind: kind, points: points.map { .init(x: $0.0, y: $0.1) }), style = WsdStyles.Dimension()
            (s.numbers, s.dimension, style.options) = (numbers, d, options)
            return try XCTUnwrap(WsdDimensionDrawing(s, style: style, measure: measure))
        }
        func row(_ width: Double, _ s: String, _ options: UInt32 = 0x280050) throws -> WsdDimensionDrawing { try draw(0x8001, [(0, 0)], [], WsdDimension(items: [item(s, to: width, -3000)]), options) }
        // 够宽：文字在正中，线到两头；界线从点外 252 起，超出标注线 500
        var d = try row(9000, "225")
        XCTAssertEqual(d.labels[0].at.x, 4500)
        XCTAssertEqual(d.labels[0].at.y, -3760, accuracy: 1)
        XCTAssertEqual(d.sides, [[.init(x: 0, y: -3500), .init(x: 0, y: -252)], [.init(x: 9000, y: -3500), .init(x: 9000, y: -252)]])
        XCTAssertEqual(d.heads.map { $0[0].x }, [0, 9000])
        XCTAssertEqual(d.lines[0][0].x, 738, accuracy: 1)
        // 窄一些：文字移到外面；再窄：箭头翻到外面；都放不下：都到外面，线接到文字下面
        d = try row(3200, "8")
        XCTAssertEqual(d.labels[0].at.x, 3200 + 592 + 370, accuracy: 2)
        d = try row(2400, "6")
        XCTAssertEqual(d.labels[0].at.x, 1200)
        XCTAssertEqual(d.lines[0].last?.x ?? 0, -1792, accuracy: 2)
        d = try row(2000, "555")
        XCTAssertEqual(d.labels[0].at.x, 2000 + 1792 + 1111, accuracy: 2)
        XCTAssertEqual(d.lines[1].last?.x ?? 0, 2000 + 1792 + 2222.5, accuracy: 3)
        // 断开标注线放中间、靠起点、不画界线和标注线
        d = try row(8000, "32", 0x280000)
        XCTAssertEqual(d.lines.map { $0[1].x.rounded() }, [3074, 4926])
        XCTAssertEqual(d.labels[0].at.y, -3000)
        XCTAssertEqual(try row(8000, "32", 0x280051).labels[0].at.x, 1792 + 741, accuracy: 2)
        d = try row(8000, "32", 0x280f50)
        XCTAssertTrue(d.sides.isEmpty && d.lines.isEmpty && d.heads.isEmpty)
        // 同一层接着标、另起一层、从中间一点往外再标
        var first = item("10", to: 4000, 40000, 42000), child = item("12", to: 9000, -1500, 42000)
        first.next = [item("15", to: 10000, 0, 42000)]
        d = try draw(0x8001, [(0, 42000)], [], WsdDimension(items: [first, item("25", to: 10000, -1600, 42000)]))
        XCTAssertEqual(d.lines.map { $0[0].y }, [40000, 40000, 38400])
        XCTAssertEqual(d.labels[0].at.x, -592 - 741, accuracy: 2)
        first.next = []; child.next = []; first.children = [child]
        d = try draw(0x8001, [(0, 42000)], [], WsdDimension(items: [first]))
        XCTAssertEqual(d.lines.last?[0].y, 38400, "层高按样式的间隔取整")
        XCTAssertEqual(d.sides[1][0].y, 37900, "界线画到最外面一层")
        // 接着标的地方挤不下箭头时换成圆点
        var narrow = item("5", to: 2000, -3000)
        narrow.next = [item("5", to: 4000)]
        d = try draw(0x8001, [(0, 0)], [], WsdDimension(items: [narrow]))
        XCTAssertEqual(d.dots, [.init(x: 2000, y: -3000), .init(x: 2000, y: -3000)])
        XCTAssertEqual(d.heads.count, 2)

        // 角度：从 0.5 顺时针到 2，半径 4000
        var turn = WsdDimension.Item(box: text("86"), place: .init(), end: .init(x: 2, y: 1000), isForward: true, level: 4000)
        d = try draw(0x8002, [(0, 0)], [], WsdDimension(angle: 0.5, radius: 1000, items: [turn]))
        XCTAssertEqual(d.labels[0].turn, 1.25)
        XCTAssertEqual(hypot(d.labels[0].at.x, d.labels[0].at.y), 4760, accuracy: 1)
        XCTAssertEqual(hypot(d.sides[0][0].x, d.sides[0][0].y), 1252, accuracy: 1)
        turn.isForward = false
        XCTAssertEqual(try draw(0x8002, [(0, 0)], [], WsdDimension(angle: 0.5, radius: 1000, items: [turn])).labels[0].turn, 1.25 - .pi, accuracy: 1e-9)

        // 半径：文字在圆外、圆里，小圆的箭头从外面指进来；直径从另一头开始
        let one = WsdDimension(boxes: [text("30")])
        d = try draw(0x8007, [], [0, 0, 3000, 5000, 0], one)
        XCTAssertEqual(d.lines[0].map { $0.x.rounded() }, [0, 6482])
        XCTAssertEqual(d.heads[0][0].x, 3000)
        XCTAssertGreaterThan(d.heads[0][0].x, d.heads[0][1].x)
        d = try draw(0x8007, [], [0, 0, 3000, 1500, 0], one)
        XCTAssertLessThan(d.heads[0][0].x, d.heads[0][1].x)
        XCTAssertEqual(try draw(0x8006, [], [0, 0, 3000, 5000, 0], one).heads.count, 2)
        // 引线：线不够长时加长到盖住文字；两行字一上一下
        d = try draw(0x8009, [(0, 3000), (3000, 0), (4000, 0)], [], WsdDimension(boxes: [text("12345"), text("1")]))
        XCTAssertEqual(d.lines[0].last?.x ?? 0, 3000 + 3704 + 740, accuracy: 3)
        XCTAssertLessThan(d.labels[0].at.y, 0); XCTAssertGreaterThan(d.labels[1].at.y, 0)
        // 序号的圈、括号、接触关系，折线中间写字
        XCTAssertEqual(try draw(0x8004, [(0, 0), (2000, -2000)], [3], one).curves.count, 1)
        d = try draw(0x800b, [(0, 0), (8000, 0)], [1000, 0], one)
        XCTAssertEqual(d.curves[0].last, .init(x: 4000, y: 1000))
        XCTAssertEqual(d.labels[0].at.y, 1740, accuracy: 1)
        d = try draw(0x800d, [], [0, 0, 0], one)
        XCTAssertEqual(d.bars.count, 1); XCTAssertTrue(d.heads.isEmpty)
        d = try draw(0x8003, [(0, 3000), (0, 0), (7000, 0), (7000, 4000)], [1], one, 0x280000)
        XCTAssertEqual(d.lines.count, 2)
        XCTAssertEqual(d.heads.count, 2)
        // 损坏的文件里数值可能乱七八糟，不能崩
        // 角度大得离谱时也要停得下来
        let kinds: [UInt16] = [0x8001, 0x8002, 0x8003, 0x8004, 0x8006, 0x8007, 0x8009, 0x800a, 0x800b]
        for n: Double in [0, .infinity, .nan, 1e30] {
            for kind in kinds {
                var s = WsdSegment(kind: kind, points: [.init(x: n, y: 0), .init(x: 0, y: n)])
                s.numbers = kind == 0x8003 || kind == 0x8004 ? [2] : [n, n, n, n, n]
                s.dimension = WsdDimension(angle: n, radius: n, items: [item("1", to: n, n)], boxes: [text("1")])
                _ = WsdDimensionDrawing(s, style: .init(), measure: measure)
                s.dimension = WsdDimension(angle: n, radius: 1000, items: [item("1", to: 1, 3000)], boxes: [])
                _ = WsdDimensionDrawing(s, style: .init(), measure: measure)
            }
        }
    }

    /// 标注一层套一层的读法：从一点往外再标的几项也各有自己的层高
    func testDimensionBytes() throws {
        var out: [UInt8] = []
        func u8(_ v: UInt8) { out.append(v) }
        func u16(_ v: UInt16...) { for x in v { out += [UInt8(x & 255), UInt8(x >> 8)] } }
        func i32(_ v: Int32...) { for x in v { for k in 0..<4 { out.append(UInt8(truncatingIfNeeded: x >> Int32(8 * k))) } } }
        func item(_ x: Int32) { u16(8, 1, 0, 0x4d); i32(1); u16(0x35, 1, 0x4d, 0, 0xffff, 0); i32(0, 0, x, 0) }
        u16(0x3e00, 0, 0, 0xffff, 0x8001); u8(0); u16(1); i32(0, 0); u16(7); i32(0); u8(1)
        item(4000); u8(1)
        item(9000); u8(0); i32(-1600); u8(0)
        i32(-3000); u8(1)
        item(6000); u8(0)
        let bytes = out
        var r = WsdReader(Data(bytes))
        r.version = 0x2000331
        try r.skip(2)
        let d = try XCTUnwrap(r.shape(0x3e00).paths[0][0].dimension), first = try XCTUnwrap(d.items.first)
        XCTAssertEqual(r.position, bytes.count)
        XCTAssertEqual(d.style, 7)
        XCTAssertEqual([first.level, first.end.x], [-3000, 4000])
        XCTAssertEqual([first.children[0].level, first.children[0].end.x], [-1600, 9000])
        XCTAssertEqual(first.next[0].end.x, 6000)
    }

    /// 栅格存进 .wsd 再读回来：样式、视角、起点都在；EE 新画布的样子不另外记
    func testGridRoundTrip() throws {
        var document = Document(name: "新", styles: ParagraphStyleTable())
        var figure = Figure(width: 200, height: 120, shapes: [.init(kind: .rect, points: [[20, 20], [180, 100]], width: 0.6, color: "#000000")])
        document.paragraphs = [body([.figure("a")])]
        var low = FigureGrid(style: .mesh)
        low.corner = 3
        let grids: [FigureGrid?] = [nil, low, FigureGrid(style: .none), .init(style: .mesh), .init(style: .dots, view: .isoRight), .init(style: .lines, view: .cabinetTop, origin: [10, 5])]
        for grid in grids {
            figure.grid = grid
            document.figures = ["a": figure]
            let back = try XCTUnwrap(Document.wsd(document.wsdData(map: map), name: "", map: map).figures.values.first)
            let old = grid ?? .standard, new = back.grid ?? .standard
            XCTAssertEqual(new.style, old.style); XCTAssertEqual(new.view, old.view)
            XCTAssertEqual(new.corner, old.corner)
            if old.origin == nil { XCTAssertNil(new.origin); continue }
            // 图会裁到图形四周，格子和图形的相对位置不变（每 20 毫米重复一次）
            let a = old.origin ?? [0, 0], b = new.origin ?? [0, 0], corner = back.elements[0].bounds
            for i in 0..<2 {
                let before: Double = a[i] - 20, after: Double = b[i] - corner[i]
                let turns = (after - before) / (20 * FigureGrid.millimeter)
                XCTAssertEqual(turns, turns.rounded(), accuracy: 0.001)
            }
        }
        // 格点：正视每毫米一点；斜的格子落在两个方向的整数毫米上；挪动以后跟着走
        let mm = FigureGrid.millimeter
        for (a, b) in zip(FigureGrid().nearest([10, 10]), [4 * mm, 4 * mm]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        let q = FigureGrid(view: .isoTop).nearest([3 * mm + 0.2, 0.5 * mm])
        XCTAssertEqual(q[0], 3 * mm, accuracy: 1e-9); XCTAssertEqual(q[1], 0.5 * mm, accuracy: 1e-9)
        // 40 × 30 毫米里各组线的条数，对照 EE 画面：斜的视角有第三组浅线，同一处不重复画
        func counts(_ style: FigureGrid.Style, _ view: FigureGrid.View, _ zoom: Double = 1) -> [Int] { let g = FigureGrid(style: style, view: view); return g.rules(zoom: zoom).map { g.lines($0, width: 40 * mm, height: 30 * mm).count } }
        XCTAssertEqual(counts(.lines, .front), [3, 4, 4, 5])
        XCTAssertEqual(counts(.mesh, .front), [12, 16, 4, 5])
        XCTAssertEqual(counts(.mesh, .front, 2), [24, 3, 32, 4, 4, 5])
        XCTAssertEqual(counts(.lines, .isoTop), [5, 5, 5, 4, 4])
        XCTAssertEqual(counts(.lines, .isoRight), [5, 5, 4, 5, 4])
        XCTAssertEqual(counts(.lines, .cabinetTop), [3, 9, 6, 4])
        XCTAssertEqual(counts(.lines, .cabinetSide), [4, 7, 6, 5])
        XCTAssertEqual(counts(.lines, .front, 0.4), [])
        XCTAssertEqual(FigureGrid(style: .dots, view: .cabinetTop).points(every: 1, width: 4 * mm, height: 3 * mm).count, 20)
        var moved = FigureGrid()
        moved.move(3, 4)
        XCTAssertNil(moved.origin, "从版心铺起的不跟着图走")
        // 版心在图里的位置：左上角和右下角铺起
        XCTAssertEqual(moved.placed(on: [-3, 4, 97, 204]).origin!, [20 * mm - 3, 4].map { ($0 * 1000).rounded() / 1000 })
        moved.corner = 3
        XCTAssertEqual(moved.placed(on: [-3, 4, 97, 204]).origin!, [97 - 20 * mm, 204 - 60 * mm].map { ($0 * 1000).rounded() / 1000 })
        moved.origin = [1, 1]
        moved.move(3, 4)
        XCTAssertEqual(moved.origin, [4, 5])
    }

    func testShapesLikeEE() throws {
        var work = WsdImport(file: try WsdFile(sample().data()), map: map, stamp: 0)
        func path(_ flags: UInt32, _ segments: [WsdSegment], _ change: (inout WsdShape) -> Void = { _ in }) -> String {
            var canvas = WsdCanvas(), shape = WsdShape(kind: 0x330f)
            (shape.flags, shape.stroke, shape.width, shape.paths) = (flags, 0xff00_0000, 80, [segments])
            change(&shape)
            canvas.shapes = [shape]
            return work.figure(canvas, name: "图", isAnchored: true).shapes.first?.path ?? ""
        }
        func corners(_ path: String) -> Int { path.split(separator: " ").filter { Double($0) != nil }.count / 2 }
        var pentagon = WsdSegment(kind: 0x4286)
        (pentagon.flag, pentagon.points, pentagon.numbers) = (6, [.init(x: 4000, y: 4000)], [0, 2000])
        XCTAssertEqual(corners(path(0x0407_10cf, [pentagon])), 5)
        let bent = [WsdPoint(x: 0, y: 0), .init(x: 4000, y: 0), .init(x: 4000, y: 3000)]
        for kind in [0x4701, 0x4702] as [UInt16] {
            let segment = WsdSegment(kind: kind, points: bent)
            XCTAssertEqual(path(0x0407_10cf, [segment]).last, "Z")
            XCTAssertNotEqual(path(0x0407_00ff, [segment]).last, "Z")
        }
        // 同组后一段的起点不算数
        let parts = [WsdSegment(kind: 0x4702, points: bent), WsdSegment(kind: 0x4701, points: [.init(x: 9000, y: 9000), .init(x: 0, y: 3000)])]
        XCTAssertEqual(corners(path(0x0407_10cf, parts)), 4)
        XCTAssertEqual(path(0x0407_10cf, parts).filter { $0 == "M" || $0 == "Z" }, "MZ")
        // 几组各自封口，字母前面有空格才读得出来
        let two = path(0x0407_10cf, []) { $0.paths = [[parts[0]], [WsdSegment(kind: 0x4702, points: bent.map { .init(x: $0.x + 9000, y: $0.y) })]] }
        XCTAssertEqual(corners(two), 6)
        XCTAssertTrue(two.contains("Z M"))
        let plain = path(0x0407_10cf, [WsdSegment(kind: 0x4702, points: bent)])
        XCTAssertEqual(path(0x0407_0407, [WsdSegment(kind: 0xb001)]) { group in
            var child = WsdShape(kind: 0x330f)
            (child.flags, child.stroke, child.width, child.paths) = (0x0407_10cf, 0xff00_0000, 80, [[WsdSegment(kind: 0x4702, points: bent)]])
            (group.kind, group.children, group.matrix) = (0x3008, [child], WsdMatrix(a: 2, d: 2, x: 900))
        }, plain)
    }

    /// 编号留空默认 20（0.20 em）省略 extra 字节，显式 0.0 写出 extra = 0，且中文编号保留配套西文字体
    func testBulletDefaultGapAndLatinFont() throws {
        func roundtrip(_ gap: Double, prefix: String = "第", suffix: String = "讲") throws -> (Paragraph, WsdStyles.Bullet) {
            var doc = Document(name: "编号", styles: ParagraphStyleTable())
            var s = ParagraphStyle()
            s.numberFormat = NumberFormat(numerals: .arabic, prefix: prefix, suffix: suffix)
            s.numberFormat.gap = gap
            var p = Paragraph(kind: .body, content: [.text("甲乙", .normal)], style: s)
            p.item = .number
            doc.paragraphs = [p]
            let data = try doc.wsdData(map: map)
            let file = try WsdFile(data)
            let restored = try Document.wsd(data, name: "编号", map: map)
            let bullet = try XCTUnwrap(file.styles.bullets.values.first { $0.prefix == prefix && $0.suffix == suffix })
            return (restored.paragraphs[0], bullet)
        }
        let (p20, b20) = try roundtrip(0.2)
        XCTAssertNil(b20.extra, "0.20 em 为 EE 默认值，应省略 0x10/extra 字节")
        XCTAssertEqual(p20.style.numberFormat.gap, 0.2, accuracy: 0.001)
        XCTAssertEqual(p20.style.numberFont?.latinFont, "Times New Roman", "含汉字编号也应保留西文字体")

        let (p0, b0) = try roundtrip(0.0)
        XCTAssertEqual(b0.extra, 0, "显式 0.0 应写出 extra = 0")
        XCTAssertEqual(p0.style.numberFormat.gap, 0.0, accuracy: 0.001)

        let (p50, b50) = try roundtrip(0.5)
        XCTAssertEqual(b50.extra, 50)
        XCTAssertEqual(p50.style.numberFormat.gap, 0.5, accuracy: 0.001)
    }

    /// 07b：超栏宽浮动图导出时仅缩放图内图形，不缩放页面空间 offset；带文字画布缩放/旋转后包围盒与非绕排 canvasInset 保持一致
    func testWideFloatAndScaledTextCanvasRoundTrip() throws {
        var doc = Document(name: "宽图与缩放", styles: ParagraphStyleTable())
        var wide = Figure(width: 520, height: 90, shapes: [.init(kind: .rect, points: [[2, 2], [518, 88]], width: 0.8, color: "#E02020")])
        (wide.offset, wide.side, wide.wraps) = ([-453.54, 8.0], .right, true)

        var labeled = Figure(width: 120, height: 80, shapes: [.init(kind: .rect, points: [[4, 4], [116, 76]], width: 0.8, color: "#E02020")])
        (labeled.offset, labeled.side, labeled.isInFront) = ([-10.0, 6.0], .right, true)
        var ts = ParagraphStyle(); ts.size = 10.5
        labeled.texts = [
            .init(frame: [60, 24], paragraphs: [Paragraph(kind: .body, content: [.text("标AB", .normal)], style: ts)], pin: [0.5, 0.5], layer: 1),
            .init(frame: [12, 46, 70, 24], paragraphs: [Paragraph(kind: .body, content: [.text("框内文字", .normal)], style: ts)], layer: 1),
        ]
        var els = labeled.elements
        let scale = FigureTransform.scale(1.3, 1.3, around: [60, 40])
        for i in els.indices { els[i].apply(scale) }
        labeled.elements = els
        let scaled = try XCTUnwrap(labeled.fitted())

        doc.figures = ["wide": wide, "scaled": scaled]
        doc.paragraphs = [body([.figure("wide"), .text("宽图", .normal)]), body([.figure("scaled"), .text("缩放图", .normal)])]
        let data = try doc.wsdData(map: map)
        let restored = try Document.wsd(data, name: "宽图与缩放", map: map)
        func firstFigureName(in p: Paragraph) -> String? {
            for item in p.content { if case .figure(let n) = item { return n } }
            return nil
        }
        let wName = try XCTUnwrap(firstFigureName(in: restored.paragraphs[0]))
        let sName = try XCTUnwrap(firstFigureName(in: restored.paragraphs[1]))
        let wBack = try XCTUnwrap(restored.figures[wName])
        let sBack = try XCTUnwrap(restored.figures[sName])

        // 宽图缩放回栏宽内，页面空间 offset 仅加上缩放后的内容内缩（2 * scale），不被整体乘小
        let fitScale = (doc.page.width - doc.page.left - doc.page.right) * 72 / 25.4 / 520.0
        XCTAssertLessThan(wBack.width, 460)
        XCTAssertEqual(wBack.offset![0], -453.54 + 2 * fitScale, accuracy: 0.2)
        XCTAssertEqual(wBack.offset![1], 8.0 + 2 * fitScale, accuracy: 0.2)

        // 非绕排（0xD 浮于上方）也应返回有效的 canvasInset；读回宽度为缩放后内容紧致宽 112 * 1.3 = 145.6
        let inset = restored.source?.canvasInset(for: sName, figure: sBack)
        XCTAssertNotNil(inset)
        XCTAssertEqual(sBack.isInFront, true)
        XCTAssertEqual(sBack.texts?.count, 2)
        XCTAssertEqual(sBack.width, 112 * 1.3, accuracy: 0.5)
    }

    /// 09：完整 .wsd 文件尾边界保护（总长错、尾标志错、缺尾、尾前/尾后含未知数据）均保持可读但拒绝写回，且原始字节不被静默截断；.ssf 不受 2.0 文件尾规则影响
    func testFileEndingReadOnlyProtection() throws {
        var blank = sample()
        blank.version = 0x2000837
        let valid = blank.data()

        // 合法 2.0.8.55 可读可写
        let okDoc = try open(valid)
        XCTAssertEqual(okDoc.source?.file.ending, .lengthMarker)
        XCTAssertEqual(okDoc.source?.canWrite, true)
        XCTAssertEqual(try okDoc.wsdData(), valid)

        // 构造 5 种异常 / 未知尾部：
        // 1. 总长错误
        var badLen = [UInt8](valid); badLen[badLen.count - 8] ^= 0x55
        // 2. 尾标志不是 0xFFFFFFFF
        var badMark = [UInt8](valid); badMark.replaceSubrange((badMark.count - 4)..., with: [0x78, 0x56, 0x34, 0x12])
        // 3. 缺少 8 字节尾
        let noTail = [UInt8](valid.dropLast(8))
        // 4. 合法 8 字节尾之后追加 16 字节未知数据
        var extraAfter = [UInt8](valid)
        extraAfter += [0xde, 0xad, 0xbe, 0xef, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        // 5. 合法 8 字节尾之前插入 16 字节未知块（且更新总长，模拟未来小版本新增尾部结构）
        var extraBefore = [UInt8](valid.dropLast(8))
        extraBefore += [0xca, 0xfe, 0xba, 0xbe, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        var w = WsdWriter(version: 0x2000837); w.u32(UInt32(extraBefore.count + 8)); w.u32(0xffff_ffff)
        extraBefore += w.bytes

        let cases: [(String, [UInt8], WsdFile.Ending, Int)] = [
            ("badLen", badLen, .extra(8), 8),
            ("badMark", badMark, .extra(8), 8),
            ("noTail", noTail, .none, 0),
            ("extraAfter", extraAfter, .extra(24), 24),
            ("extraBefore", extraBefore, .extra(24), 24),
        ]
        for (label, raw, expectedEnding, expectedLeftover) in cases {
            let data = Data(raw)
            let doc = try open(data)
            let src = try XCTUnwrap(doc.source, label)
            XCTAssertEqual(src.file.ending, expectedEnding, label)
            XCTAssertEqual(src.file.leftover, expectedLeftover, label)
            XCTAssertFalse(src.canWrite, "\(label) 应为只读，避免静默截断或误改总长")
            XCTAssertTrue(src.notes.contains { $0.contains("文件末尾") }, "\(label) 应给出可读提示")
            XCTAssertEqual(src.data, data, "\(label) 原始字节应完整保留")
            XCTAssertThrowsError(try doc.wsdData(), "\(label) 写回 .wsd 应被拒绝") { err in
                if case WsdWriteError.unwritable = err { return }
                XCTFail("\(label) 期望 WsdWriteError.unwritable，实际为 \(err)")
            }
        }

        // .ssf 样式表文件不带 2.0 文档尾，仍可正常往返
        let ssf = try okDoc.styles.ssf(map: map)
        let ssfBack = try ParagraphStyleTable.ssf(ssf, map: map)
        XCTAssertEqual(ssfBack.resolve(StyleFeature(kind: .body)).size, okDoc.styles.resolve(StyleFeature(kind: .body)).size)
    }

    /// 10 号清单：小号、斜分式、紧凑/无线及嵌套分式在重编辑、新建与 EE 瞬态 0x100 清理后的标志保留与对象树核对
    func testFractionVariantsRoundTripAndReEdit() throws {
        func run(_ s: String, font: UInt16 = 1) -> [WsdAtom] { s.utf16.map { .char($0, font: font) } }
        func box(_ flags: UInt16, _ atoms: [WsdAtom]) -> WsdBox {
            var line = WsdLine(font: 1); line.atoms = atoms
            return WsdBox(flags: flags, lines: [line], tail: [0xff, 0xff, 0xc8, 0])
        }
        func frac(_ flags: UInt16, _ bf: [UInt16], _ n: [WsdAtom], _ d: [WsdAtom]) -> WsdAtom {
            var o = WsdObject(kind: WsdKind.fraction); (o.marker, o.font, o.flags) = (8, 1, flags)
            o.boxes = [box(bf[0], n), box(bf[1], d)]
            return .object(o)
        }
        func lineOf(_ atoms: [WsdAtom]) -> WsdLine {
            var l = WsdLine(); (l.font, l.style, l.leading, l.minimumHeight, l.atoms) = (0, 1, 50, 150, atoms); return l
        }

        var blank = WsdBlank()
        var f1 = WsdStyles.Font(family: 3); f1.size = 1200; f1.effects = 0x60002
        blank.fonts[1] = f1
        // 依次覆盖：小号(8005)、小号(8015)、紧凑(0020/0014)、无线(0004)、旧无线(0030/0000)、错位斜(0001)、小错位斜(0011)、行内斜(0002)、小行内斜(0012)、嵌套 EE 瞬态 0x0100(0005)
        blank.lines = [
            lineOf([frac(0x0010, [0x8005, 0x8005], run("a"), run("b"))]),
            lineOf([frac(0x0010, [0x8015, 0x8015], run("1"), run("2"))]),
            lineOf([frac(0x0020, [0x0014, 0x0014], run("a"), run("b"))]),
            lineOf([frac(0x0004, [0x0010, 0x0010], run("n"), run("k"))]),
            lineOf([frac(0x0030, [0x0000, 0x0000], run("n"), run("k"))]),
            lineOf([frac(0x0001, [0x0000, 0x0000], run("a"), run("b"))]),
            lineOf([frac(0x0011, [0x8015, 0x8015], run("a"), run("b"))]),
            lineOf([frac(0x0002, [0x0000, 0x0000], run("a"), run("b"))]),
            lineOf([frac(0x0012, [0x8015, 0x8015], run("a"), run("b"))]),
            lineOf([frac(0x0000, [0x0010, 0x0010], [frac(0x0100, [0x0005, 0x0005], run("a"), run("b"))], run("c"))]),
        ]
        var raw = blank.data()
        // 同步测试 fontSettings 0x88 标志与缩放表解析（0xdd65）
        let needle = Data([0x65, 0x05, 0x00, 0x00, 0x14, 0x00])
        raw.replaceSubrange(try XCTUnwrap(raw.range(of: needle)), with: Data([0x65, 0xdd, 0x00, 0x00, 0x14, 0x00]))

        var doc = try open(raw)
        let src = try XCTUnwrap(doc.source)
        XCTAssertEqual(src.mathLook.flags, 0xdd65)
        XCTAssertEqual(src.mathLook.small.first, 80)
        XCTAssertEqual(src.mathLook.small.second, 90)

        // 校验导入的 FractionStyle（0x0100 瞬态位应被屏蔽为 nil；旧 0x0030 子框 0000 仅无线不缩 60%）
        let expectedStyles: [FractionStyle?] = [
            FractionStyle(scale: .small),
            FractionStyle(scale: .small),
            FractionStyle(scale: .compact),
            FractionStyle(isBarless: true),
            FractionStyle(isBarless: true),
            FractionStyle(kind: .beveled),
            FractionStyle(kind: .beveled, scale: .small),
            FractionStyle(kind: .slash),
            FractionStyle(kind: .slash, scale: .small),
            nil,
        ]
        for (i, want) in expectedStyles.enumerated() {
            guard case .fraction(_, _, let got)? = doc.paragraphs[i].content.first else { return XCTFail("row \(i)") }
            XCTAssertEqual(got, want, "import style row \(i)")
        }
        // 第 9 行内层瞬态 0x0100 应导入为默认普通分式（nil），不被误判成显式小号
        if case .fraction(let num, _, nil)? = doc.paragraphs[9].content.first, case .fraction(_, _, let innerStyle)? = num.first {
            XCTAssertNil(innerStyle)
        } else { XCTFail("nested 0x0100") }

        // 原位重编辑所有分式的分子/分母内容后写回 .wsd
        for i in doc.paragraphs.indices {
            doc.paragraphs[i].content = doc.paragraphs[i].content.map { $0.mapText { $0 == "a" ? "u" : $0 == "b" ? "v" : $0 == "1" ? "7" : $0 == "n" ? "p" : $0 } }
        }
        let saved = try doc.wsdData()
        let reopened = try open(saved)
        for i in doc.paragraphs.indices {
            XCTAssertEqual(reopened.paragraphs[i].content, doc.paragraphs[i].content, "roundtrip row \(i)")
        }
        // 核对底层对象树：原持久标志与子框标志完整保留，嵌套的瞬态 0x0100/[0005] 复位为 0x0000/[0010]
        let lines = try WsdFile(saved).pages[0].body!.cells[0].box.lines
        func obj(_ row: Int) throws -> WsdObject {
            guard case .object(let o)? = lines[row].atoms.first else { throw WsdError.damaged("missing", 0) }
            return o
        }
        XCTAssertEqual(try obj(0).flags, 0x0010); XCTAssertEqual(try obj(0).boxes.map(\.flags), [0x8005, 0x8005])
        XCTAssertEqual(try obj(1).flags, 0x0010); XCTAssertEqual(try obj(1).boxes.map(\.flags), [0x8015, 0x8015])
        XCTAssertEqual(try obj(2).flags, 0x0020); XCTAssertEqual(try obj(2).boxes.map(\.flags), [0x0014, 0x0014])
        XCTAssertEqual(try obj(3).flags, 0x0004); XCTAssertEqual(try obj(3).boxes.map(\.flags), [0x0010, 0x0010])
        XCTAssertEqual(try obj(5).flags, 0x0001); XCTAssertEqual(try obj(5).boxes.map(\.flags), [0x0000, 0x0000])
        XCTAssertEqual(try obj(6).flags, 0x0011); XCTAssertEqual(try obj(6).boxes.map(\.flags), [0x8015, 0x8015])
        XCTAssertEqual(try obj(7).flags, 0x0002); XCTAssertEqual(try obj(7).boxes.map(\.flags), [0x0000, 0x0000])
        XCTAssertEqual(try obj(8).flags, 0x0012); XCTAssertEqual(try obj(8).boxes.map(\.flags), [0x8015, 0x8015])
        if case .object(let inner)? = try obj(9).boxes[0].lines[0].atoms.first {
            XCTAssertEqual(inner.flags, 0x0000)
            XCTAssertEqual(inner.boxes.map(\.flags), [0x0010, 0x0010])
        } else { XCTFail("missing inner") }

        // 新建文档（fresh）写入各变体并往返核对
        let freshDoc = Document(name: "fresh", paragraphs: [
            Paragraph(kind: .body, content: [
                .fraction([.text("x", .math)], [.text("y", .math)], FractionStyle(scale: .small)),
                .fraction([.text("x", .math)], [.text("y", .math)], FractionStyle(kind: .beveled)),
                .fraction([.text("x", .math)], [.text("y", .math)], FractionStyle(kind: .slash, scale: .small)),
                .fraction([.text("x", .math)], [.text("y", .math)], FractionStyle(scale: .compact)),
                .fraction([.text("x", .math)], [.text("y", .math)], FractionStyle(isBarless: true)),
            ], style: ParagraphStyle()),
        ], styles: ParagraphStyleTable())
        let freshData = try freshDoc.wsdData(map: map)
        let freshBack = try open(freshData)
        XCTAssertEqual(freshBack.paragraphs[0].content, freshDoc.paragraphs[0].content)
        let freshObjs = try WsdFile(freshData).pages[0].body!.cells[0].box.lines[0].atoms.compactMap { if case .object(let o) = $0 { o } else { nil } }
        XCTAssertEqual(freshObjs.map(\.flags), [0x0010, 0x0001, 0x0012, 0x0020, 0x0004])
        XCTAssertEqual(freshObjs.map { $0.boxes.map(\.flags) }, [[0x8015, 0x8015], [0x0000, 0x0000], [0x8015, 0x8015], [0x0014, 0x0014], [0x0010, 0x0010]])

        // 向后兼容：旧版无第 3 参数的 .edudoc JSON 应解码为普通分式（style == nil）
        let legacyJSON = #"{"fraction":{"_0":[{"text":{"_0":"1","_1":"math"}}],"_1":[{"text":{"_0":"2","_1":"math"}}]}}"#
        let decoded = try JSONDecoder().decode(Inline.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded, .fraction([.text("1", .math)], [.text("2", .math)], nil))
    }

    /// 花边标志位 0x4 决定是否用花边的编号字体覆盖编号字形（颜色始终取花边的编号字体）
    func testEdgeFlag0x4OverridesNumberFontFaceOnlyWhenSet() throws {
        let baseURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = baseURL.appendingPathComponent("mac-swift/samples/wsd")
        let name = try? FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix("模板25.6.9修改.wsd") }
        try XCTSkipIf(name == nil, "样本不随代码公开")
        let sample = folder.appendingPathComponent(name!)
        let data = try Data(contentsOf: sample)
        let wsd = try WsdFile(data)
        // 模板里 bullet=11 指向 edge=9（flags=0x2370，bit 0x4 为 0）：
        // bulletFont 为 微软雅黑 Bold，edge.numberFont 为 宋体 Regular；应保留 bulletFont 的粗体/字族，只取花边颜色
        let b11 = try XCTUnwrap(wsd.styles.bullets[11])
        let e9 = try XCTUnwrap(wsd.styles.edges[9])
        XCTAssertEqual(b11.extraWord, 9)
        XCTAssertEqual(e9.flags & 4, 0)
        let doc = try Document.wsd(data, name: "模板", map: map).applyingWsdLayout()
        let labeled = try XCTUnwrap(doc.paragraphs.first { $0.style.ornament != nil && $0.item == .label && $0.style.numberFormat.prefix == "典型例题" })
        XCTAssertEqual(labeled.style.numberFont?.bold, true, "edge.flags & 0x4 == 0 时自动标签应沿用 bullet.font 粗体而非花边常规体")
        XCTAssertEqual(labeled.style.numberColor, labeled.style.ornament?.numberFont?.color, "颜色始终取花边 numberFont")

        // 当 edge.flags 置位 0x4 时，显式编号/标签应改用 edge.numberFont 的字形
        let labelsSample = baseURL.appendingPathComponent("mac-swift/audit/ee-label-underline/inputs/labels.wsd")
        let labelsData = try Data(contentsOf: labelsSample)
        let labelsWsd = try WsdFile(labelsData)
        let e1 = try XCTUnwrap(labelsWsd.styles.edges[1])
        XCTAssertNotEqual(e1.flags & 4, 0)
        let labelsDoc = try Document.wsd(labelsData, name: "标签", map: map)
        let firstEdgePara = try XCTUnwrap(labelsDoc.paragraphs.first { $0.style.ornament != nil })
        XCTAssertEqual(firstEdgePara.style.numberFont?.latinFont, "Times New Roman", "edge.flags & 0x4 != 0 时应采用花边 numberFont 的西文字体")
    }
}
