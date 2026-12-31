import CoreBase
/// 保存在磁盘上的文档：带版本号的 JSON，文字和公式写成标记，别的程序也能读写。
///
/// 样式和样式表里的登记相同时不重复写。写不成标记的内容另存 content，保证存取前后一致。
/// 以后改格式：加可选字段不用升版本；含义变了才把 version 加一，并在读取时转换旧版。
public struct DocumentFile: Codable {
    public static let format = "edueditor"
    public static let currentVersion = 1
    public static let fileExtension = "edudoc"

    public enum Failure: LocalizedError {
        case notDocument, newerVersion(Int), damaged(String)
        public var errorDescription: String? {
            switch self {
            case .notDocument: "这不是 PaperSmith 文档"
            case .damaged(let place): "文件内容有误，位置：\(place)"
            case .newerVersion(let v): "文件由更新的版本创建（格式 \(v)），请先更新 PaperSmith"
            }
        }
    }

    struct Question: Codable {
        var id: UUID
        var `class`: QuestionClass
        var breaksAfter: Bool?
        var answerSpace: Double?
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
    }

    private struct Header: Decodable { var format: String; var version: Int }

    var format = Self.format
    var version = Self.currentVersion
    var name: String
    var page: PageSetup
    var styles: ParagraphStyleTable
    var paragraphs: [Item]
    var figures: [String: Figure]?
    var pictures: [String: Data]?
    var sections: [String: PageSection]?
    var edition: Edition?
    /// 从 .wsd 打开的文档带着原文件，以后仍能写回 .wsd
    var wsd: Data?

    /// figures 是文档引用、但还没有随文档保存的内置配图。
    public init(_ document: Document, markup: Markup, figures shared: [String: Figure] = [:]) {
        name = document.name
        page = document.page
        styles = document.styles
        paragraphs = document.paragraphs.map { p in
            Item(id: document.source == nil ? nil : p.id, kind: p.kind, text: markup.source(of: p.content),
                 level: p.level == 0 ? nil : p.level,
                 item: p.item == .none ? nil : p.item,
                 question: p.question.map {
                     Question(id: $0.id, class: $0.category, breaksAfter: $0.breaksAfter ? true : nil, answerSpace: $0.answerSpace == 0 ? nil : $0.answerSpace)
                 },
                 columns: p.optionColumns, startsPage: p.startsPage ? true : nil, startsColumn: p.startsColumn ? true : nil, keepsNext: p.keepsNext ? true : nil, section: p.section, figure: p.figure, start: p.startNumber,
                 style: document.styles.definition(for: p.feature)?.style == p.style ? nil : p.style,
                 content: markup.canWrite(p.content) ? nil : p.content)
        }
        let used = document.usedFigures
        pictures = document.pictures.isEmpty ? nil : document.pictures
        sections = document.sections.isEmpty ? nil : document.sections
        edition = document.edition == .all ? nil : document.edition
        wsd = document.source?.data
        figures = shared.merging(document.figures) { $1 }.filter { used.contains($0.key) }
    }

    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// map 用来重新读出文档里带的 .wsd 原文件；不给或读不出时，文档照样能打开，只是不能再写回 .wsd。
    public static func read(_ data: Data, markup: Markup, map: WsdMap? = nil) throws -> Document {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.format == format else { throw Failure.notDocument }
        guard header.version <= currentVersion else { throw Failure.newerVersion(header.version) }
        let file: DocumentFile
        do { file = try decoder.decode(DocumentFile.self, from: data) } catch let error as DecodingError { throw Failure.damaged(error.place) }
        var document = Document(name: file.name, styles: file.styles)
        document.page = file.page
        document.figures = file.figures ?? [:]
        document.pictures = file.pictures ?? [:]
        document.sections = file.sections ?? [:]
        document.edition = file.edition ?? .all
        document.paragraphs = file.paragraphs.map { item in
            var p = Paragraph(kind: item.kind, content: item.content ?? markup.parse(item.text).normalized, style: ParagraphStyle())
            if let id = item.id { p.id = id }
            p.level = item.level ?? 0
            p.item = item.item ?? .none
            if let q = item.question {
                var ref = QuestionRef(id: q.id, category: q.class)
                ref.breaksAfter = q.breaksAfter ?? false
                ref.answerSpace = q.answerSpace ?? 0
                p.question = ref
            }
            p.optionColumns = item.columns
            p.startsPage = item.startsPage ?? false
            p.startsColumn = item.startsColumn ?? false
            p.keepsNext = item.keepsNext ?? false
            p.section = item.section
            p.figure = item.figure
            p.startNumber = item.start
            p.style = item.style ?? file.styles.resolve(p.feature)
            return p
        }
        if let map, let original = file.wsd {
            document.source = try? Document.wsd(original, name: file.name, map: map).source
            // 原件里的图在这里改不了，一律重新读。旧版本存的位置算法不同，照用会被当成改过
            document.figures.merge(document.source?.figures ?? [:]) { $1 }
        }
        // 编辑区至少要有一段可以放光标
        if document.paragraphs.isEmpty {
            document.paragraphs = [Paragraph(kind: .body, content: [], style: file.styles.resolve(StyleFeature(kind: .body)))]
        }
        return document
    }
}

extension Document {
    /// 正文、表格和公式里引用到的配图名。
    public var usedFigures: Set<String> {
        var names: Set<String> = []
        func collect(_ content: [Inline]) {
            for inline in content {
                if case .figure(let name) = inline { names.insert(name) }
                inline.groups.forEach(collect)
            }
        }
        for p in paragraphs {
            if let name = p.figure { names.insert(name) }
            collect(p.content)
            if let name = p.section, let section = sections[name] { names.formUnion(section.names) }
        }
        for p in sections.values.flatMap(\.tables).flatMap(\.cells).flatMap(\.paragraphs) { collect(p.content) }
        return names
    }
}

private extension DecodingError {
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
