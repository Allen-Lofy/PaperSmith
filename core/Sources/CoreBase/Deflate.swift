// deflate 压缩和解压，读写 .docx 用。取自 GeoSketch 网页版（同一作者）

public enum Deflate {
    /// size 是解开以后应有的长度，对不上返回 nil
    public static func unpack(_ s: ArraySlice<UInt8>, size: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: size)
        let isDone = s.withUnsafeBufferPointer { from in out.withUnsafeMutableBufferPointer { to -> Bool in
            guard let a = from.baseAddress, let b = to.baseAddress else { return false }
            var z = Inflate(src: a, n: from.count, dst: b, cap: size)
            return z.run() && z.out == size
        } }
        return isDone ? out : nil
    }

    /// LZ77 加固定的哈夫曼表
    /// 只写数据，不带 zlib 的头尾
    public static func pack(_ s: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], bits: UInt64 = 0, held: UInt64 = 0
        out.reserveCapacity(s.count / 3 + 64)
        func put(_ v: Int, _ n: Int) {
            bits |= UInt64(v) << held; held += UInt64(n)
            while held >= 8 { out.append(UInt8(truncatingIfNeeded: bits)); bits >>= 8; held -= 8 }
        }
        /// 哈夫曼码从高位写起
        func code(_ v: Int, _ n: Int) { var r = 0; for i in 0..<n where v >> i & 1 == 1 { r |= 1 << (n - 1 - i) }; put(r, n) }
        func symbol(_ v: Int) {
            switch v {
            case ..<144: code(0x30 + v, 8)
            case ..<256: code(0x190 + v - 144, 9)
            case ..<280: code(v - 256, 7)
            default: code(0xC0 + v - 280, 8)
            }
        }
        put(1, 1); put(1, 2)
        let n = s.count
        var head = [Int32](repeating: -1, count: 1 << 15), before = [Int32](repeating: -1, count: 1 << 15)
        s.withUnsafeBufferPointer { s in
            func hash(_ i: Int) -> Int { (Int(s[i]) << 10 ^ Int(s[i + 1]) << 5 ^ Int(s[i + 2])) & 0x7FFF }
            func note(_ i: Int) { guard i + 2 < n else { return }; let h = hash(i); before[i & 0x7FFF] = head[h]; head[h] = Int32(i) }
            var i = 0
            while i < n {
                var best = 0, away = 0
                if i + 2 < n {
                    var at = Int(head[hash(i)]), tries = 32
                    let most = min(258, n - i)
                    while at >= 0, i - at <= 32768, tries > 0 {
                        var l = 0
                        while l < most, s[at + l] == s[i + l] { l += 1 }
                        if l > best { best = l; away = i - at; if l == most { break } }
                        let next = Int(before[at & 0x7FFF])
                        if next >= at { break }     // 这一格已经换成更新的了
                        at = next; tries -= 1
                    }
                }
                guard best >= 3 else { symbol(Int(s[i])); note(i); i += 1; continue }
                var k = lengths.count - 1
                while lengths[k].base > best { k -= 1 }
                symbol(257 + k); put(best - lengths[k].base, lengths[k].extra)
                var d = distances.count - 1
                while distances[d].base > away { d -= 1 }
                code(d, 5); put(away - distances[d].base, distances[d].extra)
                for j in 0..<best { note(i + j) }
                i += best
            }
        }
        symbol(256)
        if held > 0 { put(0, 8 - Int(held)) }
        return out
    }

    private static let lengths: [(base: Int, extra: Int)] = {
        var v: [(Int, Int)] = [], b = 3
        for k in 0..<28 { let e = k < 8 ? 0 : k / 4 - 1; v.append((b, e)); b += 1 << e }
        return v + [(258, 0)]
    }()
    private static let distances: [(base: Int, extra: Int)] = {
        var v: [(Int, Int)] = [], b = 1
        for k in 0..<30 { let e = k < 4 ? 0 : k / 2 - 1; v.append((b, e)); b += 1 << e }
        return v
    }()
}

private struct Huffman {
    var count = [Int](repeating: 0, count: 16), symbol: [Int] = []
    init(_ lengths: [Int]) {
        for l in lengths { count[l] += 1 }
        count[0] = 0
        var offs = [Int](repeating: 0, count: 17)
        for i in 1..<16 { offs[i + 1] = offs[i] + count[i] }
        symbol = [Int](repeating: 0, count: lengths.count)
        for (s, l) in lengths.enumerated() where l > 0 { symbol[offs[l]] = s; offs[l] += 1 }
    }
}
private struct Inflate {
    let src: UnsafePointer<UInt8>, n: Int, dst: UnsafeMutablePointer<UInt8>, cap: Int
    var i = 0, out = 0, bit: UInt32 = 0, have = 0, bad = false
    init(src: UnsafePointer<UInt8>, n: Int, dst: UnsafeMutablePointer<UInt8>, cap: Int) { self.src = src; self.n = n; self.dst = dst; self.cap = cap }

    mutating func bits(_ k: Int) -> Int {
        while have < k {
            guard i < n else { bad = true; return 0 }
            bit |= UInt32(src[i]) << UInt32(have); i += 1; have += 8
        }
        let v = k == 0 ? 0 : Int(bit & ((1 << UInt32(k)) - 1))
        bit >>= UInt32(k); have -= k
        return v
    }
    mutating func decode(_ h: Huffman) -> Int {
        var code = 0, first = 0, index = 0
        for l in 1..<16 {
            code |= bits(1)
            if bad { return 0 }
            let c = h.count[l]
            if code - c < first { return h.symbol[index + code - first] }
            index += c; first = (first + c) << 1; code <<= 1
        }
        bad = true
        return 0
    }
    static let lenBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lenExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    mutating func codes(_ l: Huffman, _ d: Huffman) {
        while !bad {
            let s = decode(l)
            if bad || s == 256 { return }
            if s < 256 { guard out < cap else { bad = true; return }; dst[out] = UInt8(s); out += 1; continue }
            guard s - 257 < 29 else { bad = true; return }
            let len = Self.lenBase[s - 257] + bits(Self.lenExtra[s - 257]), ds = decode(d)
            guard !bad, ds < 30 else { bad = true; return }
            let dist = Self.distBase[ds] + bits(Self.distExtra[ds])
            guard !bad, dist <= out, out + len <= cap else { bad = true; return }
            for _ in 0..<len { dst[out] = dst[out - dist]; out += 1 }
        }
    }
    mutating func run() -> Bool {
        var last = 0
        repeat {
            last = bits(1)
            switch bits(2) {
            case 0:
                bit = 0; have = 0
                guard i + 4 <= n else { return false }
                let len = Int(src[i]) | Int(src[i + 1]) << 8
                i += 4
                guard i + len <= n, out + len <= cap else { return false }
                for _ in 0..<len { dst[out] = src[i]; out += 1; i += 1 }
            case 1:
                codes(Huffman([Int](repeating: 8, count: 144) + [Int](repeating: 9, count: 112) + [Int](repeating: 7, count: 24) + [Int](repeating: 8, count: 8)),
                      Huffman([Int](repeating: 5, count: 30)))
            case 2:
                let nl = bits(5) + 257, nd = bits(5) + 1, nc = bits(4) + 4
                var ls = [Int](repeating: 0, count: 19)
                for (k, o) in [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15].enumerated() where k < nc { ls[o] = bits(3) }
                let h = Huffman(ls)
                var all: [Int] = []
                while all.count < nl + nd, !bad {
                    let s = decode(h)
                    if s < 16 { all.append(s) }
                    else if s == 16 { guard let p = all.last else { return false }; all += [Int](repeating: p, count: 3 + bits(2)) }
                    else if s == 17 { all += [Int](repeating: 0, count: 3 + bits(3)) }
                    else { all += [Int](repeating: 0, count: 11 + bits(7)) }
                }
                guard !bad, all.count == nl + nd else { return false }
                codes(Huffman(Array(all[0..<nl])), Huffman(Array(all[nl...])))
            default: return false
            }
            if bad { return false }
        } while last == 0
        return true
    }
}
