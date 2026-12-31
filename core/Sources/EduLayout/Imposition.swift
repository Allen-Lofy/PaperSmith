import CoreBase
import EduCore

/// 拼版：把排好的几页放到一张大纸上打印。只影响打印和拼版 PDF，正文的分页不变。
public struct Imposition: Codable, Hashable, Sendable {
    public enum Order: String, Codable, CaseIterable, Sendable {
        /// 先横后竖、先竖后横；小册子按对折后装订的顺序排；每张重复同一页
        case rows, columns, booklet, repeated
        public var title: String { ["先横后竖", "先竖后横", "对折成小册子", "每张重复同一页"][Self.allCases.firstIndex(of: self)!] }
    }
    public enum Align: String, Codable, CaseIterable, Sendable {
        case center, topLeft
        public var title: String { ["居中", "靠左上"][Self.allCases.firstIndex(of: self)!] }
    }

    public var name: String
    /// 纸张和四周的边，毫米
    public var width: Double, height: Double, margin = 5.0
    public var rows = 1, columns = 2
    /// 装订区：纸的一边另外多留的宽度，和正文页面自己的装订线无关
    public var gutter = 0.0
    /// 双面打印时，背面的装订区换到右边
    public var isDuplex = false
    /// 两页之间的空，毫米
    public var gap = 0.0
    public var order = Order.rows, align = Align.center
    /// 位置比页面大时要不要放大
    public var enlarges = false
    /// 每页周围画一条细线，方便裁切
    public var showsEdges = false

    public init(name: String, width: Double, height: Double) { (self.name, self.width, self.height) = (name, width, height) }

    enum CodingKeys: String, CodingKey { case name, width, height, margin, rows, columns, gutter, isDuplex, gap, order, align, enlarges, showsEdges }
    /// 配置里只写和默认值不同的字段
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), width: try c.decode(Double.self, forKey: .width), height: try c.decode(Double.self, forKey: .height))
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? margin
        rows = max(try c.decodeIfPresent(Int.self, forKey: .rows) ?? rows, 1)
        columns = max(try c.decodeIfPresent(Int.self, forKey: .columns) ?? columns, 1)
        gutter = try c.decodeIfPresent(Double.self, forKey: .gutter) ?? gutter
        isDuplex = try c.decodeIfPresent(Bool.self, forKey: .isDuplex) ?? isDuplex
        gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? gap
        order = try c.decodeIfPresent(Order.self, forKey: .order) ?? order
        align = try c.decodeIfPresent(Align.self, forKey: .align) ?? align
        enlarges = try c.decodeIfPresent(Bool.self, forKey: .enlarges) ?? enlarges
        showsEdges = try c.decodeIfPresent(Bool.self, forKey: .showsEdges) ?? showsEdges
    }

    public var paper: CGSize { CGSize(width: width * pointsPerMM, height: height * pointsPerMM) }
    /// 小册子固定一面两页
    public var grid: (rows: Int, columns: Int) { order == .booklet ? (1, 2) : (rows, columns) }

    /// 每个印面从左到右、从上到下放第几页；空位为 nil
    public func sides(pages count: Int) -> [[Int?]] {
        guard count > 0 else { return [] }
        let (rows, columns) = grid, size = rows * columns
        func page(_ n: Int) -> Int? { n < count ? n : nil }
        switch order {
        case .repeated: return (0..<count).map { Array(repeating: $0, count: size) }
        case .booklet:
            // 凑成 4 的倍数：正面 [末页, 首页]，背面 [第二页, 倒数第二页]，依次往里
            let total = (count + 3) / 4 * 4
            return (0..<total / 2).map { side in side % 2 == 0 ? [page(total - 1 - side), page(side)] : [page(side), page(total - 1 - side)] }
        case .rows, .columns:
            return stride(from: 0, to: count, by: size).map { first in
                (0..<size).map { slot in page(first + (order == .rows ? slot : slot / columns + slot % columns * rows)) }
            }
        }
    }

    /// 第 side 面上每个位置放页面的范围，单位磅，原点在左上角。各位置一样大，页面等比缩放
    public func frames(side: Int, page: CGSize) -> [CGRect] {
        let k = pointsPerMM, (rows, columns) = grid, paper = paper
        var area = CGRect(origin: .zero, size: paper).insetBy(dx: margin * k, dy: margin * k)
        area.size.width -= gutter * k
        if !(isDuplex && side % 2 == 1) { area.origin.x += gutter * k }
        let cell = CGSize(width: (area.width - gap * k * CGFloat(columns - 1)) / CGFloat(columns), height: (area.height - gap * k * CGFloat(rows - 1)) / CGFloat(rows))
        guard cell.width > 0, cell.height > 0 else { return Array(repeating: .zero, count: rows * columns) }
        let fit = min(cell.width / page.width, cell.height / page.height), scale = enlarges ? fit : min(fit, 1)
        let size = CGSize(width: page.width * scale, height: page.height * scale)
        // 缩小后几页仍然挨在一起，整组再对齐
        let whole = CGSize(width: size.width * CGFloat(columns) + gap * k * CGFloat(columns - 1), height: size.height * CGFloat(rows) + gap * k * CGFloat(rows - 1))
        let start = align == .center ? CGPoint(x: area.midX - whole.width / 2, y: area.midY - whole.height / 2) : area.origin
        return (0..<rows * columns).map { n in
            CGRect(origin: CGPoint(x: start.x + CGFloat(n % columns) * (size.width + gap * k), y: start.y + CGFloat(n / columns) * (size.height + gap * k)), size: size)
        }
    }

    /// 页面缩到原来的几成
    public func scale(page: CGSize) -> Double { Double((frames(side: 0, page: page).first?.width ?? 0) / page.width) }

    /// 画一个印面，上下文须为 y 向下、单位为磅
    public func draw(side index: Int, of layout: DocumentLayout, in context: Canvas) {
        let sides = sides(pages: layout.pages.count)
        guard sides.indices.contains(index) else { return }
        for (page, frame) in zip(sides[index], frames(side: index, page: layout.pageSize)) where frame.width > 0 {
            guard let page else { continue }
            context.saveGState()
            context.clip(to: frame)
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: frame.width / layout.pageSize.width, y: frame.height / layout.pageSize.height)
            Renderer(options: .output).draw(page: page, of: layout, in: context)
            context.restoreGState()
            guard showsEdges else { continue }
            context.setStrokeColor(Color(red: 0.6, green: 0.6, blue: 0.6))
            context.setLineWidth(0.4)
            context.stroke(frame)
        }
    }
}
