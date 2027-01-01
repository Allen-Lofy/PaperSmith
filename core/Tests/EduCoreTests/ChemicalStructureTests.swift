import XCTest
import CoreBase
@testable import EduCore

final class ChemicalStructureTests: CoreTestCase {
    private let style = ParagraphStyle()

    private func make(_ s: String) throws -> Figure { try ChemicalStructure(expression: s).figure(style: style) }

    func testDrawnStructure() throws {
        let figure = try make("    H   H\n    |   |\nH - C - C - O - H\n    |   |\n    H   H")
        let boxes = try XCTUnwrap(figure.texts)
        XCTAssertEqual(boxes.map { $0.paragraphs[0].plainText }.joined(), "HHHCCOHHH")
        XCTAssertEqual(figure.shapes.count, 8)
        let chain = boxes[2...6]
        XCTAssertEqual(Set(chain.map { $0.frame[1] }).count, 1)
        for shape in figure.shapes {
            let p = shape.points
            XCTAssertEqual(hypot(p[1][0] - p[0][0], p[1][1] - p[0][1]), 14, accuracy: 0.01)
            XCTAssertEqual(shape.kind, .line)
            XCTAssertEqual(shape.group, boxes.first?.group)
        }
        let vertical = figure.shapes.filter { abs($0.points[0][0] - $0.points[1][0]) < 0.01 }
        XCTAssertEqual(vertical.count, 4)
        for (i, c) in [boxes[3], boxes[4]].enumerated() {
            let x = c.frame[0] + Host.services.ink(TextLine("C", TextFont(name: style.latinFont, size: style.size))).midX
            XCTAssertEqual(vertical[i].points[0][0], x, accuracy: 0.4)
            XCTAssertEqual(vertical[i + 2].points[0][0], x, accuracy: 0.4)
        }
    }

    func testScriptsAndBondOrders() throws {
        let condensed = try make("CH3-CH2-OH")
        let texts = try XCTUnwrap(condensed.texts)
        XCTAssertEqual(texts.map { $0.paragraphs[0].plainText }.joined(), "CH3CH2OH")
        XCTAssertGreaterThan(texts[2].frame[1], texts[1].frame[1])
        XCTAssertLessThan(texts[2].paragraphs[0].style.size, texts[1].paragraphs[0].style.size)
        XCTAssertEqual(condensed.shapes.count, 2)
        let charge = try XCTUnwrap(make("NH4^+").texts)
        XCTAssertEqual(charge.last?.paragraphs[0].plainText, "+")
        XCTAssertLessThan(charge[3].frame[1], charge[0].frame[1])
        XCTAssertEqual(try make("(CH3)2").texts?.count, 6)
        XCTAssertEqual(try make("O^2-").texts?.last?.paragraphs[0].plainText, "−")
        XCTAssertEqual(try make("H-C-H").shapes.count, 2)
        for (s, order) in [("CH2=CH2", 2), ("CH#CH", 3), ("C\n‖\nC", 2), ("C \n||\nC ", 2), ("C  \n|||\nC  ", 3)] {
            let lines = try make(s).shapes
            XCTAssertEqual(lines.count, order, s)
            let p = lines[0].points[0], q = lines[1].points[0]
            XCTAssertEqual(hypot(q[0] - p[0], q[1] - p[1]), style.size * 0.22, accuracy: 0.01, s)
        }
    }

    func testGroupAnchorsAndDiagonals() throws {
        for (input, atom, letter) in [("H\n|\nCH3", 1, "C"), (" H\n |\nHO", 2, "O")] {
            let figure = try make(input), box = try XCTUnwrap(figure.texts?[atom])
            let ink = Host.services.ink(TextLine(letter, TextFont(name: style.latinFont, size: style.size)))
            XCTAssertEqual(figure.shapes[0].points[1][0], box.frame[0] + ink.midX, accuracy: 0.4)
            XCTAssertEqual(figure.shapes[0].points[1][1], box.frame[1] + ink.minY - 1.5, accuracy: 0.4)
        }
        for (input, slope) in [("H\n \\\n  C", 1.0), ("  H\n /\nC", -1.0)] {
            let p = try make(input).shapes[0].points, dx = p[1][0] - p[0][0], dy = p[1][1] - p[0][1]
            XCTAssertEqual(dx / dy, slope, accuracy: 0.01)
            XCTAssertEqual(hypot(dx, dy), 14, accuracy: 0.01)
        }
    }

    func testLocationsOfErrors() {
        for (s, expected) in [("H-", "第 1 行第 2 列"), (" H\n |", "第 2 行第 2 列"),
                              ("  /", "第 1 行第 3 列"), ("C\n||||\nC", "第 2 行第 1 列"),
                              ("C^", "第 1 行第 2 列"), ("C--C", "第 1 行第 3 列"),
                              ("H - C\n|   |\nH - C", "形成闭环")] {
            XCTAssertThrowsError(try make(s), s) { XCTAssertTrue($0.localizedDescription.contains(expected), $0.localizedDescription) }
        }
    }
}
