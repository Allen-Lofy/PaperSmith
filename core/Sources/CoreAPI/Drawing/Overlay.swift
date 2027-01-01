import CoreBase
import EduCore
import EduLayout

// 画布在屏幕上的样子：栅格，虚线框、选中的点、拖动时的预览。只在编辑时显示，不进打印和 PDF

extension Editor {
    /// 画布上的栅格。界面用相乘的方式叠在页面上，字和图形就不会被盖住
    func drawGrids(page: Int) -> [DrawCommand] {
        let canvas = Canvas(), active = activePlace, ink = Settings.shared.color("grid"), zoom = session.zoom
        for place in places where place.page == page && (place == active || session.showsGridAlways) {
            guard let figure = place == active ? activeFigure : document.figures[place.name], !figure.shapes.isEmpty || place == active else { continue }
            let grid = placedGrid(figure, at: place), scale = place.frame.width / max(figure.width, 0.1)
            canvas.saveGState()
            canvas.translateBy(x: place.frame.minX, y: place.frame.minY)
            canvas.scaleBy(x: scale, y: scale)
            for rule in grid.rules(zoom: zoom) {
                canvas.setStrokeColor(ink.withAlphaComponent(rule.alpha))
                canvas.setLineWidth(rule.width / zoom / scale)
                for line in grid.lines(rule, width: figure.width, height: figure.height) { canvas.strokeLineSegments(between: line.map { CGPoint(x: $0[0], y: $0[1]) }) }
            }
            if let dots = grid.dots(zoom: zoom) {
                canvas.setFillColor(ink.withAlphaComponent(dots.alpha))
                let r = 0.5 / zoom / scale
                for p in grid.points(every: dots.step, width: figure.width, height: figure.height) { canvas.addRect(CGRect(x: p[0] - r, y: p[1] - r, width: 2 * r, height: 2 * r)) }
                canvas.fillPath()
            }
            canvas.restoreGState()
        }
        return canvas.finish()
    }

    /// 画布的虚线框、选中的点、变换的方块、拖动时的预览
    func drawBoard(page: Int) -> [DrawCommand] {
        guard let place = activePlace, place.page == page, let space = figureSpace, let figure = activeFigure, let board = session.board else { return [] }
        let canvas = Canvas(), accent = Settings.shared.color("accent"), red = Settings.shared.color("redPen"), white = Color(red: 1, green: 1, blue: 1)
        // 线宽和方块按屏幕算，缩放时不变
        let one = 1 / session.zoom
        canvas.setLineWidth(one)
        func dashed(_ rect: CGRect, _ color: Color, _ lengths: [CGFloat]) {
            canvas.setStrokeColor(color)
            canvas.setLineDash(lengths.map { $0 * one })
            canvas.stroke(rect)
            canvas.setLineDash([])
        }
        func grip(_ p: CGPoint, _ size: Double, isRound: Bool = false, fill: Color? = nil, line: Color? = nil) {
            let r = CGRect(x: p.x - size / 2 * one, y: p.y - size / 2 * one, width: size * one, height: size * one), path = isRound ? DrawPath(ellipseIn: r) : DrawPath(rect: r)
            canvas.setFillColor(fill ?? white)
            canvas.addPath(path)
            canvas.fillPath()
            canvas.setStrokeColor(line ?? accent)
            canvas.addPath(path)
            canvas.strokePath()
        }
        func box(_ b: [Double]) -> CGRect {
            let a = pagePoint([b[0], b[1]]), c = pagePoint([b[2], b[3]])
            return CGRect(x: a.x, y: a.y, width: c.x - a.x, height: c.y - a.y)
        }
        func preview(_ elements: [Figure.Element]) {
            var copy = figure
            (copy.elements, copy.labels) = (elements, [])
            canvas.saveGState()
            canvas.translateBy(x: space.frame.minX, y: space.frame.minY)
            canvas.scaleBy(x: space.scale, y: space.scale)
            Settings.shared.engine.draw(copy, of: document, in: canvas)
            canvas.restoreGState()
        }
        dashed(movedFrame ?? space.frame, accent.withAlphaComponent(0.55), [4, 3])

        var elements = figure.elements, isPreview = false
        if let action = session.mouse.action, session.mouse.hasMoved, var new = changed(action) {
            // 接在上面的线跟着动。只是画出来看，松手后按改完的图重算
            let still = (figure.links ?? []).filter { l in !board.selection.contains { elements.indices.contains($0) && elements[$0].group == l.group } }
            var links = still
            follow(&new, &links, bonds: false)
            // 原来的样子变淡，留在下面作对照（B02 02:40）
            canvas.setFillColor(white.withAlphaComponent(0.72))
            canvas.fill(space.frame.insetBy(dx: -one, dy: -one))
            preview(new)
            (elements, isPreview) = (new, true)
        }
        if session.tool != nil { preview(sketching) }

        let picked = board.selection.sorted().filter(elements.indices.contains)
        if showsGrips, let b = Figure.bounds(of: picked.map { elements[$0] }) {
            let r = box(b)
            dashed(r, accent, [4, 3])
            if !isPreview {
                for (kind, p) in gripPoints { if case .rotate = kind { grip(p, 7, isRound: true) } else { grip(p, 7) } }
                canvas.setStrokeColor(accent)
                canvas.addPath(DrawPath(ellipseIn: CGRect(x: r.midX - 3 * one, y: r.midY - 3 * one, width: 6 * one, height: 6 * one)))
                canvas.strokePath()
            }
        } else {
            // 坐标轴、函数和 GeoSketch 图形画一个总的框
            let linked = Set((figure.links ?? []).map(\.group)).intersection(picked.compactMap { elements[$0].group })
            for g in linked.sorted() { if let b = Figure.bounds(of: elements.filter { $0.group == g }) { dashed(box(b).insetBy(dx: -3 * one, dy: -3 * one), accent, [2, 2]) } }
            for i in picked where !(elements[i].group.map(linked.contains) ?? false) {
                if case .shape = elements[i], picked.count == 1 || !session.mouse.nodes.isEmpty { continue }
                dashed(box(elements[i].bounds).insetBy(dx: -2 * one, dy: -2 * one), accent, [2, 2])
            }
        }
        if !isPreview {
            for end in axisEnds { grip(pagePoint(end.point), 7) }
            for p in partPoints { grip(pagePoint(p), 7) }
            for p in shownPorts { grip(pagePoint(p), 5, isRound: true, line: red) }
            for (node, point, isHandle) in shownNodes {
                let isPicked = session.mouse.nodes.contains(node)
                grip(pagePoint(point), 6, isRound: isHandle, fill: isPicked ? red : nil, line: isPicked ? red : nil)
            }
        }
        if case .marquee? = session.mouse.action, session.mouse.hasMoved {
            let m = marquee, r = box([m.minX, m.minY, m.maxX, m.maxY])
            canvas.setFillColor(accent.withAlphaComponent(0.08))
            canvas.fill(r)
            dashed(r, accent, [3, 2])
        }
        return canvas.finish()
    }
}
