import CoreBase

final class RtfReader {
    private struct Font { var name: String; var page: Int? }
    private struct Look {
        var font: Int?, alternate: Int?, east: Int?, size = 24, color = 0, underColor = 0
        var bold = false, italic = false, hidden = false, eastActive = false, highActive = false
        var underline: String?, emphasis: String?, script = 0, position = 0
    }
    private struct Para {
        var align = "left", left = 0, right = 0, first = 0
        var before = 0, after = 0, line = 0, multiple = false, depth = 0
        var tab = "left", leader = "none", tabs: [String] = []
        var style: Int?
    }
    private struct State {
        var look = Look(), para = Para(), page = 1252, skip = 1
    }
    private struct Characters {
        var units: [UInt16] = [], bytes: [UInt8] = [], fallback = 0
        mutating func flush(_ page: Int) {
            guard !bytes.isEmpty else { return }
            let string: String
            if bytes.allSatisfy({ $0 < 128 }) || page == 65001 { string = String(decoding: bytes, as: UTF8.self) }
            else if let decoded = Host.services.decode(Data(bytes), codepage: page), !decoded.isEmpty { string = decoded }
            else {
                let latin = Array("€�‚ƒ„…†‡ˆ‰Š‹Œ�Ž��‘’“”•–—˜™š›œ�žŸ".utf16)
                units += bytes.map { page == 1252 && (128...159).contains($0) ? latin[Int($0) - 128] : UInt16($0) }
                bytes.removeAll(keepingCapacity: true)
                return
            }
            units += string.utf16
            bytes.removeAll(keepingCapacity: true)
        }
        mutating func byte(_ b: UInt8) {
            if fallback > 0 { fallback -= 1 } else { bytes.append(b) }
        }
        mutating func unicode(_ n: Int, skip: Int, page: Int) {
            flush(page)
            if (-32768...65535).contains(n) { units.append(UInt16(truncatingIfNeeded: n)) }
            fallback = skip
        }
        mutating func take(_ page: Int) -> String {
            flush(page)
            let out = String(decoding: units, as: UTF16.self)
            units.removeAll(keepingCapacity: true)
            return out
        }
    }

    private let source: RtfTokens
    private var fonts: [Int: Font] = [:], colors: [String?] = [], defaultFont: Int?
    private var styles: [Int: (String, Int?)] = [:], styleControls: [Int: Range<Int>] = [:]
    private var imageIds: [Data: String] = [:]
    private var files: [String: Data] = [:], relationships: [String] = [], blobBytes = 0, textBytes = 0, xmlBytes = 0
    private var characters = Characters(), paragraph: [String] = [], blocks: [String] = []
    private var label: String?, paragraphs = 0
    private var activePara = Para()
    private var levels: [RtfTable] = []
    private var tableDepth = 0
    private let ignored = Set(("fonttbl colortbl stylesheet info generator filetbl listtable listoverridetable revtbl rsidtbl latentstyles xmlnstbl mmathPr mathPr header headerl headerr headerf footer footerl footerr footerf nonesttables footnote annotation atnauthor atnid shpinst shptxt private pictprop datastore themedata colorschememapping background pn pnseclvl bkmkstart bkmkend fldinst objdata").split(separator: " ").map(String.init))

    init(_ data: Data) throws { source = try RtfTokens(data) }

    func wordFiles() throws -> [String: Data] {
        let range = 2..<source.tokens.count
        var state = State()
        for i in range {
            switch source.tokens[i] {
            case .control("ansicpg", let page?): state.page = page
            case .control("mac", _): state.page = 10000
            case .control("pc", _): state.page = 437
            case .control("pca", _): state.page = 850
            case .control("deff", let font?): defaultFont = font
            case .group: break
            default: continue
            }
            if case .group = source.tokens[i] { break }
        }
        for (head, body) in source.groups(range) {
            switch head.name {
            case "fonttbl": try readFonts(body, state)
            case "colortbl": try readColors(body)
            case "stylesheet": try readStyles(body, state)
            default: break
            }
        }
        try walk(range, &state)
        try flushText(state)
        if !paragraph.isEmpty || label != nil { try finishParagraph() }
        while !levels.isEmpty { try closeTable() }
        guard !blocks.isEmpty else { throw Rtf.Failure.damaged }
        let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/"
        let drawing = "http://schemas.openxmlformats.org/drawingml/2006/"
        let namespace = """
        xmlns:w="\(word)" xmlns:m="\(office)math" xmlns:r="\(office)relationships" xmlns:rtf="urn:papersmith:rtf" xmlns:wp="\(drawing)wordprocessingDrawing" xmlns:pic="\(drawing)picture" xmlns:a="\(drawing)main" xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office"
        """
        let document = "<w:document \(namespace)><w:body>" + blocks.joined() + "</w:body></w:document>"
        files["word/document.xml"] = Data(document.utf8)
        let links = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" + relationships.joined() + "</Relationships>"
        files["word/_rels/document.xml.rels"] = Data(links.utf8)
        if !styles.isEmpty {
            let defaultStyle = Xml.tag("w:docDefaults", [:], Xml.tag("w:rPrDefault", [:], runProperties(State().look)))
            files["word/styles.xml"] = Data(("<w:styles xmlns:w=\"\(word)\">" + defaultStyle + styles.keys.sorted().compactMap { styles[$0]?.0 }.joined() + "</w:styles>").utf8)
        }
        return files
    }

    private func count(_ n: Int) throws {
        textBytes += n
        if textBytes > 4 << 20 { throw Rtf.Failure.tooLarge }
    }

    private func codepage(_ state: State) -> Int {
        let look = state.look
        return fonts[(look.eastActive ? look.east ?? look.alternate : look.highActive ? look.alternate : look.font) ?? look.font ?? defaultFont ?? -1]?.page ?? state.page
    }

    private func color(_ index: Int) -> String? { colors.indices.contains(index) ? colors[index] : nil }

    private func readFonts(_ range: Range<Int>, _ state: State) throws {
        func add(_ body: Range<Int>, id: Int) throws {
            var charset: Int?, page: Int?
            for i in body {
                if case .control("fcharset", let n) = source.tokens[i] { charset = n }
                if case .control("cpg", let n) = source.tokens[i] { page = n }
            }
            let explicit = page ?? charset.flatMap { $0 == 0 || $0 == 1 ? nil : Rtf.charsets[$0] }
            var own = state
            own.page = explicit ?? state.page
            let name = String(try plain(body, own).dropLastIfSemicolon()).trimmed()
            if !name.isEmpty, name.utf16.count <= 255, fonts.count < 4096 { fonts[id] = Font(name: name, page: explicit) }
        }
        var i = range.lowerBound, start = i, id: Int?
        while i < range.upperBound {
            switch source.tokens[i] {
            case .group(let end):
                let head = source.head(i + 1..<end)
                if head.name == "f", let n = head.value { try add(head.first..<end, id: n) }
                i = end
                continue
            case .control("f", let n?):
                if let id { try add(start..<i, id: id) }
                id = n
                start = i + 1
            default: break
            }
            i += 1
        }
        if let id { try add(start..<range.upperBound, id: id) }
    }

    private func readColors(_ range: Range<Int>) throws {
        var rgb = [0, 0, 0], set = false, i = range.lowerBound
        while i < range.upperBound {
            switch source.tokens[i] {
            case .group(let end): i = end; continue
            case .control(let key, let value?):
                if let component = ["red", "green", "blue"].firstIndex(of: key) { rgb[component] = min(255, max(0, value)); set = true }
            case .bytes(let bytes):
                try count(bytes.count)
                for b in source.bytes[bytes] where b == 59 {
                    guard colors.count < 4096 else { throw Rtf.Failure.tooLarge }
                    colors.append(set ? rgb.map { hexText($0, 2).uppercased() }.joined() : nil)
                    rgb = [0, 0, 0]; set = false
                }
            default: break
            }
            i += 1
        }
    }

    private func readStyles(_ range: Range<Int>, _ state: State) throws {
        for (head, body) in source.groups(range) where head.name == "s" {
            guard let id = head.value, styleControls.count < 512, body.count <= 128 else { continue }
            styleControls[id] = body
        }
        for (id, body) in styleControls {
            var state = state, based: Int?, outline: Int?
            for i in body {
                guard case .control(let name, let value) = source.tokens[i] else { continue }
                if name == "sbasedon" { based = value }
                if name == "outlinelevel" { outline = value }
                _ = format(name, value, &state)
            }
            var p = paraProperties(state.para)
            if let outline, (0...8).contains(outline) { p += Xml.value("w:outlineLvl", outline) }
            let inner = (based.map { Xml.value("w:basedOn", "rtf\($0)") } ?? "") + Xml.tag("w:pPr", [:], p) + runProperties(state.look)
            styles[id] = (Xml.tag("w:style", ["w:styleId": "rtf\(id)", "w:type": "paragraph"], inner), based)
        }
    }

    private static let symbols = ["~": "\u{A0}", "-": "\u{AD}", "_": "\u{2011}", "emdash": "—", "endash": "–", "emspace": "\u{2003}",
                                  "enspace": "\u{2002}", "qmspace": "\u{2005}", "bullet": "•", "lquote": "‘", "rquote": "’", "ldblquote": "“", "rdblquote": "”"]

    /// 字符回退按输入字符计数，连续的旧编码字节一起解码。
    private func characters(_ token: RtfTokens.Token, into output: inout Characters, _ state: inout State) throws -> Bool {
        let page = codepage(state)
        switch token {
        case .bytes(let range):
            try count(range.count)
            for b in source.bytes[range] where b != 0 { output.byte(b) }
        case .byte(let b): try count(1); output.byte(b)
        case .control("uc", let n?): state.skip = min(32, max(0, n))
        case .control("u", let n?): try count(2); output.unicode(n, skip: state.skip, page: page)
        case .control(let name, _) where Self.symbols[name] != nil:
            if output.fallback > 0 { output.fallback -= 1 }
            else { try count(2); output.flush(page); output.units += Self.symbols[name]!.utf16 }
        default: return false
        }
        return true
    }

    private func plain(_ range: Range<Int>, _ initial: State, tabs: Bool = true) throws -> String {
        var state = initial, chars = Characters(), i = range.lowerBound, out = ""
        while i < range.upperBound {
            let token = source.tokens[i]
            if try characters(token, into: &chars, &state) { i += 1; continue }
            switch token {
            case .group(let end):
                let head = source.head(i + 1..<end)
                if !head.optional, !ignored.contains(head.name) {
                    out += chars.take(codepage(state))
                    out += try plain(i + 1..<end, state, tabs: tabs)
                }
                i = end
                continue
            case .control("tab", _) where tabs:
                if chars.fallback > 0 { chars.fallback -= 1 } else { chars.flush(codepage(state)); chars.units.append(9) }
            case .control(let name, let n):
                if changesEncoding(name) { chars.flush(codepage(state)) }
                _ = format(name, n, &state)
            default: break
            }
            i += 1
        }
        return out + chars.take(codepage(state))
    }

    private func changesEncoding(_ name: String) -> Bool { ["ansicpg", "f", "af", "dbch", "loch", "hich", "plain", "cpg"].contains(name) }

    private func format(_ name: String, _ n: Int?, _ state: inout State) -> Bool {
        let value = n ?? 1, limit = 300_000
        if let align = Rtf.alignments[name] { state.para.align = align; return true }
        if let tab = Rtf.tabKinds[name] { state.para.tab = tab; return true }
        if let leader = Rtf.tabLeaders[name] { state.para.leader = leader; return true }
        if let u = Rtf.underlines.firstIndex(of: name) { state.look.underline = value == 0 ? nil : WordMap.underlines[u]; return true }
        if let em = Rtf.emphasis.firstIndex(of: name) { state.look.emphasis = value == 0 ? nil : Rtf.emphasisNames[em]; return true }
        switch name {
        case "plain": state.look = Look()
        case "pard": state.para = Para()
        case "ansicpg", "cpg": if (1...65535).contains(value) { state.page = value }
        case "f": if state.look.eastActive { state.look.east = n } else { state.look.font = n }
        case "af":
            if state.look.eastActive { state.look.east = n } else { state.look.alternate = n }
        case "loch", "hich", "dbch": (state.look.eastActive, state.look.highActive) = (name == "dbch", name == "hich")
        case "fs": state.look.size = min(800, max(2, value))
        case "b": state.look.bold = value != 0
        case "i": state.look.italic = value != 0
        case "v": state.look.hidden = value != 0
        case "cf": state.look.color = value
        case "ulc": state.look.underColor = value
        case "ulnone": state.look.underline = nil
        case "super", "sub", "nosupersub": state.look.script = value == 0 ? 0 : name == "super" ? 1 : name == "sub" ? -1 : 0
        case "up", "dn": state.look.position = min(800, max(-800, n ?? 6)) * (name == "dn" ? -1 : 1)
        case "li", "lin": state.para.left = min(limit, max(-limit, value))
        case "ri", "rin": state.para.right = min(limit, max(-limit, value))
        case "fi": state.para.first = min(limit, max(-limit, value))
        case "sb": state.para.before = min(limit, max(0, value))
        case "sa": state.para.after = min(limit, max(0, value))
        case "sl": state.para.line = min(limit, max(-limit, value))
        case "slmult": state.para.multiple = value == 1
        case "tx", "tb":
            if state.para.tabs.count < 128, (1...limit).contains(value) {
                state.para.tabs.append(Xml.tag("w:tab", ["w:val": name == "tb" ? "bar" : state.para.tab, "w:leader": state.para.leader, "w:pos": value]))
            }
            (state.para.tab, state.para.leader) = ("left", "none")
        case "intbl": state.para.depth = value == 0 ? 0 : max(1, state.para.depth)
        case "itap": state.para.depth = min(12, max(0, value))
        case "s": if let n, styles[n] != nil { state.para.style = n }
        default: return false
        }
        return true
    }

    private func runProperties(_ look: Look) -> String {
        let font = look.font ?? look.alternate ?? defaultFont ?? -1
        let latin = fonts[font]?.name, east = look.east.flatMap { fonts[$0]?.name }
        var out = Xml.value("w:sz", look.size)
        if let latin { out += Xml.tag("w:rFonts", ["w:ascii": latin, "w:eastAsia": east ?? latin]) }
        if look.bold { out += "<w:b/>" }
        if look.italic { out += "<w:i/>" }
        if look.hidden { out += "<w:vanish/>" }
        if let ink = color(look.color) { out += Xml.value("w:color", ink) }
        if let u = look.underline {
            out += color(look.underColor).map { Xml.tag("w:u", ["w:val": u, "w:color": $0]) } ?? Xml.value("w:u", u)
        }
        if let em = look.emphasis { out += Xml.value("w:em", em) }
        if look.script != 0 { out += Xml.value("w:vertAlign", look.script > 0 ? "superscript" : "subscript") }
        if look.position != 0 { out += Xml.value("w:position", look.position) }
        return Xml.tag("w:rPr", [:], out)
    }

    private func paraProperties(_ p: Para) -> String {
        var out = p.style.map { Xml.value("w:pStyle", "rtf\($0)") } ?? ""
        out += Xml.value("w:jc", p.align)
        out += Xml.tag("w:ind", ["w:left": p.left, "w:right": p.right, (p.first < 0 ? "w:hanging" : "w:firstLine"): abs(p.first)])
        out += Xml.tag("w:spacing", ["w:before": p.before, "w:after": p.after, "w:line": abs(p.line),
                                   "w:lineRule": p.multiple ? "auto" : p.line < 0 ? "exact" : "atLeast"])
        if !p.tabs.isEmpty { out += Xml.tag("w:tabs", [:], p.tabs.joined()) }
        return out
    }

    private func emit(_ xml: String, _ state: State) throws {
        guard !xml.isEmpty else { return }
        try switchDepth(state.para.depth)
        activePara = state.para
        try account(xml)
        paragraph.append(xml)
    }

    private func account(_ xml: String) throws {
        xmlBytes += xml.utf8.count
        if xmlBytes > 24 << 20 { throw Rtf.Failure.tooLarge }
    }

    private func flushText(_ state: State) throws {
        let value = characters.take(codepage(state))
        if !value.isEmpty {
            // 同一组里的文字由读入时确定所在的单元格。
            let xml = Xml.tag("w:r", [:], runProperties(state.look) + Xml.tag("w:t", [:], Xml.escape(value)))
            try account(xml)
            paragraph.append(xml)
        }
    }

    private func finishParagraph() throws {
        guard paragraph.count <= 8192 else { throw Rtf.Failure.tooLarge }
        paragraphs += 1
        guard paragraphs <= 30_000 else { throw Rtf.Failure.tooLarge }
        if let label {
            paragraph.insert(Xml.tag("w:r", [:], Xml.tag("w:t", [:], Xml.escape(label.swapping("\t", for: " ")))), at: 0)
            self.label = nil
        }
        let properties = paraProperties(activePara)
        try account(properties)
        let xml = Xml.tag("w:p", [:], Xml.tag("w:pPr", [:], properties) + paragraph.joined())
        paragraph.removeAll(keepingCapacity: true)
        if levels.isEmpty { blocks.append(xml) } else { levels[levels.count - 1].blocks.append(xml) }
    }

    private func walk(_ range: Range<Int>, _ state: inout State) throws {
        var i = range.lowerBound
        while i < range.upperBound {
            let token = source.tokens[i]
            switch token {
            case .bytes, .byte, .control("u", _), .control("uc", _):
                if case .control("uc", _) = token {} else {
                    try switchDepth(state.para.depth)
                    activePara = state.para
                }
                _ = try characters(token, into: &characters, &state)
            case .group(let end):
                try flushText(state)
                let head = source.head(i + 1..<end), body = head.first..<end
                if head.name != "nonshppict" { hasShapePicture = false }
                var local = state
                try group(head, body, whole: i + 1..<end, &local)
                try flushText(local)
                characters.fallback = 0
                i = end
                continue
            case .control(let name, let n):
                if Self.symbols[name] != nil {
                    try switchDepth(state.para.depth)
                    activePara = state.para
                    _ = try characters(token, into: &characters, &state)
                    break
                }
                if name == "uc" { break }
                try flushText(state)
                switch name {
                case "par":
                    try switchDepth(state.para.depth)
                    activePara = state.para
                    try finishParagraph()
                case "tab", "line", "page":
                    if characters.fallback > 0 { characters.fallback -= 1; break }
                    try emit(Xml.tag("w:r", [:], name == "tab" ? "<w:tab/>" : name == "page" ? "<w:br w:type=\"page\"/>" : "<w:br/>"), state)
                case "trowd":
                    // 顶层行的定义写在单元格前；嵌套行通常写在末尾。
                    try startRow(max(1, state.para.depth))
                case "cell", "nestcell":
                    try finishCell(name == "cell" ? 1 : max(2, state.para.depth))
                    tableDepth = 0
                case "row", "nestrow":
                    try finishRow(name == "row" ? 1 : max(2, state.para.depth))
                    tableDepth = 0
                default:
                    if tableDepth > 0, let table = levels.last, table.control(name, n, color: color) { break }
                    if name == "s", let n { applyStyle(n, to: &state) }
                    if format(name, n, &state), !paragraph.isEmpty, levels.count == state.para.depth { activePara = state.para }
                }
            case .binary: break
            }
            i += 1
        }
    }

    private func applyStyle(_ id: Int, to state: inout State) {
        var seen: Set<Int> = [], chain: [Range<Int>] = [], next: Int? = id
        while let key = next, seen.count < 16, seen.insert(key).inserted, let range = styleControls[key] {
            chain.append(range)
            next = styles[key]?.1
        }
        for range in chain.reversed() {
            for i in range {
                if case .control(let name, let n) = source.tokens[i], !["s", "sbasedon", "snext"].contains(name) { _ = format(name, n, &state) }
            }
        }
    }

    private func group(_ head: RtfTokens.Head, _ body: Range<Int>, whole: Range<Int>, _ state: inout State) throws {
        switch head.name {
        case "mmath", "moMath", "moMathPara":
            guard body.count <= 16_000 else { throw Rtf.Failure.tooLarge }
            let items = try mathChildren(body, state)
            if !items.isEmpty {
                let name = head.name == "moMathPara" ? "m:oMathPara" : "m:oMath"
                let xml = head.name == "mmath" && (items.hasPrefix("<m:oMath>") || items.hasPrefix("<m:oMathPara>")) ? items : Xml.tag(name, [:], items)
                try emit(xml, state)
            }
        case "pict": try emit(picture(body).map { Xml.tag("w:r", [:], drawing($0)) } ?? "", state)
        case "shppict", "nonshppict":
            // Word 常给同一张图两种表示；已有主图时跳过紧随其后的替代图。
            if head.name == "nonshppict", hasShapePicture { hasShapePicture = false; return }
            let old = relationships.count
            try walk(body, &state)
            hasShapePicture = head.name == "shppict" && relationships.count > old
        case "field":
            let parts = source.groups(body)
            let instruction = try parts.first { $0.0.name == "fldinst" }.map { try plain($0.1, state) } ?? ""
            if instruction.utf8.count <= 4096, instruction.trimmed().lowercased().hasPrefix("eq ") {
                try emit(Xml.tag("w:fldSimple", ["w:instr": instruction], ""), state)
            } else if let (_, result) = parts.first(where: { $0.0.name == "fldrslt" }) { try walk(result, &state) }
        case "object": try emit(object(body), state)
        case "pntext", "listtext":
            try switchDepth(state.para.depth)
            activePara = state.para
            label = try plain(body, state)
        case "nesttableprops":
            let depth = max(2, levels.count)
            try startRow(depth)
            state.para.depth = depth
            try walk(body, &state)
        case "upr":
            if let (_, unicode) = source.groups(body).first(where: { $0.0.name == "ud" }) { try walk(unicode, &state) }
            else if let (_, legacy) = source.groups(body).first { try walk(legacy, &state) }
        default:
            if !head.optional, !ignored.contains(head.name) { try walk(whole, &state) }
        }
    }

    private var hasShapePicture = false

    private func switchDepth(_ depth: Int) throws {
        if depth != levels.count, !paragraph.isEmpty || label != nil { try finishParagraph() }
        while levels.count > depth { try closeTable() }
        while levels.count < depth { levels.append(RtfTable()) }
    }

    private func startRow(_ depth: Int) throws {
        try switchDepth(depth)
        guard let row = levels.last else { return }
        row.resetDefinition()
        tableDepth = depth
    }

    private func finishCell(_ depth: Int) throws {
        try switchDepth(depth)
        if !paragraph.isEmpty || label != nil { try finishParagraph() }
        try levels[depth - 1].finishCell()
    }

    private func finishRow(_ depth: Int) throws {
        try switchDepth(depth)
        if !paragraph.isEmpty || label != nil { try finishParagraph() }
        try levels[depth - 1].finishRow()
    }

    private func closeTable() throws {
        guard let table = levels.popLast() else { return }
        tableDepth = 0
        let xml = try table.xml()
        if !xml.isEmpty {
            if let outer = levels.last { outer.blocks.append(xml) } else { blocks.append(xml) }
        }
    }
}

private extension String {
    func dropLastIfSemicolon() -> Substring { last == ";" ? dropLast() : self[...] }
}

private extension RtfReader {
    private func mathChildren(_ range: Range<Int>, _ state: State) throws -> String {
        // Word 给每段字外面再套一组字体，控制字写在里面那组 \mr 的前面，要一路带进去
        var i = range.lowerBound, out = "", start = i, entry = state, local = state
        func text(_ end: Int) throws {
            guard start < end else { return }
            let value = try plain(start..<end, entry)
            if !value.trimmed().isEmpty {
                let xml = Xml.tag("m:r", [:], runProperties(local.look) + Xml.tag("m:t", [:], Xml.escape(value)))
                try account(xml)
                out += xml
            }
        }
        while i < range.upperBound {
            if case .group(let end) = source.tokens[i] {
                try text(i)
                let head = source.head(i + 1..<end)
                if head.name.hasPrefix("m") { out += try mathGroup(head, head.first..<end, local) }
                else if !head.optional, !ignored.contains(head.name) { out += try mathChildren(i + 1..<end, local) }
                i = end
                start = i
                entry = local
            } else {
                if case .control(let name, let n) = source.tokens[i] { _ = format(name, n, &local) }
                i += 1
            }
        }
        try text(i)
        return out
    }

    private func mathGroup(_ head: RtfTokens.Head, _ range: Range<Int>, _ initial: State) throws -> String {
        guard head.name.hasPrefix("m") else { return "" }
        let name = String(head.name.dropFirst())
        if Rtf.mathChars.contains(name) { return Xml.value("m:" + name, try plain(range, initial)) }
        if Rtf.mathFlags.contains(name) || Rtf.mathNumbers.contains(name) || Rtf.mathEnums[name] != nil {
            var raw = head.value
            if raw == nil {
                for i in range {
                    if case .control(head.name, let n?) = source.tokens[i] { raw = n; break }
                }
            }
            // Word 写的是文字，如 {\mtype noBar}、{\mgrow on}；别的程序也有写数字的
            let word = raw == nil ? try plain(range, initial).trimmed() : ""
            if let values = Rtf.mathEnums[name] {
                let known = raw.map { values.indices.contains($0) ? values[$0] : "" } ?? (values.contains(word) ? word : "")
                return known.isEmpty ? "" : Xml.value("m:" + name, known)
            }
            return Xml.value("m:" + name, raw ?? Int(word) ?? (["off", "false"].contains(word) ? 0 : 1))
        }
        guard Rtf.mathGroups.contains(name) else { return "" }
        if name == "r" || name == "ctrlPr" || name == "rPr" {
            var i = range.lowerBound, state = initial, props = "", value = "", start = i
            while i < range.upperBound {
                switch source.tokens[i] {
                case .group(let end):
                    value += try plain(start..<i, state)
                    let child = source.head(i + 1..<end)
                    props += try mathGroup(child, child.first..<end, state)
                    i = end
                    start = i
                    continue
                case .control(let key, let n):
                    if key == "msty", let n, let values = Rtf.mathEnums["sty"], values.indices.contains(n) { props += Xml.value("m:sty", values[n]) }
                    if key == "mnor" { props += Xml.value("m:nor", n ?? 1) }
                    _ = format(key, n, &state)
                default: break
                }
                i += 1
            }
            if name == "rPr" { return Xml.tag("m:rPr", [:], props) }
            if name == "ctrlPr" { return Xml.tag("m:ctrlPr", [:], runProperties(state.look)) }
            value += try plain(start..<i, state)
            let own = props.hasPrefix("<m:rPr>") || props.isEmpty ? props : Xml.tag("m:rPr", [:], props)
            let xml = Xml.tag("m:r", [:], own + runProperties(state.look) + Xml.tag("m:t", [:], Xml.escape(value)))
            try account(xml)
            return xml
        }
        return Xml.tag("m:" + name, [:], try mathChildren(range, initial))
    }

    struct Picture {
        var id: String, width: Int, height: Int, crop: [Int] = []
    }

    func blob(_ range: Range<Int>) throws -> Data? {
        var out: [UInt8] = [], high: UInt8?, i = range.lowerBound
        while i < range.upperBound {
            switch source.tokens[i] {
            case .group(let end): i = end; continue
            case .bytes(let bytes):
                guard bytes.count <= Rtf.blobLimit * 3 else { throw Rtf.Failure.tooLarge }
                for b in source.bytes[bytes] {
                    if b == 32 || b == 9 { continue }
                    guard let digit = RtfTokens.hex(b) else { return nil }
                    if let first = high { out.append(first << 4 | digit); high = nil }
                    else { high = digit }
                    if out.count > Rtf.blobLimit { throw Rtf.Failure.tooLarge }
                }
            case .binary(let bytes):
                guard high == nil else { return nil }
                guard out.count <= Rtf.blobLimit - bytes.count else { throw Rtf.Failure.tooLarge }
                out += source.bytes[bytes]
            case .byte(let byte): out.append(byte)
            default: break
            }
            guard out.count <= Rtf.blobLimit else { throw Rtf.Failure.tooLarge }
            i += 1
        }
        guard high == nil, !out.isEmpty else { return nil }
        blobBytes += out.count
        guard blobBytes <= Rtf.limit else { throw Rtf.Failure.tooLarge }
        return Data(out)
    }

    func store(_ data: Data, ext: String) -> String {
        let id = "rId\(relationships.count + 1)", path = "media/\(id).\(ext)"
        relationships.append(Xml.tag("Relationship", ["Id": id, "Target": path]))
        files["word/" + path] = data
        return id
    }

    func picture(_ range: Range<Int>) throws -> Picture? {
        var ext: String?, properties: [String: Int] = [:], i = range.lowerBound
        while i < range.upperBound {
            switch source.tokens[i] {
            case .group(let end): i = end; continue
            case .control(let name, let n):
                if let type = ["pngblip": "png", "jpegblip": "jpg", "emfblip": "emf", "wmetafile": "wmf"][name] { ext = type }
                if let n { properties[name] = n }
            default: break
            }
            i += 1
        }
        guard let ext, let data = try blob(range) else { return nil }
        let px: (Int, Int)?
        if ext == "png" {
            let head = Array(data.prefix(24))
            guard head.count == 24, head.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                  head[12..<16].elementsEqual("IHDR".utf8) else { return nil }
            func size(_ at: Int) -> UInt32 { head[at..<at + 4].reduce(0) { $0 * 256 + UInt32($1) } }
            let width = size(16), height = size(20)
            guard width <= 12_000, height <= 12_000 else { throw Rtf.Failure.tooLarge }
            px = (Int(width), Int(height))
        } else if ext == "jpg" {
            guard let size = jpegSize(data) else { return nil }
            px = size
        } else {
            guard Metafile.recognizes(data) else { return nil }
            px = nil
        }
        if let (w, h) = px, !(w > 0 && h > 0 && w <= 12_000 && h <= 12_000 && w * h <= 32_000_000) { throw Rtf.Failure.tooLarge }
        let width = max(20, min(60_000, properties["picwgoal"] ?? (px?.0 ?? 100) * 15))
        let height = max(20, min(60_000, properties["pichgoal"] ?? (px?.1 ?? 100) * 15))
        let crop = ["piccropl", "piccropt", "piccropr", "piccropb"].enumerated().map { i, key in max(0, min(i % 2 == 0 ? width : height, properties[key] ?? 0)) }
        let id = imageIds[data] ?? store(data, ext: ext)
        imageIds[data] = id
        return Picture(id: id, width: width, height: height, crop: crop)
    }

    func jpegSize(_ data: Data) -> (Int, Int)? {
        let bytes = Array(data)
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var i = 2
        while i + 3 < bytes.count, bytes[i] == 0xFF {
            i += 1
            let marker = bytes[i]
            if marker == 0xFF { continue }
            if marker == 0xDA || marker == 0xD9 { return nil }
            let size = Int(bytes[i + 1]) * 256 + Int(bytes[i + 2])
            guard size >= 2, size <= bytes.count - i - 1 else { return nil }
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker), size >= 7 {
                let height = Int(bytes[i + 4]) * 256 + Int(bytes[i + 5])
                let width = Int(bytes[i + 6]) * 256 + Int(bytes[i + 7])
                return (width, height)
            }
            i += size + 1
        }
        return nil
    }

    func drawing(_ pic: Picture) -> String {
        let extent = Xml.tag("wp:extent", ["cx": pic.width * 635, "cy": pic.height * 635])
        let blip = Xml.tag("a:blip", ["r:embed": pic.id])
        func fraction(_ index: Int) -> Int64 { Int64(pic.crop[index]) * 100_000 / Int64(index % 2 == 0 ? pic.width : pic.height) }
        let crop = pic.crop.contains { $0 > 0 } ? Xml.tag("a:srcRect", ["l": fraction(0), "t": fraction(1), "r": fraction(2), "b": fraction(3)]) : ""
        return Xml.tag("w:drawing", [:], Xml.tag("wp:inline", [:], extent + Xml.tag("pic:pic", [:], blip + crop)))
    }

    func object(_ body: Range<Int>) throws -> String {
        let parts = source.groups(body)
        let kind = try parts.first { $0.0.name == "objclass" }.map { try plain($0.1, State()).trimmed() } ?? ""
        func preview(_ range: Range<Int>) throws -> Picture? {
            for (head, body) in source.groups(range) {
                if head.name == "pict", let picture = try picture(body) { return picture }
                if ["shppict", "nonshppict"].contains(head.name), let picture = try preview(body) { return picture }
            }
            return nil
        }
        var visual = ""
        if let (_, range) = parts.first(where: { $0.0.name == "result" }), let pic = try preview(range) {
            let image = Xml.tag("v:shape", ["style": "width:\(Double(pic.width) / 20)pt;height:\(Double(pic.height) / 20)pt"], Xml.tag("v:imagedata", ["r:id": pic.id]))
            visual = Xml.tag("w:pict", [:], image)
        }
        if (kind.lowercased().hasPrefix("equation") || kind.lowercased().hasPrefix("mathtype")), let (_, range) = parts.first(where: { $0.0.name == "objdata" }),
           let blob = try blob(range), let native = nativeObject(blob) {
            let ole = Xml.tag("o:OLEObject", ["ProgID": kind, "r:id": store(native, ext: "bin"), "rtf:native": "1"])
            return Xml.tag("w:r", [:], Xml.tag("w:object", [:], visual + ole))
        }
        return visual.isEmpty ? "" : Xml.tag("w:r", [:], visual)
    }

    /// OLE 1 的类名、主题和项目之后是本机数据，可能是复合文件或 Equation Native。
    func nativeObject(_ data: Data) -> Data? {
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return data }
        let bytes = Array(data)
        var i = 0
        func next() -> Int? {
            guard i + 4 <= bytes.count else { return nil }
            let n = (0..<4).reduce(0) { $0 | Int(bytes[i + $1]) << (8 * $1) }
            i += 4
            return n
        }
        guard next() == 0x501, next() == 2 else { return nil }
        for _ in 0..<3 {
            guard let size = next(), size >= 0, size <= bytes.count - i else { return nil }
            i += size
        }
        guard let size = next(), size > 0, size <= bytes.count - i else { return nil }
        return Data(bytes[i..<i + size])
    }
}
