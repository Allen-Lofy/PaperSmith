import CoreBase

/// 一次扫描，组的末尾和二进制长度先核对，再解释正文。
struct RtfTokens {
    enum Token {
        case group(end: Int), control(String, Int?), bytes(Range<Int>), byte(UInt8), binary(Range<Int>)
    }
    struct Head { var name: String; var value: Int?; var first: Int; var optional: Bool }
    let bytes: [UInt8], tokens: [Token]

    init(_ data: Data) throws {
        guard data.count <= Rtf.limit else { throw Rtf.Failure.tooLarge }
        let bytes = Array(data)
        var tokens: [Token] = [], stack: [Int] = [], i = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0, closed = false
        func letter(_ b: UInt8) -> Bool { (65...90).contains(b) || (97...122).contains(b) }
        func digit(_ b: UInt8) -> Bool { (48...57).contains(b) }
        while i < bytes.count {
            let b = bytes[i]
            i += 1
            if [10, 13].contains(b) || (stack.isEmpty && [0, 9, 32].contains(b)) { continue }
            guard !closed, tokens.count < 300_000 else { throw Rtf.Failure.damaged }
            if b == 123 {
                guard stack.count < 96 else { throw Rtf.Failure.tooLarge }
                stack.append(tokens.count)
                tokens.append(.group(end: 0))
                continue
            }
            guard let top = stack.last else { throw Rtf.Failure.damaged }
            if b == 125 {
                stack.removeLast()
                tokens[top] = .group(end: tokens.count)
                closed = stack.isEmpty
            } else if b == 92 {
                guard i < bytes.count else { throw Rtf.Failure.damaged }
                let start = i, c = bytes[i]
                i += 1
                if letter(c) {
                    while i < bytes.count, letter(bytes[i]) { i += 1 }
                    guard i - start <= 40 else { throw Rtf.Failure.damaged }
                    let name = String(decoding: bytes[start..<i], as: UTF8.self)
                    let negative = i + 1 < bytes.count && bytes[i] == 45 && digit(bytes[i + 1])
                    if negative { i += 1 }
                    let digits = i
                    var n = 0
                    while i < bytes.count, digit(bytes[i]) {
                        let digit = Int(bytes[i] - 48)
                        guard i - digits < 10, n <= (2_147_483_647 - digit) / 10 else { throw Rtf.Failure.damaged }
                        n = n * 10 + digit
                        i += 1
                    }
                    let value = i == digits ? nil : negative ? -n : n
                    if i < bytes.count, bytes[i] == 32 { i += 1 }
                    if name == "bin" {
                        guard let n = value, n >= 0, n <= bytes.count - i else { throw Rtf.Failure.damaged }
                        guard n <= Rtf.blobLimit else { throw Rtf.Failure.tooLarge }
                        tokens.append(.binary(i..<i + n))
                        i += n
                    } else { tokens.append(.control(name, value)) }
                } else if c == 39 {
                    guard i + 1 < bytes.count, let a = Self.hex(bytes[i]), let b = Self.hex(bytes[i + 1]) else { throw Rtf.Failure.damaged }
                    tokens.append(.byte(a << 4 | b))
                    i += 2
                } else if [92, 123, 125].contains(c) { tokens.append(.byte(c)) }
                else if c == 10 || c == 13 {
                    if c == 13, i < bytes.count, bytes[i] == 10 { i += 1 }
                    tokens.append(.control("par", nil))
                } else { tokens.append(.control(String(Unicode.Scalar(c)), nil)) }
            } else {
                let start = i - 1
                while i < bytes.count, bytes[i] != 123, bytes[i] != 125, bytes[i] != 92, bytes[i] != 10, bytes[i] != 13 { i += 1 }
                tokens.append(.bytes(start..<i))
            }
        }
        guard closed, tokens.count > 1, case .control("rtf", 1) = tokens[1] else { throw Rtf.Failure.damaged }
        (self.bytes, self.tokens) = (bytes, tokens)
    }

    func head(_ range: Range<Int>) -> Head {
        var first = range.lowerBound, optional = false
        if first < range.upperBound, case .control("*", _) = tokens[first] { optional = true; first += 1 }
        if first < range.upperBound, case .control(let name, let value) = tokens[first] {
            return Head(name: name, value: value, first: first + 1, optional: optional)
        }
        return Head(name: "", value: nil, first: first, optional: optional)
    }

    func groups(_ range: Range<Int>) -> [(Head, Range<Int>)] {
        var out: [(Head, Range<Int>)] = [], i = range.lowerBound
        while i < range.upperBound {
            if case .group(let end) = tokens[i] {
                let head = head(i + 1..<end)
                out.append((head, head.first..<end))
                i = end
            } else { i += 1 }
        }
        return out
    }

    static func hex(_ b: UInt8) -> UInt8? {
        switch b {
        case 48...57: b - 48
        case 65...70: b - 55
        case 97...102: b - 87
        default: nil
        }
    }
}
