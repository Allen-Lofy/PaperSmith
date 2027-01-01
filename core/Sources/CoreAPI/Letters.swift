import CoreBase
import EduCore

// 打完字以后按空格加字母，往前一个字一个字地改（EE-03-13、14）

extension Editor {
    /// 改到哪里了。光标没动、接着按时改再前面一个；动过就从光标重新数
    struct LetterFix { var caret: Caret, next: Int, revision: Int64 }
    enum LetterStyle: String, CaseIterable {
        case bold, upright, italic, plain, vector
        func apply(_ f: inout TextFormat, _ mode: TextMode) {
            switch self {
            case .bold: f.bold = true
            case .plain: f.bold = false
            case .upright: f.italic = false
            // 数学里字母本来就斜，不用写
            case .italic: f.italic = mode == .math ? nil : true
            // 印刷体的向量是粗斜体
            case .vector: f.bold = true; f.italic = mode == .math ? nil : true
            }
        }
    }
    func fixLetter(_ style: LetterStyle) {
        let head = text.head, list = document.list(at: head)
        var i = letterFix.flatMap { $0.caret == head && $0.revision == revision ? $0.next : nil } ?? head.offset - 1
        // 空格、标点、分式之类跳过，只改字母和数字
        while i >= 0, list.unit(at: i)?.run?.text.first.map({ $0.isLetter || $0.isNumber }) != true { i -= 1 }
        guard i >= 0 else { return say("前面没有可以改的字了") }
        func at(_ offset: Int) -> Caret { Caret(paragraph: head.paragraph, path: head.path, offset: offset) }
        let before = text
        edit { document, _ in document.format(CaretRange(at(i), at(i + 1))) { style.apply(&$0, $1) }; return before }
        letterFix = LetterFix(caret: text.head, next: i - 1, revision: revision)
    }
}

extension Commands {
    static func addLetters(_ add: (String, @escaping (Editor) -> Bool, @escaping (Editor) -> Void) -> Void) {
        for style in Editor.LetterStyle.allCases { add("letter.\(style.rawValue)", { $0.text.isEmpty && !$0.isDrawing }) { $0.fixLetter(style) } }
    }
}
