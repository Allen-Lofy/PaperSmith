import CoreBase
import EduCore
import EduLayout

/// 页面背景：底色、图片、边框、水印。改了马上看到，整份文档一起用
final class BackdropSheet: Sheet {
    override func build(_ form: Form, _ e: Editor) {
        let now = e.document.page.backdrop ?? PageBackdrop()
        (form.title, form.width, form.height) = ("页面背景", 400, 560)
        func change(_ key: String? = nil, _ body: @escaping (inout PageBackdrop) -> Void) {
            e.change(merging: key.map { "页面背景.\($0)" }) { document, _ in
                var new = document.page.backdrop ?? PageBackdrop()
                body(&new)
                document.page.backdrop = new.isEmpty ? nil : new
            }
        }
        form.group("底色") { form.color("颜色", now.color, clearTitle: "不要底色") { new in change("底色") { $0.color = new } } }
        form.group("水印") {
            form.toggle("写水印", now.mark != nil) { on in change { $0.mark = on ? .init() : nil } }
            if let mark = now.mark {
                form.text("文字", mark.text) { new in change("文字") { $0.mark?.text = new } }
                form.number("字号", mark.size, unit: "磅", step: 6, 8...300) { new in change("字号") { $0.mark?.size = new } }
                form.color("颜色", mark.color) { new in change("水印色") { $0.mark?.color = new ?? PageBackdrop.Mark().color } }
                form.choice("方向", [(45.0, "斜向上"), (0, "水平"), (-45, "斜向下"), (90, "竖直")], mark.angle) { new in change { $0.mark?.angle = new } }
                form.choice("排法", [(false, "正中一个"), (true, "铺满整页")], mark.isTiled, isInline: true) { new in
                    // 字号没改过的跟着换成合适的
                    change { $0.mark?.isTiled = new; if $0.mark?.size == PageBackdrop.Mark.size(isTiled: !new) { $0.mark?.size = PageBackdrop.Mark.size(isTiled: new) } }
                }
            }
        }
        form.group("图片") {
            form.systemButtons([form.system(now.photo == nil ? "选择图片…" : "换一张…", command: "open:png *.jpg *.jpeg *.bmp *.gif:图片") { e.setBackdropPhoto($0) }])
            if let photo = now.photo {
                form.choice("大小", PageBackdrop.Photo.Fit.allCases.map { ($0, $0.title) }, photo.fit) { new in change { $0.photo?.fit = new } }
                form.number("浓淡", (photo.strength * 100).rounded(), unit: "%", step: 10, 5...100) { new in change("浓淡") { $0.photo?.strength = new / 100 } }
                form.buttons([.init("去掉图片") { change { $0.photo = nil } }])
            }
        }
        form.group("边框") {
            form.toggle("画边框", now.edge != nil) { on in change { $0.edge = on ? .init() : nil } }
            if let edge = now.edge {
                form.choice("线型", PageBackdrop.Edge.Kind.allCases.map { ($0, $0.title) }, edge.kind, isInline: true) { new in change { $0.edge?.kind = new } }
                form.number("粗细", edge.width, unit: "磅", step: 0.25, 0.25...12) { new in change("粗细") { $0.edge?.width = new } }
                form.color("颜色", edge.color) { new in change("边框色") { $0.edge?.color = new ?? PageBackdrop.Edge().color } }
                form.number("离纸边", edge.inset, unit: "毫米", step: 1, 0...60) { new in change("离纸边") { $0.edge?.inset = new } }
            }
        }
        if !now.isEmpty { form.group("用在哪") { form.toggle("首页不要", now.hidesFirst) { new in change { $0.hidesFirst = new } } } }
        form.footer([.init("全部去掉", isEnabled: !now.isEmpty) { change { $0 = PageBackdrop() } }, .init("完成", isMain: true) { e.sheet = nil }])
    }
}

extension Editor {
    /// 界面交来的图片文件，Base64
    func setBackdropPhoto(_ base64: String) {
        guard let data = Data(base64Encoded: base64), let pixels = Host.services.pixels(of: data), pixels.width > 0, pixels.height > 0 else { return say("读不出这张图片") }
        // 按每英寸 150 点算原来的大小，和常见的截图差不多
        let size = [Double(pixels.width), Double(pixels.height)].map { $0 * 72 / 150 }
        change { document, _ in
            var n = 1
            while document.pictures["背景图片-\(n)"] != nil { n += 1 }
            document.pictures["背景图片-\(n)"] = data
            var new = document.page.backdrop ?? PageBackdrop(), photo = PageBackdrop.Photo(name: "背景图片-\(n)", size: size)
            if let old = new.photo { (photo.fit, photo.strength) = (old.fit, old.strength) }
            new.photo = photo
            document.page.backdrop = new
        }
    }
}

/// 母版页：每页后面垫着的图形。EE 里是单独打开母版来画；这里在正文里画好再放进去，要改时取回正文
final class MasterSheet: Sheet {
    private var part = Document.Backing.every

    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("母版页", 420, 540)
        let at = e.document.sectionStart(at: e.selection.lowerBound), count = e.document.sectionStarts.count
        let section = e.document.section(at: at) ?? PageSection()
        if e.isDrawing, let place = e.activePlace, let figure = e.activeFigure {
            form.group("放进去") {
                form.caption("把正在编辑的画布放到每页后面，位置和现在一样，正文里的那一份拿走。")
                form.buttons([.init("放进「\(part.title)」") { e.moveToMaster(figure, place, self.part) }])
            }
        } else {
            form.group("放进去") { form.caption("先在正文里画好图形或插入图片，单击选中它，再打开这个窗口，就能放到每页后面。") }
        }
        form.group("现在有什么") {
            let parts = [Document.Backing.every] + (section.first != nil ? [.first] : []) + (section.even != nil ? [.even] : [])
            if !parts.contains(part) { part = .every }
            if parts.count > 1 { form.choice("看哪些页", parts.map { ($0, $0.title) }, part, isInline: true) { self.part = $0 } }
            let names = e.document.backing(part, at: at) ?? []
            if names.isEmpty { form.caption(part == .every ? "还没有。底色、水印、边框在「页面背景」里设。" : "这些页后面什么都没有。") }
            for (n, name) in names.enumerated() {
                guard let figure = e.document.figures[name] else { continue }
                form.card("第 \(n + 1) 个", sample: e.masterSample(figure), buttons: [
                    .init("取回正文") { e.takeFromMaster(self.part, n) },
                    .init("去掉") { e.change { document, range in document.removeBacking(self.part, n, at: range.lowerBound) } },
                ])
            }
        }
        form.group("首页") {
            form.toggle("首页单独一份", section.first != nil) { on in
                e.change { document, range in document.separateFirst(on, at: range.lowerBound) }
                self.part = on ? .first : .every
            }
            if count > 1 { form.caption("文档分了 \(count) 节。这里改光标所在的这一节，背景相同的几节跟着一起改。") }
        }
        form.footer([.init("页面背景…") { e.sheet = BackdropSheet() }, .init("完成", isMain: true) { e.sheet = nil }])
    }
}

/// 主题颜色：换一套配色，或者单换一种颜色
final class ThemeSheet: Sheet {
    private var parts = Recoloring.all

    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("主题颜色", 420, 560)
        let used = e.document.usedColors(parts), themes = Settings.shared.themes
        form.group("换哪些地方") {
            for (part, title) in [(Recoloring.titles, "标题、编号、装饰、底色和边框"), (.tables, "表格的底纹和线"), (.text, "正文里的彩色字"), (.figures, "图形和页面背景")] {
                form.toggle(title, parts.contains(part)) { on in if on { self.parts.insert(part) } else { self.parts.remove(part) } }
            }
        }
        form.group("换一套") {
            for theme in themes {
                // 用到的主要颜色都在这一套里
                let isPicked = used.first.map { theme.colors.contains($0.hex) } ?? false
                form.card(theme.name, isPicked: isPicked, sample: Self.swatches(theme.colors)) {
                    let parts = self.parts
                    e.change { document, _ in document.apply(theme, among: themes, parts) }
                }
            }
        }
        if !used.isEmpty {
            form.group("现在用到的颜色") {
                // 取色时颜色一直在变，记住开始时的位置
                for (n, item) in used.prefix(8).enumerated() {
                    form.color("\(item.count) 处", item.hex) { new in
                        guard let new else { return }
                        let now = e.document.usedColors(self.parts)
                        guard now.indices.contains(n) else { return }
                        let old = now[n].hex, parts = self.parts
                        e.change(merging: "主题颜色.\(n)") { document, _ in document.recolor(parts) { $0 == old ? new : $0 } }
                    }
                }
            }
        }
        form.footer([.init("完成", isMain: true) { e.sheet = nil }])
    }

    private static func swatches(_ colors: [String]) -> (size: CGSize, draw: (Canvas) -> Void) {
        (CGSize(width: Double(colors.count) * 26, height: 16), { canvas in
            for (n, hex) in colors.enumerated() {
                canvas.setFillColor(Color(hex: hex))
                canvas.fill(CGRect(x: Double(n) * 26, y: 0, width: 24, height: 16))
            }
        })
    }
}

extension Editor {
    /// 母版里一幅图的样子，连同一页纸的轮廓
    func masterSample(_ figure: Figure) -> (size: CGSize, draw: (Canvas) -> Void) {
        let page = document.page, k = 96 / (page.height * pointsPerMM), size = CGSize(width: page.width * pointsPerMM * k, height: 96)
        let left = page.textLeft * pointsPerMM, top = page.top * pointsPerMM, document = document
        return (size, { canvas in
            canvas.saveGState()
            canvas.clip(to: CGRect(origin: .zero, size: size))
            canvas.setFillColor(Color(hex: "#FFFFFF")); canvas.fill(CGRect(origin: .zero, size: size))
            canvas.scaleBy(x: k, y: k)
            canvas.translateBy(x: left, y: top)
            Settings.shared.engine.draw(figure, of: document, in: canvas)
            canvas.restoreGState()
            canvas.setStrokeColor(Color(hex: "#B8BCC4")); canvas.setLineWidth(0.6)
            canvas.addRect(CGRect(x: 0.3, y: 0.3, width: size.width - 0.6, height: size.height - 0.6)); canvas.strokePath()
        })
    }

    /// 正在编辑的画布从正文挪到背景里，在页面上的位置不变
    func moveToMaster(_ figure: Figure, _ place: FigurePlace, _ part: Document.Backing) {
        guard layout.pages.indices.contains(place.page) else { return }
        let body = layout.pages[place.page].content, dx = Double(place.frame.minX - body.minX), dy = Double(place.frame.minY - body.minY)
        var moved = figure
        moved.elements = figure.elements.map { var e = $0; e.apply(.move(dx, dy)); return e }
        (moved.width, moved.height) = (Double(body.width), Double(body.height))
        (moved.offset, moved.side, moved.wraps, moved.beside, moved.isInFront, moved.grid) = (nil, nil, nil, nil, nil, nil)
        let line = document.paragraph(holding: place.name) ?? selection.lowerBound
        finishDrawing()
        edit { document, _ in
            document.addBacking(moved, part, at: line)
            document.removeFigure(place.name)
            return CaretSelection(Caret(paragraph: min(line, document.paragraphs.count - 1)))
        }
        say("已放到「\(part.title)」的后面")
    }

    /// 背景里的一幅图放回正文，浮在光标所在的那一页上
    func takeFromMaster(_ part: Document.Backing, _ item: Int) {
        let line = selection.lowerBound
        guard let name = document.backing(part, at: line)?[item], var figure = document.figures[name] else { return }
        let page = layout.pages.firstIndex { $0.lines.contains { $0.paragraph == line } } ?? 0
        guard layout.pages.indices.contains(page), let box = Figure.bounds(of: figure.elements) else { return say("这幅图是空的") }
        let body = layout.pages[page].content
        figure.elements = figure.elements.map { var e = $0; e.apply(.move(-box[0], -box[1])); return e }
        (figure.width, figure.height) = (max(box[2] - box[0], 1), max(box[3] - box[1], 1))
        let goal = CGRect(x: Double(body.minX) + box[0], y: Double(body.minY) + box[1], width: figure.width, height: figure.height)
        sheet = nil
        place(figure, in: goal, page: page) { $0.removeBacking(part, item, at: line) }
    }
}
