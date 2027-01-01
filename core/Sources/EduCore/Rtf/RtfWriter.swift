import CoreBase

final class RtfWriter {
    private let zip: Unzip, map: WordMap
    private let numbers: DocxImport
    private var styles: [String: XmlNode] = [:], defaults: XmlNode?, relations: [String: String] = [:]
    private var fonts: [Font] = [], fontIds: [Font: Int] = [:], colors: [String] = [], colorIds: [String: Int] = [:]
    private var pictures: [String: (hex: String, width: Int, height: Int)] = [:], pictureBytes = 0
    private struct Font: Hashable { var name: String; var charset: Int }
    private struct Cell { var edge: Int; var controls: String; var content: String? }

    init(_ zip: Unzip, _ map: WordMap) {
        self.zip = zip
        self.map = map
        numbers = DocxImport(zip.file, ParagraphStyleTable(), map, WsdMap())
    }

    func write() throws -> Data {
        guard let body = try xml("word/document.xml")?["w:body"] else { throw Rtf.Failure.damaged }
        let sheet = try xml("word/styles.xml")
        defaults = sheet?["w:docDefaults"]
        for style in sheet?.all("w:style") ?? [] { if let id = style.attributes["w:styleId"] { styles[id] = style } }
        for rel in try xml("word/_rels/document.xml.rels")?.children ?? [] {
            if let id = rel.attributes["Id"], let target = rel.attributes["Target"], target.hasPrefix("media/") { relations[id] = "word/" + target }
        }
        try numbers.readNumbering()
        let normal = defaults?["w:rPrDefault"]?["w:rPr"]?["w:rFonts"]
        _ = font(normal?.attributes["w:ascii"] ?? "Times New Roman")
        let math = font(map.mathFont)
        let content = try blocks(body, depth: 0)
        let faces = fonts.enumerated().map { id, face in "{\\f\(id)\\fnil\\fcharset\(face.charset) \(Self.escape(face.name, font: true));}" }.joined()
        let palette = colors.map { color -> String in
            let n = Int(color, radix: 16) ?? 0
            return "\\red\(n >> 16)\\green\(n >> 8 & 255)\\blue\(n & 255);"
        }.joined()
        let head = "{\\rtf1\\ansi\\ansicpg1252\\deff0\\uc1{\\fonttbl\(faces)}{\\colortbl;\(palette)}"
            + "{\\*\\mmathPr{\\*\\mmathFont\(math)}}\n"
        guard head.utf8.count + content.utf8.count < Rtf.limit else { throw Rtf.Failure.tooLarge }
        return Data((head + content + "}").utf8)
    }

    private func xml(_ name: String) throws -> XmlNode? { try zip.file(name).flatMap(XmlNode.parse) }

    static func escape(_ value: String, font: Bool = false) -> String {
        var out = ""
        for unit in value.utf16 {
            switch unit {
            case 92, 123, 125: out += "\\"; out.unicodeScalars.append(Unicode.Scalar(unit)!)
            case 59 where font: out += "\\u59?"
            case 9: out += "\\tab "
            case 10: out += "\\line "
            case 32...126: out.unicodeScalars.append(Unicode.Scalar(unit)!)
            default: out += "\\u\(Int16(bitPattern: unit))?"
            }
        }
        return out
    }

    private func font(_ name: String, eastAsia: Bool = false) -> Int {
        let lower = name.lowercased()
        let charset: Int
        if lower == "symbol" || lower == "wingdings" { charset = 2 }
        else if lower.contains("mingliu") || lower.contains("jhenghei") || lower.contains(" tc") || lower.contains("繁") { charset = 136 }
        else if lower.contains("malgun") || lower.contains("batang") || lower.contains("gulim") || lower.contains("apple sd") { charset = 129 }
        else if lower.contains("meiryo") || lower.contains("gothic") || lower.contains("mincho") || lower.contains("yu ") || lower.contains("hiragino") { charset = 128 }
        else { charset = eastAsia ? 134 : 0 }
        let face = Font(name: name, charset: charset)
        if let id = fontIds[face] { return id }
        let id = fonts.count
        fontIds[face] = id
        fonts.append(face)
        return id
    }

    private func color(_ value: String?) -> Int {
        guard let value, value.count == 6, Int(value, radix: 16) != nil else { return 0 }
        let key = value.uppercased()
        if let id = colorIds[key] { return id }
        colors.append(key)
        colorIds[key] = colors.count
        return colors.count
    }

    private func chain(_ id: String?) -> [XmlNode] {
        var list: [XmlNode] = [], id = id, seen: Set<String> = []
        while let key = id, seen.insert(key).inserted, let style = styles[key] { list.append(style); id = style["w:basedOn"]?.value }
        return list.reversed()
    }

    /// 中文和西文分开写：Word 按 \dbch、\loch 决定用哪个字体，混在一起写，中文会用上西文字体
    private func run(_ list: [XmlNode], _ text: String) -> String {
        let isEast = list.last { $0["w:rFonts"]?.attributes["w:hint"] != nil }?["w:rFonts"]?.attributes["w:hint"] == "eastAsia"
        var parts: [(east: Bool, text: String)] = []
        for c in text.unicodeScalars {
            let east = c.value >= 0x2E80 || isEast && c.value >= 0x80
            if parts.last?.east == east { parts[parts.count - 1].text.unicodeScalars.append(c) } else { parts.append((east, String(c))) }
        }
        return parts.map { "{" + runProperties(list, for: $0.text) + " " + Self.escape($0.text) + "}" }.joined()
    }

    private func runProperties(_ list: [XmlNode], for text: String = "") -> String {
        var values: [String: XmlNode] = [:], faces: [String: String] = [:]
        for properties in list {
            for child in properties.children {
                values[child.name] = child
                if child.name == "w:rFonts" { faces.merge(child.attributes) { _, new in new } }
            }
        }
        var out = ""
        if let latin = faces["w:ascii"] ?? faces["w:hAnsi"], let east = faces["w:eastAsia"], east != latin {
            let a = font(latin), b = font(east, eastAsia: true)
            let isEast = text.unicodeScalars.contains { $0.value >= 0x2E80 } || faces["w:hint"] == "eastAsia" && text.unicodeScalars.contains { $0.value >= 0x80 }
            out += isEast ? "\\loch\\af\(a)\\hich\\af\(a)\\dbch\\f\(b)" : "\\hich\\af\(a)\\dbch\\af\(b)\\loch\\f\(a)"
        } else if let name = faces["w:ascii"] ?? faces["w:hAnsi"] ?? faces["w:eastAsia"] {
            out += "\\f\(font(name, eastAsia: faces["w:ascii"] == nil))"
        }
        for (xml, rtf) in [("w:sz", "fs"), ("w:position", "up")] {
            if let n = values[xml]?.value.flatMap(Int.init) {
                out += n < 0 && rtf == "up" ? "\\dn\(-n)" : "\\\(rtf)\(n)"
            }
        }
        for (xml, rtf) in [("w:b", "b"), ("w:i", "i"), ("w:vanish", "v"), ("w:strike", "strike")] {
            if let node = values[xml] { out += "\\\(rtf)" + (["0", "false", "off"].contains(node.value ?? "") ? "0" : "") }
        }
        if let ink = values["w:color"] { out += "\\cf\(color(ink.value))" }
        if let line = values["w:u"] {
            let kind = line.value ?? "single"
            out += "\\" + (kind == "none" ? "ulnone" : WordMap.underlines.firstIndex(of: kind).map { Rtf.underlines[$0] } ?? "ul")
            if let ink = line.attributes["w:color"] { out += "\\ulc\(color(ink))" }
        }
        if let mark = values["w:em"]?.value, let n = Rtf.emphasisNames.firstIndex(of: mark) { out += "\\" + Rtf.emphasis[n] }
        if let script = values["w:vertAlign"]?.value { out += "\\" + (["superscript": "super", "subscript": "sub"][script] ?? "nosupersub") }
        return out
    }

    private func paragraphProperties(_ list: [XmlNode]) -> String {
        var out = "", first = 0
        for properties in list {
            if let val = properties["w:jc"]?.value, let key = Rtf.alignments.first(where: { $0.value == val })?.key { out += "\\" + key }
            if let ind = properties["w:ind"] {
                for (xml, rtf) in [("left", "li"), ("right", "ri")] {
                    if let n = ind.attributes["w:" + xml].flatMap(Int.init) { out += "\\\(rtf)\(n)" }
                }
                if let n = ind.attributes["w:firstLine"].flatMap(Int.init) { first = n }
                if let n = ind.attributes["w:hanging"].flatMap(Int.init) { first = -n }
            }
            if let space = properties["w:spacing"] {
                for (xml, rtf) in [("before", "sb"), ("after", "sa"), ("line", "sl")] {
                    if var n = space.attributes["w:" + xml].flatMap(Int.init) {
                        if rtf == "sl", space.attributes["w:lineRule"] == "exact" { n = -n }
                        out += "\\\(rtf)\(n)"
                    }
                }
                if space.attributes["w:line"] != nil { out += space.attributes["w:lineRule"] == "auto" ? "\\slmult1" : "\\slmult0" }
            }
            for tab in properties["w:tabs"]?.all("w:tab") ?? [] {
                guard let n = tab.attributes["w:pos"].flatMap(Int.init), tab.value != "clear" else { continue }
                if let key = Rtf.tabKinds.first(where: { $0.value == tab.value })?.key, key != "tql" { out += "\\" + key }
                if let key = Rtf.tabLeaders.first(where: { $0.value == tab.attributes["w:leader"] })?.key { out += "\\" + key }
                out += (tab.value == "bar" ? "\\tb" : "\\tx") + String(n)
            }
        }
        return out + "\\fi\(first)"
    }

    private func blocks(_ node: XmlNode, depth: Int) throws -> String {
        try node.children.map { child in
            switch child.name {
            case "w:p": return try paragraph(child, depth: depth) + "\\par\n"
            case "w:tbl": return try table(child, depth: depth + 1)
            default: return ""
            }
        }.joined()
    }

    private func paragraph(_ node: XmlNode, depth: Int) throws -> String {
        let own = node["w:pPr"], chain = chain(own?["w:pStyle"]?.value)
        let p = [defaults?["w:pPrDefault"]?["w:pPr"]] + chain.map { $0["w:pPr"] } + [own]
        let base = ([defaults?["w:rPrDefault"]?["w:rPr"]] + chain.map { $0["w:rPr"] }).compactMap { $0 }
        var out = "\\pard\\plain"
        if depth > 0 { out += "\\intbl\\itap\(depth)" }
        out += paragraphProperties(p.compactMap { $0 }) + runProperties(base + [own?["w:rPr"]].compactMap { $0 }) + " "
        if let label = numbers.listLabel(p.compactMap { $0 }) {
            out += run(base + [own?["w:rPr"]].compactMap { $0 }, label.text)
        }
        return out + (try inlines(node, base))
    }

    private func inlines(_ node: XmlNode, _ base: [XmlNode]) throws -> String {
        try node.children.map { child in
            switch child.name {
            case "m:oMath", "m:oMathPara": return "{\\mmath" + math(child) + "}"
            case "w:r":
                let own = child["w:rPr"]
                let look = base + chain(own?["w:rStyle"]?.value).compactMap { $0["w:rPr"] } + [own].compactMap { $0 }
                return try child.children.map { item in
                    switch item.name {
                    case "w:t": return run(look, item.text)
                    case "w:tab": return "{" + runProperties(look) + "\\tab }"
                    case "w:br", "w:cr": return "{" + runProperties(look) + "\\line }"
                    case "w:drawing": return "{" + runProperties(look) + " " + (try picture(item)) + "}"
                    default: return ""
                    }
                }.joined()
            case "w:hyperlink", "w:sdtContent", "w:ins": return try inlines(child, base)
            default: return ""
            }
        }.joined()
    }

    /// 写法照 Word 存出来的：属性的值是文字（{\mtype noBar}、{\mdegHide on}），每段字外面套一组字体，样子写在 \mr 后面
    private func math(_ node: XmlNode) -> String {
        guard node.name.hasPrefix("m:") else { return "" }
        let name = String(node.name.dropFirst(2)), key = "\\m" + name
        if name == "r" {
            let property = node["m:rPr"], isPlain = property?.isOn("m:nor") == true
            let style = Rtf.mathEnums["sty"]?.firstIndex(of: property?["m:sty"]?.value ?? "i") ?? 2
            let words = node.all("m:t").map(\.text).joined()
            return "{" + runProperties([node["w:rPr"]].compactMap { $0 }, for: words) + " {\\mr" + (isPlain ? "\\mnor" : "\\mscr0\\msty\(style)") + " " + Self.escape(words) + "}}"
        }
        if name == "ctrlPr" { return "{" + key + runProperties([node["w:rPr"]].compactMap { $0 }) + " }" }
        if Rtf.mathGroups.contains(name) {
            return "{" + (name.hasPrefix("oMath") ? "\\*" : "") + key + " " + node.children.map(math).joined() + "}"
        }
        if Rtf.mathChars.contains(name) { return "{" + key + " " + Self.escape(node.value ?? "") + "}" }
        if Rtf.mathFlags.contains(name) { return "{" + key + (["0", "false", "off"].contains(node.value ?? "1") ? " off}" : " on}") }
        if let value = node.value, Rtf.mathEnums[name]?.contains(value) == true || Rtf.mathNumbers.contains(name) && Int(value) != nil { return "{" + key + " " + value + "}" }
        return ""
    }

    private func picture(_ node: XmlNode) throws -> String {
        guard let id = node.find("a:blip")?.attributes["r:embed"], let file = relations[id], let extent = node.find("wp:extent") else { return "" }
        func goal(_ key: String) -> Int { max(1, (extent.attributes[key].flatMap(Int.init) ?? 0) / 635) }
        if pictures[file] == nil, let data = try zip.file(file), data.count >= 24 {
            guard data.count <= Rtf.blobLimit else { throw Rtf.Failure.tooLarge }
            let bytes = Array(data.prefix(24))
            func dimension(_ at: Int) -> UInt32 { bytes[at..<at + 4].reduce(0) { $0 * 256 + UInt32($1) } }
            guard dimension(16) <= 12_000, dimension(20) <= 12_000 else { throw Rtf.Failure.tooLarge }
            let digits = Array("0123456789abcdef".utf8)
            var hex: [UInt8] = []
            hex.reserveCapacity(data.count * 2 + data.count / 64)
            for (n, byte) in data.enumerated() {
                if n % 64 == 0 { hex.append(10) }
                hex.append(digits[Int(byte >> 4)])
                hex.append(digits[Int(byte & 15)])
            }
            pictures[file] = (String(decoding: hex, as: UTF8.self), Int(dimension(16)), Int(dimension(20)))
        }
        guard let image = pictures[file] else { return "" }
        pictureBytes += image.hex.utf8.count
        guard pictureBytes < Rtf.limit else { throw Rtf.Failure.tooLarge }
        return "{\\pict\\pngblip\\picw\(image.width)\\pich\(image.height)\\picwgoal\(goal("cx"))\\pichgoal\(goal("cy"))" + image.hex + "}"
    }

    private func table(_ node: XmlNode, depth: Int) throws -> String {
        guard depth <= 12 else { throw Rtf.Failure.tooLarge }
        let nested = depth > 1, properties = node["w:tblPr"]
        let widths = node["w:tblGrid"]?.all("w:gridCol").map { $0.attributes["w:w"].flatMap(Int.init) ?? 1000 } ?? []
        let align = ["center": "\\trqc", "right": "\\trqr"][properties?["w:jc"]?.value ?? ""] ?? "\\trql"
        let rows = node.all("w:tr")
        return try rows.enumerated().map { r, row in
            var edge = 0, column = 0, cells: [Cell] = []
            for cell in row.all("w:tc") {
                let own = cell["w:tcPr"], count = min(256, max(1, own?["w:gridSpan"]?.value.flatMap(Int.init) ?? 1))
                let width = (own?["w:tcW"]?.attributes["w:w"].flatMap(Int.init) ?? 1000) / count
                var controls = ""
                if let merge = own?["w:vMerge"] { controls += merge.value == "restart" ? "\\clvmgf" : "\\clvmrg" }
                if let fill = own?["w:shd"]?.attributes["w:fill"] { controls += "\\clcbpat\(color(fill))" }
                if let vertical = ["top": "clvertalt", "center": "clvertalc", "bottom": "clvertalb"][own?["w:vAlign"]?.value ?? ""] { controls += "\\" + vertical }
                for (rtf, xml) in [("l", "left"), ("r", "right"), ("t", "top"), ("b", "bottom"), ("tl", "tl2br"), ("tr", "tr2bl")] {
                    let outer = xml == "left" ? column == 0 : xml == "right" ? column + count >= widths.count : xml == "top" ? r == 0 : r == rows.count - 1
                    let fallback = outer ? xml : xml == "left" || xml == "right" ? "insideV" : "insideH"
                    let line = own?["w:tcBorders"]?["w:" + xml] ?? (rtf.count == 1 ? properties?["w:tblBorders"]?["w:" + fallback] : nil)
                    if let line, !["nil", "none"].contains(line.value ?? "none") {
                        let w = (line.attributes["w:sz"].flatMap(Int.init) ?? 4) * 20 / 8
                        let side = ["tl": "cldgll", "tr": "cldglu"][rtf] ?? "clbrdr" + rtf
                        controls += "\\\(side)\\brdrs\\brdrw\(w)\\brdrcf\(color(line.attributes["w:color"]))"
                    }
                }
                let inner = try blocks(cell, depth: depth)
                for n in 0..<count {
                    edge += max(1, widths.indices.contains(column) ? widths[column] : width)
                    column += 1
                    let merge = count == 1 ? "" : n == 0 ? "\\clmgf" : "\\clmrg"
                    cells.append(Cell(edge: edge, controls: controls + merge, content: n == 0 ? inner : nil))
                }
            }
            let height = row["w:trPr"]?["w:trHeight"]?.value.flatMap(Int.init) ?? 0
            let header = row["w:trPr"]?.isOn("w:tblHeader") == true ? "\\trhdr" : ""
            let definition = "\\trowd" + align + header + "\\trrh\(height)" + cells.map { $0.controls + "\\cellx\($0.edge)" }.joined()
            let contents = cells.map { cell -> String in
                var inner = cell.content ?? ""
                if inner.hasSuffix("\\par\n") { inner.removeLast(5) }
                if inner.isEmpty || inner.hasSuffix("\n") { inner += "\\pard\\intbl\\itap\(depth) " }
                return inner + (nested ? "\\nestcell " : "\\cell ")
            }.joined()
            if nested { return contents + "{\\*\\nesttableprops" + definition + "\\nestrow}{\\nonesttables\\par}\n" }
            return definition + "\n" + contents + "\\row\n"
        }.joined()
    }
}
