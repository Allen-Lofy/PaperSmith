import CoreBase
import EduCore
import EduLayout

// 绘图和栅格的命令，以及界面交来的鼠标、按键

extension Commands {
    static func addDrawing(_ add: (_ id: String, _ isOn: @escaping (Editor) -> Bool, _ isEnabled: @escaping (Editor) -> Bool, _ run: @escaping (Editor) -> Void) -> Void) {
        let off: (Editor) -> Bool = { _ in false }, always: (Editor) -> Bool = { _ in true }
        let hasShapes: (Editor) -> Bool = { $0.session.board?.selection.isEmpty == false }, hasSeveral: (Editor) -> Bool = { ($0.session.board?.selection.count ?? 0) > 1 }
        let hasFigure: (Editor) -> Bool = { $0.activeFigure.map { !$0.elements.isEmpty } ?? false }

        add("insert.canvas", off, always) { $0.insertCanvas() }
        for tool in DrawTool.allCases where tool != .part { add("draw.\(tool.rawValue)", { $0.session.tool == tool }, always) { $0.choose(tool) } }
        for sides in 3...12 {
            add("draw.polygon\(sides)", { $0.session.tool == .polygon && $0.session.brush.sides == sides }, always) { e in
                e.session.brush.sides = sides
                if e.session.tool != .polygon { e.choose(.polygon) }
            }
        }
        add("draw.function", off, always) { $0.editAxes(addingCurve: true) }
        add("draw.editAxes", off, { $0.onlyLink.map { $0.part == nil } ?? false }) { $0.editAxes() }
        for section in ["curve", "common", "connector", "dimension", "ring", "bond", "element"] { add("parts.\(section)", off, always) { $0.sheet = PartsSheet(section) } }
        add("parts.edit", off, { $0.onlyLink?.part != nil }) { $0.editPart() }
        add("draw.geosketch", off, hasFigure) { $0.sendSketch() }
        add("draw.saveSketch", off, hasFigure) { $0.exportSketch() }
        add("draw.close", off, { $0.isDrawing }) { $0.finishDrawing() }
        add("draw.delete", off, hasShapes) { $0.removeSelected() }
        for order in Editor.Order.allCases { add("draw.\(order.rawValue)", off, hasShapes) { $0.reorderSelected(order) } }
        for kind in Editor.FigureLayout.allCases { add("draw.place.\(kind.rawValue)", { $0.figureLayout == kind }, { $0.isDrawing }) { $0.arrangeFigure(kind) } }
        for kind in Editor.Alignment.allCases { add("draw.align.\(kind.rawValue)", off, hasSeveral) { $0.alignSelected(kind) } }
        add("draw.lock", { $0.session.board?.isLocked == true }, { $0.isDrawing }) { $0.session.board?.isLocked.toggle() }
        add("draw.group", off, hasSeveral) { $0.groupSelected() }
        add("draw.ungroup", off, { e in e.selectedElements.contains { $0.group != nil } }) { $0.ungroupSelected() }
        add("draw.explode", off, hasShapes) { $0.explodeSelected() }
        add("draw.ornament", off, hasShapes) { e in
            var figure = Figure(width: 0, height: 0)
            figure.elements = e.selectedElements
            do { e.sheet = OrnamentSheet(try Ornament(name: e.freeOrnamentName("我的装饰"), figure: figure, size: 10.5)) } catch { e.say((error as? LocalizedError)?.errorDescription ?? "这些图形做不成装饰") }
        }
        add("draw.transform", { $0.session.board?.isTransforming == true }, hasShapes) { e in e.session.tool = nil; e.session.board?.isTransforming.toggle() }
        add("draw.rotate", off, hasShapes) { $0.sheet = RotationSheet() }
        add("draw.rotateLeft", off, hasShapes) { $0.turnSelected { .rotate(-90, around: $0) } }
        add("draw.rotateRight", off, hasShapes) { $0.turnSelected { .rotate(90, around: $0) } }
        add("draw.flipHorizontal", off, hasShapes) { $0.turnSelected { .scale(-1, 1, around: $0) } }
        add("draw.flipVertical", off, hasShapes) { $0.turnSelected { .scale(1, -1, around: $0) } }

        // 栅格：点按钮依次换下一种，菜单里直接选；视角决定是方格还是斜格
        let styles = FigureGrid.Style.allCases
        add("grid.next", { $0.grid.style != .none }, always) { e in e.setGrid { $0.style = styles[($0.style.rawValue + 1) % styles.count] } }
        for style in styles { add("grid.\(style)", { $0.grid.style == style }, always) { $0.setGrid { $0.style = style } } }
        add("grid.view", { $0.grid.view != .front }, always) { e in e.setGrid { $0.view = $0.view == .front ? .isoTop : .front } }
        for view in FigureGrid.View.allCases { add("grid.\(view)", { $0.grid.view == view }, always) { $0.setGrid { $0.view = view; if view != .front, $0.style == .none { $0.style = .mesh } } } }
        add("grid.always", { $0.session.showsGridAlways }, always) { $0.session.showsGridAlways.toggle() }
        add("grid.snap", { $0.session.snapsToGrid }, always) { $0.session.snapsToGrid.toggle() }
    }
}

extension Editor {
    /// 名字在 draw. 后面，值的写法见 edu.h
    func setDrawing(_ name: String, _ value: String) -> Bool {
        switch name {
        case "press": return Touch(value).map { press($0) } ?? false
        case "drag": return Touch(value).map { track($0, isPressed: true) } ?? false
        case "hover": return Touch(value).map { track($0, isPressed: false) } ?? false
        case "release": return Touch(value).map { release($0) } ?? false
        case "menu": return Touch(value).map { rightPress($0) } ?? false
        case "key": return press(key: value)
        case "field": guard session.field != nil else { return false }; endField(value)
        case "cancel": guard session.field != nil else { return false }; endField()
        case "zoom": guard let zoom = Double(value), zoom > 0.01, zoom < 1000 else { return false }; session.zoom = zoom
        case "sketch": return receive(sketch: value)
        case "canvas":
            let n = value.split(separator: " ").compactMap { Double($0) }
            guard n.count == 5, layout.pages.indices.contains(Int(n[0])), n[3] > 12, n[4] > 12 else { return false }
            insertCanvas(CGRect(x: n[1], y: n[2], width: n[3], height: n[4]), page: Int(n[0]))
        default: return false
        }
        return true
    }

    /// 界面要知道的画布状态
    private struct Board: Encodable {
        struct Pen: Encodable { var color: String, width: Double, dash: Int?, arrows: Int, fill: String?, pattern: String?, sides: Int }
        /// 有打开的画布；手里拿着工具；选了几个图形
        var isOpen: Bool, tool: String?, selected: Int
        var pen: Pen
        /// 选中的是坐标轴、函数或 GeoSketch 图形
        var isSketch: Bool
        /// 栅格要不要画
        var hasGrid: Bool
        /// 画布在页面上的位置：页 x y 宽 高
        var frame: [Double]?
    }
    var boardState: Data? {
        let b = shownBrush, dashes = Settings.shared.drawing.dashes
        return json(Board(isOpen: isDrawing, tool: session.tool?.rawValue, selected: session.board?.selection.count ?? 0,
                          pen: .init(color: b.color, width: (b.width / pointsPerMM * 100).rounded() / 100, dash: dashes.firstIndex { $0.dash == b.dash }, arrows: Brush.Arrows.allCases.firstIndex(of: b.arrows)!,
                                     fill: b.fill, pattern: b.pattern?.rawValue, sides: b.sides),
                          isSketch: onlyLink.map { $0.part == nil } ?? false, hasGrid: isDrawing || session.showsGridAlways, frame: activePlace.map { [Double($0.page), $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] }))
    }
}
