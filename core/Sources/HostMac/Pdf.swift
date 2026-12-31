import CoreBase
import CoreGraphics
import EduLayout

public extension Renderer {
    /// 直接画进系统的画布，导出 PDF 比对用。画布须为 y 向下
    func draw(page: Int, of layout: DocumentLayout, in context: CGContext) {
        let canvas = Canvas()
        draw(page: page, of: layout, in: canvas)
        MacHost.shared.draw(canvas.finish(), in: context)
    }
}
