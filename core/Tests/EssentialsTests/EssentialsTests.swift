// 小基础库和系统的逐项对照：同样的内容，写出来、读进来都要一样
import XCTest
import Foundation
@testable import Essentials

private typealias Mine = Essentials.Data

private struct Rich: Codable, Equatable {
    enum Shape: Codable, Equatable { case none, circle(Double), box(width: Double, note: String?) }
    enum Side: String, Codable, CodingKeyRepresentable { case left, right }
    var text = "", whole = 0, real = 0.0, isOn = false, small: Float = 0, byte: UInt8 = 0, big: UInt64 = 0
    var maybe: Double?, list: [Double] = [], nested: [[Int?]] = [], shape = Shape.none, shapes: [Shape] = []
    var names: [String: Int] = [:], byNumber: [Int: String] = [:], bySide: [Side: Int] = [:]
    var children: [Rich] = []
}

final class EssentialsTests: XCTestCase {
    private var samples: [Rich] {
        var a = Rich(text: "中文 é/\\\"\n\t\r\u{8}\u{c}\u{1}\u{7f}\u{2028}👨‍👩‍👧", whole: -5, real: 0.1 + 0.2, isOn: true, small: 0.1, byte: 255, big: .max)
        a.list = [0, -0.0, 1, 1e15, 1e16, 1e17, 1.5e300, 5e-324, 1.0 / 3, 100, 123456789012345680, 1e-5, 0.0001, -2.5]
        a.nested = [[1, nil], [], [3]]
        a.shapes = [.none, .circle(1.5), .box(width: 2, note: nil), .box(width: 3, note: "x")]
        a.names = ["b": 1, "a": 2, "B": 3, "a10": 4, "a2": 5, "é": 6, "中": 7, "": 8, "Z": 9, "_x": 10, "a/b": 11]
        a.byNumber = [3: "c"]
        a.bySide = [.left: 1]
        var b = Rich(maybe: 7, shape: .circle(0))
        b.children = [a, Rich()]
        return [Rich(), a, b]
    }

    func testWriting() throws {
        let formats: [(JSONEncoderFormat, Essentials.JSONEncoder.OutputFormatting)] = [([.sortedKeys], .sortedKeys), ([.sortedKeys, .prettyPrinted], [.sortedKeys, .prettyPrinted]),
            ([.sortedKeys, .withoutEscapingSlashes, .prettyPrinted], [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted])]
        for (theirs, mine) in formats {
            let a = Foundation.JSONEncoder(), b = Essentials.JSONEncoder()
            (a.outputFormatting, b.outputFormatting) = (theirs, mine)
            for s in samples { XCTAssertEqual(String(decoding: try a.encode(s), as: UTF8.self), String(decoding: try b.encode(s), as: UTF8.self)) }
            func same<T: Encodable>(_ v: T, line: UInt = #line) throws { XCTAssertEqual(String(decoding: try a.encode(v), as: UTF8.self), String(decoding: try b.encode(v), as: UTF8.self), line: line) }
            try same([Int]()); try same([String: Int]()); try same("a"); try same(1.0); try same([[String: [Int]]]()); try same([nil, 1] as [Int?]); try same(["x": nil] as [String: Int?])
        }
        XCTAssertThrowsError(try Essentials.JSONEncoder().encode([Double.nan]))
        XCTAssertThrowsError(try Essentials.JSONEncoder().encode(["a": Double.infinity]))
    }
    private typealias JSONEncoderFormat = Foundation.JSONEncoder.OutputFormatting

    func testReading() throws {
        for s in samples {
            let bytes = [UInt8](try Foundation.JSONEncoder().encode(s))
            XCTAssertEqual(try Essentials.JSONDecoder().decode(Rich.self, from: Mine(bytes)), s)
        }
        // 各种写法，读得出读不出、读成什么都要一样
        func same<T: Decodable & Equatable>(_ type: T.Type, _ text: String, line: UInt = #line) {
            let a = try? Foundation.JSONDecoder().decode(type, from: Foundation.Data(text.utf8)), b = try? Essentials.JSONDecoder().decode(type, from: Mine(text.utf8))
            XCTAssertEqual(a, b, text, line: line)
        }
        for t in ["[1,2]", " [ 1 , 2 ] ", "[1,2,]", "[,]", "[1 2]", "[1.0,2e0]", "[1.5]", "[01]", "[-0]", "[-1]", "[+1]", "[1]x", "[1", "", " ", "null", "[null]", "[1e400]", "[99999999999999999999]", "[true]", "[\"1\"]", "[1.]", "[.5]", "[1e]", "[NaN]", "\u{feff}[1]", "/*x*/[1]", "[1]\n"] {
            same([Int].self, t); same([Double].self, t); same([UInt8].self, t); same([Int?].self, t); same([Float].self, t)
        }
        for t in [#""a""#, #""\u00e9\u4e2d""#, #""\ud83d\ude00""#, #""\ud83d""#, #""\ude00""#, #""\ud83dx""#, #""\x""#, #""\u12""#, "\"a\nb\"", "\"a\tb\"", #""\/\\\"\b\f\n\r\t""#, "\"未完", #""\u0000""#, "'a'"] { same(String.self, t) }
        for t in [#"{"a":1}"#, #"{"a":1,"a":2}"#, #"{"a":1,}"#, "{,}", "{}", #"{a:1}"#, #"{"a" : 1 }"#, #"{"a"}"#, #"{"a":}"#, #"{"a":null}"#, "[]", #"{"é":1,"e\u0301":2}"#] { same([String: Int].self, t); same([String: Int?].self, t) }
        same(Bool.self, "true"); same(Bool.self, "tru"); same(Bool.self, "1"); same(Rich.self, "{}")
        for n in [10, 511, 512, 513] { same(Deep.self, String(repeating: "[", count: n) + String(repeating: "]", count: n)) }
        // 坏的 UTF-8
        XCTAssertThrowsError(try Essentials.JSONDecoder().decode(String.self, from: Mine([34, 0xff, 34])))
    }
    private struct Deep: Decodable, Equatable { let d: Int; init(from decoder: Decoder) throws { var c = try decoder.unkeyedContainer(); d = c.isAtEnd ? 0 : try c.decode(Deep.self).d + 1 } }

    /// 出错时说得出在哪一格
    func testErrors() {
        struct Box: Codable { struct Inner: Codable { var n: Int }; var list: [Inner] }
        func path(_ text: String) -> [String] {
            do { _ = try Essentials.JSONDecoder().decode(Box.self, from: Mine(text.utf8)); return [] } catch let e as DecodingError {
                switch e {
                case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): return c.codingPath.map(\.stringValue)
                case .keyNotFound(let k, let c): return c.codingPath.map(\.stringValue) + [k.stringValue]
                @unknown default: return ["?"]
                }
            } catch { return ["别的错"] }
        }
        XCTAssertEqual(path(#"{"list":[{"n":1},{"n":"x"}]}"#), ["list", "Index 1", "n"])
        XCTAssertEqual(path(#"{"list":[{"n":1},{}]}"#), ["list", "Index 1", "n"])
        XCTAssertEqual(path("{}"), ["list"])
    }

    func testData() throws {
        for n in 0..<40 {
            let bytes = (0..<n).map { UInt8(truncatingIfNeeded: $0 * 37 + n) }, a = Foundation.Data(bytes), b = Mine(bytes)
            XCTAssertEqual(a.base64EncodedString(), b.base64EncodedString())
            XCTAssertEqual(Mine(base64Encoded: b.base64EncodedString()), b)
            XCTAssertEqual(try Foundation.JSONEncoder().encode([a]).map { $0 }, try Essentials.JSONEncoder().encode([b]).map { $0 })
        }
        for t in ["", "=", "AAAA", "AAA", "AA==", "A===", "AA=A", "AA= =", "A A=", "AAA=\n", "AB==", "é===", "AA==AA==", "-_AA"] { XCTAssertEqual(Foundation.Data(base64Encoded: t).map { [UInt8]($0) }, Mine(base64Encoded: t).map { [UInt8]($0) }, t) }
        // 切片沿用下标，subdata 从 0 数起
        let d = Mine([1, 2, 3, 4, 5]), s = d[2..<4]
        XCTAssertEqual([s.startIndex, s.count, Int(s[2]), Int(d.subdata(in: 2..<4)[0])], [2, 2, 3, 3])
        XCTAssertEqual(s, Mine([3, 4]))
        XCTAssertEqual(s.hashValue, Mine([3, 4]).hashValue)
        var m = d
        m.replaceSubrange(1..<3, with: [9]); m.append(contentsOf: [7]); m[0] = 8; m += Mine([6])
        XCTAssertEqual([UInt8](m), [8, 9, 4, 5, 7, 6])
        XCTAssertEqual(d.count, 5)
    }

    func testText() {
        for (a, b) in [("abc", "b"), ("abc", ""), ("", "a"), ("", ""), ("cafe\u{301}", "cafe"), ("cafe\u{301}", "é"), ("a\r\nb", "\n"), ("aab", "ab"), ("中文字", "文字"), ("ab", "abc")] {
            // Swift 自己的 contains：空字算含有，按字比
            XCTAssertEqual(has(a, b), b.isEmpty || a.indices.contains { a[$0...].starts(with: b) }, "\(a) \(b)")
        }
    }

    func testUUID() throws {
        let t = "0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0"
        XCTAssertEqual(Essentials.UUID(uuidString: t)?.uuidString, t)
        XCTAssertEqual(Essentials.UUID(uuidString: t.lowercased()), Essentials.UUID(uuidString: t))
        for bad in ["", "0F1E2D3C4B5A69788796A5B4C3D2E1F0", t + "0", "ZF1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0"] { XCTAssertNil(Essentials.UUID(uuidString: bad)) }
        let new = (0..<500).map { _ in Essentials.UUID().uuidString }
        XCTAssertEqual(Set(new).count, 500)
        for s in new { XCTAssertNotNil(Foundation.UUID(uuidString: s)); XCTAssertEqual(s.dropFirst(14).first, "4"); XCTAssertTrue("89AB".contains(s.dropFirst(19).first!)) }
        XCTAssertEqual(try Foundation.JSONEncoder().encode([Foundation.UUID(uuidString: t)!]).map { $0 }, try Essentials.JSONEncoder().encode([Essentials.UUID(uuidString: t)!]).map { $0 })
    }
}
