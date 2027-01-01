import CoreBase
import EduCore
import EduLayout

/// 词典管理（EE-04-05 到 10），照 EE 的一个窗口：上面是词典，下面是弹窗、延迟、选择
final class WordBooksSheet: Sheet {
    private var picked: String?, settings = Settings.shared.wordSettings, message = ""
    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("词典管理", 600, 620)
        let shared = Settings.shared, mine = shared.myWords, own = mine.first { $0.name == picked }
        form.group("词典") {
            for book in shared.words + mine {
                form.card(book.name, detail: "\(book.kind.title)　\(book.entries.count) 条" + (mine.contains { $0.name == book.name } ? "" : "　内置"), isPicked: book.name == picked, isChecked: !settings.off.contains(book.name),
                          check: { on in if on { self.settings.off.remove(book.name) } else { self.settings.off.insert(book.name) } }) { self.picked = book.name }
            }
        }
        form.group("操作") {
            form.buttons([
                .init("新建…") { e.sheet = WordBookNameSheet(nil) { name, kind in 
                    // 新建的先停用，勾上才生效，和 EE 一样
                    Settings.shared.storeWords(WordBook(name: name, kind: kind))
                    Settings.shared.wordSettings.off.insert(name)
                    self.settings.off.insert(name)
                    (self.picked, self.message) = (name, "已新建「\(name)」，现在是停用的，勾上才生效")
                } },
                .init("查看条目…", isEnabled: picked != nil) { if let name = self.picked { e.sheet = WordListSheet(name) } },
                .init("重命名…", isEnabled: own != nil, help: "内置的词典不能改名") {
                    guard let own else { return }
                    e.sheet = WordBookNameSheet(own) { name, kind in
                        var new = own
                        (new.name, new.kind) = (name, kind)
                        Settings.shared.removeWords(own.name)
                        Settings.shared.storeWords(new)
                        if self.settings.off.remove(own.name) != nil { self.settings.off.insert(name) }
                        if self.settings.target == own.name { self.settings.target = name }
                        self.picked = name
                    }
                },
                .init("删除", isEnabled: own != nil, help: "移到废纸篓，内置的不能删，可以去掉勾停用") { if let own { Settings.shared.removeWords(own.name); (self.picked, self.message) = (nil, "已删除「\(own.name)」") } },
            ])
            form.systemButtons([
                form.system("导入…", command: "open:json:词典") { text in self.load(text) },
                form.system("导出…", command: "save:json:\(own?.name ?? "我的词典")", isEnabled: own != nil) { name in e.exported = own.flatMap { json($0) }; self.message = "已存为 \(name)" },
            ])
            if !message.isEmpty { form.label(message) }
        }
        form.group("弹窗", columns: 4) {
            for mode in [TextMode.normal, .math, .custom, .size] {
                form.toggle(mode.title, settings.popups.contains(mode), help: "勾上后直接打键码就弹出来，不勾时要先打反斜杠") { on in if on { self.settings.popups.insert(mode) } else { self.settings.popups.remove(mode) } }
            }
        }
        form.group("延迟和选择") {
            form.choice("等多久弹出", WordSettings.delays.map { ($0, $0 == 0 ? "无延迟" : "\($0) 毫秒") }, settings.delay, isInline: true) { self.settings.delay = $0 }
            form.toggle("空格键确认", settings.picksWithSpace) { self.settings.picksWithSpace = $0 }
            form.toggle("回车键确认", settings.picksWithReturn) { self.settings.picksWithReturn = $0 }
        }
        form.group("数学里打字直接成形", columns: 2) {
            for shape in WordSettings.Shape.allCases {
                form.toggle(shape.title, settings.shaping.contains(shape)) { on in if on { self.settings.shaping.insert(shape) } else { self.settings.shaping.remove(shape) } }
            }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("确定", isMain: true) { Settings.shared.wordSettings = self.settings; e.sheet = nil }])
    }
    /// 同名的不覆盖，另起一个名字
    private func load(_ text: String) {
        guard let data = Data(base64Encoded: text), var book = try? JSONDecoder().decode(WordBook.self, from: data), !book.name.isEmpty else { return message = "打不开，这不是词典文件" }
        let used = Set((Settings.shared.words + Settings.shared.myWords).map(\.name)), base = book.name
        var n = 2
        while used.contains(book.name) { book.name = "\(base) \(n)"; n += 1 }
        Settings.shared.storeWords(book)
        (picked, message) = (book.name, "已导入「\(book.name)」，\(book.entries.count) 条" + (book.name == base ? "" : "。原来已有同名的，所以改了名字"))
    }
}

/// 新建、重命名词典
final class WordBookNameSheet: Sheet {
    private var name: String, kind: WordBook.Kind
    private let old: String?, done: (String, WordBook.Kind) -> Void
    init(_ book: WordBook?, _ done: @escaping (String, WordBook.Kind) -> Void) { (name, kind, old, self.done) = (book?.name ?? "", book?.kind ?? .paragraph, book?.name, done) }
    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = (old == nil ? "新建词典" : "重命名词典", 420, 250)
        let trimmed = name.trimmed(), isUsed = trimmed != old && (Settings.shared.words + Settings.shared.myWords).contains { $0.name == trimmed }
        form.group("名称") {
            form.text("名称", name, prompt: "50 个字以内") { self.name = $0 }
            if trimmed.count > WordSettings.nameLimit { form.notice("名称有 \(trimmed.count) 个字，最多 \(WordSettings.nameLimit) 个") } else if isUsed { form.notice("已经有同名的词典") }
        }
        form.group("类型") { form.choice("放什么", WordBook.Kind.allCases.map { ($0, $0.title) }, kind) { self.kind = $0 } }
        form.footer([.init("取消") { e.sheet = nil }, .init("确定", isEnabled: !trimmed.isEmpty && trimmed.count <= WordSettings.nameLimit && !isUsed, isMain: true) { e.sheet = nil; self.done(trimmed, self.kind) }])
    }
}

/// 一本词典里的条目；不给名字时查全部启用的词典。点一条就插进正文
final class WordListSheet: Sheet {
    private let book: String?
    private var search = ""
    init(_ book: String?) { self.book = book }
    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = (book ?? "词典", 560, 640)
        let settings = Settings.shared, own = settings.myWords.first { $0.name == book }
        let all = book.map { name in (settings.words + settings.myWords).first { $0.name == name }?.entries ?? [] } ?? settings.lookup.map(\.word)
        let key = search.trimmed().lowercased(), found = all.filter { key.isEmpty || $0.key.lowercased().contains(key) || $0.note.lowercased().contains(key) }
        form.group("查找") { form.text("键码或说明", search, prompt: "如 sqrt、根号") { self.search = $0 } }
        // 一次最多列这么多，免得大词典打开慢
        let shown = found.prefix(120)
        form.group("\(found.count) 条", columns: 2) {
            for word in shown {
                form.card(word.key, detail: word.note, sample: e.wordSample(word, width: 90), buttons: own == nil ? [] : [
                    .init("编辑") { e.sheet = WordSheet(word, in: own!.name) },
                    .init("删除") { var new = own!; new.entries.removeAll { $0.key == word.key }; settings.storeWords(new) },
                ]) { e.sheet = nil; e.closeSheets(); e.insert(content: word.inlines(settings.engine.markup)) }
            }
            if found.count > shown.count { form.caption("只列出前 \(shown.count) 条，请输入键码缩小范围") }
            if found.isEmpty { form.caption(all.isEmpty ? "还没有条目。在正文里选中内容，再点“添加到词典”" : "没有找到") }
        }
        form.footer([.init("关闭", isMain: true) { e.sheet = nil }])
    }
}

/// 把选中的内容收进词典，或者改一条（EE-04-02 到 04、07）
final class WordSheet: Sheet {
    private var word: Word, book: String, isDefault = false
    private let old: (key: String, book: String)?
    init(_ word: Word, in book: String?) {
        self.word = word
        old = book.map { (word.key, $0) }
        let mine = Settings.shared.myWords.map(\.name), target = Settings.shared.wordSettings.target
        self.book = book ?? (mine.contains(target) ? target : mine.first ?? "我的词典")
    }
    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = (old == nil ? "添加到词典" : "编辑条目", 460, 420)
        let settings = Settings.shared, mine = settings.myWords, key = word.key
        let isFine = key.count >= 2 && key.allSatisfy { $0.isASCII && ($0.isLetter || "[]".contains($0)) } && key.first!.isLetter
        let isUsed = mine.first { $0.name == book }?.entries.contains { $0.key == key } == true && !(old.map { $0 == (key, book) } ?? false)
        form.group("替换设置") {
            form.text("关键字", key, prompt: "至少两个英文字母") { self.word.key = $0.trimmed() }
            if !key.isEmpty, !isFine { form.notice("关键字至少两个，只能用英文字母，后面可以带 []") } else if isUsed { form.notice("这本词典里已经有「\(key)」，确定后换成新的") }
            form.text("说明", word.note, prompt: "可以不写") { self.word.note = $0 }
            let names = mine.map(\.name) + (mine.contains { $0.name == book } ? [] : [book])
            form.choice("词典", names.map { ($0, $0) }, book) { self.book = $0 }
            form.toggle("设为默认词典", isDefault || settings.wordSettings.target == book, help: "以后新收的都先放进这一本") { self.isDefault = $0 }
        }
        form.group("替换为") { form.sample(e.wordSample(word, width: 380)) }
        form.group("替换时") {
            form.toggle("重置字号", word.resetsSize, help: "勾上后和插入处的字一样大，不勾就保留收的时候的大小") { self.word.resetsSize = $0 }
            form.toggle("重置文字样式", word.resetsLook, help: "勾上后颜色、字体跟着插入处走") { self.word.resetsLook = $0 }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("确定", isEnabled: isFine, isMain: true) {
            // 换了词典或者关键字，原来的那条去掉
            if let old = self.old, var from = settings.myWords.first(where: { $0.name == old.book }) { from.entries.removeAll { $0.key == old.key }; settings.storeWords(from) }
            var to = settings.myWords.first { $0.name == self.book } ?? WordBook(name: self.book, kind: .paragraph)
            to.entries.removeAll { $0.key == key }
            to.entries.append(self.word)
            to.entries.sort { $0.key < $1.key }
            settings.storeWords(to)
            if self.isDefault { settings.wordSettings.target = self.book }
            e.sheet = nil
            e.say(settings.wordSettings.off.contains(self.book) ? "已收进「\(self.book)」。这本词典停用着，到词典管理里勾上才能用" : "已收进「\(self.book)」，打 \(key) 就能用")
        }])
    }
}

extension Editor {
    func closeSheets() { while sheet != nil { sheet = nil } }
    func wordSample(_ word: Word, width: Double) -> (size: CGSize, draw: (Canvas) -> Void) {
        var p = Paragraph(kind: .body, content: word.inlines(Settings.shared.engine.markup), style: ParagraphStyle())
        (p.style.size, p.style.lineSpacing) = (11, 1)
        return sample([p], width: width, sides: 1, top: 1, extra: 2)
    }
    /// 收选中的内容，不能跨段（EE-04-07）
    func addWord() {
        let range = text.range
        guard range.start.paragraph == range.end.paragraph, range.start.path == range.end.path else { return say("一次只能收一段里的内容") }
        let style = document.innerParagraph(at: range.start).style
        // 把段落的字号、颜色、字体也记下来，“重置”不勾时用得上
        let content = document.content(in: range).formatted { f, _ in
            (f.size, f.color, f.cjkFont) = (f.size ?? style.size, f.color ?? style.color, f.cjkFont ?? style.cjkFont)
        }
        guard !content.isEmpty else { return }
        sheet = WordSheet(Word(key: "", content: content), in: nil)
    }
}
