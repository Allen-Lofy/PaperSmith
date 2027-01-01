import CEdu
import CoreBase

/// 收下界面从 EduGive 交来的数据
final class Received { var data: Data? }
let receive: EduGive = { sink, bytes, count in
    Unmanaged<Received>.fromOpaque(sink!).takeUnretainedValue().data = bytes.map { Data(bytes: $0, count: Int(count)) } ?? Data()
}
private func received(_ body: (UnsafeMutableRawPointer) -> Void) -> Data? {
    let box = Received()
    body(Unmanaged.passUnretained(box).toOpaque())
    return box.data
}
extension String {
    init(units data: Data) {
        let b = [UInt8](data)
        self = b.withUnsafeBytes { raw in String(decoding: (0..<b.count / 2).map { raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self) }, as: UTF16.self) }
    }
}
extension Data { init(units s: String) { self = Array(s.utf16).withUnsafeBytes { Data($0) } } }

/// 量字、读图片都转给界面做
final class BridgedHost: HostServices {
    private let host: EduHost
    init(_ host: EduHost) { self.host = host }

    private func with<T>(_ f: TextFont, _ body: (UnsafePointer<EduFont>) -> T) -> T {
        Array(f.name.utf16).withUnsafeBufferPointer { name in
            var font = EduFont(name: name.baseAddress, nameCount: Int32(name.count), isBold: f.bold ? 1 : 0, isItalic: f.italic ? 1 : 0,
                               size: f.size, slant: f.slant, squeeze: f.squeeze, thickness: f.thickness)
            return body(&font)
        }
    }
    private func with<T>(_ line: TextLine, _ body: (UnsafePointer<EduFont>, UnsafePointer<UInt16>?, Int32) -> T) -> T {
        with(line.font) { font in Array(line.text.utf16).withUnsafeBufferPointer { body(font, $0.baseAddress, Int32($0.count)) } }
    }

    func face(_ name: String, bold: Bool, italic: Bool) -> FontFace {
        var traits: (Int32, Int32, Int32) = (0, 0, 0)
        let family = received { sink in
            Array(name.utf16).withUnsafeBufferPointer { text in
                withUnsafeMutablePointer(to: &traits) { p in
                    p.withMemoryRebound(to: Int32.self, capacity: 3) { host.face(text.baseAddress, Int32(text.count), bold ? 1 : 0, italic ? 1 : 0, $0, sink, receive) }
                }
            }
        }
        return FontFace(family: family.map { String(units: $0) } ?? name, isBold: traits.0 != 0, isItalic: traits.1 != 0, isExact: traits.2 != 0)
    }
    func metrics(_ font: TextFont) -> FontMetrics {
        var out = [0.0, 0, 0, 0]
        with(font) { host.metrics($0, &out) }
        return FontMetrics(ascent: out[0], descent: out[1], underlinePosition: out[2], underlineThickness: out[3])
    }
    func width(_ line: TextLine) -> CGFloat { with(line) { host.width($0, $1, $2) } }
    func ink(_ line: TextLine) -> CGRect { let r = with(line) { host.ink($0, $1, $2) }; return CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }
    func caret(_ line: TextLine, at index: Int) -> CGFloat { with(line) { host.caret($0, $1, $2, Int32(index)) } }
    func outline(_ line: TextLine) -> DrawPath {
        let path = DrawPath(), positions = line.positions?.map { EduPoint(x: $0.x, y: $0.y) }
        with(line) { font, text, count in
            func call(_ p: UnsafePointer<EduPoint>?) {
                host.outline(font, text, count, p, Unmanaged.passUnretained(path).toOpaque()) { sink, kind, points in
                    let path = Unmanaged<DrawPath>.fromOpaque(sink!).takeUnretainedValue()
                    func at(_ i: Int) -> CGPoint { CGPoint(x: points![i].x, y: points![i].y) }
                    switch kind {
                    case 0: path.move(to: at(0))
                    case 1: path.addLine(to: at(0))
                    case 2: path.addQuadCurve(to: at(1), control: at(0))
                    case 3: path.addCurve(to: at(2), control1: at(0), control2: at(1))
                    default: path.closeSubpath()
                    }
                }
            }
            if let positions { positions.withUnsafeBufferPointer { call($0.baseAddress) } } else { call(nil) }
        }
        return path
    }
    func missing(_ line: TextLine) -> String {
        guard let fn = host.missing, !line.text.isEmpty else { return "" }
        return received { sink in with(line) { fn($0, $1, $2, sink, receive) } }.map { String(units: $0) } ?? ""
    }

    func pixels(of image: Data) -> (width: Int, height: Int)? {
        var size: [Int32] = [0, 0]
        let isRead = image.withUnsafeBytes { host.pixels($0.baseAddress, Int64($0.count), &size) } != 0
        return isRead && size[0] > 0 && size[1] > 0 ? (Int(size[0]), Int(size[1])) : nil
    }
    func png(_ image: Data, crop: CGRect?) -> Data? {
        received { sink in
            image.withUnsafeBytes { raw in
                guard let crop else { return host.convert(raw.baseAddress, Int64(raw.count), nil, sink, receive) }
                var part = EduRect(x: crop.minX, y: crop.minY, width: crop.width, height: crop.height)
                host.convert(raw.baseAddress, Int64(raw.count), &part, sink, receive)
            }
        }
    }
    func png(_ commands: [DrawCommand], width: Int, height: Int) -> Data? {
        let drawing = Drawing(commands)
        return withExtendedLifetime(drawing) { received { host.render(OpaquePointer(Unmanaged.passUnretained(drawing).toOpaque()), Int32(width), Int32(height), $0, receive) } }
    }
    func decode(_ bytes: Data, codepage: Int) -> String? {
        received { sink in bytes.withUnsafeBytes { host.decode($0.baseAddress, Int64($0.count), Int32(codepage), sink, receive) } }.map { String(units: $0) }
    }
    /// 只有折线，绘图转换里围阴影的边界都先取成折线
    func combine(_ a: DrawPath, _ b: DrawPath, subtracts: Bool) -> DrawPath {
        func flat(_ path: DrawPath) -> [Double] {
            path.steps.flatMap { step -> [Double] in
                switch step {
                case .move(let p): [1, p.x, p.y]
                case .line(let p): [0, p.x, p.y]
                default: []
                }
            }
        }
        let first = flat(a), second = flat(b)
        guard let data = received({ sink in first.withUnsafeBufferPointer { p in second.withUnsafeBufferPointer { q in host.combine(p.baseAddress, Int32(p.count), q.baseAddress, Int32(q.count), subtracts ? 1 : 0, sink, receive) } } }) else { return a }
        let out = DrawPath(), numbers = data.withUnsafeBytes { raw in (0..<(raw.count / 8)).map { raw.loadUnaligned(fromByteOffset: $0 * 8, as: Double.self) } }
        for i in stride(from: 0, to: numbers.count - 2, by: 3) {
            let p = CGPoint(x: numbers[i + 1], y: numbers[i + 2])
            if numbers[i] == 1 { if i > 0 { out.closeSubpath() }; out.move(to: p) } else { out.addLine(to: p) }
        }
        if !numbers.isEmpty { out.closeSubpath() }
        return out
    }
}
