import CoreBase
/// 读 Word 的 EQ 域，早期试卷常用它排分式和根号，例如 eq \f(1,2)、eq \r(3)、eq \o\al(2,n)。
/// 域里可以夹着别的公式，所以按行内内容读，不按字符串读。
struct EqField {
    private enum Token { case char(Character, TextFormat), inline(Inline) }
    /// 域里常用全角的运算符号，公式里用半角
    private static let narrow: [Character: String] = ["＋": "+", "－": "-", "＝": "=", "＜": "<", "＞": ">"]
    private let tokens: [Token]
    private var i = 0

    static func convert(_ code: [Inline]) -> [Inline] {
        var field = EqField(tokens: code.flatMap { inline in inline.run.map { run in run.text.map { .char($0, run.format) } } ?? [.inline(inline)] })
        // 去掉开头的 eq
        while case .char(let c, _)? = field.peek, c == " " { field.i += 1 }
        while case .char(let c, _)? = field.peek, c.isLetter { field.i += 1 }
        return field.sequence(isArgument: false)
    }

    private init(tokens: [Token]) { self.tokens = tokens }
    private var peek: Token? { i < tokens.count ? tokens[i] : nil }
    private var next: Character? { if case .char(let c, _)? = peek { c } else { nil } }

    private mutating func sequence(isArgument: Bool) -> [Inline] {
        var out = MathList(), depth = 0
        while let token = peek {
            switch token {
            case .inline(let inline): out.add([inline]); i += 1
            case .char("\\", let format):
                i += 1
                guard let c = next else { break }
                if c.isASCII, c.isLetter { out.add(command()) } else { i += 1; out.addText(String(c), format) }
            case .char(let c, let format):
                if isArgument, depth == 0, c == "," || c == ";" || c == ")" { return out.finished }
                if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
                if c != " " { out.addText(Self.narrow[c] ?? String(c), format) }
                i += 1
            }
        }
        return out.finished
    }

    private mutating func word() -> String {
        var out = ""
        while let c = next, c.isASCII, c.isLetter { out.append(c.lowercased()); i += 1 }
        return out
    }
    private mutating func skipSpaces() { while next == " " { i += 1 } }

    private mutating func command() -> [Inline] {
        let name = word()
        var options: [String: String] = [:]
        skipSpaces()
        // 选项，后面可能跟数字；lc、rc、bc、fc、vc 后面跟一个字符
        while next == "\\" {
            i += 1
            let option = word()
            guard !option.isEmpty else { break }
            if ["lc", "rc", "bc", "fc", "vc"].contains(option) {
                if next == "\\" { i += 1 }
                if let c = next { options[option] = String(c); i += 1 }
            } else {
                var number = ""
                while let c = next, c.isNumber || c == "-" { number.append(c); i += 1 }
                options[option] = number
            }
            skipSpaces()
        }
        var parts: [[Inline]] = []
        if next == "(" {
            repeat {
                i += 1
                parts.append(sequence(isArgument: true))
            } while next == "," || next == ";"
            if next == ")" { i += 1 }
        }
        func part(_ n: Int) -> [Inline] { n < parts.count && !parts[n].isEmpty ? parts[n] : [.slot] }
        /// 参数本身又设成了上标或下标格式时，只算一次
        func inner(_ n: Int) -> [Inline] { if n < parts.count, parts[n].count == 1, case .script(let sup, let sub) = parts[n][0] { sup ?? sub ?? [] } else { part(n) } }
        switch name {
        case "f": return [.fraction(part(0), part(1))]
        case "r": return parts.count > 1 ? [.root(index: parts[0].isEmpty ? nil : parts[0], body: part(1))] : [.root(index: nil, body: part(0))]
        case "s":
            if options["do"] != nil { return [.script(sup: nil, sub: inner(0))] }
            return [.script(sup: inner(0), sub: nil)]
        case "o":
            guard parts.count == 2 else { return parts.flatMap { $0 } }
            // 字母上叠一个符号
            if parts[1].count == 1, case .script(let sup?, nil) = parts[1][0], let mark = sup.map(\.plainText).joined().first,
               let kind = ["→": Inline.Accent.arrow, "⇀": .arrow, "-": .bar, "—": .bar, "－": .bar, "^": .hat, "∧": .hat, "~": .tilde, "︵": .arc, "⌒": .arc, "⌢": .arc, "·": .dot][mark] { return [.accent(kind, part(0))] }
            return [.script(sup: inner(0), sub: inner(1))]
        case "b":
            let both = options["bc"], pairs = ["(": ")", "[": "]", "{": "}", "<": ">"]
            let left = options["lc"] ?? both ?? (options["rc"] == nil ? "(" : ""), right = options["rc"] ?? both.map { pairs[$0] ?? $0 } ?? (options["lc"] == nil ? ")" : "")
            return [MathList.fence(left.trimmedSpaces(), right.trimmedSpaces(), part(0))]
        case "a":
            let columns = max(options["co"].flatMap(Int.init) ?? 1, 1)
            return [.fence(left: "", right: "", rows: stride(from: 0, to: parts.count, by: columns).map { Array(parts[$0..<min($0 + columns, parts.count)].joined(separator: [.tab])) })]
        case "i":
            let symbol = options["su"] != nil ? "∑" : options["pr"] != nil ? "∏" : "∫"
            func limit(_ n: Int) -> [Inline]? { n < parts.count && !parts[n].isEmpty ? parts[n] : nil }
            return MathList.operation(symbol, over: limit(1), under: limit(0), body: limit(2) ?? [], isStacked: symbol != "∫")
        case "x":
            if options["to"] != nil { return [.accent(.bar, part(0))] }
            if options["bo"] != nil { return [.accent(.underBar, part(0))] }
            return [.boxed([part(0)])]
        default: return parts.flatMap { $0 }
        }
    }
}
