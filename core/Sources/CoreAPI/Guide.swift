import CoreBase
import EduCore

// 状态栏里跟着光标变的一句话。这里只说光标在什么地方、接着按什么，怎么写在 qt 的 help.json

extension Editor {
    struct Tip: Encodable, Equatable {
        /// drawing 正在画图　selected 选着字　cell 表格里　numerator 分子　slot 公式里还有下一格　slotEnd 最后一格　math 正在打数学
        /// blank 题里后面还有空着的　gap 正在写第几个空的答案　formula 在中文里打了公式　question 题里都填了　body 普通文字
        var at: String
        /// 公式里：按空格还是按 Tab 走
        var isSpace: Bool?
        /// 题里下一处空着的是什么，名字见 Document.Blank；是选项时带着字母，是下一个空的答案时带着第几个
        var next: String?, letter: String?
    }
    /// 光标前面刚打的一串像公式，却是按文字打的，如 x^2、f(x)=、1/2
    private var looksLikeFormula: Bool {
        let list = document.list(at: text.head)
        var tail: [Character] = [], at = text.head.offset - 1
        while tail.count < 12, at >= 0, let (text, mode, _) = list.unit(at: at)?.run, mode == .normal, let c = text.first, c.isASCII, !c.isWhitespace { tail.insert(c, at: 0); at -= 1 }
        guard tail.count > 1 else { return false }
        if tail.contains(where: { "^\\".contains($0) }) { return true }
        if tail.indices.dropFirst().dropLast().contains(where: { tail[$0] == "_" && tail[$0 - 1].isLetter && (tail[$0 + 1].isLetter || tail[$0 + 1].isNumber) }) { return true }
        if let slash = tail.firstIndex(of: "/"), slash > 0, slash + 1 < tail.count, tail[slash - 1].isNumber, tail[slash + 1].isNumber { return true }
        return tail.contains(where: \.isLetter) && tail.dropFirst().contains { "=<>+".contains($0) }
    }
    var tip: Tip? {
        if isDrawing { return Tip(at: "drawing") }
        // 正在用输入法，或者候选开着，别打扰
        if composition != nil || wordState != nil { return nil }
        if !text.isEmpty { return Tip(at: "selected") }
        let head = text.head
        if let step = head.path.last {
            let outer = head.leaving(after: false)
            guard let unit = document.list(at: outer).unit(at: step.offset) else { return nil }
            if case .table = unit { return mode == .math ? Tip(at: "math") : Tip(at: "cell") }
            if case .note = unit { return nil }
            let isSpace = mode == .math
            if case .fraction = unit, step.slot == 0 { return Tip(at: "numerator", isSpace: isSpace) }
            let isInside = document.nextSlot(from: head).map { $0.path.count >= head.path.count } ?? false
            return Tip(at: isInside ? "slot" : "slotEnd", isSpace: isSpace)
        }
        if mode == .math { return Tip(at: "math") }
        if looksLikeFormula { return Tip(at: "formula") }
        guard document.paragraphs[head.paragraph].question != nil else {
            return Tip(at: nextWritingBlank(after: head) == nil ? "body" : "lesson")
        }
        if let gap = document.gapAnswer(at: head) { return gap.isWritten ? Tip(at: "blank", next: "gap", letter: String(gap.number + 1)) : Tip(at: "gap", letter: String(gap.number)) }
        guard let next = nextWritingBlank(after: head) else { return Tip(at: "question") }
        guard let blank = document.blanks(in: next.paragraph).first(where: { $0.offset == next.offset }) else { return Tip(at: "lesson") }
        var letter: String?
        if blank.name == .option {
            var at = 0, count = 0
            for inline in document.paragraphs[next.paragraph].content where at < next.offset { if inline == .option { count += 1 }; at += inline.length }
            letter = NumberFormat(numerals: .letter, suffix: "").text(count)
        }
        return Tip(at: "blank", next: blank.name.rawValue, letter: letter)
    }
}
