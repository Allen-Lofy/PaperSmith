import CoreBase
/// 画在页面背景上、由设置生成的东西：密封线、页面背景。EE 里没有对应的命令，存进母版的背景，图形里夹一个小标记，读回来仍是设置。
protocol PageStamp: Codable, Hashable {
    /// 图形的名字；标记用的关键字
    static var name: String { get }
    static var keyword: String { get }
    /// 整份文档的第一页、其余各页有没有
    var onFirst: Bool { get }
    var onRest: Bool { get }
    /// 垫在背景里别的东西下面
    static var isUnder: Bool { get }
    /// margins 依次为左、上、右、下，毫米。坐标从版心左上角算起，单位磅
    func figure(on page: PageSetup, margins: [Double]) -> Figure
}

/// 整份文档的页面背景：底色、图片、边框、水印。样子是自定的，照 Word 的习惯。
public struct PageBackdrop: Codable, Hashable, Sendable {
    public struct Mark: Codable, Hashable, Sendable {
        public var text = "内部资料", size = Mark.size(isTiled: false), color = "#DDDDDD"
        /// 逆时针转多少度；铺满整页，否则只在正中写一个
        public var angle = 45.0, isTiled = false
        public static func size(isTiled: Bool) -> Double { isTiled ? 24 : 72 }
        public init() {}
    }
    public struct Edge: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
            case single, double, dashed
            public var title: String { switch self { case .single: "单线"; case .double: "双线"; case .dashed: "虚线" } }
        }
        public var kind = Kind.single, width = 1.0, color = "#1F3A5F"
        /// 离纸边多远，毫米
        public var inset = 10.0
        public init() {}
    }
    public struct Photo: Codable, Hashable, Sendable {
        public enum Fit: String, Codable, Hashable, Sendable, CaseIterable {
            case fit, stretch, center
            public var title: String { switch self { case .fit: "放进整页"; case .stretch: "拉满整页"; case .center: "原来大小" } }
        }
        /// 图片在文档里的名字；原来的大小，磅
        public var name: String, size: [Double]
        public var fit = Fit.fit
        /// 浓淡，1 为原样
        public var strength = 0.4
        public init(name: String, size: [Double]) { (self.name, self.size) = (name, size) }
    }
    public var color: String?, mark: Mark?, edge: Edge?, photo: Photo?
    public var hidesFirst = false
    public init() {}
    public var isEmpty: Bool { color == nil && mark == nil && edge == nil && photo == nil }
}

extension PageBackdrop: PageStamp {
    static let name = "页面背景", keyword = "EduEditor-Backdrop", isUnder = true
    var onFirst: Bool { !hidesFirst }
    var onRest: Bool { true }

    func figure(on page: PageSetup, margins: [Double]) -> Figure {
        let k = 72 / 25.4, x = -margins[0] * k, y = -margins[1] * k, width = page.width * k, height = page.height * k, middle = [x + width / 2, y + height / 2]
        var figure = Figure(width: width - (margins[0] + margins[2]) * k, height: height - (margins[1] + margins[3]) * k)
        func box(_ inset: Double) -> [[Double]] { [[x + inset, y + inset], [x + width - inset, y + height - inset]] }
        func add(_ shape: Figure.Shape) { var s = shape; s.group = 1; figure.shapes.append(s) }
        if let color { add(.init(kind: .rect, points: box(0), width: 0, fill: color)) }
        if let photo, photo.size.count == 2, photo.size[0] > 0, photo.size[1] > 0 {
            let scale = photo.fit == .center ? 1 : min(width / photo.size[0], height / photo.size[1])
            let size = photo.fit == .stretch ? [width, height] : photo.size.map { $0 * scale }
            let frame = [middle[0] - size[0] / 2, middle[1] - size[1] / 2] + size
            figure.pictures = [.init(name: photo.name, frame: frame, layer: figure.shapes.count, group: 1)]
            // 淡化是在上面盖一层半透明的纸色
            if photo.strength < 1 {
                var veil = Figure.Shape(kind: .rect, points: [[frame[0], frame[1]], [frame[0] + size[0], frame[1] + size[1]]], width: 0, fill: color ?? "#FFFFFF")
                veil.opacity = 1 - max(photo.strength, 0)
                add(veil)
            }
        }
        if let edge {
            for inset in edge.kind == .double ? [edge.inset * k, edge.inset * k + edge.width * 3] : [edge.inset * k] {
                add(.init(kind: .rect, points: box(inset), dashed: edge.kind == .dashed ? true : nil, width: edge.width, color: edge.color))
            }
        }
        if let mark, !mark.text.isEmpty {
            let turn = mark.angle * .pi / 180, transform = mark.angle == 0 ? nil : [cos(turn), -sin(turn), sin(turn), cos(turn)]
            var style = ParagraphStyle()
            (style.size, style.lineSpacing, style.color, style.cjkFont) = (mark.size, 1, mark.color, "Heiti SC")
            var places = [middle]
            if mark.isTiled {
                // 沿着字的方向一行行排，隔行错开半格。格子不小于一定大小，免得一页写几百个
                let long = max(mark.text.reduce(0) { $0 + ($1.isASCII ? 0.6 : 1) } * mark.size * 1.5, width / 5), high = max(mark.size * 3, height / 12), reach = (width + height) / 2
                places = []
                for row in Int(-reach / high)...Int(reach / high) {
                    for column in Int(-reach / long) - 1...Int(reach / long) + 1 {
                        let u = (Double(column) + (row % 2 == 0 ? 0 : 0.5)) * long, v = Double(row) * high
                        let p = [middle[0] + u * cos(turn) + v * sin(turn), middle[1] - u * sin(turn) + v * cos(turn)]
                        if p[0] > x, p[0] < x + width, p[1] > y, p[1] < y + height { places.append(p) }
                    }
                }
            }
            figure.texts = places.map {
                .init(frame: $0 + [0, 0], paragraphs: [Paragraph(kind: .body, content: [.text(mark.text, .normal)], style: style)], pin: [0.5, 0.5], transform: transform, group: 1)
            }
        }
        return figure
    }
}

extension PageSeal: PageStamp {
    static let isUnder = false
    var onFirst: Bool { true }
    var onRest: Bool { everyPage }
    func figure(on page: PageSetup, margins: [Double]) -> Figure { figure(on: page) }
}

public extension Document {
    /// 把密封线、页面背景放进各节的背景，排版和导出 Word 前用。
    func applyingStamps() -> Document {
        guard !paragraphs.isEmpty, page.seal != nil || page.backdrop?.isEmpty == false else { return self }
        var copy = self
        let own = paragraphs[0].section ?? "整卷"
        if copy.sections[own] == nil { copy.sections[own] = PageSection() }
        copy.paragraphs[0].section = own
        func put(_ stamp: some PageStamp) {
            func add(_ name: String, _ list: [String]) -> [String] { type(of: stamp).isUnder ? [name] + list : list + [name] }
            for (key, old) in copy.sections {
                var s = old
                let edges = old.margins ?? [page.textLeft, page.top, page.right, page.bottom], name = type(of: stamp).name + "·" + key
                copy.figures[name] = stamp.figure(on: page, margins: edges)
                if key == own, stamp.onFirst != stamp.onRest { s.first = stamp.onFirst ? add(name, old.first ?? old.every) : old.first ?? old.every } else if stamp.onRest { s.first = old.first.map { add(name, $0) } }
                if stamp.onRest {
                    s.every = add(name, old.every)
                    if old.isMirrored == true, edges[0] != edges[2] {
                        // 偶数页的版心从另一边的页边距开始
                        copy.figures[name + "·偶数页"] = stamp.figure(on: page, margins: [edges[2], edges[1], edges[0], edges[3]])
                        s.even = add(name + "·偶数页", old.even ?? old.every)
                    } else { s.even = old.even.map { add(name, $0) } }
                }
                copy.sections[key] = s
            }
        }
        if let backdrop = page.backdrop, !backdrop.isEmpty { put(backdrop) }
        if let seal = page.seal { put(seal) }
        return copy
    }
}
