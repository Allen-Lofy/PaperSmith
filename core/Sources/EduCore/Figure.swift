import CoreBase
/// 平面配图。坐标单位为磅，原点在左上角。
public struct Figure: Codable, Hashable, Sendable {
    public struct Shape: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case line, polygon, circle, quad, arrow, path, rect, ellipse }
        /// hatch 填 / 方向的斜线，backHatch 填反方向的，cross 填小叉，其余为纯色
        public enum Pattern: String, Codable, Sendable { case hatch, backHatch, cross }
        /// 渐变：颜色和各自的位置（0–1），沿 angle 方向（度，0 为从左到右，90 为从上到下）铺满图形
        public struct Gradient: Codable, Hashable, Sendable {
            public var colors: [String]
            public var stops: [Double]
            public var angle: Double
        }
        public var kind: Kind
        /// line / polygon / arrow 为依次的点；quad 为起点、控制点、终点；circle 为圆心；rect、ellipse 为外框的两个对角
        public var points: [[Double]]
        public var radius: Double?
        public var dashed: Bool?
        /// path 用的轨迹，写法同 SVG：M x y、L x y、C x y x y x y、Z
        public var path: String?
        /// 线宽，0 表示不描边；颜色和填充写成 #RRGGBB
        public var width: Double?
        public var color: String?
        public var fill: String?
        public var pattern: Pattern?
        /// 图案的底色和间距，间距单位为磅
        public var back: String?
        public var spacing: Double?
        /// 图案从哪一点铺起，nil 为图的左上角
        public var phase: [Double]?
        public var gradient: Gradient?
        /// 填充的不透明度，nil 为不透明
        public var opacity: Double?
        /// 虚线的样子：线段和空隙依次的长度，单位为线宽。nil 时看 dashed
        public var dash: [Double]?
        /// 起点也有箭头，只对 arrow 有用
        public var startsWithArrow: Bool?
        /// 编号相同的图形、图片、文字是一组，一起选中和移动
        public var group: Int?

        public init(kind: Kind, points: [[Double]] = [], radius: Double? = nil, dashed: Bool? = nil, path: String? = nil, width: Double? = nil, color: String? = nil, fill: String? = nil) {
            (self.kind, self.points, self.radius, self.dashed) = (kind, points, radius, dashed)
            (self.path, self.width, self.color, self.fill) = (path, width, color, fill)
        }
    }
    /// 标注：几何锚点和文字偏移分开存（B03）。
    public struct Label: Codable, Hashable, Sendable {
        public var text: String
        public var anchor: [Double]
        public var offset: [Double]
    }
    /// 图中的图片，frame 为 x、y、宽、高，数据在文档的 pictures 里
    public struct Picture: Codable, Hashable, Sendable {
        /// Word 矢量图的裁剪比例，依次为左、上、右、下。
        public var crop: [Double]?
        public var name: String
        public var frame: [Double]
        /// 绕左上角的变形 a、b、c、d；nil 为不变
        public var transform: [Double]?
        /// 画在前几个图形的上面，nil 为全部图形的下面
        public var layer: Int?
        public var group: Int?
        /// 没调过的图在 document.pictures 里的名字
        public var original: String?
        /// 裁剪和颜色调整的设置
        public var look: PictureLook?
        public init(name: String, frame: [Double], transform: [Double]? = nil, layer: Int? = nil, group: Int? = nil) { (self.name, self.frame, self.transform, self.layer, self.group) = (name, frame, transform, layer, group) }
    }
    /// 图中的文本框
    public struct TextBox: Codable, Hashable, Sendable {
        public var frame: [Double]
        public var paragraphs: [Paragraph]
        /// 有值时不折行，frame 只用前两个数；这两个比例指明那一点落在文字的哪个位置，[0.5, 0.5] 为正中
        public var pin: [Double]?
        /// 文字绕定位点的变形 a、b、c、d，例如倾斜；nil 为不变
        public var transform: [Double]?
        /// 画在前几个图形的上面，nil 为全部图形的上面
        public var layer: Int?
        /// 文字离外框的距离：左右、上下
        public var padding: [Double]?
        /// 标注指着的那一点。拖动图形的顶点时，指着它的标注跟着走
        public var anchor: [Double]?
        public var group: Int?
        public init(frame: [Double], paragraphs: [Paragraph], pin: [Double]? = nil, transform: [Double]? = nil, layer: Int? = nil, padding: [Double]? = nil, anchor: [Double]? = nil, group: Int? = nil) {
            (self.frame, self.paragraphs, self.pin, self.transform, self.layer, self.padding) = (frame, paragraphs, pin, transform, layer, padding)
            (self.anchor, self.group) = (anchor, group)
        }
    }
    /// 由数据算出来的一组：坐标轴、函数图象和从 GeoSketch 拿来的图，以及部件。
    /// 组里的线条和文字是算好的结果，改的时候改 sketch 或 part 再重算
    public struct Link: Codable, Hashable, Sendable {
        /// 组号，同 Shape.group
        public var group: Int
        /// GeoSketch 画板的 JSON，和 .geosketch 文件的内容相同
        public var sketch: String
        /// 画板的原点在图里的位置，磅
        public var origin: [Double]
        /// 画板上 1 个单位在图里多长，磅
        public var unit: Double
        /// 由部件算出来的组记在这里，这时 sketch 是空的
        public var part: Part?
        public init(group: Int, part: Part, origin: [Double]) { (self.group, sketch, self.origin, unit, self.part) = (group, "", origin, 1, part) }
        public init(group: Int, sketch: String, origin: [Double], unit: Double) { (self.group, self.sketch, self.origin, self.unit) = (group, sketch, origin, unit) }
    }
    /// 播放时在这幅图的位置放的视频或声音。文件不放进文档，只记在哪里；找不到时到文档所在的文件夹里找同名的
    public struct Media: Codable, Hashable, Sendable {
        /// .wsd 里记在图里的小标记，见 WsdLink
        static let keyword = "EduEditor-Media"
        public var file: String, isVideo: Bool
        /// 翻到这一页自己开始放，放完再从头放
        public var startsItself: Bool?, loops: Bool?
        public init(file: String, isVideo: Bool) { (self.file, self.isVideo) = (file, isVideo) }
    }
    public var media: Media?
    public var width: Double
    public var height: Double
    public var shapes: [Shape]
    public var labels: [Label]
    public var pictures: [Picture]?
    public var texts: [TextBox]?
    public var links: [Link]?
    /// 浮动图：横向以 side 指定的文字边界为准，纵向以所在行的顶端为准；nil 表示和文字一起排
    public var offset: [Double]?
    public var side: TextAlign?
    /// 画在同一行其他浮动图的上面
    public var isInFront: Bool?
    /// 靠右的浮动图，左边的文字绕着它排
    public var wraps: Bool?
    /// 绕排时字只排在图的这一边，none 是两边都不排（上下型），nil 两边都排
    public enum Beside: String, Codable, Sendable { case left, right, none }
    public var beside: Beside?
    /// 画图时垫在下面的栅格，nil 为 EE 新画布的样子（线框，从左上角铺起）
    public var grid: FigureGrid?
    /// 从 .wsd 读来时有内容没能显示，改了会丢，所以不让改
    public var isPartial: Bool?

    public init(width: Double, height: Double, shapes: [Shape] = [], labels: [Label] = []) {
        self.width = width
        self.height = height
        self.shapes = shapes
        self.labels = labels
    }
}
