import CoreBase
import CoreGraphics
import EduLayout
import HostMac
import PDFKit
import XCTest
@testable import CoreAPI
@testable import EduCore

final class LessonTests: CoreTestCase {
    override class func setUp() {
        super.setUp()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let settings = Settings.shared
        for name in ["wsd", "styles", "page", "symbols", "recognize"] {
            let path = "mac-swift/app/Sources/EduEditor/Resources/\(name).json"
            XCTAssertTrue(settings.load(name, try! Data(contentsOf: root.appendingPathComponent(path))))
        }
        XCTAssertTrue(settings.load("lessons", try! Data(contentsOf: root.appendingPathComponent("qt/resources/lessons.json"))))
    }

    private let settings = Settings.shared
    private func titles(_ doc: Document) -> [Paragraph] { doc.paragraphs.filter { $0.kind == .questionTitle } }
    private func drawText(_ commands: [DrawCommand]) -> [String] {
        commands.compactMap { if case .text(let line, _, _) = $0 { line.text } else { nil } }
    }

    func testBuiltInTemplatesAndRoundTrip() throws {
        XCTAssertGreaterThanOrEqual(settings.lessons.count, 2)
        for lesson in settings.lessons {
            let editor = Editor(), original = editor.document
            editor.insertLesson(lesson.fragment(settings))
            let doc = editor.document
            let questions = titles(doc), scores = doc.scores()
            for i in doc.paragraphs.indices where doc.paragraphs[i].kind == .questionTitle {
                XCTAssertEqual(doc.blanks(in: i).first?.offset, doc.stemStart(of: i).offset)
            }
            XCTAssertEqual(questions.count, lesson.blocks.flatMap { $0.questions ?? [] }.reduce(0) { $0 + $1.count }, lesson.title)
            XCTAssertEqual(Set(questions.compactMap { $0.question?.id }).count, questions.count)
            if lesson.id == "gaokao-19" {
                XCTAssertEqual(questions.map { scores[$0.question!.id] }, [5, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, 5, 5, 5, 13, 15, 15, 17, 17])
                XCTAssertEqual(scores.values.reduce(0, +), 150)
                let labels = doc.numbers()
                XCTAssertEqual(questions.compactMap { labels[$0.id]?.value }, Array(1...19))
                XCTAssertTrue(doc.paragraphs.contains { $0.plainText == "单选题（每题 5 分，共 40 分）" })
                XCTAssertTrue(questions[8].plainText.hasPrefix(Document.manyMark))
            }
            if lesson.id == "new-lesson" {
                let labels = doc.numbering()
                XCTAssertEqual(questions.map { labels[$0.id] }, ["例1.", "例2.", "变式1.", "变式2."] + (1...11).map { "\($0)." })
            }
            // 每份卷的满分和说明里写的一样
            if let full = lesson.note.firstRange(of: " 分") , lesson.group == "试卷" { XCTAssertTrue(lesson.note[..<full.lowerBound].hasSuffix(String(Int(scores.values.reduce(0, +)))), lesson.title) }
            for format in [Editor.Format.wsd, .native] {
                let bytes = try editor.data(format), reopened = try Editor.open(bytes).document
                XCTAssertEqual(reopened.paragraphs.map(\.kind), doc.paragraphs.map(\.kind), "\(lesson.title) \(format)")
                XCTAssertEqual(titles(reopened).map { reopened.scores()[$0.question!.id] }, questions.map { scores[$0.question!.id] })
                XCTAssertEqual(titles(reopened).map { reopened.numbering()[$0.id] }, questions.map { doc.numbering()[$0.id] })
                XCTAssertEqual(settings.lessonFields(in: reopened).hints, settings.lessonFields(in: doc).hints)
            }
            XCTAssertTrue(editor.undo())
            XCTAssertEqual(editor.document, original)
            XCTAssertFalse(editor.undo())
        }
    }

    func testHintsAndTab() throws {
        let editor = Editor(), lesson = try XCTUnwrap(settings.lessons.first { $0.id == "new-lesson" })
        editor.insertLesson(lesson.fragment(settings))
        let doc = editor.document, heading = try XCTUnwrap(doc.paragraphs.firstIndex { $0.plainText == "学习目标" })
        let hint = try XCTUnwrap(lesson.blocks.first?.hint)
        let fields = settings.lessonFields(in: doc)
        XCTAssertEqual(fields.hints[0], lesson.heading)
        XCTAssertEqual(fields.hints[heading + 1], hint)
        XCTAssertNil(fields.hints[heading + 2])
        XCTAssertTrue(drawText(editor.draw(page: 0, aid: false, marks: false, guides: true)).contains(hint))
        XCTAssertFalse(drawText(editor.draw(page: 0, aid: false, marks: false, guides: false)).contains(hint))
        XCTAssertTrue(Commands.run("insert.tab", in: editor, extend: false))
        XCTAssertEqual(editor.text.head.paragraph, heading + 1)
        editor.type("能说明函数的定义")
        XCTAssertNil(settings.lessonFields(in: editor.document).hints[heading + 1])
        XCTAssertEqual(settings.lessonFields(in: editor.document).hints[heading + 2], hint)
        XCTAssertTrue(Commands.run("insert.tab", in: editor, extend: false))
        XCTAssertEqual(editor.text.head.paragraph, heading + 2)
        var visited = [doc.start(of: heading + 1), editor.text.head]
        while let next = editor.nextWritingBlank(after: editor.text.head) {
            XCTAssertTrue(Commands.run("insert.tab", in: editor, extend: false))
            XCTAssertEqual(editor.text.head, next)
            visited.append(next)
        }
        let expected = doc.paragraphs.indices.flatMap { i in
            fields.bodies.contains(i) ? [doc.start(of: i)] : doc.blanks(in: i).map { Caret(paragraph: i, offset: $0.offset) }
        }
        XCTAssertEqual(visited, expected)
        XCTAssertGreaterThan(visited.count, 30)
        XCTAssertEqual(editor.text.head.paragraph, editor.document.paragraphs.count - 1)
        editor.change { doc, _ in doc.paragraphs[heading].content = [.text("本课目标", .normal)] }
        XCTAssertNil(settings.lessonFields(in: editor.document).hints[heading + 2])
    }

    func testInsertAndReuseFigures() throws {
        let editor = Editor(), beforeStyle = editor.document.styles
        editor.type("前面\n后面")
        editor.select(CaretSelection(editor.document.end(of: 0)))
        let before = editor.document
        var fragment = try XCTUnwrap(settings.lessons.first).fragment(settings)
        fragment.paragraphs[0].content = [.text("已写的课题", .normal), .figure("同名图")]
        fragment.figures["同名图"] = Figure(width: 40, height: 30)
        editor.insertLesson(fragment)
        XCTAssertEqual(editor.document.paragraphs.first?.plainText, "前面")
        XCTAssertEqual(editor.document.paragraphs.last?.plainText, "后面")
        XCTAssertEqual(editor.document.styles, beforeStyle)
        let firstIDs = titles(editor.document).compactMap { $0.question?.id }
        fragment.figures["同名图"] = Figure(width: 60, height: 30)
        editor.insertLesson(fragment)
        XCTAssertEqual(editor.document.figures["同名图"]?.width, 40)
        XCTAssertEqual(editor.document.figures["同名图-2"]?.width, 60)
        XCTAssertEqual(Set(titles(editor.document).compactMap { $0.question?.id }).count, 2 * firstIDs.count)
        XCTAssertTrue(editor.undo())
        XCTAssertTrue(editor.undo())
        XCTAssertEqual(editor.document, before)
    }

    func testMarkedTextAndOutput() throws {
        let editor = Editor()
        var test = try XCTUnwrap(settings.lessons.first { $0.id == "new-lesson" })
        test.blocks[1].text = "设 $f(x)=x^2$，则 $f(2)=$＿＿＿，另一个空 {{blank:2}}。"
        test.blocks[1].blanks = [.init(answer: "$4$")]
        editor.insertLesson(test.fragment(settings))
        let p = try XCTUnwrap(editor.document.paragraphs.first { $0.plainText.hasPrefix("设") })
        XCTAssertTrue(p.content.contains(.fill(6, [.text("4", .math)])))
        XCTAssertTrue(p.content.contains(.blank(6)))
        let hint = try XCTUnwrap(test.blocks[0].hint)
        XCTAssertTrue(drawText(editor.draw(page: 0, aid: false, marks: false, guides: true)).contains(hint))
        XCTAssertFalse(drawText(editor.drawOutput(page: 0)).contains(hint))
        let word = try XCTUnwrap(Unzip(editor.data(.word)).file("word/document.xml"))
        let xml = String(decoding: word, as: UTF8.self)
        XCTAssertTrue(xml.contains("学习目标"))
        XCTAssertFalse(xml.contains(hint))
        XCTAssertFalse(xml.contains(test.heading))
        let data = NSMutableData()
        var page = CGRect(origin: .zero, size: editor.outputLayout.pageSize)
        let pdf = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &page, nil))
        pdf.beginPDFPage(nil)
        pdf.translateBy(x: 0, y: page.height)
        pdf.scaleBy(x: 1, y: -1)
        MacHost.shared.draw(editor.drawOutput(page: 0), in: pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        let words = try XCTUnwrap(PDFDocument(data: data as Data)?.string)
        XCTAssertTrue(words.contains("学习目标"), words)
        XCTAssertFalse(words.contains(hint))
        XCTAssertFalse(words.contains(test.heading))
    }
}
