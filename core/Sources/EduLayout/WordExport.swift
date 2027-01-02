import CoreBase
import EduCore

/// Word 导出里要量尺寸、画配图的部分。文件内容由 EduCore 写。
public extension LayoutEngine {
    func docx(_ original: Document, edition: Edition? = nil, map: WordMap = WordMap()) -> (data: Data, notes: [String]) {
        let edition = edition ?? original.edition
        var doc = original.applyingWsdLayout().applyingStamps()
        let layout = layout(original, edition: edition), engine = prepared(for: doc, edition: edition)
        // 只留位置的段落换成同样高的空段，答案不写进文件
        for i in doc.paragraphs.indices where edition.state(of: doc.paragraphs[i]) == .blank {
            let height = layout.pages.flatMap(\.lines).filter { $0.paragraph == i }.reduce(0) { $0 + $1.frame.height }
            doc.paragraphs[i].content = []
            (doc.paragraphs[i].item, doc.paragraphs[i].figure) = (.none, nil)
            (doc.paragraphs[i].style.ornament, doc.paragraphs[i].style.minimumHeight) = (nil, Double(height))
        }
        var parts = WordParts()
        parts.picture = { name, use in engine.wordPicture(name, use) }
        parts.label = { engine.wordLabel($0, $1, room: $2, map) }
        parts.numberWidth = { engine.numberWidth(of: $0, $1) }
        parts.width = { engine.setter(for: $1, hex: $1.color).box($0, size: $1.size).width }
        // 每段排成了几行。旁边有图时选项会少排几列，Word 里照样少
        let rows = Dictionary(grouping: layout.pages.flatMap(\.lines).map(\.paragraph)) { $0 }.mapValues(\.count)
        let optionRows = Dictionary(uniqueKeysWithValues: original.paragraphs.enumerated().filter { $1.content.contains(.option) }.map { ($1.id, rows[$0] ?? 0) })
        parts.optionColumns = { engine.wordOptionColumns($0, room: $1, rows: optionRows[$0.id] ?? 0) }
        if doc.page.keepsQuestions { parts.whole = layout.shortQuestions(doc) }
        return doc.docx(edition: edition, map: map, parts: parts)
    }

    /// 一行内容排出来多宽，磅
    public func width(of content: [Inline], _ style: ParagraphStyle) -> Double { Double(setter(for: style, hex: style.color).box(content, size: style.size).width) }

    private func wordPicture(_ name: String, _ use: WordParts.Use) -> WordParts.Picture? {
        guard var figure = figures[name] else { return nil }
        let origin: CGPoint, size: CGSize
        switch use {
        case .inline, .floating: (origin, size) = (.zero, CGSize(width: figure.width, height: figure.height))
        case .backdrop(let page, let margins):
            // 有页码的文字另外写成文本
            figure.texts = figure.texts?.filter { !$0.paragraphs.contains { $0.plainText.contains("{") } }
            if figure.shapes.isEmpty, figure.labels.isEmpty, figure.pictures?.isEmpty ?? true, figure.texts?.isEmpty ?? true { return nil }
            origin = CGPoint(x: margins[0] * pointsPerMM, y: margins[1] * pointsPerMM)
            size = CGSize(width: page.width * pointsPerMM, height: page.height * pointsPerMM)
        }
        return png(figure, origin: origin, size: size)
    }

    private func png(_ figure: Figure, origin: CGPoint, size: CGSize) -> WordParts.Picture? {
        // 每英寸约 300 点；很大的图降低一些，免得文件过大
        let scale = min(300 / 72, 5000 / max(size.width, size.height, 1)), width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0 else { return nil }
        let context = Canvas()
        context.scaleBy(x: scale, y: scale)
        Renderer(options: .output).draw(ops(of: figure, style: ParagraphStyle()).map { $0.moved(origin.x, origin.y) }, in: context)
        guard let data = Host.services.png(context.finish(), width: width, height: height) else { return nil }
        return .init(data: data, width: Double(width) / scale, height: Double(height) / scale)
    }

    /// 标题装饰的图形，可以画到占位范围外面，所以按图形本身裁
    private func wordLabel(_ p: Paragraph, _ number: String, room: Double?, _ map: WordMap) -> WordParts.Label? {
        let start = labelStart(p), room = room.map { CGFloat($0) - CGFloat(p.style.rightIndent * p.style.size) - start }
        guard let (art, head) = ornamentArt(of: p, number, room: room, indent: start), let b = Figure.bounds(of: art.figure.elements) else { return nil }
        let widths: [Double] = art.figure.shapes.compactMap { $0.width }
        let pad = (widths.max() ?? 0) / 2 + 0.5, left = b[0] - pad, top = b[1] - pad
        guard let picture = png(art.figure, origin: CGPoint(x: -left, y: -top), size: CGSize(width: b[2] + pad - left, height: b[3] + pad - top)) else { return nil }
        var ascent = Double(firstAscent(of: p, from: start + CGFloat(art.textX), room: room.map { $0 + start }))
        // 比普通一行高的是公式，Word 里更高；配图两边一样高
        if ascent > p.style.size * map.baseline(p.style), !p.content.contains(where: { if case .figure = $0 { true } else { false } }) {
            ascent *= (p.content.contains { if case .root = $0 { true } else { false } } ? map.rootRise : map.mathRise) ?? 1
        }
        let from = Double(start), x = from + art.numberX - Double(head.width) / 2
        return .init(picture: picture, x: from + left, y: top - art.baseline, number: x...(x + Double(head.width)), textX: from + art.textX, ascent: ascent)
    }

    /// Word 里公式和西文换了字体会宽一些，按多留一成来判断放不放得下。
    private func wordOptionColumns(_ p: Paragraph, room: Double, rows: Int) -> (count: Int, isLoose: Bool) {
        let setter = setter(for: p.style, hex: p.style.color), size = p.style.size
        let widths = p.content.split(separator: .option, omittingEmptySubsequences: true).map { setter.box(Array($0), size: size).width }
        var columns = optionColumns(p, room: CGFloat(room))
        let fewer = (widths.count + max(rows, 1) - 1) / max(rows, 1)
        if fewer > 0, fewer < columns, columns % fewer == 0 { columns = fewer }
        let cell = (room - (p.style.leftIndent + p.style.firstLineIndent + p.style.rightIndent) * size) / Double(columns)
        return (columns, widths.allSatisfy { Double($0) * 1.1 + size * 1.45 + (columns > 1 ? p.style.optionGap * size : 0) <= cell })
    }
}

extension DocumentLayout {
    /// 不超过半页的题，和正文排版的规则一致。导出 Word 和存 .wsd 时用它标出不拆页的题。
    public func shortQuestions(_ doc: Document) -> Set<UUID> {
        var heights: [UUID: CGFloat] = [:]
        for page in pages {
            for line in page.lines { if let id = doc.paragraphs[line.paragraph].question?.id { heights[id, default: 0] += line.frame.height } }
        }
        let limit = (pages.first?.content.height ?? 0) / 2
        return Set(heights.filter { $0.value <= limit }.keys)
    }
}
