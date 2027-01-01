import CoreBase
import EduCore

/// 界面能发来的命令，按名字找。按键、菜单、按钮都只写名字，对应关系放在界面的 JSON 里
enum Commands {
    typealias Run = (_ editor: Editor, _ extend: Bool) -> Bool
    struct Command {
        var run: Run
        /// 按钮要不要亮着、能不能点。两个分开写：写在一行时，编译器（Swift 6.1）把两个默认值当成同一个
        var isOn: (Editor) -> Bool = { _ in false }
        var isEnabled: (Editor) -> Bool = { _ in true }
    }
    nonisolated(unsafe) static let all: [String: Command] = {
        var all = keys.mapValues { Command(run: $0) }.merging(actions) { $1 }
        all["mode.normal"]!.isOn = { $0.mode == .normal }
        all["mode.math"]!.isOn = { $0.mode == .math }
        all["edit.undo"]!.isEnabled = { !$0.undos.isEmpty }
        all["edit.redo"]!.isEnabled = { !$0.redos.isEmpty }
        return all
    }()

    static func run(_ name: String, in editor: Editor, extend: Bool) -> Bool {
        guard let command = all[name] else { return false }
        editor.finishComposition()
        if !keepsColumn.contains(name) { editor.forgetColumn() }
        // 画布打开时，全选、删除是对图形的，打字、移动光标先离开画布
        if editor.isDrawing, keys[name] != nil {
            switch name {
            case "edit.undo", "edit.redo": break
            case "edit.selectAll": editor.pick(Set((editor.activeFigure?.elements ?? []).indices)); return true
            case "delete.backward", "delete.forward": return editor.press(key: "delete")
            default: editor.finishDrawing()
            }
        }
        return command.isEnabled(editor) && command.run(editor, extend)
    }

    /// 上下移动时记着原来的横向位置
    private static let keepsColumn: Set = ["move.up", "move.down", "move.pageUp", "move.pageDown"]

    private static func move(_ to: @escaping (Document, Caret) -> Caret?) -> Run { { e, extend in e.move(to(e.document, e.text.head), extend: extend) } }
    /// 有选区时，左右键先收起选区
    private static func step(forward: Bool) -> Run {
        { e, extend in
            if !extend, !e.text.isEmpty { return e.move(forward ? e.text.range.end : e.text.range.start, extend: false) }
            return e.move(e.document.moved(e.text.head, forward: forward), extend: extend)
        }
    }
    private static func delete(_ body: @escaping (inout Document, Caret) -> CaretSelection) -> Run {
        { e, _ in
            guard e.text.isEmpty else { e.edit { d, s in CaretSelection(d.clear(s)) }; return true }
            e.edit(isTyping: true) { body(&$0, $1.head) }
            e.findWords()
            return true
        }
    }
    private static func mode(_ new: TextMode) -> Run {
        { e, _ in
            // 有选区时转换选中的文字，否则只影响后续输入（A01 07:27）
            if e.text.isEmpty { e.mode = new } else if new == .math, e.convertScripts() { return true } else { e.edit { d, s in d.convert(s.range, to: new); return s } }
            return true
        }
    }

    /// 打字、移动、删除
    nonisolated(unsafe) private static let keys: [String: Run] = [
        "edit.undo": { e, _ in e.undo() },
        "edit.redo": { e, _ in e.redo() },
        "edit.selectAll": { e, _ in e.select(CaretSelection(anchor: e.document.start(of: 0), head: e.document.end(of: e.document.paragraphs.count - 1))); return true },

        "move.left": step(forward: false),
        "move.right": step(forward: true),
        "move.wordLeft": move { $0.movedByWord($1, forward: false) },
        "move.wordRight": move { $0.movedByWord($1, forward: true) },
        "move.up": { e, x in e.moveVertically(down: false, lines: 1, extend: x) },
        "move.down": { e, x in e.moveVertically(down: true, lines: 1, extend: x) },
        "move.pageUp": { e, x in e.moveVertically(down: false, lines: 20, extend: x) },
        "move.pageDown": { e, x in e.moveVertically(down: true, lines: 20, extend: x) },
        "move.lineStart": { e, x in e.move(e.lineEdge(end: false), extend: x) },
        "move.lineEnd": { e, x in e.move(e.lineEdge(end: true), extend: x) },
        "move.documentStart": move { d, _ in d.start(of: 0) },
        "move.documentEnd": move { d, _ in d.end(of: d.paragraphs.count - 1) },

        "delete.backward": delete { $0.deleteBackward(at: $1) },
        "delete.forward": delete { $0.deleteForward(at: $1) },
        "delete.wordBackward": delete { CaretSelection($0.delete(CaretRange($0.movedByWord($1, forward: false), $1))) },
        "delete.wordForward": delete { CaretSelection($0.delete(CaretRange($1, $0.movedByWord($1, forward: true)))) },

        "insert.newline": { e, _ in
            var isDone = true
            e.edit { d, s in
                let caret = d.clear(s)
                guard let next = d.insertNewline(at: caret) else { isDone = false; return CaretSelection(caret) }
                return CaretSelection(next)
            }
            return isDone
        },
        // Shift+回车若停在公式里，也按加一行处理
        "insert.lineBreak": { e, _ in
            guard e.text.head.path.isEmpty else { return run("insert.newline", in: e, extend: false) }
            e.replaceSelection(with: [.softBreak])
            return true
        },
        // 公式里跳槽；几个空的答案之间补分号；题里后面还有空着的选项、答案、解析就跳过去；题干开头或选项段里加选项，其余插入制表符
        "insert.tab": { e, _ in
            let head = e.text.head, p = e.document.paragraphs[head.paragraph]
            if !head.path.isEmpty { return e.move(e.document.nextSlot(from: head), extend: false) }
            // 有几个空的填空题，写完一个空的答案就补上分号，接着写下一个空的
            if e.text.isEmpty, let gap = e.document.gapAnswer(at: head), gap.isWritten { e.mode = .normal; e.type(gap.mark); return true }
            if e.text.isEmpty, let next = e.document.nextBlank(after: head) { return e.move(next, extend: false) }
            if p.kind == .options || (p.kind == .stem && head.offset == 0 && e.text.isEmpty) {
                e.edit { d, s in let caret = d.clear(s); return CaretSelection(d.insertOption(at: caret) ?? caret) }
            } else { e.replaceSelection(with: [.tab]) }
            return true
        },
        "move.previousSlot": move { $0.previousSlot(from: $1) },

        "mode.normal": mode(.normal),
        "mode.math": mode(.math),
        "mode.toggle": { e, x in mode(e.mode == .math ? .normal : .math)(e, x) },
        // 数学里短按空格跳槽，最外层则回到常规；常规里就是空格
        "space.tap": { e, _ in
            guard e.mode == .math else { e.type(" "); return true }
            if let next = e.document.nextSlot(from: e.text.head) { e.select(CaretSelection(next)) } else { e.mode = .normal }
            return true
        },
    ]
}
