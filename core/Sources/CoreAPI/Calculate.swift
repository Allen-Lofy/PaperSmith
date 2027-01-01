import CoreBase
import EduCore
import GeoKernel

// “计算结果”：选中式子，把结果接在后面（写成什么样是自定的）

extension Editor {
    func calculateSelection() {
        guard !text.isEmpty, document.cellSelection(text) == nil else { return say("先选中要计算的式子") }
        let range = text.range, content = document.content(in: range)
        do {
            let result = try calculate(content)
            // 式子以等号结尾时不再加等号；写不完的小数把它换成约等号
            let hasSign = content.last?.run.map { "=＝≈".contains($0.text.last ?? " ") } ?? false
            edit { document, _ in
                var at = range.end
                if hasSign, result.sign == "≈" { at = document.delete(CaretRange(at.at(at.offset - 1), at)) }
                let sign: [Inline] = hasSign && result.sign == "=" ? [] : [.text(result.sign, .math)]
                return CaretSelection(document.insert(sign + result.value, at: at))
            }
        } catch { say((error as? LocalizedError)?.errorDescription ?? "算不出来") }
    }

    /// 结果怎么写：分数写分数，能化简的根式写最简根式；式子里有小数，或者已经最简时写小数
    func calculate(_ content: [Inline]) throws -> (sign: String, value: [Inline]) {
        let value = try content.calculated()
        if value.ratio == nil, !content.hasDecimals, let exact = simplified(value), !exact.isRearranged(content) { return ("=", exact) }
        return value.written(digits: Settings.shared.calculate.digits, prefersDecimal: content.hasDecimals)
    }

    /// 用几何内核的精确代数化简：合并根式、分母有理化、特殊角。写不出根号、π、e 或 ln 时为 nil
    private func simplified(_ value: Quantity) -> [Inline]? {
        // 内核对外只有求精确积分的入口，∫₀¹ c dx 就是化简后的 c
        guard let source = value.expression, let latex = ExactCalculus.integral(upper: source, lower: nil, a: "0", b: "1", variables: [:], value: value.number) else { return nil }
        // 不是特殊角、换过底的对数，不如写小数
        guard !["sin", "cos", "tan", "cot"].contains(where: { latex.contains($0) }), !latex.contains("\\ln") || source.contains("ln") && !source.contains("/ln(") else { return nil }
        let content = Settings.shared.engine.markup.parse("$" + latex + "$")
        guard let check = try? content.calculated().number, abs(check - value.number) <= 1e-9 * max(1, abs(value.number)) else { return nil }
        return content
    }
}
