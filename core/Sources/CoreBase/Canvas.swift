public struct Color: Hashable, Sendable {
    /// 0 到 1，sRGB
    public var red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) { (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha) }
    public static let gray = Color(red: 0.5, green: 0.5, blue: 0.5)
    public static let red = Color(red: 1, green: 0, blue: 0)
    public func withAlphaComponent(_ a: CGFloat) -> Color { var c = self; c.alpha = a; return c }

    /// #RRGGBB，末尾多两位的是不透明度
    public init(hex: String) {
        let digits = hex.filter { $0 != "#" }
        var value: UInt64 = 0, opacity: CGFloat = 1
        for c in digits.utf8 { guard let n = Character(Unicode.Scalar(c)).hexDigitValue else { break }; value = value &* 16 &+ UInt64(n) }
        if digits.utf8.count == 8 { (opacity, value) = (CGFloat(value & 0xFF) / 255, value >> 8) }
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: opacity)
    }
    public var hexString: String { "#" + [red, green, blue].map { hexText(Int(($0 * 255).rounded()), 2) }.joined() }
}

public enum FillRule: Hashable, Sendable { case winding, evenOdd }
public enum LineCap: Int, Sendable { case butt, round, square }
public enum LineJoin: Int, Sendable { case miter, round, bevel }

public struct StrokeStyle: Hashable, Sendable {
    public var width: CGFloat = 1, cap = LineCap.butt, join = LineJoin.miter, miter: CGFloat = 10, dash: [CGFloat] = []
    public init() {}
}

/// 一张图片，原样的文件内容。界面层自己解码、缓存
public final class Picture: Sendable {
    public let data: Data, width: Int, height: Int
    /// 不会重复使用，界面按它缓存解码结果
    public let id: Int
    private static let ids = Counter()
    public init?(_ data: Data) {
        guard let size = Host.services.pixels(of: data) else { return nil }
        (self.data, width, height, id) = (data, size.width, size.height, Self.ids.next())
    }
}

/// 画一页要做的事，按次序。坐标单位为磅，原点在左上角，y 向下。
/// 除了裁剪，每条自己带齐颜色、线型和变换，不受前面影响
public enum DrawCommand {
    /// 以后只画在这个范围里，直到配对的 unclip；可以套几层
    case clip(DrawPath, FillRule)
    case unclip
    case fill(DrawPath, Color, FillRule)
    /// 线宽、虚线和路径都在变换之前的坐标里
    case stroke(DrawPath, Color, StrokeStyle, CGAffineTransform)
    /// 原点是基线左端
    case text(TextLine, Color, CGAffineTransform)
    case image(Picture, CGRect, CGAffineTransform, smooth: Bool, opacity: CGFloat)
    /// 铺满当前裁剪范围，两头以外延续两头的颜色
    case gradient([(stop: CGFloat, color: Color)], from: CGPoint, to: CGPoint)
}

/// 记录绘图指令的画布。用法和 CoreGraphics 的上下文一样，排版规则的画图代码不用改写
public final class Canvas {
    public private(set) var commands: [DrawCommand] = []

    private struct State {
        var transform = CGAffineTransform.identity
        /// 从外到里的裁剪范围，编号用来看出哪几层还开着
        var clips: [(id: Int, path: DrawPath, rule: FillRule)] = []
        var fill = Color(red: 0, green: 0, blue: 0), stroke = Color(red: 0, green: 0, blue: 0), style = StrokeStyle(), alpha: CGFloat = 1, smooth = true
    }
    private var state = State(), saved: [State] = []
    /// 指令里现在开着的裁剪
    private var open: [Int] = [], lastClip = 0
    private var path = DrawPath()

    public init() {}

    /// 画完后关掉剩下的裁剪，取出全部指令
    public func finish() -> [DrawCommand] {
        while open.popLast() != nil { commands.append(.unclip) }
        return commands
    }

    // MARK: 状态

    public func saveGState() { saved.append(state) }
    public func restoreGState() { if let old = saved.popLast() { state = old } }
    public func translateBy(x: CGFloat, y: CGFloat) { state.transform = state.transform.translatedBy(x: x, y: y) }
    public func scaleBy(x: CGFloat, y: CGFloat) { state.transform = state.transform.scaledBy(x: x, y: y) }
    public func concatenate(_ t: CGAffineTransform) { state.transform = t.concatenating(state.transform) }
    public func setAlpha(_ a: CGFloat) { state.alpha = a }
    public func setSmooth(_ isSmooth: Bool) { state.smooth = isSmooth }
    public func setFillColor(_ c: Color) { state.fill = c }
    public func setStrokeColor(_ c: Color) { state.stroke = c }
    public func setLineWidth(_ w: CGFloat) { state.style.width = w }
    public func setLineCap(_ c: LineCap) { state.style.cap = c }
    public func setLineJoin(_ j: LineJoin) { state.style.join = j }
    public func setMiterLimit(_ m: CGFloat) { state.style.miter = m }
    public func setLineDash(_ lengths: [CGFloat]) { state.style.dash = lengths }

    // MARK: 裁剪

    public func clip(using rule: FillRule = .winding) {
        lastClip += 1
        state.clips.append((lastClip, path.transformed(state.transform), rule))
        (path, isShared) = (DrawPath(), false)
    }
    public func clip(to rect: CGRect) { (path, isShared) = (DrawPath(rect: rect), false); clip() }
    public func resetClip() { state.clips = [] }

    /// 画之前让指令里开着的裁剪和当前状态一致
    private func sync() {
        var same = 0
        while same < open.count, same < state.clips.count, open[same] == state.clips[same].id { same += 1 }
        while open.count > same { open.removeLast(); commands.append(.unclip) }
        for clip in state.clips[same...] { open.append(clip.id); commands.append(.clip(clip.path, clip.rule)) }
    }
    private func add(_ command: DrawCommand) { sync(); commands.append(command) }
    private func faded(_ c: Color) -> Color { c.withAlphaComponent(c.alpha * state.alpha) }

    // MARK: 画

    /// 当前路径是别处给的时，先复制再往里加
    private var isShared = false
    private var own: DrawPath { if isShared { let copy = DrawPath(); copy.addPath(path); (path, isShared) = (copy, false) }; return path }
    public func move(to p: CGPoint) { own.move(to: p) }
    public func addLine(to p: CGPoint) { own.addLine(to: p) }
    public func addRect(_ r: CGRect) { own.addRect(r) }
    /// 加进路径以后、画出来以前不要再改变换
    public func addPath(_ p: DrawPath) { if path.isEmpty { (path, isShared) = (p, true) } else { own.addPath(p) } }

    public func fillPath(using rule: FillRule = .winding) {
        if !path.isEmpty { add(.fill(path.transformed(state.transform), faded(state.fill), rule)) }
        (path, isShared) = (DrawPath(), false)
    }
    public func strokePath() {
        if !path.isEmpty { add(.stroke(path, faded(state.stroke), state.style, state.transform)) }
        (path, isShared) = (DrawPath(), false)
    }
    public func fill(_ r: CGRect) { (path, isShared) = (DrawPath(rect: r), false); fillPath() }
    public func fillEllipse(in r: CGRect) { (path, isShared) = (DrawPath(ellipseIn: r), false); fillPath() }
    public func stroke(_ r: CGRect) { (path, isShared) = (DrawPath(rect: r), false); strokePath() }
    /// 两点一条线段
    public func strokeLineSegments(between points: [CGPoint]) {
        (path, isShared) = (DrawPath(), false)
        for i in stride(from: 0, to: points.count - 1, by: 2) { path.move(to: points[i]); path.addLine(to: points[i + 1]) }
        strokePath()
    }
    /// 按填充色写字，p 是基线左端
    public func text(_ line: TextLine, at p: CGPoint = .zero) {
        guard !line.text.isEmpty else { return }
        add(.text(line, faded(state.fill), state.transform.translatedBy(x: p.x, y: p.y)))
    }
    public func image(_ picture: Picture, in rect: CGRect) { add(.image(picture, rect, state.transform, smooth: state.smooth, opacity: state.alpha)) }
    public func gradient(_ stops: [(stop: CGFloat, color: Color)], from a: CGPoint, to b: CGPoint) {
        add(.gradient(stops.map { ($0.stop, faded($0.color)) }, from: a.applying(state.transform), to: b.applying(state.transform)))
    }

    /// 把录好的一段照当前的位置、裁剪再画一遍
    public func play(_ commands: [DrawCommand]) {
        saveGState()
        defer { restoreGState() }
        let base = state.clips.count, t = state.transform
        for command in commands {
            switch command {
            case .clip(let p, let rule): lastClip += 1; state.clips.append((lastClip, p.transformed(t), rule))
            case .unclip: if state.clips.count > base { state.clips.removeLast() }
            case .fill(let p, let c, let rule): add(.fill(p.transformed(t), faded(c), rule))
            case .stroke(let p, let c, let style, let own): add(.stroke(p, faded(c), style, own.concatenating(t)))
            case .text(let line, let c, let own): add(.text(line, faded(c), own.concatenating(t)))
            case .image(let image, let r, let own, let smooth, let a): add(.image(image, r, own.concatenating(t), smooth: smooth, opacity: a * state.alpha))
            case .gradient(let stops, let a, let b): add(.gradient(stops.map { ($0.stop, faded($0.color)) }, from: a.applying(t), to: b.applying(t)))
            }
        }
    }
}
