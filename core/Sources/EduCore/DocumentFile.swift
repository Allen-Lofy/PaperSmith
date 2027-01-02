import CoreBase
/// 保存在磁盘上的文档。写成文字的规则在 DocumentText.swift；第 1 版是这个类型直接写成的 JSON，只读不写。
///
/// 样式和样式表里的登记相同时不重复写。写不成标记的内容另存 content，保证存取前后一致。
public struct DocumentFile: Codable {
    public static let format = "edueditor"
    /// JSON 写法的版本
    static let jsonVersion = 1
    public static let fileExtension = "edudoc"

    public enum Failure: LocalizedError {
        case notDocument, newerVersion(Int), damaged(String)
        public var errorDescription: String? {
            switch self {
            case .notDocument: "文件坏了，或者不是能打开的文档"
            case .damaged(let place): "文件内容有误，位置：\(place)"
            case .newerVersion(let v): "文件由更新的版本创建（格式 \(v)），请先更新 EduPaper"
            }
        }
    }

    struct Question: Codable {
        var id: UUID
        var `class`: QuestionClass
        var breaksAfter: Bool?
        var answerSpace: Double?
        var source: String?
    }

    struct Item: Codable {
        /// 只有从 .wsd 打开的文档才写，用来找到原文件里的那一段
        var id: UUID?
        var kind: ParagraphKind
        var text: String
        var level: Int?
        var item: ItemKind?
        var question: Question?
        var columns: Int?
        var startsPage: Bool?
        var startsColumn: Bool?
        var keepsNext: Bool?
        var section: String?
        var figure: String?
        var start: Int?
        var style: ParagraphStyle?
        var content: [Inline]?
        var play: PlayRule?
        /// 样式表里的一条不属于哪道题，只有类别。不写进 JSON
        var category: QuestionClass?
        private enum CodingKeys: String, CodingKey { case id, kind, text, level, item, question, columns, startsPage, startsColumn, keepsNext, section, figure, start, style, content, play }

        init(kind: ParagraphKind, text: String) { (self.kind, self.text) = (kind, text) }

        var feature: StyleFeature { StyleFeature(kind: kind, level: level ?? 0, item: item ?? .none, category: question?.class ?? category) }
    }

    private struct Header: Decodable { var format: String; var version: Int }

    var format = Self.format
    var version = Self.jsonVersion
    var name: String
    var page: PageSetup
    var styles: ParagraphStyleTable
    var paragraphs: [Item]
    var figures: [String: Figure]?
    var pictures: [String: Data]?
    var sections: [String: PageSection]?
    var edition: Edition?
    var playback: Playback?
    /// 和默认的（带着 .wsd 原文件时，和原文件的）一样时不写
    var mathLook: MathLook?
    /// 从 .wsd 打开的文档带着原文件，以后仍能写回 .wsd
    var wsd: Data?

    /// figures 是文档引用、但还没有随文档保存的内置配图。
    public init(_ document: Document, markup: Markup, figures shared: [String: Figure] = [:]) {
        name = document.name
        page = document.page
        styles = document.styles
        paragraphs = document.paragraphs.map { Item($0, styles: document.styles, markup: markup, keepsID: document.source != nil) }
        let used = document.usedFigures
        pictures = document.pictures.isEmpty ? nil : document.pictures
        sections = document.sections.isEmpty ? nil : document.sections
        edition = document.edition == .all ? nil : document.edition
        playback = document.playback
        mathLook = document.mathLook == document.source?.mathLook ?? MathLook() ? nil : document.mathLook
        wsd = document.source?.data
        figures = shared.merging(document.figures) { $1 }.filter { used.contains($0.key) }
    }

    init(name: String, page: PageSetup, styles: ParagraphStyleTable, paragraphs: [Item], figures: [String: Figure]?, pictures: [String: Data]?, sections: [String: PageSection]?, edition: Edition?, playback: Playback?, mathLook: MathLook?, wsd: Data?) {
        (self.name, self.page, self.styles, self.paragraphs, self.figures) = (name, page, styles, paragraphs, figures)
        (self.pictures, self.sections, self.edition, self.playback, self.mathLook, self.wsd) = (pictures, sections, edition, playback, mathLook, wsd)
    }

    public func data(markup: Markup) throws -> Data { try DocumentText.write(self, markup: markup) }

    /// map 用来重新读出文档里带的 .wsd 原文件；不给或读不出时，文档照样能打开，只是不能再写回 .wsd。
    public static func read(_ data: Data, markup: Markup, map: WsdMap? = nil) throws -> Document {
        let file: DocumentFile
        if DocumentText.recognizes(data) { file = try DocumentText.read(data, markup: markup) } else {
            let decoder = JSONDecoder()
            guard let header = try? decoder.decode(Header.self, from: data), header.format == format else { throw Failure.notDocument }
            guard header.version <= jsonVersion else { throw Failure.newerVersion(header.version) }
            do { file = try decoder.decode(DocumentFile.self, from: data) } catch let error as DecodingError { throw Failure.damaged(error.place) }
        }
        var document = Document(name: file.name, styles: file.styles)
        document.page = file.page
        document.figures = file.figures ?? [:]
        document.pictures = file.pictures ?? [:]
        document.sections = file.sections ?? [:]
        document.edition = file.edition ?? .all
        document.playback = file.playback
        document.paragraphs = file.paragraphs.map { $0.paragraph(styles: file.styles, markup: markup) }
        if let map, let original = file.wsd {
            document.source = try? Document.wsd(original, name: file.name, map: map).source
            // 原件里的图在这里改不了，一律重新读。旧版本存的位置算法不同，照用会被当成改过
            document.figures.merge(document.source?.figures ?? [:]) { $1 }
        }
        document.mathLook = file.mathLook ?? document.source?.mathLook ?? MathLook()
        // 编辑区至少要有一段可以放光标
        if document.paragraphs.isEmpty {
            document.paragraphs = [Paragraph(kind: .body, content: [], style: file.styles.resolve(StyleFeature(kind: .body)))]
        }
        return document
    }
}

extension DocumentFile.Item {
    init(_ p: Paragraph, styles: ParagraphStyleTable, markup: Markup, keepsID: Bool) {
        self.init(kind: p.kind, text: markup.source(of: p.content))
        id = keepsID ? p.id : nil
        level = p.level == 0 ? nil : p.level
        item = p.item == .none ? nil : p.item
        question = p.question.map { .init(id: $0.id, class: $0.category, breaksAfter: $0.breaksAfter ? true : nil, answerSpace: $0.answerSpace == 0 ? nil : $0.answerSpace, source: $0.source) }
        (columns, start, section, figure) = (p.optionColumns, p.startNumber, p.section, p.figure)
        (startsPage, startsColumn, keepsNext) = (p.startsPage ? true : nil, p.startsColumn ? true : nil, p.keepsNext ? true : nil)
        style = styles.definition(for: p.feature)?.style == p.style ? nil : p.style
        content = markup.canWrite(p.content) ? nil : p.content
        play = p.play
    }

    func paragraph(styles: ParagraphStyleTable, markup: Markup) -> Paragraph {
        var p = Paragraph(kind: kind, content: content ?? markup.parse(text).normalized, style: ParagraphStyle())
        if let id { p.id = id }
        (p.level, p.item) = (level ?? 0, item ?? .none)
        if let q = question {
            var ref = QuestionRef(id: q.id, category: q.class)
            (ref.breaksAfter, ref.answerSpace, ref.source) = (q.breaksAfter ?? false, q.answerSpace ?? 0, q.source)
            p.question = ref
        }
        (p.optionColumns, p.startNumber, p.section, p.figure) = (columns, start, section, figure)
        (p.startsPage, p.startsColumn, p.keepsNext) = (startsPage ?? false, startsColumn ?? false, keepsNext ?? false)
        p.style = style ?? styles.resolve(p.feature)
        p.play = play
        return p
    }
}

extension Paragraph {
    /// 这一段里用到的配图名，包括表格和公式里的
    public var figureNames: Set<String> {
        var names = Set(figure.map { [$0] } ?? [])
        func collect(_ content: [Inline]) {
            for inline in content {
                if case .figure(let name) = inline { names.insert(name) }
                inline.groups.forEach(collect)
            }
        }
        collect(content)
        return names
    }
}

extension Document {
    /// 正文、表格和公式里引用到的配图名。
    public var usedFigures: Set<String> {
        var names: Set<String> = []
        for p in paragraphs {
            names.formUnion(p.figureNames)
            if let name = p.section, let section = sections[name] { names.formUnion(section.names) }
        }
        for p in sections.values.flatMap(\.tables).flatMap(\.cells).flatMap(\.paragraphs) { names.formUnion(p.figureNames) }
        return names
    }
}

extension DecodingError {
    /// 出错的字段，例如 paragraphs 第 3 项 kind。
    var place: String {
        let (path, missing): ([CodingKey], CodingKey?) = switch self {
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): (c.codingPath, nil)
        case .keyNotFound(let key, let c): (c.codingPath, key)
        @unknown default: ([], nil)
        }
        let text = path.map { key in key.intValue.map { "第 \($0 + 1) 项" } ?? key.stringValue }.joined(separator: " ")
        return missing.map { "\(text) 缺少 \($0.stringValue)" } ?? (text.isEmpty ? "文件开头" : text)
    }
}
