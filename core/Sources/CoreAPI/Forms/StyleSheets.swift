import CoreBase
import EduCore
import EduLayout

extension StyleFeature {
    var title: String { [category?.title, kind.title, level > 0 ? "\(level) 级" : nil, item == .none ? nil : item.title].compactMap { $0 }.joined(separator: " · ") }
}

extension Editor {
    /// 一条样式套在样本文字上的样子
    func styleSample(_ feature: StyleFeature, _ style: ParagraphStyle, text: String = "样本文字 $f(x)=x^2+1$ Sample", start: Int? = nil, width: Double) -> (size: CGSize, draw: (Canvas) -> Void) {
        var p = Paragraph(kind: .body, content: Settings.shared.engine.markup.parse(text), style: style)
        (p.item, p.startNumber) = (feature.item, start)
        (p.style.align, p.style.before, p.style.leftIndent, p.style.firstLineIndent) = (.left, 0, 0, 0)
        return sample([p], width: width, extra: style.frame == nil ? 4 : 12)
    }
}

/// 段落样式管理器。高亮的一条和勾选是两套选择：“应用”看高亮，“刷新”看勾选（A05 07:14）。
/// 改表是在副本上改，点“完成”或执行应用、刷新时才写进文档；只改表不动已有段落（A05 01:50）
final class StyleManagerSheet: Sheet {
    enum Page: CaseIterable {
        case body, title, one, two, three, special
        var name: String { switch self { case .body: "正文"; case .title: "标题"; case .one: "一类试题"; case .two: "二类试题"; case .three: "三类试题"; case .special: "特殊段落" } }
        var category: QuestionClass? { switch self { case .one: .one; case .two: .two; case .three: .three; default: nil } }
        var kinds: [ParagraphKind] {
            switch self {
            case .body: [.body]
            case .special: [.special]
            case .title: ParagraphKind.allCases.filter { $0.isTitleLike && !$0.isQuestionPart }
            default: ParagraphKind.allCases.filter(\.isQuestionPart)
            }
        }
        func contains(_ f: StyleFeature) -> Bool { kinds.contains(f.kind) && f.category == category }
    }
    private var draft: ParagraphStyleTable, page: Page, checked: Set<UUID>, picked: UUID?
    private var isDefault = false, message = ""

    init(_ e: Editor) {
        let feature = e.paragraph.feature
        draft = e.document.styles
        page = Page.allCases.first { $0.contains(feature) } ?? .body
        checked = Set(draft.definitions.map(\.id))
        picked = draft.definition(for: feature)?.id
    }

    override func build(_ form: Form, _ e: Editor) {
        let visible = draft.definitions.filter { page.contains($0.feature) }, chosen = visible.filter { checked.contains($0.id) }, settings = Settings.shared
        (form.title, form.note, form.width, form.height) = ("段落样式管理器", "当前段落：\(e.paragraph.feature.title)", 620, 640)
        form.group("") {
            // 换页后不再保留看不见的高亮，免得误用上一页的样式
            form.choice("", Page.allCases.map { ($0, $0.name) }, page, isInline: true) { (self.page, self.picked) = ($0, nil) }
        }
        form.group("样式") {
            if visible.isEmpty { form.caption("这一类还没有样式，新建的段落用出厂样式。") }
            for d in visible {
                let isPicked = d.id == picked
                form.card("\(d.feature.title)　\(settings.fonts.title(of: d.style.cjkFont))，\(Form.text(d.style.size)) 磅", warning: draft.isShadowed(d.id) ? "和前面的重复，用不到" : nil, isPicked: isPicked, isChecked: checked.contains(d.id),
                          sample: e.styleSample(d.feature, d.style, width: 520),
                          buttons: isPicked ? [.init("编辑") { self.edit([d], in: e) }, .init("克隆") { if let id = self.draft.clone(d.id) { self.checked.insert(id); self.picked = id } }, .init("删除") { self.draft.remove([d.id]); self.picked = nil }] : [],
                          check: { on in if on { self.checked.insert(d.id) } else { self.checked.remove(d.id) } }) { self.picked = d.id }
            }
        }
        form.group("本页") {
            form.buttons([
                .init("全选") { self.checked.formUnion(visible.map(\.id)) }, .init("全不选") { self.checked.subtract(visible.map(\.id)) },
                .init("批改…", isEnabled: !chosen.isEmpty, help: "一起改本页勾选的样式，只改动到的那一项") { self.edit(chosen, in: e) },
                .init("删除勾选的 \(chosen.count) 条", isEnabled: !chosen.isEmpty, help: "只删样式表里的，文档里的段落不变。点“取消”可以全部还原") { self.draft.remove(Set(chosen.map(\.id))) },
                .init("新建…") { self.create(visible, in: e) },
            ])
        }
        form.group("整张表") {
            form.buttons([
                .init("换成出厂样式") { self.reset(to: settings.styles) },
                .init("换成我的默认", isEnabled: settings.myStyles != nil) { if let mine = settings.myStyles { self.reset(to: mine) } },
                .init("清除所有") { self.reset(to: ParagraphStyleTable()) },
            ])
            form.systemButtons([
                form.system("从文件换…", command: "open:ssf:样式表") { text in
                    guard let data = Data(base64Encoded: text), let new = try? ParagraphStyleTable.ssf(data, map: settings.map), !new.definitions.isEmpty else { return e.say("打不开这个样式表文件") }
                    self.reset(to: new)
                },
                form.system("另存为…", command: "save:ssf:我的样式表") { name in e.exported = try? self.draft.ssf(map: settings.map); self.message = "已存为 \(name)" },
            ])
            form.toggle("设为我的默认", isDefault, help: "以后新建的文档用这张表") { self.isDefault = $0 }
            if !message.isEmpty { form.label(message) }
        }
        form.footer([
            .init("应用", isEnabled: picked != nil, help: "把高亮的样式用到选中段落") { self.apply(toAll: false, in: e) },
            .init("应用到所有类似段落", isEnabled: picked != nil, help: "全文里和选中段落同类的，都改成高亮的样式") { self.apply(toAll: true, in: e) },
            .init("刷新", isEnabled: !checked.isEmpty, help: "选中段落按各自的类型套用勾选的样式") {
                e.change { document, range in document.styles = self.draft; document.refreshStyle(in: range, only: self.checked) }
                self.message = "已刷新选中的 \(e.selection.count) 段"
            },
            .init("取消") { e.sheet = nil },
            .init("完成", isMain: true) {
                e.sheet = nil
                if self.draft != e.document.styles { e.change { document, _ in document.styles = self.draft } }
                if self.isDefault { settings.store("样式", "我的默认样式", self.draft); e.say("以后新建的文档用这张样式表") }
            },
        ])
    }

    private func reset(to styles: ParagraphStyleTable) {
        draft.reset(to: styles)
        (checked, picked, message) = (Set(draft.definitions.map(\.id)), nil, "表已换，点“完成”才生效")
    }
    private func edit(_ list: [StyleDefinition], isNew: Bool = false, in e: Editor) {
        e.sheet = StyleEditSheet(list, isNew: isNew) { new in
            for d in new { if let i = self.draft.definitions.firstIndex(where: { $0.id == d.id }) { self.draft.definitions[i] = d } else { self.draft.definitions.append(d); self.checked.insert(d.id) } }
            guard new.count == 1, let d = new.first else { return }
            (self.page, self.picked) = (Page.allCases.first { $0.contains(d.feature) } ?? self.page, d.id)
        }
    }
    /// 新的一条沿用当前页第一条的外观
    private func create(_ visible: [StyleDefinition], in e: Editor) {
        let kind = page.kinds.first { kind in !visible.contains { $0.feature.kind == kind } } ?? page.kinds[0]
        let feature = StyleFeature(kind: kind, item: kind == .questionTitle ? .number : .none, category: page.category)
        edit([StyleDefinition(feature: feature, style: draft.resolve(feature))], isNew: true, in: e)
    }
    private func apply(toAll: Bool, in e: Editor) {
        guard let definition = draft.definitions.first(where: { $0.id == picked }) else { return }
        var result: Document.StyleApplication?
        e.change { document, range in
            document.styles = self.draft
            result = document.apply(definition, to: toAll ? document.similar(to: range) : Array(range))
        }
        message = switch result {
        case .applied(let count): "已应用到 \(count) 段"
        case .mixesQuestions: "试题和普通段落的样式不能互相套用"
        case .missing(let kind): "选中的段落里没有\(kind.title)"
        case nil: ""
        }
    }
}

/// 编辑一条样式，或把同一项改动用到勾选的几条上
final class StyleEditSheet: Sheet {
    private var list: [StyleDefinition], isNew: Bool, save: ([StyleDefinition]) -> Void
    init(_ list: [StyleDefinition], isNew: Bool, save: @escaping ([StyleDefinition]) -> Void) { (self.list, self.isNew, self.save) = (list, isNew, save) }

    /// 类别：内容、标题、三类试题
    private enum Group: CaseIterable {
        case content, title, one, two, three
        var name: String { switch self { case .content: "内容类"; case .title: "标题类"; case .one: "一类试题"; case .two: "二类试题"; case .three: "三类试题" } }
        var category: QuestionClass? { switch self { case .one: .one; case .two: .two; case .three: .three; default: nil } }
        var kinds: [ParagraphKind] { self == .content ? [.body, .special] : self == .title ? StyleManagerSheet.Page.title.kinds : StyleManagerSheet.Page.one.kinds }
        init(_ f: StyleFeature) { self = Self.allCases.first { $0.category == f.category && $0.kinds.contains(f.kind) } ?? .content }
    }

    override func build(_ form: Form, _ e: Editor) {
        let first = list[0], feature = first.feature, group = Group(feature)
        func change(_ body: (inout ParagraphStyle) -> Void) { for i in list.indices { body(&list[i].style) } }
        let fields = StyleFields(form: form, style: first.style, kind: feature.kind, family: e.document.mathLook.family) { _, body in change(body) }
        (form.title, form.width, form.height) = (list.count > 1 ? "批改 \(list.count) 条样式" : isNew ? "新建样式" : "编辑样式", 420, 640)
        form.group("样子") { form.sample(e.styleSample(feature, first.style, width: 370)) }
        if list.count > 1 { form.group("") { form.caption("下面显示的是第一条的数值，只有改动到的那一项会用到全部 \(list.count) 条。") } } else {
            form.group("段落属性") {
                form.choice("类别", Group.allCases.map { ($0, $0.name) }, group) { new in
                    self.list[0].feature.category = new.category
                    if !new.kinds.contains(feature.kind) { self.list[0].feature.kind = new.kinds[0] }
                }
                form.choice("段落类型", group.kinds.map { ($0, $0.title) }, feature.kind) { self.list[0].feature.kind = $0 }
                form.choice("缩进级别", Paragraph.levelRange.map { ($0, "级别 \($0)") }, feature.level) { self.list[0].feature.level = $0 }
                form.choice("项目类型", ItemKind.allCases.map { ($0, $0.title) }, feature.item) { self.list[0].feature.item = $0 }
                form.caption("类型、级别和项目类型决定样式对应哪些段落。")
            }
        }
        fields.text()
        fields.spacing()
        if let item = list.map(\.feature.item).first(where: { $0 != .none }) { form.group("编号") { fields.numbering(item) } }
        e.ornamentFields(form, first.style, canAdjust: false, pick: { new in
            for i in self.list.indices {
                self.list[i].style.setOrnament(new)
                if new != nil, self.list[i].feature.item == .none { self.list[i].feature.item = .label; (self.list[i].style.numberFormat.prefix, self.list[i].style.numberFormat.suffix) = ("", "") }
            }
        }) { _, body in change { $0.changeOrnament(body) } }
        fields.box()
        form.footer([.init("取消") { e.sheet = nil }, .init("确定", isMain: true) { e.sheet = nil; self.save(self.list) }])
    }
}
