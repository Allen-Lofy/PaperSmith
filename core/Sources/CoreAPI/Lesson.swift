import CoreBase
import EduCore

struct Lesson: Decodable {
    struct Block: Decodable {
        struct Questions: Decodable { var kind: String, count: Int, points: Double? }
        struct Blank: Decodable { var answer: String? }
        var title: String, hint: String?, text: String?, lines: Int?, questions: [Questions]?, blanks: [Blank]?
    }
    var id: String, title: String, group: String, note: String, heading: String, subtitle: String?
    var blocks: [Block]

    func fragment(_ settings: Settings) -> Document.Fragment {
        let kit = settings.bankKit
        var paragraphs: [Paragraph] = []
        func add(_ kind: ParagraphKind, _ content: [Inline], item: ItemKind = .none) {
            var p = Paragraph(kind: kind, content: content, style: ParagraphStyle())
            p.item = item
            p.style = kit.styles.resolve(p.feature)
            paragraphs.append(p)
        }
        add(.bigTitle, [])
        if let subtitle, !subtitle.isEmpty { add(.subtitle, [.text(subtitle, .normal)]) }
        for block in blocks {
            let questions = (block.questions ?? []).flatMap { q -> [(Document.Fragment, Double)] in
                guard q.count > 0, let start = settings.starts.first(where: { $0.id == q.kind }) else { return [] }
                return (0..<q.count).compactMap { _ in Editor.fresh(start).map { ($0, q.points ?? 0) } }
            }
            let scores = questions.map(\.1)
            add(.heading1, [.text(block.title + ScoreText.note(scores), .normal)], item: group == "试卷" ? .number : .none)
            if let text = block.text {
                for content in kit.textWithBlanks(text, answers: (block.blanks ?? []).map(\.answer)) { add(.body, content) }
            }
            for _ in 0..<max(0, block.lines ?? 0) { add(.body, []) }
            for (fresh, score) in questions {
                var part = fresh.paragraphs
                part[0].item = .number
                // 各用一个编号级别，例题和变式不占普通题号。
                switch block.title {
                case "例题": (part[0].level, part[0].style.numberFormat.prefix) = (1, "例")
                case "变式": (part[0].level, part[0].style.numberFormat.prefix) = (2, "变式")
                default: break
                }
                let lead = ScoreText.lead(score, among: scores, hasHeading: true)
                if !lead.isEmpty { part[0].content.insert(.text(lead, .normal), at: 0) }
                paragraphs += part
            }
        }
        return Document.Fragment(paragraphs)
    }
}

struct StoredLesson: Stored {
    static let folder = "学案和试卷"
    var name: String, fragment: Document.Fragment
}

extension Editor {
    func insertLesson(_ fragment: Document.Fragment) {
        guard !fragment.paragraphs.isEmpty else { return }
        let blank = query("blank") != nil
        edit { document, selection in
            let head = selection.head.paragraph
            let at = blank ? 0 : (document.questionRange(at: head)?.upperBound ?? head) + 1
            var refs: [UUID: QuestionRef] = [:]
            let paragraphs = document.adopt(fragment).map { source in
                var p = source
                (p.id, p.section) = (UUID(), nil)
                if var ref = source.question {
                    let old = ref.id
                    ref.id = refs[old]?.id ?? UUID()
                    refs[old] = ref
                    p.question = ref
                }
                p.style = document.styles.resolve(p.feature)
                if p.item == .label { p.style.numberFormat = source.style.numberFormat }
                if p.kind == .questionTitle, !source.style.numberFormat.prefix.isEmpty {
                    p.style.numberFormat.prefix = source.style.numberFormat.prefix
                }
                return p
            }
            document.paragraphs.replaceSubrange(at..<(blank ? 1 : at), with: paragraphs)
            // 题型不同的题接着编；同一类能自动接上的地方仍用自动编号。
            var next = 1, last: [StyleFeature: Int] = [:]
            let before = document.numbers()
            for i in 0..<(at + paragraphs.count) {
                let p = document.paragraphs[i], feature = p.feature
                guard p.kind == .questionTitle, p.item == .number else { continue }
                guard i >= at else {
                    if let n = before[p.id]?.value {
                        last[feature] = n
                        if p.level == 0 { next = n + 1 }
                    }
                    continue
                }
                if p.level == 0, p.startNumber == nil {
                    if (last[feature] ?? 0) + 1 != next || !p.continuesNumber { document.paragraphs[i].startNumber = next }
                    last[feature] = next
                    next += 1
                } else if p.level == 0, let start = p.startNumber {
                    last[feature] = start
                    next = start + 1
                }
            }
            lessonRanges[paragraphs[0].id] = paragraphs[paragraphs.count - 1].id
            return CaretSelection(document.stemStart(of: at))
        }
    }
}

extension Settings {
    struct Lessons: Decodable { var templates: [Lesson] }

    /// 提示按当前文档的标题和空段计算。
    func lessonFields(in document: Document) -> (hints: [Int: String], bodies: Set<Int>, sections: [Int: Lesson]) {
        guard !lessons.isEmpty else { return ([:], [], [:]) }
        var hints: [Int: String] = [:], bodies: Set<Int> = [], sections: [Int: Lesson] = [:]
        var title: Int?, block: Lesson.Block?, isFirstHeading = true, isFirstBlank = true
        for (i, p) in document.paragraphs.enumerated() {
            if p.kind == .bigTitle {
                (title, block, isFirstHeading) = (i, nil, true)
            } else if p.question == nil, p.kind.isTitleLike {
                if p.kind == .subtitle { block = nil; continue }
                let name = p.plainText
                if isFirstHeading, let title {
                    let matches = lessons.filter { lesson in
                        guard let first = lesson.blocks.first else { return false }
                        return name == first.title || name.hasPrefix(first.title + "（")
                    }
                    // 排在后面的各个标题也吻合时，优先选这一份。
                    let headings = matches.count > 1
                        ? document.paragraphs[i...].prefix { $0.kind != .bigTitle }.filter { $0.question == nil && $0.kind.isTitleLike }
                        : []
                    if let lesson = matches.max(by: { a, b in
                        func count(_ lesson: Lesson) -> Int {
                            zip(lesson.blocks, headings).prefix { $1.plainText == $0.title || $1.plainText.hasPrefix($0.title + "（") }.count
                        }
                        return count(a) < count(b)
                    }) {
                        sections[title] = lesson
                        let heading = document.paragraphs[title]
                        if heading.content.isEmpty, heading.figure == nil, !lesson.heading.isEmpty { hints[title] = lesson.heading }
                    }
                }
                let preferred = title.flatMap { sections[$0]?.blocks } ?? []
                block = (preferred + lessons.flatMap(\.blocks)).first { $0.title == name && ($0.hint != nil || ($0.lines ?? 0) > 0) }
                (isFirstHeading, isFirstBlank) = (false, true)
            } else if let block, p.kind == .body, p.question == nil, p.content.isEmpty, p.figure == nil {
                bodies.insert(i)
                if isFirstBlank, let hint = block.hint, !hint.isEmpty { hints[i] = hint }
                isFirstBlank = false
            }
        }
        return (hints, bodies, sections)
    }
}

extension Editor {
    /// 先找同一题里的空，再沿模板往下找；光标在公式里时仍按公式的走法。
    func nextWritingBlank(after caret: Caret) -> Caret? {
        if let next = document.nextBlank(after: caret) { return next }
        guard caret.path.isEmpty, caret.paragraph + 1 < document.paragraphs.count else { return nil }
        let fields = Settings.shared.lessonFields(in: document)
        let start = document.paragraphs[...caret.paragraph].lastIndex { $0.kind == .bigTitle }
        let active = document.paragraphs[...caret.paragraph].indices.reversed().compactMap { i -> Int? in
            guard let id = lessonRanges[document.paragraphs[i].id],
                  let end = document.paragraphs[caret.paragraph...].firstIndex(where: { $0.id == id }) else { return nil }
            return end
        }.first
        guard active != nil || start.flatMap({ fields.sections[$0] }) != nil || fields.bodies.contains(caret.paragraph) else { return nil }
        let end = active.map { $0 + 1 } ?? document.paragraphs[(caret.paragraph + 1)...].firstIndex { $0.kind == .bigTitle } ?? document.paragraphs.count
        guard end > caret.paragraph + 1 else { return nil }
        for i in (caret.paragraph + 1)..<end {
            if fields.bodies.contains(i) || fields.hints[i] != nil { return document.start(of: i) }
            if let blank = document.blanks(in: i).first { return Caret(paragraph: i, offset: blank.offset) }
        }
        return nil
    }
}
