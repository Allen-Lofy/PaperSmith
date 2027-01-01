import AppKit
import CoreBase
import CoreText
import ImageIO

/// Mac 上比对和测试用：用 CoreText 量字、ImageIO 读图，和旧版的做法一样
public final class MacHost: HostServices, @unchecked Sendable {
    public static let shared = MacHost()
    /// 程序或测试开始时调一次
    public static func install() { Host.services = shared }

    private let lock = NSRecursiveLock()
    private var fonts: [TextFont: CTFont] = [:], lines: [TextLine: CTLine] = [:]

    private func base(_ name: String, _ size: CGFloat, bold: Bool, italic: Bool) -> CTFont {
        // 没装的字体不让系统去下载：它会弹窗等人点，自动编译的机器上没人点就一直卡着
        var font = CTFontCreateWithNameAndOptions(name as CFString, size, nil, .preventAutoDownload)
        if bold, let heavy = CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) { font = heavy }
        if italic, let slanted = CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitItalic, .traitItalic), CTFontGetSymbolicTraits(slanted).contains(.traitItalic) { font = slanted }
        return font
    }
    public func face(_ name: String, bold: Bool, italic: Bool) -> FontFace {
        let font = base(name, 12, bold: bold, italic: italic), traits = CTFontGetSymbolicTraits(font), family = CTFontCopyFamilyName(font) as String
        let names = [family, CTFontCopyPostScriptName(font) as String, CTFontCopyFullName(font) as String]
        return FontFace(family: family, isBold: bold && traits.contains(.traitBold), isItalic: italic && traits.contains(.traitItalic), isExact: names.contains(name))
    }
    func font(_ f: TextFont) -> CTFont {
        lock.lock(); defer { lock.unlock() }
        if let known = fonts[f] { return known }
        var font = base(f.name, f.size, bold: f.bold, italic: f.italic)
        if f.slant != 0 || f.squeeze != 1 {
            var t = CTFontGetMatrix(font).concatenating(CGAffineTransform(a: 1, b: 0, c: f.slant, d: 1, tx: 0, ty: 0)).concatenating(CGAffineTransform(scaleX: f.squeeze, y: 1))
            font = CTFontCreateCopyWithAttributes(font, f.size, &t, nil)
        }
        fonts[f] = font
        return font
    }
    func line(_ l: TextLine) -> CTLine {
        lock.lock(); defer { lock.unlock() }
        if let known = lines[l] { return known }
        let attributes: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font(l.font), .init(kCTForegroundColorFromContextAttributeName as String): true]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: attributes))
        if lines.count > 20_000 { lines = [:] }
        lines[l] = line
        return line
    }

    public func metrics(_ f: TextFont) -> FontMetrics {
        let font = font(f)
        return FontMetrics(ascent: CTFontGetAscent(font), descent: CTFontGetDescent(font), underlinePosition: CTFontGetUnderlinePosition(font), underlineThickness: CTFontGetUnderlineThickness(font))
    }
    public func width(_ l: TextLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line(l), nil, nil, nil)) }
    public func ink(_ l: TextLine) -> CGRect {
        let r = CTLineGetBoundsWithOptions(line(l), .useGlyphPathBounds)
        return r.isNull ? .zero : CGRect(x: r.minX, y: -r.maxY, width: r.width, height: r.height)
    }
    public func caret(_ l: TextLine, at index: Int) -> CGFloat { CTLineGetOffsetForStringIndex(line(l), index, nil) }

    /// 每个字形和它的位置，坐标向上
    private func glyphs(_ l: TextLine) -> [(font: CTFont, glyphs: [CGGlyph], positions: [CGPoint])] {
        (CTLineGetGlyphRuns(line(l)) as! [CTRun]).map { run in
            let n = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: n)
            var glyphs = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n), indices = [CFIndex](repeating: 0, count: n)
            CTRunGetGlyphs(run, all, &glyphs)
            CTRunGetPositions(run, all, &positions)
            CTRunGetStringIndices(run, all, &indices)
            if let own = l.positions { for i in 0..<n where own.indices.contains(indices[i]) { positions[i] = CGPoint(x: own[indices[i]].x, y: -own[indices[i]].y) } }
            return ((CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont, glyphs, positions)
        }
    }
    public func outline(_ l: TextLine) -> DrawPath {
        let out = DrawPath(), flip = CGAffineTransform(scaleX: 1, y: -1)
        for run in glyphs(l) {
            for (glyph, p) in zip(run.glyphs, run.positions) {
                guard let path = CTFontCreatePathForGlyph(run.font, glyph, nil) else { continue }
                out.addPath(DrawPath(path), transform: CGAffineTransform(translationX: p.x, y: p.y).concatenating(flip))
            }
        }
        return out
    }
    public func missing(_ l: TextLine) -> String {
        guard !l.text.isEmpty else { return "" }
        var covered: Set<Int> = []
        for run in CTLineGetGlyphRuns(line(l)) as! [CTRun] {
            let n = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: n)
            var gs = [CGGlyph](repeating: 0, count: n), indices = [CFIndex](repeating: 0, count: n)
            CTRunGetGlyphs(run, all, &gs)
            CTRunGetStringIndices(run, all, &indices)
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            let family = CTFontCopyFamilyName(runFont) as String
            let ps = CTFontCopyPostScriptName(runFont) as String
            if family.contains("LastResort") || ps.contains("LastResort") { continue }
            for i in 0..<n where gs[i] != 0 { covered.insert(indices[i]) }
        }
        var out = "", seen: Set<Character> = []
        var offset = 0
        for ch in l.text {
            let units = ch.utf16.count
            if !ch.isWhitespace, !covered.contains(offset), seen.insert(ch).inserted {
                out.append(ch)
            }
            offset += units
        }
        return out
    }

    /// 选到的字体文件里的名字，以及一行字实际用到的各种字体（缺字时系统会换别的）。核对别的量字实现时用
    public func postScript(_ f: TextFont) -> String { CTFontCopyPostScriptName(font(f)) as String }
    public func used(_ l: TextLine) -> [String] { glyphs(l).map { CTFontCopyPostScriptName($0.font) as String } }

    // MARK: 图片

    private func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    public func pixels(of data: Data) -> (width: Int, height: Int)? { image(data).map { ($0.width, $0.height) } }
    private func png(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? out as Data : nil
    }
    public func png(_ data: Data, crop: CGRect?) -> Data? {
        guard let whole = image(data), let part = crop.map({ whole.cropping(to: $0) }) ?? whole else { return nil }
        return png(part)
    }
    public func png(_ commands: [DrawCommand], width: Int, height: Int) -> Data? {
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(height))
        c.scaleBy(x: 1, y: -1)
        draw(commands, in: c)
        return c.makeImage().flatMap(png)
    }
    public func decode(_ bytes: Data, codepage: Int) -> String? {
        String(data: bytes, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(UInt32(codepage)))))
    }

    public func combine(_ a: DrawPath, _ b: DrawPath, subtracts: Bool) -> DrawPath {
        DrawPath(subtracts ? a.cgPath.subtracting(b.cgPath) : a.cgPath.intersection(b.cgPath))
    }

    // MARK: 播放绘图指令

    /// 上下文须为 y 向下
    public func draw(_ commands: [DrawCommand], in c: CGContext) {
        func color(_ x: Color) -> CGColor { CGColor(srgbRed: x.red, green: x.green, blue: x.blue, alpha: x.alpha) }
        var pictures: [ObjectIdentifier: CGImage] = [:]
        for command in commands {
            switch command {
            case .clip(let path, let rule): c.saveGState(); c.addPath(path.cgPath); c.clip(using: rule == .evenOdd ? .evenOdd : .winding)
            case .unclip: c.restoreGState()
            case .fill(let path, let ink, let rule):
                c.setFillColor(color(ink))
                c.addPath(path.cgPath)
                c.fillPath(using: rule == .evenOdd ? .evenOdd : .winding)
            case .stroke(let path, let ink, let style, let t):
                c.saveGState()
                c.concatenate(t)
                c.setStrokeColor(color(ink))
                c.setLineWidth(style.width)
                c.setLineCap([.butt, .round, .square][style.cap.rawValue])
                c.setLineJoin([.miter, .round, .bevel][style.join.rawValue])
                c.setMiterLimit(style.miter)
                c.setLineDash(phase: 0, lengths: style.dash)
                c.addPath(path.cgPath)
                c.strokePath()
                c.restoreGState()
            case .text(let l, let ink, let t):
                c.saveGState()
                c.concatenate(t)
                c.scaleBy(x: 1, y: -1)
                c.textMatrix = .identity
                c.textPosition = .zero
                c.setFillColor(color(ink))
                if l.font.thickness > 0 {
                    c.setStrokeColor(color(ink))
                    c.setLineWidth(l.font.size * l.font.thickness)
                    c.setLineJoin(.round)
                    c.setTextDrawingMode(.fillStroke)
                }
                if l.positions == nil { CTLineDraw(line(l), c) } else { for run in glyphs(l) { CTFontDrawGlyphs(run.font, run.glyphs, run.positions, run.glyphs.count, c) } }
                c.restoreGState()
            case .image(let picture, let rect, let t, let smooth, let opacity):
                guard let image = pictures[ObjectIdentifier(picture)] ?? image(picture.data) else { continue }
                pictures[ObjectIdentifier(picture)] = image
                c.saveGState()
                c.concatenate(t)
                c.interpolationQuality = smooth ? .high : .none
                c.setAlpha(opacity)
                c.translateBy(x: rect.minX, y: rect.maxY)
                c.scaleBy(x: 1, y: -1)
                c.draw(image, in: CGRect(origin: .zero, size: rect.size))
                c.restoreGState()
            case .gradient(let stops, let a, let b):
                if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { color($0.color) } as CFArray, locations: stops.map(\.stop)) {
                    drawGradient(g, isClear: stops.contains { $0.color.alpha < 1 }, from: a, to: b, in: c.boundingBoxOfClipPath, on: c)
                }
            }
        }
    }
}

public extension DrawPath {
    var cgPath: CGPath {
        let out = CGMutablePath()
        for step in steps {
            switch step {
            case .move(let p): out.move(to: p)
            case .line(let p): out.addLine(to: p)
            case .quad(let c, let p): out.addQuadCurve(to: p, control: c)
            case .curve(let a, let b, let p): out.addCurve(to: p, control1: a, control2: b)
            case .close: out.closeSubpath()
            }
        }
        return out
    }
    convenience init(_ path: CGPath) {
        self.init()
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: self.move(to: p[0])
            case .addLineToPoint: self.addLine(to: p[0])
            case .addQuadCurveToPoint: self.addQuadCurve(to: p[1], control: p[0])
            case .addCurveToPoint: self.addCurve(to: p[2], control1: p[0], control2: p[1])
            case .closeSubpath: self.closeSubpath()
            @unknown default: break
            }
        }
    }
}

/// 画一条直的渐变，铺满 box。苹果写 PDF 时会丢掉渐变里的透明（由蓝到透明印成由蓝到红），所以带透明的先画成图片
func drawGradient(_ gradient: CGGradient, isClear: Bool, from a: CGPoint, to b: CGPoint, in box: CGRect, on context: CGContext) {
    let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation], dense = min(300 / 72, 4000 / max(box.width, box.height, 1))
    let width = Int((box.width * dense).rounded(.up)), height = Int((box.height * dense).rounded(.up))
    guard isClear, width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let inner = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return context.drawLinearGradient(gradient, start: a, end: b, options: options) }
    inner.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
    inner.translateBy(x: -box.minX, y: -box.minY)
    inner.drawLinearGradient(gradient, start: a, end: b, options: options)
    if let image = inner.makeImage() { context.draw(image, in: box) }
}
