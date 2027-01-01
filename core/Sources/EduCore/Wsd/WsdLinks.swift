import CoreBase
/// 坐标轴、函数图象等由 GeoSketch 图形算出来的组，在 .wsd 里怎么记。
///
/// .wsd 没有放这种数据的地方，图形照常写成 EE 能编辑的线条和文字，组里另放一张 0.1 毫米大、全透明的 PNG，
/// 数据写在它的文字块里（自定规则）。EE 另存时原样保留图里的图片，没用到的图片会丢，所以不能只放在图片表里。
/// 打开时先取下这张小图，图形没有被 EE 改过才接回去；改过的就是普通图形。
struct WsdLink: Codable {
    static let keyword = "EduEditor-GeoSketch"

    /// 一个图形的范围、颜色、线宽，以及读回来时后面多出的箭头个数
    struct Mark: Codable {
        var box: [Double], color: String, width: Double, heads: Int
        init(_ s: Figure.Shape) {
            box = Figure.Element.shape(s).bounds.map { ($0 * 1000).rounded() / 1000 }
            (color, width) = ((s.color ?? "").uppercased(), s.width ?? 0.8)
            heads = s.kind != .arrow ? 0 : s.startsWithArrow == true ? 2 : 1
        }
    }
    var link: Figure.Link, marks: [Mark], texts: [String]

    init?(_ link: Figure.Link, in figure: Figure) {
        self.link = link
        marks = figure.shapes.filter { $0.group == link.group }.map(Mark.init)
        texts = (figure.texts ?? []).filter { $0.group == link.group }.map(Self.text)
        guard !marks.isEmpty else { return nil }
    }

    private static func text(_ t: Figure.TextBox) -> String { t.paragraphs.map(\.plainText).joined(separator: "\n") }

    /// 放进组里的小图，在图形的正中
    static func stamp(_ link: Figure.Link, in figure: Figure) -> (Figure.Picture, Data)? {
        let own = figure.elements.filter { $0.group == link.group }
        guard let at = figure.shapes.firstIndex(where: { $0.group == link.group }), let b = Figure.bounds(of: own),
              let png = WsdLink(link, in: figure).flatMap({ png($0, keyword) }) else { return nil }
        return (.init(name: "\(keyword)-\(UUID().uuidString)", frame: [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2, 0.3, 0.3], layer: at + 1, group: link.group), png)
    }

    /// 取下所有小图，接回数据。在 EE 里复制过的图，几处用的是同一张小图
    static func restore(_ figures: inout [String: Figure], _ pictures: inout [String: Data]) {
        let links = pictures.compactMapValues { read(WsdLink.self, $0, keyword) }
        let media = pictures.compactMapValues { read(Figure.Media.self, $0, Figure.Media.keyword) }
        for key in media.isEmpty ? [] : Array(figures.keys) {
            guard let own = figures[key]!.pictures?.first(where: { media[$0.name] != nil })?.name else { continue }
            figures[key]!.media = media[own]
            figures[key]!.pictures!.removeAll { $0.name == own }
            if figures[key]!.pictures!.isEmpty { figures[key]!.pictures = nil }
        }
        for name in media.keys { pictures[name] = nil }
        guard !links.isEmpty else { return }
        for key in figures.keys { restore(&figures[key]!, links) }
        for name in links.keys { pictures[name] = nil }
    }

    private static func restore(_ figure: inout Figure, _ links: [String: WsdLink]) {
        for picture in figure.pictures ?? [] {
            guard let own = links[picture.name] else { continue }
            figure.pictures?.removeAll { $0.name == picture.name }
            if let group = picture.group, !(figure.links ?? []).contains(where: { $0.group == group }), let link = own.match(in: figure, group: group) { figure.links = (figure.links ?? []) + [link] }
        }
        if figure.pictures?.isEmpty == true { figure.pictures = nil }
        figure.links?.sort { $0.group < $1.group }
    }

    /// 读回来的这一组和记下的是不是一样。EE 里图会整体平移，比栏宽的会缩小，所以位置按比例比。
    private func match(in figure: Figure, group: Int) -> Figure.Link? {
        let shapes = figure.shapes.filter { $0.group == group }
        guard shapes.count == marks.reduce(0, { $0 + 1 + $1.heads }), (figure.texts ?? []).filter({ $0.group == group }).map(Self.text).sorted() == texts.sorted() else { return nil }
        var found: [Mark] = [], n = 0
        // 箭头读回来是缩短了的线，后面跟着保留原来两端的箭头
        for m in marks { found.append(Mark(shapes[n + min(m.heads, 1)])); n += 1 + m.heads }
        func box(_ list: [Mark]) -> [Double] {
            let x = list.flatMap { [$0.box[0], $0.box[2]] }, y = list.flatMap { [$0.box[1], $0.box[3]] }
            return [x.min()!, y.min()!, x.max()!, y.max()!]
        }
        let a = box(marks), b = box(found), size = max(a[2] - a[0], a[3] - a[1])
        guard size > 0.1 else { return nil }
        let k = max(b[2] - b[0], b[3] - b[1]) / size
        func moved(_ x: Double, _ y: Double) -> [Double] { [b[0] + (x - a[0]) * k, b[1] + (y - a[1]) * k] }
        let isSame = zip(marks, found).allSatisfy { m, f in
            let p = moved(m.box[0], m.box[1]) + moved(m.box[2], m.box[3])
            return zip(p, f.box).allSatisfy { abs($0 - $1) < 0.1 } && (m.width == 0 || m.color == f.color && abs(m.width * k - f.width) < 0.1)
        }
        guard isSame else { return nil }
        var new = link
        (new.group, new.origin, new.unit) = (group, moved(link.origin[0], link.origin[1]), link.unit * k)
        return new
    }

    // MARK: 夹在 PNG 里

    /// 1×1 的透明 PNG，文字块里是 JSON
    static func png<T: Encodable>(_ value: T, _ keyword: String) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let json = try? encoder.encode(value) else { return nil }
        var out = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        out += chunk("IHDR", [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0])
        out += chunk("iTXt", Array(keyword.utf8) + [0, 0, 0, 0, 0] + json)
        // 一行：过滤方式 0，加一个全透明的点；zlib 不压缩存放
        out += chunk("IDAT", [0x78, 0x01, 0x01, 5, 0, 0xfa, 0xff, 0, 0, 0, 0, 0, 0, 5, 0, 1])
        return out + chunk("IEND", [])
    }

    static func read<T: Decodable>(_ type: T.Type, _ png: Data, _ keyword: String) -> T? {
        let head = Array("iTXt\(keyword)".utf8) + [0, 0, 0, 0, 0], bytes = [UInt8](png.prefix(37 + head.count + 1))
        // IHDR 之后紧接着文字块，位置固定：33 是长度，37 是块名
        guard bytes.count > 37 + head.count, Array(bytes[37..<37 + head.count]) == head else { return nil }
        let size = bytes[33..<37].reduce(0) { $0 << 8 | Int($1) }, end = 41 + size
        guard size > head.count - 4, png.count > end else { return nil }
        let data = png.subdata(in: png.startIndex + 37 + head.count..<png.startIndex + end)
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func chunk(_ name: String, _ body: [UInt8]) -> Data {
        func four(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }
        let tagged = Array(name.utf8) + body
        var crc = UInt32.max
        for b in tagged { crc ^= UInt32(b); for _ in 0..<8 { crc = crc & 1 == 1 ? 0xedb88320 ^ crc >> 1 : crc >> 1 } }
        return Data(four(UInt32(body.count)) + tagged + four(~crc))
    }
}
