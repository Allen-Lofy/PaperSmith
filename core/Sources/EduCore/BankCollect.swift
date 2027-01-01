import CoreBase

/// 文档里的图形存进题库、标好的试题收进题库
extension BankKit {
    /// 画的图形，或者挪动、缩放过的图片，连同位置和里面的图片整个存成一个文件，取出来还能接着改
    public struct Packed: Codable, Sendable {
        public var papersmith = "figure"
        public var figure: Figure, pictures: [String: Data]
        public init(figure: Figure, pictures: [String: Data] = [:]) { (self.figure, self.pictures) = (figure, pictures) }
    }
    public static func unpacked(_ data: Data) -> Packed? {
        guard data.first == UInt8(ascii: "{") else { return nil }
        return try? JSONDecoder().decode(Packed.self, from: data)
    }

    /// 这张图存进题库的内容。单纯一张图片、又是默认的大小，就存图片本身
    public func asset(_ name: String, in document: Document) -> Data? {
        guard let figure = document.figures[name] else { return nil }
        var inside: [String: Data] = [:]
        for picture in figure.pictures ?? [] { inside[picture.name] = document.pictures[picture.name] }
        let isPlain = figure.shapes.isEmpty && figure.labels.isEmpty && (figure.texts ?? []).isEmpty && figure.offset == nil && figure.links == nil
        if isPlain, let one = figure.pictures?.first, figure.pictures?.count == 1, one.crop == nil, one.transform == nil, let data = inside[one.name], Self.isCommon(data), let size = pixels(data) {
            let page = document.page, room = (page.width - page.left - page.right) * FigureGrid.millimeter
            if abs(figure.width - size[0] * min(72 / 150, room / max(size[0], 1))) < 1 { return data }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(Packed(figure: figure, pictures: inside))
    }
    /// 题库认得的图片：PNG、JPEG、GIF
    private static func isCommon(_ data: Data) -> Bool { [[0x89, 0x50, 0x4E, 0x47], [0xFF, 0xD8, 0xFF], [0x47, 0x49, 0x46, 0x38]].contains { data.starts(with: $0 as [UInt8]) } }

    /// 段落旁边的图改成放在这一段里的浮动图，位置一样
    public static func beside(_ document: inout Document, where isWanted: (String) -> Bool) {
        for i in document.paragraphs.indices {
            guard let name = document.paragraphs[i].figure, isWanted(name), document.figures[name] != nil else { continue }
            (document.figures[name]!.offset, document.figures[name]!.side, document.figures[name]!.wraps) = ([0, 0], .right, true)
            document.paragraphs[i].figure = nil
            document.paragraphs[i].content.insert(.figure(name), at: 0)
        }
    }

    /// 收上来的一道题。文字写法和题库一样，空都标着 {{blank:1}}
    public struct Found: Encodable, Sendable {
        /// 文档里的第几道，从 1 数；一、二、三类；所在大题的标题
        public var number: Int, category: Int, section: String
        public var stem: String, options: [String], answer: String, solution: String
        /// 有答题括号
        public var isChoice: Bool
    }
    public struct Harvest: Encodable, Sendable {
        public var title: String, questions: [Found], pictures: [String: Data]
    }

    /// 把标好的试题收上来。range 不为空时只要碰到的那几道
    public func collect(_ original: Document, in range: ClosedRange<Int>? = nil) -> Harvest {
        var document = original
        Self.beside(&document) { _ in true }
        var out: [Found] = [], section = "", title = "", at: UUID?, blank = 0, number = 0, wanted: Set<UUID>?
        if let range { wanted = Set(document.paragraphs.indices.filter(range.contains).compactMap { document.paragraphs[$0].question?.id }) }
        var pictures: [String: Data] = [:]
        func names(_ content: [Inline]) -> [String] {
            content.flatMap { inline -> [String] in
                switch inline {
                case .figure(let name): [name]
                case .table(let table): table.cells.flatMap { $0.paragraphs.flatMap { names($0.content) } }
                default: []
                }
            }
        }
        for p in document.paragraphs {
            guard let question = p.question else {
                let text = p.content.map(\.plainText).joined().trimmed()
                if [.bigTitle].contains(p.kind), title.isEmpty { title = text }
                if [.heading1, .heading2, .heading3, .smallTitle].contains(p.kind), !text.isEmpty { section = text }
                continue
            }
            if question.id != at { number += 1 }
            let isNew = question.id != at
            at = question.id
            if let wanted, !wanted.contains(question.id) { continue }
            if isNew { out.append(Found(number: number, category: question.category.rawValue, section: section, stem: "", options: [], answer: "", solution: "", isChoice: false)); blank = 0 }
            for name in names(p.content) where pictures[name] == nil { pictures[name] = asset(name, in: document) }
            let n = out.count - 1
            func join(_ old: String, _ new: String) -> String { old.isEmpty ? new : new.isEmpty ? old : old + "\n\n" + new }
            if p.content.contains(where: { if case .choice = $0 { true } else { false } }) { out[n].isChoice = true }
            var none = 0
            switch p.kind {
            case .answer: out[n].answer = join(out[n].answer, source(Self.unlabeled(p.content, "答案") ?? p.content, blank: &none, isMarked: false))
            case .analysis, .special: out[n].solution = join(out[n].solution, source(Self.unlabeled(p.content, "解析") ?? p.content, blank: &none, isMarked: false))
            case .space: break
            default:
                let parts = p.content.split(separator: .option, omittingEmptySubsequences: false).map(Array.init)
                out[n].stem = join(out[n].stem, source(parts[0].trimmedEnds, blank: &blank))
                out[n].options += parts.dropFirst().map { source($0.trimmedEnds, blank: &none, isMarked: false) }
            }
        }
        return Harvest(title: title, questions: out, pictures: pictures)
    }
}
