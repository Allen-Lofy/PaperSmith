import CoreBase
/// 不带答案的卷子输出前的检查。答案段、解析段、填空和选择括号里的答案会自动去掉，这里找去不掉的。
public struct StudentCheck: Codable, Sendable {
    /// 正文里手写的答案标记，例如“【答案】”
    public var marks: [String]
    /// 这些颜色的字常用来标答案，每组是色相（0–360）的起止
    public var hues: [[Double]]
    /// 色彩淡于这个程度（0–1）不算有颜色
    public var saturation: Double

    public init(marks: [String], hues: [[Double]], saturation: Double) { (self.marks, self.hues, self.saturation) = (marks, hues, saturation) }

    /// 可能带出答案的地方，逐条写明是第几段。没有就返回空。
    public func concerns(in document: Document, edition: Edition = .student) -> [String] {
        var found: [(title: String, places: [Int])] = []
        func add(_ title: String, _ index: Int) {
            guard let i = found.firstIndex(where: { $0.title == title }) else { found.append((title, [index])); return }
            if found[i].places.last != index { found[i].places.append(index) }
        }
        func scan(_ list: [Inline], _ style: ParagraphStyle, _ index: Int) {
            for inline in list {
                if let (text, _, format) = inline.run, let color = format.color, color != style.color, isTelling(color), !text.allSatisfy(\.isWhitespace) { add("有另外标色的文字", index) }
                switch inline {
                // 这两种学生卷里本来就空着
                case .fill, .choice: continue
                case .foreign(_, let title) where !title.isEmpty: add("有显示不了的“\(title)”", index)
                case .table(let table):
                    for p in table.cells.flatMap(\.paragraphs) where edition.state(of: p) == .shown { check(p, index) }
                default: inline.groups.forEach { scan($0, style, index) }
                }
            }
        }
        func check(_ p: Paragraph, _ index: Int) {
            let text = p.plainText
            for mark in marks where text.contains(mark) { add("写着“\(mark)”", index) }
            // 标题常用彩色，不算
            if !p.kind.isTitleLike || p.kind == .questionTitle, isTelling(p.style.color), !p.content.isEmpty { add("整段标了颜色", index) }
            scan(p.content, p.style, index)
        }
        for (i, p) in document.paragraphs.enumerated() where edition.state(of: p) == .shown { check(p, i + 1) }
        return found.map { item in
            "第 " + item.places.prefix(6).map(String.init).joined(separator: "、") + (item.places.count > 6 ? " 等 \(item.places.count) " : " ") + "段" + item.title
        }
    }

    private func isTelling(_ hex: String) -> Bool {
        guard hex.count >= 7, let value = UInt32(hex.dropFirst().prefix(6), radix: 16) else { return false }
        let r = Double(value >> 16) / 255, g = Double(value >> 8 & 255) / 255, b = Double(value & 255) / 255
        let top = max(r, g, b), span = top - min(r, g, b)
        guard top > 0, span / top >= saturation else { return false }
        let hue = top == r ? (g - b) / span * 60 : top == g ? (b - r) / span * 60 + 120 : (r - g) / span * 60 + 240
        let angle = hue < 0 ? hue + 360 : hue
        return hues.contains { $0.count == 2 && $0[0] <= angle && angle <= $0[1] }
    }
}
