import CoreBase
import EduCore

// 数学里打字直接成形：<= 变成 ≤，/ 变成分数线，括号配对，等号走出上下标。每一项可以分别关，见 WordSettings.Shape

extension Editor {
    /// 打这个字时先看要不要成形，返回 true 表示已经处理
    func shape(_ string: String) -> Bool {
        guard string.count == 1, let c = string.first, text.isEmpty else { return false }
        let on = Settings.shared.wordSettings.shaping
        if on.contains(.leaving), "=<>≤≥≠".contains(c) { leaveStructures() }
        if on.contains(.fraction), c == "/" { makeFraction(); return true }
        return on.contains(.pairs) && openScript == nil && pair(c)
    }

    private func character(_ i: Int, _ list: [Inline]) -> Character? {
        guard i >= 0, let run = list.unit(at: i)?.run, run.mode == .math else { return nil }
        return run.text.first
    }

    /// 在分式、上下标的末尾打关系符，先走到外面。自己写了花括号的（x_{i=1}）和求和的下限不走
    private func leaveStructures() {
        guard openScript?.isBraced != true else { return }
        var caret = text.head
        while let step = caret.path.last {
            let list = document.list(at: caret), outside = caret.leaving(after: true)
            guard caret.offset == list.length, !list.isPlaceholder else { break }
            switch document.list(at: outside).unit(at: step.offset) {
            case .script?, .fraction?: caret = outside
            default: caret = text.head; return
            }
            select(CaretSelection(caret))
        }
    }

    /// 把前面一项变成分子，光标停在分母。一项是连着的数、字母、上下标、括号里的一串；外面的一对括号去掉
    private func makeFraction() {
        edit { document, selection in
            let caret = selection.head, list = document.list(at: caret)
            var from = caret.offset
            if !list.isPlaceholder { while let start = startOfItem(before: from, list) { from = start } }
            return Self.fraction(&document, caret, from)
        }
    }
    /// 前面紧挨着的一个字、一对括号或者一个结构从哪里开始；是运算符、汉字这些就到头了
    private func startOfItem(before end: Int, _ list: [Inline]) -> Int? {
        guard end > 0, let unit = list.unit(at: end - 1) else { return nil }
        guard let c = character(end - 1, list) else {
            switch unit {
            case .script, .root, .fraction, .fence, .accent: return end - 1
            default: return nil
            }
        }
        if c.isLetter || c.isNumber || ".′'°!".contains(c) { return end - 1 }
        guard ")]".contains(c) else { return nil }
        var depth = 0
        for at in stride(from: end - 1, through: 0, by: -1) {
            if let d = character(at, list) { depth += ")]".contains(d) ? 1 : "([".contains(d) ? -1 : 0 }
            if depth == 0 { return at }
        }
        return nil
    }
    private static func fraction(_ document: inout Document, _ caret: Caret, _ from: Int) -> CaretSelection {
        guard from < caret.offset else { return CaretSelection(document.insertTemplate([.fraction([.slot], [.slot])], at: caret)) }
        var top = document.list(at: caret).slice(from..<caret.offset)
        let text = top.count == 1 ? top[0].run?.text : nil
        func isWhole(_ s: String) -> Bool {
            var depth = 0
            for (i, c) in s.enumerated() { depth += c == "(" ? 1 : c == ")" ? -1 : 0; if depth == 0 { return i == s.count - 1 } }
            return false
        }
        let plain = text ?? top.map { $0.run?.text ?? "□" }.joined()
        if plain.first == "(", isWhole(plain), plain.count > 2 { top = top.slice(1..<(caret.offset - from - 1)) }
        document.paragraphs[caret.paragraph].content.updateList(at: caret.path) { $0 = $0.replacing(from..<caret.offset, with: [.fraction(top, [.slot])]) }
        return CaretSelection(Caret(paragraph: caret.paragraph, path: caret.path + [CaretStep(offset: from, slot: 1)], offset: 0))
    }

    /// ( 补上 )。再打 ) 时跳过补的那个；打 ] 时把它换掉，区间照样写
    private func pair(_ c: Character) -> Bool {
        guard "()]".contains(c) else { return false }
        let caret = text.head, list = document.list(at: caret), format = document.typingFormat(at: caret, mode: .math)
        let next = character(caret.offset, list)
        if c == "(" {
            // 后面紧跟着字时多半是要把它括起来，不补
            if let next, next.isLetter || next.isNumber { return false }
            edit(isTyping: true) { document, _ in
                let end = document.insert([.run("()", .math, format)], at: caret)
                return CaretSelection(Caret(paragraph: end.paragraph, path: end.path, offset: end.offset - 1))
            }
            return true
        }
        let all = (0..<list.length).compactMap { character($0, list) }
        guard next == ")", all.count(where: { $0 == "(" }) <= all.count(where: { $0 == ")" }) else { return false }
        let after = Caret(paragraph: caret.paragraph, path: caret.path, offset: caret.offset + 1)
        if c == ")" { select(CaretSelection(after)) } else {
            edit(isTyping: true) { document, _ in
                document.paragraphs[caret.paragraph].content.updateList(at: caret.path) { $0 = $0.replacing(caret.offset..<(caret.offset + 1), with: [.run("]", .math, format)]) }
                return CaretSelection(after)
            }
        }
        return true
    }

    /// 刚打的字和前一个字连起来是一个符号时换掉。另算一步撤销：不想换就按一次撤销
    func joinSymbols() {
        let settings = Settings.shared, caret = text.head, list = document.list(at: caret)
        guard settings.wordSettings.shaping.contains(.symbols), text.isEmpty, caret.offset >= 2,
              let a = character(caret.offset - 2, list), let b = character(caret.offset - 1, list),
              let symbol = settings.hints.shapes[String([a == "−" ? "-" : a, b == "−" ? "-" : b])] else { return }
        edit { document, _ in
            let format = list.unit(at: caret.offset - 1)?.run?.format ?? TextFormat()
            document.paragraphs[caret.paragraph].content.updateList(at: caret.path) { $0 = $0.replacing((caret.offset - 2)..<caret.offset, with: [.run(symbol, .math, format)]) }
            return CaretSelection(Caret(paragraph: caret.paragraph, path: caret.path, offset: caret.offset - 1))
        }
    }
}
