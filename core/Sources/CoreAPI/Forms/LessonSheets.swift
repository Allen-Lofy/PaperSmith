import CoreBase
import EduCore
import EduLayout

final class LessonSheet: Sheet {
    private var picked: String?

    override func build(_ form: Form, _ e: Editor) {
        let settings = Settings.shared, own: [StoredLesson] = settings.stored(in: StoredLesson.folder)
        (form.title, form.note, form.width, form.height) = ("学案和试卷", "选好结构，按 Tab 依次填写", 650, 580)
        let ids = settings.lessons.map { "内置/" + $0.id } + own.map { "自存/" + $0.name }
        if picked.map(ids.contains) != true { picked = ids.first }
        for group in ["学案", "试卷"] {
            form.group(group, isSide: true) {
                for lesson in settings.lessons where lesson.group == group {
                    let id = "内置/" + lesson.id
                    form.card(lesson.title, detail: lesson.note, isPicked: picked == id) { self.picked = id }
                }
            }
        }
        form.group("自己存的", isSide: true) {
            for item in own {
                let id = "自存/" + item.name
                form.card(item.name, isPicked: picked == id, buttons: [.init("删除", help: "移到废纸篓，可以找回") {
                    settings.remove(StoredLesson.folder, item.name)
                }]) { self.picked = id }
            }
        }
        let builtIn = settings.lessons.first { picked == "内置/" + $0.id }
        let fragment = builtIn?.fragment(settings) ?? own.first { picked == "自存/" + $0.name }?.fragment
        if let fragment, !fragment.paragraphs.isEmpty {
            let empty = Paragraph(kind: .body, content: [], style: ParagraphStyle())
            var sample = Document(name: "", paragraphs: [empty], styles: e.document.styles)
            (sample.page, sample.mathLook) = (e.document.page, e.document.mathLook)
            // 用同一套插入规则排出预览。
            let preview = Editor(sample)
            preview.insertLesson(fragment)
            let layout = preview.layout
            if !layout.pages.isEmpty {
                var options = RenderOptions()
                options.writingHints = settings.lessonFields(in: layout.document).hints
                options.prompts = settings.prompts
                let size = layout.pageSize
                form.pages = .init(count: 1, width: size.width, height: size.height, captions: ["第一页"])
                form.drawPage = { _, canvas in Renderer(options: options).draw(page: 0, of: layout, in: canvas) }
            }
        } else {
            form.group("") { form.caption("没有可用的学案或试卷模板") }
        }
        form.footer([.init(e.query("blank") != nil ? "从空白开始" : "取消") { e.sheet = nil },
                     .init("用这个", isEnabled: fragment?.paragraphs.isEmpty == false, isMain: true) {
            e.sheet = nil
            if let fragment { e.insertLesson(fragment) }
        }])
    }
}

final class SaveLessonSheet: Sheet {
    private var name: String

    init(_ e: Editor) { name = e.document.paragraphs.first { $0.kind == .bigTitle && !$0.content.isEmpty }?.plainText ?? "" }

    override func build(_ form: Form, _ e: Editor) {
        let settings = Settings.shared, folder = StoredLesson.folder, title = name.trimmed()
        (form.title, form.width) = ("存成学案模板", 410)
        form.group("") {
            form.text("名称", name, prompt: "例如：高一数学复习学案") { self.name = $0 }
            form.caption("保存这份文档的内容、题目和配图。")
            if settings.read(folder, title, as: StoredLesson.self) != nil { form.caption("保存后会替换同名模板。") }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("保存", isEnabled: !title.isEmpty, isMain: true) {
            let doc = e.document
            let fragment = doc.fragment(CaretRange(Caret(paragraph: 0), doc.end(of: doc.paragraphs.count - 1)))
            settings.store(folder, title, StoredLesson(name: title, fragment: fragment))
            e.sheet = nil
            e.say("已存为学案模板「\(title)」")
        }])
    }
}
