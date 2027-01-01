import CoreBase
/// 平面变换：x' = a·x + c·y + x，y' = b·x + d·y + y。
public struct FigureTransform: Hashable, Sendable {
    public var a = 1.0, b = 0.0, c = 0.0, d = 1.0, x = 0.0, y = 0.0
    public init() {}
    public static func move(_ dx: Double, _ dy: Double) -> Self { var t = Self(); (t.x, t.y) = (dx, dy); return t }
    /// 以 center 为中心缩放；负数为翻转
    public static func scale(_ sx: Double, _ sy: Double, around center: [Double]) -> Self {
        var t = Self()
        (t.a, t.d, t.x, t.y) = (sx, sy, center[0] * (1 - sx), center[1] * (1 - sy))
        return t
    }
    /// 顺时针转 degrees 度（y 轴向下）
    public static func rotate(_ degrees: Double, around center: [Double]) -> Self {
        // 直角的倍数取整，避免 1e-17 之类的零头
        func clean(_ v: Double) -> Double { abs(v - v.rounded()) < 1e-12 ? v.rounded() : v }
        let s = clean(sin(degrees * .pi / 180)), k = clean(cos(degrees * .pi / 180))
        var t = Self()
        (t.a, t.b, t.c, t.d) = (k, s, -s, k)
        (t.x, t.y) = (center[0] - k * center[0] + s * center[1], center[1] - s * center[0] - k * center[1])
        return t
    }
    /// 沿过 p、q 的直线翻转
    public static func flip(over p: [Double], _ q: [Double]) -> Self {
        let angle = atan2(q[1] - p[1], q[0] - p[0]) * 2, s = sin(angle), k = cos(angle)
        var t = Self()
        (t.a, t.b, t.c, t.d) = (k, s, s, -k)
        (t.x, t.y) = (p[0] - k * p[0] - s * p[1], p[1] - s * p[0] + k * p[1])
        return t
    }
    /// 先做自己，再做 next
    func then(_ next: Self) -> Self {
        var t = Self()
        (t.a, t.b) = (next.a * a + next.c * b, next.b * a + next.d * b)
        (t.c, t.d) = (next.a * c + next.c * d, next.b * c + next.d * d)
        (t.x, t.y) = (next.a * x + next.c * y + next.x, next.b * x + next.d * y + next.y)
        return t
    }
    public func callAsFunction(_ p: [Double]) -> [Double] { [a * p[0] + c * p[1] + x, b * p[0] + d * p[1] + y] }
    /// 只放大不转不翻时的倍数；平移为 nil
    public var growth: Double? { b == 0 && c == 0 && a > 0 && abs(a - d) < 1e-9 && !isMove ? a : nil }
    public var isMove: Bool { a == 1 && b == 0 && c == 0 && d == 1 }
    /// 横平竖直的仍然横平竖直
    var keepsAxes: Bool { (b == 0 && c == 0) || (a == 0 && d == 0) }
    /// 圆仍然是圆时放大的倍数
    var uniform: Double? { abs(a * a + b * b - c * c - d * d) < 1e-9 * max(a * a + b * b, 1) && abs(a * c + b * d) < 1e-9 * max(a * a + b * b, 1) ? hypot(a, b) : nil }
}

/// path 里的一步：命令和它后面的点
struct FigureTrace {
    var steps: [(command: Character, points: [[Double]])] = []

    init(_ text: String) {
        var numbers: [Double] = []
        for word in text.split(whereSeparator: { " ,\n".contains($0) }) {
            var word = Substring(word)
            if let c = word.first, c.isLetter {
                steps.append((c, []))
                numbers = []
                word.removeFirst()
            }
            guard let v = Double(word), !steps.isEmpty else { continue }
            numbers.append(v)
            guard numbers.count == 2 else { continue }
            let last = steps.count - 1, room = steps[last].command == "C" ? 3 : 1
            // 一个命令后面可以接好几组点；M 后面多出来的点算直线
            if steps[last].points.count == room { steps.append((steps[last].command == "M" ? "L" : steps[last].command, [numbers])) } else { steps[last].points.append(numbers) }
            numbers = []
        }
    }

    var text: String {
        steps.map { ([String($0.command)] + $0.points.flatMap { $0 }.map { fixedText($0, 3) }).joined(separator: " ") }.joined(separator: " ")
    }

    mutating func map(_ change: ([Double]) -> [Double]) {
        for i in steps.indices { steps[i].points = steps[i].points.map(change) }
    }
}

public extension Figure.Shape {
    /// path 拆成一步一步的命令和点
    static func steps(of path: String) -> [(command: Character, points: [[Double]])] { FigureTrace(path).steps }

    /// 可以拖动的点。isHandle 为曲线的控制点。
    struct Node: Hashable, Sendable {
        public var point: [Double], isHandle: Bool
    }

    private static func corners(_ p: [[Double]]) -> [[Double]] { [p[0], [p[1][0], p[0][1]], p[1], [p[0][0], p[1][1]]] }

    var nodes: [Node] {
        switch kind {
        case .circle: return points.first.map { c in [Node(point: c, isHandle: false), Node(point: [c[0] + (radius ?? 10), c[1]], isHandle: false)] } ?? []
        case .rect, .ellipse: return points.count == 2 ? Self.corners(points).map { Node(point: $0, isHandle: false) } : []
        case .quad: return points.enumerated().map { Node(point: $1, isHandle: $0 == 1) }
        case .line, .polygon, .arrow: return points.map { Node(point: $0, isHandle: false) }
        case .path: return FigureTrace(path ?? "").steps.flatMap { step in step.points.enumerated().map { Node(point: $1, isHandle: step.command == "C" && $0 < 2) } }
        }
    }

    /// 拖动一个点。曲线上的点带着自己两边的控制点走。
    mutating func moveNode(_ index: Int, to p: [Double]) {
        switch kind {
        case .circle:
            if index == 0 { points[0] = p } else { radius = max(hypot(p[0] - points[0][0], p[1] - points[0][1]), 0.5) }
        case .rect, .ellipse:
            // 四个角依次为 0、1、2、3，拖一个角时对角不动
            let x = index == 0 || index == 3 ? 0 : 1, y = index < 2 ? 0 : 1
            points[x][0] = p[0]
            points[y][1] = p[1]
        case .path:
            var trace = FigureTrace(path ?? ""), places: [(step: Int, point: Int)] = []
            for (s, step) in trace.steps.enumerated() { places += step.points.indices.map { (s, $0) } }
            guard places.indices.contains(index) else { return }
            let at = places[index], old = trace.steps[at.step].points[at.point], isHandle = trace.steps[at.step].command == "C" && at.point < 2
            func shift(_ n: Int) {
                let q = trace.steps[places[n].step].points[places[n].point]
                trace.steps[places[n].step].points[places[n].point] = [q[0] + p[0] - old[0], q[1] + p[1] - old[1]]
            }
            shift(index)
            if !isHandle {
                if trace.steps[at.step].command == "C" { shift(index - 1) }
                if at.step + 1 < trace.steps.count, trace.steps[at.step + 1].command == "C" { shift(index + 1) }
                // 封闭曲线首尾是同一点，一起走
                let same = places.indices.filter { n in n != index && trace.steps[places[n].step].points[places[n].point] == old && (n == 0 || n == places.count - 1) && (index == 0 || index == places.count - 1) }
                for n in same {
                    shift(n)
                    if n > 0, trace.steps[places[n].step].command == "C" { shift(n - 1) }
                    if n == 0, trace.steps.count > 1, trace.steps[1].command == "C" { shift(1) }
                }
            }
            path = trace.text
        default:
            if points.indices.contains(index) { points[index] = p }
        }
    }

    mutating func apply(_ t: FigureTransform) {
        if pattern != nil { phase = [(phase?[0] ?? 0) + (t.isMove ? t.x : 0), (phase?[1] ?? 0) + (t.isMove ? t.y : 0)] }
        switch kind {
        case .circle:
            if let k = t.uniform { points = points.map { t($0) }; radius = (radius ?? 10) * k; return }
            guard let c = points.first else { return }
            let r = radius ?? 10
            (kind, points, radius) = (.ellipse, [[c[0] - r, c[1] - r], [c[0] + r, c[1] + r]], nil)
            apply(t)
        case .rect, .ellipse:
            if !t.keepsAxes { loosen(); apply(t); return }
            points = points.map { t($0) }
        case .path:
            var trace = FigureTrace(path ?? "")
            trace.map { t($0) }
            path = trace.text
        default: points = points.map { t($0) }
        }
    }

    /// 爆破：变成普通的线段和贝塞尔曲线，每个点都能单独拖。
    mutating func loosen() {
        switch kind {
        case .rect: (kind, points) = (.polygon, Self.corners(points))
        case .circle, .ellipse, .quad:
            var text = ""
            if kind == .quad {
                guard let track = WsdExport.tracks(self).first?.segments.first else { return }
                text = "M \(track.points[0][0]) \(track.points[0][1]) C " + track.points.dropFirst().flatMap { $0 }.map { "\($0)" }.joined(separator: " ")
            } else {
                let r = radius ?? 10, box = kind == .circle ? [[points[0][0] - r, points[0][1] - r], [points[0][0] + r, points[0][1] + r]] : points
                let c = [(box[0][0] + box[1][0]) / 2, (box[0][1] + box[1][1]) / 2], h = [abs(box[1][0] - box[0][0]) / 2, abs(box[1][1] - box[0][1]) / 2], k = 0.5523
                func p(_ x: Double, _ y: Double) -> String { "\(c[0] + x * h[0]) \(c[1] + y * h[1])" }
                text = "M \(p(1, 0)) C \(p(1, k)) \(p(k, 1)) \(p(0, 1)) C \(p(-k, 1)) \(p(-1, k)) \(p(-1, 0)) C \(p(-1, -k)) \(p(-k, -1)) \(p(0, -1)) C \(p(k, -1)) \(p(1, -k)) \(p(1, 0)) Z"
            }
            (kind, points, radius) = (.path, [], nil)
            path = FigureTrace(text).text
        default: break
        }
    }
}

public extension Figure {
    /// 图中的一样东西。elements 按从下到上的次序排。
    enum Element: Codable, Hashable, Sendable {
        case shape(Shape), picture(Picture), text(TextBox)

        public var group: Int? {
            get { switch self { case .shape(let s): s.group; case .picture(let p): p.group; case .text(let t): t.group } }
            set {
                switch self {
                case .shape(var s): s.group = newValue; self = .shape(s)
                case .picture(var p): p.group = newValue; self = .picture(p)
                case .text(var t): t.group = newValue; self = .text(t)
                }
            }
        }

        /// 占的范围：左、上、右、下。文字按字数估算
        public var bounds: [Double] {
            func box(_ p: [[Double]]) -> [Double] { [p.map { $0[0] }.min() ?? 0, p.map { $0[1] }.min() ?? 0, p.map { $0[0] }.max() ?? 0, p.map { $0[1] }.max() ?? 0] }
            switch self {
            case .shape(let s):
                let points = WsdExport.tracks(s).flatMap(\.segments).flatMap { segment in
                    segment.kind == 0x4703 ? WsdPoint.onCurve(segment.points.map { WsdPoint(x: $0[0], y: $0[1]) }).map { [$0.x, $0.y] } : segment.points
                }
                return box(points.isEmpty ? s.points : points)
            case .picture(let p): return box(Self.corners(p.frame, p.transform))
            case .text(let t):
                guard let pin = t.pin else { return box(Self.corners(t.frame, t.transform)) }
                let half = Figure.halfSize(of: t.paragraphs), k = t.transform.map { hypot($0[0], $0[1]) } ?? 1
                return box([0.0, 1].map { [t.frame[0] + ($0 - pin[0]) * 2 * half[0] * k, t.frame[1] + ($0 - pin[1]) * 2 * half[1] * k] })
            }
        }

        private static func corners(_ f: [Double], _ t: [Double]?) -> [[Double]] {
            let m = t ?? [1, 0, 0, 1]
            return [[0, 0], [f[2], 0], [f[2], f[3]], [0, f[3]]].map { [f[0] + m[0] * $0[0] + m[2] * $0[1], f[1] + m[1] * $0[0] + m[3] * $0[1]] }
        }

        public mutating func apply(_ t: FigureTransform) {
            func turned(_ old: [Double]?) -> [Double]? {
                let m = old ?? [1, 0, 0, 1], new = [t.a * m[0] + t.c * m[1], t.b * m[0] + t.d * m[1], t.a * m[2] + t.c * m[3], t.b * m[2] + t.d * m[3]]
                return new == [1, 0, 0, 1] ? nil : new
            }
            switch self {
            case .shape(var s): s.apply(t); self = .shape(s)
            case .picture(var p):
                let origin = t(p.frame)
                if p.transform == nil, t.b == 0, t.c == 0, t.a > 0, t.d > 0 { p.frame[2] *= t.a; p.frame[3] *= t.d } else { p.transform = turned(p.transform) }
                p.frame.replaceSubrange(0..<2, with: origin)
                self = .picture(p)
            case .text(var b):
                b.frame.replaceSubrange(0..<2, with: t(b.frame))
                b.anchor = b.anchor.map { t($0) }
                // 翻转时文字只换位置，不写反（自定规则）
                if !t.isMove, t.a * t.d - t.b * t.c > 0 { b.transform = turned(b.transform) }
                self = .text(b)
            }
        }
    }

    var elements: [Element] {
        get {
            var out: [Element] = []
            for n in 0...shapes.count {
                for p in pictures ?? [] where min(p.layer ?? 0, shapes.count) == n { out.append(.picture(p)) }
                for t in texts ?? [] where min(t.layer ?? shapes.count, shapes.count) == n { out.append(.text(t)) }
                if n < shapes.count { out.append(.shape(shapes[n])) }
            }
            return out
        }
        set {
            var (shapes, pictures, texts) = ([Shape](), [Picture](), [TextBox]())
            for element in newValue {
                switch element {
                case .shape(let s): shapes.append(s)
                case .picture(var p): p.layer = shapes.count; pictures.append(p)
                case .text(var t): t.layer = shapes.count; texts.append(t)
                }
            }
            (self.shapes, self.pictures, self.texts) = (shapes, pictures.isEmpty ? nil : pictures, texts.isEmpty ? nil : texts)
        }
    }

    /// 几样东西合起来的范围，没有时为 nil
    static func bounds(of elements: [Element]) -> [Double]? {
        guard !elements.isEmpty else { return nil }
        let all = elements.map(\.bounds)
        return [all.map { $0[0] }.min()!, all.map { $0[1] }.min()!, all.map { $0[2] }.max()!, all.map { $0[3] }.max()!]
    }

    /// 画完后把画布收到图形四周各 1 毫米，和 EE 的行内画布一样；只有照片时不留边。里面什么都没有时返回 nil。
    func fitted() -> Figure? {
        guard let b = Self.bounds(of: elements) else { return nil }
        let margin = shapes.isEmpty && texts?.isEmpty ?? true ? 0 : 72 / 25.4
        var new = self
        new.move(margin - b[0], margin - b[1])
        (new.width, new.height) = (max(b[2] - b[0] + margin * 2, 1), max(b[3] - b[1] + margin * 2, 1))
        if let offset { new.offset = [offset[0] + b[0] - margin, offset[1] + b[1] - margin] }
        return new
    }

    /// 还没有用过的组号
    var freeGroup: Int { (elements.compactMap(\.group).max() ?? 0) + 1 }
}

// MARK: 文档里的配图

public extension Document {
    /// 复制出来的段落和里面用到的图、照片，贴到别的文档也不会丢
    struct Fragment: Codable, Sendable {
        public var paragraphs: [Paragraph]
        public var isBankCopy: Bool?
        public var figures: [String: Figure] = [:], pictures: [String: Data] = [:]
        public init(_ paragraphs: [Paragraph]) { self.paragraphs = paragraphs }
    }

    func fragment(_ range: CaretRange) -> Fragment {
        var out = Fragment(copy(range)), probe = Document(name: "", styles: styles)
        probe.paragraphs = out.paragraphs
        probe.renameFigures { out.figures[$0] = figures[$0]; return $0 }
        for name in Set(out.figures.values.flatMap { ($0.pictures ?? []).map(\.name) }) { out.pictures[name] = pictures[name] }
        return out
    }

    /// 收下片段里的图。同名而内容不同的换个名字，返回换好名字的段落
    mutating func adopt(_ fragment: Fragment) -> [Paragraph] {
        var names: [String: String] = [:], photos: [String: String] = [:]
        func free(_ name: String, _ isTaken: (String) -> Bool) -> String {
            var n = 2
            while isTaken(name + "-\(n)") { n += 1 }
            return name + "-\(n)"
        }
        for (name, data) in fragment.pictures.sorted(by: { $0.key < $1.key }) where pictures[name] != data {
            let new = pictures[name] == nil ? name : free(name) { pictures[$0] != nil }
            (pictures[new], photos[name]) = (data, new)
        }
        for (name, figure) in fragment.figures.sorted(by: { $0.key < $1.key }) {
            var figure = figure
            for i in (figure.pictures ?? []).indices { figure.pictures![i].name = photos[figure.pictures![i].name] ?? figure.pictures![i].name }
            guard figures[name] != figure else { continue }
            let new = figures[name] == nil ? name : free(name) { figures[$0] != nil }
            (figures[new], names[name]) = (figure, new)
        }
        guard !names.isEmpty else { return fragment.paragraphs }
        var probe = Document(name: "", styles: styles)
        probe.paragraphs = fragment.paragraphs
        probe.renameFigures { names[$0] ?? $0 }
        return probe.paragraphs
    }

    /// 每处配图依次过一遍，返回值为换成的名字。
    private mutating func renameFigures(_ change: (String) -> String) {
        func walk(_ content: inout [Inline]) {
            for i in content.indices {
                switch content[i] {
                case .figure(let name):
                    let new = change(name)
                    if new != name { content[i] = .figure(new) }
                case .table(var table):
                    for c in table.cells.indices { for p in table.cells[c].paragraphs.indices { visit(&table.cells[c].paragraphs[p]) } }
                    if .table(table) != content[i] { content[i] = .table(table) }
                default: break
                }
            }
        }
        func visit(_ p: inout Paragraph) {
            if let name = p.figure { p.figure = change(name) }
            walk(&p.content)
        }
        for i in paragraphs.indices { visit(&paragraphs[i]) }
    }

    /// 某幅图用了几次
    func uses(of name: String) -> Int {
        var count = 0, copy = self
        copy.renameFigures { if $0 == name { count += 1 }; return $0 }
        return count
    }

    /// 可以直接改的图：文档自己的、只用了一次、不是打开的文件里原有的
    func ownsFigure(_ name: String) -> Bool { figures[name] != nil && source?.figures[name] == nil && uses(of: name) == 1 }

    /// 图形页等整页的图还不能改
    func isFixedFigure(_ name: String) -> Bool {
        paragraphs.contains { p in source?.fixed[p.id] != nil && p.content.contains(.figure(name)) }
    }

    /// 把第 index 处 name 换成另一个名字，只改这一处。
    mutating func renameFigure(_ name: String, at index: Int, to new: String) {
        var n = -1
        renameFigures { old in
            guard old == name else { return old }
            n += 1
            return n == index ? new : old
        }
    }

    /// 所有用到 name 的地方都换成另一个名字。
    mutating func renameFigure(_ name: String, to new: String) { renameFigures { $0 == name ? new : $0 } }

    /// 把只用了一次的图挪到正文的另一处。
    mutating func moveFigure(_ name: String, to caret: Caret) {
        let old = "\u{0}" + name
        renameFigure(name, at: 0, to: old)
        paragraphs[caret.paragraph].content.updateList(at: caret.path) { $0 = $0.replacing(caret.offset..<caret.offset, with: [.figure(name)]) }
        removeFigure(old)
    }

    /// 图挂在哪一段，单元格里的给出表格所在的段落
    func paragraph(holding name: String) -> Int? {
        func has(_ content: [Inline]) -> Bool {
            content.contains { if case .table(let t) = $0 { t.cells.flatMap(\.paragraphs).contains { has($0.content) } } else { $0 == .figure(name) } }
        }
        return paragraphs.firstIndex { $0.figure == name || has($0.content) }
    }

    /// 图单独占一行居中（EE“嵌入居中”）：已经单独占一段的只改对齐，否则在所在的段落后面加一段。
    mutating func centerFigure(_ name: String, at i: Int) {
        guard paragraphs[i].content != [.figure(name)] else { paragraphs[i].style.align = .center; return }
        var p = Paragraph(kind: paragraphs[i].question == nil ? .body : .stem, content: [], style: paragraphs[i].style)
        p.question = paragraphs[i].question
        (p.style.align, p.style.firstLineIndent, p.style.fill, p.style.frame) = (.center, 0, nil, nil)
        paragraphs.insert(p, at: i + 1)
        moveFigure(name, to: Caret(paragraph: i + 1, offset: 0))
    }

    /// 去掉文字中间的一幅图。
    mutating func removeFigure(_ name: String) {
        func cleaned(_ content: [Inline]) -> [Inline] {
            content.reduce(into: []) { out, inline in
                if inline == .figure(name) { return }
                var new = inline
                if case .table(var table) = inline {
                    for c in table.cells.indices { for p in table.cells[c].paragraphs.indices { table.cells[c].paragraphs[p].content = cleaned(table.cells[c].paragraphs[p].content) } }
                    new = .table(table)
                }
                out = out.joined(with: [new])
            }
        }
        for i in paragraphs.indices {
            if paragraphs[i].figure == name { paragraphs[i].figure = nil }
            paragraphs[i].content = cleaned(paragraphs[i].content)
        }
    }
}
