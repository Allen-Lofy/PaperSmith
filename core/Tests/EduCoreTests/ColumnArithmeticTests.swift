import XCTest
@testable import EduCore

final class ColumnArithmeticTests: CoreTestCase {
    private var style: ParagraphStyle {
        var style = ParagraphStyle()
        style.size = 10.52
        style.color = "#204080"
        return style
    }

    private func rows(_ figure: Figure) -> [String] {
        let boxes = figure.texts ?? []
        return Set(boxes.map { $0.frame[1] }).sorted().map { y in
            boxes.filter { $0.frame[1] == y }.sorted { $0.frame[0] < $1.frame[0] }.map { $0.paragraphs[0].plainText }.joined()
        }
    }

    private func check(_ value: ColumnArithmetic, rows: [(String, Double, [Double])], rules: [(Double, Double, Double)],
                       file: StaticString = #filePath, line: UInt = #line) throws -> Figure {
        let figure = try value.figure(style: style)
        let expected = rows.flatMap { s, y, xs in zip(s, xs).map { (String($0), $1, y) } }
        let boxes = try XCTUnwrap(figure.texts, file: file, line: line)
        XCTAssertEqual(boxes.count, expected.count, file: file, line: line)
        let actual = boxes.sorted { ($0.frame[1], $0.frame[0]) < ($1.frame[1], $1.frame[0]) }
        let reference = expected.sorted { ($0.2, $0.1) < ($1.2, $1.1) }
        let dx = actual[0].frame[0] - reference[0].1, dy = actual[0].frame[1] - reference[0].2
        for (box, (text, x, y)) in zip(actual, reference) {
            XCTAssertEqual(box.paragraphs[0].plainText, text, file: file, line: line)
            XCTAssertEqual(box.frame[0] - dx, x, accuracy: 0.4, file: file, line: line)
            XCTAssertEqual(box.frame[1] - dy, y, accuracy: 0.4, file: file, line: line)
            XCTAssertEqual(box.paragraphs[0].style.size, 10.52, accuracy: 0.01, file: file, line: line)
            XCTAssertNotNil(box.pin, file: file, line: line)
        }
        let strokes = figure.shapes.filter { $0.kind == .line && $0.points[0][1] == $0.points[1][1] }.sorted { $0.points[0][1] < $1.points[0][1] }
        XCTAssertEqual(strokes.count, rules.count, file: file, line: line)
        for (rule, (start, digit, y)) in zip(strokes, rules) {
            XCTAssertEqual(rule.points[0][0] - dx, start, accuracy: 0.4, file: file, line: line)
            XCTAssertEqual(rule.points[1][0] - dx, digit + 5.26 + 10.52 * 0.35, accuracy: 0.4, file: file, line: line)
            XCTAssertEqual(rule.points[0][1] - dy, y, accuracy: 0.4, file: file, line: line)
            XCTAssertEqual(rule.width, 0.6, file: file, line: line)
            XCTAssertEqual(rule.color, style.color, file: file, line: line)
        }
        XCTAssertEqual(Set(figure.elements.compactMap(\.group)).count, 1, file: file, line: line)
        XCTAssertTrue(figure.elements.allSatisfy { $0.group != nil }, file: file, line: line)
        return figure
    }

    func testAppendixAdditionAndMultiplication() throws {
        let three = [112.73, 121.49, 130.24], two = [121.49, 130.25], pair = [112.73, 121.49], shifted = [103.97, 112.72]
        _ = try check(.init(expression: "123+45"), rows: [
            ("123", 70.89, three), ("+45", 82.81, [100.10] + two), ("168", 98.58, three)
        ], rules: [(94.9, 130.24, 87.38)])
        _ = try check(.init(expression: "304-58"), rows: [
            ("304", 70.89, three), ("-58", 82.81, [100.10] + two), ("246", 98.58, three)
        ], rules: [(94.9, 130.24, 87.38)])
        _ = try check(.init(expression: "34*12"), rows: [
            ("34", 70.89, pair), ("×12", 82.81, [100.10] + pair), ("68", 98.58, pair),
            ("34", 110.50, shifted), ("408", 125.06, shifted + [121.48])
        ], rules: [(94.9, 121.49, 87.38), (94.9, 121.49, 113.88)])
        _ = try check(.init(expression: "1.25*0.4"), rows: [
            ("1.25", 70.89, [113.60, 118.86, 124.98, 136.37]), ("×0.4", 82.81, [100.10, 124.99, 130.25, 136.37]),
            ("0.500", 98.58, [102.21, 107.47, 113.59, 124.98, 136.36])
        ], rules: [(94.9, 136.37, 87.38)])
        let boxed = [123.84, 141.18], moved = [106.50, 123.84]
        let figure = try check(.init(expression: "34*12", isBoxed: true), rows: [
            ("34", 71.73, boxed), ("×12", 86.14, [100.10] + boxed), ("68", 102.95, boxed),
            ("34", 117.36, moved), ("408", 134.39, moved + [141.18])
        ], rules: [(94.9, 141.18, 90.88), (94.9, 141.18, 122.25)])
        let frames = figure.shapes.filter { $0.kind == .rect }
        XCTAssertEqual(frames.count, 11)
        let first = try XCTUnwrap(figure.texts?.first)
        XCTAssertEqual(frames[0].points[0][0] - first.frame[0], 120.4 - 123.84, accuracy: 0.4)
        XCTAssertEqual(frames[0].points[0][1] - first.frame[1], 62.1 - 71.73, accuracy: 0.4)
        XCTAssertEqual(frames[0].points[1][0] - frames[0].points[0][0], 11.6, accuracy: 0.4)
        XCTAssertEqual(frames[0].points[1][1] - frames[0].points[0][1], 11.6, accuracy: 0.4)
    }

    func testAppendixDivision() throws {
        let x = [119.56, 128.32, 137.08], q = Array(x.suffix(2)), d = [97.48, 103.79]
        let figure = try check(.init(expression: "144/12"), rows: [
            ("12", 70.89, q), ("12144", 84.23, d + x), ("12", 96.16, Array(x.prefix(2))),
            ("24", 108.80, q), ("24", 120.73, q), ("0", 133.37, [137.09])
        ], rules: [(115.0, 137.08, 74.25), (116.9, 128.32, 99.12), (125.8, 137.08, 123.62)])
        let arc = try XCTUnwrap(figure.shapes.first { $0.kind == .quad }), topRule = try XCTUnwrap(figure.shapes.first { $0.points.first == arc.points.first && $0.kind == .line })
        XCTAssertEqual(arc.points[0], topRule.points[0])
        XCTAssertGreaterThan(arc.points[1][0], arc.points[0][0])

        let t = [113.25, 122.01, 130.77], u = Array(t.suffix(2))
        _ = try check(.init(expression: "100/7"), rows: [
            ("14", 70.89, u), ("7100", 84.23, [97.48] + t), ("7", 96.16, [122.01]),
            ("30", 108.80, u), ("28", 120.73, u), ("2", 133.37, [130.77])
        ], rules: [(108.8, 130.77, 74.25), (110.6, 122.01, 99.12), (119.4, 130.77, 123.62)])
        _ = try check(.init(expression: "3.6/0.12"), rows: [
            ("30", 70.89, q), ("12360", 84.23, d + x), ("36", 96.16, Array(x.prefix(2))), ("0", 108.80, [128.33])
        ], rules: [(115.0, 137.08, 74.25), (116.9, 128.32, 99.12)])

        let f = [100.11, 108.87, 117.63], v = [128.15, 134.46]
        let french = try check(.init(expression: "144/12", isFrench: true), rows: [
            ("14412", 74.29, f + v), ("1212", 86.22, Array(f.prefix(2)) + v),
            ("24", 98.86, Array(f.suffix(2))), ("24", 110.79, Array(f.suffix(2))), ("0", 123.43, [117.63])
        ], rules: [(125.52, 134.46, 76.88), (97.5, 108.87, 89.12), (106.2, 117.63, 113.75)])
        let vertical = try XCTUnwrap(french.shapes.first { $0.kind == .line && $0.points[0][0] == $0.points[1][0] })
        let first = try XCTUnwrap(french.texts?.first { $0.paragraphs[0].plainText == "4" })
        XCTAssertEqual(vertical.points[0][0] - first.frame[0], (117.63 + 5.26 + 128.15) / 2 - 108.87, accuracy: 0.4)
        XCTAssertEqual(vertical.points[0][1] - first.frame[1], 66 - 74.29, accuracy: 0.4)
        XCTAssertEqual(vertical.points[1][1] - first.frame[1], 126 - 74.29, accuracy: 0.4)
    }

    func testValidationAndDecimals() throws {
        for invalid in ["", "4", "-1+3", "2+-3", "1..2+3", "1 2+3", "1/0.00", "1-2", "2*3+4", "1/2/3", "1234567890123+0", "④+1", "A/2"] {
            XCTAssertThrowsError(try ColumnArithmetic(expression: invalid).figure(style: style), invalid) {
                XCTAssertNotNil(($0 as? LocalizedError)?.errorDescription)
            }
        }
        func figure(_ expression: String) throws -> Figure { try ColumnArithmetic(expression: expression).figure(style: style) }
        let sum = try ColumnArithmetic(expression: "１．２５＋3.4−.05", hasBoldPoint: true).figure(style: style)
        XCTAssertEqual(rows(sum), ["1.25", "+3.4", "-0.05", "4.60"])
        let points = try XCTUnwrap(sum.texts).filter { $0.paragraphs[0].plainText == "." }
        XCTAssertEqual(Set(points.map { $0.frame[0] }).count, 1)
        XCTAssertTrue(points.allSatisfy { $0.paragraphs[0].style.bold })
        XCTAssertEqual(try rows(figure("5－8+7-1")).last, "3")
        XCTAssertEqual(try rows(figure("99+8+7")).last, "114")
        XCTAssertEqual(try rows(figure("90-5-6")).last, "79")
        let wide = try figure("999999999999X999999999999")
        XCTAssertEqual(rows(wide).last, "999999999998000000000001")
        let leftmost = try XCTUnwrap(wide.texts?.filter { $0.paragraphs[0].plainText != "×" }.map { $0.frame[0] }.min())
        XCTAssertTrue(wide.shapes.allSatisfy { $0.points[0][0] < leftmost })
        XCTAssertEqual(try rows(figure("34×101")), ["34", "×101", "34", "34", "3434"])
        XCTAssertEqual(try rows(figure("1236÷12")), ["103", "121236", "12", "36", "36", "0"])
        let decimalDivision = try figure("1.20/4")
        XCTAssertEqual(rows(decimalDivision).first, "0.30")
        let divisionPoints = try XCTUnwrap(decimalDivision.texts).filter { $0.paragraphs[0].plainText == "." }
        XCTAssertEqual(divisionPoints.count, 2)
        XCTAssertEqual(Set(divisionPoints.map { $0.frame[0] }).count, 1)
        XCTAssertEqual(try rows(figure("1/2")), ["0", "21", "1"])
        let blank = try ColumnArithmetic(expression: "34*12", isBlank: true).figure(style: style)
        XCTAssertEqual(blank.shapes.filter { $0.kind == .rect }.count, 11)
        XCTAssertEqual(rows(blank), ["×"])
        let boxed = try ColumnArithmetic(expression: "1.25*0.4", isBoxed: true).figure(style: style)
        for point in try XCTUnwrap(boxed.texts).filter({ $0.paragraphs[0].plainText == "." }) {
            XCTAssertFalse(boxed.shapes.contains { box in
                box.kind == .rect && box.points[0][0] <= point.frame[0] && point.frame[0] <= box.points[1][0]
                    && box.points[0][1] <= point.frame[1] && point.frame[1] <= box.points[1][1]
            })
        }
    }

    func testRandomIntegerArithmetic() throws {
        var seed: UInt64 = 8972341
        func random(_ bound: UInt64) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 24) % bound)
        }
        for _ in 0..<80 {
            let a = random(1_000_000), b = random(1_000_000), c = random(1_000_000), divisor = random(999) + 1
            for (expression, result) in [("\(a)+\(b)+\(c)", a + b + c), ("\(a + b + c)-\(b)-\(c)", a), ("\(a)*\(b)", a * b)] {
                XCTAssertEqual(try rows(ColumnArithmetic(expression: expression).figure(style: style)).last, String(result), expression)
            }
            let divide = "\(a)/\(divisor)", quotientAndRemainder = try rows(ColumnArithmetic(expression: divide).figure(style: style))
            XCTAssertEqual(quotientAndRemainder.first, String(a / divisor), divide)
            XCTAssertEqual(quotientAndRemainder.last, String(a % divisor), divide)
        }
    }
}
