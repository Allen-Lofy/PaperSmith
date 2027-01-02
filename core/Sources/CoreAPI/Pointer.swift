import CoreBase
import EduCore
import EduLayout
import EduSketch
import GeoKernel

// 鼠标、标尺、导航栏用到的查询和动作。坐标都是页面坐标，单位磅

/// 几个数写成一串，用空格隔开
private func numbers(_ text: String) -> [Double] { text.split(separator: " ").compactMap { Double($0) } }

extension Editor {
    // MARK: 鼠标下面是什么

    /// column 是附近的表格竖线；label 表示在题号标签、标题装饰的编号上；answers 是点中的答题括号可以改成哪些，中间的空名字是分隔
    private struct Spot: Encodable {
        struct Answer: Encodable { var title: String, isOn: Bool }
        var inMargin: Bool, label: Bool?, column: Double?, answers: [Answer]?
    }
    /// value 是“页 x y 容差”
    func spot(_ value: String) -> Data? {
        let n = numbers(value)
        guard n.count == 4, layout.pages.indices.contains(Int(n[0])) else { return nil }
        let page = Int(n[0]), p = CGPoint(x: n[1], y: n[2])
        return json(Spot(inMargin: p.x < layout.pages[page].content.minX - 2, label: isOnLabel(p, page: page) ? true : nil, column: layout.columnLine(at: p, page: page, slack: n[3]).map { Double($0.x) },
                         answers: answerBox(page: page, at: p).map { caret in answerChoices(at: caret).map { .init(title: $0.title, isOn: $0.isOn) } }))
    }

    /// 段落第一行的编号带着装饰，而且点在文字左边
    private func isOnLabel(_ p: CGPoint, page: Int) -> Bool {
        layout.pages[page].lines.contains { line in
            guard line.frame.minY <= p.y, p.y <= line.frame.maxY, document.paragraphs.indices.contains(line.paragraph) else { return false }
            let style = document.paragraphs[line.paragraph].style, start = line.origin > 0 ? line.origin : layout.pages[page].content.minX
            guard style.ornament != nil, let text = line.spots.map(\.x).min(), (start - 2..<text).contains(p.x) else { return false }
            return layout.firstLine(of: line.paragraph).map { $0.page == page && $0.line.frame == line.frame } ?? false
        }
    }

    /// 拖动表格竖线。value 是“页 x y 容差 移动多少”，前四个和按下时一样
    func moveColumn(_ value: String) -> Bool {
        let n = numbers(value)
        guard n.count == 5, let line = layout.columnLine(at: CGPoint(x: n[1], y: n[2]), page: Int(n[0]), slack: n[3]) else { return false }
        change { document, _ in document.updateTable(at: line.place) { $0.moveColumnLine(line.index, by: n[4] / line.scale) } }
        return true
    }

    // MARK: 点答题括号改答案

    /// 点中了哪个答题括号，返回它前面的位置
    private func answerBox(page: Int, at p: CGPoint) -> Caret? {
        guard let caret = layout.caret(at: p, page: page) else { return nil }
        return [caret, caret.at(caret.offset - 1)].first { c in
            c.offset >= 0 && answer(at: c) != nil && layout.rects(of: CaretRange(c, c.at(c.offset + 1)), page: page).contains { $0.insetBy(dx: 3, dy: 0).contains(p) }
        }
    }
    private func answer(at caret: Caret) -> String? { if case .choice(let answer)? = document.list(at: caret).unit(at: caret.offset) { answer } else { nil } }

    /// 字母可以多选，对错和字母可以互换。还没有写选项时按四个
    private func answerChoices(at caret: Caret) -> [(title: String, new: String, isOn: Bool)] {
        let now = answer(at: caret) ?? "", range = document.questionRange(at: caret.paragraph) ?? caret.paragraph...caret.paragraph
        let count = document.paragraphs[range].filter { $0.kind == .options }.flatMap(\.content).count { $0 == .option }
        let letters = (0..<min(max(count == 0 ? 4 : count, 1), 26)).map { String(UnicodeScalar(UInt8(65 + $0))) }
        let old = Set(now.filter { $0.isASCII && $0.isUppercase }.map(String.init))
        return letters.map { ($0, old.symmetricDifference([$0]).sorted().joined(), now.contains($0)) } + [("", now, false)]
            + ["√", "×"].map { ($0, $0, now == $0) } + [("", now, false), ("不写答案", "", now.isEmpty)]
    }
    /// value 是“页 x y 第几项”
    func setAnswer(_ value: String) -> Bool {
        let n = numbers(value)
        guard n.count == 4, let caret = answerBox(page: Int(n[0]), at: CGPoint(x: n[1], y: n[2])) else { return false }
        let choices = answerChoices(at: caret)
        guard choices.indices.contains(Int(n[3])) else { return false }
        edit { document, _ in
            document.paragraphs[caret.paragraph].content.updateList(at: caret.path) { $0 = $0.replacing(caret.offset..<caret.offset + 1, with: [.choice(choices[Int(n[3])].new)]) }
            return CaretSelection(caret.at(caret.offset + 1))
        }
        return true
    }

    // MARK: 标尺

    private struct Ruler: Encodable {
        struct Stop: Encodable { var x: Double, kind: Int }
        /// 每页版心的范围：左、右、上、下
        var pages: [[Double]]
        /// 当前栏的左边界，制表位从这里算起
        var column: Double, stops: [Stop], kind: Int, kinds: [String]
    }
    var ruler: Data? {
        let kinds = TabStop.Kind.allCases, first = layout.firstLine(of: selection.lowerBound)
        return json(Ruler(pages: layout.pages.map { [$0.content.minX, $0.content.maxX, $0.content.minY, $0.content.maxY].map { Double($0) } }, column: rulerOrigin(first?.line.origin),
                          stops: paragraph.style.tabs.map { .init(x: $0.position * pointsPerMM, kind: kinds.firstIndex(of: $0.kind)!) }, kind: kinds.firstIndex(of: tabKind)!, kinds: kinds.map(\.title)))
    }
    private func rulerOrigin(_ origin: CGFloat?) -> Double { origin.flatMap { $0 > 0 ? Double($0) : nil } ?? Double(layout.content.minX) }

    /// 标尺上的动作。位置从当前栏的左边界算，单位磅，落在四分之一毫米上
    func setRuler(_ name: String, _ value: String) -> Bool {
        let n = numbers(value), tabs = paragraph.style.tabs
        func position(_ x: Double) -> Double { max((x / pointsPerMM * 4).rounded() / 4, 0.25) }
        switch name {
        case "kind":
            guard let i = Int(value), TabStop.Kind.allCases.indices.contains(i) else { return false }
            tabKind = TabStop.Kind.allCases[i]
            say("点横标尺放置\(tabKind.title)制表位")
        case "add":
            guard n.count == 1, n[0] > 0 else { return false }
            addTab(TabStop(position(n[0]), tabKind))
        case "move":
            guard n.count == 2, tabs.indices.contains(Int(n[0])) else { return false }
            let old = tabs[Int(n[0])]
            var new = old
            new.position = position(n[1])
            // 不越过别的制表位，拖动时第几个才不会变
            guard new != old, !tabs.contains(where: { $0 != old && ($0.position - old.position) * ($0.position - new.position) <= 0 }) else { return true }
            replaceTab(old, with: new, merging: "tab.move")
        case "remove":
            guard n.count == 1, tabs.indices.contains(Int(n[0])) else { return false }
            let old = tabs[Int(n[0])]
            changeTabs { $0.removeAll { $0 == old } }
        default: return false
        }
        return true
    }

    // MARK: 导航

    private struct Outline: Encodable {
        struct Entry: Encodable { var title: String, depth: Int, category: Int?, isBig: Bool, isOn: Bool, paragraph: Int, score: Double?, source: String? }
        var entries: [Entry], shown: [Bool], names: [String]
    }
    func outline(showing shown: Set<QuestionClass>, hasScores: Bool = false) -> Data? {
        let scores = hasScores ? document.scores() : [:]
        let places = Dictionary(document.paragraphs.enumerated().map { ($1.id, $0) }) { a, _ in a }, here = paragraph
        let entries = document.outline(showing: shown).map { e in
            let i = places[e.id] ?? 0, ref = document.paragraphs[i].question, question = ref?.id
            return Outline.Entry(title: e.title, depth: e.depth, category: e.category?.rawValue, isBig: e.isBigTitle, isOn: e.id == here.id || question != nil && question == here.question?.id, paragraph: i, score: question.flatMap { scores[$0] }, source: hasScores ? ref?.source : nil)
        }
        return json(Outline(entries: entries, shown: QuestionClass.allCases.map(shown.contains), names: QuestionClass.allCases.map(\.title)))
    }
    /// 输出成 PDF 时的书签：各级标题，第几页、离上边多远。和导航不同，大标题下面的标题算它的下一层（EE-05-14）。
    /// 试题不列（自定规则，EE 没有演示）
    var bookmarks: Data? {
        struct Mark: Encodable { var title: String, depth: Int, page: Int, y: Double }
        let layout = outputLayout, document = layout.document
        let titles = Dictionary(document.outline(showing: []).map { ($0.id, $0.title) }) { a, _ in a }
        return json(document.headings().compactMap { i, depth -> Mark? in
            guard let title = titles[document.paragraphs[i].id]?.trimmed(), !title.isEmpty, let (page, line) = layout.firstLine(of: i) else { return nil }
            return Mark(title: title, depth: depth, page: page, y: line.frame.minY)
        })
    }
    /// 跳到第几段，或者显示、隐藏一类试题
    func setOutline(_ name: String, _ value: String) -> Bool {
        guard let i = Int(value) else { return false }
        switch name {
        case "go":
            guard document.paragraphs.indices.contains(i) else { return false }
            select(CaretSelection(document.start(of: i)))
        case "toggle":
            guard let category = QuestionClass(rawValue: i) else { return false }
            outlineCategories.formSymmetricDifference([category])
        default: return false
        }
        return true
    }

    // MARK: 状态栏

    private struct Status: Encodable { var paper: String, category: Int?, kind: String, place: String, notes: [String], edition: String }
    var status: Data? {
        let p = paragraph, item = p.item == .none ? "" : "　" + p.item.title
        return json(Status(paper: document.page.name, category: p.question?.category.rawValue, kind: (p.question.map { $0.category.title + "　" } ?? "") + p.kind.title,
                           place: "第 \(selection.lowerBound + 1) 段" + (selection.count > 1 ? "，共选 \(selection.count) 段" : "") + (p.level > 0 ? "　级别 \(p.level)" : "") + item, notes: notes, edition: document.edition.title))
    }

    // MARK: 插入图片

    /// 图片放在光标处；正在画图时放进画布。value 是“每英寸点数 图片文件的 base64”。大图缩到栏宽以内
    func insertPicture(_ value: String) -> Bool {
        let part = value.split(separator: " ", maxSplits: 1)
        guard part.count == 2, let dpi = Double(part[0]), let data = Data(base64Encoded: String(part[1])) else { return false }
        // GeoSketch 导出、拷贝的 PNG 里带着图形，还原成可以编辑的
        if let sketch = PNGMetadata.extract(keyword: "GeoSketch", from: data).flatMap(Sketch.init(fragment:)) { return insert(sketch) }
        var size: [Double], note: String?
        if Metafile.recognizes(data) {
            guard let image = Metafile.decode(data, map: Settings.shared.map, note: { note = $0 }) else { say(note ?? "读不出这张图片"); return false }
            size = [image.size.width, image.size.height]
        } else {
            guard let pixels = Host.services.pixels(of: data), pixels.width > 0, pixels.height > 0 else { say("读不出这张图片"); return false }
            size = [Double(pixels.width), Double(pixels.height)].map { $0 * 72 / max(dpi, 72) }
        }
        let inside = activePlace, room = inside.map { [Double($0.frame.width), Double($0.frame.height)] } ?? [columnRoom, Double(layout.content.height) * 0.6]
        let scale = min(1, room[0] / size[0], room[1] / size[1]), name = freeFigureName, key = name.swapping("图", for: "图片-")
        size = size.map { $0 * scale }
        let picture = Figure.Picture(name: key, frame: [0, 0] + size)
        if inside != nil {
            keep(key, data)
            add([.picture(picture)])
        } else {
            edit { document, selection in
                document.pictures[key] = data
                var figure = Figure(width: size[0], height: size[1])
                figure.pictures = [picture]
                document.figures[name] = figure
                return CaretSelection(document.insert([.figure(name)], at: document.clear(selection)))
            }
        }
        if let note { say(note) }
        return true
    }
}

/// 导出前选版本，并列出学生卷里自动去不掉的答案，避免把答案发出去
final class ExportSheet: Sheet {
    private let kind: String, editions: [Edition]
    private var edition: Edition
    init(_ e: Editor, _ kind: String) {
        let current = e.document.edition, presets = Edition.presets.map(current.switched)
        (self.kind, edition) = (kind, current)
        // 自己选过显示内容的，把现在的样子也列上
        editions = presets.contains(current) ? presets : [current] + presets
    }
    override func build(_ form: Form, _ e: Editor) {
        func count(_ kind: ParagraphKind) -> Int { e.document.paragraphs.count { $0.kind == kind } }
        (form.title, form.width) = (kind == "pdf" ? "导出 PDF" : "导出 Word", 420)
        form.group("版本") {
            for item in editions {
                let detail = item.isTeacher ? "含 \(count(.answer)) 段答案、\(count(.analysis)) 段解析" : item.isStudent ? "不含答案和解析" : "答案\(item.answers.title)，解析\(item.analysis.title)"
                form.card(item.title, detail: detail, isPicked: item == edition) { self.edition = item }
            }
        }
        let concerns = edition.hidesAnswers ? Settings.shared.studentCheck?.concerns(in: e.document, edition: edition) ?? [] : []
        if !concerns.isEmpty { form.group("可能还有答案") { for c in concerns { form.notice(c) } } }
        form.footer([.init("取消") { e.sheet = nil }])
        form.footer(form.system(concerns.isEmpty ? "选择位置…" : "仍然导出…", command: "export:\(kind):（\(edition.title)）", isMain: true) { _ in e.sheet = nil })
        e.exportEdition = edition
    }
}
