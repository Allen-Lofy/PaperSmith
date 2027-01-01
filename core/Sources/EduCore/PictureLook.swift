import CoreBase

/// 图片的裁剪和颜色调整。只记参数，实际像素按原图重新生成。
public struct PictureLook: Codable, Hashable, Sendable {
    /// 亮度、对比度、饱和度（-100…100）
    public var brightness = 0.0, contrast = 0.0, saturation = 0.0
    /// 色调旋转（-180…180，度）
    public var hue = 0.0
    /// 透明度（0…100，百分比）
    public var transparency = 0.0
    /// 重新着色，#RRGGBB；按明暗换成这个颜色的深浅，黑仍是黑、白仍是白
    public var tint: String?
    /// 左、上、右、下各裁掉几分之几（0…0.95，对边相加不超过 0.95）
    public var crop: [Double]?

    public init(brightness: Double = 0, contrast: Double = 0, saturation: Double = 0, hue: Double = 0, transparency: Double = 0, tint: String? = nil, crop: [Double]? = nil) {
        (self.brightness, self.contrast, self.saturation, self.hue, self.transparency, self.tint, self.crop) = (brightness, contrast, saturation, hue, transparency, tint, crop)
    }

    enum CodingKeys: String, CodingKey { case brightness, contrast, saturation, hue, transparency, tint, crop }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 0
        transparency = try c.decodeIfPresent(Double.self, forKey: .transparency) ?? 0
        tint = try c.decodeIfPresent(String.self, forKey: .tint)
        crop = try c.decodeIfPresent([Double].self, forKey: .crop)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if brightness != 0 { try c.encode(brightness, forKey: .brightness) }
        if contrast != 0 { try c.encode(contrast, forKey: .contrast) }
        if saturation != 0 { try c.encode(saturation, forKey: .saturation) }
        if hue != 0 { try c.encode(hue, forKey: .hue) }
        if transparency != 0 { try c.encode(transparency, forKey: .transparency) }
        try c.encodeIfPresent(tint, forKey: .tint)
        try c.encodeIfPresent(crop, forKey: .crop)
    }

    /// 全是默认值
    public var isEmpty: Bool {
        brightness == 0 && contrast == 0 && saturation == 0 && hue == 0 && transparency == 0
            && (tint?.isEmpty ?? true) && cropEdges == [0, 0, 0, 0]
    }

    /// 规整后的四边裁剪比例：各在 0…0.95，对边之和不超过 0.95
    public var cropEdges: [Double] {
        guard let c = crop, c.count == 4, c.allSatisfy(\.isFinite) else { return [0, 0, 0, 0] }
        let l = min(max(c[0], 0), 0.95), t = min(max(c[1], 0), 0.95)
        let r = min(max(c[2], 0), max(0, 0.95 - l)), b = min(max(c[3], 0), max(0, 0.95 - t))
        return [l, t, r, b]
    }

    /// 去掉超出范围的值和空设置
    var normalized: PictureLook {
        let edges = cropEdges
        return PictureLook(
            brightness: brightness.isFinite ? min(max(brightness, -100), 100) : 0,
            contrast: contrast.isFinite ? min(max(contrast, -100), 100) : 0,
            saturation: saturation.isFinite ? min(max(saturation, -100), 100) : 0,
            hue: hue.isFinite ? min(max(hue, -180), 180) : 0,
            transparency: transparency.isFinite ? min(max(transparency, 0), 100) : 0,
            tint: Self.parseHex(tint) == nil ? nil : tint,
            crop: edges == [0, 0, 0, 0] ? nil : edges
        )
    }

    // MARK: PNG 编解码与像素调整

    /// 对 8 位非隔行 PNG（灰度、RGB、调色板、带透明）先裁剪再调颜色，输出 RGB 或 RGBA 的 PNG
    public static func apply(_ look: PictureLook, to png: Data) -> Data? {
        guard let decoded = decodePNG(png) else { return nil }
        let w = decoded.width, h = decoded.height, colorType = decoded.colorType, bpp = decoded.bpp, stride = w * bpp

        // 裁剪范围（像素）
        let edges = look.cropEdges
        let x0 = min(max(Int((Double(w) * edges[0]).rounded()), 0), w - 1)
        let y0 = min(max(Int((Double(h) * edges[1]).rounded()), 0), h - 1)
        let x1 = max(min(Int((Double(w) * (1 - edges[2])).rounded()), w), x0 + 1)
        let y1 = max(min(Int((Double(h) * (1 - edges[3])).rounded()), h), y0 + 1)
        let outW = x1 - x0, outH = y1 - y0

        // 预计算颜色调整参数
        let bright = look.brightness.isFinite ? min(max(look.brightness, -100), 100) : 0
        let cont = look.contrast.isFinite ? min(max(look.contrast, -100), 100) : 0
        let sat = look.saturation.isFinite ? min(max(look.saturation, -100), 100) : 0
        let hue = look.hue.isFinite ? look.hue : 0
        let trans = look.transparency.isFinite ? min(max(look.transparency, 0), 100) : 0
        let tintRGB = parseHex(look.tint)

        let hasBC = bright != 0 || cont != 0
        let hasSat = sat != 0
        let hasHue = hue != 0
        let hasTint = tintRGB != nil
        let hasColor = hasBC || hasSat || hasHue || hasTint
        let hasTrans = trans != 0

        // 亮度、对比度合进 256 项查表
        let bDelta = bright / 100.0 * 127.5
        let cFactor = cont <= 0 ? (1.0 + cont / 100.0) : (1.0 + cont / 50.0)
        var bcLUT = [Double](repeating: 0, count: 256)
        for i in 0..<256 {
            var v = Double(i)
            if bright != 0 { v = min(max(v + bDelta, 0), 255) }
            if cont != 0 { v = min(max((v - 128.0) * cFactor + 128.0, 0), 255) }
            bcLUT[i] = v
        }
        let sFactor = 1.0 + sat / 100.0

        // YIQ 平面旋转合成 3×3 矩阵；正角度按红→黄→绿→青→蓝方向转
        let rad = hue * .pi / 180.0, hc = cos(rad), hs = sin(rad)
        let i0 = hc * 0.595716 + hs * 0.211456, i1 = hc * (-0.274453) + hs * (-0.522591), i2 = hc * (-0.321263) + hs * 0.311135
        let q0 = -hs * 0.595716 + hc * 0.211456, q1 = -hs * (-0.274453) + hc * (-0.522591), q2 = -hs * (-0.321263) + hc * 0.311135
        let m00 = 0.299 + 0.956296 * i0 + 0.621024 * q0, m01 = 0.587 + 0.956296 * i1 + 0.621024 * q1, m02 = 0.114 + 0.956296 * i2 + 0.621024 * q2
        let m10 = 0.299 - 0.272122 * i0 - 0.647381 * q0, m11 = 0.587 - 0.272122 * i1 - 0.647381 * q1, m12 = 0.114 - 0.272122 * i2 - 0.647381 * q2
        let m20 = 0.299 - 1.106989 * i0 + 1.704615 * q0, m21 = 0.587 - 1.106989 * i1 + 1.704615 * q1, m22 = 0.114 - 1.106989 * i2 + 1.704615 * q2

        let tr = tintRGB?.r ?? 0, tg = tintRGB?.g ?? 0, tb = tintRGB?.b ?? 0

        let aScale = 1.0 - trans / 100.0
        var alphaLUT = [UInt8](repeating: 255, count: 256)
        for i in 0..<256 { alphaLUT[i] = UInt8(min(max((Double(i) * aScale).rounded(), 0), 255)) }

        let mightHaveAlpha = colorType == 4 || colorType == 6 || decoded.hasTRNS || hasTrans
        let workBpp = mightHaveAlpha ? 4 : 3
        var pixels = [UInt8](repeating: 0, count: outW * outH * workBpp)
        var hasAlpha = false

        let keyGray = (colorType == 0 && decoded.hasTRNS) ? (Int(decoded.trns[0]) << 8 | Int(decoded.trns[1])) : -1
        let keyR = (colorType == 2 && decoded.hasTRNS) ? (Int(decoded.trns[0]) << 8 | Int(decoded.trns[1])) : -1
        let keyG = (colorType == 2 && decoded.hasTRNS) ? (Int(decoded.trns[2]) << 8 | Int(decoded.trns[3])) : -1
        let keyB = (colorType == 2 && decoded.hasTRNS) ? (Int(decoded.trns[4]) << 8 | Int(decoded.trns[5])) : -1
        let paletteCount = decoded.plte.count / 3
        let trnsCount = decoded.trns.count

        let ok: Bool = decoded.raw.withUnsafeBufferPointer { rawBuf in
            pixels.withUnsafeMutableBufferPointer { dstBuf in
                bcLUT.withUnsafeBufferPointer { bcBuf in
                    alphaLUT.withUnsafeBufferPointer { aBuf in
                        decoded.plte.withUnsafeBufferPointer { plteBuf in
                            decoded.trns.withUnsafeBufferPointer { trnsBuf in
                                guard let rawBase = rawBuf.baseAddress, let dstBase = dstBuf.baseAddress,
                                      let bc = bcBuf.baseAddress, let aLut = aBuf.baseAddress else { return false }
                                let plte = plteBuf.baseAddress, trns = trnsBuf.baseAddress
                                var outAt = 0
                                let rowStep = 1 + stride
                                for sy in y0..<y1 {
                                    let row = rawBase + sy * rowStep + 1
                                    for sx in x0..<x1 {
                                        var r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, a: UInt8 = 255
                                        switch colorType {
                                        case 0:
                                            let v = row[sx]
                                            (r, g, b) = (v, v, v)
                                            if Int(v) == keyGray { a = 0 }
                                        case 2:
                                            let p = row + sx * 3
                                            (r, g, b) = (p[0], p[1], p[2])
                                            if Int(r) == keyR && Int(g) == keyG && Int(b) == keyB { a = 0 }
                                        case 3:
                                            let idx = Int(row[sx])
                                            guard idx < paletteCount, let plte else { return false }
                                            let p = plte + idx * 3
                                            (r, g, b) = (p[0], p[1], p[2])
                                            if idx < trnsCount, let trns { a = trns[idx] }
                                        case 4:
                                            let p = row + sx * 2
                                            let v = p[0]
                                            (r, g, b, a) = (v, v, v, p[1])
                                        default:
                                            let p = row + sx * 4
                                            (r, g, b, a) = (p[0], p[1], p[2], p[3])
                                        }
                                        if hasColor {
                                            var dr = bc[Int(r)], dg = bc[Int(g)], db = bc[Int(b)]
                                            if hasSat {
                                                let y = 0.299 * dr + 0.587 * dg + 0.114 * db
                                                dr = min(max(y + (dr - y) * sFactor, 0), 255)
                                                dg = min(max(y + (dg - y) * sFactor, 0), 255)
                                                db = min(max(y + (db - y) * sFactor, 0), 255)
                                            }
                                            if hasHue {
                                                let nr = m00 * dr + m01 * dg + m02 * db
                                                let ng = m10 * dr + m11 * dg + m12 * db
                                                let nb = m20 * dr + m21 * dg + m22 * db
                                                dr = min(max(nr, 0), 255)
                                                dg = min(max(ng, 0), 255)
                                                db = min(max(nb, 0), 255)
                                            }
                                            if hasTint {
                                                let l = (0.299 * dr + 0.587 * dg + 0.114 * db) / 255.0
                                                if l <= 0.5 {
                                                    let t = l * 2.0
                                                    dr = tr * t; dg = tg * t; db = tb * t
                                                } else {
                                                    let t = (l - 0.5) * 2.0
                                                    dr = tr + (255.0 - tr) * t
                                                    dg = tg + (255.0 - tg) * t
                                                    db = tb + (255.0 - tb) * t
                                                }
                                            }
                                            r = UInt8(min(max(dr.rounded(), 0), 255))
                                            g = UInt8(min(max(dg.rounded(), 0), 255))
                                            b = UInt8(min(max(db.rounded(), 0), 255))
                                        }
                                        if hasTrans { a = aLut[Int(a)] }
                                        dstBase[outAt] = r
                                        dstBase[outAt + 1] = g
                                        dstBase[outAt + 2] = b
                                        if mightHaveAlpha {
                                            dstBase[outAt + 3] = a
                                            if a < 255 { hasAlpha = true }
                                        }
                                        outAt += workBpp
                                    }
                                }
                                return true
                            }
                        }
                    }
                }
            }
        }
        guard ok else { return nil }

        // 实际全是完全不透明时，压成 RGB
        if mightHaveAlpha && !hasAlpha {
            let total = outW * outH
            pixels.withUnsafeMutableBufferPointer { buf in
                guard let p = buf.baseAddress else { return }
                var dst = 0, src = 0
                for _ in 0..<total {
                    p[dst] = p[src]; p[dst + 1] = p[src + 1]; p[dst + 2] = p[src + 2]
                    dst += 3; src += 4
                }
            }
        }
        return encodePNG(pixels: pixels, width: outW, height: outH, hasAlpha: hasAlpha)
    }

    // MARK: PNG 解码

    private struct DecodedPNG {
        var width: Int, height: Int, colorType: UInt8, bpp: Int
        var raw: [UInt8], plte: [UInt8], trns: [UInt8], hasTRNS: Bool
    }

    private static func decodePNG(_ data: Data) -> DecodedPNG? {
        data.withUnsafeBytes { raw -> DecodedPNG? in
            guard raw.count >= 8 else { return nil }
            let sig: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
            for i in 0..<8 { guard raw[i] == sig[i] else { return nil } }

            var at = 8, hasIHDR = false, hasIEND = false, hasPLTE = false, hasTRNS = false
            var width = 0, height = 0, colorType: UInt8 = 0
            var plte: [UInt8] = [], trns: [UInt8] = [], idat: [UInt8] = []

            while at < raw.count {
                guard at + 12 <= raw.count else { return nil }
                let len32 = readU32(raw, at)
                guard len32 <= 0x7FFF_FFFF else { return nil }
                let len = Int(len32)
                guard len <= raw.count - at - 12 else { return nil }
                let type = readU32(raw, at + 4)
                let start = at + 8, end = start + len
                guard crc32(raw, from: at + 4, count: len + 4) == readU32(raw, end) else { return nil }
                at = end + 4

                if !hasIHDR {
                    guard type == 0x4948_4452, len == 13 else { return nil }
                    let w32 = readU32(raw, start), h32 = readU32(raw, start + 4)
                    guard w32 > 0, h32 > 0, w32 <= 65536, h32 <= 65536 else { return nil }
                    let w = Int(w32), h = Int(h32)
                    guard Int64(w) * Int64(h) <= 64_000_000 else { return nil }
                    let depth = raw[start + 8], ct = raw[start + 9], comp = raw[start + 10], filt = raw[start + 11], interlace = raw[start + 12]
                    guard depth == 8, comp == 0, filt == 0, interlace == 0 else { return nil }
                    guard ct == 0 || ct == 2 || ct == 3 || ct == 4 || ct == 6 else { return nil }
                    (width, height, colorType, hasIHDR) = (w, h, ct, true)
                    continue
                }
                switch type {
                case 0x504C_5445: // PLTE
                    guard len >= 3, len <= 768, len % 3 == 0 else { return nil }
                    plte = Array(raw[start..<end]); hasPLTE = true
                case 0x7452_4E53: // tRNS
                    trns = Array(raw[start..<end]); hasTRNS = true
                case 0x4944_4154: // IDAT
                    idat.append(contentsOf: raw[start..<end])
                case 0x4945_4E44: // IEND
                    guard len == 0 else { return nil }
                    hasIEND = true
                default: break
                }
                if hasIEND { break }
            }

            guard hasIHDR, hasIEND, idat.count >= 6 else { return nil }
            if colorType == 3 { guard hasPLTE else { return nil } }
            if hasTRNS {
                switch colorType {
                case 0: guard trns.count == 2 else { return nil }
                case 2: guard trns.count == 6 else { return nil }
                case 3: guard trns.count <= plte.count / 3 else { return nil }
                default: hasTRNS = false; trns = []
                }
            }

            // 校验 zlib 头并解压
            let cmf = idat[0], flg = idat[1]
            guard (cmf & 0x0F) == 8, (cmf >> 4) <= 7 else { return nil }
            guard (UInt16(cmf) << 8 | UInt16(flg)) % 31 == 0, (flg & 0x20) == 0 else { return nil }
            let bpp = colorType == 6 ? 4 : colorType == 2 ? 3 : colorType == 4 ? 2 : 1
            let stride = width * bpp, rowStep = 1 + stride
            guard var unpacked = Deflate.unpack(idat[2..<(idat.count - 4)], size: height * rowStep) else { return nil }
            let n = idat.count
            let storedAdler = UInt32(idat[n - 4]) << 24 | UInt32(idat[n - 3]) << 16 | UInt32(idat[n - 2]) << 8 | UInt32(idat[n - 1])
            guard adler32(unpacked) == storedAdler else { return nil }

            // 原地反滤波
            let ok: Bool = unpacked.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return false }
                for y in 0..<height {
                    let rowStart = y * rowStep
                    let filter = base[rowStart]
                    let cur = base + rowStart + 1
                    switch filter {
                    case 0: break
                    case 1:
                        for x in bpp..<stride { cur[x] = cur[x] &+ cur[x - bpp] }
                    case 2:
                        if y > 0 {
                            let prev = base + (y - 1) * rowStep + 1
                            for x in 0..<stride { cur[x] = cur[x] &+ prev[x] }
                        }
                    case 3:
                        if y == 0 {
                            for x in bpp..<stride { cur[x] = cur[x] &+ (cur[x - bpp] >> 1) }
                        } else {
                            let prev = base + (y - 1) * rowStep + 1
                            for x in 0..<bpp { cur[x] = cur[x] &+ (prev[x] >> 1) }
                            for x in bpp..<stride { cur[x] = cur[x] &+ UInt8((Int(cur[x - bpp]) + Int(prev[x])) >> 1) }
                        }
                    case 4:
                        if y == 0 {
                            for x in bpp..<stride { cur[x] = cur[x] &+ cur[x - bpp] }
                        } else {
                            let prev = base + (y - 1) * rowStep + 1
                            for x in 0..<bpp { cur[x] = cur[x] &+ prev[x] }
                            for x in bpp..<stride { cur[x] = cur[x] &+ paeth(Int(cur[x - bpp]), Int(prev[x]), Int(prev[x - bpp])) }
                        }
                    default: return false
                    }
                }
                return true
            }
            guard ok else { return nil }
            return DecodedPNG(width: width, height: height, colorType: colorType, bpp: bpp, raw: unpacked, plte: plte, trns: trns, hasTRNS: hasTRNS)
        }
    }

    // MARK: PNG 编码

    private static func encodePNG(pixels: [UInt8], width: Int, height: Int, hasAlpha: Bool) -> Data {
        let bpp = hasAlpha ? 4 : 3, rowBytes = width * bpp, rowStep = 1 + rowBytes
        var filtered = [UInt8](repeating: 0, count: height * rowStep)
        var f1 = [UInt8](repeating: 0, count: rowBytes)
        var f2 = [UInt8](repeating: 0, count: rowBytes)
        var f4 = [UInt8](repeating: 0, count: rowBytes)

        // 逐行在 0、1、2、4 里选绝对值之和最小的滤波
        pixels.withUnsafeBufferPointer { srcBuf in
            filtered.withUnsafeMutableBufferPointer { dstBuf in
                f1.withUnsafeMutableBufferPointer { b1 in
                    f2.withUnsafeMutableBufferPointer { b2 in
                        f4.withUnsafeMutableBufferPointer { b4 in
                            guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress,
                                  let p1 = b1.baseAddress, let p2 = b2.baseAddress, let p4 = b4.baseAddress else { return }
                            for y in 0..<height {
                                let cur = src + y * rowBytes
                                var s0 = 0, s1 = 0, s2 = 0, s4 = 0
                                if y == 0 {
                                    for x in 0..<rowBytes {
                                        let v = cur[x]
                                        let a = x >= bpp ? cur[x - bpp] : 0
                                        let v1 = v &- a
                                        p1[x] = v1; p2[x] = v; p4[x] = v1
                                        let a0 = signedAbs(v), a1 = signedAbs(v1)
                                        s0 += a0; s1 += a1; s2 += a0; s4 += a1
                                    }
                                } else {
                                    let prev = src + (y - 1) * rowBytes
                                    for x in 0..<rowBytes {
                                        let v = cur[x]
                                        let a = x >= bpp ? Int(cur[x - bpp]) : 0
                                        let b = Int(prev[x])
                                        let c = x >= bpp ? Int(prev[x - bpp]) : 0
                                        let v1 = v &- UInt8(a)
                                        let v2 = v &- UInt8(b)
                                        let v4 = v &- paeth(a, b, c)
                                        p1[x] = v1; p2[x] = v2; p4[x] = v4
                                        s0 += signedAbs(v); s1 += signedAbs(v1); s2 += signedAbs(v2); s4 += signedAbs(v4)
                                    }
                                }
                                var bestType: UInt8 = 0, bestSum = s0
                                if s1 < bestSum { bestType = 1; bestSum = s1 }
                                if s2 < bestSum { bestType = 2; bestSum = s2 }
                                if s4 < bestSum { bestType = 4; bestSum = s4 }
                                let outAt = y * rowStep
                                dst[outAt] = bestType
                                let chosen: UnsafeRawPointer = switch bestType {
                                case 1: UnsafeRawPointer(p1)
                                case 2: UnsafeRawPointer(p2)
                                case 4: UnsafeRawPointer(p4)
                                default: UnsafeRawPointer(cur)
                                }
                                UnsafeMutableRawPointer(dst + outAt + 1).copyMemory(from: chosen, byteCount: rowBytes)
                            }
                        }
                    }
                }
            }
        }

        // zlib 头 + deflate 数据 + Adler-32
        let packed = Deflate.pack(filtered)
        let checksum = adler32(filtered)
        var zlib = [UInt8]()
        zlib.reserveCapacity(packed.count + 6)
        zlib.append(0x78); zlib.append(0x01)
        zlib.append(contentsOf: packed)
        appendU32(&zlib, checksum)

        var out = [UInt8]()
        out.reserveCapacity(zlib.count + 64)
        out.append(contentsOf: [137, 80, 78, 71, 13, 10, 26, 10])
        var ihdr = [UInt8]()
        appendU32(&ihdr, UInt32(width))
        appendU32(&ihdr, UInt32(height))
        ihdr.append(contentsOf: [8, hasAlpha ? 6 : 2, 0, 0, 0])
        appendChunk(&out, type: [73, 72, 68, 82], payload: ihdr) // IHDR
        appendChunk(&out, type: [73, 68, 65, 84], payload: zlib) // IDAT
        appendChunk(&out, type: [73, 69, 78, 68], payload: [])   // IEND
        return Data(out)
    }

    // MARK: 辅助算法

    @inline(__always)
    private static func paeth(_ a: Int, _ b: Int, _ c: Int) -> UInt8 {
        let p = a + b - c
        let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
        if pa <= pb && pa <= pc { return UInt8(a) }
        if pb <= pc { return UInt8(b) }
        return UInt8(c)
    }

    @inline(__always)
    private static func signedAbs(_ v: UInt8) -> Int {
        let d = Int(v)
        return d <= 128 ? d : 256 - d
    }

    @inline(__always)
    private static func readU32(_ raw: UnsafeRawBufferPointer, _ i: Int) -> UInt32 {
        UInt32(raw[i]) << 24 | UInt32(raw[i + 1]) << 16 | UInt32(raw[i + 2]) << 8 | UInt32(raw[i + 3])
    }

    private static func appendU32(_ out: inout [UInt8], _ v: UInt32) {
        out.append(UInt8((v >> 24) & 0xFF))
        out.append(UInt8((v >> 16) & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
        out.append(UInt8(v & 0xFF))
    }

    private static func appendChunk(_ out: inout [UInt8], type: [UInt8], payload: [UInt8]) {
        appendU32(&out, UInt32(payload.count))
        out.append(contentsOf: type)
        out.append(contentsOf: payload)
        var c: UInt32 = 0xFFFF_FFFF
        crcTable.withUnsafeBufferPointer { table in
            guard let t = table.baseAddress else { return }
            for b in type { c = t[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
            payload.withUnsafeBufferPointer { buf in
                guard let p = buf.baseAddress else { return }
                for i in 0..<buf.count { c = t[Int((c ^ UInt32(p[i])) & 0xFF)] ^ (c >> 8) }
            }
        }
        appendU32(&out, c ^ 0xFFFF_FFFF)
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private static func crc32(_ raw: UnsafeRawBufferPointer, from start: Int, count: Int) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        crcTable.withUnsafeBufferPointer { table in
            guard let t = table.baseAddress else { return }
            for i in start..<(start + count) { c = t[Int((c ^ UInt32(raw[i])) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var s1: UInt32 = 1, s2: UInt32 = 0
        bytes.withUnsafeBufferPointer { buf in
            guard let p = buf.baseAddress else { return }
            var i = 0, left = buf.count
            while left > 0 {
                let chunk = min(left, 5552)
                for _ in 0..<chunk {
                    s1 &+= UInt32(p[i])
                    s2 &+= s1
                    i += 1
                }
                s1 %= 65521
                s2 %= 65521
                left -= chunk
            }
        }
        return (s2 << 16) | s1
    }

    private static func parseHex(_ hex: String?) -> (r: Double, g: Double, b: Double)? {
        guard let hex else { return nil }
        var s = hex[...]
        if s.hasPrefix("#") { s = s.dropFirst() }
        guard s.utf8.count == 6 else { return nil }
        var v: UInt32 = 0
        for b in s.utf8 {
            let d: UInt32
            switch b {
            case 48...57: d = UInt32(b - 48)
            case 65...70: d = UInt32(b - 55)
            case 97...102: d = UInt32(b - 87)
            default: return nil
            }
            v = (v << 4) | d
        }
        return (Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF))
    }
}

extension Document {
    /// 按 look 从原图重新生成图片并替换；look 为空时恢复原图并清掉记录。不再被用到的旧调整结果会删除，原图保留。
    public mutating func setLook(_ look: PictureLook, picture index: Int, of figure: String, original png: Data) -> Bool {
        guard var fig = figures[figure], var list = fig.pictures, list.indices.contains(index) else { return false }
        var pic = list[index]
        let origName = pic.original ?? pic.name
        let oldName = pic.name
        let oldCrop = (pic.look ?? PictureLook()).cropEdges
        let clean = look.normalized
        let newCrop = clean.cropEdges

        if clean.isEmpty {
            pic.name = origName
            pic.original = nil
            pic.look = nil
        } else {
            guard let rendered = PictureLook.apply(clean, to: png) else { return false }
            var n = 1
            while pictures["\(origName)·调整\(n)"] != nil { n += 1 }
            let newName = "\(origName)·调整\(n)"
            pictures[newName] = rendered
            pic.name = newName
            pic.original = origName
            pic.look = clean
        }

        // 裁剪变化时按当前缩放比例更新 frame，恢复原图后回到最初大小和位置
        if oldCrop != newCrop, pic.transform == nil, pic.frame.count == 4 {
            let oldRemW = 1 - oldCrop[0] - oldCrop[2], oldRemH = 1 - oldCrop[1] - oldCrop[3]
            let fullW = pic.frame[2] / oldRemW, fullH = pic.frame[3] / oldRemH
            let originX = pic.frame[0] - fullW * oldCrop[0], originY = pic.frame[1] - fullH * oldCrop[1]
            pic.frame = [
                originX + fullW * newCrop[0],
                originY + fullH * newCrop[1],
                fullW * (1 - newCrop[0] - newCrop[2]),
                fullH * (1 - newCrop[1] - newCrop[3]),
            ]
        }

        list[index] = pic
        fig.pictures = list
        figures[figure] = fig

        // 清理不再被任何图用到的旧调整结果，原图保留
        if oldName != pic.name, oldName != origName, !isPictureReferenced(oldName) {
            pictures[oldName] = nil
        }
        return true
    }

    private func isPictureReferenced(_ name: String) -> Bool {
        if page.backdrop?.photo?.name == name { return true }
        for fig in figures.values {
            for p in fig.pictures ?? [] where p.name == name || p.original == name { return true }
        }
        return false
    }
}
