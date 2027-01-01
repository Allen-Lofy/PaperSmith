import CoreBase
/// 拼 XML 用的几个小函数。
enum Xml {
    static func escape(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            // XML 里不允许的控制字符
            case _ where u.value < 0x20 && u != "\t" && u != "\n": continue
            case "\u{FFFE}", "\u{FFFF}": continue
            default: out.unicodeScalars.append(u)
            }
        }
        return out
    }

    /// <name a="b">inner</name>；inner 为 nil 时自己闭合
    static func tag(_ name: String, _ attributes: KeyValuePairs<String, Any> = [:], _ inner: String? = nil) -> String {
        let list = attributes.map { " \($0.key)=\"\(escape("\($0.value)"))\"" }.joined()
        return inner.map { "<\(name)\(list)>\($0)</\(name)>" } ?? "<\(name)\(list)/>"
    }

    /// 只有 w:val 的标签
    static func value(_ name: String, _ v: Any) -> String { tag(name, [(name.hasPrefix("m:") ? "m:val" : "w:val"): v]) }

    static func twips(points: Double) -> Int { Int((points * 20).rounded()) }
    static func twips(mm: Double) -> Int { twips(points: mm * 72 / 25.4) }
}

/// 读进来的 XML。名字带前缀，例如 w:p。
final class XmlNode {
    let name: String
    let attributes: [String: String]
    private(set) var children: [XmlNode] = []
    fileprivate(set) var text = ""

    init(_ name: String, _ attributes: [String: String] = [:]) { (self.name, self.attributes) = (name, attributes) }

    subscript(_ name: String) -> XmlNode? { children.first { $0.name == name } }
    /// w:val 或 m:val
    var value: String? { attributes["w:val"] ?? attributes["m:val"] }
    func all(_ name: String) -> [XmlNode] { children.filter { $0.name == name } }
    /// 任意深度的第一个
    func find(_ name: String) -> XmlNode? {
        for child in children {
            if child.name == name { return child }
            if let found = child.find(name) { return found }
        }
        return nil
    }
    /// 开关：没写值算开
    func isOn(_ name: String) -> Bool? { self[name].map { !["0", "false", "off", "none"].contains($0.value ?? "1") } }

    /// 正常文件不会嵌套这么深
    private static let depth = 400

    func add(_ child: XmlNode) { children.append(child) }
    /// 换个名字当作一组，内容不变
    static func group(_ node: XmlNode) -> XmlNode { let new = XmlNode("g", node.attributes); new.children = node.children; return new }

    /// 只认 Word、SVG 文件里会有的写法：元素、属性、文字、CDATA；说明、注释跳过，不读外部实体。写错的返回 nil
    static func parse(_ data: Data) -> XmlNode? {
        guard let bytes = utf8(data) else { return nil }
        let s = bytes[...]
        var at = s.startIndex, root: XmlNode?, stack: [XmlNode] = []
        func find(_ text: String, from: Int) -> Int? {
            let t = Array(text.utf8)
            var i = from
            while i + t.count <= s.endIndex { if s[i] == t[0], s[i..<i + t.count].elementsEqual(t) { return i }; i += 1 }
            return nil
        }
        func isSpace(_ b: UInt8) -> Bool { b == 32 || b == 9 || b == 10 || b == 13 }
        // 只有这几种标签里的文字有用，其余是排版用的空白
        func note(_ text: String) {
            guard let last = stack.last, ["w:t", "m:t", "w:instrText", "wp:posOffset", "wp:align", "text", "tspan"].contains(last.name) else { return }
            last.text += text
        }
        while at < s.endIndex {
            if s[at] != UInt8(ascii: "<") {
                let end = s[at...].firstIndex(of: UInt8(ascii: "<")) ?? s.endIndex
                guard let text = unescape(s[at..<end], isAttribute: false) else { return nil }
                if stack.isEmpty { guard s[at..<end].allSatisfy(isSpace) else { return nil } } else { note(text) }
                at = end
                continue
            }
            guard at + 1 < s.endIndex else { return nil }
            switch s[at + 1] {
            case UInt8(ascii: "?"):
                guard let end = find("?>", from: at) else { return nil }
                at = end + 2
            case UInt8(ascii: "!"):
                if s[at...].starts(with: "<!--".utf8) { guard let end = find("-->", from: at + 4) else { return nil }; at = end + 3 }
                else if s[at...].starts(with: "<![CDATA[".utf8) {
                    guard let end = find("]]>", from: at + 9), !stack.isEmpty else { return nil }
                    note(String(decoding: s[at + 9..<end], as: UTF8.self))
                    at = end + 3
                } else {
                    // DOCTYPE，里面可以有一对方括号
                    var isInside = false
                    while at < s.endIndex, isInside || s[at] != UInt8(ascii: ">") { if s[at] == UInt8(ascii: "[") { isInside = true }; if s[at] == UInt8(ascii: "]") { isInside = false }; at += 1 }
                    at += 1
                }
            case UInt8(ascii: "/"):
                guard let end = s[at...].firstIndex(of: UInt8(ascii: ">")), let last = stack.popLast(),
                      String(decoding: s[at + 2..<end], as: UTF8.self).trimmed() == last.name else { return nil }
                at = end + 1
            default:
                var i = at + 1
                func word() -> String {
                    let from = i
                    while i < s.endIndex, !isSpace(s[i]), ![UInt8(ascii: ">"), UInt8(ascii: "/"), UInt8(ascii: "=")].contains(s[i]) { i += 1 }
                    return String(decoding: s[from..<i], as: UTF8.self)
                }
                let name = word()
                var attributes: [String: String] = [:]
                guard !name.isEmpty, stack.count < depth, root == nil || !stack.isEmpty else { return nil }
                while i < s.endIndex, s[i] != UInt8(ascii: ">"), s[i] != UInt8(ascii: "/") {
                    if isSpace(s[i]) { i += 1; continue }
                    let key = word()
                    while i < s.endIndex, isSpace(s[i]) { i += 1 }
                    guard !key.isEmpty, i < s.endIndex, s[i] == UInt8(ascii: "=") else { return nil }
                    i += 1
                    while i < s.endIndex, isSpace(s[i]) { i += 1 }
                    guard i < s.endIndex, s[i] == UInt8(ascii: "\"") || s[i] == UInt8(ascii: "'"), let end = s[(i + 1)...].firstIndex(of: s[i]),
                          let value = unescape(s[i + 1..<end], isAttribute: true) else { return nil }
                    attributes[key] = value
                    i = end + 1
                }
                guard i < s.endIndex else { return nil }
                let node = XmlNode(name, attributes)
                if let last = stack.last { last.children.append(node) } else { root = node }
                if s[i] == UInt8(ascii: "/") { i += 1; guard i < s.endIndex, s[i] == UInt8(ascii: ">") else { return nil } } else { stack.append(node) }
                at = i + 1
            }
        }
        return stack.isEmpty ? root : nil
    }

    /// Word 写 UTF-8，别的程序可能写 UTF-16
    private static func utf8(_ data: Data) -> [UInt8]? {
        let b = [UInt8](data)
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { return Array(b[3...]) }
        guard b.starts(with: [0xFF, 0xFE]) || b.starts(with: [0xFE, 0xFF]), b.count % 2 == 0 else { return b }
        let isLittle = b[0] == 0xFF
        return Array(String(decoding: stride(from: 2, to: b.count, by: 2).map { UInt16(b[$0 + (isLittle ? 1 : 0)]) << 8 | UInt16(b[$0 + (isLittle ? 0 : 1)]) }, as: UTF16.self).utf8)
    }

    /// 换掉 &lt; 这类写法，换行统一成 \n；属性里的换行、制表符算空格
    private static func unescape(_ s: ArraySlice<UInt8>, isAttribute: Bool) -> String? {
        guard s.contains(where: { $0 == UInt8(ascii: "&") || $0 == 13 || isAttribute && ($0 == 10 || $0 == 9) }) else { return String(decoding: s, as: UTF8.self) }
        var out: [UInt8] = [], i = s.startIndex
        while i < s.endIndex {
            let b = s[i]
            if b == 13 { out.append(isAttribute ? 32 : 10); i += i + 1 < s.endIndex && s[i + 1] == 10 ? 2 : 1; continue }
            if isAttribute, b == 10 || b == 9 { out.append(32); i += 1; continue }
            guard b == UInt8(ascii: "&") else { out.append(b); i += 1; continue }
            guard let end = s[i...].firstIndex(of: UInt8(ascii: ";")) else { return nil }
            let name = String(decoding: s[i + 1..<end], as: UTF8.self)
            if let known = ["lt": "<", "gt": ">", "amp": "&", "quot": "\"", "apos": "'"][name] { out += Array(known.utf8) }
            else if name.hasPrefix("#"), let v = name.hasPrefix("#x") ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst()), let c = Unicode.Scalar(v) { out += Array(String(Character(c)).utf8) }
            else { return nil }
            i = end + 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
