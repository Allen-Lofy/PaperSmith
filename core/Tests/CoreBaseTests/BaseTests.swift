import Compression
@testable import CoreBase
import Foundation
import HostMac
import XCTest

/// 自己写的小工具和系统的结果逐个比
final class BaseTests: CoreTestCase {
    private var random = SystemRandomNumberGenerator()

    /// 固定位数的小数和 C 的写法相同，包括正好一半的、很大很小的
    func testFixedText() {
        var values: [Double] = [0, -0.0, 0.5, 1.5, 2.5, 0.125, 0.375, 1e-9, -1e-9, 999.9995, 0.0005, 1e15, 1e22, 123456789.987654321, 9.995, -2.5, .leastNonzeroMagnitude, 1e300, 4.35, 0.1]
        for _ in 0..<5000 { values.append(Double.random(in: -1000...1000, using: &random)); values.append((Double.random(in: -1e6...1e6, using: &random) * 8).rounded() / 8) }
        // 极大极小的数走慢的算法，取一些就够
        for _ in 0..<60 { values.append(Double(bitPattern: UInt64.random(in: 0...UInt64.max, using: &random) & ~(1 << 62))) }
        for v in values where v.isFinite { for n in [0, 1, 3, 4, 10] { XCTAssertEqual(fixedText(v, n), String(format: "%.\(n)f", v), "\(v) \(n)") } }
        XCTAssertEqual(hexText(255, 4), "00FF")
        for v in values.prefix(10_000) + [999999.7, 99999.96, 9.999997, 0.00012345678, 0.00001234567, 1234567.5, -0.25] where abs(v) < 1e14 && (v == 0 || abs(v) > 1e-14) { XCTAssertEqual(sixDigits(v), String(format: "%.6g", v)) }
    }

    func testStrings() {
        XCTAssertEqual("a，b，，c".pieces(between: "，"), ["a", "b", "", "c"])
        XCTAssertEqual("页{页码}/{页码}".swapping("{页码}", for: "3"), "页3/3")
        XCTAssertEqual("  a b \n".trimmed(), "a b")
        XCTAssertEqual("  a \n".trimmedSpaces(), "a \n")
        // 加斜杠的数学符号，整个平面都和系统合成的一样
        for v in 0x20...0xFFFF as ClosedRange<UInt32> {
            // 本身是附加符号的不会拿来加斜杠
            guard let c = Unicode.Scalar(v), c.properties.canonicalCombiningClass == .notReordered else { continue }
            let s = String(Character(c))
            guard s.precomposedStringWithCanonicalMapping.unicodeScalars.elementsEqual(s.unicodeScalars) else { continue }
            XCTAssertTrue(struckThrough(s).unicodeScalars.elementsEqual((s + "\u{338}").precomposedStringWithCanonicalMapping.unicodeScalars), s)
        }
    }

    func testJson() throws {
        let value: [String: Any] = ["b": [1, 2.5, true, "a\"/\\\n中"], "a": ["x": -3.25, "空": [String: Any]()], "n": 1.0]
        let known = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertEqual(jsonText(value), String(decoding: known, as: UTF8.self))
    }

    /// 正则和 NSRegularExpression 逐个比：命中的位置、各分组
    func testPatterns() throws {
        let patterns = [
            #"a+b*?c"#, #"(\d+)[.．、](?!\d)"#, #"^\s*([一二三四五六七八九十]+)[、.．]"#, #"(?<![A-Za-z0-9])x(?![a-z])"#, #"(a|ab)(c|bcd)(d*)"#, #"(\w)\1"#, #"[^,，;；]+"#,
            #"\p{Han}{2,3}"#, #"(?:选|填)择?题"#, #"\bA\w*"#, #"[A-D]{2,}"#, #"(x)?(y)?z"#, #"^$"#, #".*$"#, #"(.*?)([,，]|$)"#, #"[\s\u3000]+"#, #"(ab?)*c"#, #"a{2}"#, #"[a-z&&[^b]]+"#, #"\\[A-Za-z]+"#,
            #"(?<year>\d{4})年"#, #"[\p{L}\d]+?题"#, #"(a++)b"#, #"[（(]\s*([A-D]*)\s*[)）]"#, #"\$(\d)"#, #"(?=\d)\w+"#, #"(?:a|b|)+c"#, #"[\]\-x]+"#, #"\S+\R?"#, #"\q|\R"#,
        ]
        let texts = [
            "", "aabbc abc ac c", "1. 选择题 12．填空 3.5 米、4、解答", "一、选择题（每题5分）\n二．填空题\n　三、解答", "xx x1 ax x yx", "abcd aabbccdd 11 22", "a,b，c;d；；e",
            "2024年高考数学试题\r\n第1题 (A) （ B ） ()", "yz xz xyz z", "\\frac{a}{b} \\alpha+$3", "ABBA ABCD Apple", "ababc abac aaab aab", "汉字mixed文字𝑥𝑦 emoji😀尾", "]-x-]x", "\n\n末行\n",
        ]
        for pattern in patterns {
            for (isCaseless, isMultiline) in [(false, false), (true, true)] {
                let known = try NSRegularExpression(pattern: pattern, options: isCaseless ? [.caseInsensitive, .anchorsMatchLines] : []), own = try TextPattern(pattern, ignoresCase: isCaseless, isMultiline: isMultiline)
                for text in texts {
                    let a = known.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0)) } }
                    XCTAssertEqual(own.matches(in: text).map(\.groups), a, "\(pattern) 在 \(text)")
                }
            }
        }
        for bad in ["(", "a)", "[a", "*a", "a{2,1}", #"\"#, #"(?<x"#, #"(?<年>a)"#, #"\2(a)"#] { XCTAssertThrowsError(try TextPattern(bad), bad); XCTAssertThrowsError(try NSRegularExpression(pattern: bad), bad) }
        let odd = "a.b*c(中)[x]{1}^$|\\?+"
        XCTAssertEqual(try TextPattern(TextPattern.escaped(odd)).matches(in: "前" + odd).map(\.range), [1..<(1 + odd.utf16.count)])
        // 很糟的式子不能卡住
        let start = Date()
        _ = try TextPattern("(a+)+b").matches(in: String(repeating: "a", count: 40))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    /// 压缩的结果系统能解开，系统压的我们也能解开
    func testDeflate() throws {
        let samples = [Data(), Data("a".utf8), Data(String(repeating: "<w:t>集合</w:t>", count: 3000).utf8), Data((0..<70_000).map { _ in UInt8.random(in: 0...255) }), Data(repeating: 0, count: 200_000)]
        for data in samples {
            let packed = Deflate.pack([UInt8](data))
            XCTAssertEqual(Deflate.unpack(packed[...], size: data.count).map { Data($0) } ?? (data.isEmpty ? Data() : nil), data)
            guard !data.isEmpty else { continue }
            var out = Data(count: data.count)
            let n = out.withUnsafeMutableBytes { to in packed.withUnsafeBufferPointer { compression_decode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, data.count, $0.baseAddress!, packed.count, nil, COMPRESSION_ZLIB) } }
            XCTAssertEqual(n, data.count); XCTAssertEqual(out, data)
            var small = [UInt8](repeating: 0, count: data.count + 1000)
            let size = data.withUnsafeBytes { compression_encode_buffer(&small, small.count, $0.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB) }
            XCTAssertEqual(Deflate.unpack(small[..<size], size: data.count).map { Data($0) }, data)
        }
        XCTAssertNil(Deflate.unpack([1, 2, 3, 4], size: 10))
    }

    /// 路径的范围和 CoreGraphics 一样
    func testPaths() {
        func same(_ own: DrawPath, _ known: CGPath, _ name: String) {
            // 斜着变换以后，系统的外框取得偏大，只比真正的范围
            for (a, b) in [(own.boundingBoxOfPath, known.boundingBoxOfPath)] + (name == "变换" ? [] : [(own.boundingBox, known.boundingBox)]) {
                for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.maxX, b.maxX), (a.maxY, b.maxY)] { XCTAssertEqual(x, y, accuracy: 0.01, name) }
            }
        }
        let r = CGRect(x: 3, y: 4, width: 50, height: 20), t = CGAffineTransform(a: 1, b: 0.3, c: -0.2, d: 2, tx: 5, ty: 6)
        same(DrawPath(ellipseIn: r), CGPath(ellipseIn: r, transform: nil), "椭圆")
        same(DrawPath(roundedRect: r, cornerWidth: 5, cornerHeight: 3), CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 3, transform: nil), "圆角框")
        same(DrawPath(ellipseIn: r).transformed(t), { let p = CGMutablePath(); p.addEllipse(in: r); let q = CGMutablePath(); q.addPath(p, transform: t); return q }(), "变换")
        for (a, b) in [(0.0, 1.0), (1, 0), (-2, 3), (3, -2), (0.5, 0.5 + 2 * .pi), (0.5, 0.5 - 2 * .pi)] as [(CGFloat, CGFloat)] {
            for isClockwise in [false, true] {
                let own = DrawPath(), known = CGMutablePath()
                own.addArc(center: .zero, radius: 10, startAngle: a, endAngle: b, clockwise: isClockwise)
                known.addArc(center: .zero, radius: 10, startAngle: a, endAngle: b, clockwise: isClockwise)
                XCTAssertEqual(own.boundingBoxOfPath.width, known.boundingBoxOfPath.width, accuracy: 0.02, "弧 \(a) \(b) \(isClockwise)")
                XCTAssertEqual(own.currentPoint.x, known.currentPoint.x, accuracy: 0.001)
                XCTAssertEqual(own.currentPoint.y, known.currentPoint.y, accuracy: 0.001)
            }
        }
        let own = DrawPath(), known = CGMutablePath()
        own.move(to: .zero); own.addArc(tangent1End: CGPoint(x: 20, y: 0), tangent2End: CGPoint(x: 30, y: 15), radius: 4)
        known.move(to: .zero); known.addArc(tangent1End: CGPoint(x: 20, y: 0), tangent2End: CGPoint(x: 30, y: 15), radius: 4)
        XCTAssertEqual(own.currentPoint.x, known.currentPoint.x, accuracy: 0.001)
        XCTAssertEqual(own.currentPoint.y, known.currentPoint.y, accuracy: 0.001)
        same(own, known, "切线圆角")
    }

    /// 裁剪、存取状态以后，每条指令仍在该在的范围里
    func testCanvas() {
        let c = Canvas()
        c.clip(to: CGRect(x: 0, y: 0, width: 50, height: 50))
        c.saveGState()
        c.translateBy(x: 10, y: 0)
        c.clip(to: CGRect(x: 0, y: 0, width: 5, height: 5))
        c.setFillColor(.red)
        c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        c.restoreGState()
        c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        c.resetClip()
        c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        var depth: [Int] = [], open = 0, boxes: [CGRect] = [], colors: [Color] = []
        for command in c.finish() {
            switch command {
            case .clip: open += 1
            case .unclip: open -= 1
            case .fill(let p, let color, _): depth.append(open); boxes.append(p.boundingBox); colors.append(color)
            default: XCTFail()
            }
        }
        XCTAssertEqual(depth, [2, 1, 0]); XCTAssertEqual(open, 0)
        XCTAssertEqual(boxes.map(\.minX), [10, 0, 0])
        XCTAssertEqual(colors.map(\.red), [1, 0, 0])
    }
}
