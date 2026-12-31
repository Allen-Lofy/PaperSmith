import CoreGraphics
import EduCore
import CoreBase
import HostMac
import XCTest
@testable import EduLayout

/// 绕排的图：页末、几道题之间、单元格里、选项和表格旁边。规则都和 EE 对照过
final class FloatTests: CoreTestCase {
    private let k = pointsPerMM
    private func fig(_ w: Double, _ h: Double, _ offset: [Double]? = nil, side: TextAlign = .right) -> Figure {
        var f = Figure(width: w, height: h, shapes: [.init(kind: .polygon, points: [[1, 1], [w - 1, 1], [w - 1, h - 1], [1, h - 1]])])
        if let offset { (f.offset, f.side, f.wraps) = (offset, side, true) }
        return f
    }
    private func p(_ content: [Inline], _ kind: ParagraphKind = .body, _ q: QuestionRef? = nil) -> Paragraph {
        var p = Paragraph(kind: kind, content: content, style: ParagraphStyle())
        p.question = q
        return p
    }
    private func t(_ s: String) -> Inline { .text(s, .normal) }
    private func doc(_ figures: [String: Figure], _ paragraphs: [Paragraph]) -> Document {
        var d = Document(name: "图", styles: ParagraphStyleTable())
        (d.figures, d.paragraphs) = (figures, paragraphs)
        return d
    }
    private func layout(_ d: Document) -> DocumentLayout { LayoutEngine().layout(d) }
    private func frame(_ l: DocumentLayout, _ name: String) -> (page: Int, frame: CGRect)? { l.figurePlaces.first { $0.name == name }.map { ($0.page, $0.frame) } }
    private func lines(_ l: DocumentLayout, _ i: Int) -> [LaidLine] { l.pages.flatMap(\.lines).filter { $0.paragraph == i } }

    /// 伸出版心不到一半往上推，超过一半挪到下一页，那一页的文字绕着它排
    func testPageBottom() throws {
        func paper(_ rows: Int) -> Document {
            var d = doc(["甲": fig(100, 120, [-100, 0])], (1...rows).map { p([t("第\($0)行")]) } + [p([.figure("甲"), t("挂图的行")])] + (1...8).map { _ in p([t(String(repeating: "后面的字", count: 30))]) })
            d.page.keepsQuestions = false
            return d
        }
        var pushed = false, moved = false
        for rows in 20...60 {
            let d = paper(rows), l = layout(d), bottom = l.pages[0].content.maxY
            guard let anchor = lines(l, rows).first, l.pages[0].lines.contains(where: { $0.paragraph == rows }) else { continue }
            let place = try XCTUnwrap(frame(l, "甲")), over = anchor.baseline - anchor.frame.height + 120 - bottom
            if over > 5, over < 50 {
                pushed = true
                XCTAssertEqual(place.page, 0)
                XCTAssertEqual(place.frame.maxY, bottom, accuracy: 0.1)
            } else if over > 75 {
                moved = true
                XCTAssertEqual(place.page, 1)
                XCTAssertEqual(place.frame.minY, l.pages[1].content.minY, accuracy: 0.1)
                for line in l.pages[1].lines where line.frame.minY < place.frame.maxY - 5 { XCTAssertLessThan(line.frame.maxX, place.frame.minX + 1, "绕着排") }
                XCTAssertTrue(l.pages[1].lines.contains { $0.frame.maxX > place.frame.minX + 50 && $0.frame.minY > place.frame.maxY }, "图下面恢复整行")
            }
        }
        XCTAssertTrue(pushed && moved)
        // 后面没有文字时，为它另起一页
        var last = paper(20)
        last.paragraphs.removeLast(8)
        while layout(last).pages.count == 1, last.paragraphs.count < 80 { last.paragraphs.insert(p([t("行")]), at: 0) }
        let l = layout(last)
        XCTAssertEqual(l.pages.count, 2)
        XCTAssertNotNil(frame(l, "甲"))
    }

    /// 题目不拆开时，题和图一起到下一页
    func testQuestionKeepsFigure() throws {
        let q = QuestionRef(category: .three)
        for rows in 38...44 {
            let l = layout(doc(["甲": fig(100, 120, [-100, 0])], (1...rows).map { p([t("第\($0)行")]) } + [p([.figure("甲"), t("题目")], .questionTitle, q), p([t("小问")], .stem, q)]))
            let title = try XCTUnwrap(l.pages.firstIndex { $0.lines.contains { $0.paragraph == rows } }), place = try XCTUnwrap(frame(l, "甲"))
            XCTAssertEqual(place.page, title)
            let line = lines(l, rows)[0]
            XCTAssertEqual(place.frame.minY, line.frame.minY, accuracy: 8, "图和题目齐平，没有被推上去")
        }
    }

    /// 图比题高时，下一题接着绕它排；两幅图都让开
    func testNextQuestionWrapsToo() throws {
        let long = String(repeating: "写长一点好折行，", count: 12)
        let l = layout(doc(["甲": fig(100, 120, [-100, 0]), "乙": fig(80, 60, [0, 0], side: .left)], [p([.figure("甲"), t("短")], .questionTitle, .init(category: .three)), p([.figure("乙"), t(long)], .questionTitle, .init(category: .three))]))
        let a = try XCTUnwrap(frame(l, "甲")).frame, b = try XCTUnwrap(frame(l, "乙")).frame, first = lines(l, 1)[0]
        XCTAssertLessThan(first.frame.minY, a.maxY)
        XCTAssertLessThan(first.frame.maxX, a.minX + 1)
        XCTAssertGreaterThan(first.frame.minX, b.maxX)
    }

    /// 单元格里的文字绕着图排，格子包得住图
    func testInsideCell() throws {
        let long = String(repeating: "写长一点，", count: 8)
        let table = Table(widths: [200, 200], heights: [0, 0], cells: [
            .init(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [p([.figure("甲"), t(long)])]), .init(column: 1, row: 0, columnEnd: 2, rowEnd: 1, paragraphs: [p([t("旁")])]),
            .init(column: 0, row: 1, columnEnd: 1, rowEnd: 2, paragraphs: [p([t("下")])]), .init(column: 1, row: 1, columnEnd: 2, rowEnd: 2, paragraphs: [p([t("下")])]),
        ])
        let l = layout(doc(["甲": fig(60, 90, [-60, 0])], [p([.table(table)])])), place = try XCTUnwrap(frame(l, "甲")).frame
        let zones = l.pages[0].lines.flatMap(\.zones), cell = try XCTUnwrap(zones.first { $0.slots.contains(0) }).frame
        XCTAssertTrue(cell.insetBy(dx: -0.5, dy: -0.5).contains(place))
        let spots = l.pages[0].lines.flatMap(\.spots).filter { $0.path.first?.slot == 0 && $0.bottom < place.maxY }
        XCTAssertGreaterThan(Set(spots.map(\.top)).count, 2)
        XCTAssertTrue(spots.allSatisfy { $0.x <= place.minX + 0.5 })
    }

    /// 图旁边放不下四列时减成两列，列的位置仍按整栏的格子；四张图作选项也一样
    func testOptionsBesideFigure() throws {
        let q = QuestionRef(category: .one), options = ["一", "二", "三", "四"].flatMap { [Inline.option, t("短项" + $0)] }
        func columns(_ d: Document, _ i: Int) -> [CGFloat] { let l = layout(d); return Set(lines(l, i).flatMap(\.spots).filter { [1, 5, 9, 13].contains($0.offset) }.map { $0.x.rounded() }).sorted() }
        let plain = columns(doc([:], [p([t("题")], .questionTitle, q), p(options, .options, q)]), 1)
        let beside = columns(doc(["甲": fig(120, 70, [-120, 0])], [p([.figure("甲"), t("题")], .questionTitle, q), p(options, .options, q)]), 1)
        XCTAssertGreaterThanOrEqual(plain.count, 4)
        XCTAssertEqual(Array(beside.prefix(2)), Array(plain.prefix(2)))
        XCTAssertLessThan(beside.count, plain.count)

        func rows(_ width: Double, columns: Int) -> Int {
            var d = doc(["图": fig(width, 40)], [p([t("题")], .questionTitle, q), p((0..<4).flatMap { _ in [Inline.option, .figure("图")] }, .options, q)])
            d.page.columns = columns
            return Set(layout(d).figurePlaces.map { $0.frame.minY.rounded() }).count
        }
        XCTAssertEqual([rows(50, columns: 1), rows(120, columns: 1), rows(50, columns: 2), rows(120, columns: 2)], [1, 2, 2, 4], "栏变窄、图变宽时自动减列")
    }


    /// 和 audit/ee-wrap 相同的输入。必须经过 WSD 读写，才会带上原画布内边距和试题样式。
    private func wrapSample(_ width: Double, _ height: Double, _ counts: [Int], side: TextAlign = .right,
                            question: Bool = false, pad: Double = 1, dy: Double = 0, size: Double = 10.5) throws -> Document {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("../mac-swift/app/Sources/EduEditor/Resources/wsd.json")
        let map = try JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: url))
        var drawing = Figure(width: width, height: height, shapes: [.init(kind: .polygon, points: [
            [pad,pad], [width-pad,pad], [width-pad,height-pad], [pad,height-pad]
        ])])
        drawing.offset = [side == .right ? -width : 0, dy]
        drawing.side = side
        drawing.wraps = true
        let questionRef = question ? QuestionRef(category: .one) : nil
        var stem = p([.figure("甲"), t("题")], question ? .questionTitle : .body, questionRef)
        stem.style.size = size
        let options = counts.flatMap { [Inline.option, .text(String(repeating: "2", count: $0), .math)] }
        let data = try doc(["甲": drawing], [stem, p(options, .options, questionRef)]).wsdData(map: map)
        let result = try Document.wsd(data, name: "图旁分列", map: map)
        XCTAssertEqual(try result.wsdData(map: map), data)
        return result
    }

    func testNarrowOptionGrid() throws {
        for (width, count) in [(90.0,1), (91,2), (312,2), (313,4)] {
            let l = layout(try wrapSample(width, 120, [1,1,1,1]))
            XCTAssertEqual(lines(l, 1).count, count)
        }
        let sampleDoc = try wrapSample(120, 120, [1,24,1,1])
        let l = layout(sampleDoc)
        let first = try XCTUnwrap(lines(l, 1).first)
        let a = try XCTUnwrap(first.spots.first { $0.offset == 1 })
        let b = try XCTUnwrap(first.spots.first { $0.offset == 3 })
        let reserve = sampleDoc.source?.optionReserve ?? 10.5
        XCTAssertEqual(b.x - a.x, (l.pages[0].content.width - reserve) / 4, accuracy: 0.1)
    }

    func testLongOptionBelowPicture() throws {
        for side in [TextAlign.left, .right] {
            for n in [0,1,3] {
                var counts = [1,1,1,1]
                counts[n] = 40
                let l = layout(try wrapSample(330,120,counts,side: side))
                let rect = try XCTUnwrap(l.figurePlaces.first?.frame)
                let rows = lines(l,1)
                XCTAssertEqual(rows.count, n == 0 ? 2 : 5)
                let start = n * 2 + 1
                let long = try XCTUnwrap(rows.first { $0.spots.contains { $0.offset == start + 39 } })
                XCTAssertGreaterThan(long.baseline, rect.maxY)
                XCTAssertEqual(long.frame.minX, l.pages[0].content.minX, accuracy: 0.01)
                XCTAssertLessThanOrEqual(long.frame.maxX, l.pages[0].content.maxX)
                if n != 0 { XCTAssertTrue(rows[n].spots.contains { $0.offset == start && $0.isLineEnd }) }
            }
        }
    }

    func testSecondRowAfterFloat() throws {
        for (height, count) in [(25.0,2), (33,4)] {
            let l = layout(try wrapSample(240,height,[1,1,1,24],side:.left))
            let rows = lines(l,1)
            XCTAssertEqual(rows.count,count)
            XCTAssertGreaterThan(rows[0].frame.minX, l.pages[0].content.minX + 240)
            XCTAssertEqual(rows.last?.frame.minX, l.pages[0].content.minX)
        }
    }

    func testWsdOptionMargin() throws {
        let plain = layout(try wrapSample(240, 12, [1,1,1,1], side: .left))
        let question = layout(try wrapSample(240, 12, [1,1,1,1], side: .left, question: true))
        XCTAssertEqual(lines(plain,1).count,2)
        XCTAssertEqual(lines(question,1).count,1)
        XCTAssertEqual(lines(question,1)[0].baseline - lines(plain,1)[0].baseline, k, accuracy: 0.01)
    }

    func testSnapCanvasBeforePadding() throws {
        for (pad,size) in [(0.0,10.5), (2,14), (4,20)] {
            let l = layout(try wrapSample(100,80,[1,1,1,1],pad:pad,dy:10,size:size))
            let rect = try XCTUnwrap(l.figurePlaces.first?.frame)
            XCTAssertEqual(rect.minX, 151*k + pad, accuracy: 0.03)
            XCTAssertEqual(rect.minY, 27*k + pad, accuracy: 0.03)
        }
    }

    /// 几段连着的选项之间不另外留空
    func testConsecutiveOptions() {
        let q = QuestionRef(category: .one), a = [Inline.option, t("甲"), .option, t("乙")]
        let l = layout(doc([:], [p([t("题")], .questionTitle, q), p(a, .options, q), p(a, .options, q), p([t("后")])])), y = (0...3).map { lines(l, $0)[0].frame.minY }, h = lines(l, 1)[0].frame.height
        XCTAssertEqual(y[2] - y[1], h, accuracy: 0.01)
        XCTAssertGreaterThan(y[3] - y[2], h + 1)
    }

    /// 表格不绕排：和图碰上就放到图下面，碰不上照常；段首的表格跟着首行缩进
    func testTableBesideFigure() throws {
        let table = Table(widths: [100, 100], heights: [0], cells: [.init(column: 0, row: 0, columnEnd: 1, rowEnd: 1, paragraphs: [p([t("一")])]), .init(column: 1, row: 0, columnEnd: 2, rowEnd: 1, paragraphs: [p([t("二")])])])
        func top(_ side: TextAlign) throws -> (table: CGRect, figure: CGRect) {
            let l = layout(doc(["甲": fig(80, 100, [side == .left ? 0 : -80, 0], side: side)], [p([.figure("甲"), t("字")]), p([.table(table)])]))
            return (try XCTUnwrap(l.pages[0].lines.flatMap(\.zones).first).frame, try XCTUnwrap(frame(l, "甲")).frame)
        }
        let left = try top(.left), right = try top(.right)
        XCTAssertGreaterThan(left.table.minY, left.figure.maxY)
        XCTAssertLessThan(right.table.minY, right.figure.maxY)
        var indented = doc([:], [p([.table(table)]), p([.table(table)])])
        indented.paragraphs[1].style.firstLineIndent = 2
        let xs = layout(indented).pages[0].lines.compactMap { $0.zones.first?.frame.minX }
        XCTAssertEqual(xs[1] - xs[0], indented.paragraphs[1].style.size * 2, accuracy: 0.01)
    }

    /// 公式标注（0xA002）在排版层按真实排字尺寸重算占的矩形与绕排区。
    func testWsdFormulaLabelExactSolidRectAndSnap() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("../mac-swift/app/Sources/EduEditor/Resources/wsd.json")
        let map = try JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: url))

        func runWsdCase(pos: [Double], pin: [Double], content: [Inline], leadLines: Int = 2) throws -> (layout: DocumentLayout, redY: CGFloat, wrapCounts: [Int]) {
            var shape = Figure.Shape(kind: .polygon, points: [[2, 2], [118, 2], [118, 68], [2, 68]])
            shape.color = "#E02020"
            var f = Figure(width: 120, height: 70, shapes: [shape])
            f.offset = [-135, 6]
            f.side = .right
            f.wraps = true
            var ts = ParagraphStyle(); ts.size = 10.5
            f.texts = [Figure.TextBox(frame: pos, paragraphs: [Paragraph(kind: .body, content: content, style: ts)], pin: pin, layer: 1)]
            var s = ParagraphStyle(); s.size = 10.5; s.lineSpacing = 1.4
            var paras = (0..<leadLines).map { _ in Paragraph(kind: .body, content: [.text("前导段落带文字画布测试", .normal)], style: s) }
            paras.append(Paragraph(kind: .body, content: [.figure("甲"), .text(String(repeating: "文", count: 140), .normal)], style: s))
            let data = try doc(["甲": f], paras).wsdData(map: map)
            let opened = try Document.wsd(data, name: "公式标注画布", map: map)
            XCTAssertEqual(try opened.wsdData(map: map), data, "新增公式画布元数据不影响 .wsd 字节级回写")
            let l = layout(opened)
            let place = try XCTUnwrap(l.figurePlaces.first)
            let fig = try XCTUnwrap(opened.figures[place.name])
            let pad = try XCTUnwrap(opened.source?.canvasInset(for: place.name, figure: fig))
            // 红框顶边在原始画布里是 y=2，对应 place.frame.minY + (2 - pad.y)
            let redY = place.frame.minY + (2 - pad.y)
            let counts = lines(l, leadLines).map { line in
                line.spots.filter { !$0.isLineEnd }.count - 1
            }
            return (l, redY, counts)
        }

        // 1. 上超界中文：与 EE 2.0.8 text-canvas[4] 对齐（redY = 104.046 pt，无 ±1mm 跳变）
        let cjk = try runWsdCase(pos: [60, 2], pin: [0.5, 1.0], content: [.text("上超界标签", .normal)])
        XCTAssertEqual(cjk.redY, 104.046, accuracy: 0.05)

        // 2. 上超界分式：与 EE 2.0.8 text-canvas[8] 对齐（redY = 112.550 pt）
        let frac: [Inline] = [.fraction([.text("a+b", .math)], [.text("c", .math)], nil)]
        let math = try runWsdCase(pos: [60, 2], pin: [0.5, 1.0], content: frac, leadLines: 3)
        XCTAssertEqual(math.redY, 112.550, accuracy: 0.05)

        // 3. 左上角标：与 EE 2.0.8 text-canvas[10] 对齐（redY = 104.046 pt，且绕排严格避开 50+100 外扩，每行左侧 25 字 + 右侧 1 字）
        let both = try runWsdCase(pos: [0, 0], pin: [1.0, 1.0], content: [.text("左上角标", .normal)])
        XCTAssertEqual(both.redY, 104.046, accuracy: 0.05)
        let firstWrapLine = try XCTUnwrap(lines(both.layout, 2).first)
        // 右侧仍容 1 字，左侧容 25 字（总计 26 字，不再因缺 100 单位外扩多挤 1 字变成 27 字）
        let leftSpots = firstWrapLine.spots.filter { !$0.isLineEnd && $0.x < 360 }
        // 含段首偏移 0（图锚）与 25 个“文”落点
        XCTAssertLessThanOrEqual(leftSpots.map(\.x).max() ?? 0, 340, "左侧末字右界应停在 25 字内，不侵入 0xA002 外扩绕排区")
    }

    /// 负向 dy 与页底上推导致绕排浮动图顶边高于当前段起始 Y 时，回退到最早重叠段落重排，且浮动图只画一次不死循环。
    func testNegativeDyAndPushUpRollbackReflow() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("../mac-swift/app/Sources/EduEditor/Resources/wsd.json")
        let map = try JSONDecoder().decode(WsdMap.self, from: Data(contentsOf: url))

        // A. 负向 dy 侵入前一段（段落 1），不影响更早的段落 0
        var s = ParagraphStyle(); s.size = 10.5; s.lineSpacing = 1.4
        let longText = String(repeating: "前导长段落测试文本", count: 8)
        let fNeg = fig(120, 60, [-120, -30], side: .right)
        let baseNoFloat = doc([:], [
            Paragraph(kind: .body, content: [.text("最顶部无关段落", .normal)], style: s),
            Paragraph(kind: .body, content: [.text(longText, .normal)], style: s),
            Paragraph(kind: .body, content: [.text("锚点段正文", .normal)], style: s),
        ])
        let negWsd = try doc(["甲": fNeg], [
            Paragraph(kind: .body, content: [.text("最顶部无关段落", .normal)], style: s),
            Paragraph(kind: .body, content: [.text(longText, .normal)], style: s),
            Paragraph(kind: .body, content: [.figure("甲"), .text("锚点段正文", .normal)], style: s),
        ]).wsdData(map: map)
        let negDoc = try Document.wsd(negWsd, name: "负向dy回退", map: map)
        let lBase = layout(baseNoFloat), lNeg = layout(negDoc)
        XCTAssertEqual(lNeg.figurePlaces.count, 1, "回退重排后浮动图只保留一次，不重复绘制")
        let placeNeg = try XCTUnwrap(lNeg.figurePlaces.first)
        let p1Lines = lines(lNeg, 1)
        XCTAssertGreaterThan(p1Lines.count, lines(lBase, 1).count, "前导段落被负向 dy 图侵入后回退绕排，行数应增加")
        let overlapping = p1Lines.filter { $0.frame.maxY > placeNeg.frame.minY && $0.frame.minY < placeNeg.frame.maxY }
        XCTAssertFalse(overlapping.isEmpty, "应有前导段行与负向 dy 图纵向重叠")
        for line in overlapping {
            XCTAssertLessThanOrEqual(line.frame.maxX, placeNeg.frame.minX + 0.5, "前导段重叠行应让开浮动图左侧")
        }

        // B. 页底上推侵入前一段：页末剩余高度小于图高但超过图高一半，图被上推后应回退重排前一段
        var pushParas: [Paragraph] = (0..<42).map { Paragraph(kind: .body, content: [.text("占位行\($0)", .normal)], style: s) }
        pushParas.append(Paragraph(kind: .body, content: [.text(longText, .normal)], style: s)) // para 42：紧贴锚点段前的长段
        let fPush = fig(120, 90, [-120, 0], side: .right)
        pushParas.append(Paragraph(kind: .body, content: [.figure("乙"), .text("锚点段", .normal)], style: s)) // para 43
        let pushWsd = try doc(["乙": fPush], pushParas).wsdData(map: map)
        let pushDoc = try Document.wsd(pushWsd, name: "页底上推回退", map: map)
        let lPush = layout(pushDoc)
        XCTAssertEqual(lPush.figurePlaces.count, 1, "页底上推回退后浮动图只绘制一次")
        let placePush = try XCTUnwrap(lPush.figurePlaces.first)
        XCTAssertEqual(placePush.page, 0, "伸出不足一半应留在第 0 页上推")
        let preLines = lines(lPush, 42).filter { $0.frame.maxY > placePush.frame.minY && $0.frame.minY < placePush.frame.maxY }
        XCTAssertFalse(preLines.isEmpty, "上推后的图应侵入前一段 42")
        for line in preLines {
            XCTAssertLessThanOrEqual(line.frame.maxX, placePush.frame.minX + 0.5, "前一段 42 被上推图侵入后应回退并绕排让开")
        }
    }
}
