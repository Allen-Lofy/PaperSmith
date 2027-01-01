// 点、矩形、变换。Mac 上用系统的同名类型，别的系统用这里的，算法相同
#if !canImport(CoreGraphics) || EDU_SMALL
public typealias CGFloat = Double

public struct CGPoint: Hashable, Codable, Sendable {
    public var x, y: Double
    public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
    public init(x: Int, y: Int) { self.init(x: Double(x), y: Double(y)) }
    public init() { self.init(x: 0.0, y: 0.0) }
    public static let zero = CGPoint()
    public func applying(_ t: CGAffineTransform) -> CGPoint { CGPoint(x: t.a * x + t.c * y + t.tx, y: t.b * x + t.d * y + t.ty) }
}

public struct CGSize: Hashable, Codable, Sendable {
    public var width, height: Double
    public init(width: Double, height: Double) { (self.width, self.height) = (width, height) }
    public init(width: Int, height: Int) { self.init(width: Double(width), height: Double(height)) }
    public init() { self.init(width: 0.0, height: 0.0) }
    public static let zero = CGSize()
}

public struct CGRect: Hashable, Codable, Sendable {
    public var origin: CGPoint, size: CGSize
    public init(origin: CGPoint, size: CGSize) { (self.origin, self.size) = (origin, size) }
    public init(x: Double, y: Double, width: Double, height: Double) { self.init(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height)) }
    public init(x: Int, y: Int, width: Int, height: Int) { self.init(x: Double(x), y: Double(y), width: Double(width), height: Double(height)) }
    public init() { self.init(origin: .zero, size: .zero) }
    public static let zero = CGRect()
    public static let null = CGRect(x: .infinity, y: .infinity, width: 0, height: 0)
    public var isNull: Bool { origin.x == .infinity || origin.y == .infinity }
    public var isEmpty: Bool { isNull || size.width == 0 || size.height == 0 }
    public var width: Double { abs(size.width) }
    public var height: Double { abs(size.height) }
    public var minX: Double { min(origin.x, origin.x + size.width) }
    public var maxX: Double { max(origin.x, origin.x + size.width) }
    public var minY: Double { min(origin.y, origin.y + size.height) }
    public var maxY: Double { max(origin.y, origin.y + size.height) }
    public var midX: Double { origin.x + size.width / 2 }
    public var midY: Double { origin.y + size.height / 2 }
    public var standardized: CGRect { isNull ? self : CGRect(x: minX, y: minY, width: width, height: height) }
    public func insetBy(dx: Double, dy: Double) -> CGRect {
        guard !isNull else { return self }
        let r = CGRect(x: minX + dx, y: minY + dy, width: width - 2 * dx, height: height - 2 * dy)
        return r.size.width < 0 || r.size.height < 0 ? .null : r
    }
    public func offsetBy(dx: Double, dy: Double) -> CGRect { isNull ? self : CGRect(x: minX + dx, y: minY + dy, width: width, height: height) }
    public func union(_ o: CGRect) -> CGRect {
        if isNull { return o }
        if o.isNull { return self }
        let x = min(minX, o.minX), y = min(minY, o.minY)
        return CGRect(x: x, y: y, width: max(maxX, o.maxX) - x, height: max(maxY, o.maxY) - y)
    }
    public func intersection(_ o: CGRect) -> CGRect {
        if isNull || o.isNull { return .null }
        let x = max(minX, o.minX), y = max(minY, o.minY), w = min(maxX, o.maxX) - x, h = min(maxY, o.maxY) - y
        return w < 0 || h < 0 ? .null : CGRect(x: x, y: y, width: w, height: h)
    }
    public func intersects(_ o: CGRect) -> Bool { !intersection(o).isNull }
    public func contains(_ p: CGPoint) -> Bool { !isNull && p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY }
    public func contains(_ o: CGRect) -> Bool { !isNull && union(o) == standardized }
    public func applying(_ t: CGAffineTransform) -> CGRect {
        guard !isNull else { return self }
        let corners = [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: minX, y: maxY), CGPoint(x: maxX, y: maxY)].map { $0.applying(t) }
        let xs = corners.map(\.x), ys = corners.map(\.y), x = xs.min()!, y = ys.min()!
        return CGRect(x: x, y: y, width: xs.max()! - x, height: ys.max()! - y)
    }
}

public struct CGAffineTransform: Hashable, Codable, Sendable {
    public var a, b, c, d, tx, ty: Double
    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) { (self.a, self.b, self.c, self.d, self.tx, self.ty) = (a, b, c, d, tx, ty) }
    public static let identity = CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    public init(translationX x: Double, y: Double) { self.init(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y) }
    public init(scaleX x: Double, y: Double) { self.init(a: x, b: 0, c: 0, d: y, tx: 0, ty: 0) }
    public init(rotationAngle t: Double) { self.init(a: cos(t), b: sin(t), c: -sin(t), d: cos(t), tx: 0, ty: 0) }
    public var isIdentity: Bool { self == .identity }
    /// 先做 self，再做 o
    public func concatenating(_ o: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(a: a * o.a + b * o.c, b: a * o.b + b * o.d, c: c * o.a + d * o.c, d: c * o.b + d * o.d,
                          tx: tx * o.a + ty * o.c + o.tx, ty: tx * o.b + ty * o.d + o.ty)
    }
    public func translatedBy(x: Double, y: Double) -> CGAffineTransform { CGAffineTransform(translationX: x, y: y).concatenating(self) }
    public func rotated(by t: Double) -> CGAffineTransform { CGAffineTransform(rotationAngle: t).concatenating(self) }
    public func scaledBy(x: Double, y: Double) -> CGAffineTransform { CGAffineTransform(scaleX: x, y: y).concatenating(self) }
    public func inverted() -> CGAffineTransform {
        let k = a * d - b * c
        guard k != 0 else { return self }
        return CGAffineTransform(a: d / k, b: -b / k, c: -c / k, d: a / k, tx: (c * ty - d * tx) / k, ty: (b * tx - a * ty) / k)
    }
}
#endif
