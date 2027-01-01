import CoreBase
import EduCore
import EduLayout

final class ColumnArithmeticSheet: Sheet {
    private var value = ColumnArithmetic(expression: "")

    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("竖式生成器", 420, 470)
        form.group("算式") {
            form.text("输入算式", value.expression, prompt: "例如 123+45 或 144/12") { self.value.expression = $0 }
            form.toggle("数字带框", value.isBoxed || value.isBlank, isEnabled: !value.isBlank) { self.value.isBoxed = $0 }
            form.toggle("法式除法", value.isFrench) { self.value.isFrench = $0 }
            form.toggle("小数点加粗", value.hasBoldPoint) { self.value.hasBoldPoint = $0 }
            form.toggle("空白数字框", value.isBlank) { self.value.isBlank = $0 }
        }
        e.formulaPreview(form, of: value.expression, maxWidth: 360) { try value.figure(style: e.formulaStyle) }
    }
}

final class ChemicalStructureSheet: Sheet {
    private var text = ""

    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("化学结构式", 650, 550)
        let chemistry = Settings.shared.chemistry, style = e.formulaStyle
        func figure(_ text: String) throws -> Figure { try ChemicalStructure(expression: text).figure(style: style, bondLength: chemistry?.bondLength) }
        form.group("常用结构", columns: 2, isSide: true) {
            for item in chemistry?.presets ?? [] {
                form.card(item.title, isPicked: item.text == text, sample: (try? figure(item.text)).map { e.formulaSample($0, maxWidth: 85, maxHeight: 45) }) { self.text = item.text }
            }
        }
        form.group("结构式") {
            form.lines(text, prompt: "    H\n    |\nH - C - H\n    |\n    H") { self.text = $0 }
            form.caption("各行按列对齐。- = # 是横着的单、双、三键，| || 是竖着的，/ \\ 是斜的，^ 后面写电荷")
        }
        e.formulaPreview(form, of: text, maxWidth: 320) { try figure(self.text) }
    }
}

private extension Editor {
    var formulaStyle: ParagraphStyle {
        var style = innerParagraph.style
        style.size = look(\.size, \.size) ?? style.size
        style.latinFont = look(\.latinFont, \.latinFont) ?? style.latinFont
        style.color = look(\.color, \.color) ?? style.color
        style.bold = look(\.bold, \.bold) ?? style.bold
        style.italic = look(\.italic, \.italic) ?? style.italic
        return style
    }

    func formulaSample(_ figure: Figure, maxWidth: Double, maxHeight: Double) -> (size: CGSize, draw: (Canvas) -> Void) {
        let scale = min(1.6, maxWidth / figure.width, maxHeight / figure.height), document = document
        return (CGSize(width: figure.width * scale, height: figure.height * scale), { canvas in
            canvas.saveGState()
            canvas.scaleBy(x: scale, y: scale)
            Settings.shared.engine.draw(figure, of: document, in: canvas)
            canvas.restoreGState()
        })
    }

    func formulaPreview(_ form: Form, of text: String, maxWidth: Double, make: () throws -> Figure) {
        var figure: Figure?
        form.group("预览") {
            // 还没输入时不算出错
            if text.trimmed().isEmpty { return form.caption("输入后在这里看样子") }
            do {
                let made = try make()
                figure = made
                form.sample(formulaSample(made, maxWidth: maxWidth, maxHeight: 220))
            } catch {
                form.notice((error as? LocalizedError)?.errorDescription ?? "无法生成图形")
            }
        }
        form.footer([.init("取消") { self.sheet = nil }, .init("插入", isEnabled: figure != nil, isMain: true) {
            guard let figure else { return }
            self.sheet = nil
            self.finishDrawing()
            let name = self.freeFigureName
            self.edit { document, selection in
                document.figures[name] = figure
                return CaretSelection(document.insert([.figure(name)], at: document.clear(selection)))
            }
        }])
    }
}
