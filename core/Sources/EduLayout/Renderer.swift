import CoreBase
import EduCore

/// 编辑提示的开关和颜色。输出时用 `.output`，全部关闭。
public struct RenderOptions {
    public var mathAid: Color?
    public var marks: Color?
    public var guides = false
    /// 题里空着的地方写什么提示
    public var prompts: [Document.Blank.Name: String] = [:]
    /// 模板里空着的段写什么提示，按第几段。这些段不画回车符，免得和字叠在一起
    public var writingHints: [Int: String] = [:]
    public var slot = Color(hex: "#8F98A8")
    public var categoryColors: [QuestionClass: Color] = [:]
    public var answerGuide = Color.gray
    public var analysisGuide = Color.red

    public init() {}
    public static let output = RenderOptions()
}

public struct Renderer {
    public var options: RenderOptions
    public init(options: RenderOptions) { self.options = options }

    /// 画一页的内容，上下文须为 y 向下、单位为磅。
    public func draw(page index: Int, of layout: DocumentLayout, in context: Canvas) {
        let page = layout.pages[index]
        draw(page.backdrop, in: context)
        for panel in page.panels { draw(panel, in: context) }
        for figure in page.figures { draw(figure, in: context) }
        for line in page.lines { draw(line.ops, in: context) }
        for line in page.notes { draw(line.ops, in: context) }
        draw(page.furniture, in: context)
        if options.guides { drawGuides(page, layout, in: context) }
        if !options.prompts.isEmpty || !options.writingHints.isEmpty { drawPrompts(page, layout.document, in: context) }
        if let color = options.marks { drawParagraphEnds(page, color, in: context) }
    }

    func draw(_ ops: [Op], in context: Canvas) {
        for op in ops {
            switch op {
            case .glyphs(let line, let p, let ink): text(line, p, color(ink), context)
            case .fill(let path, let ink, let isHatch):
                context.saveGState()
                context.addPath(path)
                if isHatch {
                    let box = path.boundingBox, step: CGFloat = 4
                    context.clip()
                    context.setStrokeColor(color(ink))
                    context.setLineWidth(0.5)
                    var x = box.minX - box.height
                    while x < box.maxX {
                        context.move(to: CGPoint(x: x, y: box.maxY))
                        context.addLine(to: CGPoint(x: x + box.height, y: box.minY))
                        x += step
                    }
                    context.strokePath()
                } else {
                    context.setFillColor(color(ink))
                    context.fillPath(using: .evenOdd)
                }
                context.restoreGState()
            case .shade(let path, let shade): draw(shade, path, in: context)
            case .pdf(let image, let rect, let crop): image.draw(in: context, rect: rect, crop: crop)
            case .image(let image, let rect):
                context.image(image, in: rect)
            case .hint(let line, let p): if options.marks != nil { text(line, p, options.slot, context) }
            case .placed(let ops, let transform):
                context.saveGState()
                context.concatenate(transform)
                draw(ops, in: context)
                context.restoreGState()
            case .figure, .piece, .pieceEnd: break
            case .mark(let line, let p): if let c = options.marks { text(line, p, c, context) }
            case .rule(let rect, let ink):
                context.setFillColor(color(ink))
                context.fill(rect)
            case .stroke(let path, let width, let ink, let dashed, let cap, let pattern):
                context.saveGState()
                context.setStrokeColor(color(ink))
                context.setLineWidth(width)
                context.setLineJoin(.round)
                context.setLineCap(cap)
                if !pattern.isEmpty { context.setLineDash(pattern) }
                else if dashed { context.setLineDash([3, 2.5]) }
                context.addPath(path)
                context.strokePath()
                context.restoreGState()
            case .slot(let rect):
                context.saveGState()
                context.setStrokeColor(options.slot)
                context.setLineWidth(0.7)
                context.setLineDash([1.6, 1.4])
                context.stroke(rect)
                context.restoreGState()
            }
        }
    }

    private func draw(_ shade: Shade, _ path: DrawPath, in context: Canvas) {
        let box = path.boundingBoxOfPath
        guard !box.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(shade.opacity)
        context.addPath(path)
        context.clip(using: .evenOdd)
        if let g = shade.gradient {
            // 起点、终点取图形外框在这个方向上的两端
            let a = g.angle * .pi / 180, d = CGPoint(x: cos(a), y: sin(a)), half = (abs(d.x) * box.width + abs(d.y) * box.height) / 2
            context.gradient(zip(g.stops, g.colors).map { (CGFloat($0), Color(hex: $1)) }, from: CGPoint(x: box.midX - d.x * half, y: box.midY - d.y * half),
                             to: CGPoint(x: box.midX + d.x * half, y: box.midY + d.y * half))
            return
        }
        guard let pattern = shade.pattern else {
            context.setFillColor(Color(hex: shade.fill))
            context.fill(box)
            return
        }
        if let back = shade.back {
            context.setFillColor(Color(hex: back))
            context.fill(box)
        }
        context.setStrokeColor(Color(hex: shade.fill))
        // 粗细、叉的大小和铺法读自 EE 导出的 PDF：图案一格一格铺满，格子从 phase 算起
        context.setLineWidth(0.32)
        let step = max(shade.spacing, 1), o = shade.phase
        if pattern == .cross {
            let arm = step / 4
            for y in stride(from: o.y + (((box.minY - o.y) / step).rounded(.down) + 0.5) * step, to: box.maxY + arm, by: step) {
                for x in stride(from: o.x + (((box.minX - o.x) / step).rounded(.down) + 0.5) * step, to: box.maxX + arm, by: step) {
                    context.move(to: CGPoint(x: x - arm, y: y - arm)); context.addLine(to: CGPoint(x: x + arm, y: y + arm))
                    context.move(to: CGPoint(x: x - arm, y: y + arm)); context.addLine(to: CGPoint(x: x + arm, y: y - arm))
                }
            }
        } else {
            // 斜线上 x + y（反方向为 x − y）是间距的整数倍
            let side: CGFloat = pattern == .hatch ? 1 : -1
            let ends = [box.minY, box.maxY].map { ($0 - o.y) * side }, low = box.minX - o.x + ends.min()!, high = box.maxX - o.x + ends.max()!
            for sum in stride(from: (low / step).rounded(.up) * step, through: high, by: step) {
                context.move(to: CGPoint(x: o.x + sum - (box.minY - o.y) * side, y: box.minY))
                context.addLine(to: CGPoint(x: o.x + sum - (box.maxY - o.y) * side, y: box.maxY))
            }
        }
        context.strokePath()
    }

    private func color(_ ink: Ink) -> Color {
        if ink.isMath, let aid = options.mathAid { return aid }
        return Color(hex: ink.hex)
    }

    private func text(_ line: TextLine, _ point: CGPoint, _ color: Color, _ context: Canvas) {
        context.setFillColor(color)
        context.text(line, at: point)
    }

    func draw(_ panel: Panel, in context: Canvas) {
        // 上下边线画在框里侧半个线宽处，左右两边正压在框上（在 EE 里量的）
        let line = CGFloat(panel.border?.width ?? 0), half: CGFloat = min(line, max(panel.frame.height, 0)) / 2, box = panel.frame.insetBy(dx: 0, dy: half)
        let radius = min(panel.border?.radius ?? 0, box.height / 2)
        let path = DrawPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius)
        if panel.border?.hasShadow == true, let border = panel.border {
            // 整个框往右下挪半毫米的浅灰块，框里面是白的（在 EE 里量的）
            let outer = panel.frame.insetBy(dx: -border.width / 2, dy: 0), shift = 0.5 * pointsPerMM
            context.addPath(DrawPath(roundedRect: outer.offsetBy(dx: shift, dy: shift), cornerWidth: radius, cornerHeight: radius))
            context.setFillColor(Color(hex: "#C0C0C0"))
            context.fillPath()
            context.addPath(path)
            context.setFillColor(Color(hex: panel.fill ?? "#FFFFFF"))
            context.fillPath()
        } else if let fill = panel.fill {
            context.addPath(path)
            context.setFillColor(Color(hex: fill))
            context.fillPath()
        }
        if let border = panel.border {
            context.saveGState()
            context.addPath(path)
            context.setStrokeColor(Color(hex: border.color))
            context.setLineWidth(border.width)
            if border.dashed { context.setLineDash([3, 2.5]) }
            context.strokePath()
            context.restoreGState()
        }
    }

    // MARK: 只在屏幕上出现的提示

    /// 试题范围：题头圆点、虚线、末尾短横（A04 09:31）；答案和解析下的虚线（A04 04:15）。
    private func drawGuides(_ page: LaidPage, _ layout: DocumentLayout, in context: Canvas) {
        let doc = layout.document
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineWidth(0.7)

        var groups: [(ref: QuestionRef, lines: [LaidLine])] = []
        for line in page.lines {
            guard let ref = doc.paragraphs[line.paragraph].question else { continue }
            if groups.last?.ref.id == ref.id, groups.last?.lines.last?.origin == line.origin { groups[groups.count - 1].lines.append(line) } else { groups.append((ref, [line])) }
        }
        for group in groups {
            guard let first = group.lines.first, let last = group.lines.last else { continue }
            let x = first.origin - 13
            let color = options.categoryColors[group.ref.category] ?? .gray
            let startsHere = doc.paragraphs[first.paragraph].kind == .questionTitle
            let endsHere = last.isParagraphEnd && doc.questionRange(at: last.paragraph)?.upperBound == last.paragraph
            let top = first.frame.midY, bottom = last.frame.maxY - 4
            context.setStrokeColor(color.withAlphaComponent(0.75))
            context.setLineDash([1.5, 2])
            context.strokeLineSegments(between: [CGPoint(x: x, y: top), CGPoint(x: x, y: bottom)])
            context.setLineDash([])
            // 只有一行的题只画圆点
            if endsHere, bottom - top > 8 { context.strokeLineSegments(between: [CGPoint(x: x, y: bottom), CGPoint(x: x + 6, y: bottom)]) }
            if startsHere {
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: x - 3, y: top - 3, width: 6, height: 6))
            }
        }

        context.setLineDash([2.5, 2.5])
        for line in page.lines {
            let kind = doc.paragraphs[line.paragraph].kind
            guard kind == .answer || kind == .analysis else { continue }
            context.setStrokeColor((kind == .answer ? options.answerGuide : options.analysisGuide).withAlphaComponent(0.6))
            let y = line.frame.maxY - 1.5
            context.strokeLineSegments(between: [CGPoint(x: line.origin, y: y), CGPoint(x: line.limit, y: y)])
        }
    }

    /// 空着的选项、答案后面的灰字，只在屏幕上，写了字就没有了
    private func drawPrompts(_ page: LaidPage, _ document: Document, in context: Canvas) {
        for line in page.lines {
            let style = document.paragraphs[line.paragraph].style
            if let hint = options.writingHints[line.paragraph], line.isParagraphEnd {
                let text = FontCache.shared.line(hint, FontCache.shared.font(style.cjkFont, style.size * 0.85))
                let at = line.spots.first { $0.path.isEmpty && $0.offset == 0 }?.x ?? line.frame.minX
                let width = FontCache.shared.width(text)
                let shift = style.align == .center ? width / 2 : style.align == .right ? width : 0
                let x = max(line.origin, at - shift)
                self.text(text, CGPoint(x: x, y: line.baseline), options.slot, context)
            }
            for blank in document.blanks(in: line.paragraph) {
                guard let words = options.prompts[blank.name], let spot = line.spots.first(where: { $0.path.isEmpty && $0.offset == blank.offset && !$0.isLineEnd }) else { continue }
                let text = FontCache.shared.line(words, FontCache.shared.font(style.cjkFont, style.size * 0.85)), width = FontCache.shared.width(text)
                // 后面还有选项时写在两个选项中间，放不下就不写；在段末的让开段落标记
                let next = blank.name == .option ? line.spots.filter { $0.path.isEmpty && $0.offset == blank.offset + 1 && $0.x > spot.x }.map(\.x).min() : nil
                let x = next == nil ? line.frame.maxX + 14 : spot.x + 3
                if let next, x + width > next - 12 { continue }
                self.text(text, CGPoint(x: x, y: line.baseline), options.slot, context)
            }
        }
    }

    private func drawParagraphEnds(_ page: LaidPage, _ color: Color, in context: Canvas) {
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(0.6)
        for line in page.lines where line.isParagraphEnd && options.writingHints[line.paragraph] == nil {
            let x = line.frame.maxX + 3, y = line.baseline
            context.strokeLineSegments(between: [
                CGPoint(x: x + 5, y: y - 5), CGPoint(x: x + 5, y: y - 1.5),
                CGPoint(x: x + 5, y: y - 1.5), CGPoint(x: x, y: y - 1.5),
                CGPoint(x: x, y: y - 1.5), CGPoint(x: x + 2, y: y - 3.3),
                CGPoint(x: x, y: y - 1.5), CGPoint(x: x + 2, y: y + 0.3),
            ])
        }
        context.restoreGState()
    }
}
