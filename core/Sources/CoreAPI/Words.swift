import CoreBase
import EduCore
import EduLayout

// 助记符和词典（EE-04-01 到 10）：数学里打 sqrt，弹出候选，按空格换成根号

/// 一条：键码和换成什么。内置的写标记，自己收的存排好的内容
struct Word: Codable, Equatable {
    var key: String, note = "", text: String?, content: [Inline]?
    /// 插入时字号、文字样式跟着目标段落走（EE-04-04）
    var resetsSize = true, resetsLook = true
    init(key: String, note: String = "", text: String? = nil, content: [Inline]? = nil) { (self.key, self.note, self.text, self.content) = (key, note, text, content) }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text)
        content = try c.decodeIfPresent([Inline].self, forKey: .content)
        resetsSize = try c.decodeIfPresent(Bool.self, forKey: .resetsSize) ?? true
        resetsLook = try c.decodeIfPresent(Bool.self, forKey: .resetsLook) ?? true
    }
    /// 放进正文的内容
    func inlines(_ markup: Markup) -> [Inline] {
        guard let content else { return markup.parse(text ?? key) }
        guard resetsSize || resetsLook else { return content }
        return content.formatted { f, mode in
            if resetsSize { f.size = nil }
            // 粗、斜在数学里有意思，留着
            if resetsLook { (f.color, f.cjkFont, f.latinFont, f.underline, f.underlineColor, f.underlineStyle) = (nil, nil, nil, nil, nil, nil); if mode != .math { (f.bold, f.italic) = (nil, nil) } }
        }
    }
}

struct WordBook: Codable, Equatable {
    /// 名字照 EE 的四种类型
    enum Kind: String, Codable, CaseIterable {
        case words, text, formula, paragraph
        var title: String { switch self { case .words: "字词库"; case .text: "格式文字"; case .formula: "公式模板"; case .paragraph: "文字段落" } }
    }
    var name = "", kind = Kind.paragraph, entries: [Word] = []
}
extension WordBook: Stored {}

/// 词典窗口下半部分的设置，默认值照 EE 的画面（A02-dict）
struct WordSettings: Codable, Equatable {
    /// 停用的词典
    var off: Set<String> = []
    /// 这几类文字里直接打键码就弹出来，别的要先打反斜杠
    var popups: Set<TextMode> = [.math, .custom, .size]
    /// 等多少毫秒再弹出来
    var delay = 0
    var picksWithSpace = true, picksWithReturn = true
    /// 新收的条目默认放进哪一本
    var target = ""
    static let delays = [0, 200, 300, 400, 500]
    /// 打字直接成形，见 Editor.shape。没设过时只开连写的符号，别的会改变原来打字的习惯（自定）
    enum Shape: String, Codable, CaseIterable {
        case symbols, fraction, pairs, leaving
        var title: String { switch self { case .symbols: "<= 变成 ≤"; case .fraction: "/ 变成分数线"; case .pairs: "( 自动补上 )"; case .leaving: "等号走出分式和上下标" } }
    }
    var shapes: Set<Shape>?
    var shaping: Set<Shape> { get { shapes ?? [.symbols] } set { shapes = newValue } }
    static let nameLimit = 50
}

extension Settings {
    private struct BuiltIn: Decodable { struct Book: Decodable { var name: String, kind: WordBook.Kind, symbols: String?, entries: [Word] }; var books: [Book] }
    func readWords(_ json: Data) throws {
        let books = try JSONDecoder().decode(BuiltIn.self, from: json).books, known = Set(books.flatMap(\.entries).map(\.key))
        words = books.map { book in
            var entries = book.entries
            if let which = book.symbols {
                func isGreek(_ s: String) -> Bool { s.unicodeScalars.first.map { (0x370...0x3ff).contains($0.value) } ?? false }
                // 求和、积分用带空位的模板，不用单个符号
                entries += engine.markup.symbols.filter { isGreek($0.value) == (which == "greek") && $0.key.count > 1 && !known.contains($0.key) }.map { Word(key: $0.key, text: "$\\\($0.key)$") }
            }
            return WordBook(name: book.name, kind: book.kind, entries: entries.sorted { $0.key < $1.key })
        }
    }
    var wordSettings: WordSettings {
        get { read("设置", "词典", as: WordSettings.self) ?? WordSettings() }
        set { store("设置", "词典", newValue); wordIndex = nil }
    }
    var myWords: [WordBook] { stored(in: "词典") }
    func storeWords(_ book: WordBook) { store("词典", book.name, book); wordIndex = nil }
    func removeWords(_ name: String) { remove("词典", name); wordIndex = nil }

    /// 能查到的条目，按键码排好。同一个键码，自己的排在内置的前面
    var lookup: [Found] {
        if let wordIndex { return wordIndex }
        let off = wordSettings.off, mine = myWords
        var names: [String: (rank: Int, title: String, sound: String)] = [:]
        for (i, line) in hints.common.enumerated() {
            let parts = line.split(separator: "|").map(String.init)
            if parts.count == 3 { names[parts[0]] = (i, parts[1], parts[2]) }
        }
        let all = (mine + words).enumerated().filter { !off.contains($0.element.name) }.flatMap { (i, book) in
            book.entries.map { word in
                let name = i < mine.count ? nil : names[word.key]
                var found = Found(word: word, kind: book.kind, isMine: i < mine.count, rank: name?.rank ?? .max, title: name?.title ?? word.note)
                if let sound = name?.sound { (found.sound, found.initials) = (sound.filter { $0 != " " }, String(sound.split(separator: " ").compactMap(\.first))) }
                return found
            }
        }
        let sorted = all.enumerated().sorted { ($0.element.word.key.lowercased(), $0.element.word.key, $0.offset) < ($1.element.word.key.lowercased(), $1.element.word.key, $1.offset) }.map(\.element)
        wordIndex = sorted
        return sorted
    }
    /// 最近用过的键码，新的在前
    var recentWords: [String] { get { read("设置", "最近的公式", as: [String].self) ?? [] } }
    func remember(_ key: String) {
        let old = recentWords, new = Array(([key] + old.filter { $0 != key }).prefix(12))
        if new != old { store("设置", "最近的公式", new) }
    }

    /// 打了 key 时列哪些。isEscaped 是前面有反斜杠：这时中文名、拼音、首字母也认，什么都没打就先列最近的和常用的
    func find(_ key: String, isEscaped: Bool) -> [Found] {
        let recent = recentWords, isLatin = key.utf8.allSatisfy { $0 < 0x80 }
        func score(_ f: Found) -> Int? {
            if key.isEmpty { return f.rank != .max || recent.contains(f.word.key) ? 1 : nil }
            if isLatin, f.word.key.hasPrefix(key) { return f.word.key.utf8.count == key.utf8.count ? 0 : 1 }
            guard isEscaped else { return nil }
            if isLatin {
                guard f.sound.hasPrefix(key) || f.initials.hasPrefix(key) else { return nil }
                return f.sound == key || f.initials == key ? 1 : 2
            }
            return f.title == key ? 1 : f.title.hasPrefix(key) ? 2 : f.title.contains(key) ? 3 : nil
        }
        struct Order { var score: Int, recent: Int, mine: Int, rank: Int, length: Int, found: Found }
        let all = lookup.compactMap { f in score(f).map { Order(score: $0, recent: recent.firstIndex(of: f.word.key) ?? .max, mine: f.isMine ? 0 : 1, rank: f.rank, length: f.word.key.utf8.count, found: f) } }
        return all.sorted { ($0.score, $0.recent, $0.mine, $0.rank, $0.length, $0.found.word.key) < ($1.score, $1.recent, $1.mine, $1.rank, $1.length, $1.found.word.key) }.prefix(WordHits.most).map(\.found)
    }
}

/// hints.json：公式提示输入的数据
struct Hints: Decodable {
    struct Family: Decodable { var keys: [String], items: [String] }
    var common: [String] = [], families: [Family] = [], shapes: [String: String] = [:]
}

/// 一条查得到的，带上怎么排、怎么用中文找
struct Found {
    var word: Word, kind: WordBook.Kind, isMine = false
    /// 第几常用
    var rank = Int.max
    var title = "", sound = "", initials = ""
}

/// 正在弹出的候选
struct WordHits {
    /// 最多列多少条；一次显示几条，多的往下翻
    static let most = 60, shown = 7
    /// 键码从第几个字开始，连反斜杠一起换掉
    var from: Int, to: Int, typed: String, isEscaped = false
    var hits: [Found], picked = 0, top = 0
    /// 挑中的这条同一族的写法，和现在是哪一种。没有同族的是空的
    var family: [[Inline]] = [], variant = 0
    /// 用方向键挑过。没挑过时要完全打对才换，免得 ab 后面的空格把字吃掉（自定规则，EE 没演示）
    var isChosen = false
    var isReady: Bool {
        let f = hits[picked]
        return isChosen || f.word.key == typed || isEscaped && !typed.isEmpty && [f.title, f.sound, f.initials].contains(typed)
    }
    mutating func pick(_ i: Int, _ settings: Settings) {
        picked = i
        top = min(max(top, i - Self.shown + 1), i)
        let f = hits[i], markup = settings.engine.markup, own = f.word.inlines(markup)
        (family, variant) = ([], 0)
        guard !f.isMine, let items = settings.hints.families.first(where: { $0.keys.contains(f.word.key) })?.items else { return }
        family = items.map { markup.parse($0) }
        if let at = family.firstIndex(of: own) { variant = at } else { family.insert(own, at: 0) }
    }
    func content(_ settings: Settings) -> [Inline] { family.isEmpty ? hits[picked].word.inlines(settings.engine.markup) : family[variant] }
}

extension Editor {
    /// 打完一个字以后，看光标前面是不是键码
    func findWords() {
        wordHits = nil
        guard text.isEmpty, composition == nil, !isDrawing else { return }
        let settings = Settings.shared, list = document.list(at: text.head), end = text.head.offset
        func character(_ i: Int) -> (Character, TextMode)? { i >= 0 ? list.unit(at: i)?.run.flatMap { r in r.text.first.map { ($0, r.mode) } } : nil }
        guard let mode = character(end - 1)?.1 else { return }
        func show(_ from: Int, _ typed: String, _ isEscaped: Bool) -> Bool {
            let hits = settings.find(typed, isEscaped: isEscaped)
            guard !hits.isEmpty else { return false }
            wordHits = WordHits(from: from, to: end, typed: typed, isEscaped: isEscaped, hits: hits)
            wordHits!.pick(0, settings)
            return true
        }
        // [] 只能跟在字母后面，如 sqrt[]；汉字只在反斜杠后面认
        var from = end, typed: [Character] = [], isLatin = true
        while end - from < 24, let (c, m) = character(from - 1), m == mode, c.isLetter && (c.isASCII || c >= "\u{4E00}") || "[]".contains(c) { typed.insert(c, at: 0); from -= 1; isLatin = isLatin && c.isASCII }
        if let (c, m) = character(from - 1), c == "\\", m == mode, typed.isEmpty || typed[0].isLetter { _ = show(from - 1, String(typed), true); return }
        guard isLatin, typed.contains(where: \.isLetter), settings.wordSettings.popups.contains(mode) else { return }
        if typed.count >= 2, show(from, String(typed), false) { return }
        // xalpha 里的 alpha 也认。前面最多隔两个字母，而且只认常用的和自己收的，免得 point 里的 oint 也算
        for skip in 1..<max(min(typed.count - 1, 3), 1) {
            let key = String(typed[skip...]), hits = settings.find(key, isEscaped: false).filter { $0.isMine || $0.rank != .max }
            guard !hits.isEmpty else { continue }
            wordHits = WordHits(from: from + skip, to: end, typed: key, hits: hits)
            wordHits!.pick(0, settings)
            return
        }
    }

    func setWords(_ what: String) -> Bool {
        guard var hits = wordHits else { return false }
        let shared = Settings.shared, settings = shared.wordSettings, count = hits.hits.count
        // 反斜杠打头就是要挑公式，左右键给它用；直接打字母时方向键还是移动光标
        let isPicking = hits.isEscaped || hits.isChosen
        func jump(_ by: Int) { hits.pick(min(max(hits.picked + by, 0), count - 1), shared); hits.isChosen = true; wordHits = hits }
        switch what {
        case "up", "down":
            hits.pick((hits.picked + (what == "up" ? count - 1 : 1)) % count, shared)
            hits.isChosen = true
            wordHits = hits
        case "pageUp" where isPicking: jump(-WordHits.shown)
        case "pageDown" where isPicking: jump(WordHits.shown)
        case "left" where isPicking && hits.family.count > 1, "right" where isPicking && hits.family.count > 1:
            hits.variant = (hits.variant + (what == "left" ? hits.family.count - 1 : 1)) % hits.family.count
            hits.isChosen = true
            wordHits = hits
        case "space", "return", "tab":
            // 反斜杠后面打过字的，回车、Tab 直接用第一条，不必打全
            let isEager = what != "space" && hits.isEscaped && !hits.typed.isEmpty
            guard what == "space" ? settings.picksWithSpace : what == "tab" ? hits.isEscaped : settings.picksWithReturn, hits.isReady || isEager else { return false }
            useWord(hits)
        case "close": wordHits = nil
        default:
            let parts = what.split(separator: ":")
            if parts.count == 2, let n = Int(parts[1]) {
                // 滚轮翻，不改变挑中的
                if parts[0] == "scroll" { hits.top = min(max(hits.top + n, 0), max(count - WordHits.shown, 0)); wordHits = hits; return true }
                guard parts[0] == "family", hits.family.indices.contains(n) else { return false }
                hits.variant = n
                useWord(hits)
                return true
            }
            guard let i = Int(what), hits.hits.indices.contains(i + hits.top) else { return false }
            if i + hits.top != hits.picked { hits.pick(i + hits.top, shared) }
            useWord(hits)
        }
        return true
    }
    private func useWord(_ hits: WordHits) {
        let content = hits.content(Settings.shared)
        let from = Caret(paragraph: text.head.paragraph, path: text.head.path, offset: hits.from), to = Caret(paragraph: from.paragraph, path: from.path, offset: hits.to)
        select(CaretSelection(anchor: from, head: to))
        insert(content: content, wraps: true, isKey: true)
        Settings.shared.remember(hits.hits[hits.picked].word.key)
    }
    /// 数学里 \alpha 打完接着打别的，像 LaTeX 那样直接换掉。有空位的不换，要自己确认
    func settleWord(before next: Character) {
        guard mode == .math, let hits = wordHits, hits.isEscaped, hits.hits[hits.picked].word.key == hits.typed, !next.isLetter, next != "[", next != "\\" else { return }
        let content = hits.content(Settings.shared)
        if content.firstSlot(in: 0..<content.length) == nil { useWord(hits) }
    }

    /// 候选窗口的内容
    func wordForm(_ form: Form) {
        guard let hits = wordHits else { return }
        func picture(_ content: [Inline], _ width: Double) -> (size: CGSize, draw: (Canvas) -> Void) {
            var p = Paragraph(kind: .body, content: content, style: ParagraphStyle())
            (p.style.size, p.style.lineSpacing, p.style.align) = (14, 1, .left)
            return sample([p], width: width, sides: 1, top: 0.5, extra: 1)
        }
        form.group("候选") {
            for i in hits.top..<min(hits.top + WordHits.shown, hits.hits.count) {
                let hit = hits.hits[i], isPicked = i == hits.picked
                form.card(hit.word.key, detail: hit.title, isPicked: isPicked, sample: picture(isPicked ? hits.content(Settings.shared) : hit.word.inlines(Settings.shared.engine.markup), 110)) { _ = self.setWords(String(i - hits.top)) }
            }
        }
        guard hits.family.count > 1 else { return }
        form.group("同一类") {
            for (i, item) in hits.family.enumerated() { form.card(String(i + 1), isPicked: i == hits.variant, sample: picture(item, 64)) { _ = self.setWords("family:\(i)") } }
        }
    }
    struct WordState: Encodable { var count: Int, top: Int, isReady: Bool, delay: Int }
    var wordState: Data? { wordHits.flatMap { json(WordState(count: $0.hits.count, top: $0.top, isReady: $0.isReady, delay: Settings.shared.wordSettings.delay)) } }
}
