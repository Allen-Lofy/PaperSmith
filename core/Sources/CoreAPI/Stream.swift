import CEdu
import CoreBase

/// 一页的绘图指令打包成字节，格式见 edu.h
final class Drawing {
    let bytes: UnsafeMutableRawBufferPointer
    private(set) var pictures: [Int: Picture] = [:]

    init(_ commands: [DrawCommand]) {
        var w = Writer()
        for command in commands {
            switch command {
            case .clip(let p, let rule): w.int(1); w.path(p); w.int(rule == .evenOdd ? 1 : 0)
            case .unclip: w.int(2)
            case .fill(let p, let c, let rule): w.int(3); w.path(p); w.color(c); w.int(rule == .evenOdd ? 1 : 0)
            case .stroke(let p, let c, let style, let t):
                w.int(4); w.path(p); w.color(c)
                w.number(style.width); w.int(style.cap.rawValue); w.int(style.join.rawValue); w.number(style.miter)
                w.int(style.dash.count); style.dash.forEach { w.number($0) }
                w.transform(t)
            case .text(let line, let c, let t):
                w.int(5); w.string(line.text); w.string(line.font.name)
                w.int(line.font.bold ? 1 : 0); w.int(line.font.italic ? 1 : 0)
                w.number(line.font.size); w.number(line.font.slant); w.number(line.font.squeeze); w.number(line.font.thickness)
                w.int(line.positions == nil ? 0 : 1); line.positions?.forEach { w.point($0) }
                w.color(c); w.transform(t)
            case .image(let picture, let r, let t, let isSmooth, let opacity):
                pictures[picture.id] = picture
                w.int(6); w.put(Int64(picture.id))
                w.point(r.origin); w.number(r.width); w.number(r.height)
                w.transform(t); w.int(isSmooth ? 1 : 0); w.number(opacity)
            case .gradient(let stops, let a, let b):
                w.int(7); w.int(stops.count)
                for s in stops { w.number(s.stop); w.color(s.color) }
                w.point(a); w.point(b)
            }
        }
        bytes = .allocate(byteCount: w.bytes.count, alignment: 8)
        bytes.copyBytes(from: w.bytes)
    }
    deinit { bytes.deallocate() }
}

private struct Writer {
    var bytes: [UInt8] = []
    mutating func put<T>(_ v: T) { withUnsafeBytes(of: v) { bytes.append(contentsOf: $0) } }
    mutating func int(_ v: Int) { put(Int32(truncatingIfNeeded: v)) }
    mutating func number(_ v: CGFloat) { put(Double(v)) }
    mutating func point(_ p: CGPoint) { number(p.x); number(p.y) }
    mutating func color(_ c: Color) { number(c.red); number(c.green); number(c.blue); number(c.alpha) }
    mutating func transform(_ t: CGAffineTransform) { [t.a, t.b, t.c, t.d, t.tx, t.ty].forEach { number($0) } }
    mutating func string(_ s: String) { let u = Array(s.utf16); int(u.count); u.forEach { put($0) } }
    mutating func path(_ p: DrawPath) {
        int(p.steps.count)
        for step in p.steps {
            switch step {
            case .move(let a): int(0); point(a)
            case .line(let a): int(1); point(a)
            case .quad(let c, let a): int(2); point(c); point(a)
            case .curve(let c, let d, let a): int(3); point(c); point(d); point(a)
            case .close: int(4)
            }
        }
    }
}
