import CoreBase
import Foundation
import HostMac
import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 改动以后沿用没变的段落，排出来必须和从头排的一样
final class CacheTests: CoreTestCase {
    private struct Random: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) } }

    /// 新的引擎，不带以前的缓存
    private func fresh() -> LayoutEngine {
        let old = Settings.shared.engine
        var out = LayoutEngine()
        (out.markup, out.figures, out.mathFamilies, out.pictureFonts) = (old.markup, old.figures, old.mathFamilies, old.pictureFonts)
        return out
    }

    private var pictures: [Data: CoreBase.Picture] = [:]
    /// 图片每次读都有新的编号，按内容换成同一个再比
    private func bytes(_ layout: DocumentLayout) -> [[UInt8]] {
        layout.pages.indices.map { n in
            let canvas = Canvas()
            Renderer(options: RenderOptions()).draw(page: n, of: layout, in: canvas)
            let drawing = Drawing(canvas.finish().map {
                guard case .image(let p, let r, let t, let s, let o) = $0 else { return $0 }
                let known = pictures[p.data] ?? p
                pictures[p.data] = known
                return .image(known, r, t, smooth: s, opacity: o)
            })
            return withExtendedLifetime(drawing) { Array(drawing.bytes) }
        }
    }

    private func check(_ document: Document, edits: Int, _ name: String) {
        var random = Random(state: 7)
        let editor = Editor(document)
        for n in 0..<edits {
            let paragraph = Int.random(in: 0..<editor.document.paragraphs.count, using: &random)
            let count = editor.document.paragraphs[paragraph].content.count
            let caret = Caret(paragraph: paragraph, offset: Int.random(in: 0...max(count, 1), using: &random))
            editor.select(CaretSelection(editor.document.clamped(caret)))
            switch Int.random(in: 0..<10, using: &random) {
            case 0: _ = Commands.run("insert.newline", in: editor, extend: false)
            case 1: _ = Commands.run("delete.backward", in: editor, extend: false)
            case 2: _ = Commands.run("edit.undo", in: editor, extend: false)
            default: editor.type("字")
            }
            guard bytes(editor.layout) == bytes(fresh().layout(editor.document, editing: true)) else { return XCTFail("\(name) 第 \(n + 1) 次改动后和从头排的不同") }
        }
    }

    func testSmallDocument() {
        func t(_ s: String) -> Inline { .text(s, .normal) }
        var document = Document(name: "自造", styles: ParagraphStyleTable())
        document.paragraphs = []
        for (n, side) in [TextAlign.right, .left, .right].enumerated() {
            var f = Figure(width: 90, height: 150, shapes: [.init(kind: .rect, points: [[0, 0], [90, 150]])])
            (f.offset, f.side, f.wraps) = ([side == .left ? 0 : -90, 0], side, true)
            document.figures["图\(n)"] = f
            document.paragraphs.append(Paragraph(kind: .body, content: [.figure("图\(n)"), t(String(repeating: "绕着图排的文字", count: 20))], style: ParagraphStyle()))
            for k in 0..<6 { document.paragraphs.append(Paragraph(kind: .body, content: [t(String(repeating: "后面的段落", count: k * 5 + 1))], style: ParagraphStyle())) }
        }
        check(document, edits: 60, "自造")
    }

    /// 平时跳过。EDU_ROOT 是工程目录，EDU_PART 是“第几份/共几份”，把 对齐/清单.json 里的文档都这样改一遍
    func testListedDocuments() throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["EDU_ROOT"], let part = env["EDU_PART"]?.split(separator: "/").compactMap({ Int($0) }), part.count == 2 else { throw XCTSkip("没给 EDU_ROOT") }
        func read(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: root + "/" + path)) }
        for name in ["wsd", "symbols", "figures", "fonts", "page", "styles", "theme", "word"] { XCTAssertTrue(Settings.shared.load(name, try read("mac-swift/app/Sources/EduEditor/Resources/\(name).json")), name) }
        struct Item: Decodable { var 名: String, 输入: String }
        for (n, item) in try JSONDecoder().decode([Item].self, from: read("对齐/清单.json")).enumerated() where n % part[1] == part[0] {
            let document = try Document.wsd(read(item.输入), name: "", map: Settings.shared.map)
            check(document, edits: Int(env["EDU_EDITS"] ?? "") ?? 6, item.名)
        }
    }
}
