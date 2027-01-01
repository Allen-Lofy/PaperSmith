import CoreBase
import EduCore
import EduLayout

/// 调整图片：裁剪、亮度、对比度、饱和度、色调、透明度、重新着色与预设。改了马上生效，同一项连续改算一次撤销
final class PictureSheet: Sheet {
    private var figure: String
    private let index: Int
    /// 缓存转好的原图 PNG，调参数时不再重复转换
    private var cached: (name: String, png: Data)?

    init(figure: String, index: Int, original: String? = nil, png: Data? = nil) {
        (self.figure, self.index) = (figure, index)
        if let original, let png { cached = (original, png) }
    }

    private func originalPNG(named name: String, in e: Editor) -> Data? {
        if let cached, cached.name == name { return cached.png }
        guard let raw = e.document.pictures[name], !Metafile.recognizes(raw), let png = Host.services.png(raw, crop: nil) else { return nil }
        cached = (name, png)
        return png
    }

    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("调整图片", 400, 660)
        if e.figure(named: figure) == nil, let current = e.targetPicture { figure = current.figure }
        guard let fig = e.figure(named: figure), let pics = fig.pictures, pics.indices.contains(index) else {
            form.group("图片") { form.caption("找不到要调整的图片。") }
            form.footer([.init("完成", isMain: true) { e.sheet = nil }])
            return
        }
        let pic = pics[index]
        let origName = pic.original ?? pic.name
        let now = pic.look ?? PictureLook()

        func apply(_ new: PictureLook, merging key: String?) {
            guard let png = self.originalPNG(named: origName, in: e) else { return }
            let oldFigure = self.figure, idx = self.index
            let needsCopy = !e.document.ownsFigure(oldFigure) && (e.document.figures[oldFigure] == nil || e.document.uses(of: oldFigure) > 0)
            let targetName = needsCopy ? e.freeFigureName : oldFigure
            let boardIndex = e.session.board?.name == oldFigure ? e.session.board!.index : 0
            if needsCopy {
                self.figure = targetName
                if e.session.board?.name == oldFigure { (e.session.board!.name, e.session.board!.index) = (targetName, 0) }
            }
            if e.session.board?.name == targetName { e.session.board!.hasChanged = true }
            e.change(merging: key) { document, _ in
                if needsCopy, let copied = document.figures[oldFigure] ?? Settings.shared.engine.figures[oldFigure] {
                    document.figures[targetName] = copied
                    document.renameFigure(oldFigure, at: boardIndex, to: targetName)
                }
                _ = document.setLook(new, picture: idx, of: targetName, original: png)
            }
        }
        func update(_ key: String, _ change: (inout PictureLook) -> Void) {
            var next = now
            change(&next)
            apply(next, merging: "调整图片.\(key)")
        }

        let crop = now.cropEdges
        // 窗口会挡住页面上的图，这里画出调整后的样子；外面的线是没裁时的大小
        let frame = pic.frame, whole = CGSize(width: frame[2] / max(1 - crop[0] - crop[2], 0.01), height: frame[3] / max(1 - crop[1] - crop[3], 0.01))
        if whole.width > 0, whole.height > 0 {
            let scale = min(370 / whole.width, 130 / whole.height), size = CGSize(width: whole.width * scale, height: whole.height * scale)
            var shown = pic
            (shown.frame, shown.transform, shown.layer) = ([crop[0] * size.width, crop[1] * size.height, frame[2] * scale, frame[3] * scale], nil, nil)
            var sample = Figure(width: size.width, height: size.height)
            sample.pictures = [shown]
            let document = e.document
            form.group("") {
                form.sample((size, { canvas in
                    Settings.shared.engine.draw(sample, of: document, in: canvas)
                    canvas.setStrokeColor(Settings.shared.color("mark"))
                    canvas.setLineWidth(0.5)
                    canvas.stroke(CGRect(x: 0.25, y: 0.25, width: size.width - 0.5, height: size.height - 0.5))
                }))
            }
        }
        form.group("裁剪") {
            let sides = ["左", "上", "右", "下"]
            for i in 0..<4 {
                let opp = (i + 2) % 4
                let upper = max(0, ((0.95 - crop[opp]) * 10000).rounded() / 100)
                form.number(sides[i], crop[i] * 100, unit: "%", step: 1, 0...upper) { new in
                    update("裁剪.\(i)") { look in
                        var c = look.cropEdges
                        let clamped = min(max(new / 100, 0), max(0, 0.95 - c[opp]))
                        c[i] = (clamped * 10000).rounded() / 10000
                        look.crop = c == [0, 0, 0, 0] ? nil : c
                    }
                }
            }
        }

        form.group("颜色") {
            form.number("亮度", now.brightness, step: 5, -100...100) { new in update("亮度") { $0.brightness = new } }
            form.number("对比度", now.contrast, step: 5, -100...100) { new in update("对比度") { $0.contrast = new } }
            form.number("饱和度", now.saturation, step: 5, -100...100) { new in update("饱和度") { $0.saturation = new } }
            form.number("色调", now.hue, unit: "°", step: 10, -180...180) { new in update("色调") { $0.hue = new } }
            form.number("透明度", now.transparency, unit: "%", step: 5, 0...100) { new in update("透明度") { $0.transparency = new } }
            form.color("重新着色", now.tint, clearTitle: "不着色") { new in update("着色") { $0.tint = new } }
        }

        let presets = Settings.shared.picturePresets
        if !presets.isEmpty {
            var colorOnly = now
            colorOnly.crop = nil
            form.group("预设", columns: 2) {
                for preset in presets {
                    form.card(preset.name, detail: preset.detail, dot: preset.look.tint, isPicked: colorOnly == preset.look) {
                        var next = preset.look
                        next.crop = now.crop
                        apply(next, merging: nil)
                    }
                }
            }
        }

        form.footer([
            .init("恢复原图", isEnabled: !now.isEmpty) { apply(PictureLook(), merging: nil) },
            .init("完成", isMain: true) { e.sheet = nil },
        ])
    }
}

extension Editor {
    struct PictureTarget {
        var figure: String
        var index: Int
        var picture: Figure.Picture
        var originalName: String { picture.original ?? picture.name }
    }

    /// 正在编辑的画布里选中的图片；没有选中、但画布或光标处的图里只有一张图片时就是它
    var targetPicture: PictureTarget? {
        if let board = session.board, let fig = activeFigure {
            if !board.selection.isEmpty {
                let picked = board.selection.sorted().compactMap { Self.pictureIndex(of: $0, in: fig) }
                guard picked.count == 1, let pics = fig.pictures, pics.indices.contains(picked[0]) else { return nil }
                let pic = pics[picked[0]]
                guard document.pictures[pic.original ?? pic.name] != nil else { return nil }
                return PictureTarget(figure: board.name, index: picked[0], picture: pic)
            }
            return singlePicture(in: board.name)
        }
        let head = text.head, list = document.list(at: head)
        if case .figure(let name)? = list.unit(at: head.offset), let found = singlePicture(in: name) { return found }
        if head.offset > 0, case .figure(let name)? = list.unit(at: head.offset - 1), let found = singlePicture(in: name) { return found }
        if !text.isEmpty {
            let figs = document.content(in: text.range).compactMap { if case .figure(let name) = $0 { name } else { nil } }
            if figs.count == 1, let found = singlePicture(in: figs[0]) { return found }
        }
        if let name = innerParagraph.figure, let found = singlePicture(in: name) { return found }
        let floating = innerParagraph.content.compactMap { inline -> String? in
            guard case .figure(let name) = inline, figure(named: name)?.offset != nil else { return nil }
            return name
        }
        if floating.count == 1, let found = singlePicture(in: floating[0]) { return found }
        return nil
    }

    private func singlePicture(in name: String) -> PictureTarget? {
        guard let fig = figure(named: name), let pics = fig.pictures, pics.count == 1 else { return nil }
        let pic = pics[0]
        guard document.pictures[pic.original ?? pic.name] != nil else { return nil }
        return PictureTarget(figure: name, index: 0, picture: pic)
    }

    /// 把 Figure.elements 里的序号换算成 Figure.pictures 里的序号
    private static func pictureIndex(of elementIndex: Int, in figure: Figure) -> Int? {
        var elem = 0
        for n in 0...figure.shapes.count {
            for (pi, p) in (figure.pictures ?? []).enumerated() where min(p.layer ?? 0, figure.shapes.count) == n {
                if elem == elementIndex { return pi }
                elem += 1
            }
            for t in figure.texts ?? [] where min(t.layer ?? figure.shapes.count, figure.shapes.count) == n {
                elem += 1
            }
            if n < figure.shapes.count { elem += 1 }
        }
        return nil
    }

    func openPictureSheet() {
        guard let target = targetPicture, let data = document.pictures[target.originalName] else { return }
        if Metafile.recognizes(data) { return say("矢量图不能调整") }
        guard let png = Host.services.png(data, crop: nil) else { return say("读不出这张图片") }
        sheet = PictureSheet(figure: target.figure, index: target.index, original: target.originalName, png: png)
    }
}
