import CoreBase
import EduCore
import EduLayout

/// 字体、字号、颜色的可选项
struct Fonts: Decodable {
    struct Family: Decodable { var title: String, name: String }
    struct Math: Decodable { var title: String, name: String, variable: String, upright: String, symbol: String
        /// 见 MathFonts.corrections，写成 “b14 c25”，千分之一字号
        var corrections: String?
        /// 见 MathFonts.hugsComma
        var hugsComma: Bool?
    }
    var families: [Family] = [], latinFamilies: [Family] = [], mathFamilies: [Math] = []
    func title(of family: String) -> String { families.first { $0.name == family }?.title ?? family }
}
struct Paper: Decodable, Equatable { var name: String, width: Double, height: Double }

/// 用户自己存的一份东西，一个文件一份，名字以文件名为准
protocol Stored: Codable { var name: String { get set } }
extension StyleTemplate: Stored {}
extension Ornament: Stored {}

/// 界面交来的规则和默认值，程序启动时设好
final class Settings {
    nonisolated(unsafe) static let shared = Settings()
    var engine = LayoutEngine()
    var map = WsdMap(), word = WordMap()
    var styles = ParagraphStyleTable(), page: PageSetup?
    /// 综合修正、识别试题的对照表，表格计算和新表格的默认值
    var repair: RepairRules?, recognize: RecognizeRules?
    struct Formula: Decodable, Equatable { let id: String?; let title: String; let text: String }
    struct Calculate: Decodable { var digits = 4, tableDigits = 2, quick: [Formula] = [], examples: [Formula] = [] }
    var calculate = Calculate()
    struct Chemistry: Decodable { var bondLength: Double; var presets: [Formula] }
    var chemistry: Chemistry?
    var parts = PartLibrary()
    var play = PlaySettings(), math = MathLookSettings()
    struct NewTable: Decodable { var height = 20.0, width = 50.0 }
    var table = NewTable()
    private struct TableOnly: Decodable { var table: NewTable }
    var drawing = DrawingConfig()
    /// 内置的词典，和排好的索引，见 Words.swift；特殊字符
    var words: [WordBook] = [], wordIndex: [Found]?, hints = Hints(), characters = CharacterGroups()
    var fonts = Fonts(), papers: [Paper] = [], impositions: [Imposition] = []
    var themes: [ColorTheme] = []
    struct PicturePreset: Decodable, Equatable { var name: String, detail: String?, look: PictureLook }
    var picturePresets: [PicturePreset] = []
    /// 点一下就插入的空白题
    /// lines 是题干下面另起的几行，如小问的“（1）”
    struct Start: Decodable { var id: String, title: String, body: BankPaper.Body, lines: [String]? }
    private struct Starts: Decodable { var starts: [Start], prompts: [String: String]? }
    var starts: [Start] = []
    var lessons: [Lesson] = []
    /// 空着的地方显示的提示字，名字见 Document.Blank
    var prompts: [Document.Blank.Name: String] = [:]
    var ornaments: [Ornament] = [], presets: [SearchPreset] = [], studentCheck: StudentCheck?

    /// 编辑提示用的颜色，纸面上总用浅色那一套
    private var colors: [String: String] = [:]
    func hex(_ name: String) -> String { colors[name] ?? "#808080" }
    func color(_ name: String) -> Color { Color(hex: hex(name)) }

    private struct Page: Decodable { var setup: PageSetup, papers: [Paper], impositions: [Imposition] }
    private struct Input: Decodable { var studentCheck: StudentCheck }
    private struct Search: Decodable { var presets: [SearchPreset] }
    /// 主题里除了颜色还有说明文字，只取成对的
    private struct Pair: Decodable {
        var light: String?
        init(from decoder: Decoder) throws { light = try? decoder.singleValueContainer().decode([String].self).first }
    }

    func load(_ name: String, _ json: Data) -> Bool {
        if name.hasPrefix(Self.userPrefix) { files[String(name.dropFirst(Self.userPrefix.count))] = json; wordIndex = nil; return true }
        func read<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: json) }
        do {
            switch name {
            case "wsd": map = try read(WsdMap.self); engine.pictureFonts = map
            case "symbols":
                let more = engine.markup.more
                engine.markup = Markup(symbols: try read([String: String].self))
                engine.markup.more = more
            case "latex": engine.markup.more = try read(Markup.More.self)
            case "words": try readWords(json); wordIndex = nil
            case "hints": hints = try read(Hints.self); wordIndex = nil
            case "notes": NoteLook.current = try read(NoteLook.self)
            case "characters": characters = try read(CharacterGroups.self)
            case "figures": engine.figures = try read([String: Figure].self)
            case "word": word = try read(WordMap.self)
            case "page": let new = try read(Page.self); (page, papers, impositions) = (new.setup, new.papers, new.impositions)
            case "styles": styles = try read(ParagraphStyleTable.self); ParagraphStyleTable.factory = styles.definitions
            case "repair": repair = try read(RepairRules.self)
            case "recognize": recognize = try read(RecognizeRules.self)
            case "calculate": calculate = try read(Calculate.self)
            case "play": play = try read(PlaySettings.self); (Playback.factory, PlayEffect.all, PageTurn.names) = (play.rules, play.effects, play.turns.map(\.id))
            case "mathlook": math = try read(MathLookSettings.self); addMathFamilies()
            case "parts": parts = try read(PartLibrary.self)
            case "chemistry": chemistry = try read(Chemistry.self)
            case "drawing": (table, drawing) = (try read(TableOnly.self).table, try read(DrawingConfig.self))
            case "input": studentCheck = try read(Input.self).studentCheck
            case "search": presets = try read(Search.self).presets
            case "lessons": lessons = try read(Lessons.self).templates
            case "questions":
                let all = try read(Starts.self)
                starts = all.starts
                prompts = Dictionary(uniqueKeysWithValues: (all.prompts ?? [:]).compactMap { k, v in Document.Blank.Name(rawValue: k).map { ($0, v) } })
            case "palettes": themes = try read([ColorTheme].self)
            case "picture": picturePresets = try read([PicturePreset].self)
            case "ornaments": ornaments = try read([Ornament].self)
            case "theme": colors = try read([String: Pair].self).compactMapValues { $0.light }
            case "fonts":
                fonts = try read(Fonts.self)
                addMathFamilies()
            default: return false
            }
            return true
        } catch { return false }
    }

    private func addMathFamilies() {
        fonts.mathFamilies += math.families.filter { new in !fonts.mathFamilies.contains { $0.name == new.name } }
        for f in fonts.mathFamilies {
            var math = MathFonts()
            (math.variable, math.upright, math.symbol) = (f.variable, f.upright, f.symbol)
            for part in (f.corrections ?? "").split(separator: " ") { if let c = part.first, let value = Double(part.dropFirst()) { math.corrections[c] = value / 1000 } }
            math.hugsComma = f.hugsComma ?? false
            engine.mathFamilies[f.name] = math
        }
    }

    // MARK: 用户存的东西

    /// 核心不碰磁盘：启动时界面把用户文件夹里的 JSON 交来，名字写成“user/文件夹/名字”；改了什么记在 writes 里，由界面写回去
    private static let userPrefix = "user/"
    private var files: [String: Data] = [:]
    /// text 为 nil 是移到废纸篓
    struct Write: Encodable { var path: String, text: String? }
    var writes: [Write] = []

    /// 文件名里不能有的字符，两个系统都算上，换成全角的
    private static func path(_ folder: String, _ name: String) -> String {
        let swaps: [Character: Character] = ["/": "／", "\\": "＼", ":": "：", "*": "＊", "?": "？", "\"": "＂", "<": "＜", ">": "＞", "|": "｜"]
        return folder + "/" + String(name.map { swaps[$0] ?? $0 })
    }
    func stored<T: Stored>(in folder: String) -> [T] {
        files.keys.filter { $0.hasPrefix(folder + "/") }.sorted().compactMap { path in
            guard var item = try? JSONDecoder().decode(T.self, from: files[path]!) else { return nil }
            item.name = String(path.dropFirst(folder.count + 1))
            return item
        }
    }
    func read<T: Decodable>(_ folder: String, _ name: String, as type: T.Type) -> T? { files[Self.path(folder, name)].flatMap { try? JSONDecoder().decode(type, from: $0) } }
    func store<T: Encodable>(_ folder: String, _ name: String, _ item: T) {
        let encoder = JSONEncoder(), path = Self.path(folder, name)
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(item) else { return }
        files[path] = data
        writes.append(Write(path: path, text: String(decoding: data, as: UTF8.self)))
    }
    func remove(_ folder: String, _ name: String) {
        let path = Self.path(folder, name)
        files[path] = nil
        writes.append(Write(path: path, text: nil))
    }

    /// 内置的默认外观，来自 styles.json 和 page.json
    var builtInTemplate: StyleTemplate { StyleTemplate(name: "默认", page: page ?? PageSetup(), styles: styles) }
    /// 新文档用的样式表：有我的默认就用它，否则用出厂样式（A05 04:10）
    var myStyles: ParagraphStyleTable? { get { read("样式", "我的默认样式", as: ParagraphStyleTable.self) } }
    var startStyles: ParagraphStyleTable { myStyles ?? styles }
    /// 新文档的公式用什么样子
    var myMath: MathLook? { read("样式", "我的公式样式", as: MathLook.self) }
    var startMath: MathLook { myMath ?? math.standard }
}
