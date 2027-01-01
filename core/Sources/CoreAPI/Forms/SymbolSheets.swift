import CoreBase
import EduCore

/// 特殊字符（EE-03-09）。字符表在 characters.json
struct CharacterGroups: Decodable { struct Group: Decodable { var title: String, text: String }; var groups: [Group] = [] }

final class CharactersSheet: Sheet {
    private static let columns = 14, recentLimit = 14
    private var group = 0, picked: Character?, code = ""
    override func build(_ form: Form, _ e: Editor) {
        let settings = Settings.shared, all = settings.characters.groups, recent = settings.read("设置", "最近的字符", as: [String].self) ?? []
        (form.title, form.width, form.height) = ("特殊字符", 560, 430)
        func grid(_ list: [Character]) {
            form.cells(list.enumerated().map { .init(title: String($1), row: $0 / Self.columns, column: $0 % Self.columns, rows: 1, columns: 1, isPicked: $1 == picked) }, hasHead: false) { self.picked = list[$0] }
        }
        form.group("子集") { form.choice("子集", all.indices.map { ($0, all[$0].title) }, group) { self.group = $0 } }
        if all.indices.contains(group) { form.group(all[group].title) { grid(Array(all[group].text)) } }
        if !recent.isEmpty { form.group("最近用过") { grid(recent.compactMap(\.first)) } }
        form.group("编码") {
            form.text("十六进制", code, prompt: "如 24C9") { text in
                self.code = text
                if let v = UInt32(text.trimmed().lowercased().hasPrefix("0x") ? String(text.trimmed().dropFirst(2)) : text.trimmed(), radix: 16), let u = Unicode.Scalar(v), v >= 32 { self.picked = Character(u) }
            }
            if let picked { form.label("选中：\(picked)　" + picked.unicodeScalars.map { "0x" + hexText(Int($0.value), 4) }.joined(separator: " ")) }
        }
        form.footer([.init("关闭") { e.sheet = nil }, .init("插入", isEnabled: picked != nil, isMain: true) {
            guard let c = self.picked else { return }
            settings.store("设置", "最近的字符", Array(([String(c)] + recent.filter { $0 != String(c) }).prefix(Self.recentLimit)))
            // 窗口不关，可以接着插
            e.replaceSelection(with: [.run(String(c), e.mode, e.document.typingFormat(at: e.text.range.start, mode: e.mode))])
        }])
    }
}

/// 向量书写方式转换（EE-03-15），选项照 EE 的窗口（A02-vec）。“含矩阵向量”“仅限向量字体”没有演示，作用不明，没做
final class VectorSheet: Sheet {
    private var rule = VectorRule(), isLimited = false, letters = "a-c,F,G"
    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("向量书写方式转换", 440, 370)
        let list = VectorRule.letters(letters), isFine = !isLimited || list != nil
        form.group("任务类型") {
            form.choice("改成", [(VectorRule.Task.bold, "粗体向量（印刷型）"), (.arrow, "箭头向量（书写型）"), (.fix, "矫正粗体向量的样式")], rule.task, help: "矫正：粗体的字母一律改成粗斜体，零改成粗的直体") { self.rule.task = $0 }
        }
        form.group("字母范围") {
            form.choice("范围", [(false, "所有英文字母"), (true, "只限下面这些")], isLimited, isInline: true) { self.isLimited = $0 }
            if isLimited {
                form.text("字母", letters, prompt: "如 a-c,F,G") { self.letters = $0 }
                if list == nil { form.notice("写法不对。用逗号隔开，连着的几个写成 a-c") }
            }
            form.toggle("零向量", rule.includesZero) { self.rule.includesZero = $0 }
        }
        form.group("其他条件") {
            form.choice("原来的斜体", [(Bool?.none, "任意"), (true, "斜体"), (false, "直体")], .some(rule.italic)) { self.rule.italic = $0 }
            if rule.task == .arrow { form.toggle("只改粗体的字母", rule.onlyBold, help: "不勾时，范围里的数学字母都加箭头") { self.rule.onlyBold = $0 } }
            form.toggle("连着的几个字母不改", rule.skipsRuns, help: "如 AB、abc") { self.rule.skipsRuns = $0 }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("确定", isEnabled: isFine, isMain: true) {
            self.rule.letters = self.isLimited ? list : nil
            let rule = self.rule
            e.sheet = nil
            e.repair("已转换") { $0.convertVectors(rule, in: $1) }
        }])
    }
}
