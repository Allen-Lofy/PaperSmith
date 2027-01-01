// 编 Windows 版时顶替系统的 Foundation，只给几何内核用。内核从 GeoSketch 原样复制，不能改它的 import。
// 精简基础库和几何类型用 CoreBase 的，这里只补内核用到而那边没有的。抄自 GeoSketch 的 web/Shims/Foundation，去掉用不着的
@_exported import CoreBase

public typealias NSLock = Lock

extension Error { public var localizedDescription: String { (self as? any LocalizedError)?.errorDescription ?? "\(self)" } }

public struct CharacterSet: Sendable {
    let has: @Sendable (Character) -> Bool
    public static let whitespaces = CharacterSet { $0.isWhitespace && !$0.isNewline }
    public static let whitespacesAndNewlines = CharacterSet { $0.isWhitespace }
    public static let newlines = CharacterSet { $0.isNewline }
    public init(charactersIn s: String) { let all = Set(s); has = { all.contains($0) } }
    init(_ has: @escaping @Sendable (Character) -> Bool) { self.has = has }
}
extension StringProtocol {
    public func trimmingCharacters(in s: CharacterSet) -> String { trimmed(s.has) }
    public func components(separatedBy s: CharacterSet) -> [String] { String(self).split(omittingEmptySubsequences: false, whereSeparator: s.has).map(String.init) }
    public func components(separatedBy p: String) -> [String] { pieces(between: p) }
    public func replacingOccurrences(of p: String, with q: String) -> String { swapping(p, for: q) }
    public func range(of p: String, range r: Range<Index>? = nil) -> Range<Index>? { self[r ?? startIndex..<endIndex].firstRange(of: p) }
}

extension String {
    public init(format f: String, _ a: any CVarArg...) {
        var b = [CChar](repeating: 0, count: 1024)
        let room = b.count, n = Int(withVaList(a) { vsnprintf(&b, room, f, $0) })
        self = String(decoding: b[0..<Swift.max(0, Swift.min(n, room - 1))].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

public struct NSRange { public init(_ r: PartialRangeFrom<String.Index>, in s: String) {} }
/// 只支持“全文替换”这一种用法
public struct NSRegularExpression {
    private let pattern: TextPattern
    public init(pattern: String) throws { self.pattern = try TextPattern(pattern) }
    public func stringByReplacingMatches(in t: String, range: NSRange, withTemplate template: String) -> String {
        let units = Array(t.utf16)
        var out: [UInt16] = [], at = 0
        for m in pattern.matches(in: t) {
            var s = template
            for i in 1..<Swift.max(m.groups.count, 1) { s = s.swapping("$\(i)", for: m.groups[i].map { String(decoding: units[$0], as: UTF16.self) } ?? "") }
            out += units[at..<m.range.lowerBound] + Array(s.utf16)
            at = m.range.upperBound
        }
        return String(decoding: out + units[at...], as: UTF16.self)
    }
}
