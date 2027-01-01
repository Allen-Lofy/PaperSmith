import CoreBase
import EduCore
import EduLayout

// 目录、书签、脚注和尾注。规则见 EduCore 的 Contents.swift、Note.swift

extension Editor {
    /// 插入或更新目录。页码按输出的版本算，目录变长会把后面推到下一页，排到不再变为止
    func placeContents(_ options: ContentsOptions) {
        let isNew = document.contentsRange(near: selection.lowerBound) == nil
        guard !document.headings().isEmpty else { return say("还没有标题。先把要列进目录的段落设成大标题、标题 1–3 或小标题") }
        edit { document, selection in
            guard let range = document.placeContents(options, near: selection.head.paragraph) else { return selection }
            for _ in 0..<6 {
                let layout = Settings.shared.engine.layout(document, edition: document.edition), labels = layout.pageLabels
                let isChanged = document.fillContents(range, options) { i in layout.firstLine(of: i).map { labels[$0.page] } ?? "" }
                if !isChanged { break }
            }
            return CaretSelection(document.start(of: range.lowerBound))
        }
        say(isNew ? "已插入目录。标题或页码变了，点“更新目录”" : "目录已更新")
    }
    var hasContents: Bool { document.contentsRange(near: 0) != nil }

    /// 按住 Ctrl（Mac 上是 ⌘）点目录里的一条，跳到那个标题；点编号跳到注文，点注文跳回编号
    func follow(_ caret: Caret) -> Bool {
        if let i = document.heading(ofEntry: caret.paragraph) { select(CaretSelection(document.start(of: i))); return true }
        if let place = document.notePlace(at: caret) { select(CaretSelection(place.caret.at(place.caret.offset + 1))); return true }
        for offset in [caret.offset, caret.offset - 1] where offset >= 0 {
            if case .note? = document.list(at: caret).unit(at: offset) {
                select(CaretSelection(Caret(paragraph: caret.paragraph, path: caret.path + [CaretStep(offset: offset, slot: 0)])))
                return true
            }
        }
        return false
    }

    /// 在光标处加一个注释，光标到页底去写注文
    func insertNote(isEnd: Bool) {
        finishComposition()
        guard document.notePlace(at: text.head) == nil else { return say("注文里不能再加注释") }
        guard text.head.path.count == document.paragraphDepth(at: text.head) else { return say("公式里面不能加注释，先把光标移到公式后面") }
        edit { document, selection in
            // 选着字时加在这些字的后面，字不动
            let caret = document.insert([.note(Note(isEnd: isEnd))], at: selection.range.end)
            return CaretSelection(Caret(paragraph: caret.paragraph, path: caret.path + [CaretStep(offset: caret.offset - 1, slot: 0)]))
        }
        mode = .normal
    }

    /// 书签名重复时挪到新的位置，和 Word 一样
    func addBookmark(_ name: String) {
        edit { document, selection in
            let caret = selection.range.start, before = document.bookmarks
            guard !before.contains(where: { $0.name == name && $0.caret.isSamePlace(caret) }) else { return selection }
            var at = caret
            // 同名的在同一层前面时，删掉以后位置往前一格
            at.offset -= before.count { $0.name == name && $0.caret.paragraph == caret.paragraph && $0.caret.path == caret.path && $0.caret.offset < caret.offset }
            document.removeBookmark(name)
            return CaretSelection(document.insert([.bookmark(name)], at: document.clamped(at)))
        }
    }
}

/// 目录窗口
final class ContentsSheet: Sheet {
    private var options: ContentsOptions
    init(_ e: Editor) { options = e.document.contentsRange(near: e.selection.lowerBound).map(e.document.contentsOptions) ?? ContentsOptions() }
    override func build(_ form: Form, _ e: Editor) {
        let isNew = !e.hasContents, depths = e.document.headings().map(\.depth), deepest = (depths.max() ?? 0) + 1
        (form.title, form.width, form.height) = ("目录", 420, 300)
        form.group("内容") {
            let shown = min(options.depth, max(deepest, 1))
            form.choice("列到", (1...max(deepest, 1)).map { ($0, "第 \($0) 级") }, shown) { self.options.depth = $0 == deepest ? max($0, ContentsOptions().depth) : $0 }
            form.toggle("页码", options.showsPages) { self.options.showsPages = $0 }
            form.choice("前导符", TabStop.Leader.allCases.map { ($0, $0.title) }, options.leader) { self.options.leader = $0 }
        }
        form.group("说明") {
            if depths.isEmpty { form.notice("还没有标题。先把要列进目录的段落设成大标题、标题 1–3 或小标题") } else {
                form.caption("共 \(depths.count { $0 < options.depth }) 条。" + (isNew ? "目录放在光标处；光标不在空段落里时，放在下一段。" : "会换掉现有的目录。") + "按住 \(Form.commandKey) 点目录里的一条，跳到那个标题。")
            }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init(isNew ? "插入" : "更新", isEnabled: !depths.isEmpty, isMain: true) { e.sheet = nil; e.placeContents(self.options) }])
    }
}

/// 书签窗口，照 EE：名字、按位置排序、添加、删除、定位、清空
final class BookmarksSheet: Sheet {
    private var name = "", picked: String?, byPlace = true
    override func build(_ form: Form, _ e: Editor) {
        let all = e.document.bookmarks, list = byPlace ? all : all.sorted { $0.name < $1.name }
        if let own = picked, !all.contains(where: { $0.name == own }) { picked = nil }
        (form.title, form.width, form.height) = ("书签", 420, 380)
        let typed = name.trimmed(), isUsed = all.contains { $0.name == typed }
        form.group("新书签") {
            form.text("书签名", name, prompt: "给光标处起个名字") { self.name = $0 }
            form.buttons([.init(isUsed ? "挪到这里" : "添加", isEnabled: !typed.isEmpty) { e.addBookmark(typed); (self.picked, self.name) = (typed, "") }])
        }
        form.group("已有的书签") {
            if list.isEmpty { form.caption("还没有书签") }
            for item in list {
                let around = e.document.paragraphs[item.caret.paragraph].plainText.trimmed()
                form.card(item.name, detail: around.isEmpty ? "第 \(item.caret.paragraph + 1) 段" : String(around.prefix(24)), isPicked: item.name == picked) { self.picked = item.name }
            }
            if !list.isEmpty { form.toggle("按位置排序", byPlace) { self.byPlace = $0 } }
        }
        form.footer([.init("清空", isEnabled: !all.isEmpty) { e.edit { d, s in d.removeBookmark(nil); return CaretSelection(d.clamped(s.head)) } },
                     .init("删除", isEnabled: picked != nil) { let own = self.picked; e.edit { d, s in d.removeBookmark(own); return CaretSelection(d.clamped(s.head)) } },
                     .init("关闭") { e.sheet = nil },
                     .init("定位", isEnabled: picked != nil, isMain: true) {
                         guard let place = all.first(where: { $0.name == self.picked })?.caret else { return }
                         e.sheet = nil
                         e.select(CaretSelection(place.at(place.offset + 1)))
                     }])
    }
}
