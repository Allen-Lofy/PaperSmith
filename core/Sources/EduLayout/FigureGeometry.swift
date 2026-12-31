import CoreBase
import EduCore

public extension Figure.Shape {
    /// 图形的轨迹，不含箭头。
    var outline: DrawPath? {
        if kind == .path { return Self.trace(path ?? "") }
        let points = points.map { CGPoint(x: $0[0], y: $0[1]) }, path = DrawPath()
        guard let first = points.first else { return nil }
        switch kind {
        case .circle:
            let r = radius ?? 10
            path.addEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
        case .rect, .ellipse:
            guard points.count == 2 else { return nil }
            let box = CGRect(x: min(first.x, points[1].x), y: min(first.y, points[1].y), width: abs(points[1].x - first.x), height: abs(points[1].y - first.y))
            if kind == .rect { path.addRect(box) } else { path.addEllipse(in: box) }
        case .quad where points.count == 3:
            path.move(to: first)
            path.addQuadCurve(to: points[2], control: points[1])
        default:
            path.addLines(between: points)
            if kind == .polygon { path.closeSubpath() }
        }
        return path
    }

    /// M x y、L x y …、C x1 y1 x2 y2 x y …、Z
    private static func trace(_ text: String) -> DrawPath {
        let path = DrawPath()
        var command = "", numbers: [CGFloat] = []
        for word in text.split(separator: " ") {
            var word = word
            if let letter = word.first, letter.isLetter {
                command = String(letter)
                numbers = []
                word = word.dropFirst()
                if command == "Z" { path.closeSubpath() }
                if word.isEmpty { continue }
            }
            guard let v = Double(word) else { continue }
            numbers.append(v)
            func p(_ i: Int) -> CGPoint { CGPoint(x: numbers[i], y: numbers[i + 1]) }
            switch command {
            case "M" where numbers.count == 2: path.move(to: p(0)); command = "L"; numbers = []
            case "L" where numbers.count == 2: if path.isEmpty { path.move(to: p(0)) } else { path.addLine(to: p(0)) }; numbers = []
            case "C" where numbers.count == 6: if path.isEmpty { path.move(to: p(0)) }; path.addCurve(to: p(4), control1: p(0), control2: p(2)); numbers = []
            default: break
            }
        }
        return path
    }
}

/// 页面上的一幅配图
public struct FigurePlace: Equatable {
    public var name: String
    /// 页面坐标
    public var frame: CGRect
    public var page: Int
    /// 同名的配图里的第几处
    public var index: Int
}

public extension DocumentLayout {
    /// 浮动图放在页面的这个地方时，挂在哪一行上，图跟着那一段走。取图的上端旁边那一段；
    /// 表格、选项段不挂图。这一页没有文字时返回 nil（自定规则）。
    /// owner 是图原来挂的那一段：在同一道题里挪动时，题干的图不会挂到答案、解析上（出学生卷时会跟着不见），
    /// 答案、解析里的图也留在原来那种段落上。
    func figureAnchor(for rect: CGRect, page: Int, owner: Int? = nil) -> (caret: Caret, line: LaidLine)? {
        guard pages.indices.contains(page) else { return nil }
        let own = pages[page].lines.filter { line in
            let p = document.paragraphs[line.paragraph]
            return p.kind != .options && !p.content.contains { if case .table = $0 { true } else { false } }
        }
        let columns = Set(own.map(\.origin)).sorted(), column = columns.last { $0 <= rect.midX } ?? columns.first
        let lines = own.filter { $0.origin == column }, probe = rect.minY + min(rect.height / 3, 24)
        guard var near = lines.last(where: { $0.frame.minY <= probe }) ?? lines.first else { return nil }
        /// 答案、解析、留白可以各自隐藏，其余算题干
        func role(_ i: Int) -> ParagraphKind? { let kind = document.paragraphs[i].kind; return [.answer, .analysis, .space].contains(kind) ? kind : nil }
        if let owner, let id = document.paragraphs[owner].question?.id, document.paragraphs[near.paragraph].question?.id == id, role(near.paragraph) != role(owner) {
            let same = lines.filter { document.paragraphs[$0.paragraph].question?.id == id && role($0.paragraph) == role(owner) }
            near = same.last { $0.frame.minY <= probe } ?? same.first ?? near
        }
        // 挂在这一段在本栏的第一行，段落后面加字时图不会动
        let line = lines.first { $0.paragraph == near.paragraph }!
        let offset = line.spots.filter { $0.path.isEmpty }.map(\.offset).min() ?? 0
        return (Caret(paragraph: line.paragraph, offset: max(offset, document.start(of: line.paragraph).offset)), line)
    }

    /// 这一页版心的底边
    func bodyBottom(_ page: Int) -> CGFloat { (pages.indices.contains(page) ? pages[page].content : nil)?.maxY ?? content.maxY }

    /// 图在表格里挪动时，停在哪一格就挂在哪一格，返回这一格的光标位置和左右边界、文字的顶边。
    func cellAnchor(for rect: CGRect, page: Int, table paragraph: Int) -> (caret: Caret, frame: CGRect)? {
        guard pages.indices.contains(page) else { return nil }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        for line in pages[page].lines where line.paragraph == paragraph {
            guard let zone = line.zones.filter({ $0.frame.contains(point) }).max(by: { $0.path.count < $1.path.count }) else { continue }
            // 挂在这一格里图旁边的那一段
            let spots = line.spots.filter { zone.contains($0.path) && $0.path.count == zone.path.count + 1 }
            let near = spots.filter { $0.top <= rect.minY + 4 }.max { $0.top < $1.top } ?? spots.min { $0.top < $1.top }
            let path = near?.path ?? zone.path + [CaretStep(offset: zone.offset, slot: zone.slots.lowerBound)]
            let top = spots.filter { $0.path == path }.map(\.top).min() ?? zone.frame.minY
            return (Caret(paragraph: paragraph, path: path), CGRect(x: zone.frame.minX, y: top, width: zone.frame.width, height: zone.frame.maxY - top))
        }
        return nil
    }

    /// 全部配图，按出现的次序。
    var figurePlaces: [FigurePlace] {
        var counts: [String: Int] = [:]
        return pages.enumerated().flatMap { n, page in
            (page.lines.map { ($0.frame.minY, $0.ops) } + page.figures.map { ($0.compactMap { if case .figure(_, let r) = $0 { r.minY } else { nil } }.first ?? 0, $0) })
                .sorted { $0.0 < $1.0 }.flatMap(\.1).compactMap { op in
                    guard case .figure(let name, let frame) = op else { return nil }
                    defer { counts[name, default: 0] += 1 }
                    return FigurePlace(name: name, frame: frame, page: n, index: counts[name, default: 0])
                }
        }
    }
}
