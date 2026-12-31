import CoreBase
/// 段落里的表格。每个单元格里是完整的段落，可以直接编辑。长度单位为磅。
public struct Table: Codable, Hashable, Sendable {
    public struct Cell: Codable, Hashable, Sendable {
        /// 占的列和行，不含 end
        public var column: Int, row: Int, columnEnd: Int, rowEnd: Int
        public var paragraphs: [Paragraph]
        /// 四边是否画线，依次为左、上、右、下；有斜线时后面再加两项：左上到右下、右上到左下
        public var borders: [Bool]
        /// 各条线自己的颜色和粗细，为 nil 的用默认的细黑线
        public var lines: [Line?]?
        public var fill: String?
        public var formula: Formula?

        public struct Line: Codable, Hashable, Sendable {
            public var color: String, width: Double
            public init(color: String, width: Double) { (self.color, self.width) = (color, width) }
            /// 默认的线：0.2 毫米（EE 的默认粗细），颜色自定
            public static let standard = Line(color: "#1A1A1A", width: 0.567)
        }

        /// 某一边画什么线，不画时为 nil
        public func line(_ side: Int) -> Line? {
            guard borders.indices.contains(side), borders[side] else { return nil }
            return lines.flatMap { $0.indices.contains(side) ? $0[side] : nil } ?? .standard
        }

        public init(column: Int, row: Int, columnEnd: Int, rowEnd: Int, paragraphs: [Paragraph], borders: [Bool] = [true, true, true, true]) {
            (self.column, self.row, self.columnEnd, self.rowEnd) = (column, row, columnEnd, rowEnd)
            self.paragraphs = paragraphs
            self.borders = borders
        }
    }

    public var widths: [Double]
    /// 最小行高，内容多时自动变高
    public var heights: [Double]
    public var cells: [Cell]
    /// 单元格左、上、右、下的空白（自定），打开 .wsd 时按文件里的
    public static let defaultPadding = [5.0, 2, 5, 2]

    /// 整张表外面左、上、右、下的空，EE 的默认值：左右 2 毫米，上下 1 毫米
    public static let defaultMargins = [2.0, 1, 2, 1].map { $0 * 72 / 25.4 }

    /// 单元格内边距、整张表外面的空，依次为左、上、右、下；为 nil 时用默认值
    public var padding: [Double]?
    public var margins: [Double]?
    /// 把各列拉宽或缩窄，正好占满整行
    public var fillsWidth: Bool?
    /// 整页的表：最后一行撑到版心底部，内容靠上
    public var fillsPage: Bool?
    /// 换页、换栏时在上面再画一遍第一行（EE 没有这一项，自定）
    public var repeatsHeader: Bool?
    /// 在一行里靠哪边，为 nil 时跟着段落
    public var align: TextAlign?
    /// 从 .wsd 读来的表格记住出处，写回时没改的部分照抄
    public var origin: String?

    public init(widths: [Double], heights: [Double], cells: [Cell]) {
        self.widths = widths
        self.heights = heights
        self.cells = cells
    }

    /// 第几个槽是哪个单元格的哪一段。
    public func place(of slot: Int) -> (cell: Int, paragraph: Int)? {
        var rest = slot
        for (i, cell) in cells.enumerated() {
            if rest < cell.paragraphs.count { return (i, rest) }
            rest -= cell.paragraphs.count
        }
        return nil
    }

    public func slot(cell: Int, paragraph: Int) -> Int { cells[..<cell].reduce(0) { $0 + $1.paragraphs.count } + paragraph }
}
