import CoreBase
import EduCore
import EduLayout

/// play.json 里核心要用的部分：出厂的默认动画、效果和切换的名字
struct PlaySettings: Decodable {
    struct Turn: Decodable { var id: String, title: String }
    struct Speed: Decodable { var title: String, seconds: Double }
    var rules: [PlayRule] = [], effects: [PlayEffect] = [], turns: [Turn] = [], speeds: [Speed] = []
    func effect(_ id: String) -> PlayEffect? { effects.first { $0.id == id } }
    func text(_ m: Motion) -> String {
        let e = effect(m.effect), side = e?.options.flatMap { $0.indices.contains(m.option) ? $0[m.option] : nil }
        return (e?.title ?? m.effect) + (side.map { "（\($0)）" } ?? "") + "，" + m.trigger.title
    }
}

extension Motion.Trigger {
    var title: String { switch self { case .with: "和前一个同时"; case .after: "前一个放完后"; case .click: "单击时"; case .hit: "点中它时" } }
}

extension Form {
    /// 一种动画的各项
    func motion(_ rule: PlayRule, _ change: @escaping (_ key: String?, (inout PlayRule) -> Void) -> Void) {
        let play = Settings.shared.play, now = rule.motion
        choice("效果", play.effects.map { ($0.id, $0.title) }, now.effect, detail: now.effect) { new in change(nil) { $0.motion.effect = new; $0.motion.option = 0 } }
        if let options = play.effect(now.effect)?.options { choice("方向", Array(options.enumerated()).map { ($0.offset, $0.element) }, now.option) { new in change(nil) { $0.motion.option = new } } }
        choice("什么时候", Motion.Trigger.allCases.map { ($0, $0.title) }, now.trigger) { new in change(nil) { $0.motion.trigger = new } }
        number("用时", now.length, unit: "秒", step: 0.1, 0.1...20) { new in change("用时") { $0.motion.length = new } }
        number("先等", now.delay, unit: "秒", step: 0.1, 0...60) { new in change("先等") { $0.motion.delay = new } }
        toggle("慢慢起步", now.easesIn == true) { on in change(nil) { $0.motion.easesIn = on ? true : nil } }
        toggle("慢慢停下", now.easesOut == true) { on in change(nil) { $0.motion.easesOut = on ? true : nil } }
        if rule.piece == nil || rule.piece == .table { toggle("一行一行出现", rule.byLine == true) { on in change(nil) { $0.byLine = on ? true : nil } } }
    }
}

/// 默认动画：哪种内容播放时怎么出现。改了马上生效，整份文档一起用
final class PlaySheet: Sheet {
    private var picked = 0

    override func build(_ form: Form, _ e: Editor) {
        let play = Settings.shared.play, now = e.document.playback ?? Playback()
        (form.title, form.width, form.height) = ("默认动画", 640, 560)
        picked = min(picked, max(now.rules.count - 1, 0))
        func change(_ key: String? = nil, _ body: @escaping (inout Playback) -> Void) {
            e.change(merging: key.map { "默认动画.\($0)" }) { document, _ in
                var new = document.playback ?? Playback()
                body(&new)
                document.playback = new == Playback() ? nil : new
            }
        }
        form.group("哪些内容", isSide: true) {
            form.toggle("播放时用动画", now.isOn, help: "关掉后每页的内容一开始就都在") { on in change { $0.isOn = on } }
            for (n, rule) in now.rules.enumerated() {
                form.card(rule.title, detail: play.text(rule.motion), isPicked: n == picked, isChecked: rule.isOn, check: { on in self.picked = n; change { $0.rules[n].isOn = on } }) { self.picked = n }
            }
        }
        if now.rules.indices.contains(picked) {
            let n = picked, rule = now.rules[n]
            form.group("怎么出现") { form.motion(rule) { key, body in var new = rule; body(&new); change(key) { $0.rules[n] = new } } }
            if let kind = rule.kind {
                form.group("用在哪些段落") {
                    // 同一种里可以再按题的类别、级别分开设
                    if kind.isQuestionPart { form.choice("哪类题", [(nil, "都用")] + QuestionClass.allCases.map { (Optional($0), $0.title) }, .some(rule.category)) { new in change { $0.rules[n].category = new } } }
                    form.choice("级别", [(nil, "都用")] + Paragraph.levelRange.map { (Optional($0), "\($0) 级") }, .some(rule.level)) { new in change { $0.rules[n].level = new } }
                    form.toggle("连着的同类段落一起出现", rule.joins == true) { on in change { $0.rules[n].joins = on ? true : nil } }
                }
            }
            form.group("这一条") {
                form.buttons([
                    .init("再加一条同样的") { change { $0.rules.insert(rule, at: n + 1) }; self.picked = n + 1 },
                    .init("删除") { change { $0.rules.remove(at: n) } },
                ])
            }
        }
        form.group("加一种") {
            let kinds = ParagraphKind.allCases.filter { kind in kind != .contents && !now.rules.contains { $0.kind == kind } }
            form.choice("段落", kinds.map { ($0, $0.title) }, nil, detail: "选一种") { kind in change { $0.rules.append(PlayRule(kind: kind, motion: Motion("fly", option: 1))) }; self.picked = now.rules.count }
        }
        form.footer([
            .init("恢复出厂", isEnabled: e.document.playback != nil) { e.change { document, _ in document.playback = nil }; self.picked = 0 },
            .init("切换效果…") { e.sheet = TurnSheet() }, .init("完成", isMain: true) { e.sheet = nil },
        ])
    }
}

/// 选中的几段自己的动画
final class ParagraphPlaySheet: Sheet {
    override func build(_ form: Form, _ e: Editor) {
        let p = e.paragraph, count = e.selection.count
        (form.title, form.width, form.height) = ("本段动画", 400, 460)
        // 没单独设过的，从默认的那一条改起
        let plain = PlayRule(motion: ((e.document.playback ?? Playback()).rules.first { $0.kind == p.kind })?.motion ?? Motion("fly", option: 1))
        func set(_ key: String?, _ new: PlayRule?) {
            let selected = e.text
            e.change(merging: key.map { "本段动画.\($0)" }) { document, _ in document.updateParagraphs(in: selected) { $0.play = new } }
        }
        enum Use { case standard, own, none }
        form.group(count > 1 ? "选中的 \(count) 段" : "光标所在的一段") {
            form.choice("动画", [(Use.standard, "按默认动画"), (.own, "单独设"), (.none, "不要动画")], p.play.map { $0.isOn ? .own : .none } ?? .standard, isInline: true) { use in
                var new = p.play ?? plain
                new.isOn = use == .own
                set(nil, use == .standard ? nil : new)
            }
        }
        if let own = p.play, own.isOn { form.group("怎么出现") { form.motion(own) { key, body in var new = own; body(&new); set(key, new) } } }
        form.footer([.init("默认动画…") { e.sheet = PlaySheet() }, .init("完成", isMain: true) { e.sheet = nil }])
    }
}

/// 播放时换页的效果：整份文档一个，每一节可以另设
final class TurnSheet: Sheet {
    private var onlySection = false

    override func build(_ form: Form, _ e: Editor) {
        let play = Settings.shared.play, at = e.selection.lowerBound, own = e.document.section(at: at)?.turn, sections = e.document.sectionStarts.count
        (form.title, form.width, form.height) = ("切换效果", 420, 520)
        if own != nil { onlySection = true }
        let now = (onlySection ? own : nil) ?? e.document.playback?.turn ?? PageTurn()
        func change(_ key: String? = nil, _ body: @escaping (inout PageTurn) -> Void) {
            let onlySection = onlySection
            e.change(merging: key.map { "切换效果.\($0)" }) { document, _ in
                var new = now
                body(&new)
                if onlySection { document.changeSection(at: at) { $0.turn = new } } else {
                    var playback = document.playback ?? Playback()
                    playback.turn = new == PageTurn() ? nil : new
                    document.playback = playback == Playback() ? nil : playback
                }
            }
        }
        if sections > 1 {
            form.group("用在哪") {
                form.choice("", [(false, "整份文档"), (true, "光标所在的一节")], onlySection, isInline: true) { only in
                    self.onlySection = only
                    if !only, own != nil { e.change { document, _ in document.changeSection(at: at) { $0.turn = nil } } }
                }
            }
        }
        form.group("换到一页时") {
            form.choice("效果", play.turns.map { ($0.id, $0.title) }, now.effect) { new in change { $0.effect = new } }
            if !now.effect.isEmpty {
                form.choice("快慢", play.speeds.map { ($0.seconds, $0.title) }, now.length, isInline: true) { new in change { $0.length = new } }
                form.number("用时", now.length, unit: "秒", step: 0.25, 0.1...10) { new in change("用时") { $0.length = new } }
            }
        }
        form.group("自动翻页") {
            form.toggle("放完自动翻到下一页", now.wait != nil, help: "单击照样可以提前翻页") { on in change { $0.wait = on ? 1 : nil } }
            if let wait = now.wait { form.number("等", wait, unit: "秒", step: 0.5, 0...600) { new in change("等") { $0.wait = new } } }
        }
        form.footer([.init("默认动画…") { e.sheet = PlaySheet() }, .init("完成", isMain: true) { e.sheet = nil }])
    }
}

/// 播放窗口要的一页
private struct PlayPage: Encodable {
    struct Step: Encodable { var box: [Double], hits: [[Double]], effect: String, option: Int, trigger: Motion.Trigger, delay: Double, length: Double, easesIn: Bool, easesOut: Bool, parent: Int }
    struct Media: Encodable { var box: [Double], file: String, isVideo: Bool, startsItself: Bool, loops: Bool, step: Int }
    /// bottom 是内容到哪里为止
    var size: [Double], bottom: Double, turn: PageTurn, steps: [Step], media: [Media]
}

extension Editor {
    /// 播放时一页怎么分步。答案显示到什么程度跟着文档的版本，和打印的一样
    func playPlan(_ page: Int) -> PlayPlan? {
        let layout = outputLayout
        guard layout.pages.indices.contains(page) else { return nil }
        return PlayPlan(page: layout.pages[page], document: layout.document, playback: document.playback ?? Playback())
    }

    func playPage(_ page: Int) -> Data? {
        guard let plan = playPlan(page) else { return nil }
        let layout = outputLayout
        func box(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map { Double($0) } }
        let turn = layout.pages[page].lines.first.flatMap { document.section(at: $0.paragraph)?.turn } ?? document.playback?.turn ?? PageTurn()
        return json(PlayPage(size: [layout.pageSize.width, layout.pageSize.height].map { Double($0) }, bottom: Double(layout.pages[page].contentBottom), turn: turn, steps: plan.steps.map {
            PlayPage.Step(box: box($0.frame), hits: $0.hits.map(box), effect: $0.motion.effect, option: $0.motion.option, trigger: $0.motion.trigger, delay: $0.motion.delay, length: $0.motion.length,
                          easesIn: $0.motion.easesIn == true, easesOut: $0.motion.easesOut == true, parent: $0.parent)
        }, media: plan.figureSteps(layout.pages[page]).compactMap { place in
            (layout.document.figures[place.name]?.media).map { PlayPage.Media(box: box(place.frame), file: $0.file, isVideo: $0.isVideo, startsItself: $0.startsItself == true, loops: $0.loops == true, step: place.step) }
        }))
    }

    func drawPlay(page: Int, step: Int) -> [DrawCommand] {
        guard let plan = playPlan(page) else { return [] }
        let canvas = Canvas(), layout = outputLayout
        Renderer(options: .output).draw(step: step, of: plan, page: layout.pages[page], in: canvas)
        return canvas.finish()
    }
}

// MARK: 音视频

extension Editor {
    /// 界面选好的文件：{"file":路径,"isVideo":…,"cover":PNG 的 base64,"width":像素,"height":像素}
    func insertMedia(_ value: String) -> Bool {
        struct Given: Decodable { var file: String, isVideo: Bool, cover: String?, width: Double?, height: Double? }
        guard let new = try? JSONDecoder().decode(Given.self, from: Data(value.utf8)), !new.file.isEmpty else { return false }
        guard !isDrawing else { say("音视频要放在正文里，先点一下画布外面"); return false }
        let name = freeFigureName, key = name.swapping("图", for: "图片-"), cover = new.cover.flatMap { Data(base64Encoded: $0) }
        var figure = Figure(width: 32, height: 32)
        if new.isVideo {
            // 大小按每英寸 96 点算，最宽占满一栏、最高占半页；取不到封面时画一个带三角的框
            var size = [new.width ?? 640, new.height ?? 360].map { max($0, 16) * 0.75 }
            let scale = min(1, columnRoom / size[0], Double(layout.content.height) * 0.5 / size[1])
            size = size.map { $0 * scale }
            figure = Figure(width: size[0], height: size[1])
            if cover != nil { figure.pictures = [Figure.Picture(name: key, frame: [0, 0] + size)] } else { figure.shapes = [.init(kind: .rect, points: [[0, 0], size], width: 0, fill: "#30343C")] }
            // 印出来也看得出是视频
            let r = min(size[0], size[1]) * 0.12, c = [size[0] / 2, size[1] / 2]
            figure.shapes += [.init(kind: .polygon, points: [[c[0] - r * 0.7, c[1] - r], [c[0] + r, c[1]], [c[0] - r * 0.7, c[1] + r]], width: 1, color: "#30343C", fill: "#FFFFFF")]
        } else {
            let ink = Settings.shared.hex("accent")
            figure.shapes = [.init(kind: .polygon, points: [[5, 12], [11, 12], [18, 5.5], [18, 26.5], [11, 20], [5, 20]], width: 0, fill: ink),
                             .init(kind: .path, path: "M 21.5 11.5 C 24 14 24 18 21.5 20.5", width: 1.6, color: ink), .init(kind: .path, path: "M 24.5 8 C 29 12.5 29 19.5 24.5 24", width: 1.6, color: ink)]
        }
        figure.media = .init(file: new.file, isVideo: new.isVideo)
        edit { document, selection in
            if let cover, new.isVideo { document.pictures[key] = cover }
            document.figures[name] = figure
            return CaretSelection(document.insert([.figure(name)], at: document.clear(selection)))
        }
        say("用旁边的“播放设置”改怎么放。文件没有放进文档，换电脑时要一起带走")
        return true
    }

    /// 选中的、或者光标旁边的音视频
    var mediaFigure: String? {
        let i = selection.lowerBound
        if let name = activePlace?.name, document.figures[name]?.media != nil { return name }
        guard document.paragraphs.indices.contains(i) else { return nil }
        return document.paragraphs[i].figureNames.sorted().first { document.figures[$0]?.media != nil }
    }
}

final class MediaSheet: Sheet {
    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("音视频", 420, 360)
        guard let name = e.mediaFigure, let media = e.document.figures[name]?.media else { return form.footer([.init("完成", isMain: true) { e.sheet = nil }]) }
        func change(_ body: @escaping (inout Figure.Media) -> Void) {
            // 从 .wsd 打开的图、几处共用的图不能原地改，换个名字再改
            let isOwn = e.document.ownsFigure(name), new = isOwn ? name : e.freeFigureName, index = e.document.paragraph(holding: name)
            e.change { document, _ in
                guard var figure = document.figures[name], figure.media != nil, let index else { return }
                body(&figure.media!)
                if !isOwn { document.renameFigure(name, at: index, to: new) }
                document.figures[new] = figure
            }
        }
        form.group("文件") {
            form.label(media.file)
            form.caption("文档里只记文件在哪里。播放时先按这个位置找，找不到再到文档所在的文件夹里找同名的。")
        }
        form.group("播放") {
            form.toggle("翻到这一页自己开始", media.startsItself == true) { on in change { $0.startsItself = on ? true : nil } }
            form.toggle("放完从头再放", media.loops == true) { on in change { $0.loops = on ? true : nil } }
        }
        form.footer([.init("完成", isMain: true) { e.sheet = nil }])
    }
}
