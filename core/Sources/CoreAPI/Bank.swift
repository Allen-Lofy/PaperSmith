import CoreBase
import EduCore
import EduLayout

// 题库的题目和试卷怎么排出来。题目是什么样由 bank/ 管，这里只管排版和改题

extension Settings {
    var bankKit: BankKit {
        var kit = BankKit(markup: engine.markup, styles: styles, rules: recognize, page: page ?? PageSetup())
        kit.mathLook = startMath
        kit.pixels = { data in Host.services.pixels(of: data).map { [Double($0.width), Double($0.height)] } }
        return kit
    }
}

extension Editor {
    /// 打开题库的一份卷或一道题。以后和题库没有关系，是普通文档
    static func open(paper: Data) throws -> Editor {
        let paper = try JSONDecoder().decode(BankPaper.self, from: paper), (document, paths) = Settings.shared.bankKit.document(paper), editor = Editor(document)
        if paper.isEditing == true { editor.bankPaths = paths; editor.bankBody = paper.sections.first?.questions.first?.body; editor.bankPictures = document.figures }
        return editor
    }

    /// 改题时每一项现在的内容，新插进来的图，和挪动、改画过的图
    var bankChanges: Data? {
        struct Out: Encodable { var changes: [BankKit.Change], figures: [String], pictures: [String: Data] }
        guard let paths = bankPaths, let body = bankBody else { return nil }
        var document = document
        // 正文里还在的图。带 # 的是题目“配图”一栏里的
        var names: [String] = []
        for p in document.paragraphs { if let f = p.figure { names.append(f) }; for case .figure(let name) in p.content { names.append(name) } }
        let redrawn = Set(names.filter { bankPictures[$0] != document.figures[$0] })
        BankKit.beside(&document, where: redrawn.contains)
        let kit = Settings.shared.bankKit, changes = kit.changes(in: document, paths, body, redrawn: redrawn)
        var pictures: [String: Data] = [:]
        for name in redrawn { pictures[name] = kit.asset(name, in: document) }
        return json(Out(changes: changes, figures: names.filter { $0.contains("#") && !redrawn.contains($0) }.map { String($0.prefix { $0 != "#" }) }, pictures: pictures))
    }

    /// 文档里标好的试题，收进题库用。选着几道时只要这几道
    var harvest: Data? {
        let chosen = text.isEmpty ? nil : selection
        return json(Settings.shared.bankKit.collect(document, in: chosen))
    }
}

extension Editor {
    /// 第几段到第几段是一道题，按次序
    private static func questions(of document: Document) -> [Range<Int>] {
        var out: [Range<Int>] = [], last: UUID?
        for (i, p) in document.paragraphs.enumerated() {
            if let id = p.question?.id { if id == last { out[out.count - 1] = out[out.count - 1].lowerBound..<(i + 1) } else { out.append(i..<(i + 1)) } }
            last = p.question?.id
        }
        return out
    }

    /// 各道题的题号，不编号的不算
    private static func numbers(of document: Document) -> [(place: Int, value: Int)] {
        let numbers = document.numbers()
        return document.paragraphs.enumerated().compactMap { i, p in p.kind == .questionTitle && p.question != nil ? numbers[p.id]?.value.map { (i, $0) } : nil }
    }
    /// 改动题目。原来题号从 1 连着排到底的，改完照样连着排；每个大题重新数的不动
    /// 卷面上写着分值的，题数、总分也跟着改；新放进一个大题的，这个大题每题一样多分时也给这么多（自定规则）。
    /// swaps 是换上去的题原来是哪一道，分值照旧
    private func arrange(_ change: @escaping (inout Document, CaretSelection) -> (CaretSelection, swaps: [UUID: UUID])) {
        edit { document, selection in
            let old = document, isRunning = Self.numbers(of: document).enumerated().allSatisfy { $0.offset + 1 == $0.element.value }
            let (caret, swaps) = change(&document, selection)
            var scores = old.scores()
            for (new, from) in swaps { scores[new] = scores[from] }
            document.fill(&scores)
            let place = document.paragraphs.indices.contains(caret.head.paragraph) ? document.paragraphs[caret.head.paragraph].id : nil
            document.write(scores: scores, since: old)
            // 前面加了字，光标停在段末
            let after = place.flatMap { id in document.paragraphs.firstIndex { $0.id == id } }.map { CaretSelection(caret.head.offset == 0 ? document.start(of: $0) : document.end(of: $0)) } ?? caret
            guard isRunning else { return after }
            for (i, _) in Self.numbers(of: document) { document.paragraphs[i].startNumber = nil }
            // 三类试题各数各的，接不上的地方写明从几开始
            var k = 0
            while let wrong = Self.numbers(of: document).enumerated().dropFirst(k).first(where: { $0.offset + 1 != $0.element.value }) {
                document.paragraphs[wrong.element.place].startNumber = wrong.offset + 1
                k = wrong.offset + 1
            }
            return after
        }
    }

    /// 把题库的几道题放进来，题号接着排，样式照这份文档的。json 是 Bank::sheet 给的一份卷。
    /// 光标在一道题里时放在那道题后面；在卷子的大标题、副标题上时放到最后；别处放在这一段后面，空白的一段就用它
    func insert(questions json: String) -> Bool {
        guard !isDrawing, let fragment = fragment(questions: json) else { return false }
        insert(fragment)
        return true
    }
    func insert(_ fragment: Document.Fragment) {
        arrange { document, selection in
            var i = selection.range.end.paragraph
            if [.bigTitle, .subtitle].contains(document.paragraphs[i].kind) { i = document.paragraphs.count - 1 }
            // 光标在一道还没写的空题里，就用它的位置
            if let empty = document.questionRange(at: i), Self.isUntouched(empty, in: document) {
                document.paragraphs.replaceSubrange(empty, with: [Paragraph(kind: .body, content: [], style: document.styles.resolve(StyleFeature(kind: .body)))])
                i = empty.lowerBound
            }
            if let own = document.paragraphs[i].question?.id { while i + 1 < document.paragraphs.count, document.paragraphs[i + 1].question?.id == own { i += 1 } }
            if document.paragraphs[i].question != nil || !document.paragraphs[i].content.isEmpty {
                i += 1
                document.paragraphs.insert(Paragraph(kind: .body, content: [], style: document.styles.resolve(StyleFeature(kind: .body))), at: i)
            }
            return (CaretSelection(document.paste(document.adopt(fragment), at: document.start(of: i), keepingStyle: false, asParagraphs: true)), [:])
        }
    }
    private func fragment(questions json: String) -> Document.Fragment? {
        (try? JSONDecoder().decode(BankPaper.self, from: Data(json.utf8))).flatMap(Self.fragment)
    }
    private static func fragment(_ paper: BankPaper) -> Document.Fragment? {
        let made = Settings.shared.bankKit.document(paper).0, last = made.paragraphs.count - 1
        guard let first = questions(of: made).first?.lowerBound else { return nil }
        var fragment = made.fragment(CaretRange(made.start(of: first), made.end(of: last)))
        for i in fragment.paragraphs.indices { fragment.paragraphs[i].startNumber = nil }
        return fragment
    }

    /// 空的一题，或者刚插进来还没动过的模板
    private static func isUntouched(_ range: ClosedRange<Int>, in document: Document) -> Bool {
        if document.isEmptyQuestion(range) { return true }
        let text = document.paragraphs[range].map(\.plainText)
        return Settings.shared.starts.contains { fresh($0)?.paragraphs.map(\.plainText) == text }
    }
    /// 一道空白题，选项、小问、答案、解析的位置都留好
    static func fresh(_ start: Settings.Start) -> Document.Fragment? {
        guard var out = fragment(BankPaper(sections: [.init(questions: [.init(body: start.body, number: 1)])], isEditing: true)) else { return nil }
        for i in out.paragraphs.indices { out.paragraphs[i].optionColumns = nil }
        let more = (start.lines ?? []).map { line in
            var p = Paragraph(kind: .stem, content: [.text(line, .normal)], style: ParagraphStyle())
            p.question = out.paragraphs[0].question
            p.style = Settings.shared.bankKit.styles.resolve(p.feature)
            return p
        }
        out.paragraphs.insert(contentsOf: more, at: 1)
        return out
    }
    /// 插入一道空白题，光标停在打题干的地方。Tab 依次跳到下一处
    func begin(_ start: Settings.Start) {
        guard !isDrawing, let fragment = Self.fresh(start) else { return say("正在画图，先点一下正文") }
        insert(fragment)
        if let whole = document.questionRange(at: text.head.paragraph) { select(CaretSelection(document.stemStart(of: whole.lowerBound))) }
    }
    /// 后面还有题就过去；已经是最后一题，照这一题的样子新起一题
    func nextQuestion() {
        let places = Self.questions(of: document)
        guard let n = places.firstIndex(where: { $0.contains(text.head.paragraph) }) else { return }
        if n + 1 < places.count { return select(CaretSelection(document.stemStart(of: places[n + 1].lowerBound))) }
        if Self.isUntouched(places[n].lowerBound...(places[n].upperBound - 1), in: document) { return say("这道题还空着") }
        let own = document.paragraphs[places[n]], isMany = own.first!.plainText.hasPrefix(Document.manyMark)
        let id = own.contains { $0.kind == .options } ? isMany ? "multi" : "choice" : own.first!.question!.category == .two ? "fill" : "solution"
        if let start = Settings.shared.starts.first(where: { $0.id == id }) { begin(start) } else { edit { document, s in document.nextQuestion(from: s.head.paragraph).map { CaretSelection($0) } ?? s } }
    }
    func removeQuestion() -> Bool { Self.questions(of: document).firstIndex { $0.contains(text.head.paragraph) }.map { remove(question: $0) } ?? false }

    /// 要写答案、解析的题：光标所在的一道，选着几道时是这几道。ids 和 questions 一一对应
    func asked(_ selection: ClosedRange<Int>) -> Data? {
        struct Out: Encodable { var ids: [UUID], harvest: BankKit.Harvest }
        var ids: [UUID] = []
        for p in document.paragraphs[selection] { if let id = p.question?.id, id != ids.last { ids.append(id) } }
        return ids.isEmpty ? nil : json(Out(ids: ids, harvest: Settings.shared.bankKit.collect(document, in: selection)))
    }
    /// 给一道题补上答案和解析，光标留在原来的地方。题已经删了、正在画图时返回 false
    func fill(question id: UUID, with sheet: String) -> Bool {
        guard !isDrawing, composition == nil, let paper = try? JSONDecoder().decode(BankPaper.self, from: Data(sheet.utf8)) else { return false }
        let made = Settings.shared.bankKit.document(paper).0
        let letters = made.paragraphs.flatMap(\.content).lazy.compactMap { if case .choice(let l) = $0 { l } else { nil } }.first ?? ""
        var isDone = false
        edit { document, selection in
            let old = (document.paragraphs[selection.anchor.paragraph].id, document.paragraphs[selection.head.paragraph].id)
            isDone = document.answer(question: id, with: made.paragraphs, letters: letters)
            func kept(_ caret: Caret, _ id: UUID) -> Caret {
                // 光标停在换掉的那段里时，放到新写的那段末尾
                guard let i = document.paragraphs.firstIndex(where: { $0.id == id }) else { return document.end(of: min(caret.paragraph, document.paragraphs.count - 1)) }
                return Caret(paragraph: i, path: caret.path, offset: caret.offset)
            }
            return CaretSelection(anchor: kept(selection.anchor, old.0), head: kept(selection.head, old.1))
        }
        return isDone
    }
    /// 第 n 道题换成 json 里的那一道，分值不变
    func replace(question n: Int, with json: String) -> Bool {
        let places = Self.questions(of: document)
        guard !isDrawing, places.indices.contains(n), let fragment = fragment(questions: json) else { return false }
        arrange { document, _ in
            let from = document.paragraphs[places[n].lowerBound].question!.id, i = places[n].lowerBound
            document.paragraphs.replaceSubrange(places[n], with: [Paragraph(kind: .body, content: [], style: document.styles.resolve(StyleFeature(kind: .body)))])
            let end = document.paste(document.adopt(fragment), at: document.start(of: i), keepingStyle: false)
            return (CaretSelection(document.start(of: i)), Dictionary((i...end.paragraph).compactMap { document.paragraphs[$0].question.map { ($0.id, from) } }) { a, _ in a })
        }
        return true
    }
    /// 这几道题改成几分，0 是不写
    func score(questions list: [Int], _ value: Double) -> Bool {
        let places = Self.questions(of: document)
        guard !isDrawing, !list.isEmpty, list.allSatisfy(places.indices.contains), (0...1000).contains(value) else { return false }
        edit { document, selection in
            let old = document, ids = Set(list.map { document.paragraphs[places[$0].lowerBound].question!.id })
            var scores = document.scores()
            for id in ids { scores[id] = value }
            document.write(scores: scores, since: old, forcing: ids)
            return CaretSelection(document.end(of: selection.head.paragraph))
        }
        return true
    }
    /// 第 n 道题记成题库里现在这一版，内容不动
    func settle(question n: Int, source: String) -> Bool {
        let places = Self.questions(of: document)
        guard !isDrawing, places.indices.contains(n), !source.isEmpty else { return false }
        edit { document, selection in
            for i in places[n] { document.paragraphs[i].question?.source = source }
            return selection
        }
        return true
    }
    /// 第几道题挪到第几道的位置，都从 0 数。to 等于题数时放到最后
    func move(question from: Int, to: Int) -> Bool {
        let places = Self.questions(of: document)
        guard !isDrawing, places.indices.contains(from), (0...places.count).contains(to) else { return false }
        if to == from || to == from + 1 { return true }
        let source = places[from], at = to < places.count ? places[to].lowerBound : places[places.count - 1].upperBound
        arrange { document, _ in
            let block = Array(document.paragraphs[source])
            document.paragraphs.insert(contentsOf: block, at: at)
            document.paragraphs.removeSubrange(at <= source.lowerBound ? source.lowerBound + block.count..<source.upperBound + block.count : source)
            return (CaretSelection(document.start(of: at <= source.lowerBound ? at : at - block.count)), [:])
        }
        return true
    }
    func remove(question n: Int) -> Bool {
        let places = Self.questions(of: document)
        guard !isDrawing, places.indices.contains(n) else { return false }
        arrange { document, _ in
            document.paragraphs.removeSubrange(places[n])
            if document.paragraphs.isEmpty { document.paragraphs = [Paragraph(kind: .body, content: [], style: document.styles.resolve(StyleFeature(kind: .body)))] }
            return (CaretSelection(document.start(of: min(places[n].lowerBound, document.paragraphs.count - 1))), [:])
        }
        return true
    }
}

extension Editor {
    /// 一道认出来的题原来的题号、要留意的地方，次序和 harvest 里的一样
    struct Recognized: Encodable { let number: Int?; let concerns: [String] }

    func recognizeAll() {
        sheet = nil
        guard let rules = Settings.shared.recognize, !document.paragraphs.contains(where: { $0.question != nil }) else { return }
        let scan = QuestionScan(document, rules: rules), paragraphs = scan.result(), questions = scan.questions
        guard !questions.isEmpty, !paragraphs.isEmpty else { return }
        edit { document, _ in document.paragraphs = paragraphs; return CaretSelection(document.start(of: 0)) }
        recognized = questions.map { Recognized(number: $0.number, concerns: $0.concerns) }
    }
}

extension Editor {
    /// 输出的各页上，每道题占哪一块。按题目次序，跨页的有几块
    var questionPlaces: Data? {
        struct Place: Encodable { var number: Int, page: Int, top: Double, bottom: Double }
        var out: [Place] = [], order: [UUID: Int] = [:]
        for (n, page) in outputLayout.pages.enumerated() {
            for line in page.lines where document.paragraphs.indices.contains(line.paragraph) {
                guard let id = document.paragraphs[line.paragraph].question?.id else { continue }
                let number = order[id] ?? order.count
                order[id] = number
                if let last = out.last, last.number == number, last.page == n { out[out.count - 1].bottom = max(last.bottom, line.frame.maxY); out[out.count - 1].top = min(last.top, line.frame.minY) }
                else { out.append(Place(number: number, page: n, top: line.frame.minY, bottom: line.frame.maxY)) }
            }
        }
        return json(out)
    }
}

/// 一道题单独排，裁到内容的高度
func bankDrawing(_ data: Data) -> (size: CGSize, commands: [DrawCommand])? {
    guard let paper = try? JSONDecoder().decode(BankPaper.self, from: data) else { return nil }
    let engine = Settings.shared.engine, layout = engine.layout(Settings.shared.bankKit.document(paper).0), canvas = Canvas()
    guard let page = layout.pages.first else { return nil }
    let bottom = page.lines.map(\.frame.maxY).max() ?? 20
    Renderer(options: .output).draw(page: 0, of: layout, in: canvas)
    return (CGSize(width: layout.pageSize.width, height: max(bottom, page.floatBottom) + 3), canvas.finish())
}
