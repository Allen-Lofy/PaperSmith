import CoreBase
/// 查找和替换。正则的特别写法照 EE 的说明：
/// 查找里 `\p` 段首、`\v` 项目编号（写在 `\p` 后面）、`\r` 段尾、`\f` 公式行的开头，`\x02` `\x03` `\x04` 上标 2、3、4，`\x08` 其他公式，`\x0E` 图；
/// 替换里 `\0` 整个结果、`\1`–`\9` 各个括号，`\t` 制表符，`\n` 换行，`\U` `\L` `\E` `\u` `\l` 改大小写。
/// 替换内容里 `$…$` 之间按公式写，括号的内容可以放进公式里，如 `$\frac{\1}{\2}$`（自定，对应 EE 的“替换公式”）。
public struct TextSearch: Hashable, Codable, Sendable {
    public var pattern = "", replacement = ""
    public var isRegex = false
    public var matchesCase = false
    /// 全角和半角算不算不同的字
    public var matchesWidth = true
    public var wholeWord = false
    /// 一次找几个词，用空格或顿号隔开。替换内容也写几个词时一一对应，只写一个时都换成它（自定；正则里用 | 就行，所以只在不用正则时有效）
    public var isWordList = false
    public init(pattern: String = "", replacement: String = "", isRegex: Bool = false) { (self.pattern, self.replacement, self.isRegex) = (pattern, replacement, isRegex) }

    public struct Match: Hashable, Sendable {
        public var range: CaretRange
        /// 各个括号的范围，单位同光标；没有匹配到的为 nil
        var groups: [Range<Int>?]
        /// 列表里显示用：前文、命中、后文
        public var before: String, text: String, after: String
        /// 配图里的字。这时 range 是图所在的位置
        public var inner: Inner?

        public struct Inner: Hashable, Sendable {
            /// 图的名字，图中的第几段文字
            public var figure: String, text: Int
            /// 这段文字的内容，range 是在里面的位置
            var paragraphs: [Paragraph]
            public var range: CaretRange
            /// 只能找不能换：GeoSketch 图形算出来的字、整页的图形页、有内容没能显示的图
            public var isFixed: Bool
        }
        public var isFixed: Bool { inner?.isFixed ?? false }
        /// 能不能换到这一处的里面去：配图里的字换成在那段文字里的位置
        fileprivate var inside: (document: Document, match: Match)? {
            guard let inner else { return nil }
            var document = Document(name: "", styles: ParagraphStyleTable()), match = self
            document.paragraphs = inner.paragraphs
            (match.range, match.inner) = (inner.range, nil)
            return (document, match)
        }
    }

    // MARK: 几个词

    /// 按空格和顿号分开，$ 之间的公式不拆。
    private static func words(_ text: String) -> [String] {
        var out = [""], isFormula = false
        for c in text {
            if c == "$" { isFormula.toggle() }
            if !isFormula, c.isWhitespace || c == "、" { out.append("") } else { out[out.count - 1].append(c) }
        }
        return out.filter { !$0.isEmpty }
    }
    private var splits: Bool { isWordList && !isRegex }
    /// 长的排前面，免得“函数值”被当成“函数”；index 是写的次序
    private var words: [(index: Int, word: String)] {
        Self.words(pattern).enumerated().map { ($0.offset, $0.element) }.sorted { ($0.word.count, $1.index) > ($1.word.count, $0.index) }
    }

    /// 替换内容和要找的词对不上时的说明。
    public var replacementProblem: String? {
        guard splits else { return nil }
        let old = Self.words(pattern).count, new = Self.words(replacement).count
        return new <= 1 || new == old ? nil : "要找 \(old) 个词，换成的写了 \(new) 个，对不上"
    }

    /// 这一处该换成的写法
    private func replacement(for match: Match) -> String {
        guard splits else { return replacement }
        let new = Self.words(replacement), order = words
        guard new.count == order.count, let n = order.indices.first(where: { $0 + 1 < match.groups.count && match.groups[$0 + 1] != nil }) else { return new.count == 1 ? new[0] : "" }
        return new[order[n].index]
    }

    public struct Failure: LocalizedError { public var errorDescription: String? }

    // MARK: 查找

    /// 段首、项目、公式行首、段尾，用专用区的字代替
    private static let (start, item, line, end) = ("\u{E000}", "\u{E001}", "\u{E002}", "\u{E003}")

    private func expression() throws -> (regex: TextPattern, marks: Bool) {
        var source = "", marks = false
        if isRegex {
            var rest = Substring(pattern)
            while let c = rest.popFirst() {
                guard c == "\\", let next = rest.first else { source += matchesWidth ? String(c) : Self.folded(c, escaping: true); continue }
                rest.removeFirst()
                // \p{…} 是正则自己的写法
                if let mark = ["p": Self.start, "v": Self.item, "f": Self.line, "r": Self.end][next], rest.first != "{" { source += mark; marks = true } else { source += "\\" + String(next) }
            }
        } else {
            func literal(_ text: String) -> String { TextPattern.escaped(matchesWidth ? text : text.map { Self.folded($0) }.joined()) }
            source = splits ? words.map { "(" + literal($0.word) + ")" }.joined(separator: "|") : literal(pattern)
        }
        if wholeWord { source = "(?<![A-Za-z0-9])(?:" + source + ")(?![A-Za-z0-9])" }
        do { return (try TextPattern(source, ignoresCase: !matchesCase, isMultiline: true), marks) }
        catch { throw Failure(errorDescription: "正则表达式写得不对") }
    }

    /// 全角换成半角。正则里换出来的如果是特殊符号，要加反斜杠
    private static func folded(_ c: Character, escaping: Bool = false) -> String {
        guard let v = c.unicodeScalars.first?.value, c.unicodeScalars.count == 1 else { return String(c) }
        if v == 0x3000 { return " " }
        guard (0xff01...0xff5e).contains(v), let s = Unicode.Scalar(v - 0xfee0) else { return String(c) }
        return (escaping && "\\*?+[](){}^$|.".contains(Character(s)) ? "\\" : "") + String(s)
    }

    /// 一个列表（正文、公式里的一格、表格里的一段）变成一个字符串，并记下每个 UTF-16 字符属于第几个单位。
    private struct Line {
        var text = "", units: [Int?] = [], end: Int
        /// 一个单位对应几个字时，中间的位置记成 nil
        mutating func add(_ s: String, _ unit: Int) { text += s; units += [unit] + [Int?](repeating: nil, count: max(s.utf16.count - 1, 0)) }
        /// 从 UTF-16 位置换成单位；落在一个单位的中间时返回 nil
        func unit(_ at: Int) -> Int? { at >= units.count ? end : units[at] }
    }

    /// 选项字母、表格、浮动的图和显示不出来的内容不参与匹配（EE 的结果里也不含表格和浮动图形），从那里断成几截，免得被换掉。
    private func lines(_ list: [Inline], in document: Document, marks: Bool, hasItem: Bool, isParagraph: Bool) -> [Line] {
        var done: [Line] = [], out = Line(end: 0), n = 0
        func isHole(_ inline: Inline) -> Bool {
            switch inline {
            case .option, .table: true
            case .figure(let name): document.figures[name]?.offset != nil
            case .foreign(_, let title): title.isEmpty
            case .note, .bookmark: true
            default: false
            }
        }
        func begin() { if marks { out.add(isParagraph ? Self.start : Self.line, n); if hasItem { out.add(Self.item, n) } } }
        // 选项段的段首算在第一个字母后面，字母前不能有东西
        if list.first != .option { begin() }
        for inline in list {
            if let run = inline.run {
                for c in run.text { out.add(matchesWidth ? String(c) : Self.folded(c), n); n += 1 }
                continue
            }
            if isHole(inline) {
                out.end = n
                done.append(out)
                n += 1
                out = Line(end: n)
                if n == 1, inline == .option { begin() }
                continue
            }
            switch inline {
            case .tab: out.add("\t", n)
            case .softBreak: out.add("\n", n)
            case .function(let name): out.add(name, n)
            case .figure: out.add("\u{0E}", n)
            case .script(let sup?, nil) where ["2", "3", "4"].contains(sup.map(\.plainText).joined()):
                out.add(String(Unicode.Scalar(UInt8(sup.map(\.plainText).joined())!)), n)
            default: out.add("\u{08}", n)
            }
            n += 1
        }
        if marks { out.add(isParagraph ? Self.end : "\n", n) }
        out.end = n
        return done + [out]
    }

    /// 按文档次序列出所有命中。scope 为 nil 时查全文。figures 是不在文档里的图（内置配图），或者要代替文档里的。
    public func matches(in document: Document, scope: CaretRange? = nil, figures: [String: Figure] = [:]) throws -> [Match] {
        guard !(splits ? words.isEmpty : pattern.isEmpty) else { return [] }
        let (regex, marks) = try expression()
        var found: [Match] = []

        /// 配图里的字，一段文字当成一份小文档来找
        func search(figure name: String, at caret: Caret, length: Int) throws {
            guard let figure = figures[name] ?? document.figures[name], let texts = figure.texts else { return }
            let linked = Set((figure.links ?? []).map(\.group)), isFixed = figure.isPartial == true || document.isFixedFigure(name)
            for (n, box) in texts.enumerated() {
                var inside = Document(name: "", styles: ParagraphStyleTable())
                inside.paragraphs = box.paragraphs
                for match in try matches(in: inside) where !match.range.isEmpty {
                    var new = match
                    new.range = CaretRange(caret, caret.at(caret.offset + length))
                    new.inner = .init(figure: name, text: n, paragraphs: box.paragraphs, range: match.range, isFixed: isFixed || box.group.map(linked.contains) ?? false)
                    found.append(new)
                }
            }
        }
        func search(_ list: [Inline], at caret: Caret, hasItem: Bool, isParagraph: Bool, within: Range<Int>) throws {
            guard !list.isPlaceholder else { return }
            let count = list.length
            for line in lines(list, in: document, marks: marks, hasItem: hasItem, isParagraph: isParagraph) { for result in regex.matches(in: line.text) {
                func units(_ r: Range<Int>) -> Range<Int>? {
                    guard let a = line.unit(r.lowerBound), let b = line.unit(r.upperBound), a <= b else { return nil }
                    return a..<b
                }
                guard let own = units(result.range), within.lowerBound <= own.lowerBound, own.upperBound <= within.upperBound else { continue }
                let around = 12, a = max(own.lowerBound - around, 0), b = min(own.upperBound + around, count)
                func plain(_ r: Range<Int>) -> String { list.slice(r).map(\.plainText).joined() }
                found.append(Match(range: CaretRange(caret.at(own.lowerBound), caret.at(own.upperBound)), groups: result.groups.map { $0.flatMap(units) },
                                   before: plain(a..<own.lowerBound), text: plain(own), after: plain(own.upperBound..<b)))
            } }
            // 公式的各格、表格里的各段
            var n = 0
            for inline in list {
                defer { n += inline.length }
                if case .figure(let name) = inline, within.contains(n) { try search(figure: name, at: caret.at(n), length: 1) }
                guard !inline.groups.isEmpty, within.contains(n) else { continue }
                var paragraphs: [Paragraph]?
                if case .table(let table) = inline { paragraphs = table.cells.flatMap(\.paragraphs) }
                for (slot, group) in inline.groups.enumerated() {
                    let inner = Caret(paragraph: caret.paragraph, path: caret.path + [CaretStep(offset: n, slot: slot)])
                    if let name = paragraphs?[slot].figure { try search(figure: name, at: inner, length: 0) }
                    try search(group, at: inner, hasItem: paragraphs.map { $0[slot].item != .none } ?? false, isParagraph: paragraphs != nil, within: 0..<group.length + 1)
                }
            }
        }
        for i in scope?.paragraphs ?? 0...max(document.paragraphs.count - 1, 0) where document.paragraphs.indices.contains(i) {
            let p = document.paragraphs[i], path = scope?.start.path ?? [], caret = Caret(paragraph: i, path: path), list = document.list(at: caret)
            let lower = i == scope?.start.paragraph ? scope!.start.offset : 0, upper = i == scope?.end.paragraph ? scope!.end.offset : list.length
            if path.isEmpty, let name = p.figure { try search(figure: name, at: caret, length: 0) }
            try search(list, at: caret, hasItem: p.item != .none, isParagraph: path.isEmpty, within: lower..<max(upper, lower) + (upper == list.length ? 1 : 0))
        }
        return found.enumerated().sorted { a, b in a.element.range.start.isBefore(b.element.range.start) || !b.element.range.start.isBefore(a.element.range.start) && a.offset < b.offset }.map(\.element)
    }

    // MARK: 替换

    /// 命中的内容换成什么。公式照原样搬，不会变成文字。
    public func result(for match: Match, in document: Document, markup: Markup) -> [Inline] {
        if let (document, match) = match.inside { return result(for: match, in: document, markup: markup) }
        let replacement = replacement(for: match)
        let caret = match.range.start, list = document.list(at: caret), own = match.range.start.offset..<match.range.end.offset
        // 新写的字跟着命中的第一个字；命中的全是公式时看两边
        let near = (own.isEmpty ? [] : list.slice(own)).lazy.compactMap(\.run).first ?? list.unit(at: own.lowerBound - 1)?.run ?? list.unit(at: own.upperBound)?.run
        let isInFormula = !caret.path.isEmpty && !(document.list(at: caret.leaving(after: false)).unit(at: caret.path.last!.offset)?.holdsParagraphs ?? false)
        let mode = near?.mode ?? (isInFormula ? .math : .normal), format = near?.format ?? TextFormat()
        func group(_ n: Int) -> [Inline] {
            guard n < match.groups.count, let r = n == 0 ? own : match.groups[n] else { return [] }
            return list.slice(r)
        }

        var out: [Inline] = [], isUpper: Bool?, next: Bool?
        func cased(_ content: [Inline]) -> [Inline] {
            guard isUpper != nil || next != nil else { return content }
            return content.map { inline in
                inline.mapText { text in
                    var t = isUpper.map { $0 ? text.uppercased() : text.lowercased() } ?? text
                    if let up = next, let c = t.first { t = (up ? c.uppercased() : c.lowercased()) + t.dropFirst(); next = nil }
                    return t
                }
            }
        }
        func add(_ content: [Inline]) { out = out.joined(with: cased(content)) }
        func write(_ text: String) { if !text.isEmpty { add([.run(text, mode, format)]) } }

        // 单数位置是 $ 之间的公式。$ 不成对时都当普通文字
        let parts = replacement.pieces(between: "$"), hasFormula = parts.count > 1 && parts.count % 2 == 1
        for (i, part) in (hasFormula ? parts : [replacement]).enumerated() {
            if i % 2 == 1 {
                // 括号的内容先用专用区的字占位，解析成公式后再换回来
                var source = part
                for n in 0...9 { source = source.swapping("\\\(n)", for: String(Unicode.Scalar(0xE010 + UInt32(n))!)) }
                add(Self.filled(markup.parse("$" + source + "$"), group))
                continue
            }
            guard isRegex else { write(part); continue }
            var text = "", rest = Substring(part)
            func flush() { write(text); text = "" }
            while let c = rest.popFirst() {
                guard c == "\\", let mark = rest.popFirst() else { text.append(c); continue }
                if let n = mark.wholeNumberValue, mark.isASCII { flush(); add(group(n)); continue }
                switch mark {
                case "t": flush(); add([.tab])
                case "n": flush(); add([.softBreak])
                case "U", "L": flush(); isUpper = mark == "U"
                case "E": flush(); isUpper = nil
                case "u", "l": flush(); next = mark == "u"
                // 段首、段尾、项目这些位置本来就不会被换掉
                case "p", "v", "r", "f": break
                default: text.append(mark)
                }
            }
            flush()
        }
        return isInFormula ? out.filter { $0 != .softBreak } : out
    }

    private static func filled(_ list: [Inline], _ group: (Int) -> [Inline]) -> [Inline] {
        list.reduce(into: [Inline]()) { out, inline in
            guard let (text, mode, format) = inline.run else {
                out = out.joined(with: [inline.groups.enumerated().reduce(inline) { $0.replacingGroup($1.offset, with: filled($1.element, group)) }])
                return
            }
            for c in text {
                if let v = c.unicodeScalars.first?.value, (0xE010...0xE019).contains(v) { out = out.joined(with: group(Int(v) - 0xE010).converted(to: .math)) } else { out = out.joined(with: [.run(String(c), mode, format)]) }
            }
        }
    }
}

private extension Caret {
    func isInSameList(as other: Caret) -> Bool { paragraph == other.paragraph && path == other.path }
}

private extension Document {
    /// 换配图里的字。文件里原来的图、内置的图另存一份再改，和在画布里改一样。
    mutating func replaceTexts(in name: String, _ texts: [Int: [TextSearch.Match]], with search: TextSearch, markup: Markup, figures: [String: Figure]) -> Int {
        guard var figure = figures[name] ?? self.figures[name], figure.texts != nil else { return 0 }
        var count = 0
        for (n, matches) in texts where figure.texts!.indices.contains(n) {
            let inside = matches.compactMap(\.inside)
            guard var document = inside.first?.document else { continue }
            count += document.replace(inside.map(\.match), with: search, markup: markup)
            figure.texts![n].paragraphs = document.paragraphs
        }
        let isOwn = self.figures[name] != nil && source?.figures[name] == nil, new = isOwn ? name : "图-" + UUID().uuidString.prefix(8)
        self.figures[new] = figure
        if !isOwn { renameFigure(name, to: new) }
        return count
    }
}

public extension Document {
    /// 换掉这些命中，返回换了几处。被外层的命中包住的不再单独换，不能换的跳过。figures 同查找。
    @discardableResult
    mutating func replace(_ matches: [TextSearch.Match], with search: TextSearch, markup: Markup, figures: [String: Figure] = [:]) -> Int {
        guard search.replacementProblem == nil else { return 0 }
        var kept: [(match: TextSearch.Match, new: [Inline])] = []
        // 图名、第几段文字 → 要换的
        var texts: [String: [Int: [TextSearch.Match]]] = [:]
        for match in matches where !match.isFixed {
            let start = match.range.start
            if let inner = match.inner {
                let isGone = kept.contains { $0.match.range.start.isInSameList(as: start) && ($0.match.range.start.offset..<$0.match.range.end.offset).contains(start.offset) }
                // 同一幅图用了几次时只换一遍
                if !isGone, !(texts[inner.figure]?[inner.text]?.contains { $0.inner == inner } ?? false) { texts[inner.figure, default: [:]][inner.text, default: []].append(match) }
                continue
            }
            let isInside = kept.contains { outer in
                let o = outer.match.range
                guard o.start.paragraph == start.paragraph, start.path.count > o.start.path.count, start.path.starts(with: o.start.path) else { return false }
                return (o.start.offset..<o.end.offset).contains(start.path[o.start.path.count].offset)
            }
            if !isInside { kept.append((match, search.result(for: match, in: self, markup: markup))) }
        }
        // 从后往前换，前面的位置不受影响
        for (match, new) in kept.reversed() {
            let r = match.range
            paragraphs[r.start.paragraph].content.updateList(at: r.start.path) { $0 = $0.replacing(r.start.offset..<r.end.offset, with: new) }
        }
        return kept.count + texts.reduce(0) { $0 + replaceTexts(in: $1.key, $1.value, with: search, markup: markup, figures: figures) }
    }
}
