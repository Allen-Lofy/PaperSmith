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
        parts.numberWidth = { engine.numberWidth(of: $0, $1) }
        parts.width = { engine.setter(for: $1, hex: $1.color).box($0, size: $1.size).width }
        parts.optionColumns = { engine.wordOptionColumns($0, room: $1) }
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
        // 每英寸约 300 点；很大的图降低一些，免得文件过大
        let scale = min(300 / 72, 5000 / max(size.width, size.height, 1)), width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0 else { return nil }
        let context = Canvas()
        context.scaleBy(x: scale, y: scale)
        Renderer(options: .output).draw(ops(of: figure, style: ParagraphStyle()).map { $0.moved(origin.x, origin.y) }, in: context)
        guard let data = Host.services.png(context.finish(), width: width, height: height) else { return nil }
        return .init(data: data, width: Double(width) / scale, height: Double(height) / scale)
    }

    /// Word 里公式和西文换了字体会宽一些，按多留一成来判断放不放得下。
    private func wordOptionColumns(_ p: Paragraph, room: Double) -> (count: Int, isLoose: Bool) {
        let setter = setter(for: p.style, hex: p.style.color), size = p.style.size
        let widths = p.content.split(separator: .option, omittingEmptySubsequences: true).map { setter.box(Array($0), size: size).width }
        let columns = optionColumns(p, room: CGFloat(room))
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
