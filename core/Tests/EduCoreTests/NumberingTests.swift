import CoreBase
import HostMac
import XCTest
@testable import EduCore

/// 编号的计数，规则照 EE 的程序
final class NumberingTests: CoreTestCase {
    private func p(_ kind: ParagraphKind, _ level: Int = 0, _ item: ItemKind = .number, _ category: QuestionClass? = nil, _ change: (inout Paragraph) -> Void = { _ in }) -> Paragraph {
        var p = Paragraph(kind: kind, content: [], style: ParagraphStyle())
        (p.level, p.item, p.style.numberFormat.suffix) = (level, item, "")
        if let category { p.question = QuestionRef(category: category) }
        change(&p)
        return p
    }
    private func numbers(_ list: [Paragraph]) -> [String] {
        let d = Document(name: "", paragraphs: list, styles: ParagraphStyleTable()), n = d.numbering()
        return d.paragraphs.map { n[$0.id] ?? "" }
    }

    func testAutomaticRestartsAfterHigherLevel() {
        // 二级被一级打断重数；没有编号的同级段落不打断，更高级的打断
        XCTAssertEqual(numbers([p(.body), p(.body, 1), p(.body, 1), p(.body), p(.body, 1)]), ["1", "1", "2", "2", "1"])
        XCTAssertEqual(numbers([p(.body), p(.body, 0, .none), p(.body)]), ["1", "", "2"])
        XCTAssertEqual(numbers([p(.body, 1), p(.body, 0, .none), p(.body, 1)]), ["1", "", "1"])
        XCTAssertEqual(numbers([p(.heading1), p(.heading2), p(.heading2), p(.heading1), p(.heading2)]), ["1", "1", "2", "2", "1"])
        // 表格自己从 1 数，不影响外面
        XCTAssertEqual(numbers([p(.body), p(.body, 0, .none) { q in
            var t = Table(rows: 1, columns: 2, width: 100, style: ParagraphStyle())
            for i in t.cells.indices { t.cells[i].paragraphs = [self.p(.body)] }
            q.content = [.table(t)]
        }, p(.body)]), ["1", "", "2"])
        // 接着数、指定起号
        XCTAssertEqual(numbers([p(.body, 1), p(.body, 0, .none), p(.body, 1) { $0.style.numberFormat.continues = true }]), ["1", "", "2"])
        XCTAssertEqual(numbers([p(.body), p(.body) { $0.startNumber = 7 }, p(.body)]), ["1", "7", "8"])
    }

    func testQuestions() {
        // 三类各数各的；题号默认越过标题接着数，设成自动就从 1 重数
        XCTAssertEqual(numbers([p(.questionTitle, 0, .number, .one), p(.questionTitle, 0, .number, .two), p(.questionTitle, 0, .number, .one), p(.heading1), p(.questionTitle, 0, .number, .one)]), ["1", "1", "2", "1", "3"])
        let own: (inout Paragraph) -> Void = { $0.style.numberFormat.continues = false }
        XCTAssertEqual(numbers([p(.questionTitle, 0, .number, .one, own), p(.questionTitle, 0, .number, .one, own), p(.heading3, 0, .none), p(.questionTitle, 0, .number, .one, own)]), ["1", "2", "", "1"])
        // 二类试题之间隔着一类试题，也算打断
        XCTAssertEqual(numbers([p(.questionTitle, 0, .number, .two, own), p(.questionTitle, 0, .number, .one, own), p(.questionTitle, 0, .number, .two, own)]), ["1", "1", "1"])
        // 小问每题重数
        XCTAssertEqual(numbers([p(.questionTitle, 0, .number, .one), p(.stem, 0, .number, .one), p(.stem, 0, .number, .one), p(.questionTitle, 0, .number, .one), p(.stem, 0, .number, .one)]), ["1", "1", "2", "2", "1"])
    }

    func testMultiLevel() {
        func m(_ kind: ParagraphKind, _ level: Int = 0, _ role: NumberFormat.Role = .middle, _ depth: Int = 0, _ category: QuestionClass? = nil) -> Paragraph {
            p(kind, level, .multiNumber, category) { ($0.style.numberFormat.role, $0.style.numberFormat.depth, $0.style.numberFormat.continues) = (role, depth, category == nil ? nil : false) }
        }
        XCTAssertEqual(numbers([m(.body), m(.body, 1), m(.body, 1), m(.body, 2), m(.body), m(.body, 1)]), ["1", "1.1", "1.2", "1.2.1", "2", "2.1"])
        // 章、节：章只显示自己这一级，节显示两级
        XCTAssertEqual(numbers([m(.heading1, 0, .middle, 1), m(.heading2, 0, .middle, 2), m(.heading2, 0, .middle, 2), m(.heading1, 0, .middle, 1), m(.heading2, 0, .middle, 2)]), ["1", "1.1", "1.2", "2", "2.1"])
        // 例题和变式：变式带例题的号，例题越过标题 3 接着数
        XCTAssertEqual(numbers([m(.heading2), m(.questionTitle, 0, .first, 1, .two), m(.questionTitle, 0, .middle, 0, .three), m(.questionTitle, 0, .middle, 0, .three), p(.heading3, 0, .none), m(.questionTitle, 0, .first, 1, .two), m(.questionTitle, 0, .middle, 0, .three)]),
                       ["1", "1", "1.1", "1.2", "", "2", "2.1"])
        // 最末级不影响下面的级
        XCTAssertEqual(numbers([m(.body), m(.body, 1, .last), m(.body, 2)]), ["1", "1.1", "1.1"])
        // 数字的写法各级相同，前后缀只加一次
        var t = [m(.body), m(.body, 1)]
        t[1].style.numberFormat.numerals = .chinese
        (t[1].style.numberFormat.prefix, t[1].style.numberFormat.suffix) = ("第", "节")
        XCTAssertEqual(numbers(t), ["1", "第一.一节"])
    }

    func testOldFilesAndNewFields() throws {
        let old = try JSONDecoder().decode(NumberFormat.self, from: Data(#"{"numerals":"roman","prefix":"","suffix":"、"}"#.utf8))
        XCTAssertEqual(old, NumberFormat(numerals: .roman, suffix: "、"))
        var d = Document(name: "", paragraphs: [p(.body), p(.body, 1)], styles: ParagraphStyleTable())
        d.setItem(.multiNumber, in: 0...1)
        XCTAssertEqual(d.paragraphs.map { d.numbering()[$0.id] }, ["1", "1.1"])
    }
}
