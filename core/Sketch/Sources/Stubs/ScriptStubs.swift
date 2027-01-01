import Foundation

// 独立三维画板脚本（SpaceScript）与拖动立体（SolidDrag）暂不编，见 core/Package.swift。
// 这里为 ScriptDiagnostics.diagnose 和 ConstructionScript 的 solid(base=...) 提供最小替身，内核升级后对一下。

extension ConstructionScript {
    static func parseSpace(_ text: String) throws -> SpaceBoard {
        throw ScriptError(line: 0, message: "立体图暂时画不了")
    }
}

extension SolidBuilder {
    /// 俯视逆时针的凸多边形，且没有重合、共线的顶点（抄自 SolidDrag.swift）
    static func isConvex(_ b: [Vec2]) -> Bool {
        guard b.count >= 3 else { return false }
        let size = b.map { $0.distance(to: b[0]) }.max() ?? 0
        guard size > 0.1 else { return false }
        var turn = 0.0
        for i in b.indices {
            let p = b[i], q = b[(i + 1) % b.count], r = b[(i + 2) % b.count]
            let u = q - p, v = r - q
            guard u.length > 0.05, u.cross(v) > 1e-3 * u.length * v.length else { return false }
            turn += atan2(u.cross(v), u.dot(v))
        }
        return abs(turn - 2 * .pi) < 1e-6
    }
}
