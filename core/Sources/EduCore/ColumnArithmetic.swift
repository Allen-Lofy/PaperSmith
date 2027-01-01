import CoreBase

public struct ColumnArithmetic {
    public var expression: String
    public var isBoxed, isFrench, hasBoldPoint, isBlank: Bool

    public init(expression: String, isBoxed: Bool = false, isFrench: Bool = false, hasBoldPoint: Bool = false, isBlank: Bool = false) {
        (self.expression, self.isBoxed, self.isFrench, self.hasBoldPoint, self.isBlank) = (expression, isBoxed, isFrench, hasBoldPoint, isBlank)
    }

    private enum Problem: String, LocalizedError {
        case operand = "请输入非负十进制数，每个数最多 12 位数字"
        case operation = "请输入加减算式，或只做一次乘法或除法"
        case zero = "除数不能为零"
        case negative = "竖式的结果不能是负数"
        var errorDescription: String? { rawValue }
    }

    private struct Decimal {
        var digits: [Int], places: Int

        init(_ digits: [Int], _ places: Int) {
            self.digits = ColumnArithmetic.trim(digits)
            self.places = places
        }

        init(_ input: String) throws {
            let text = input.trimmed()
            var digits: [Int] = [], point: Int?
            for c in text {
                if c == "." || c == "．" {
                    guard point == nil else { throw Problem.operand }
                    point = digits.count
                } else {
                    guard let u = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { throw Problem.operand }
                    switch u.value {
                    case 48...57: digits.append(Int(u.value - 48))
                    case 0xFF10...0xFF19: digits.append(Int(u.value - 0xFF10))
                    default: throw Problem.operand
                    }
                }
            }
            guard (1...12).contains(digits.count) else { throw Problem.operand }
            self.init(digits, digits.count - (point ?? digits.count))
        }

        var text: String {
            let padded = Array(repeating: 0, count: max(0, places + 1 - digits.count)) + digits
            guard places > 0 else { return padded.map(String.init).joined() }
            return padded.dropLast(places).map(String.init).joined() + "." + padded.suffix(places).map(String.init).joined()
        }

        func padded(to places: Int) -> [Int] { digits + Array(repeating: 0, count: places - self.places) }
    }

    private static func trim(_ digits: [Int]) -> [Int] {
        digits.firstIndex(where: { $0 != 0 }).map { Array(digits[$0...]) } ?? [0]
    }

    private static func less(_ a: [Int], _ b: [Int]) -> Bool {
        a.count == b.count ? a.lexicographicallyPrecedes(b) : a.count < b.count
    }

    // 进位、借位都从个位往前算。
    private static func adding(_ a: [Int], _ b: [Int], sign: Int = 1) -> [Int] {
        var out: [Int] = [], carry = 0
        for i in 0..<max(a.count, b.count) {
            let value = carry + (i < a.count ? a[a.count - 1 - i] : 0) + sign * (i < b.count ? b[b.count - 1 - i] : 0)
            let digit = (value + 10) % 10
            out.append(digit)
            carry = (value - digit) / 10
        }
        if carry > 0 { out.append(carry) }
        return trim(out.reversed())
    }

    private static func multiply(_ digits: [Int], by digit: Int) -> [Int] {
        var out: [Int] = [], carry = 0
        for d in digits.reversed() {
            let value = d * digit + carry
            out.append(value % 10)
            carry = value / 10
        }
        if carry > 0 { out.append(carry) }
        return trim(out.reversed())
    }

    private func parse() throws -> ([Decimal], [Character]) {
        var operands: [Decimal] = [], ops: [Character] = [], current = ""
        for c in expression {
            let op: Character
            switch c {
            case "+", "＋": op = "+"
            case "-", "−", "－": op = "-"
            case "*", "×", "x", "X": op = "×"
            case "/", "÷": op = "÷"
            default: current.append(c); continue
            }
            operands.append(try Decimal(current))
            ops.append(op)
            current = ""
        }
        operands.append(try Decimal(current))
        guard !ops.isEmpty, ops.count == 1 || ops.allSatisfy({ $0 == "+" || $0 == "-" }) else { throw Problem.operation }
        return (operands, ops)
    }

    public func figure(style: ParagraphStyle, box: (String, ParagraphStyle) -> Paragraph = { Paragraph(kind: .body, content: [.text($0, .normal)], style: $1) }) throws -> Figure {
        let (operands, ops) = try parse(), boxed = isBoxed || isBlank
        let step = boxed ? 17.34 : 8.756, row = boxed ? 14.41 : 11.92
        let firstRule = boxed ? 4.74 : 4.57, afterRule = boxed ? 16.81 : 15.77
        let rightGap = 10.52 * 0.35
        var drawing = FormulaDrawing(style)
        // 竖式先用附录字号下的坐标排，再按字号缩放。
        let k = style.size / 10.52

        func put(_ c: Character, _ x: Double, _ y: Double) {
            let digit = c.isASCII && c.isNumber
            if digit && boxed { drawing.shape(.rect, [[x - 3.44, y - 9.63], [x + 8.16, y + 1.97]], scale: k) }
            if digit && isBlank { return }
            var look = drawing.style
            if c == "." && hasBoldPoint { look.bold = true }
            drawing.text(String(c), x * k, y * k, style: look, box: box)
        }

        func rule(_ left: Double, _ right: Double, _ y: Double) {
            drawing.shape(.line, [[left, y], [right + 5.26 + rightGap, y]], scale: k)
        }

        if ops[0] == "÷" {
            let a = operands[0], b = operands[1]
            guard b.digits != [0] else { throw Problem.zero }
            let dividend = Decimal(a.padded(to: max(a.places, b.places)), max(0, a.places - b.places))
            let input = Array(dividend.text)
            let d = b.digits, divisorText = d.map(String.init).joined()
            let narrow = boxed ? step : 6.31
            let firstX = isFrench ? 0 : (boxed ? 23.74 : 15.77) + Double(divisorText.count - 1) * narrow
            let base = isFrench ? 0 : (boxed ? 15.83 : 13.34)
            let x = input.indices.map { firstX + Double($0) * step }
            let right = x.last!, divisorX = isFrench ? right + (boxed ? 23.60 : 10.52) : 0
            // EE 的竖线压在末位数字上，这里挪到数字和除数正中间
            let divider = (right + divisorX + (boxed ? 4.72 : 5.26)) / 2
            for (i, c) in divisorText.enumerated() { put(c, divisorX + Double(i) * narrow, base) }

            var remainder = [0], quotient = Array<Character?>(repeating: nil, count: input.count)
            var steps: [(index: Int, partial: [Int], product: [Int])] = [], started = false
            let point = input.firstIndex(of: ".") ?? input.count
            for i in input.indices {
                if i == point { quotient[i] = "."; continue }
                remainder = Self.trim(remainder + [input[i].wholeNumberValue!])
                let partial = remainder
                var digit = 0
                while !Self.less(remainder, d) {
                    remainder = Self.adding(remainder, d, sign: -1)
                    digit += 1
                }
                if digit != 0 {
                    steps.append((i, partial, Self.multiply(d, by: digit)))
                    started = true
                }
                if started || i >= point - 1 { quotient[i] = Character(String(digit)) }
            }
            let first = quotient.firstIndex(where: { $0 != nil })!
            for i in first..<quotient.count {
                guard let c = quotient[i] else { continue }
                let at = isFrench ? divisorX + Double(i - first) * narrow : x[i]
                put(c, at, isFrench ? row : 0)
            }
            for (i, c) in input.enumerated() { put(c, x[i], base) }

            func positions(_ count: Int, ending at: Int) -> [Double] {
                Array((0...at).filter { $0 != point }.suffix(count)).map { x[$0] }
            }
            func write(_ digits: [Int], ending at: Int, y: Double) {
                for (d, x) in zip(digits, positions(digits.count, ending: at)) { put(Character(String(d)), x, y) }
            }

            let nextRow = boxed ? 15.13 : 12.64, ruleY = boxed ? 4.08 : (isFrench ? 2.90 : 2.96)
            var y = base
            for (n, item) in steps.enumerated() {
                if n > 0 { write(item.partial, ending: item.index, y: y) }
                y += row
                write(item.product, ending: item.index, y: y)
                let left = positions(item.partial.count, ending: item.index).first!
                rule(left - (boxed ? 5.4 : 2.63), x[item.index], y + ruleY)
                y += nextRow
            }
            if steps.isEmpty { y += row }
            let last = remainder == [0] ? steps.last?.index ?? input.count - 1 : input.count - 1
            write(remainder, ending: last, y: y)

            if isFrench {
                rule(divider, divisorX + Double(max(divisorText.count, quotient.count - first) - 1) * narrow, boxed ? 4.08 : 2.59)
                drawing.shape(.line, [[divider, base - (boxed ? 9.9 : 8.29)], [divider, max(y, row) + 2.57]], scale: k)
            } else {
                let hook = firstX - (boxed ? 7.9 : 4.56), top = base - (boxed ? 10.8 : 9.98)
                rule(hook, right, top)
                drawing.shape(.quad, [[hook, top], [hook + 4.4, (top + base + 1.3) / 2], [hook - 1.2, base + 1.3]], scale: k)
            }
        } else if ops[0] == "×" {
            let (a, b) = (operands[0], operands[1])
            let partials = b.digits.reversed().enumerated().compactMap { i, d in d == 0 ? nil : (Self.multiply(a.digits, by: d), i) }
            let product = partials.reduce([0]) { Self.adding($0, $1.0 + Array(repeating: 0, count: $1.1)) }
            let result = Decimal(product, a.places + b.places).text
            let pitch = step + (a.places + b.places > 0 ? 2.63 : 0), pointOffset = boxed ? 9.4 : 5.26
            func offsets(_ s: String) -> [Double] {
                var at = 0.0, prior: Character?
                return s.map { c in
                    if prior != nil { at += c == "." ? pointOffset : prior == "." ? pitch - pointOffset : pitch }
                    prior = c
                    return at
                }
            }
            let right = (boxed ? 23.74 : 12.63) + max(offsets(a.text).last!, offsets(b.text).last!) + (pitch == step ? 0 : 0.87)
            let opX = min(0, right - offsets(result).last! - (boxed ? 5.4 : 2.1))
            func write(_ s: String, _ y: Double, shift: Int = 0) {
                let xs = offsets(s), start = right - xs.last! - Double(shift) * pitch
                for (c, x) in zip(s, xs) { put(c, start + x, y) }
            }
            write(a.text, 0); write(b.text, row); put("×", opX, row)
            rule(opX - 5.20, right, row + firstRule)
            var y = row + afterRule
            if partials.count > 1 {
                for (digits, i) in partials {
                    write(digits.map(String.init).joined(), y, shift: i)
                    y += row
                }
                rule(opX - 5.20, right, y - row + (boxed ? 4.89 : 3.38))
                y += boxed ? 2.62 : 2.64
            }
            write(result, y)
        } else {
            let places = operands.map(\.places).max()!, values = operands.map { Self.trim($0.padded(to: places)) }
            var sum = values[0], negative = false
            for (op, value) in zip(ops, values.dropFirst()) {
                let subtract = op == "-"
                if negative == subtract { sum = Self.adding(sum, value) }
                else if Self.less(sum, value) { sum = Self.adding(value, sum, sign: -1); negative = subtract }
                else { sum = Self.adding(sum, value, sign: -1) }
            }
            guard !negative || sum == [0] else { throw Problem.negative }
            let number = Decimal(sum, places).text, texts = operands.map(\.text) + [number]
            let digits = texts.map { $0.prefix(while: { $0 != "." }).count }.max()!
            let units = (boxed ? 23.74 : 12.63) + Double(digits - 1) * step
            for (i, s) in texts.enumerated() {
                let y = i == operands.count ? Double(i - 1) * row + afterRule : Double(i) * row
                let whole = s.prefix(while: { $0 != "." }).count
                for (j, c) in s.enumerated() {
                    let x = j == whole ? units + (boxed ? 9.4 : 5.26) : units + Double(j - whole + (j < whole ? 1 : 0)) * step
                    put(c, x, y)
                }
                if i > 0 && i < operands.count { put(ops[i - 1], 0, y) }
            }
            rule(-5.20, units + Double(places) * step, Double(operands.count - 1) * row + firstRule)
        }
        return drawing.figure()
    }
}

// 两种公式图共用文字基线、笔画边界和图边留白。
struct FormulaDrawing {
    let style: ParagraphStyle
    private var shapes: [Figure.Shape] = [], texts: [Figure.TextBox] = []
    private var left = Double.infinity, top = Double.infinity, right = -Double.infinity, bottom = -Double.infinity

    init(_ source: ParagraphStyle) {
        var style = ParagraphStyle()
        (style.size, style.latinFont, style.cjkFont, style.color, style.bold, style.italic) =
            (source.size, source.latinFont, source.latinFont, source.color, source.bold, source.italic)
        style.lineSpacing = 1
        self.style = style
    }

    private mutating func cover(_ x: Double, _ y: Double) {
        (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x), max(bottom, y))
    }

    mutating func shape(_ kind: Figure.Shape.Kind, _ points: [[Double]], scale: Double = 1) {
        let width = 0.6 * scale, points = points.map { $0.map { $0 * scale } }
        var shape = Figure.Shape(kind: kind, points: points, width: width, color: style.color)
        shape.group = 1
        shapes.append(shape)
        let bounds = Figure.Element.shape(shape).bounds, half = width / 2
        cover(bounds[0] - half, bounds[1] - half)
        cover(bounds[2] + half, bounds[3] + half)
    }

    static func font(_ style: ParagraphStyle) -> TextFont {
        let face = Host.services.face(style.latinFont, bold: style.bold, italic: style.italic)
        return TextFont(name: style.latinFont, size: style.size, bold: face.isBold, italic: face.isItalic)
    }

    mutating func text(_ s: String, _ x: Double, _ y: Double, style: ParagraphStyle, box: (String, ParagraphStyle) -> Paragraph) {
        let font = Self.font(style), ink = Host.services.ink(TextLine(s, font))
        let family = Host.services.face(style.latinFont, bold: style.bold, italic: style.italic).family
        let pin: Double
        switch family {
        case "Times New Roman": pin = 0.8
        case "Songti SC", "STSong", "Heiti SC", "Kaiti SC", "STFangsong": pin = 0.874
        case "PingFang SC", "Helvetica Neue": pin = 0.8095
        default: pin = family.hasPrefix("STIX") ? 0.82 : 0.805
        }
        cover(x + ink.minX, y + ink.minY); cover(x + ink.maxX, y + ink.maxY)
        texts.append(.init(frame: [x, y], paragraphs: [box(s, style)], pin: [0, pin], group: 1))
    }

    func figure() -> Figure {
        let pad = 72.0 / 25.4
        var figure = Figure(width: right - left + 2 * pad, height: bottom - top + 2 * pad, shapes: shapes.map { shape in
            var shape = shape
            shape.points = shape.points.map { [$0[0] - left + pad, $0[1] - top + pad] }
            return shape
        })
        figure.texts = texts.map { text in
            var text = text
            text.frame = [text.frame[0] - left + pad, text.frame[1] - top + pad]
            return text
        }
        return figure
    }
}
