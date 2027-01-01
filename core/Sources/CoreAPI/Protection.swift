import CoreBase
import EduCore

/// 样式保护（EE-02-18、19）：常规和数学混着选时，改字体、改颜色不动受保护的那几类字。
/// 默认值和菜单照 EE（A01 14:15 的画面）。菜单里的“项目编号”“表格内文字”“容器内文字”三项没有演示，作用不明，没做。
struct Protection: Codable, Equatable {
    enum Part: String, CaseIterable, Codable {
        /// 字名、粗、斜
        case font = "Font"
        case color = "Color"
        var title: String { self == .font ? "字体" : "字体颜色" }
    }
    var isOn = true
    var font: Set<TextMode> = [.math, .custom, .size], color: Set<TextMode> = []
    subscript(part: Part) -> Set<TextMode> {
        get { part == .font ? font : color }
        set { if part == .font { font = newValue } else { color = newValue } }
    }

    /// 改这一项时哪几类字不动。选中的全是受保护的字时照改（自定规则：A02 19:17 单独选中整式可以加粗）
    func kept(_ item: PartialKeyPath<TextFormat>, among modes: Set<TextMode>) -> Set<TextMode> {
        let part: Part? = item == \TextFormat.color ? .color : [\TextFormat.bold, \TextFormat.italic, \TextFormat.cjkFont, \TextFormat.latinFont].contains(item) ? .font : nil
        guard isOn, let part, !modes.isSubset(of: self[part]) else { return [] }
        return self[part]
    }
}

extension Settings {
    var protection: Protection {
        get { read("设置", "样式保护", as: Protection.self) ?? Protection() }
        set { store("设置", "样式保护", newValue) }
    }
}
