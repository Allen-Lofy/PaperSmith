import CoreBase
import EduCore
import EduLayout
import EduSketch
import GeoKernel

// GeoSketch 构造脚本 → 题库里可继续编辑的图形（BankKit.Packed）

/// 给 AI 当说明书：常用写法、GeoSketch 全部平面和立体构造的说明、例题对照、照图重画规则。独立的三维画板这里画不了，不列
let scriptGuideText = [
    ConstructionScript.quick,
    ConstructionScript.reference(topics: ["plane", "function", "transform", "solid"]) ?? "",
    ConstructionScript.exampleText,
    FigureGuide.recognition,
].joined(separator: "\n\n")

private struct ScriptInput: Decodable {
    var script: String?
    var scripts: [String]?
    var width: Double?
}

private struct ScriptOutput: Encodable {
    var figure: BankKit.Packed
    var skipped: [String]
    var width: Double
    var height: Double
}

private struct ScriptOutputs: Encodable {
    var figures: [ScriptOutput]
}

private struct ScriptFailure: Error, Encodable {
    var errors: [String]
}

/// 把 {"script": "…"} 或 {"scripts": ["…", …]} 转成题库图形 JSON，width 是毫米，可省；返回 (是否成功, UTF-8 JSON)。
/// scripts 是一组要并排看的图（选择题的几个选项）：坐标轴范围、比例、画框都一样大
func scriptFigure(_ raw: Data?) -> (ok: Bool, data: Data) {
    do {
        guard let raw, !raw.isEmpty else { throw ScriptFailure(errors: ["输入是空的"]) }
        guard let input = try? JSONDecoder().decode(ScriptInput.self, from: raw) else { throw ScriptFailure(errors: ["输入不是合法的 JSON"]) }
        if let w = input.width, !w.isFinite { throw ScriptFailure(errors: ["宽度不是有效数字"]) }
        let width = input.width.flatMap { $0 > 0 ? min($0, 1000.0) : nil }
        let data: Data?
        if let scripts = input.scripts {
            guard !scripts.isEmpty, scripts.count <= 12 else { throw ScriptFailure(errors: ["一组图要有 1 到 12 个脚本"]) }
            var sketches: [Sketch] = [], errors: [String] = []
            for (i, script) in scripts.enumerated() {
                do { sketches.append(try sketch(from: script)) }
                catch let e as ScriptFailure { errors += e.errors.map { "第 \(i + 1) 个脚本，\($0)" } }
            }
            if !errors.isEmpty { throw ScriptFailure(errors: errors) }
            data = json(ScriptOutputs(figures: try figures(of: sketches, width: width)))
        } else {
            guard let script = input.script else { throw ScriptFailure(errors: ["输入里没有脚本"]) }
            data = json(try figures(of: [try sketch(from: script)], width: width)[0])
        }
        guard let data else { throw ScriptFailure(errors: ["结果编码失败"]) }
        return (true, data)
    } catch {
        let errors = (error as? ScriptFailure)?.errors ?? []
        return (false, json(ScriptFailure(errors: errors.isEmpty ? ["无法生成图形"] : errors)) ?? Data("{\"errors\":[\"无法生成图形\"]}".utf8))
    }
}

private func sketch(from script: String) throws -> Sketch {
    // 坏输入保护：限制脚本总长度和行数，避免几千行脚本耗时过长或爆栈
    guard script.utf8.count <= 65536 else { throw ScriptFailure(errors: ["脚本太长，最多支持 600 行"]) }
    let cleaned = cleanScript(script)
    let lines = cleaned.pieces(between: "\n")
    guard lines.count <= 600 else { throw ScriptFailure(errors: ["脚本太长，最多支持 600 行"]) }
    let hasBody = lines.contains { line in
        let t = line.trimmedSpaces()
        return !t.isEmpty && !t.hasPrefix("#") && !t.hasPrefix("//")
    }
    guard hasBody else { throw ScriptFailure(errors: ["脚本是空的"]) }
    if cleaned.unicodeScalars.contains(where: { $0.value == 0 }) { throw ScriptFailure(errors: ["脚本里含有无法识别的字符"]) }
    if ConstructionScript.isSpace(cleaned) { throw ScriptFailure(errors: ["立体图暂时画不了"]) }

    // 解析，有语法或引用错误时一次报全
    let objects: [GeoObject]
    do {
        objects = try ConstructionScript.parse(cleaned)
    } catch {
        let all = ConstructionScript.diagnose(cleaned)
        throw ScriptFailure(errors: all.isEmpty ? [(error as? ScriptError)?.description ?? "\(error)"] : all)
    }
    guard !objects.isEmpty else { throw ScriptFailure(errors: ["没有画出任何图形"]) }

    var sketch = Sketch(objects: objects)
    sketch.placeLabels(script: cleaned)
    guard sketch.isWellFormed else { throw ScriptFailure(errors: ["对象之间存在循环引用或无效依赖"]) }
    ScriptStyle.apply(to: &sketch, script: cleaned)
    let solved = Solver.solve(sketch)
    let errors = ConstructionScript.problems(sketch.objects) + sketch.objects.filter { solved.geometry[$0.id] == nil }.map { "\($0.name)（解不出来）" }
    if !errors.isEmpty { throw ScriptFailure(errors: errors) }
    return sketch
}

private func figures(of given: [Sketch], width: Double?) throws -> [ScriptOutput] {
    var sketches = given
    let isAligned = ScriptStyle.fit(&sketches)
    let solved = sketches.map { Solver.solve($0) }

    /// 几张图用同一个比例画，bounds 各是各的
    func render(unit: Double) -> (drawings: [SketchDrawing], bounds: [[Double]])? {
        guard unit.isFinite, unit > 1e-6, unit < 1e7 else { return nil }
        var drawings: [SketchDrawing] = [], bounds: [[Double]] = []
        for (s, g) in zip(sketches, solved) {
            let drawing = SketchDrawing(s, look: sketchLook(unit: unit), solved: g, typeset: sketchTypeset)
            guard !drawing.elements.isEmpty, let b = Figure.bounds(of: drawing.elements), b.allSatisfy(\.isFinite) else { return nil }
            drawings.append(drawing)
            bounds.append(b)
        }
        return (drawings, bounds)
    }
    // 照实际画出来的大小定比例：给了 width 就是最宽的那张那么宽，没给时长边 40 毫米。字母的大小不随比例变，要多试几次
    func size(_ bounds: [[Double]]) -> Double {
        let w = bounds.map { $0[2] - $0[0] }.max() ?? 0, h = bounds.map { $0[3] - $0[1] }.max() ?? 0
        return width == nil ? max(w, h) : w
    }
    var unit = Settings.shared.drawing.sketchUnit * pointsPerMM
    let span = zip(sketches, solved).map { s, g in let (lo, hi) = SketchDrawing.range(of: s, geometry: g.geometry); return max(hi.x - lo.x, hi.y - lo.y) }.max() ?? 0
    if span.isFinite, span > 1e-6 { unit = 40 * pointsPerMM / span }
    guard var current = render(unit: unit) else { throw ScriptFailure(errors: ["没有画出任何图形"]) }
    let target = (width ?? 40) * pointsPerMM
    for _ in 0..<5 {
        let now = size(current.bounds)
        guard now > 0, abs(now - target) > target * 0.03, let next = render(unit: unit * min(max(target / now, 0.05), 20)) else { break }
        // 放大缩小都不见变的（只有一个点），就这样
        guard abs(size(next.bounds) - now) > 0.01 else { break }
        unit *= min(max(target / now, 0.05), 20)
        current = next
    }

    // 一组图的画框一样大。有坐标轴的原点也对在同一处，没有的各自居中
    let all = current.bounds
    let common = (0..<4).map { i in i < 2 ? all.map { $0[i] }.min()! : all.map { $0[i] }.max()! }
    let w = max(isAligned ? common[2] - common[0] : all.map { $0[2] - $0[0] }.max()!, 0.5)
    let h = max(isAligned ? common[3] - common[1] : all.map { $0[3] - $0[1] }.max()!, 0.5)
    return try zip(zip(sketches, current.drawings), all).map { pair, own in
        let (sketch, drawing) = pair, b = isAligned ? common : own
        let shift = [(w - b[0] - b[2]) / 2, (h - b[1] - b[3]) / 2]
        guard w.isFinite, h.isFinite, shift.allSatisfy(\.isFinite), unit.isFinite, unit > 0 else { throw ScriptFailure(errors: ["图形坐标超出范围"]) }
        let elements = drawing.elements.map { element -> Figure.Element in
            var e = element
            e.apply(.move(shift[0], shift[1]))
            e.group = 1
            return e
        }
        guard elements.allSatisfy(isFiniteElement) else { throw ScriptFailure(errors: ["图形坐标超出范围"]) }
        var figure = Figure(width: w, height: h)
        figure.elements = elements
        figure.links = [Figure.Link(group: 1, sketch: sketch.json, origin: shift, unit: unit)]
        return ScriptOutput(
            figure: BankKit.Packed(figure: figure, pictures: drawing.pictures),
            skipped: drawing.skipped,
            width: (w / pointsPerMM * 100).rounded() / 100,
            height: (h / pointsPerMM * 100).rounded() / 100
        )
    }
}

/// 去掉代码围栏（```），并将双引号外的常见中文标点转为英文标点
private func cleanScript(_ raw: String) -> String {
    var text = raw
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    text = text.swapping("\r\n", for: "\n").swapping("\r", for: "\n")

    var out: [String] = []
    for rawLine in text.pieces(between: "\n") {
        let trimmed = rawLine.trimmedSpaces()
        // 去掉独立的代码围栏行（```、```geosketch 等），不误伤单个反引号的对象名
        if trimmed.hasPrefix("```") {
            let body = trimmed.dropFirst(3)
            if body.hasSuffix("```"), body.count > 3 {
                out.append(normalizePunctuation(String(body.dropLast(3))))
            }
            continue
        }
        out.append(normalizePunctuation(rawLine))
    }
    return out.joined(separator: "\n")
}

/// 把双引号之外的中文标点统一成脚本认得的英文标点
private func normalizePunctuation(_ line: String) -> String {
    let trimmed = line.trimmedSpaces()
    if trimmed.hasPrefix("#") || trimmed.hasPrefix("//") { return line }
    enum Quote { case none, straight, curly }
    var quote: Quote = .none, escaped = false, out = ""
    out.reserveCapacity(line.count)
    for ch in line {
        switch quote {
        case .straight:
            out.append(ch)
            if escaped { escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "\"" { quote = .none }
        case .curly:
            if escaped { out.append(ch); escaped = false }
            else if ch == "\\" { out.append(ch); escaped = true }
            else if ch == "”" || ch == "\"" { out.append("\""); quote = .none }
            else { out.append(ch) }
        case .none:
            switch ch {
            case "\"": quote = .straight; out.append("\"")
            case "“": quote = .curly; out.append("\"")
            case "”": out.append("\"")
            case "（": out.append("(")
            case "）": out.append(")")
            case "【": out.append("[")
            case "】": out.append("]")
            case "，": out.append(",")
            case "；": out.append(";")
            case "＝": out.append("=")
            case "　": out.append(" ")
            case "－", "−": out.append("-")
            default: out.append(ch)
            }
        }
    }
    return out
}

/// 检查图形元素的全部坐标和数值均为有限数
private func isFiniteElement(_ element: Figure.Element) -> Bool {
    guard element.bounds.allSatisfy(\.isFinite) else { return false }
    switch element {
    case .shape(let s):
        guard s.points.allSatisfy({ $0.allSatisfy(\.isFinite) }) else { return false }
        if let r = s.radius, !r.isFinite { return false }
        if let w = s.width, !w.isFinite { return false }
        if let o = s.opacity, !o.isFinite { return false }
        if let path = s.path {
            let low = path.lowercased()
            if low.contains("nan") || low.contains("inf") { return false }
            for step in Figure.Shape.steps(of: path) {
                if !step.points.allSatisfy({ $0.allSatisfy(\.isFinite) }) { return false }
            }
        }
        return true
    case .text(let t):
        guard t.frame.allSatisfy(\.isFinite) else { return false }
        if let tr = t.transform, !tr.allSatisfy(\.isFinite) { return false }
        return true
    case .picture(let p):
        guard p.frame.allSatisfy(\.isFinite) else { return false }
        if let tr = p.transform, !tr.allSatisfy(\.isFinite) { return false }
        return true
    }
}
