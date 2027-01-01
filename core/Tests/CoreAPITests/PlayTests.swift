import XCTest
@testable import CoreAPI
@testable import EduCore
@testable import EduLayout

/// 播放：默认动画、分步、换页效果和存取
final class PlayTests: CoreTestCase {
    private var editor: Editor!
    private let markup = { Settings.shared.engine.markup }
    override func setUpWithError() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..")
        for name in ["symbols", "fonts", "page", "theme", "input", "styles", "wsd", "word", "drawing"] { XCTAssertTrue(Settings.shared.load(name, try Data(contentsOf: root.appendingPathComponent("mac-swift/app/Sources/EduEditor/Resources/\(name).json")))) }
        XCTAssertTrue(Settings.shared.load("play", try Data(contentsOf: root.appendingPathComponent("qt/resources/play.json"))))
        editor = Editor()
        editor.edit { d, _ in
            var q = Paragraph(kind: .questionTitle, content: [.text("题目", .normal), .fill(4, [.text("甲", .normal)]), .choice("B")], style: ParagraphStyle())
            q.question = QuestionRef(category: .one)
            var a = Paragraph(kind: .answer, content: [.text("答案一", .normal)], style: ParagraphStyle()), b = a, c = a
            (a.question, b.question, c.question) = (q.question, q.question, q.question)
            (b.id, c.id) = (UUID(), UUID())
            (b.content, c.kind, c.content) = ([.text("答案二", .normal)], .analysis, [.text("解析", .normal)])
            d.paragraphs = [Paragraph(kind: .body, content: [.text("正文", .normal)], style: ParagraphStyle()), q, a, b, c]
            return CaretSelection(Caret(paragraph: 0))
        }
    }
    private func plan(_ page: Int = 0) throws -> PlayPlan { try XCTUnwrap(editor.playPlan(page)) }

    func testFactory() throws {
        let steps = try plan().steps
        XCTAssertEqual(steps.map(\.paragraph), [2, 3, 4, 1, 1], "正文默认不动，答案、解析一段一段来，填空和选择的答案点中才出现，排在最后")
        XCTAssertEqual(steps.map(\.motion.trigger), [.click, .click, .click, .hit, .hit])
        XCTAssertEqual(steps.map(\.parent), [-1, -1, -1, -1, -1])
        XCTAssertEqual(Set(Settings.shared.play.effects.map(\.id)).count, Settings.shared.play.effects.count)
        XCTAssertTrue(Settings.shared.play.rules.allSatisfy { Settings.shared.play.effect($0.motion.effect) != nil })
        // 学生卷里答案本来就没有，也就没有这几步
        editor.edit { d, s in d.edition = .student; return s }
        XCTAssertEqual(try plan().steps.count, 0)
    }

    func testLayersMakeWholePage() throws {
        for tweak in [{ (_: inout Playback) in }, { $0.rules = $0.rules.map { var r = $0; r.isOn = true; return r } }, { $0.isOn = false }] as [(inout Playback) -> Void] {
            editor.edit { d, s in var p = Playback(); tweak(&p); d.playback = p; return s }
            let plan = try plan()
            // 每一步都画得出东西；各步加起来不多不少正好是一整页
            let parts = (-1..<plan.steps.count).map { editor.drawPlay(page: 0, step: $0).count }
            XCTAssertTrue(parts.allSatisfy { $0 > 0 }, "\(parts)")
            XCTAssertEqual(parts.reduce(0, +), editor.drawOutput(page: 0).count)
            XCTAssertTrue(plan.steps.allSatisfy { !$0.frame.isEmpty && !$0.hits.isEmpty })
        }
        XCTAssertEqual(try plan().steps.count, 0, "关掉后一开始就都在")
    }

    func testNested() throws {
        editor.edit { d, s in d.playback = Playback(); d.playback!.rules[0].isOn = true; d.playback!.rules.append(PlayRule(kind: .questionTitle, motion: Motion("fade"))); return s }
        let steps = try plan().steps
        XCTAssertEqual(steps.map(\.parent), [-1, -1, -1, -1, -1, 1, 1], "填空的答案在题目里面，题目没出来时它也不出来")
    }

    func testOwnAndJoined() throws {
        editor.edit { d, s in
            d.playback = Playback()
            d.playback!.rules[1].joins = true
            d.paragraphs[0].play = PlayRule(motion: Motion("fade"))
            d.paragraphs[4].play = PlayRule(isOn: false, motion: Motion("fade"))
            return s
        }
        XCTAssertEqual(try plan().steps.map(\.paragraph), [0, 2, 1, 1], "两段答案一起，解析设成不要动画")
        editor.edit { d, s in
            d.paragraphs = [d.paragraphs[0]]
            d.paragraphs[0].content = [.text("第一行", .normal), .softBreak, .text("第二行", .normal)]
            return s
        }
        XCTAssertEqual(try plan().steps.count, 1)
        editor.edit { d, s in d.paragraphs[0].play!.byLine = true; return s }
        XCTAssertEqual(try plan().steps.count, 2)
    }

    func testTableAndFigure() throws {
        editor.edit { d, s in
            var table = Table(rows: 2, columns: 2, width: 50, height: 20, style: ParagraphStyle())
            for n in table.cells.indices { table.cells[n].paragraphs[0].content = [.text("格", .normal), .fill(2, [.text("乙", .normal)])] }
            var f = Figure(width: 40, height: 30); f.shapes = [.init(kind: .rect, points: [[2, 2], [30, 20]])]
            var g = f; g.offset = [100, 0]
            d.figures = ["行内": f, "浮动": g]
            d.paragraphs = [Paragraph(kind: .body, content: [.table(table)], style: ParagraphStyle()), Paragraph(kind: .answer, content: [.text("见图", .normal), .figure("行内"), .figure("浮动")], style: ParagraphStyle())]
            d.playback = Playback()
            for n in d.playback!.rules.indices { d.playback!.rules[n].isOn = d.playback!.rules[n].kind != .body }
            return s
        }
        let plan = try plan()
        XCTAssertEqual(plan.steps.filter { $0.paragraph == 0 }.map(\.parent), [-1, 0, 0, 0, 0], "整张表一步，格里的填空在它里面")
        XCTAssertEqual(plan.steps.filter { $0.paragraph == 1 }.map(\.parent), [-1, 1, 1], "图跟着它那一段")
        // 没有单独设图时，浮动的图和那段答案一起出现
        editor.edit { d, s in d.playback!.rules.removeAll { $0.piece != nil }; return s }
        let less = try self.plan()
        XCTAssertEqual(less.steps.count, 1)
        XCTAssertTrue(less.figures.joined().allSatisfy { $0 == 0 })
    }

    /// 点中才出现的后面接着自动出现的：自动的跟着它前面那一段，不跟着点中的
    func testHitsLast() throws {
        editor.edit { d, s in
            d.playback = Playback()
            d.playback!.rules = [PlayRule(kind: .questionTitle, motion: Motion("fade")), PlayRule(kind: .answer, motion: Motion("fade", trigger: .after)),
                                 PlayRule(piece: .fill, motion: Motion("fade", trigger: .hit)), PlayRule(piece: .choice, motion: Motion("fade", trigger: .with))]
            // 文字框点中才出现，里面的填空和它同时
            d.paragraphs[0].content = [.boxed([[.fill(2, [.text("丙", .normal)])]])]
            d.playback!.rules.append(PlayRule(piece: .box, motion: Motion("fade", trigger: .hit)))
            return s
        }
        let steps = try plan().steps
        XCTAssertEqual(steps.map(\.motion.trigger), [.click, .with, .after, .after, .hit, .hit, .hit])
        XCTAssertEqual(steps.map(\.paragraph), [1, 1, 2, 3, 0, 0, 1])
        XCTAssertEqual(steps.map(\.parent), [-1, 0, -1, -1, -1, 4, 0])
        XCTAssertEqual((-1..<steps.count).map { editor.drawPlay(page: 0, step: $0).count }.reduce(0, +), editor.drawOutput(page: 0).count)
    }

    func testMedia() throws {
        XCTAssertFalse(editor.insertMedia("{}"))
        XCTAssertFalse(editor.insertMedia("不是"))
        XCTAssertTrue(editor.insertMedia(#"{"file":"/tmp/课/声音 1.mp3","isVideo":false}"#))
        XCTAssertTrue(editor.insertMedia(#"{"file":"C:\\课\\片.mp4","isVideo":true,"width":8000,"height":4500}"#))
        let name = try XCTUnwrap(editor.mediaFigure)
        XCTAssertEqual(editor.document.figures.values.compactMap(\.media).count, 2)
        XCTAssertTrue(Commands.run("play.media", in: editor, extend: false))
        XCTAssertTrue(try XCTUnwrap(editor.form("sheet")).perform("播放/翻到这一页自己开始", "1"))
        XCTAssertEqual(editor.document.figures[name]?.media?.startsItself, true)
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("play 0"))) as? [String: Any]), media = try XCTUnwrap(page["media"] as? [[String: Any]])
        XCTAssertEqual(Set(media.compactMap { $0["file"] as? String }), ["/tmp/课/声音 1.mp3", "C:\\课\\片.mp4"])
        XCTAssertEqual(media.map { $0["step"] as? Int }, [-1, -1])
        let wide = try XCTUnwrap(media.first { $0["isVideo"] as? Bool == true }?["box"] as? [Double])
        XCTAssertLessThanOrEqual(wide[2], editor.columnRoom + 0.1)
        XCTAssertEqual(wide[3] / wide[2], 4500 / 8000, accuracy: 0.001)
        let back = try DocumentFile.read(DocumentFile(editor.document, markup: markup()).data(markup: markup()), markup: markup())
        XCTAssertEqual(back.figures.mapValues(\.media), editor.document.figures.mapValues(\.media))
        // 图跟着答案一起藏着时，影音也等答案出来
        editor.edit { d, s in d.paragraphs[0].kind = .answer; return s }
        let later = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("play 0"))) as? [String: Any])
        XCTAssertEqual((later["media"] as? [[String: Any]])?.map { $0["step"] as? Int }, [0, 0])
    }

    func testForms() throws {
        XCTAssertTrue(Commands.run("anim.default", in: editor, extend: false))
        func form() throws -> Form { try XCTUnwrap(editor.form("sheet")) }
        XCTAssertTrue(try form().perform("哪些内容/正文", "1"))
        XCTAssertEqual(editor.document.playback?.rules[0].isOn, true)
        XCTAssertTrue(try form().perform("怎么出现/效果", "0"))
        XCTAssertEqual(editor.document.playback?.rules[0].motion.effect, Settings.shared.play.effects[0].id)
        XCTAssertTrue(try form().perform("怎么出现/用时", "2"))
        XCTAssertTrue(try form().perform("这一条/再加一条同样的", ""))
        XCTAssertTrue(try form().perform("用在哪些段落/级别", "2"))
        XCTAssertEqual(editor.document.playback?.rules[1].level, 1)
        XCTAssertTrue(try form().perform("这一条/删除", ""))
        XCTAssertTrue(try form().perform("底部/恢复出厂", ""))
        XCTAssertNil(editor.document.playback)
        // 删到一条不剩也不能出错
        while let n = (editor.document.playback ?? Playback()).rules.indices.last { XCTAssertTrue(try form().perform("这一条/删除", "")); XCTAssertLessThan(editor.document.playback!.rules.count, n + 1) }
        XCTAssertNotNil(try form().data)

        XCTAssertTrue(Commands.run("anim.paragraph", in: editor, extend: false))
        XCTAssertTrue(try form().perform("光标所在的一段/动画", "1"))
        XCTAssertTrue(try form().perform("怎么出现/什么时候", "2"))
        XCTAssertEqual(editor.document.paragraphs[0].play?.isOn, true)
        XCTAssertTrue(try form().perform("光标所在的一段/动画", "0"))
        XCTAssertNil(editor.document.paragraphs[0].play)

        XCTAssertTrue(Commands.run("anim.transition", in: editor, extend: false))
        XCTAssertTrue(try form().perform("换到一页时/效果", "3"))
        XCTAssertTrue(try form().perform("自动翻页/放完自动翻到下一页", "1"))
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(editor.query("play 0"))) as? [String: Any]), turn = try XCTUnwrap(page["turn"] as? [String: Any])
        XCTAssertEqual(turn["effect"] as? String, Settings.shared.play.turns[3].id)
        XCTAssertEqual(turn["wait"] as? Double, 1)
        XCTAssertNil(editor.query("play 9")); XCTAssertNil(editor.query("play -1")); XCTAssertNil(editor.query("play x"))
        XCTAssertEqual(editor.drawPlay(page: 5, step: 0).count, 0)
    }

    func testFile() throws {
        editor.edit { d, s in
            d.playback = Playback()
            d.playback!.rules[0] = PlayRule(kind: .stem, category: .two, level: 1, motion: Motion("fade", trigger: .after, length: 1.25))
            d.playback!.turn = PageTurn(); d.playback!.turn!.effect = "fade"; d.playback!.turn!.wait = 3
            d.paragraphs[2].play = PlayRule(isOn: false, motion: Motion("fly", option: 3))
            // 同时有自己的样式、写不成标记的内容
            d.paragraphs[2].style.color = "#FF0000"
            d.paragraphs[2].content = [.styled("红", .normal, { var f = TextFormat(); f.color = "#00FF00"; return f }())]
            d.changeSection(at: 0) { $0.turn = PageTurn(); $0.turn!.length = 2 }
            return s
        }
        let data = try DocumentFile(editor.document, markup: markup()).data(markup: markup()), back = try DocumentFile.read(data, markup: markup())
        XCTAssertEqual(back.playback, editor.document.playback)
        XCTAssertEqual(back.paragraphs.map(\.play), editor.document.paragraphs.map(\.play))
        XCTAssertEqual(back.paragraphs.map(\.content), editor.document.paragraphs.map(\.content))
        XCTAssertEqual(back.section(at: 0)?.turn, editor.document.section(at: 0)?.turn)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\n  播放 {"))
    }

    /// .wsd 里的默认动画和换页效果：写出、再读，没改过的条目一个字节都不动
    func testWsd() throws {
        let map = Settings.shared.map
        func reopened(_ d: Document) throws -> Document { try Document.wsd(d.wsdData(map: map), name: "", map: map) }
        // 没设过的新文档按出厂的几条写
        let plain = try reopened(editor.document), play = try XCTUnwrap(plain.playback)
        XCTAssertTrue(play.isOn)
        let answer = try XCTUnwrap(play.rules.first { $0.kind == .answer })
        XCTAssertNil(answer.category, "三类题一样的合成一条")
        XCTAssertEqual(answer.motion.effect, "fly"); XCTAssertEqual(answer.motion.option, 1); XCTAssertEqual(answer.motion.trigger, .click)
        XCTAssertEqual(play.rules.first { $0.kind == .body }?.isOn, false)
        XCTAssertEqual(play.rules.filter { $0.piece != nil }.map(\.piece), [.fill, .box, .figure, .table, .choice])
        XCTAssertNil(play.turn)
        // 每种效果、方向、触发、快慢、级别都回得来
        var d = plain
        d.playback!.rules = try Settings.shared.play.effects.enumerated().map { n, e in
            var rule = PlayRule(kind: try XCTUnwrap(ParagraphKind.allCases.dropFirst(n % 8).first), level: n / 8, isOn: n % 2 == 0, motion: Motion(e.id, option: (e.options?.count ?? 1) - 1, trigger: Motion.Trigger.allCases[n % 4], length: Double(n + 1) / 25))
            rule.motion.delay = Double(n) / 25
            if n % 3 == 0 { rule.motion.easesIn = true } else { rule.motion.easesOut = true }
            if n % 5 == 0 { rule.joins = true }
            return rule
        }
        let back = try reopened(d)
        XCTAssertEqual(back.playback?.rules, d.playback!.rules)
        // 整份文档一个换页效果；关掉动画
        d = back
        d.playback!.isOn = false
        d.playback!.turn = PageTurn(); d.playback!.turn!.effect = Settings.shared.play.turns.last!.id; d.playback!.turn!.wait = 1.5; d.playback!.turn!.length = 0.6
        let turned = try reopened(d)
        XCTAssertEqual(turned.playback, d.playback)
        // 去掉换页效果，改一处文字
        d = turned
        d.playback!.turn = nil
        d.paragraphs[0].content = [.text("改过", .normal)]
        XCTAssertEqual(try reopened(d).playback, d.playback)
        // 一段自己的动画、视频在哪里，记在小标记里；改了、去掉了都跟着变
        d = plain
        d.paragraphs[0].play = PlayRule(motion: Motion("rise", trigger: .after, length: 0.8))
        d.paragraphs[2].play = PlayRule(isOn: false, motion: Motion("fly"))
        var film = Figure(width: 80, height: 45)
        film.shapes = [.init(kind: .rect, points: [[0, 0], [80, 45]], width: 0, fill: "#30343C")]
        film.media = .init(file: "课/引入.mp4", isVideo: true); film.media!.loops = true
        d.figures["片"] = film
        d.paragraphs[0].content.append(.figure("片"))
        let marked = try reopened(d), shown = try XCTUnwrap(marked.figures.values.first { $0.media != nil })
        XCTAssertEqual(marked.paragraphs.map(\.play), d.paragraphs.map(\.play))
        XCTAssertEqual(shown.media, film.media); XCTAssertNil(shown.pictures)
        XCTAssertEqual(marked.paragraphs.map(\.plainText), d.paragraphs.map(\.plainText))
        d = marked
        d.paragraphs[0].play = nil
        d.paragraphs[2].play!.isOn = true
        XCTAssertEqual(try reopened(d).paragraphs.map(\.play), d.paragraphs.map(\.play))
        XCTAssertEqual(try reopened(d).figures.values.compactMap(\.media), [film.media!])
        // 打开的 .wsd 里改怎么放，照样存得下
        editor = Editor(marked)
        XCTAssertTrue(Commands.run("play.media", in: editor, extend: false))
        XCTAssertTrue(try XCTUnwrap(editor.form("sheet")).perform("播放/翻到这一页自己开始", "1"))
        XCTAssertEqual(try reopened(editor.document).figures.values.compactMap(\.media).filter { $0.startsItself == true }.count, 1)
        // 一条都不留也存得下
        d.playback!.rules = []
        XCTAssertNoThrow(try reopened(d))
        // 两节各用各的
        d = plain
        d.breakSection(at: 2)
        d.changeSection(at: 2) { $0.turn = PageTurn(); $0.turn!.effect = "news" }
        let two = try reopened(d)
        XCTAssertNil(two.playback?.turn); XCTAssertNil(two.section(at: 0)?.turn)
        XCTAssertEqual(two.section(at: 2)?.turn?.effect, "news")
    }
}
