// 正则表达式。位置都按 UTF-16 字符数，写法和结果同 NSRegularExpression，用不到的写法会报错。
// 支持：字、点、[…]（含 \p{…}、&&[…]）、\d \w \s \b 及反义、^ $、分组、(?:) (?=) (?!) (?<=) (?<!) (?<名>)、|、* + ? {m,n} 及懒惰和占有写法、\1

public struct TextPattern: @unchecked Sendable {
    public struct Match: Sendable {
        /// 第 0 项是整处，没参与的分组为 nil
        public var groups: [Range<Int>?]
        public var range: Range<Int> { groups[0]! }
    }
    public struct Invalid: Error {}

    fileprivate typealias Test = (UInt32) -> Bool
    fileprivate indirect enum Node {
        case one(Test), start, end, edge(Bool), back(Int), group([[Node]], Int?), look([[Node]], isAhead: Bool, isWanted: Bool)
        case more(Node, Int, Int, Mode)
    }
    fileprivate enum Mode { case greedy, lazy, possessive }
    private let root: Node, count: Int

    /// 每行的开头、末尾也算 ^ $
    private let isMultiline: Bool

    public init(_ text: String, ignoresCase: Bool = false, isMultiline: Bool = false) throws {
        var p = Parser(s: Array(text.unicodeScalars), ignoresCase: ignoresCase)
        let body = try p.branches()
        guard p.at == p.s.count, p.deepest <= p.count else { throw Invalid() }
        (root, count, self.isMultiline) = (.group(body, 0), p.count, isMultiline)
    }

    public static func escaped(_ s: String) -> String { s.map { "\\*?+[](){}^$|./-#&".contains($0) ? "\\" + String($0) : String($0) }.joined() }

    /// 从左到右、互不重叠的每一处。空的也算
    public func matches(in text: String, limit: Int = .max) -> [Match] {
        var run = Runner(text, count: count + 1, isMultiline: isMultiline), out: [Match] = [], at = 0
        while at <= run.s.count, out.count < limit {
            guard run.match(root, at) else { at += 1; continue }
            let r = run.groups[0]!
            out.append(Match(groups: run.groups.map { $0.map { run.offsets[$0.lowerBound]..<run.offsets[$0.upperBound] } }))
            at = r.isEmpty ? r.upperBound + 1 : r.upperBound
        }
        return out
    }
    public func isFound(in text: String) -> Bool { !matches(in: text, limit: 1).isEmpty }

    fileprivate static func isWord(_ v: UInt32) -> Bool {
        if v < 128 { return (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v) || v == 95 }
        guard let p = Unicode.Scalar(v)?.properties else { return false }
        return p.isAlphabetic || p.numericType == .decimal || [.nonspacingMark, .spacingMark, .enclosingMark, .connectorPunctuation].contains(p.generalCategory)
    }
    fileprivate static func isLineEnd(_ v: UInt32) -> Bool { (10...13).contains(v) || v == 0x85 || v == 0x2028 || v == 0x2029 }
}

private struct Parser {
    let s: [Unicode.Scalar], ignoresCase: Bool
    var at = 0, count = 0, deepest = 0, names: [String: Int] = [:]
    typealias Node = TextPattern.Node
    typealias Test = TextPattern.Test
    init(s: [Unicode.Scalar], ignoresCase: Bool) { (self.s, self.ignoresCase) = (s, ignoresCase) }

    var next: Unicode.Scalar? { at < s.count ? s[at] : nil }
    mutating func eat(_ text: String) -> Bool {
        let t = Array(text.unicodeScalars)
        guard at + t.count <= s.count, Array(s[at..<at + t.count]) == t else { return false }
        at += t.count
        return true
    }
    mutating func take() throws -> Unicode.Scalar { guard let c = next else { throw TextPattern.Invalid() }; at += 1; return c }

    mutating func branches() throws -> [[Node]] {
        var out = [try sequence()]
        while eat("|") { out.append(try sequence()) }
        return out
    }
    mutating func sequence() throws -> [Node] {
        var out: [Node] = []
        while let c = next, c != "|", c != ")" { out.append(try repeated(try atom())) }
        return out
    }
    mutating func number() -> Int? {
        var n: Int?
        while let c = next, let d = c.properties.numericValue, c.isASCII { n = min((n ?? 0) * 10 + Int(d), 100_000); at += 1 }
        return n
    }
    mutating func repeated(_ node: Node) throws -> Node {
        var node = node
        while let c = next {
            var low = 0, high = Int.max
            switch c {
            case "*": at += 1
            case "+": at += 1; low = 1
            case "?": at += 1; high = 1
            case "{":
                at += 1
                guard let a = number() else { throw TextPattern.Invalid() }
                (low, high) = (a, a)
                if eat(",") { high = number() ?? .max }
                guard eat("}"), low <= high else { throw TextPattern.Invalid() }
            default: return node
            }
            switch node { case .start, .end, .edge: throw TextPattern.Invalid(); default: break }
            node = .more(node, low, high, eat("?") ? .lazy : eat("+") ? .possessive : .greedy)
        }
        return node
    }
    mutating func atom() throws -> Node {
        let c = try take()
        switch c {
        case ".": return .one { !TextPattern.isLineEnd($0) }
        case "^": return .start
        case "$": return .end
        case "[": return .one(try set())
        case "*", "+", "?", "{", ")": throw TextPattern.Invalid()
        case "(":
            let node: Node
            if eat("?:") { node = .group(try branches(), nil) }
            else if eat("?=") { node = .look(try branches(), isAhead: true, isWanted: true) }
            else if eat("?!") { node = .look(try branches(), isAhead: true, isWanted: false) }
            else if eat("?<=") { node = .look(try branches(), isAhead: false, isWanted: true) }
            else if eat("?<!") { node = .look(try branches(), isAhead: false, isWanted: false) }
            else {
                count += 1
                let n = count
                if eat("?<") {
                    var name = ""
                    while let c = next, c != ">" { name.unicodeScalars.append(c); at += 1 }
                    guard eat(">"), let c = name.first, c.isLetter, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { throw TextPattern.Invalid() }
                    names[name] = n
                } else if next == "?" { throw TextPattern.Invalid() }
                node = .group(try branches(), n)
            }
            guard eat(")") else { throw TextPattern.Invalid() }
            return node
        case "\\":
            switch next {
            case "b": at += 1; return .edge(true)
            case "B": at += 1; return .edge(false)
            case "A": at += 1; return .look([[.one { _ in true }]], isAhead: false, isWanted: false)
            case "z", "Z": at += 1; return .look([[.one { _ in true }]], isAhead: true, isWanted: false)
            // 回车加换行算一处
            case "R": at += 1; return .group([[.one { $0 == 13 }, .one { $0 == 10 }], [.one(TextPattern.isLineEnd)]], nil)
            case "k":
                at += 1
                guard eat("<") else { throw TextPattern.Invalid() }
                var name = ""
                while let c = next, c != ">" { name.unicodeScalars.append(c); at += 1 }
                guard eat(">"), let n = names[name] else { throw TextPattern.Invalid() }
                return .back(n)
            case let d? where ("1"..."9").contains(d): let n = number()!; deepest = max(deepest, n); return .back(n)
            default: return .one(try escape().test)
            }
        default: return .one(same(c))
        }
    }
    func same(_ c: Unicode.Scalar) -> Test {
        guard ignoresCase else { return { $0 == c.value } }
        let wanted = Self.folded(c.value)
        return { Self.folded($0) == wanted }
    }
    static func folded(_ v: UInt32) -> UInt32 {
        if v < 128 { return (65...90).contains(v) ? v + 32 : v }
        guard let s = Unicode.Scalar(v)?.properties.lowercaseMapping.unicodeScalars, s.count == 1 else { return v }
        return s.first!.value
    }
    /// 反斜杠后面的部分。single 是只代表一个字时的那个字，方括号里可以拿来写范围
    mutating func escape() throws -> (test: Test, single: Unicode.Scalar?) {
        let c = try take()
        func not(_ t: @escaping Test) -> Test { { !t($0) } }
        let digit: Test = { v in v < 128 ? (48...57).contains(v) : Unicode.Scalar(v)?.properties.numericType == .decimal }
        let space: Test = { v in v == 32 || (9...13).contains(v) || v == 0x85 || v >= 128 && Unicode.Scalar(v)?.properties.isWhitespace == true }
        func one(_ v: Unicode.Scalar) -> (Test, Unicode.Scalar?) { (same(v), v) }
        switch c {
        case "d": return (digit, nil)
        case "D": return (not(digit), nil)
        case "s": return (space, nil)
        case "S": return (not(space), nil)
        case "w": return (TextPattern.isWord, nil)
        case "W": return (not(TextPattern.isWord), nil)
        case "h": return ({ $0 == 9 || $0 == 32 || $0 >= 128 && Unicode.Scalar($0)?.properties.generalCategory == .spaceSeparator }, nil)
        case "n": return one("\n")
        case "t": return one("\t")
        case "r": return one("\r")
        case "f": return one("\u{0C}")
        case "v": return ({ TextPattern.isLineEnd($0) }, nil)
        case "a": return one("\u{07}")
        case "e": return one("\u{1B}")
        case "x", "u":
            var digits = ""
            if c == "x", eat("{") { while let d = next, d != "}" { digits.unicodeScalars.append(d); at += 1 }; guard eat("}") else { throw TextPattern.Invalid() } }
            else { for _ in 0..<(c == "x" ? 2 : 4) { digits.unicodeScalars.append(try take()) } }
            guard let v = UInt32(digits, radix: 16), let s = Unicode.Scalar(v) else { throw TextPattern.Invalid() }
            return one(s)
        case "p", "P":
            guard eat("{") else { throw TextPattern.Invalid() }
            var name = ""
            while let d = next, d != "}" { name.unicodeScalars.append(d); at += 1 }
            guard eat("}") else { throw TextPattern.Invalid() }
            var isNot = c == "P"
            if name.first == "^" { isNot.toggle(); name.removeFirst() }
            let test = try property(name)
            return (isNot ? not(test) : test, nil)
        default:
            // 没有特别意思的字母就是它自己，和 NSRegularExpression 一样
            guard !("0"..."9").contains(c) else { throw TextPattern.Invalid() }
            return one(c)
        }
    }
    func property(_ name: String) throws -> Test {
        typealias G = Unicode.GeneralCategory
        let groups: [String: [G]] = [
            "L": [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter], "Lu": [.uppercaseLetter], "Ll": [.lowercaseLetter], "Lt": [.titlecaseLetter], "Lm": [.modifierLetter], "Lo": [.otherLetter],
            "M": [.nonspacingMark, .spacingMark, .enclosingMark], "Mn": [.nonspacingMark], "N": [.decimalNumber, .letterNumber, .otherNumber], "Nd": [.decimalNumber], "Nl": [.letterNumber], "No": [.otherNumber],
            "P": [.connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation],
            "Pc": [.connectorPunctuation], "Pd": [.dashPunctuation], "Ps": [.openPunctuation], "Pe": [.closePunctuation], "Pi": [.initialPunctuation], "Pf": [.finalPunctuation], "Po": [.otherPunctuation],
            "S": [.mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol], "Sm": [.mathSymbol], "Sc": [.currencySymbol], "Sk": [.modifierSymbol], "So": [.otherSymbol],
            "Z": [.spaceSeparator, .lineSeparator, .paragraphSeparator], "Zs": [.spaceSeparator], "C": [.control, .format, .surrogate, .privateUse, .unassigned], "Cc": [.control],
        ]
        if let set = groups[name] { return { v in Unicode.Scalar(v).map { set.contains($0.properties.generalCategory) } ?? false } }
        switch name.lowercased().filter({ $0 != "_" && $0 != " " }) {
        case "han", "script=han", "ishan", "ideographic": return { v in Unicode.Scalar(v)?.properties.isIdeographic == true || v == 0x3005 || v == 0x3007 || (0x2E80...0x2FD5).contains(v) }
        case "alphabetic", "alpha", "letter": return { Unicode.Scalar($0)?.properties.isAlphabetic == true }
        case "uppercase", "upper": return { Unicode.Scalar($0)?.properties.isUppercase == true }
        case "lowercase", "lower": return { Unicode.Scalar($0)?.properties.isLowercase == true }
        case "greek", "script=greek": return { (0x370...0x3FF).contains($0) || (0x1F00...0x1FFF).contains($0) }
        case "latin", "script=latin": return { v in Unicode.Scalar(v)?.properties.isAlphabetic == true && (v < 0x250 || (0x1E00...0x1EFF).contains(v) || (0xFF21...0xFF5A).contains(v)) }
        default: throw TextPattern.Invalid()
        }
    }
    /// 方括号，[ 已经读掉
    mutating func set() throws -> Test {
        let isNot = eat("^")
        var tests: [Test] = [], isFirst = true
        while true {
            guard let c = next else { throw TextPattern.Invalid() }
            if c == "]", !isFirst { at += 1; break }
            isFirst = false
            if c == "[" { at += 1; tests.append(try set()); continue }
            if eat("&&") {
                // 两边都要有
                guard eat("[") else { throw TextPattern.Invalid() }
                let left = tests, right = try set()
                tests = [{ v in left.contains { $0(v) } && right(v) }]
                continue
            }
            var single: Unicode.Scalar? = c, test: Test
            at += 1
            if c == "\\" { (test, single) = try escape() } else { test = same(c) }
            if next == "-", at + 1 < s.count, s[at + 1] != "]", let low = single {
                at += 1
                var high: Unicode.Scalar? = try take()
                if high == "\\" { high = try escape().single }
                guard let high, low <= high else { throw TextPattern.Invalid() }
                let range = low.value...high.value
                if ignoresCase {
                    test = { v in range.contains(v) || range.contains(Self.folded(v)) || Unicode.Scalar(v).flatMap { $0.properties.uppercaseMapping.unicodeScalars.first }.map { range.contains($0.value) } ?? false }
                } else { test = { range.contains($0) } }
            }
            tests.append(test)
        }
        let all = tests
        return isNot ? { v in !all.contains { $0(v) } } : { v in all.contains { $0(v) } }
    }
}

/// 回溯匹配。整段文字共用一个步数上限，用完就当后面没有了，写得很糟的式子也不会卡死
private struct Runner {
    typealias Node = TextPattern.Node
    let s: [UInt32], offsets: [Int], isMultiline: Bool
    var groups: [Range<Int>?], steps: Int
    init(_ text: String, count: Int, isMultiline: Bool) {
        s = text.unicodeScalars.map(\.value)
        var n = 0, all = [0]
        for v in s { n += v > 0xFFFF ? 2 : 1; all.append(n) }
        (offsets, self.isMultiline) = (all, isMultiline)
        groups = Array(repeating: nil, count: count)
        steps = 2_000_000 + 200 * s.count
    }

    mutating func match(_ root: Node, _ at: Int) -> Bool {
        for i in groups.indices { groups[i] = nil }
        return go(root, at) { _, _ in true }
    }

    typealias Then = (inout Runner, Int) -> Bool
    mutating func list(_ nodes: ArraySlice<Node>, _ at: Int, _ then: Then) -> Bool {
        guard let first = nodes.first else { return then(&self, at) }
        if case .one(let test) = first { return at < s.count && test(s[at]) && list(nodes.dropFirst(), at + 1, then) }
        return go(first, at) { $0.list(nodes.dropFirst(), $1, then) }
    }
    func isStart(_ at: Int) -> Bool { at == 0 || isMultiline && TextPattern.isLineEnd(s[at - 1]) && at < s.count && !(s[at - 1] == 13 && s[at] == 10) }
    func isEnd(_ at: Int) -> Bool {
        if at == s.count { return true }
        guard TextPattern.isLineEnd(s[at]), !(at > 0 && s[at - 1] == 13 && s[at] == 10) else { return false }
        return isMultiline || at == s.count - 1 || at == s.count - 2 && s[at] == 13 && s[at + 1] == 10
    }

    mutating func go(_ node: Node, _ at: Int, _ then: Then) -> Bool {
        steps -= 1
        guard steps > 0 else { return false }
        switch node {
        case .one(let test): return at < s.count && test(s[at]) && then(&self, at + 1)
        case .start: return isStart(at) && then(&self, at)
        case .end: return isEnd(at) && then(&self, at)
        case .edge(let isWanted):
            let a = at > 0 && TextPattern.isWord(s[at - 1]), b = at < s.count && TextPattern.isWord(s[at])
            return (a != b) == isWanted && then(&self, at)
        case .back(let n):
            guard n < groups.count, let r = groups[n], at + r.count <= s.count, s[r] == s[at..<at + r.count] else { return false }
            return then(&self, at + r.count)
        case .group(let branches, let n):
            for branch in branches {
                let old = n.map { groups[$0] } ?? nil
                if list(branch[...], at, { me, end in
                    guard let n else { return then(&me, end) }
                    let was = me.groups[n]
                    me.groups[n] = at..<end
                    if then(&me, end) { return true }
                    me.groups[n] = was
                    return false
                }) { return true }
                if let n { groups[n] = old }
            }
            return false
        case .look(let branches, let isAhead, let isWanted):
            let old = groups
            var isFound = false
            for start in isAhead ? [at] : Array((0...at).reversed()) where !isFound {
                isFound = branches.contains { branch in list(branch[...], start) { _, end in isAhead || end == at } }
            }
            if isFound != isWanted { groups = old; return false }
            if !isWanted { groups = old }
            if then(&self, at) { return true }
            groups = old
            return false
        case .more(let inner, let low, let high, let mode):
            // 只重复一个字的最常见，不用递归
            if case .one(let test) = inner {
                var n = 0
                if mode == .lazy {
                    while n < low { guard at + n < s.count, test(s[at + n]) else { return false }; n += 1 }
                    while true {
                        if then(&self, at + n) { return true }
                        guard n < high, at + n < s.count, test(s[at + n]) else { return false }
                        n += 1
                    }
                }
                while n < high, at + n < s.count, test(s[at + n]) { n += 1 }
                if mode == .possessive { return n >= low && then(&self, at + n) }
                while n >= low { if then(&self, at + n) { return true }; n -= 1; steps -= 1; if steps <= 0 { return false } }
                return false
            }
            if mode == .possessive {
                var end = at, n = 0
                while n < high {
                    var stop = end
                    guard go(inner, end, { _, e in stop = e; return true }) else { break }
                    n += 1
                    if stop == end { n = max(n, low); break }
                    end = stop
                }
                return n >= low && then(&self, end)
            }
            return loop(inner, low, high, mode == .lazy, 0, at, then)
        }
    }
    mutating func loop(_ inner: Node, _ low: Int, _ high: Int, _ isLazy: Bool, _ n: Int, _ at: Int, _ then: Then) -> Bool {
        if isLazy, n >= low, then(&self, at) { return true }
        if n < high, go(inner, at, { me, end in
            // 空转一圈不再继续
            if end == at, n >= low { return false }
            return me.loop(inner, low, high, isLazy, n + 1, end, then)
        }) { return true }
        return !isLazy && n >= low && then(&self, at)
    }
}

public extension TextPattern {
    /// 每一处换成新的文字，groups 是各分组的内容
    func replacing(in text: String, _ new: (_ groups: [String?]) -> String) -> String {
        var out = "", from = 0
        for match in matches(in: text) {
            out += text.part(from..<match.range.lowerBound) + new(match.groups.map { $0.map(text.part) })
            from = match.range.upperBound
        }
        return out + text.part(from..<text.utf16.count)
    }
}
public extension String {
    /// 按 UTF-16 位置取一段
    func part(_ r: Range<Int>) -> String {
        let a = utf16.index(startIndex, offsetBy: r.lowerBound), b = utf16.index(a, offsetBy: r.count)
        return String(self[a..<b])
    }
}

public extension String {
    /// UTF-16 位置换成下标；落在一个字中间时为 nil
    func characters(_ r: Range<Int>) -> Range<Index>? {
        let a = utf16.index(startIndex, offsetBy: r.lowerBound), b = utf16.index(a, offsetBy: r.count)
        guard a.samePosition(in: unicodeScalars) != nil, b.samePosition(in: unicodeScalars) != nil else { return nil }
        return a..<b
    }
}
