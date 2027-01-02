import CoreBase
/// 题库交来的题目和试卷，排成文档；改过的题再拆回一项一项。
///
/// 题目内容是一棵 JSON 树，各种结构见 bank/README.md。文字里 $…$ 是公式，空一行分段，{{blank:1}} 是空，
/// **粗体**，| 表格 |，![](asset:文件名) 是图。
public struct BankPaper: Decodable, Sendable {
    public var title: String?, subtitle: String?
    public var sections: [Section]
    public var answers: Answers?
    /// 配图：文件名对应 base64 的内容
    public var pictures: [String: Data]?
    /// 一页多宽，毫米。给一道题单独排、在题库里浏览时用，没有时是普通的纸
    public var width: Double?
    /// 正在改题：没填的项也留一段，选项一行一个
    public var isEditing: Bool?

    public init(sections: [Section], isEditing: Bool? = nil) { (self.sections, self.isEditing) = (sections, isEditing) }

    public struct Section: Decodable, Sendable {
        public init(questions: [Question]) { self.questions = questions }
        public var title: String?
        public var note: String?
        public var questions: [Question]
    }
    public struct Question: Decodable, Sendable {
        public init(body: Body, number: Int? = nil) { (self.body, self.number) = (body, number) }
        public var body: Body
        public var number: Int?
        /// 几分。写在卷面上的样子见 ScoreText
        public var score: Double?
        /// 每行几个选项，0 为自动
        public var columns: Int?
        /// 学生卷里解答题后面留几行
        public var lines: Int?
        /// 题库里的哪一道、哪一版，见 QuestionRef
        public var source: String?
    }
    public struct Answers: Decodable, Sendable {
        /// none 不带，hidden 带着但先隐藏，each 每题后面，section 每个大题后面，end 全卷末尾，only 只要答案
        public enum Place: String, Decodable, Sendable { case none, hidden, each, section, end, only }
        /// 只要答案、答案加简要过程、完整解析
        public enum Detail: String, Decodable, Sendable { case answer, brief, full }
        public var place: Place, detail: Detail?
    }

    /// 只列用得到的项，不认识的不管
    public struct Body: Decodable, Sendable {
        /// 题干里的空用 {{blank:1}} 标着，有对应的答案
        var hasBlanks: Bool { ["fill", "cloze", "shared_choice"].contains(kind) }
        public let kind: String?, stem: String?, solution: String?, brief: String?, sample: String?
        let statements: [String]?, conditions: [String]?, condition_answers: [String]?
        let options: [Option]?, parts: [Body]?, children: [Body]?, items: [Body]?, blanks: [Blank]?
        let figures: [Picture]?, figure_layout: String?, figure_columns: [String: Int]?
        let answer: Answer?, answers: [String?]?, answer_area: Area?
        struct Option: Decodable, Sendable { let label: String?, text: String?, figure: String? }
        struct Blank: Decodable, Sendable { let answer: String?, hint: String? }
        struct Area: Decodable, Sendable { let kind: String?, count: Int? }
        struct Picture: Decodable, Sendable { let asset: String, width: Double?, aspect: Double?, natural: Double?, caption: String?, wrap: String?, align: String?, at: Int? }
        /// 选择题是标签的列表，判断题是对错，其他是文字
        enum Answer: Decodable, Sendable {
            case text(String), labels([String]), truth(Bool)
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let v = try? c.decode(Bool.self) { self = .truth(v) } else if let v = try? c.decode([String].self) { self = .labels(v) } else { self = .text((try? c.decode(String.self)) ?? "") }
            }
        }
    }

    /// 改题时，文档里的一段是题目的哪一项。parts、0、stem 是第一小问的题干
    public typealias Path = [String]
}

/// 排版要用的：标记、样式、答题括号的写法
public struct BankKit {
    /// 新卷子的公式用什么样子
    public var mathLook = MathLook()
    public var markup: Markup, styles: ParagraphStyleTable, rules: RecognizeRules?, page: PageSetup
    public init(markup: Markup, styles: ParagraphStyleTable, rules: RecognizeRules?, page: PageSetup) { (self.markup, self.styles, self.rules, self.page) = (markup, styles, rules, page) }
    /// 图片有多少像素
    public var pixels: (Data) -> [Double]? = { _ in nil }

    public func document(_ paper: BankPaper) -> (Document, [UUID: BankPaper.Path]) {
        var work = BankWriter(kit: self, paper: paper)
        work.write()
        return (work.document, work.paths)
    }
}

/// 题目文字和行内内容互相转换
extension BankKit {
    /// 空一行分段。表格单独一段
    func paragraphs(_ text: String, fullwidthBlanks: Bool = false) -> [[Inline]] {
        text.swapping("\r\n", for: "\n").pieces(between: "\n\n").map { inlines($0.trimmed(), fullwidthBlanks: fullwidthBlanks) }.filter { !$0.isEmpty }
    }
    func inlines(_ text: String, fullwidthBlanks: Bool = false) -> [Inline] {
        var out: [Inline] = [], table: [[String]] = []
        func flush() { if !table.isEmpty { out.append(.table(Self.table(table, self))); table = [] } }
        for (n, line) in text.pieces(between: "\n").enumerated() {
            let t = line.trimmed()
            if t.hasPrefix("|"), t.hasSuffix("|"), t.count > 1 {
                let cells = Self.cells(t)
                // 分隔行 |---|---|
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { table.append(cells) }
                continue
            }
            if !table.isEmpty { flush() } else if n > 0, !out.isEmpty { out.append(.softBreak) }
            out += pieces(line, fullwidthBlanks: fullwidthBlanks)
        }
        flush()
        return out
    }
    /// 正文里的填空跟题库用同样的横线和答案写法。
    public func textWithBlanks(_ text: String, answers: [String?]) -> [[Inline]] {
        var index = 0
        return paragraphs(text, fullwidthBlanks: true).map { list in
            list.map { inline in
                guard case .blank(let width) = inline else { return inline }
                defer { index += 1 }
                guard answers.indices.contains(index), let answer = answers[index], !answer.isEmpty else { return inline }
                return .fill(width, inlines(answer))
            }
        }
    }
    /// 公式里的竖线不算分格
    private static func cells(_ line: String) -> [String] {
        var out = [""], isMath = false, escapes = false
        for c in line.dropFirst().dropLast() {
            if c == "$", !escapes { isMath.toggle() }
            if c == "|", !isMath, !escapes { out.append("") } else { out[out.count - 1].append(c) }
            escapes = c == "\\" && !escapes
        }
        return out.map { $0.trimmed() }
    }
    private static func table(_ rows: [[String]], _ kit: BankKit) -> Table {
        let columns = rows.map(\.count).max() ?? 1
        var style = kit.styles.resolve(StyleFeature(kind: .body))
        (style.firstLineIndent, style.align) = (0, .center)
        let cells = rows.enumerated().flatMap { r, row in (0..<columns).map { c in Table.Cell(column: c, row: r, columnEnd: c + 1, rowEnd: r + 1, paragraphs: [Paragraph(kind: .body, content: c < row.count ? kit.pieces(row[c]) : [], style: style)]) } }
        // 按最长的一格估宽度
        func width(_ text: String) -> Double { kit.pieces(text).map(\.plainText).joined().reduce(0.0) { $0 + ($1.isASCII ? 0.6 : 1) } }
        let widths = (0..<columns).map { c -> Double in
            let longest = rows.map { c < $0.count ? width($0[c]) : 0 }.max() ?? 0
            return min(max(longest * style.size + 16, 34), 200)
        }
        return Table(widths: widths, heights: Array(repeating: 20, count: rows.count), cells: cells)
    }

    /// 一行里的粗体、空和图
    func pieces(_ text: String, fullwidthBlanks: Bool = false) -> [Inline] {
        var out: [Inline] = [], plain = "", rest = text[...], isMath = false
        func flush() { if !plain.isEmpty { out += markup.parse(plain); plain = "" } }
        while let c = rest.first {
            if c == "\\" { plain.append(c); rest.removeFirst(); if let next = rest.first { plain.append(next); rest.removeFirst() }; continue }
            if c == "$" { isMath.toggle() }
            if !isMath {
                if fullwidthBlanks, c == "＿" {
                    flush()
                    let count = rest.prefix { $0 == "＿" }.count
                    out.append(.blank(Double(max(6, count))))
                    rest = rest.dropFirst(count)
                    continue
                }
                if rest.hasPrefix("{{blank:"), let end = rest.firstRange(of: "}}") { flush(); out.append(.blank(6)); rest = rest[end.upperBound...]; continue }
                if rest.hasPrefix("![](asset:"), let end = rest.firstIndex(of: ")") { flush(); out.append(.figure(String(rest[..<end].dropFirst(10)).trimmed())); rest = rest[rest.index(after: end)...]; continue }
                if rest.hasPrefix("**"), let end = rest.dropFirst(2).firstRange(of: "**") {
                    flush()
                    out += markup.parse(String(rest[rest.index(rest.startIndex, offsetBy: 2)..<end.lowerBound])).formatted { format, _ in format.bold = true }
                    rest = rest[end.upperBound...]
                    continue
                }
            }
            plain.append(c)
            rest.removeFirst()
        }
        flush()
        return out.normalized
    }

    /// 写回题库的文字。blank 接着前面数
    func source(_ content: [Inline], blank: inout Int, isMarked: Bool = true) -> String {
        var out = "", plain: [Inline] = []
        func flush() { if !plain.isEmpty { out += markup.source(of: plain); plain = [] } }
        for inline in content {
            switch inline {
            case .blank, .fill: flush(); blank += 1; out += isMarked ? "{{blank:\(blank)}}" : "______"
            case .choice: flush(); out += "（　　）"
            case .figure(let name): flush(); out += "![](asset:\(name))"
            case .softBreak: flush(); out += "\n"
            case .table(let table):
                flush()
                let columns = table.widths.count, rows = table.heights.count
                if !out.isEmpty { out += "\n" }
                func text(_ r: Int, _ c: Int) -> String {
                    guard let cell = table.cells.first(where: { $0.row == r && $0.column == c }) else { return "" }
                    return cell.paragraphs.map { p in var n = 0; return source(p.content, blank: &n).swapping("\n", for: " ") }.joined(separator: " ")
                }
                for r in 0..<rows {
                    out += "| " + (0..<columns).map { text(r, $0) }.joined(separator: " | ") + " |\n"
                    if r == 0 { out += "|" + String(repeating: "---|", count: columns) + "\n" }
                }
            default: plain.append(inline)
            }
        }
        flush()
        return out.trimmed()
    }
}

/// 把一份卷写成文档
private struct BankWriter {
    let kit: BankKit, paper: BankPaper
    var document: Document, paths: [UUID: BankPaper.Path] = [:]
    /// 正在写的题
    private var ref = QuestionRef(category: .three), counts: [QuestionClass: Int] = [:], last = 0
    private let isEditing: Bool, room: Double

    init(kit: BankKit, paper: BankPaper) {
        (self.kit, self.paper, isEditing) = (kit, paper, paper.isEditing == true)
        document = Document(name: paper.title ?? "", paragraphs: [], styles: kit.styles)
        document.mathLook = kit.mathLook
        document.page = kit.page
        if let width = paper.width {
            // 屏幕上一道一道看：纸和内容一样高，四边几乎不留
            document.page = PageSetup()
            // 改题时要在编辑区里打字，用普通大小的纸
            let edge = isEditing ? 8.0 : 1.0
            (document.page.width, document.page.height) = (width, isEditing ? 240 : 20000)
            (document.page.left, document.page.right, document.page.top, document.page.bottom) = (edge, edge, edge, edge)
            (document.page.gutter, document.page.seal, document.page.backdrop, document.page.header, document.page.footer) = (0, nil, nil, "", "")
        }
        let page = document.page
        room = (page.width - page.left - page.right) * FigureGrid.millimeter / Double(max(page.columns, 1)) - (page.columns > 1 ? 12 : 0)
    }

    mutating func write() {
        addPictures()
        let place = isEditing ? .each : paper.answers?.place ?? .none, detail = paper.answers?.detail ?? .full
        if let title = paper.title, !title.isEmpty { add(.bigTitle, [.text(title, .normal)]) }
        // 没写副标题的卷写上几题、多少分
        let scores = paper.sections.flatMap { $0.questions.map { $0.score ?? 0 } }
        if let text = paper.subtitle ?? (paper.title?.isEmpty == false ? ScoreText.summary(scores) : nil), !text.isEmpty { add(.subtitle, [.text(text, .normal)]) }
        var sheet: [Paragraph] = []
        for section in paper.sections {
            let start = document.paragraphs.count, scores = section.questions.map { $0.score ?? 0 }
            if let title = section.title, !title.isEmpty {
                let item = kit.styles.definition(for: StyleFeature(kind: .heading1))?.feature.item ?? .none
                add(.heading1, [.text(title + ScoreText.note(scores), .normal)], item: item)
                document.paragraphs[start].keepsNext = true
            }
            if let note = section.note { for content in kit.paragraphs(note) { add(.body, content) } }
            for question in section.questions { write(question, lead: ScoreText.lead(question.score ?? 0, among: scores, hasHeading: section.title?.isEmpty == false), detail: place == .none ? nil : detail) }
            guard [.section, .end, .only].contains(place) else { continue }
            // 收集这个大题的答案，再把题里的答案段去掉
            var part = document
            part.paragraphs = Array(document.paragraphs)
            let numbers = Set(document.paragraphs[start...].compactMap(\.question?.id))
            let found = gathered(numbers, detail)
            document.paragraphs.removeAll { $0.question != nil && ($0.kind == .answer || $0.kind == .analysis) }
            if place == .section { if !found.isEmpty { add(.smallTitle, [.text("参考答案", .normal)]); document.paragraphs += found } }
            else if !found.isEmpty {
                if var title = document.paragraphs[start...].first(where: { $0.kind == .heading1 }), paper.sections.count > 1 { title.id = UUID(); sheet.append(title) }
                sheet += found
            }
        }
        if place == .only {
            document.paragraphs.removeAll { ![.bigTitle, .subtitle].contains($0.kind) }
            document.paragraphs += sheet
        } else if place == .end, !sheet.isEmpty {
            add(.bigTitle, [.text("参考答案", .normal)])
            document.paragraphs[document.paragraphs.count - 1].startsPage = true
            // 题目那边已经数过一遍，这里从头数
            if let i = sheet.firstIndex(where: { $0.kind == .heading1 && $0.item != .none }) { sheet[i].startNumber = 1 }
            document.paragraphs += sheet
        }
        if place == .none || place == .hidden { document.edition = .student }
        if document.paragraphs.isEmpty { add(.body, []) }
    }

    /// 一个大题的答案。只要答案、又都很短时排成表，否则一题一段
    private func gathered(_ ids: Set<UUID>, _ detail: BankPaper.Answers.Detail) -> [Paragraph] {
        var part = document
        let numbers = document.numbering()
        // 题号照原来的写
        part.paragraphs = document.paragraphs.filter { $0.question.map { ids.contains($0.id) } ?? false }
        for i in part.paragraphs.indices {
            let p = part.paragraphs[i]
            if p.kind == .questionTitle, let n = numbers[p.id].flatMap({ Int($0.filter(\.isNumber)) }) { part.paragraphs[i].startNumber = n }
            if p.kind == .answer || p.kind == .analysis { part.paragraphs[i].content = Self.unlabeled(p.content) }
            else { part.paragraphs[i].content = p.content.map { switch $0 { case .choice: .choice(""); case .fill(let w, _): .blank(w); default: $0 } } }
        }
        let list = part.answerParagraphs(detail == .answer ? .answers : .both), short = list.filter { $0.item == .label }
        guard detail == .answer, short.count > 1, short.count == list.count, short.allSatisfy({ $0.plainText.count <= 6 }) else { return list }
        let columns = 10
        return stride(from: 0, to: short.count, by: columns).map { from in
            let row = short[from..<min(from + columns, short.count)]
            var style = kit.styles.resolve(StyleFeature(kind: .body))
            (style.firstLineIndent, style.align) = (0, .center)
            func cell(_ c: Int, _ r: Int, _ content: [Inline]) -> Table.Cell { Table.Cell(column: c, row: r, columnEnd: c + 1, rowEnd: r + 1, paragraphs: [Paragraph(kind: .body, content: content, style: style)]) }
            var cells = [cell(0, 0, [.text("题号", .normal)]), cell(0, 1, [.text("答案", .normal)])]
            for (c, p) in row.enumerated() { cells += [cell(c + 1, 0, [.text(p.style.numberFormat.prefix.filter(\.isNumber), .normal)]), cell(c + 1, 1, p.content)] }
            let each = min((room - 44) / Double(columns), 46)
            style.align = .left
            return Paragraph(kind: .body, content: [.table(Table(widths: [40] + Array(repeating: each, count: row.count), heights: [20, 20], cells: cells))], style: style)
        }
    }

    // MARK: 一道题

    private mutating func write(_ q: BankPaper.Question, lead: String, detail: BankPaper.Answers.Detail?) {
        let body = q.body
        ref = QuestionRef(category: body.kind == "choice" ? .one : body.kind == "fill" ? .two : .three)
        ref.source = q.source
        if let lines = q.lines, lines > 0 { ref.answerSpace = Double(lines) * 8 }
        let first = document.paragraphs.count, isAnswered = detail != nil
        var stem = kit.paragraphs(body.stem ?? "")
        if stem.isEmpty { stem = [[]] }
        let choice: String? = if case .labels(let l) = body.answer, isAnswered, !isEditing { l.joined() } else { nil }
        box(&stem, choice, body)
        lines(&stem, body)
        if !lead.isEmpty { stem[0].insert(.text(lead, .normal), at: 0) }
        for (n, content) in stem.enumerated() { add(n == 0 ? .questionTitle : .stem, content, item: n == 0 ? .number : .none, path: ["stem"]) }
        // 三类试题各数各的，整份卷要连着编，接不上时写明从几开始
        let number = q.number ?? last + 1
        if counts[ref.category, default: 0] + 1 != number { document.paragraphs[first].startNumber = number }
        (counts[ref.category], last) = (number, number)
        inside(body, [], columns: q.columns, detail: detail)
        // 单独一道不编号
        if q.number == 0 { document.paragraphs[first].item = .none; document.paragraphs[first].startNumber = nil }
    }

    /// 题干后面的：图、命题、选项、小问、答案
    private mutating func inside(_ body: BankPaper.Body, _ path: BankPaper.Path, columns: Int?, detail: BankPaper.Answers.Detail?) {
        let first = document.paragraphs.lastIndex { paths[$0.id] != path + ["stem"] }.map { $0 + 1 } ?? 0
        place(body, from: min(first, document.paragraphs.count - 1))
        for (n, text) in (body.statements ?? []).enumerated() { add(.stem, [.text(NumberFormat(numerals: .circled, suffix: "").text(n + 1), .normal)] + kit.inlines(text), path: path + ["statements", "\(n)"]) }
        for (n, text) in (body.conditions ?? []).enumerated() { add(.stem, [.text("条件" + NumberFormat(numerals: .circled, suffix: "：").text(n + 1), .normal)] + kit.inlines(text), path: path + ["conditions", "\(n)"]) }
        if let options = body.options, !options.isEmpty { add(options, path + ["options"], columns: columns) }
        // 完形填空：每个空一段选项
        for (n, item) in (body.items ?? []).enumerated() {
            add(item.options ?? [], path + ["items", "\(n)", "options"], columns: columns, lead: "\(n + 1)．")
        }
        for (n, part) in (body.parts ?? []).enumerated() { sub(part, path + ["parts", "\(n)"], n, columns: nil, detail: detail) }
        for (n, child) in (body.children ?? []).enumerated() { sub(child, path + ["children", "\(n)"], n, columns: columns, detail: detail) }
        if let detail { answer(body, path, detail) }
    }

    private mutating func sub(_ body: BankPaper.Body, _ path: BankPaper.Path, _ n: Int, columns: Int?, detail: BankPaper.Answers.Detail?) {
        var stem = kit.paragraphs(body.stem ?? "")
        if stem.isEmpty { stem = [[]] }
        let choice: String? = if case .labels(let l) = body.answer, detail != nil, !isEditing { l.joined() } else { nil }
        box(&stem, choice, body)
        lines(&stem, body)
        // 第二层小问用（i）
        let isDeep = path.filter { $0 == "parts" }.count > 1
        let mark = isDeep ? "（" + NumberFormat(numerals: .smallRoman, suffix: "").text(n + 1) + "）" : "（\(n + 1)）"
        for (k, content) in stem.enumerated() { add(.stem, (k == 0 ? [.text(mark, .normal)] : []) + content, path: path + ["stem"]) }
        inside(body, path, columns: columns, detail: detail)
    }

    /// 不是填空题的，题干里手打的横线也画成一条
    private func lines(_ stem: inout [[Inline]], _ body: BankPaper.Body) {
        guard !body.hasBlanks, let rules = kit.rules else { return }
        stem = stem.map { QuestionScan.filling($0, rules: rules) }
    }

    /// 最后一个手打的空括号换成答题框；没有选项的判断题补一个
    private func box(_ stem: inout [[Inline]], _ answer: String?, _ body: BankPaper.Body) {
        guard body.kind == "choice" || body.kind == "judge", let rules = kit.rules else { return }
        for i in stem.indices.reversed() {
            guard let new = QuestionScan.boxing(stem[i], rules: rules) else { continue }
            stem[i] = new.map { if case .choice = $0 { .choice(answer ?? "") } else { $0 } }
            return
        }
        if body.kind == "judge", !isEditing { stem[stem.count - 1].append(.choice("")) }
    }

    private mutating func add(_ options: [BankPaper.Body.Option], _ path: BankPaper.Path, columns: Int?, lead: String = "") {
        guard !options.isEmpty else { return }
        // 选项里的图四张能排在一行
        for key in options.compactMap(\.figure) { if let w = document.figures[key]?.width, w > room * 0.17 { scale(key, room * 0.17 / w) } }
        let letters = (0..<options.count).map { NumberFormat(numerals: .letter, suffix: "").text($0 + 1) }
        // 选项字母由软件自动编；标签不是 A、B、C 的写成文字
        let isLettered = zip(options, letters).allSatisfy { $0.label == nil || $0.label == $1 } && lead.isEmpty
        let count = columns.flatMap { $0 > 0 ? $0 : nil }
        if isLettered {
            var content: [Inline] = []
            for o in options { content.append(.option); content += (o.figure.map { [.figure($0)] } ?? []) + kit.inlines(o.text ?? "") }
            add(.options, content, path: path)
            document.paragraphs[document.paragraphs.count - 1].optionColumns = isEditing ? 1 : count
        } else {
            // 几列：按字数估
            let longest = options.map { ($0.figure == nil ? 0 : 12) + kit.inlines($0.text ?? "").reduce(0) { $0 + $1.plainText.count } }.max() ?? 0
            let per = isEditing ? 1 : count ?? (longest <= 7 ? 4 : longest <= 16 ? 2 : 1)
            for from in stride(from: 0, to: options.count, by: per) {
                var content: [Inline] = [], stops: [Double] = []
                for (k, o) in options[from..<min(from + per, options.count)].enumerated() {
                    if k > 0 { content.append(.tab); stops.append((room - 20) / Double(per) * Double(k)) }
                    content.append(.text((from == 0 && k == 0 ? lead : k == 0 && !lead.isEmpty ? "　" : "") + (o.label ?? letters[from + k]) + "．", .normal))
                    content += (o.figure.map { [.figure($0)] } ?? []) + kit.inlines(o.text ?? "")
                }
                add(.stem, content, path: path + (isEditing ? ["\(from)", "text"] : []))
                document.paragraphs[document.paragraphs.count - 1].style.tabs = stops.map { TabStop($0 / FigureGrid.millimeter) }
            }
        }
    }

    /// 文字怎么说这道题的答案
    private func short(_ body: BankPaper.Body) -> String {
        if let blanks = body.blanks { return blanks.compactMap { $0.answer }.filter { !$0.isEmpty }.joined(separator: isEditing ? "；；" : "；") }
        if let items = body.items { return items.enumerated().compactMap { n, item in if case .text(let t) = item.answer, !t.isEmpty { "\(n + 1)．\(t)" } else { nil } }.joined(separator: "　") }
        if let list = body.answers { return list.enumerated().map { "\($0 + 1)．\($1 ?? "　")" }.joined(separator: "　") }
        return switch body.answer { case .labels(let l): l.joined(); case .truth(let v): v ? "对" : "错"; case .text(let t): t; case nil: "" }
    }

    private mutating func answer(_ body: BankPaper.Body, _ path: BankPaper.Path, _ detail: BankPaper.Answers.Detail) {
        let isSub = !path.isEmpty, texts = body.condition_answers ?? []
        // 小问的答案前面写清是第几问
        let mark = isSub && !isEditing ? "（\((Int(path.last!) ?? 0) + 1)）" : ""
        func label(_ name: String) -> [Inline] { [.text("【\(name)】" + mark, .normal)] }
        let hasBody = !(isSub == false && (body.parts?.isEmpty == false || body.children?.isEmpty == false))
        let text = short(body)
        if !text.isEmpty || (isEditing && hasBody && body.condition_answers == nil) { add(.answer, label("答案") + kit.inlines(text), path: path + ["answer"]) }
        for (n, t) in texts.enumerated() where detail != .answer { add(.analysis, [.text((n == 0 ? "【解析】" : "") + "选条件" + NumberFormat(numerals: .circled, suffix: "：").text(n + 1), .normal)] + kit.inlines(t), path: path + ["condition_answers", "\(n)"]) }
        if let sample = body.sample, !sample.isEmpty || isEditing { long(sample, "范文", path + ["sample"]) }
        let full = body.solution ?? "", brief = body.brief ?? ""
        if isEditing {
            if hasBody || !full.isEmpty { long(full, "解析", path + ["solution"]) }
            if !brief.isEmpty { long(brief, "简要过程", path + ["brief"]) }
        } else if detail != .answer {
            // 要简要过程又没填时用完整的，反过来也一样
            let chosen = detail == .brief ? (brief.isEmpty ? full : brief) : (full.isEmpty ? brief : full)
            if !chosen.isEmpty { long(chosen, "解析", path + ["solution"], mark) }
        }
    }
    private mutating func long(_ text: String, _ name: String, _ path: BankPaper.Path, _ mark: String = "") {
        var list = kit.paragraphs(text)
        if list.isEmpty { list = [[]] }
        for (n, content) in list.enumerated() { add(.analysis, (n == 0 ? [.text("【\(name)】" + mark, .normal)] : []) + content, path: path) }
    }

    private mutating func add(_ kind: ParagraphKind, _ content: [Inline], item: ItemKind = .none, path: BankPaper.Path? = nil) {
        var p = Paragraph(kind: kind, content: content.normalized, style: ParagraphStyle())
        if kind.isQuestionPart { p.question = ref }
        p.item = item
        p.style = kit.styles.resolve(p.feature)
        if let path { paths[p.id] = path }
        document.paragraphs.append(p)
    }

    // MARK: 配图

    private mutating func addPictures() {
        for (key, data) in paper.pictures ?? [:] {
            if let packed = Self.fitted(key, data, room) {
                document.figures[key] = packed.figure
                document.pictures.merge(packed.pictures) { $1 }
                continue
            }
            if let figure = Svg.figure(data) { document.figures[key] = figure; continue }
            guard let size = kit.pixels(data), size[0] > 0, size[1] > 0 else { continue }
            document.pictures[key] = data
            // 一英寸 150 点，和常见的截图差不多大
            let scale = min(72 / 150, room / size[0])
            var figure = Figure(width: size[0] * scale, height: size[1] * scale)
            figure.pictures = [Figure.Picture(name: key, frame: [0, 0, figure.width, figure.height])]
            document.figures[key] = figure
        }
    }

    /// 整个存着的图形。里面的图片名字前面加上文件名，免得几张图重名；比版心宽的缩到版心
    private static func fitted(_ key: String, _ data: Data, _ room: Double) -> BankKit.Packed? {
        guard var packed = BankKit.unpacked(data) else { return nil }
        for i in (packed.figure.pictures ?? []).indices { packed.figure.pictures![i].name = key + "/" + packed.figure.pictures![i].name }
        packed.pictures = Dictionary(uniqueKeysWithValues: packed.pictures.map { (key + "/" + $0, $1) })
        if packed.figure.width > room { packed.figure.scale(room / packed.figure.width) }
        return packed
    }

    private mutating func scale(_ key: String, _ grow: Double) { document.figures[key]?.scale(grow) }

    /// 换成要的宽度，下面加图注
    private mutating func sized(_ f: BankPaper.Body.Picture, count: Int) -> String? {
        guard var figure = document.figures[f.asset] else { return nil }
        let base = f.natural == nil ? room : min(room, 425), width = min((f.width ?? 0.4) * base, room / Double(max(count, 1)) - 6)
        let grow = width / figure.width
        guard grow > 0 else { return nil }
        figure.scale(grow)
        if let caption = f.caption, !caption.isEmpty {
            var style = kit.styles.resolve(StyleFeature(kind: .body))
            (style.size, style.firstLineIndent, style.align) = (9, 0, .center)
            figure.texts = (figure.texts ?? []) + [Figure.TextBox(frame: [width / 2, figure.height + 9, 0, 0], paragraphs: [Paragraph(kind: .body, content: kit.inlines(caption), style: style)], pin: [0.5, 0.5], padding: [0, 0])]
            figure.height += 17
        }
        var name = f.asset, n = 1
        while document.figures[name] != nil { n += 1; name = f.asset + "#\(n)" }
        document.figures[name] = figure
        return name
    }

    /// first 是这道题（这一问）题干的第一段
    private mutating func place(_ body: BankPaper.Body, from first: Int) {
        guard let figures = body.figures, !figures.isEmpty else { return }
        let stems = document.paragraphs.count - first, isRight = body.figure_layout == "right"
        var rows: [Int: [(BankPaper.Body.Picture, String)]] = [:]
        for f in figures {
            let isBeside = isRight || (body.figure_layout == nil && (f.wrap == "left" || f.wrap == "right"))
            guard let name = sized(f, count: isBeside ? 1 : body.figure_layout == "row" ? figures.count : 1) else { continue }
            let at = first + min(max(f.at ?? 0, 0), stems - 1)
            if isBeside, document.paragraphs[at].figure == nil, f.wrap != "left" { document.paragraphs[at].figure = name; continue }
            if isBeside {
                (document.figures[name]!.offset, document.figures[name]!.side, document.figures[name]!.wraps) = ([0, 0], f.wrap == "left" ? .left : .right, true)
                document.paragraphs[at].content.insert(.figure(name), at: 0)
                continue
            }
            // 没写位置的放在题干最后
            rows[f.at.map { first + min(max($0 - 1, 0), stems - 1) } ?? document.paragraphs.count - 1, default: []].append((f, name))
        }
        for at in rows.keys.sorted(by: >) {
            let row = rows[at]!
            let per: Int? = body.figure_layout == "row" ? row.count : body.figure_layout == "below" ? 1 : body.figure_columns?.values.first
            var lines: [[(BankPaper.Body.Picture, String)]] = []
            for f in row {
                // 没说一行几张时，放得下就放在一行
                let used = lines.last?.reduce(0) { $0 + document.figures[$1.1]!.width + 14 } ?? .infinity
                if let last = lines.last, per.map({ last.count < $0 }) ?? true, used + document.figures[f.1]!.width <= room { lines[lines.count - 1].append(f) } else { lines.append([f]) }
            }
            for line in lines.reversed() {
                var p = Paragraph(kind: .stem, content: Array(line.map { [Inline.figure($0.1)] }.joined(separator: [.text("　", .normal)])), style: ParagraphStyle())
                p.question = ref
                p.style = kit.styles.resolve(p.feature)
                (p.style.align, p.style.leftIndent, p.style.firstLineIndent) = (line.allSatisfy { $0.0.align == "left" } ? .left : line.allSatisfy { $0.0.align == "right" } ? .right : .center, 0, 0)
                paths[p.id] = ["figures"]
                document.paragraphs.insert(p, at: at + 1)
            }
        }
    }

    /// 去掉开头的“【答案】”
    static func unlabeled(_ content: [Inline]) -> [Inline] {
        guard let run = content.first?.run, run.text.hasPrefix("【"), let end = run.text.firstIndex(of: "】") else { return content }
        return ([.run(String(run.text[run.text.index(after: end)...]), run.mode, run.format)] + content.dropFirst()).normalized
    }
}

private extension Figure {
    /// 整张放大，线宽跟着变
    mutating func scale(_ grow: Double) {
        elements = elements.map { var e = $0; e.apply(.scale(grow, grow, around: [0, 0])); return e }
        for i in shapes.indices { shapes[i].width = (shapes[i].width ?? 1) * grow }
        (width, height) = (width * grow, height * grow)
    }
}

// MARK: 改完拆回去

extension BankKit {
    /// 改过的一项。options 是一项一项的文字，其余只有一段文字
    public struct Change: Encodable, Hashable, Sendable { public var path: BankPaper.Path, text: String?, options: [String]? }

    /// 照 document(_:) 给的对应关系把各段收回来。回车新分出来的段落算在前一段那一项里
    /// redrawn 是挪动、缩放、改画过的图，从“配图”一栏挪进文字里，位置才留得住
    public func changes(in original: Document, _ paths: [UUID: BankPaper.Path], _ body: BankPaper.Body, redrawn: Set<String> = []) -> [Change] {
        var document = original
        Self.beside(&document, where: redrawn.contains)
        func isKept(_ inline: Inline) -> Bool { if case .figure(let name) = inline { !name.contains("#") || redrawn.contains(name) } else { true } }
        var order: [BankPaper.Path] = [], found: [BankPaper.Path: [[Inline]]] = [:], options: [BankPaper.Path: [[Inline]]] = [:]
        for path in paths.values where path != ["figures"] { found[path] = [] }
        var at: BankPaper.Path = ["stem"]
        for p in document.paragraphs {
            if let path = paths[p.id] { at = path }
            if at == ["figures"] { 
                if paths[p.id] == nil, !p.isBlankText { at = ["stem"] } else {
                    let moved = p.content.filter { if case .figure = $0 { isKept($0) } else { false } }
                    if !moved.isEmpty { found[["stem"], default: []].append(moved); if !order.contains(["stem"]) { order.append(["stem"]) } }
                    continue
                }
            }
            if p.content.contains(.option) || at.last == "options" {
                let path = at.last == "options" ? at : ["options"]
                let parts = p.content.split(separator: .option, omittingEmptySubsequences: false).map(Array.init)
                // 选项前面的字算作题干
                if let lead = parts.first, !lead.isEmpty, !Paragraph(kind: .body, content: lead, style: p.style).isBlankText { found[["stem"], default: []].append(lead) }
                options[path, default: []] += parts.dropFirst()
                if !order.contains(path) { order.append(path) }
                continue
            }
            if !order.contains(at) { order.append(at) }
            found[at, default: []].append(unmarked(p.content.filter(isKept), at, isFirst: found[at]!.isEmpty))
        }
        var blank = 0
        for path in found.keys.sorted(by: { $0.joined(separator: "/") < $1.joined(separator: "/") }) where !order.contains(path) && path.last != "options" { order.append(path) }
        return order.map { path in
            if let list = options[path] { var n = 0; return Change(path: path, text: nil, options: list.map { source($0.trimmedEnds, blank: &n) }) }
            // 每个题干的空各数各的
            blank = 0
            let owner = path.first == "children" ? body.children?[Int(path[1])!] : path.count == 1 ? body : nil, isMarked = path.last == "stem" && owner?.hasBlanks == true
            let text = found[path]!.map { source($0, blank: &blank, isMarked: isMarked) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            return Change(path: path, text: text, options: nil)
        }
    }

    /// 去掉自动加上的标签：【答案】、（1）、条件①：、A．
    private func unmarked(_ content: [Inline], _ path: BankPaper.Path, isFirst: Bool) -> [Inline] {
        // 完形填空的第一个选项前面还有题号：“1．A．”
        if isFirst, path.last == "text", path.first == "items", let run = content.first?.run, let end = run.text.firstIndex(of: "．"), run.text[..<end].allSatisfy(\.isNumber) {
            return unmarked([.run(String(run.text[run.text.index(after: end)...]), run.mode, run.format)] + content.dropFirst(), Array(path.dropFirst()), isFirst: true)
        }
        guard isFirst, let run = content.first?.run, run.mode == .normal, let key = path.last(where: { Int($0) == nil }) else { return content }
        let names = ["answer": "答案", "solution": "解析", "brief": "简要过程", "sample": "范文"]
        if let name = names[key], let bare = Self.unlabeled(content, name) { return bare }
        let count = path.count, text = run.text
        let marks: Character? = switch key {
        case "answer", "solution", "brief", "sample": "】"
        case "condition_answers", "conditions": "："
        case "text": "．"
        case "statements": text.first
        case "stem" where count > 1: "）"
        default: nil
        }
        guard let mark = marks, let end = text.firstIndex(of: mark), text.distance(from: text.startIndex, to: end) < 9 else { return content }
        return ([.run(String(text[text.index(after: end)...]), run.mode, run.format)] + content.dropFirst()).normalized
    }
}

extension [Inline] {
    /// 去掉末尾的空格和制表符
    var trimmedEnds: [Inline] {
        var out = self
        while let last = out.last, last == .tab || last == .softBreak || last.run.map({ $0.text.allSatisfy(\.isWhitespace) }) == true { out.removeLast() }
        return out
    }
}
