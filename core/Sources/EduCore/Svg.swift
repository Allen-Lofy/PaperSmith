import CoreBase
/// 把 SVG 读成配图，图形保持矢量，字当作文字。题库里的配图多半是这种。
///
/// 认得：g、path、rect、circle、ellipse、line、polyline、polygon、text、tspan、use，变形、颜色、线宽、虚线、不透明度。
/// 渐变、裁剪、滤镜、内嵌图片不认，遇到时跳过那一件，figure.isPartial 为 true。
public enum Svg {
    /// 图的大小按 viewBox，单位当作磅
    public static func figure(_ data: Data) -> Figure? {
        guard let root = XmlNode.parse(data), root.name == "svg" else { return nil }
        let box = numbers(root.attributes["viewBox"] ?? "")
        let size = box.count == 4 ? [box[2], box[3]] : [number(root.attributes["width"]) ?? 0, number(root.attributes["height"]) ?? 0]
        guard size[0] > 0, size[1] > 0 else { return nil }
        var work = Reader(figure: Figure(width: size[0], height: size[1]))
        work.index(root)
        var start = Look()
        if box.count == 4 { start.map = .move(-box[0], -box[1]) }
        work.read(root, start.applying(root.attributes))
        return work.figure
    }

    private static func number(_ text: String?) -> Double? { text.flatMap { numbers($0).first } }

    /// 一串数，中间可以没有空格：“1.5.5-3e2” 是 1.5、0.5、-300
    static func numbers(_ text: String) -> [Double] {
        var out: [Double] = [], s = Array(text.utf8)[...]
        while let n = nextNumber(&s) ?? (s.popFirst().map { _ in .nan }) { if !n.isNaN { out.append(n) } }
        return out
    }
    private static func nextNumber(_ s: inout ArraySlice<UInt8>) -> Double? {
        while let c = s.first, c <= 32 || c == UInt8(ascii: ",") { s.removeFirst() }
        var i = s.startIndex, hasDigit = false, hasDot = false
        if i < s.endIndex, s[i] == UInt8(ascii: "-") || s[i] == UInt8(ascii: "+") { i += 1 }
        while i < s.endIndex {
            if (48...57).contains(s[i]) { hasDigit = true } else if s[i] == UInt8(ascii: "."), !hasDot { hasDot = true } else { break }
            i += 1
        }
        guard hasDigit else { return nil }
        if i < s.endIndex, s[i] | 32 == UInt8(ascii: "e") {
            var k = i + 1
            if k < s.endIndex, s[k] == UInt8(ascii: "-") || s[k] == UInt8(ascii: "+") { k += 1 }
            if k < s.endIndex, (48...57).contains(s[k]) { while k < s.endIndex, (48...57).contains(s[k]) { k += 1 }; i = k }
        }
        defer { s = s[i...] }
        return Double(String(decoding: s[s.startIndex..<i], as: UTF8.self))
    }

    /// 一路继承下来的样子
    private struct Look {
        var map = FigureTransform(), fill: String? = "#000000", stroke: String?, width = 1.0, opacity = 1.0, dash: [Double]?
        var size = 16.0, isItalic = false, isBold = false, anchor = "start", color = "#000000"

        func applying(_ given: [String: String]) -> Look {
            var new = self, a = given
            for item in (given["style"] ?? "").split(separator: ";") {
                let pair = item.split(separator: ":", maxSplits: 1).map { String($0).trimmed() }
                if pair.count == 2 { a[pair[0]] = pair[1] }
            }
            func paint(_ text: String, _ old: String?) -> String? { text == "inherit" ? old : text == "currentColor" ? color : Svg.color(text) }
            if let v = a["transform"] { new.map = Svg.transform(v).then(map) }
            if let v = a["color"], let c = Svg.color(v) { new.color = c }
            if let v = a["fill"] { new.fill = paint(v, fill) }
            if let v = a["stroke"] { new.stroke = paint(v, stroke) }
            if let v = Svg.number(a["stroke-width"]) { new.width = v }
            if let v = a["stroke-dasharray"] { let n = numbers(v); new.dash = n.isEmpty || n.allSatisfy { $0 == 0 } ? nil : n.count % 2 == 1 ? n + n : n }
            for key in ["opacity", "fill-opacity"] { if let v = Svg.number(a[key]) { new.opacity *= v } }
            if let v = Svg.number(a["font-size"]) { new.size = v }
            if let v = a["font-style"] { new.isItalic = v != "normal" }
            if let v = a["font-weight"] { new.isBold = v == "bold" || (Double(v) ?? 0) >= 600 }
            if let v = a["text-anchor"] { new.anchor = v }
            return new
        }
    }

    private static let names = ["black": "#000000", "white": "#FFFFFF", "red": "#FF0000", "green": "#008000", "blue": "#0000FF", "gray": "#808080", "grey": "#808080", "yellow": "#FFFF00",
                                "orange": "#FFA500", "purple": "#800080", "cyan": "#00FFFF", "magenta": "#FF00FF", "lightgray": "#D3D3D3", "lightgrey": "#D3D3D3", "darkgray": "#A9A9A9", "brown": "#A52A2A"]
    private static func color(_ text: String) -> String? {
        let text = text.trimmed()
        if text.hasPrefix("#") {
            let digits = String(text.dropFirst())
            return digits.count == 3 ? "#" + digits.map { "\($0)\($0)" }.joined().uppercased() : digits.count >= 6 ? "#" + digits.prefix(6).uppercased() : nil
        }
        if text.hasPrefix("rgb") {
            let n = numbers(text).prefix(3).map { Int((text.contains("%") ? $0 * 2.55 : $0).rounded()) }
            return n.count == 3 ? "#" + n.map { let h = String(min(max($0, 0), 255), radix: 16, uppercase: true); return h.count == 1 ? "0" + h : h }.joined() : nil
        }
        return names[text.lowercased()]
    }

    private static func transform(_ text: String) -> FigureTransform {
        var out = FigureTransform()
        // 写在后面的先作用
        for part in text.split(separator: ")").reversed() {
            let pair = part.split(separator: "(", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let n = numbers(String(pair[1])), name = pair[0].filter(\.isLetter)
            var t = FigureTransform()
            switch name {
            case "translate" where !n.isEmpty: t = .move(n[0], n.count > 1 ? n[1] : 0)
            case "scale" where !n.isEmpty: t = .scale(n[0], n.count > 1 ? n[1] : n[0], around: [0, 0])
            case "rotate" where !n.isEmpty: t = .rotate(n[0], around: n.count == 3 ? [n[1], n[2]] : [0, 0])
            case "matrix" where n.count == 6: (t.a, t.b, t.c, t.d, t.x, t.y) = (n[0], n[1], n[2], n[3], n[4], n[5])
            case "skewX" where !n.isEmpty: t.c = tan(n[0] * .pi / 180)
            case "skewY" where !n.isEmpty: t.b = tan(n[0] * .pi / 180)
            default: break
            }
            out = out.then(t)
        }
        return out
    }

    private struct Reader {
        var figure: Figure
        private var named: [String: XmlNode] = [:]
        init(figure: Figure) { self.figure = figure }

        mutating func index(_ node: XmlNode) {
            if let id = node.attributes["id"] { named[id] = node }
            node.children.forEach { index($0) }
        }

        mutating func read(_ node: XmlNode, _ look: Look, depth: Int = 0) {
            for child in node.children {
                let a = child.attributes, next = look.applying(a)
                func v(_ key: String) -> Double { Svg.number(a[key]) ?? 0 }
                if a["display"] == "none" || a["visibility"] == "hidden" { continue }
                switch child.name {
                case "g", "a", "svg": read(child, next, depth: depth)
                case "path": add(Svg.steps(a["d"] ?? ""), next)
                case "rect":
                    let (x, y, w, h) = (v("x"), v("y"), v("width"), v("height"))
                    // 圆角在小图里看不出来，当作直角
                    if w > 0, h > 0 { add([.move([x, y]), .line([x + w, y]), .line([x + w, y + h]), .line([x, y + h]), .close], next) }
                case "circle": add(Svg.ellipse(v("cx"), v("cy"), v("r"), v("r")), next)
                case "ellipse": add(Svg.ellipse(v("cx"), v("cy"), v("rx"), v("ry")), next)
                case "line": add([.move([v("x1"), v("y1")]), .line([v("x2"), v("y2")])], next)
                case "polyline", "polygon":
                    let n = Svg.numbers(a["points"] ?? "")
                    let points = stride(from: 0, to: n.count - 1, by: 2).map { [n[$0], n[$0 + 1]] }
                    guard let first = points.first else { continue }
                    add([.move(first)] + points.dropFirst().map { .line($0) } + (child.name == "polygon" ? [.close] : []), next)
                case "use":
                    guard depth < 8, let target = named[String((a["xlink:href"] ?? a["href"] ?? "").dropFirst())] else { continue }
                    var moved = next
                    moved.map = FigureTransform.move(v("x"), v("y")).then(next.map)
                    let holder = XmlNode("g")
                    holder.add(target.name == "symbol" ? XmlNode.group(target) : target)
                    read(holder, moved, depth: depth + 1)
                case "text":
                    if !child.text.trimmed().isEmpty { add(child.text, at: [v("x"), v("y")], next) }
                    for span in child.all("tspan") {
                        let b = span.attributes
                        add(span.text, at: [Svg.number(b["x"]) ?? v("x"), Svg.number(b["y"]) ?? v("y")], next.applying(b))
                    }
                case "defs", "title", "desc", "metadata", "style", "symbol", "marker": break
                default: figure.isPartial = true
                }
            }
        }

        private mutating func add(_ steps: [Step], _ look: Look) {
            guard !steps.isEmpty, look.fill != nil || look.stroke != nil else { return }
            let m = look.map, scale = abs(m.a * m.d - m.b * m.c).squareRoot()
            var shape = Figure.Shape(kind: .path, path: steps.map { $0.text(m) }.joined(separator: " "), width: look.stroke == nil ? 0 : look.width * scale, color: look.stroke, fill: look.fill)
            if look.opacity < 1 { shape.opacity = look.opacity }
            if let dash = look.dash, look.stroke != nil, look.width > 0 { (shape.dashed, shape.dash) = (true, dash.map { $0 / look.width }) }
            figure.shapes.append(shape)
        }

        private mutating func add(_ text: String, at point: [Double], _ look: Look) {
            let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { return }
            let m = look.map, scale = abs(m.a * m.d - m.b * m.c).squareRoot(), at = m(point), size = look.size * scale
            var style = ParagraphStyle(), format = TextFormat()
            (style.size, style.color, style.align, style.leftIndent, style.firstLineIndent, style.before, style.after) = (size, look.fill ?? look.color, .left, 0, 0, 0, 0)
            if look.isBold { format.bold = true }
            if look.isItalic { format.italic = true }
            // SVG 的位置是基线，文本框按一行的高度定位：基线大约在七成处
            let x = look.anchor == "middle" ? 0.5 : look.anchor == "end" ? 1 : 0
            var box = Figure.TextBox(frame: [at[0], at[1] - size * 0.31, 0, 0], paragraphs: [Paragraph(kind: .body, content: [.run(text, .normal, format)], style: style)], pin: [x, 0.5], padding: [0, 0])
            let turn = [m.a, m.b, m.c, m.d].map { $0 / max(scale, 1e-9) }
            if abs(turn[1]) > 1e-6 || abs(turn[2]) > 1e-6 { box.transform = turn }
            box.layer = figure.shapes.count
            figure.texts = (figure.texts ?? []) + [box]
        }
    }

    // MARK: 轨迹

    enum Step: Equatable {
        case move([Double]), line([Double]), curve([Double], [Double], [Double]), close
        func text(_ m: FigureTransform) -> String {
            func p(_ v: [Double]) -> String { m(v).map { "\(($0 * 1000).rounded() / 1000)" }.joined(separator: " ") }
            switch self {
            case .move(let a): return "M " + p(a)
            case .line(let a): return "L " + p(a)
            case .curve(let a, let b, let c): return "C " + p(a) + " " + p(b) + " " + p(c)
            case .close: return "Z"
            }
        }
    }

    private static let round = 0.5522847498
    private static func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> [Step] {
        guard rx > 0, ry > 0 else { return [] }
        let k = round
        return [.move([x + rx, y]), .curve([x + rx, y + k * ry], [x + k * rx, y + ry], [x, y + ry]), .curve([x - k * rx, y + ry], [x - rx, y + k * ry], [x - rx, y]),
                .curve([x - rx, y - k * ry], [x - k * rx, y - ry], [x, y - ry]), .curve([x + k * rx, y - ry], [x + rx, y - k * ry], [x + rx, y]), .close]
    }

    /// path 的 d。相对坐标、横竖线、二次曲线、圆弧都换成绝对的直线和三次曲线
    static func steps(_ d: String) -> [Step] {
        var s = Array(d.utf8)[...], out: [Step] = [], at = [0.0, 0.0], start = at, last = at, command = UInt8(0), before = UInt8(0)
        func quad(_ c: [Double], _ e: [Double]) -> Step {
            func toward(_ p: [Double]) -> [Double] { [p[0] + (c[0] - p[0]) * 2 / 3, p[1] + (c[1] - p[1]) * 2 / 3] }
            return .curve(toward(at), toward(e), e)
        }
        while true {
            while let c = s.first, c <= 32 || c == UInt8(ascii: ",") { s.removeFirst() }
            guard let c = s.first else { break }
            if (c | 32) >= 97, (c | 32) <= 122 { command = c; s.removeFirst() } else if command == 0 { break }
            let isRelative = command >= 97, kind = command | 32
            if kind == UInt8(ascii: "z") { out.append(.close); at = start; before = kind; command = 0; continue }
            let base = isRelative ? at : [0, 0]
            // 圆弧的两个标志可以不隔开：“a1 1 0 01 5 5”
            func flag() -> Double? {
                while let c = s.first, c <= 32 || c == UInt8(ascii: ",") { s.removeFirst() }
                guard let c = s.first, c == 48 || c == 49 else { return nil }
                s.removeFirst()
                return Double(c - 48)
            }
            func point() -> [Double]? { guard let x = nextNumber(&s), let y = nextNumber(&s) else { return nil }; return [base[0] + x, base[1] + y] }
            let reflected = [2 * at[0] - last[0], 2 * at[1] - last[1]]
            switch kind {
            case UInt8(ascii: "m"):
                guard let p = point() else { return out }
                out.append(.move(p)); (at, start) = (p, p)
                // 后面接着的点当作直线
                command = isRelative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"): guard let p = point() else { return out }; out.append(.line(p)); at = p
            case UInt8(ascii: "h"): guard let x = nextNumber(&s) else { return out }; at[0] = base[0] + x; out.append(.line(at))
            case UInt8(ascii: "v"): guard let y = nextNumber(&s) else { return out }; at[1] = base[1] + y; out.append(.line(at))
            case UInt8(ascii: "c"): guard let a = point(), let b = point(), let e = point() else { return out }; out.append(.curve(a, b, e)); (last, at) = (b, e)
            case UInt8(ascii: "s"):
                guard let b = point(), let e = point() else { return out }
                out.append(.curve([UInt8(ascii: "c"), UInt8(ascii: "s")].contains(before) ? reflected : at, b, e)); (last, at) = (b, e)
            case UInt8(ascii: "q"): guard let c = point(), let e = point() else { return out }; out.append(quad(c, e)); (last, at) = (c, e)
            case UInt8(ascii: "t"):
                guard let e = point() else { return out }
                let c = [UInt8(ascii: "q"), UInt8(ascii: "t")].contains(before) ? reflected : at
                out.append(quad(c, e)); (last, at) = (c, e)
            case UInt8(ascii: "a"):
                guard let rx = nextNumber(&s), let ry = nextNumber(&s), let turn = nextNumber(&s), let large = flag(), let sweep = flag(), let e = point() else { return out }
                out += arc(from: at, to: e, abs(rx), abs(ry), turn * .pi / 180, large == 1, sweep == 1); at = e
            default: return out
            }
            before = kind
        }
        return out
    }

    /// 椭圆弧：先求圆心，再每不到 90° 用一段三次曲线（SVG 标准附录里的算法）
    private static func arc(from p: [Double], to e: [Double], _ rx: Double, _ ry: Double, _ turn: Double, _ isLarge: Bool, _ sweeps: Bool) -> [Step] {
        guard rx > 0, ry > 0 else { return [.line(e)] }
        guard p != e else { return [] }
        let k = cos(turn), n = sin(turn), dx = (p[0] - e[0]) / 2, dy = (p[1] - e[1]) / 2
        let x = k * dx + n * dy, y = k * dy - n * dx
        let far = x * x / (rx * rx) + y * y / (ry * ry), grow = max(1, far.squareRoot()), a = rx * grow, b = ry * grow
        let under = a * a * y * y + b * b * x * x
        let root = max(0, (a * a * b * b - under) / under).squareRoot(), f = isLarge == sweeps ? -root : root, cx = f * a * y / b, cy = -f * b * x / a
        let middle = [(p[0] + e[0]) / 2, (p[1] + e[1]) / 2], center = [k * cx - n * cy + middle[0], n * cx + k * cy + middle[1]]
        let from = atan2((y - cy) / b, (x - cx) / a)
        var span = atan2((-y - cy) / b, (-x - cx) / a) - from
        if sweeps, span < 0 { span += 2 * .pi } else if !sweeps, span > 0 { span -= 2 * .pi }
        let count = max(1, Int((abs(span) / (.pi / 2) - 1e-9).rounded(.up))), each = span / Double(count), h = 4 / 3 * tan(each / 4)
        func place(_ u: Double, _ v: Double) -> [Double] { let x = a * u, y = b * v; return [center[0] + k * x - n * y, center[1] + n * x + k * y] }
        return (0..<count).map { i in
            let s = from + each * Double(i), t = s + each
            let from = [cos(s), sin(s)], to = [cos(t), sin(t)]
            return .curve(place(from[0] - h * from[1], from[1] + h * from[0]), place(to[0] + h * to[1], to[1] - h * to[0]), i == count - 1 ? e : place(to[0], to[1]))
        }
    }
}
