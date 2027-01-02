import CoreBase
import EduCore

/// 绕排的图在一栏或一格里占去的地方。横向从栏的左边算，纵向由使用的地方定。
struct Obstacles {
    struct Area {
        var span: ClosedRange<CGFloat>, top: CGFloat, bottom: CGFloat
        func moved(_ dy: CGFloat) -> Area { Area(span: span, top: top + dy, bottom: bottom + dy) }
    }
    /// 一行能用的左右边界，以及中间被图占去的一截
    typealias Room = (left: CGFloat, right: CGFloat, hole: ClosedRange<CGFloat>?, clearance: CGFloat)

    /// 绕排的文字离图 1 毫米，和 EE 一样
    static let gap: CGFloat = pointsPerMM
    var textBottom: CGFloat?
    var areas: [Area] = []

    /// 图占的地方，top 从图的顶边算起；不绕排的图返回 nil。left、right 是图量位置用的左右边界
    static func area(of figure: Figure, left: CGFloat, right: CGFloat) -> Area? {
        guard figure.wraps == true, let offset = figure.offset else { return nil }
        let x = (figure.side == .right ? right : figure.side == .center ? (left + right) / 2 : left) + offset[0]
        // 从图形本身量起，画布里留的边不重复算
        let b = figure.labels.isEmpty ? Figure.bounds(of: figure.elements) ?? [0, 0, figure.width, figure.height] : [0, 0, figure.width, figure.height]
        return Area(span: span(x + b[0] - gap, x + b[2] + gap, figure.beside), top: b[1] - gap, bottom: b[3] + gap)
    }

    /// 图从 left 到 right，不排字的那一边也算图占的
    static func span(_ left: CGFloat, _ right: CGFloat, _ beside: Figure.Beside?) -> ClosedRange<CGFloat> {
        (beside == nil || beside == .left ? left : -.infinity)...(beside == nil || beside == .right ? right : .infinity)
    }

    private func beside(_ top: CGFloat, _ size: CGFloat) -> [Area] {
        // 到图底时，逐行相加和直接算出的纵坐标可能相差浮点尾数。
        areas.filter { top < $0.bottom - 0.001 && top + (textBottom ?? size * 1.2) > $0.top }
    }

    /// 除去图以后剩下的各段，窄得放不下一个字的不算
    private func gaps(_ top: CGFloat, _ size: CGFloat, _ width: CGFloat) -> [ClosedRange<CGFloat>] {
        var out: [ClosedRange<CGFloat>] = [], x: CGFloat = 0
        for area in beside(top, size).sorted(by: { $0.span.lowerBound < $1.span.lowerBound }) {
            if area.span.lowerBound - x >= size { out.append(x...area.span.lowerBound) }
            x = max(x, area.span.upperBound)
        }
        if width - x >= size { out.append(x...width) }
        return out
    }

    /// 不能分成左右两截的内容，开头至少要多宽，以及离栏边的缩进
    struct Whole {
        var width: CGFloat, indent: CGFloat = 0
        /// 表格：排在宽的一边
        static let table = Whole(width: .infinity)
    }

    /// 从 top 开始的一行能用多宽。whole 不是 nil 时从左往右找第一处放得下开头的，和哪边宽无关；都放不下时排在宽的一边（在 EE 里试了 72 种，见 audit/ee-options）
    func room(at top: CGFloat, size: CGFloat, width: CGFloat, whole: Whole?) -> Room {
        let gaps = gaps(top, size, width)
        // 整行都被占了：宽度给 0，clearance 是到图底还有多远
        guard let first = gaps.first, let last = gaps.last else { return whole?.width == .infinity ? (0, width, nil, 0) : (0, 0, nil, bottom(at: top, size: size) - top) }
        if let whole {
            let fit = gaps.first { $0.upperBound - max($0.lowerBound, whole.indent) >= whole.width }
            let widest = fit ?? gaps.dropFirst().reduce(first) { $1.upperBound - $1.lowerBound > $0.upperBound - $0.lowerBound ? $1 : $0 }
            return (widest.lowerBound, widest.upperBound, nil, bottom(at: top, size: size) - top)
        }
        // 三段以上时中间的不用
        return (first.lowerBound, last.upperBound, gaps.count > 1 ? (first.upperBound - first.lowerBound)...(last.lowerBound - first.lowerBound) : nil, 0)
    }

    /// 整行都被图占了
    func isBlocked(at top: CGFloat, size: CGFloat, width: CGFloat) -> Bool { !beside(top, size).isEmpty && gaps(top, size, width).isEmpty }

    /// 从 top 起的一块和图碰上
    func touches(_ span: ClosedRange<CGFloat>?, at top: CGFloat, size: CGFloat) -> Bool {
        guard let span else { return false }
        return beside(top, size).contains { $0.span.lowerBound < span.upperBound - 0.5 && $0.span.upperBound > span.lowerBound + 0.5 }
    }

    /// 旁边这几幅图的底边
    func bottom(at top: CGFloat, size: CGFloat) -> CGFloat { beside(top, size).map(\.bottom).max() ?? top }
}

extension Paragraph {
    public var hasTable: Bool { content.contains { if case .table = $0 { true } else { false } } }
}
