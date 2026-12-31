import CoreBase
import HostMac
import XCTest
@testable import EduLayout
@testable import EduCore

final class CaretGeometryTests: CoreTestCase {
    private func document(_ texts: [(ParagraphKind, String)]) -> Document {
        Document(name: "测试", paragraphs: texts.map { Paragraph(kind: $0, content: Markup().parse($1), style: ParagraphStyle()) },
                 styles: ParagraphStyleTable(definitions: []))
    }

    private let texts: [(ParagraphKind, String)] = [
        (.body, "中文 word 与 $12.5x-3$ 混排，这一行要足够长才会自动折到下一行，所以多写一些字，看折行处的光标是不是仍然能找到，再多写一点。"),
        (.body, "$\\frac{a+1}{\\sqrt[3]{b}}+x^{2}_{i}+\\cases{x\\tab y;\\slot\\tab\\slot;z}+\\vec{AB}+\\log_{2}8$"),
        (.body, "软\\br 换行\\br"),
        (.body, ""),
        (.options, "\\opt 甲\\opt \\opt $\\frac{1}{2}$\\opt 丁\\opt 戊"),
        (.body, "甲\\tab 乙"),
    ]

    /// 方向键能走到的每个位置，屏幕上都有光标；点在光标处能回到同一位置
    func testEveryCaretHasPlaceAndRoundTrips() throws {
        let d = document(texts), layout = LayoutEngine().layout(d)
        var caret = d.start(of: 0), count = 0
        while true {
            let (page, rect) = try XCTUnwrap(layout.rect(of: caret), "没有落点：\(caret)")
            let hit = try XCTUnwrap(layout.caret(at: CGPoint(x: rect.minX, y: rect.midY), page: page))
            let back = try XCTUnwrap(layout.rect(of: hit))
            XCTAssertEqual(back.rect.minX, rect.minX, accuracy: 0.6, "\(caret) → \(hit)")
            let next = d.moved(caret, forward: true)
            if next.isSamePlace(caret) { break }
            caret = next
            count += 1
        }
        XCTAssertGreaterThan(count, 120)
    }

    /// 行尾点一下，光标留在这一行；上下键保持横向位置
    func testWrappedLineEndAndVertical() throws {
        let d = document(texts), layout = LayoutEngine().layout(d)
        let first = try XCTUnwrap(layout.firstLine(of: 0)).line
        let end = try XCTUnwrap(layout.caret(at: CGPoint(x: first.frame.maxX + 5, y: first.baseline), page: 0))
        XCTAssertTrue(end.upstream)
        XCTAssertEqual(try XCTUnwrap(layout.rect(of: end)).rect.midY, first.baseline, accuracy: 6)
        let below = try XCTUnwrap(layout.vertical(from: Caret(paragraph: 0, offset: 4), down: true, x: layout.rect(of: Caret(paragraph: 0, offset: 4))!.rect.minX))
        XCTAssertEqual(below.paragraph, 0)
        XCTAssertGreaterThan(below.offset, 20)
    }

    /// 分子按下键到分母
    func testVerticalInsideFraction() throws {
        let d = document(texts), layout = LayoutEngine().layout(d)
        let top = Caret(paragraph: 1, path: [CaretStep(offset: 0, slot: 0)], offset: 1)
        let below = try XCTUnwrap(layout.vertical(from: top, down: true, x: layout.rect(of: top)!.rect.minX))
        XCTAssertEqual(below.path.first, CaretStep(offset: 0, slot: 1))
    }

    /// 长文档每敲一个字都要重排，不能卡手
    func testLayoutSpeed() {
        var d = document((0..<60).flatMap { _ in texts })
        let engine = LayoutEngine()
        _ = engine.layout(d)
        let start = Date()
        for _ in 0..<5 {
            d.insert([.text("字", .normal)], at: d.end(of: 100))
            _ = engine.layout(d)
        }
        let changed = engine.layout(d)
        XCTAssertEqual(changed.rect(of: d.end(of: 100))?.rect, LayoutEngine().layout(d).rect(of: d.end(of: 100))?.rect, "缓存结果要和重新排版一致")
        print("排版 \(d.paragraphs.count) 段、\(engine.layout(d).pages.count) 页，每次 \(Int(Date().timeIntervalSince(start) / 5 * 1000)) 毫秒")
    }
}
