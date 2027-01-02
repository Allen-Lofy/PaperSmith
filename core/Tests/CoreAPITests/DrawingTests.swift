import CoreBase
import GeoKernel
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout
@testable import EduSketch

/// 按界面交来的鼠标、按键走一遍画布，从旧版的 DrawingTests 搬来。坐标是图里的磅
final class DrawingTests: CoreTestCase {
    private var model = Editor()
    private let gap = 14.0
    override class func setUp() {
        super.setUp()
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../mac-swift/app/Sources/EduEditor/Resources")
        for name in ["symbols", "parts", "drawing", "styles", "wsd", "calculate", "theme"] {
            XCTAssertTrue((try? Data(contentsOf: folder.appendingPathComponent(name + ".json"))).map { Settings.shared.load(name, $0) } ?? false, name)
        }
    }
    override func setUp() {
        super.setUp()
        model = Editor()
        // 下面的坐标都是精确的，吸附到栅格另外单独试
        (model.session.snapsToGrid, model.session.zoom) = (false, 1)
    }

    private func touch(_ what: String, _ p: CGPoint, page: Int, _ keys: Int = 0, clicks: Int = 1) -> Bool { model.set("draw." + what, "\(page) \(p.x) \(p.y) \(gap) \(keys) \(clicks)") }
    private func place(_ x: Double, _ y: Double) -> (CGPoint, Int) { (model.pagePoint([x, y]), model.figureSpace!.page) }
    private func click(_ x: Double, _ y: Double, _ keys: Int = 0, clicks: Int = 1) {
        let (p, page) = place(x, y)
        if model.session.tool != nil { _ = touch("hover", p, page: page, keys) }
        XCTAssertTrue(touch("press", p, page: page, keys, clicks: clicks))
        _ = touch("release", p, page: page, keys, clicks: clicks)
    }
    private func drag(_ a: [Double], _ b: [Double], _ keys: Int = 0) {
        let (p, page) = place(a[0], a[1]), (q, _) = place(b[0], b[1])
        XCTAssertTrue(touch("press", p, page: page, keys))
        _ = touch("drag", CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2), page: page, keys)
        // 拖着的时候画得出来
        XCTAssertFalse(model.drawBoard(page: page).isEmpty)
        _ = touch("drag", q, page: page, keys)
        _ = touch("release", q, page: page, keys)
    }
    private func press(_ key: String) { _ = model.set("draw.key", key) }
    @discardableResult private func run(_ name: String) -> Bool { Commands.run(name, in: model, extend: false) }
    private func isOn(_ name: String) -> Bool { Commands.all[name]!.isOn(model) }
    private func use(_ tool: DrawTool) { run("draw.\(tool.rawValue)") }
    private var elements: [Figure.Element] { model.activeFigure?.elements ?? [] }
    private var shapes: [Figure.Shape] { model.activeFigure?.shapes ?? [] }
    private func query(_ name: String) -> String? { model.query(name).map { String(decoding: $0, as: UTF8.self) } }

    // MARK: 摆放

    /// 几段题目，第一段开头放一幅由方框和圆组成的图，正在编辑
    private func figureInText() {
        model.type((1...8).map { "第\($0)段，已知集合的基本运算，求下列各式的值，写出必要的过程，结果化成最简形式．" }.joined(separator: "\n"))
        model.select(CaretSelection(model.document.start(of: 0)))
        use(.rect); drag([20, 20], [110, 80])
        use(.circle); drag([60, 50], [60, 70])
        model.pick([0, 1])
        model.groupSelected()
        model.finishDrawing()
        model.beginDrawing(model.places[0])
    }

    private var frame: CGRect { model.places[0].frame }

    /// 拖到哪里就停在哪里：字让开，离开画布以后也不动；拖一次是一次撤销
    func testDragFigureAnywhere() throws {
        figureInText()
        let text = model.document.paragraphs.map(\.plainText), old = frame
        XCTAssertNil(model.activeFigure?.offset)
        for (n, d) in [(0, [250.0, 60.0]), (1, [-120, 90]), (2, [100, -130]), (3, [30, 300])] {
            let from = frame
            drag([20, 3], [20 + d[0], 3 + d[1]])
            let goal = CGPoint(x: from.minX + d[0], y: from.minY + d[1])
            XCTAssertEqual(frame.minX, goal.x, accuracy: 1, "第 \(n + 1) 次")
            XCTAssertEqual(frame.minY, goal.y, accuracy: 1, "第 \(n + 1) 次")
            XCTAssertEqual(model.figureLayout == .free, false)
            let r = frame.insetBy(dx: 2, dy: 6)
            for line in model.layout.pages[0].lines { for s in line.spots where !s.isLineEnd { XCTAssertFalse(r.contains(CGPoint(x: s.x, y: (s.top + s.bottom) / 2)), "字和图叠在一起") } }
        }
        let placed = frame
        model.finishDrawing()
        XCTAssertEqual(frame.minX, placed.minX, accuracy: 0.5)
        XCTAssertEqual(frame.minY, placed.minY, accuracy: 0.5)
        XCTAssertEqual(model.document.paragraphs.map { $0.plainText.replacingOccurrences(of: "图", with: "") }, text.map { $0.replacingOccurrences(of: "图", with: "") })
        for _ in 0..<4 { _ = model.undo() }
        XCTAssertEqual(frame.minX, old.minX, accuracy: 0.5)
        XCTAssertNil(model.document.figures[model.places[0].name]?.offset)
    }

    /// 按住虚线框也能拖；拖到下一页；只挪一部分图形时图不离开原处；锁定时不动
    func testDragByFrameAndAcrossPages() throws {
        figureInText()
        model.change { d, _ in d.paragraphs[4].startsPage = true }
        let step = model.layout.pageSize.height + gap
        model.pick([])
        let from = frame
        drag([Double(from.width) - 1, 30], [Double(from.width) + 199, 30 + Double(step) + 40])
        XCTAssertEqual(model.places[0].page, 1)
        XCTAssertEqual(frame.minX, from.minX + 200, accuracy: 1)
        XCTAssertEqual(frame.minY, from.minY + 40, accuracy: 1)
        let moved = frame
        model.session.board?.isLocked = true
        model.pick([0, 1])
        drag([20, 3], [30, 13])
        XCTAssertNotEqual(model.activeFigure?.offset, nil)
        XCTAssertEqual(frame, moved)
    }

    /// 一道带答案的题，图浮在题目右边，正在编辑
    private func figureInQuestion() {
        let q = QuestionRef(category: .three), long = "已知集合的基本运算，求下列各式的值，写出必要的过程，结果化成最简形式，再说明理由，并画出图形．"
        func p(_ kind: ParagraphKind, _ content: [Inline], _ q: QuestionRef?) -> Paragraph {
            var p = Paragraph(kind: kind, content: content, style: ParagraphStyle())
            p.question = q
            return p
        }
        model.change { d, _ in
            var f = Figure(width: 60, height: 40, shapes: [.init(kind: .rect, points: [[3, 3], [57, 37]])])
            (f.offset, f.side, f.wraps) = ([-60, 0], .right, true)
            d.figures["图"] = f
            d.paragraphs = [p(.body, [.text("前一段", .normal)], nil), p(.questionTitle, [.figure("图"), .text(long + long, .normal)], q), p(.answer, [.text(long + long, .normal)], q), p(.analysis, [.text(long + long, .normal)], q), p(.body, [.text("后一段", .normal)], nil)]
        }
        model.beginDrawing(model.places[0])
    }

    /// 题干的图拖到答案旁边，仍然跟着题干：隐藏答案以后还在。解析里的图不会跑到题干上
    func testFigureStaysWithQuestion() throws {
        figureInQuestion()
        let answer = try XCTUnwrap(model.layout.firstLine(of: 2)).line.frame, from = frame
        drag([30, 3], [-120, 8 + Double(answer.minY - from.minY)] as [Double])
        XCTAssertEqual(frame.minX, from.minX - 150, accuracy: 1)
        XCTAssertEqual(frame.minY, answer.minY + 5, accuracy: 1)
        XCTAssertEqual(model.document.paragraph(holding: model.session.board!.name), 1)
        model.finishDrawing()
        XCTAssertEqual(Settings.shared.engine.layout(model.document, edition: .student).figurePlaces.count, 1)

        let name = model.places[0].name
        model.change { d, _ in d.moveFigure(name, to: Caret(paragraph: 3, offset: 0)) }
        model.beginDrawing(model.places[0])
        let title = try XCTUnwrap(model.layout.firstLine(of: 1)).line.frame
        drag([30, 3], [30, 3 + Double(title.minY - frame.minY)] as [Double])
        XCTAssertEqual(model.document.paragraph(holding: model.session.board!.name), 3)
        XCTAssertEqual(frame.minY, title.minY, accuracy: 1)
    }

    /// 前面加字、插题，图和题目的相对位置不变
    func testFigureFollowsQuestion() throws {
        figureInQuestion()
        model.finishDrawing()
        func gap() throws -> [CGFloat] { let line = try XCTUnwrap(model.layout.firstLine(of: XCTUnwrap(model.document.paragraph(holding: "图")))).line.frame; return [frame.minX - line.minX, frame.minY - line.minY] }
        let before = try gap()
        model.select(CaretSelection(model.document.end(of: 0)))
        for _ in 0..<5 { model.type("\n加一段") }
        XCTAssertEqual(try gap()[0], before[0], accuracy: 0.1)
        XCTAssertEqual(try gap()[1], before[1], accuracy: 0.1)
    }

    /// 选项那一段开头挂着配图（从 EE、学科网来的卷子常这样）：选项照样分列、不和图挤在一起，
    /// 图改成每一种环绕、挪动、撤销都不崩，选项一个不少
    func testFigureBeforeOptions() throws {
        func letters() -> [CGRect] { model.layout.pages.flatMap(\.lines).filter { model.document.paragraphs[$0.paragraph].content.contains(.option) }.flatMap { line in line.spots.filter { $0.path.isEmpty }.map { CGRect(x: $0.x, y: $0.top, width: 0, height: 0) } } }
        for wraps in [nil, true] as [Bool?] {
            figureInQuestion()
            model.finishDrawing()
            model.change { d, _ in
                let q = d.paragraphs[1].question, options = ["30°", "50°", "60°", "75°"].flatMap { [Inline.option, .text($0, .normal)] }
                d.figures["图"]!.side = .left
                d.figures["图"]!.offset = [0, 0]
                d.figures["图"]!.wraps = wraps
                var p = Paragraph(kind: .stem, content: [.figure("图")] + options, style: ParagraphStyle())
                p.question = q
                d.paragraphs[1].content.removeFirst()
                d.paragraphs.insert(p, at: 2)
            }
            let line = try XCTUnwrap(model.layout.firstLine(of: 2)).line
            // 四项各占一格，不挤成一串
            let places = Set(line.spots.filter { $0.path.isEmpty }.map { Int($0.x / 20) })
            XCTAssertGreaterThan(places.count, 4)
            XCTAssertEqual(model.places.count, 1)
            if wraps == true { XCTAssertGreaterThan(letters().map(\.minX).min() ?? 0, model.places[0].frame.maxX - 1) }
            model.beginDrawing(model.places[0])
            for kind in Editor.FigureLayout.allCases + Editor.FigureLayout.allCases.reversed() {
                model.arrangeFigure(kind)
                XCTAssertEqual(model.figureLayout, kind)
                model.nudge(7, 11)
                XCTAssertEqual(model.document.paragraphs.flatMap(\.content).count { $0 == .option }, 4)
                XCTAssertEqual(model.places.count, 1, kind.rawValue)
            }
            while model.undo() {}
            model.finishDrawing()
        }
    }

    /// 单元格里的图在格子里挪、挪到别的格，都还在表格里
    func testDragInsideTable() throws {
        figureInQuestion()
        model.finishDrawing()
        model.change { d, _ in
            func cell(_ c: Int, _ r: Int, _ content: [Inline]) -> Table.Cell { .init(column: c, row: r, columnEnd: c + 1, rowEnd: r + 1, paragraphs: [Paragraph(kind: .body, content: content, style: ParagraphStyle())]) }
            let text = Inline.text("单元格里的文字绕着图排，写长一点好折行，再写长一点。", .normal)
            d.paragraphs[1].content = [.table(Table(widths: [210, 210], heights: [80, 80], cells: [cell(0, 0, [.figure("图"), text]), cell(1, 0, [text]), cell(0, 1, [text]), cell(1, 1, [text])]))]
        }
        model.beginDrawing(model.places[0])
        func holder() -> Int? {
            guard case .table(let t)? = model.document.paragraphs[1].content.first, let name = model.session.board?.name else { return nil }
            return t.cells.firstIndex { $0.paragraphs.contains { $0.content.contains(.figure(name)) } }
        }
        for (dx, dy, cell) in [(-40.0, 10.0, 0), (180, 0, 1), (0, 80, 3)] {
            let from = frame
            drag([30, 3], [30 + dx, 3 + dy])
            XCTAssertEqual(holder(), cell)
            XCTAssertEqual(frame.minX, from.minX + dx, accuracy: 1.5)
            XCTAssertEqual(frame.minY, from.minY + dy, accuracy: 6, "换格以后行高会变")
        }
    }

    /// EE 的几种排法来回换
    func testFigureLayouts() throws {
        figureInText()
        let left = model.layout.content.minX, right = left + model.columnRoom, width = frame.width
        func use(_ kind: Editor.FigureLayout) { run("draw.place.\(kind.rawValue)"); XCTAssertTrue(isOn("draw.place.\(kind.rawValue)"), kind.rawValue) }
        use(.right)
        XCTAssertEqual(frame.maxX, right, accuracy: 0.5)
        XCTAssertEqual(model.activeFigure!.offset![0], -Double(width), accuracy: 0.5)
        use(.left)
        XCTAssertEqual(frame.minX, left, accuracy: 0.5)
        use(.center)
        XCTAssertEqual(model.document.paragraphs.count, 9)
        XCTAssertEqual(model.document.paragraphs[1].content, [.figure(model.session.board!.name)])
        XCTAssertEqual(frame.midX, (left + right) / 2, accuracy: 1)
        use(.free)
        XCTAssertNil(model.activeFigure?.wraps)
        use(.inline)
        XCTAssertNil(model.activeFigure?.offset)
        // 方向键一次半毫米，浮动的图整个挪
        use(.right)
        let y = frame.minY
        model.pick([0, 1]); press("down")
        XCTAssertEqual(frame.minY, y + 72 / 25.4 / 2, accuracy: 0.3)
    }

    /// 画图落在 1 毫米的格点上；挪整幅图、写字不吸附；样式和视角一条命令切换，每张图各记各的
    func testGrid() throws {
        let mm = FigureGrid.millimeter
        // 新画布的格子和 EE 一样从版心左上角铺起，按页面坐标算
        func isOnGrid(_ p: [Double]) -> Bool {
            let area = model.layout.pages[0].content
            return [frame.minX - area.minX + p[0], frame.minY - area.minY + p[1]].allSatisfy { abs($0 / mm - ($0 / mm).rounded()) < 0.005 }
        }
        model.session.snapsToGrid = true
        use(.line); drag([10, 10], [60, 40])
        XCTAssertTrue(shapes[0].points.allSatisfy(isOnGrid), "\(shapes[0].points)")
        run("grid.snap"); XCTAssertFalse(model.session.snapsToGrid)
        use(.line); drag([80, 13], [120, 40])
        XCTAssertEqual(shapes[1].points, [[80, 13], [120, 40]])
        run("grid.snap")
        // 换样式、换视角；不显示时不吸附
        run("grid.dots"); XCTAssertEqual(model.activeFigure?.grid?.style, .dots)
        run("grid.next"); XCTAssertEqual(model.activeFigure?.grid?.style, FigureGrid.Style.none)
        use(.line); drag([130, 13], [160, 41])
        XCTAssertEqual(shapes[2].points, [[130, 13], [160, 41]])
        run("grid.isoTop"); XCTAssertEqual(model.activeFigure?.grid, FigureGrid(style: .mesh, view: .isoTop), "斜的视角自动显示格子")
        run("edit.undo"); XCTAssertEqual(model.activeFigure?.grid?.view, .front)
        run("grid.front"); run("grid.lines"); XCTAssertNil(model.activeFigure?.grid, "和新画布一样时不另外记")
        // 整幅图想放哪里就放哪里
        model.finishDrawing(); model.beginDrawing(model.places[0])
        model.pick(Set(elements.indices))
        let from = frame
        let grab = shapes[0].points.map { $0 }, middle = [(grab[0][0] + grab[1][0]) / 2, (grab[0][1] + grab[1][1]) / 2]
        drag(middle, [middle[0] + 251.3, middle[1] + 81.7])
        XCTAssertEqual(frame.minX, from.minX + 251.3, accuracy: 1)
        XCTAssertEqual(frame.minY, from.minY + 81.7, accuracy: 1)
        // 离开再进来，格子还对着图形
        let origin = try XCTUnwrap(model.activeFigure).grid?.origin ?? [0, 0], corner = shapes[0].points[0]
        model.finishDrawing(); model.beginDrawing(model.places[0])
        let now = model.activeFigure?.grid?.origin ?? [0, 0]
        for i in 0..<2 {
            let shift = ((shapes[0].points[0][i] - now[i]) - (corner[i] - origin[i])) / mm
            XCTAssertEqual(shift, shift.rounded(), accuracy: 0.01)
        }
        // 没有打开画布时改的是接下来的新画布
        model.finishDrawing()
        run("grid.mesh"); XCTAssertEqual(model.grid.style, .mesh)
        XCTAssertNil(model.document.figures.values.first?.grid.flatMap { $0.style == .mesh ? $0 : nil })
        // 打印、导出没有格子
        let without = model.drawOutput(page: 0).count
        model.session.showsGridAlways = true
        XCTAssertEqual(model.drawOutput(page: 0).count, without)
        XCTAssertFalse(model.drawGrids(page: 0).isEmpty)
    }

    /// 每种图形画一遍；一个图形一次撤销；离开后画布收到图形四周 1 毫米；存成 .wsd 再打开一个不少
    func testDrawEveryShape() throws {
        use(.line)
        XCTAssertNotNil(model.session.board, "没有画布时自动放一个")
        drag([10, 10], [60, 40])
        XCTAssertNil(model.session.tool, "画完一个就放下工具")
        XCTAssertEqual(shapes[0].points, [[10, 10], [60, 40]])
        use(.rect); drag([80, 10], [120, 40])
        use(.circle); drag([150, 25], [165, 25])
        use(.ellipse); click(180, 10); click(230, 40)
        use(.polygon); drag([260, 30], [260, 10])
        use(.polyline); click(10, 60); click(40, 60); click(40, 90); click(10, 60)
        use(.curve); click(60, 90); drag([90, 60], [100, 60]); click(120, 90); model.endTool()
        use(.arc); click(160, 90); click(180, 90); click(160, 70)
        use(.point); click(250, 100); model.session.tool = nil
        XCTAssertEqual(shapes.map(\.kind), [.line, .rect, .circle, .ellipse, .polygon, .polygon, .path, .path, .circle])
        XCTAssertEqual(shapes[2].radius ?? 0, 15, accuracy: 0.01)
        XCTAssertEqual(shapes[3].points, [[180, 10], [230, 40]])
        XCTAssertEqual(shapes[4].points.count, 3)
        XCTAssertEqual(shapes[5].points, [[10, 60], [40, 60], [40, 90]], "点回起点就封闭")
        let count = model.undos.count
        run("edit.undo")
        XCTAssertEqual(shapes.count, 8)
        run("edit.redo")
        XCTAssertEqual(model.undos.count, count)
        // 点画布外面离开
        XCTAssertFalse(touch("press", CGPoint(x: 300, y: 700), page: 0), "交回正文处理")
        XCTAssertNil(model.session.board)
        let figure = try XCTUnwrap(model.document.figures.values.first), box = try XCTUnwrap(Figure.bounds(of: figure.elements))
        XCTAssertEqual(box[0], 72 / 25.4, accuracy: 0.01)
        XCTAssertEqual(figure.width - box[2], 72 / 25.4, accuracy: 0.01)

        XCTAssertEqual(try Editor.open(model.data(.wsd)).document.figures.values.first?.shapes.count, 9)
    }

    /// 点中、拖动、拖点、变换、群组、层次、删除
    func testEditShapes() {
        use(.rect); drag([20, 20], [60, 50])
        use(.line); drag([100, 20], [140, 50])
        press("escape")
        // 点在边上选中，拖着走
        XCTAssertNotNil(model.session.board)
        drag([20, 35], [30, 45])
        XCTAssertEqual(shapes[0].points, [[30, 30], [70, 60]])
        // 拖矩形的一个角，对角不动
        drag([70, 60], [80, 80])
        XCTAssertEqual(shapes[0].points, [[30, 30], [80, 80]])
        // F 出变换框，拖右下角等比放大
        run("draw.transform")
        XCTAssertEqual(model.session.board?.isTransforming, true)
        drag([80, 80], [130, 130])
        XCTAssertEqual(shapes[0].points[1][0], 130, accuracy: 0.01)
        press("escape"); press("escape")
        // 框选两个，群组后点一个等于点两个
        run("edit.selectAll"); run("draw.group")
        XCTAssertEqual(Set(elements.map(\.group)), [1])
        press("escape")
        click(120, 35)
        XCTAssertEqual(model.session.board?.selection, [0, 1])
        run("draw.ungroup")
        XCTAssertEqual(elements.compactMap(\.group), [])
        press("escape")
        click(30, 100)
        XCTAssertEqual(model.session.board?.selection, [0])
        run("draw.front")
        XCTAssertEqual(shapes.map(\.kind), [.line, .rect])
        run("draw.explode")
        XCTAssertEqual(shapes[1].kind, .polygon, "爆破后每个角单独动")
        press("delete")
        XCTAssertEqual(shapes.map(\.kind), [.line])
    }

    /// 标注：按在顶点、拖开松手；连续递增；打字改字母；拖顶点时跟着走
    func testLabels() throws {
        use(.line); drag([50, 50], [120, 50])
        run("draw.label")
        XCTAssertEqual(model.session.tool, .label)
        drag([51, 51], [50, 35])
        drag([120, 50], [132, 50])
        XCTAssertEqual(model.activeFigure?.texts?.map { $0.paragraphs[0].plainText }, ["A", "B"])
        press("text-m")
        XCTAssertEqual(model.activeFigure?.texts?.last?.paragraphs[0].plainText, "M", "大小写跟着原来的")
        XCTAssertEqual(model.session.nextLabel, "N")
        XCTAssertEqual(model.activeFigure?.texts?.first?.anchor, [50, 50], "吸附到端点")
        XCTAssertTrue(touch("menu", place(200, 100).0, page: 0), "右击结束，不出菜单")
        XCTAssertNil(model.session.tool)
        press("escape")
        click(85, 50)
        let before = try XCTUnwrap(model.activeFigure?.texts?.first?.frame)
        drag([50, 50], [40, 70])
        XCTAssertEqual(shapes[0].points[0], [40, 70])
        XCTAssertEqual(model.activeFigure?.texts?.first?.frame[1] ?? 0, before[1] + 20, accuracy: 0.01)
    }

    /// 公式框：松手后直接输入，不写 $ 也当公式；双击再改；按钮送进输入框
    func testFormulaBox() throws {
        use(.formula)
        drag([50, 50], [80, 30])
        XCTAssertNotNil(query("field"))
        XCTAssertTrue(model.set("draw.field", "x^2+1"))
        XCTAssertNil(query("field"))
        let text = try XCTUnwrap(model.activeFigure?.texts?.first)
        XCTAssertEqual(model.source(of: text), "x^{2}+1")
        let b = Figure.Element.text(text).bounds
        click((b[0] + b[2]) / 2, (b[1] + b[3]) / 2, clicks: 2)
        XCTAssertTrue(try XCTUnwrap(query("field")).contains("x^{2}+1"))
        _ = model.set("draw.field", "")
        XCTAssertEqual(elements.count, 0, "清空就删掉")
        model.finishDrawing()
        XCTAssertEqual(model.document.usedFigures, [], "空画布不留下")
    }

    /// 改内置配图和用了两次的图，只影响这一处
    func testCopiesSharedFigures() {
        model.change { d, _ in
            var f = Figure(width: 50, height: 30, shapes: [.init(kind: .line, points: [[5, 5], [40, 20]])])
            f.shapes[0].width = 1
            d.figures["共用"] = f
            d.paragraphs[0].content = [.figure("共用"), .text("和", .normal), .figure("共用")]
        }
        model.beginDrawing(model.places[1])
        model.pick([0])
        press("right")
        XCTAssertEqual(model.document.figures["共用"]?.shapes[0].points[0], [5, 5])
        guard case .figure(let first) = model.document.paragraphs[0].content[0], case .figure(let second) = model.document.paragraphs[0].content[2] else { return XCTFail() }
        XCTAssertEqual(first, "共用")
        XCTAssertNotEqual(second, "共用")
        run("edit.undo")
        XCTAssertEqual(model.session.board?.name, "共用", "撤销后还在编辑同一处")
        XCTAssertEqual(model.session.board?.index, 1)
    }

    // MARK: 坐标轴、函数和 GeoSketch

    private var link: Figure.Link? { model.activeFigure?.links?.first }
    private var axes: AxesSpec? { link.flatMap { try? Sketch(json: $0.sketch) }?.objects.first?.definition.axesPart }
    private var unit: Double { Settings.shared.drawing.axesUnit * pointsPerMM }

    /// 画坐标轴、拖一端改长短、在面板里加函数、放大、换颜色，都能撤销，存成 .wsd 再打开还能改
    func testAxesStayEditable() throws {
        use(.axes)
        drag([20, 20], [20 + unit * 8, 20 + unit * 6])
        XCTAssertEqual([axes?.xMin, axes?.xMax, axes?.yMin, axes?.yMax], [-2, 6, -2, 4])
        XCTAssertNotNil(model.onlyLink, "画完就选中")
        let o = link!.origin
        drag([o[0] + 6 * unit, o[1]], [o[0] + 8.1 * unit, o[1]])
        XCTAssertEqual(axes?.xMax, 8, "停在半格上")
        drag([o[0], o[1] + 2 * unit], [o[0], o[1]])
        XCTAssertEqual(axes?.yMin, 0, "能缩到原点")
        run("edit.undo")
        XCTAssertEqual(axes?.yMin, -2)

        model.pick(Set(elements.indices))
        click(o[0] + 3 * unit, o[1], clicks: 2)
        XCTAssertTrue(model.sheet is SketchSheet, "双击打开面板")
        func fill(_ row: String, _ value: String) { XCTAssertTrue(model.set("form.sheet." + row, value), row) }
        fill("横轴/从", "-pi"); fill("横轴/到", "2pi"); fill("坐标轴/数字", "1"); fill("坐标轴/刻度", "1")
        fill("/再加一条曲线", ""); fill("曲线 1/y =", "y=sin(x)")
        fill("/再加一条曲线", ""); fill("曲线 2/y =", "x^2/4+")
        XCTAssertTrue(try XCTUnwrap(query("form.sheet")).contains("看不懂这个式子"))
        fill("曲线 2/y =", "x^2/4+y^2=1"); fill("曲线 2/颜色", "#D03030"); fill("曲线 2/虚线", "1")
        XCTAssertFalse(try XCTUnwrap(query("form.sheet")).contains("看不懂"))
        fill("底部/确定", "")
        XCTAssertNil(model.sheet)
        XCTAssertEqual(axes!.xMax, 2 * .pi, accuracy: 1e-9)
        XCTAssertTrue(shapes.contains { $0.path?.contains("C") == true })
        XCTAssertTrue(shapes.contains { $0.color == "#D03030" && $0.dash != nil })

        let width = Figure.bounds(of: elements)!, size = elements.compactMap { if case .text(let t) = $0 { t.paragraphs[0].style.size } else { nil } }
        model.pick(Set(elements.indices))
        model.transformSelected(.scale(1.5, 1.5, around: [0, 0]))
        XCTAssertEqual(link!.unit, unit * 1.5, accuracy: 0.01)
        XCTAssertGreaterThan(Figure.bounds(of: elements)![2] - Figure.bounds(of: elements)![0], (width[2] - width[0]) * 1.3)
        XCTAssertEqual(Set(elements.compactMap { if case .text(let t) = $0 { t.paragraphs[0].style.size } else { nil } }), Set(size), "字不跟着变大")

        model.endTool(); model.finishDrawing()
        let before = model.document.figures.values.first { $0.links != nil }!
        let data = try model.document.wsdData(map: Settings.shared.map)
        let again = try Document.wsd(data, name: "", map: Settings.shared.map)
        let after = try XCTUnwrap(again.figures.values.first { $0.links != nil }, "GeoSketch 数据存进了 .wsd")
        XCTAssertEqual(after.links!.count, 1)
        XCTAssertEqual(after.links![0].sketch, before.links![0].sketch)
        XCTAssertEqual(after.links![0].unit, before.links![0].unit, accuracy: 0.05)
        // 打开后按数据重算，和存进去的图形重合
        let made = try XCTUnwrap(model.render(after.links![0])).elements
        for (a, b) in zip(Figure.bounds(of: made)!, Figure.bounds(of: after.elements.filter { $0.group == after.links![0].group })!) { XCTAssertEqual(a, b, accuracy: 0.5) }
    }

    /// 平移、复制后仍能改；旋转、取消群组后变成普通图形；撤销能回来
    func testLinksFollowOrLetGo() throws {
        run("draw.function")
        XCTAssertTrue(model.sheet is SketchSheet)
        model.sheet = nil
        let o = try XCTUnwrap(link?.origin)
        model.pick(Set(elements.indices))
        model.transformSelected(.move(12, 5))
        XCTAssertEqual(link!.origin[0], o[0] + 12, accuracy: 0.01)
        let count = elements.count
        let clip = try XCTUnwrap(query("copy.shapes")), sketch = try XCTUnwrap(query("copy.sketch"))
        XCTAssertTrue(model.set("paste.shapes", clip))
        XCTAssertEqual(elements.count, count * 2)
        XCTAssertEqual(model.activeFigure?.links?.count, 2)
        XCTAssertNotNil(model.onlyLink, "选中的是刚贴上的")
        XCTAssertNotNil(Sketch(fragment: sketch), "GeoSketch 也能粘贴")
        model.ungroupSelected()
        XCTAssertEqual(model.activeFigure?.links?.count, 1)
        run("edit.undo")
        XCTAssertEqual(model.activeFigure?.links?.count, 2)
        model.pick(Set(elements.indices.filter { elements[$0].group == model.activeFigure!.links![0].group }))
        model.transformSelected(.rotate(30, around: [0, 0]))
        XCTAssertEqual(model.activeFigure?.links?.count, 1)
    }


    /// ⌘⇧ 在页面上直接拖出一个浮动画布；浮动图写成 .wsd 再读回来位置不变
    func testFloatingCanvas() throws {
        model.type((1...6).map { "第\($0)段文字" }.joined(separator: "\n"))
        XCTAssertFalse(model.set("draw.canvas", "0 300 110 5 5"), "太小")
        XCTAssertTrue(model.set("draw.canvas", "0 300 110 120 80"))
        XCTAssertEqual(frame.minX, 300, accuracy: 1)
        XCTAssertEqual(frame.minY, 110, accuracy: 1)
        use(.rect); drag([10, 10], [90, 60])
        let shape = CGPoint(x: frame.minX + 10, y: frame.minY + 10), mm = 72 / 25.4
        model.finishDrawing()
        XCTAssertEqual(frame.minX, shape.x - mm, accuracy: 1)
        XCTAssertEqual(frame.minY, shape.y - mm, accuracy: 1)
        let back = try Editor.open(model.data(.wsd)).document
        let figure = try XCTUnwrap(back.figures.values.first), own = try XCTUnwrap(model.document.figures.values.first)
        // 读回来的画布不留那 1 毫米，所以比图形的位置
        for i in 0..<2 { XCTAssertEqual(figure.offset![i] + figure.elements[0].bounds[i], own.offset![i] + own.elements[0].bounds[i], accuracy: 0.6) }
        XCTAssertEqual(figure.wraps, true)
        // 放上去、挪到位是一次撤销
        model = Editor()
        model.type("一段")
        let undos = model.undos.count
        XCTAssertTrue(model.set("draw.canvas", "0 300 110 120 80"))
        XCTAssertEqual(model.undos.count, undos + 1)
        run("edit.undo")
        XCTAssertFalse(model.isDrawing)
        // 画布还开着时，存盘和输出用收好的样子
        use(.rect); drag([20, 20], [60, 50])
        let size = model.outputLayout.figurePlaces[0].frame.size, stored = try XCTUnwrap(Editor.open(model.data(.native)).document.figures.values.first)
        XCTAssertTrue(model.isDrawing)
        XCTAssertEqual(size.width, 40 + 2 * mm, accuracy: 0.5)
        XCTAssertEqual(stored.width, size.width, accuracy: 0.5)
    }

    /// 插入图片：放在光标处，点一下出现方块，拖角等比缩放；放进画布里也可以，复制到别的文档还在
    func testPictures() throws {
        let canvas = Canvas()
        canvas.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let data = try XCTUnwrap(Host.services.png(canvas.finish(), width: 200, height: 100)), value = "96 " + data.base64EncodedString()
        XCTAssertTrue(model.set("insert.picture", value))
        XCTAssertFalse(model.set("insert.picture", "96 " + Data([1, 2, 3]).base64EncodedString()))
        let size = try XCTUnwrap(model.places.first?.frame.size), r = model.places[0].frame
        XCTAssertEqual(size.width / size.height, 2, accuracy: 0.01)
        XCTAssertTrue(touch("press", CGPoint(x: r.midX, y: r.midY), page: 0)); _ = touch("release", CGPoint(x: r.midX, y: r.midY), page: 0)
        XCTAssertEqual(model.session.board?.selection, [0])
        drag([size.width, size.height], [size.width / 2, size.height / 2])
        model.finishDrawing()
        XCTAssertEqual(model.places[0].frame.width, size.width / 2, accuracy: 0.5)
        XCTAssertEqual(model.places[0].frame.width / model.places[0].frame.height, 2, accuracy: 0.02)
        use(.line); drag([10, 10], [40, 40])
        XCTAssertTrue(model.set("insert.picture", value))
        XCTAssertEqual(model.activeFigure?.pictures?.count, 1)
        let clip = try XCTUnwrap(query("copy.shapes"))
        XCTAssertTrue(model.set("paste.shapes", clip))
        XCTAssertEqual(model.activeFigure?.pictures?.count, 2)
        model = Editor()
        XCTAssertTrue(model.set("paste.shapes", clip))
        XCTAssertEqual(model.document.pictures.count, 1)
    }

    /// 粘贴 GeoSketch 拷贝的对象；画好的普通图形送去 GeoSketch，那边改了存盘，这里跟着变
    func testGeoSketchBothWays() throws {
        var s = Sketch()
        let a = s.add(.freePoint(x: 0, y: 0), name: "A"), b = s.add(.freePoint(x: 3, y: 0), name: "B")
        s.add(.circle(center: a, through: b))
        XCTAssertTrue(model.set("insert.sketch", s.fragment))
        XCTAssertFalse(model.set("insert.sketch", "{}"))
        let figure = try XCTUnwrap(model.document.figures.values.first { $0.links != nil })
        XCTAssertEqual(figure.shapes.first { $0.kind == .circle && $0.radius! > 20 }!.radius!, 30 * pointsPerMM, accuracy: 0.05)
        XCTAssertEqual(Set((figure.texts ?? []).map { $0.paragraphs[0].plainText }), ["A", "B"])

        model.beginDrawing(try XCTUnwrap(model.places.first { model.figure(named: $0.name)?.links != nil }))
        model.editFigure { $0 = [] }
        use(.line); drag([10, 10], [60, 40])
        model.pick([0])
        XCTAssertTrue(run("draw.geosketch"))
        var sent = try JSONDecoder().decode(SentSketch.self, from: XCTUnwrap(model.query("sent")))
        XCTAssertNil(model.query("sent"), "取走就没有了")
        var there = try Sketch(json: sent.sketch)
        XCTAssertEqual(there.objects.filter { $0.kind == .line }.count, 1)
        XCTAssertEqual(shapes.first { $0.kind == .line }!.points[1][0], 60, accuracy: 0.05)
        there.add(.circle(center: there.objects[0].id, through: there.objects[1].id), label: LabelSpec(visible: false))
        sent.sketch = there.json
        let value = String(decoding: try JSONEncoder().encode(sent), as: UTF8.self)
        XCTAssertTrue(model.set("draw.sketch", value))
        XCTAssertEqual(shapes.filter { $0.kind == .circle }.count, 1)
        run("edit.undo")
        XCTAssertEqual(shapes.filter { $0.kind == .circle }.count, 0)
        // 离开画布以后也收得到；图删掉以后不再收
        model.finishDrawing()
        XCTAssertTrue(model.set("draw.sketch", value))
        XCTAssertFalse(model.isDrawing)
        XCTAssertEqual(model.document.figures[model.places[0].name]?.shapes.filter { $0.kind == .circle }.count, 1)
        model = Editor()
        XCTAssertFalse(model.set("draw.sketch", value))
        // 存成画板文件
        use(.line); drag([10, 10], [60, 40])
        run("draw.saveSketch")
        XCTAssertEqual(try Sketch(json: XCTUnwrap(query("exported"))).objects.filter { $0.kind == .line }.count, 1)
    }

    /// 正在编辑时，提示只在专门的一层里；打字、点按钮先离开画布；乱写的值不会出事
    func testBoardLayerAndBadValues() throws {
        use(.line); drag([50, 40], [70, 40])
        model.pick([0])
        XCTAssertFalse(model.drawBoard(page: 0).isEmpty)
        XCTAssertTrue(model.drawBoard(page: 1).isEmpty)
        let page = model.draw(page: 0, aid: true, marks: false, guides: true).count
        model.session.board = nil
        XCTAssertEqual(model.draw(page: 0, aid: true, marks: false, guides: true).count, page)
        for name in ["press", "drag", "hover", "release", "menu", "key", "field", "zoom", "sketch", "canvas", "cancel", "没有"] {
            for value in ["", "0", "a b c", "nan nan nan nan nan nan", "0 1e300 1e300 1 1 1", "-5 1 1 0 0 1", "99 1 1 14 0 1", "{}"] { _ = model.set("draw." + name, value) }
        }
        for name in ["color", "width", "dash", "arrows", "fill", "没有"] { for value in ["", "-1", "99", "x"] { _ = model.set("brush." + name, value) } }
        _ = model.query("cursor "); _ = model.query("cursor 0 1 1 14 0 1"); _ = model.query("drawing")
        // 每条命令在有画布、没有画布时都点一遍
        for name in Commands.all.keys.sorted() where name.hasPrefix("draw.") || name.hasPrefix("grid.") {
            model = Editor(); run(name)
            model = Editor(); use(.rect); drag([10, 10], [60, 50]); run(name); run(name)
            _ = model.drawBoard(page: 0); _ = model.query("form.sheet")
        }
        model = Editor(); use(.rect); drag([10, 10], [60, 50])
        model.insert(markup: "$x$")
        XCTAssertTrue(model.isDrawing); XCTAssertNotNil(query("message"))
        model.type("字")
        XCTAssertFalse(model.isDrawing)
        XCTAssertEqual(model.places.count, 1)
    }

    /// 线条和填充：选中时改图形，没有选中时改画笔
    func testBrush() throws {
        XCTAssertTrue(model.set("brush.color", "#C8372D") && model.set("brush.width", "0.5") && model.set("brush.dash", "1"))
        use(.rect); drag([10, 10], [60, 50])
        XCTAssertEqual([shapes[0].color, shapes[0].dash?.description], ["#C8372D", "[4.0, 3.0]"])
        XCTAssertEqual(shapes[0].width!, 0.5 * pointsPerMM, accuracy: 1e-9)
        XCTAssertTrue(model.set("brush.fill", "#DDE6F5 hatch") && model.set("brush.dash", "0"))
        XCTAssertEqual([shapes[0].fill, shapes[0].pattern?.rawValue, shapes[0].dash?.description], ["#DDE6F5", "hatch", nil])
        XCTAssertTrue(try XCTUnwrap(query("drawing")).contains("\"pattern\":\"hatch\""))
        XCTAssertEqual(model.session.brush.dash, [4, 3], "画笔不变")
        _ = model.set("brush.fill", "")
        XCTAssertNil(shapes[0].fill)
        use(.line); drag([80, 10], [120, 50]); _ = model.set("brush.arrows", "2")
        XCTAssertEqual([shapes[1].kind == .arrow, shapes[1].startsWithArrow], [true, true])
    }

    /// 查找到图里的字：进入那幅图并选中它
    func testFindInFigure() throws {
        model.type("正文")
        use(.label); drag([30, 30], [30, 30])
        model.endTool(); model.finishDrawing()
        run("edit.find")
        XCTAssertTrue(model.set("search.query", String(decoding: try JSONEncoder().encode(TextSearch(pattern: "A")), as: UTF8.self)))
        run("edit.findNext")
        XCTAssertTrue(model.isDrawing)
        XCTAssertEqual(model.session.board?.selection.count, 1)
        XCTAssertEqual(model.matchRects(page: 0).count, 1)
    }

    // MARK: 部件

    private func pick(_ section: String, _ title: String) {
        XCTAssertTrue(run("parts." + section))
        XCTAssertTrue(model.set("form.sheet.点一个开始画/" + title, ""), title)
        XCTAssertNil(model.sheet)
    }
    private func item(_ title: String) -> PartLibrary.Item { Settings.shared.parts.sections.flatMap(\.items).first { $0.title == title }! }
    private var parts: [Part] { model.activeFigure?.links?.compactMap(\.part) ?? [] }

    /// 库里每一项都有小图、能放、能改参数、能存进 .wsd 再接着改
    func testEveryPart() throws {
        let map = Settings.shared.map
        var album: [(String, Figure)] = []
        for section in Settings.shared.parts.sections {
            for item in section.items where item.command == nil {
                XCTAssertNotNil(model.partSample(item), item.title)
                guard item.label == nil else { continue }
                model = Editor()
                (model.session.snapsToGrid, model.session.zoom) = (false, 1)
                run("insert.canvas")
                model.choosePart(item)
                let count = model.part(item)!.pointCount
                if count == 2 { drag([60, 60], [130, 100]) } else { for p in [[60.0, 90.0], [130, 92], [100, 40], [100, 50]].prefix(count) { click(p[0], p[1]) } }
                XCTAssertEqual(parts.count, item.ring?.count ?? 1, item.title)
                XCTAssertFalse(elements.isEmpty, item.title)
                if model.session.tool != nil { press("escape"); press("escape") }
                let fields = Settings.shared.parts.fields[parts[0].kind.rawValue]
                XCTAssertNotNil(fields, item.title)
                let old = model.document, kinds = parts.map(\.kind)
                model.finishDrawing()
                // 存成 .wsd 和自己的格式，读回来还是部件
                let data = try model.document.wsdData(map: map), back = try Document.wsd(data, name: "", map: map)
                XCTAssertEqual(back.figures.values.first?.links?.compactMap(\.part).map(\.kind), kinds, item.title)
                let markup = Settings.shared.engine.markup, own = try DocumentFile.read(DocumentFile(old, markup: markup).data(markup: markup), markup: markup)
                XCTAssertEqual(own.figures.values.first?.links, old.figures.values.first?.links, item.title)
                album.append((item.title, model.document.figures.values.first!))
            }
        }
        // 全部放进一份文档，拿去和 EE 对照
        guard let folder = ProcessInfo.processInfo.environment["PART_OUT"] else { return }
        model = Editor()
        for (title, figure) in album {
            let name = model.freeFigureName
            model.edit { d, s in d.figures[name] = figure; return CaretSelection(d.insert([.text(title, .normal), .figure(name), .text("　", .normal)], at: d.clear(s))) }
        }
        try model.document.wsdData(map: map).write(to: URL(fileURLWithPath: folder + "/部件.wsd"))
    }

    func testPartEditing() throws {
        run("insert.canvas")
        pick("common", "折式弹簧")
        drag([40, 40], [140, 40])
        XCTAssertNil(model.session.tool)
        XCTAssertEqual(parts.first?.points, [[0, 0], [100, 0]])
        let before = shapes
        // 双击打开窗口改圈数
        click(90, 40, clicks: 2)
        XCTAssertTrue(model.sheet is PartSheet)
        XCTAssertTrue(model.set("form.sheet.参数/圈数", "12"))
        XCTAssertTrue(model.set("form.sheet.底部/完成", ""))
        XCTAssertEqual(parts[0].values["count"], 12)
        XCTAssertNotEqual(shapes, before)
        // 拖一头的方块；转 90 度以后还是弹簧；撤销都能回来
        drag([140, 40], [160, 60])
        XCTAssertEqual(parts[0].points[1], [120, 20])
        run("draw.rotateRight")
        XCTAssertEqual(parts.count, 1)
        XCTAssertEqual(parts[0].points[1][0], -20, accuracy: 1e-6)
        // 改线条颜色，数据也跟着改
        XCTAssertTrue(model.set("brush.color", "#FF0000"))
        XCTAssertEqual(parts[0].color, "#FF0000")
        XCTAssertTrue(shapes.allSatisfy { $0.color == "#FF0000" })
        for _ in 0..<5 { run("edit.undo") }
        XCTAssertTrue(parts.isEmpty)
    }

    /// 连接线吸到连接点上，图形挪动时跟着走，复制时一起复制
    func testConnector() throws {
        run("insert.canvas")
        use(.rect); drag([20, 40], [60, 80])
        use(.rect); drag([160, 40], [200, 80])
        pick("connector", "折线（箭头）")
        click(62, 61); click(158, 58)
        XCTAssertEqual(parts.first?.ends, [.init(group: 1, index: 6), .init(group: 2, index: 14)])
        XCTAssertEqual(model.partPoints, [])
        press("escape"); press("escape")
        let link = try XCTUnwrap(model.activeFigure?.links?.first)
        XCTAssertEqual(link.origin, [60, 60])
        XCTAssertEqual(link.part?.points[1], [100, 0])
        drag([160, 50], [160, 90])
        XCTAssertEqual(parts.first?.points.last, [100, 40])
        // 连同两个方框复制一份，新的线接新的方框
        run("edit.selectAll")
        let clip = try XCTUnwrap(model.copiedShapes)
        XCTAssertTrue(model.paste(shapes: String(decoding: clip, as: UTF8.self)))
        XCTAssertEqual(parts.count, 2)
        XCTAssertNotEqual(parts[1].ends?[0]?.group, 1)
        // 一头接着的方框删了，那一头就不接了，线留着
        let first = elements.firstIndex { $0.group == 1 }!
        model.pick([first])
        run("draw.delete")
        XCTAssertEqual(parts[0].ends?[0], .some(nil))
        XCTAssertNotNil(parts[0].ends?[1] ?? nil)
    }

    /// 尺寸写量出来的大小；拖一点就重量
    func testDimension() throws {
        run("insert.canvas")
        let mm = 72 / 25.4
        pick("dimension", "水平、竖直")
        click(40, 100); click(40 + 20 * mm, 110); click(60, 60)
        func shown() -> [String] { model.activeFigure?.texts?.map { $0.paragraphs[0].plainText } ?? [] }
        XCTAssertEqual(shown(), ["20"])
        let end = model.partPoints[1]
        drag(end, [40 + 30 * mm, 110])
        XCTAssertEqual(shown(), ["30"])
        press("space")
        XCTAssertTrue(model.set("form.sheet.参数/写什么", "2a"))
        XCTAssertTrue(model.set("form.sheet.底部/完成", ""))
        XCTAssertEqual(shown(), ["2a"])
        pick("dimension", "角度")
        click(40, 60); click(90, 60); click(40, 10); click(60, 40)
        XCTAssertEqual(shown().last, "90°")
        // 光标在另一边，量的是另一个角
        pick("dimension", "角度")
        click(40, 60); click(90, 60); click(40, 10); click(30, 80)
        XCTAssertEqual(shown().last, "270°")
    }

    /// 环是一条条键；换掉其中一条；写上元素字母，键让开；拖一个顶点，两条键一起动
    func testBonds() throws {
        run("insert.canvas")
        pick("ring", "六元环")
        drag([100, 80], [100, 40])
        XCTAssertEqual(parts.map { $0.values["form"] }, Array(repeating: 0, count: 6))
        pick("bond", "双键")
        let a = parts[0].points, o = model.activeFigure!.links![0].origin, middle = [o[0] + a[1][0] * 0.4, o[1] + a[1][1] * 0.4]
        click(middle[0], middle[1])
        XCTAssertEqual(parts[0].values["form"], 1)
        XCTAssertEqual(parts.count, 6)
        pick("element", "N")
        click(100, 40)
        XCTAssertEqual(parts.filter { $0.values["trimA"] != nil || $0.values["trimB"] != nil }.count, 2)
        press("escape")
        // 删掉字母，键又画到头
        model.pick([elements.firstIndex { if case .text = $0 { true } else { false } }!])
        run("draw.delete")
        XCTAssertTrue(parts.allSatisfy { $0.values["trimA"] == nil && $0.values["trimB"] == nil })
        let g = model.activeFigure!.links![0].group
        model.pick(Set(elements.indices.filter { elements[$0].group == g }))
        drag(model.partPoints[0], [100, 30])
        let tops = model.activeFigure!.links!.flatMap { l in l.part!.points.map { [l.origin[0] + $0[0], l.origin[1] + $0[1]] } }.filter { abs($0[1] - 30) < 0.01 }
        XCTAssertEqual(tops.count, 2)
    }
}
