import CoreBase
import EduCore
import EduLayout

/// 插入一页：文字页、表格页、图形页（EE 的“插入文档页”）
final class InsertPageSheet: Sheet {
    enum Kind: CaseIterable {
        case text, table, drawing
        var title: String { switch self { case .text: "文字页"; case .table: "表格页"; case .drawing: "图形页" } }
    }
    private var kind: Kind, place = PagePlace.after, startsOn: PageSection.Parity?, rows = 1, columns = 1
    init(_ kind: Kind) { self.kind = kind }

    override func build(_ form: Form, _ e: Editor) {
        (form.title, form.width, form.height) = ("插入一页", 380, 330)
        form.group("页面") {
            form.choice("种类", Kind.allCases.map { ($0, $0.title) }, kind, isInline: true) { self.kind = $0 }
            if kind == .table {
                form.number("行数", Double(rows), step: 1, 1...60) { self.rows = Int($0) }
                form.number("列数", Double(columns), step: 1, 1...20) { self.columns = Int($0) }
            }
            form.caption(kind == .text ? "另起一节，边距和背景接着这一节的。" : kind == .table ? "一张占满版心的表，可以再加行、加列。" : "一张占满版心的画布，插入后直接开始画。")
        }
        form.group("位置") {
            form.choice("放在", PagePlace.allCases.map { ($0, $0.title) }, place, isInline: true) { self.place = $0 }
            form.choice("从哪页开始", [(PageSection.Parity?.none, "下一页"), (.some(.odd), "奇数页"), (.some(.even), "偶数页")], .some(startsOn), isInline: true) { self.startsOn = $0 }
        }
        form.footer([.init("取消") { e.sheet = nil }, .init("插入", isMain: true) {
            e.sheet = nil
            e.insertPage(self.kind, self.place, startsOn: self.startsOn, rows: self.rows, columns: self.columns)
        }])
    }
}

extension Editor {
    func insertPage(_ kind: InsertPageSheet.Kind, _ place: PagePlace, startsOn: PageSection.Parity? = nil, rows: Int = 1, columns: Int = 1) {
        finishDrawing()
        let margins = document.section(at: text.head.paragraph)?.margins, page = document.page
        let edges = margins ?? [page.textLeft, page.top, page.right, page.bottom]
        // 宽、高，磅
        let room = [(page.width - edges[0] - edges[2]) * pointsPerMM, (page.height - edges[1] - edges[3]) * pointsPerMM]
        var style = document.styles.resolve(StyleFeature(kind: .body)), new = Paragraph(kind: .body, content: [], style: style)
        let name = freeFigureName
        switch kind {
        case .text: break
        case .table:
            (style.firstLineIndent, style.leftIndent, style.rightIndent, style.before, style.after, style.lineSpacing) = (0, 0, 0, 0, 0, 1)
            // 外面的空和框线占去一点，留出来才不会排到下一页
            let height = room[1] - Table.defaultMargins[1] - Table.defaultMargins[3] - 2
            new.content = [.table(Table(rows: rows, columns: columns, width: room[0], height: height / Double(rows), style: style))]
            new.style = style
        case .drawing:
            // 浮在一个空段上面，正好盖住版心
            style.firstLineIndent = 0
            (new.style, new.content) = (style, [.figure(name)])
        }
        edit { document, selection in
            if kind == .drawing {
                var figure = Figure(width: room[0], height: room[1])
                (figure.offset, figure.side, figure.isInFront) = ([0, 0], .left, true)
                document.figures[name] = figure
            }
            let at = document.insertPage([new], place, at: selection.head, startsOn: startsOn, isSingle: kind != .text)
            // 光标进到表格的第一格
            return CaretSelection(Caret(paragraph: at, path: kind == .table ? [CaretStep(offset: 0, slot: 0)] : [], offset: 0))
        }
        if kind == .drawing { session.board = Board(name: name, origin: (name, 0), hasChanged: true) }
    }
}
