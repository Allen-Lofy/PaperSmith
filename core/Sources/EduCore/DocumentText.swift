import CoreBase
/// .edudoc 的写法：纯文本，记事本就能看、能改。正文在最前面，一段一行：
///
///     〔题干 题1 一类〕设 $f(x)=\frac{1}{x}$，求 $f(2)$。
///
/// 〔〕里是段落种类和设置，后面是内容，公式写成 LaTeX。和样式表不同的外观另起一行写“  样式 {…}”，只写不同的几项；播放时自己的动画写“  播放 {…}”；
/// 表格、带颜色的字这类写不成标记的内容另起一行写“  内容 […]”。图形、样式表在正文后面，图片和附带的原文件在最后。
/// 第 1 版是 JSON，照样能读。改格式时：加新的词和小节不用升版本，含义变了才升。
struct DocumentText {
    static let title = "EduPaper 文档 格式", version = 2
    /// 软件原来叫 PaperSmith，那时存的文件开头是这个
    private static let titles = [title, "PaperSmith 文档 格式"]
    private static let help = "# 纯文本，可以直接改。〔〕里是段落种类和设置，后面是内容，公式写在 $ $ 里。图片和附件在最后。"
    /// 写进文件的词，和界面上的叫法分开，界面改了文件不变
    private static let kinds: [ParagraphKind: String] = [
        .bigTitle: "大标题", .appendix: "附录", .heading1: "标题1", .heading2: "标题2", .heading3: "标题3", .smallTitle: "小标题", .subtitle: "副标题", .body: "正文",
        .questionTitle: "题目", .stem: "题干", .options: "选项", .answer: "答案", .analysis: "解析", .special: "特殊", .space: "留白", .other: "其他", .contents: "目录"]
    private static let items: [ItemKind: String] = [.bullet: "项目符号", .number: "项目编号", .multiNumber: "多级编号", .label: "项目标识"]
    private static let classes: [QuestionClass: String] = [.one: "一类", .two: "二类", .three: "三类"]
    private static let flags: [(String, WritableKeyPath<DocumentFile.Item, Bool?>)] = [("另起一页", \.startsPage), ("另起一栏", \.startsColumn), ("接下段", \.keepsNext)]

    let markup: Markup, styles: ParagraphStyleTable
    private let bases: [JsonTree]

    /// 正文是第几条，样式表里别的样式只写和它不同的几项。没有正文时是第一条
    private static func main(_ list: [StyleDefinition]) -> Int { list.firstIndex { $0.feature.kind == .body } ?? 0 }

    init(markup: Markup, styles: ParagraphStyleTable) throws {
        (self.markup, self.styles) = (markup, styles)
        bases = try styles.definitions.map { try JsonTree($0.style) }
    }

    static func recognizes(_ data: Data) -> Bool {
        let text = data.prefix(3).elementsEqual([0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        return titles.contains { text.starts(with: $0.utf8) }
    }

    // MARK: 样式和内容的短写法

    /// 段落只写和它不同的几项。没登记过的，和同类的比，再没有就和正文比；选法改了会读错旧文件
    private func base(_ feature: StyleFeature) -> JsonTree? {
        let list = styles.definitions
        let i = list.firstIndex { $0.feature.isSimilar(to: feature) } ?? list.firstIndex { $0.feature.kind == feature.kind } ?? Self.main(list)
        return bases.indices.contains(i) ? bases[i] : nil
    }

    private static func less(_ style: JsonTree, than base: JsonTree) -> JsonTree {
        guard case .object(let new) = style, case .object(let old) = base else { return style }
        var out = new.filter { old[$0.key] != $0.value }
        for key in old.keys where new[key] == nil { out[key] = .null }
        return .object(out)
    }
    private static func more(_ style: JsonTree, on base: JsonTree) -> JsonTree {
        guard case .object(let new) = style, case .object(let old) = base else { return style }
        return .object(old.merging(new) { $1 }.filter { $0.value != .null })
    }

    /// 能写成标记的几段写成字符串，其余的一个个写
    private func pieces(_ content: [Inline], keepsID: Bool) throws -> JsonTree {
        func exact(_ run: [Inline]) -> String? { let s = markup.source(of: run); return markup.parse(s) == run ? s : nil }
        var out: [JsonTree] = [], run: [Inline] = []
        func flush() {
            guard !run.isEmpty else { return }
            if let s = exact(run) { out.append(.string(s)) } else { out += run.map { .string(exact([$0])!) } }
            run = []
        }
        for inline in content {
            if exact([inline]) != nil { run.append(inline); continue }
            flush()
            out.append(try short(JsonTree(inline), keepsID: keepsID))
        }
        flush()
        return .array(out)
    }
    /// 编译器给枚举写的 {"table":{"_0":…}} 换成 {"table":…}，带格式的字写成 {"text":…,"format":…}
    private func short(_ inline: JsonTree, keepsID: Bool) throws -> JsonTree {
        if let run = inline["styled"] ?? inline["text"], let text = run["_0"], let mode = run["_1"] {
            var out: [String: JsonTree] = ["text": text]
            if mode.text != TextMode.normal.rawValue { out["mode"] = mode }
            if let format = run["_2"] { out["format"] = format }
            return .object(out)
        }
        if let table = inline["table"]?["_0"] { return .object(["table": try packed(table, keepsID: keepsID)]) }
        return try packed(inline, keepsID: keepsID)
    }
    private func long(_ piece: JsonTree) throws -> [JsonTree] {
        if let s = piece.text { return try markup.parse(s).map { try JsonTree($0) } }
        if let text = piece["text"], text.text != nil {
            var run: [String: JsonTree] = ["_0": text, "_1": piece["mode"] ?? .string(TextMode.normal.rawValue)]
            if let format = piece["format"] { run["_2"] = format }
            return [.object([run["_2"] == nil ? "text" : "styled": .object(run)])]
        }
        if let table = piece["table"] { return [.object(["table": .object(["_0": try unpacked(table)])])] }
        return [try unpacked(piece)]
    }

    /// 表格、图形、页眉里的段落也用短写法
    func packed(_ tree: JsonTree, keepsID: Bool) throws -> JsonTree {
        // 从外往里：里层的段落在写内容时再处理
        switch tree {
        case .array(let a): return .array(try a.map { try packed($0, keepsID: keepsID) })
        case .object(var o):
            for (key, value) in o {
                guard key == "paragraphs", let list = value.list else { o[key] = try packed(value, keepsID: keepsID); continue }
                o[key] = .array(try list.map { p in
                    guard p["content"] != nil, p["style"] != nil else { return try packed(p, keepsID: keepsID) }
                    let p = try p.decode(Paragraph.self), item = DocumentFile.Item(p, styles: styles, markup: markup, keepsID: keepsID)
                    var out = try JsonTree(item)
                    if let style = out["style"], let base = base(p.feature) { out["style"] = Self.less(style, than: base) }
                    if item.content != nil { out["text"] = nil; out["content"] = try pieces(p.content, keepsID: keepsID) }
                    return out
                })
            }
            return .object(o)
        default: return tree
        }
    }
    func unpacked(_ tree: JsonTree) throws -> JsonTree {
        switch tree {
        case .array(let a): return .array(try a.map(unpacked))
        case .object(var o):
            for (key, value) in o {
                guard key == "paragraphs", let list = value.list else { o[key] = try unpacked(value); continue }
                o[key] = .array(try list.map { p in
                    guard p["kind"] != nil, p["text"] != nil || p["content"] != nil else { return try unpacked(p) }
                    return try JsonTree(expanded(p).decode(DocumentFile.Item.self).paragraph(styles: styles, markup: markup))
                })
            }
            return .object(o)
        default: return tree
        }
    }
    /// 补全样式和内容，成为第 1 版里一段的写法
    private func expanded(_ item: JsonTree) throws -> JsonTree {
        var item = item
        if let content = item["content"]?.list {
            item["content"] = .array(try content.flatMap(long))
            if item["text"] == nil { item["text"] = .string("") }
        }
        if let style = item["style"] {
            var bare = item
            (bare["style"], bare["content"], bare["text"]) = (nil, nil, .string(""))
            if let base = base(try bare.decode(DocumentFile.Item.self).feature) { item["style"] = Self.more(style, on: base) }
        }
        return item
    }

    // MARK: 写

    static func write(_ file: DocumentFile, markup: Markup) throws -> Data {
        let me = try DocumentText(markup: markup, styles: file.styles), keepsID = file.wsd != nil
        var out = "\(title)\(version)\n\(help)\n"
        if !file.name.isEmpty { out += "名称 " + JsonTree.quoted(file.name) + "\n" }
        out += "\n【正文】\n"
        let styles = Set(file.styles.definitions.map(\.feature.kind))
        var questions: [UUID] = [], numbers: [UUID: Int] = [:], ids: [UUID] = [], sources: [Int: String] = [:]
        for item in file.paragraphs {
            var words = [kinds[item.kind]!]
            if let q = item.question {
                let n = numbers[q.id] ?? questions.count + 1
                if n > questions.count { questions.append(q.id); numbers[q.id] = n }
                if let source = q.source { sources[n] = source }
                words += ["题\(n)", classes[q.class]!]
                if q.breaksAfter == true { words.append("题后换页") }
                if let mm = q.answerSpace { words.append("留空\(plainNumber(mm))") }
            }
            if let level = item.level { words.append("级别\(level)") }
            if let kind = item.item.flatMap({ items[$0] }) { words.append(kind) }
            if let n = item.start { words.append("从\(n)数") }
            if let n = item.columns { words.append("\(n)列") }
            for (word, path) in flags where item[keyPath: path] == true { words.append(word) }
            if let name = item.section { words.append("节=" + word(name)) }
            if let name = item.figure { words.append("图=" + word(name)) }
            if let id = item.id { ids.append(id); words.append("#\(ids.count)") }
            let isLine = item.content == nil && !item.text.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.value == 0x2028 || $0.value == 0x2029 }
            out += "〔" + words.joined(separator: " ") + "〕" + (isLine ? item.text : "") + "\n"
            // 没登记过，但照样式表推出来就是这样的，不用写
            if let style = item.style, !(styles.contains(item.kind) && file.styles.resolve(item.feature) == style) {
                let tree = try JsonTree(style)
                out += "  样式 " + (me.base(item.feature).map { less(tree, than: $0) } ?? tree).pretty("  ", room: 200) + "\n"
            }
            if let play = item.play { out += "  播放 " + (try JsonTree(play)).pretty("  ", room: 200) + "\n" }
            if !isLine { out += "  内容 " + (try me.pieces(item.content ?? markup.parse(item.text), keepsID: keepsID)).pretty("  ", room: 200) + "\n" }
        }
        func part(_ name: String, _ value: (some Encodable)?) throws {
            if let value { out += "\n【\(name)】\n" + (try me.packed(JsonTree(value), keepsID: keepsID)).pretty() + "\n" }
        }
        try part("版面", file.page)
        try part("分节", file.sections)
        try part("显示", file.edition)
        try part("播放", file.playback)
        try part("公式", file.mathLook)
        try part("图形", file.figures.flatMap { $0.isEmpty ? nil : $0 })
        out += "\n【样式表】\n"
        let main = main(file.styles.definitions)
        for (i, d) in file.styles.definitions.enumerated() {
            var words = [kinds[d.feature.kind]!]
            if let c = d.feature.category { words.append(classes[c]!) }
            if d.feature.level != 0 { words.append("级别\(d.feature.level)") }
            if let kind = items[d.feature.item] { words.append(kind) }
            out += "〔" + words.joined(separator: " ") + "〕" + (i == main ? me.bases[i] : less(me.bases[i], than: me.bases[main])).line + "\n"
        }
        if !questions.isEmpty { out += "\n【题目编号】\n" + questions.map { $0.uuidString + "\n" }.joined() }
        if !sources.isEmpty { out += "\n【题库来源】\n" + sources.keys.sorted().map { "题\($0) " + word(sources[$0]!) + "\n" }.joined() }
        if !ids.isEmpty { out += "\n【段落编号】\n" + ids.map { $0.uuidString + "\n" }.joined() }
        if let pictures = file.pictures, !pictures.isEmpty { out += "\n【图片】\n" + pictures.keys.sorted().map { JsonTree.quoted($0) + " " + pictures[$0]!.base64EncodedString() + "\n" }.joined() }
        if let wsd = file.wsd { out += "\n【原文件】\n" + wsd.base64EncodedString() + "\n" }
        return Data(out.utf8)
    }
    /// 有空格、引号之类的名字加引号
    private static func word(_ s: String) -> String { s.isEmpty || s.contains { " \"〕\\".contains($0) || $0.unicodeScalars.first!.value < 32 } ? JsonTree.quoted(s) : s }

    // MARK: 读

    static func read(_ data: Data, markup: Markup) throws -> DocumentFile {
        typealias Failure = DocumentFile.Failure
        var lines = data.split(separator: 10, omittingEmptySubsequences: false).map { $0.last == 13 ? $0.dropLast() : $0 }
        if lines[0].starts(with: [0xEF, 0xBB, 0xBF]) { lines[0] = lines[0].dropFirst(3) }
        func text(_ n: Int) -> String { String(decoding: lines[n], as: UTF8.self) }
        let first = text(0), own = titles.first { first.hasPrefix($0) } ?? title
        let number = Int(first.dropFirst(own.count).filter { $0 != " " }) ?? 0
        guard number > 0 else { throw Failure.notDocument }
        guard number <= version else { throw Failure.newerVersion(number) }
        func bad(_ n: Int, _ why: String) -> Failure { .damaged("第 \(n + 1) 行，\(why)") }

        var parts: [String: Range<Int>] = [:], name = "", current: (String, Int)?
        let open = Array("【".utf8)
        for n in lines.indices.dropFirst() where lines[n].starts(with: open) || current == nil {
            if lines[n].starts(with: open) {
                if let current { parts[current.0] = current.1..<n }
                current = (String(text(n).dropFirst().prefix { $0 != "】" }), n + 1)
            } else if text(n).hasPrefix("名称 ") { name = (try? JsonTree.parse(Array(text(n).dropFirst(3).utf8)))?.text ?? String(text(n).dropFirst(3)) }
        }
        if let current { parts[current.0] = current.1..<lines.count }
        func tree(_ from: Int, _ range: Range<Int>, skipping: Int = 0) throws -> JsonTree {
            var bytes: [UInt8] = []
            for n in range { bytes += n == from ? Array(lines[n].dropFirst(skipping)) : Array(lines[n]); bytes.append(10) }
            do { return try JsonTree.parse(bytes) } catch let problem as JsonTree.Problem { throw bad(range.lowerBound + bytes[..<min(problem.at, bytes.count)].count { $0 == 10 }, "括号、引号或逗号不对") }
        }
        func filled(_ part: String) -> [Int] { (parts[part] ?? 0..<0).filter { n in lines[n].contains { $0 != 32 && $0 != 9 } } }

        // 样式表最先读，正文只写和它不同的
        // 手写的文件可以整节不写，用出厂的；写了标题、下面空着的是真没有样式
        var styles = ParagraphStyleTable(definitions: parts["样式表"] == nil ? ParagraphStyleTable.factory : [])
        var looks: [(line: Int, style: JsonTree)] = []
        for n in filled("样式表") {
            let (words, rest) = try head(text(n)).orThrow(bad(n, "开头的〔〕不完整"))
            do { looks.append((n, try JsonTree.parse(Array(rest.utf8)))) } catch { throw bad(n, "样式写得不对") }
            styles.definitions.append(.init(feature: try item(words, [], []) { bad(n, $0) }.feature, style: ParagraphStyle()))
        }
        let main = main(styles.definitions)
        for (i, look) in looks.enumerated() {
            do { styles.definitions[i].style = try (i == main ? look.style : more(look.style, on: looks[main].style)).decode(ParagraphStyle.self) } catch let e as DecodingError { throw bad(look.line, e.place) }
        }
        let me = try DocumentText(markup: markup, styles: styles)
        func value<T: Decodable>(_ part: String, _ type: T.Type) throws -> T? {
            guard let range = parts[part], !filled(part).isEmpty else { return nil }
            do { return try me.unpacked(tree(range.lowerBound, range)).decode(type) } catch let e as DecodingError { throw Failure.damaged("【\(part)】\(e.place)") }
        }
        func ids(_ part: String) throws -> [UUID] { try filled(part).map { try UUID(uuidString: text($0).trimmed()).orThrow(bad($0, "编号不对")) } }
        var questions = try ids("题目编号"), paragraphs: [DocumentFile.Item] = []
        let known = try ids("段落编号"), body = filled("正文"), start = Array("〔".utf8)
        var sources: [UUID: String] = [:]
        for n in filled("题库来源") {
            let part = text(n).trimmed().split(separator: " ", maxSplits: 1)
            if part.count == 2, let q = Int(part[0].dropFirst()), questions.indices.contains(q - 1) { sources[questions[q - 1]] = (try? JsonTree.parse(Array(part[1].utf8)))?.text ?? String(part[1]) }
        }
        var at = body.startIndex
        while at < body.endIndex {
            let n = body[at]
            guard lines[n].starts(with: start), let (words, rest) = head(text(n)) else { throw bad(n, "每段要以〔段落种类〕开头") }
            // 手工加的题只写了题号，补上编号
            for w in words where w.hasPrefix("题") { if let q = Int(w.dropFirst()), q > questions.count, q < 100_000 { questions += (questions.count..<q).map { _ in UUID() } } }
            var item = try item(words, questions, known) { bad(n, $0) }
            item.text = rest
            if let id = item.question?.id { item.question?.source = sources[id] }
            var next = at + 1
            var extra: [(String, Int)] = []
            // 连同里面的空行，属于这一段的各行
            while next < body.endIndex, !lines[body[next]].starts(with: start) {
                let line = text(body[next])
                if ["  样式 ", "  播放 ", "  内容 "].contains(where: line.hasPrefix) { extra.append((String(line.dropFirst(2).prefix(2)), body[next])) } else if extra.isEmpty { throw bad(body[next], "每段要以〔段落种类〕开头") }
                next += 1
            }
            let end = next < body.endIndex ? body[next] : parts["正文"]!.upperBound
            if !extra.isEmpty {
                var whole = try JsonTree(item)
                for (i, one) in extra.enumerated() {
                    whole[one.0 == "样式" ? "style" : one.0 == "播放" ? "play" : "content"] = try tree(one.1, one.1..<(i + 1 < extra.count ? extra[i + 1].1 : end), skipping: 9)
                }
                do { item = try me.expanded(whole).decode(DocumentFile.Item.self) } catch let e as DecodingError { throw bad(n, e.place) }
            }
            paragraphs.append(item)
            at = next
        }
        var pictures: [String: Data] = [:]
        for n in filled("图片") {
            // 名字里可能有引号，从最后一个空格分开
            guard let cut = lines[n].lastIndex(of: 32), let name = try? JsonTree.parse(Array(lines[n][..<cut])).text, let data = Data(base64Encoded: String(decoding: lines[n][(cut + 1)...], as: UTF8.self)) else { throw bad(n, "图片数据不完整") }
            pictures[name] = data
        }
        let wsd = try parts["原文件"].flatMap { range -> Data? in
            let bytes = range.flatMap { lines[$0].filter { $0 > 32 } }
            return try bytes.isEmpty ? nil : Data(base64Encoded: String(decoding: bytes, as: UTF8.self)).orThrow(bad(range.lowerBound, "附带的原文件不完整"))
        }
        return DocumentFile(name: name, page: try value("版面", PageSetup.self) ?? PageSetup(), styles: styles, paragraphs: paragraphs, figures: try value("图形", [String: Figure].self),
                            pictures: pictures.isEmpty ? nil : pictures, sections: try value("分节", [String: PageSection].self), edition: try value("显示", Edition.self), playback: try value("播放", Playback.self), mathLook: try value("公式", MathLook.self), wsd: wsd)
    }

    /// 〔〕里的几个词，和后面的内容
    private static func head(_ line: String) -> ([String], String)? {
        guard line.first == "〔" else { return nil }
        var words: [String] = [], word = "", isQuoted = false, isEscaped = false, i = line.index(after: line.startIndex)
        while i < line.endIndex {
            let c = line[i]
            i = line.index(after: i)
            if isQuoted {
                word.append(c)
                if isEscaped { isEscaped = false } else if c == "\\" { isEscaped = true } else if c == "\"" { isQuoted = false }
            } else if c == " " || c == "〕" {
                if !word.isEmpty { words.append(word) }
                word = ""
                if c == "〕" { return words.isEmpty ? nil : (words, String(line[i...])) }
            } else { if c == "\"" { isQuoted = true }; word.append(c) }
        }
        return nil
    }

    private static func item(_ words: [String], _ questions: [UUID], _ ids: [UUID], _ bad: (String) -> DocumentFile.Failure) throws -> DocumentFile.Item {
        guard let kind = kinds.first(where: { $0.value == words[0] })?.key else { throw bad("没有“\(words[0])”这种段落") }
        var out = DocumentFile.Item(kind: kind, text: ""), id: UUID?, category: QuestionClass?, breaks: Bool?, space: Double?
        func number(_ w: String, _ head: Int, _ tail: Int = 0) -> Int? { Int(w.dropFirst(head).dropLast(tail)) }
        func name(_ w: String) -> String { let s = String(w.dropFirst(2)); return (try? JsonTree.parse(Array(s.utf8)))?.text ?? s }
        for w in words.dropFirst() {
            if let k = items.first(where: { $0.value == w })?.key { out.item = k }
            else if let c = classes.first(where: { $0.value == w })?.key { category = c }
            else if let flag = flags.first(where: { $0.0 == w }) { out[keyPath: flag.1] = true }
            else if w == "题后换页" { breaks = true }
            else if w.hasPrefix("题"), let n = number(w, 1), questions.indices.contains(n - 1) { id = questions[n - 1] }
            else if w.hasPrefix("留空"), let mm = Double(w.dropFirst(2)) { space = mm }
            else if w.hasPrefix("级别"), let n = number(w, 2) { out.level = n }
            else if w.hasPrefix("从"), w.hasSuffix("数"), let n = number(w, 1, 1) { out.start = n }
            else if w.hasSuffix("列"), let n = number(w, 0, 1) { out.columns = n }
            else if w.hasPrefix("#"), let n = number(w, 1) { if ids.indices.contains(n - 1) { out.id = ids[n - 1] } }
            else if w.hasPrefix("节=") { out.section = name(w) }
            else if w.hasPrefix("图=") { out.figure = name(w) }
            else { throw bad("不认得“\(w)”") }
        }
        if let id { out.question = .init(id: id, class: category ?? .one, breaksAfter: breaks, answerSpace: space) }
        out.category = category
        return out
    }
}

private extension Optional {
    func orThrow(_ error: @autoclosure () -> any Error) throws -> Wrapped { if let self { self } else { throw error() } }
}
