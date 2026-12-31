import CoreBase
import EduCore

extension Box {
    /// 10 组虚线，和 EE 2.0.8 一致，单位为本线笔宽。
    private static let patterns: [[CGFloat]] = [
        [2, 2], [2, 1.5], [6, 3], [4, 2], [10, 3], [6, 2],
        [8, 2, 2, 2], [8, 2, 2, 2], [8, 2, 2, 2, 2, 2], [8, 2, 2, 2, 2, 2],
    ]

    /// 下划线元数据。行内连续同型同色且字号差小于 1 磅的字符合并为同一段（和 EE 一致）。
    struct Underline: Equatable {
        var style: UInt8
        var size: CGFloat
        var ink: Ink
        var raise: CGFloat = 0

        var centiPoints: Int { max(1, Int((size * 100).rounded())) }
        var type: Int { Int(style & 15) }

        /// 字体下沿再往下字高的 1/20，按整数单位截断。
        /// 宋体（SimSun）在 TrueType 中的 descent 为 256/2048 = 1/8。
        var offsetY: CGFloat {
            let unit: CGFloat = 400.0 * 25.4 / 72.0
            let fontH = Int(Double(centiPoints) * 1.41111111)
            let descent = fontH / 8
            return CGFloat(descent + fontH / 20) / unit - raise
        }

        func links(with other: Underline) -> Bool {
            type == other.type && ink == other.ink && abs(centiPoints - other.centiPoints) < 100 && raise == other.raise
        }
    }

    /// 绘制一整段下划线，按 EE 2.0.8 的整数截断方式取整。
    /// 每段从 x1 起笔（相位归零），每行重新开始。
    mutating func addUnderline(_ info: Underline, from x1: CGFloat, to x2: CGFloat, y: CGFloat? = nil) {
        let span = x2 - x1
        guard span > 0, info.size > 0 else { return }
        let unit: CGFloat = 400.0 * 25.4 / 72.0
        let h = info.centiPoints
        let w1 = max(1, h / 15)
        let w2 = max(1, h / 20)
        let type = info.type
        let heavy = type == 2 || ((3...12).contains(type) && type.isMultiple(of: 2))
        let penUnits: Int
        if heavy {
            penUnits = Int((Double(w1) * 1.8 + 0.5).rounded(.towardZero))
        } else if type == 13 || type == 15 {
            penUnits = max(1, w1 >> 1)
        } else {
            penUnits = w1
        }
        let pen = CGFloat(penUnits) / unit
        let baseY = y ?? info.offsetY
        let dy = CGFloat(3 * w2) / unit

        if type < 13 {
            let pattern = (3...12).contains(type) ? Self.patterns[type - 3].map { $0 * pen } : []
            let ys = type == 1 ? [baseY, baseY + dy] : [baseY]
            for cy in ys {
                let path = DrawPath()
                path.move(to: CGPoint(x: x1, y: cy))
                path.addLine(to: CGPoint(x: x2, y: cy))
                ops.append(.stroke(path, pen, info.ink, dashed: false, cap: .butt, pattern: pattern))
            }
        } else {
            let spanUnits = max(1, Int((span * unit).rounded()))
            let stepUnits = min(3 * w2, spanUnits)
            let halfUnits = stepUnits / 2
            let count = max(0, (spanUnits - halfUnits) / max(1, stepUnits))
            let ys = type == 15 ? [baseY, baseY + dy] : [baseY]
            for cy in ys {
                let path = DrawPath()
                path.move(to: CGPoint(x: x1, y: cy))
                var cur = halfUnits
                for i in 1...(count + 1) {
                    let py = cy + (i.isMultiple(of: 2) ? CGFloat(halfUnits) : -CGFloat(halfUnits)) / unit
                    path.addLine(to: CGPoint(x: x1 + CGFloat(cur) / unit, y: py))
                    cur += stepUnits
                }
                path.addLine(to: CGPoint(x: x2, y: cy))
                ops.append(.stroke(path, pen, info.ink, dashed: false, cap: .butt))
            }
        }
    }

    /// 合并一行内相邻的同属性下划线。
    mutating func appendUnderlines(_ placed: [(MathTypesetter.Atom, CGFloat)]) {
        var active: (info: Underline, x1: CGFloat, x2: CGFloat, y: CGFloat)?
        func flush() {
            guard let cur = active else { return }
            addUnderline(cur.info, from: cur.x1, to: cur.x2, y: cur.y)
            active = nil
        }
        for (atom, ax) in placed {
            guard let u = atom.underline else { flush(); continue }
            let endX = ax + atom.box.width
            let uy = u.offsetY
            if var cur = active, cur.info.links(with: u) {
                cur.x2 = endX
                cur.y = max(cur.y, uy)
                active = cur
            } else {
                flush()
                active = (u, ax, endX, uy)
            }
        }
        flush()
    }

    /// 保留单盒调用入口供局部单测使用（总是从 x=0 起笔、相位归零）。
    mutating func underline(_ style: UInt8, size: CGFloat, offset: CGFloat = 0, ink: Ink) {
        addUnderline(Underline(style: style, size: size, ink: ink), from: 0, to: width)
    }
}
