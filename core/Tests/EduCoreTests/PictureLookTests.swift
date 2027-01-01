import CoreBase
import HostMac
import XCTest
@testable import EduCore

final class PictureLookTests: CoreTestCase {
    // MARK: 拼装与读回测试用小 PNG

    private struct RawPNG {
        var width: Int, height: Int, colorType: UInt8
        /// 每个像素 4 字节 RGBA
        var rgba: [UInt8]
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let i = (y * width + x) * 4
            return [rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]]
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private static func u32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func readU32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var s1: UInt32 = 1, s2: UInt32 = 0
        for b in bytes { s1 = (s1 + UInt32(b)) % 65521; s2 = (s2 + s1) % 65521 }
        return (s2 << 16) | s1
    }

    private static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let t = Array(type.utf8)
        var c: UInt32 = 0xFFFF_FFFF
        for b in t { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        for b in payload { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return u32(UInt32(payload.count)) + t + payload + u32(c ^ 0xFFFF_FFFF)
    }

    /// 按指定的位深、颜色类型、隔行标志和扫描行拼一份 PNG（每行需含首位滤波字节）
    private func makePNG(width: Int, height: Int, colorType: UInt8, bitDepth: UInt8 = 8, interlace: UInt8 = 0,
                         scanlines: [UInt8], plte: [UInt8]? = nil, trns: [UInt8]? = nil) -> Data {
        var out: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        let ihdr = Self.u32(UInt32(width)) + Self.u32(UInt32(height)) + [bitDepth, colorType, 0, 0, interlace]
        out += Self.chunk("IHDR", ihdr)
        if let plte { out += Self.chunk("PLTE", plte) }
        if let trns { out += Self.chunk("tRNS", trns) }
        let zlib: [UInt8] = [0x78, 0x01] + Deflate.pack(scanlines) + Self.u32(Self.adler32(scanlines))
        out += Self.chunk("IDAT", zlib)
        out += Self.chunk("IEND", [])
        return Data(out)
    }

    /// 用滤波 0 拼扫描行
    private func plainScanlines(width: Int, height: Int, bpp: Int, pixels: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        let rowBytes = width * bpp
        for y in 0..<height {
            out.append(0)
            out += pixels[(y * rowBytes)..<((y + 1) * rowBytes)]
        }
        return out
    }

    /// 解开 RGB/RGBA 输出 PNG 用于核对像素
    private func readPNG(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> RawPNG {
        let bytes = Array(data)
        XCTAssertTrue(bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]), file: file, line: line)
        var at = 8, w = 0, h = 0, ct: UInt8 = 0, idat: [UInt8] = []
        while at + 12 <= bytes.count {
            let len = Int(Self.readU32(bytes, at))
            let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            let payload = Array(bytes[(at + 8)..<(at + 8 + len)])
            at += 12 + len
            if type == "IHDR" {
                w = Int(Self.readU32(payload, 0)); h = Int(Self.readU32(payload, 4))
                XCTAssertEqual(payload[8], 8, file: file, line: line)
                ct = payload[9]
                XCTAssertEqual(payload[12], 0, file: file, line: line)
            } else if type == "IDAT" { idat += payload } else if type == "IEND" { break }
        }
        let bpp = ct == 6 ? 4 : 3
        let stride = w * bpp, rowStep = 1 + stride
        var raw = try XCTUnwrap(Deflate.unpack(idat[2..<(idat.count - 4)], size: h * rowStep), file: file, line: line)
        for y in 0..<h {
            let base = y * rowStep, f = raw[base], cur = base + 1, prev = (y - 1) * rowStep + 1
            for x in 0..<stride {
                let a = x >= bpp ? Int(raw[cur + x - bpp]) : 0
                let b = y > 0 ? Int(raw[prev + x]) : 0
                let c = (y > 0 && x >= bpp) ? Int(raw[prev + x - bpp]) : 0
                switch f {
                case 0: break
                case 1: raw[cur + x] = raw[cur + x] &+ UInt8(a)
                case 2: raw[cur + x] = raw[cur + x] &+ UInt8(b)
                case 3: raw[cur + x] = raw[cur + x] &+ UInt8((a + b) >> 1)
                case 4:
                    let p = a + b - c, pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    let pr = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c)
                    raw[cur + x] = raw[cur + x] &+ UInt8(pr)
                default: XCTFail("未知滤波 \(f)", file: file, line: line)
                }
            }
        }
        var rgba: [UInt8] = []
        for y in 0..<h {
            let cur = y * rowStep + 1
            for x in 0..<w {
                let p = cur + x * bpp
                rgba += [raw[p], raw[p + 1], raw[p + 2], bpp == 4 ? raw[p + 3] : 255]
            }
        }
        // 同时确认系统解码器能认出输出的 PNG
        let size = try XCTUnwrap(Host.services.pixels(of: data), file: file, line: line)
        XCTAssertEqual(size.width, w, file: file, line: line)
        XCTAssertEqual(size.height, h, file: file, line: line)
        return RawPNG(width: w, height: h, colorType: ct, rgba: rgba)
    }

    // MARK: 四种输入格式与全默认不变

    func testInputFormatsAndIdentity() throws {
        // 灰度（含 tRNS 和不含 tRNS）
        let gray = makePNG(width: 2, height: 1, colorType: 0, scanlines: plainScanlines(width: 2, height: 1, bpp: 1, pixels: [50, 200]))
        let grayOut = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(), to: gray)))
        XCTAssertEqual(grayOut.colorType, 2)
        XCTAssertEqual(grayOut.pixel(0, 0), [50, 50, 50, 255])
        XCTAssertEqual(grayOut.pixel(1, 0), [200, 200, 200, 255])

        let grayTrans = makePNG(width: 2, height: 1, colorType: 0, scanlines: plainScanlines(width: 2, height: 1, bpp: 1, pixels: [50, 200]), trns: [0, 50])
        let grayTransOut = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(), to: grayTrans)))
        XCTAssertEqual(grayTransOut.colorType, 6)
        XCTAssertEqual(grayTransOut.pixel(0, 0), [50, 50, 50, 0])
        XCTAssertEqual(grayTransOut.pixel(1, 0), [200, 200, 200, 255])

        // 调色板（带 tRNS）
        let pal = makePNG(width: 2, height: 1, colorType: 3, scanlines: plainScanlines(width: 2, height: 1, bpp: 1, pixels: [0, 1]),
                          plte: [10, 20, 30, 200, 150, 100], trns: [128, 255])
        let palOut = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(), to: pal)))
        XCTAssertEqual(palOut.colorType, 6)
        XCTAssertEqual(palOut.pixel(0, 0), [10, 20, 30, 128])
        XCTAssertEqual(palOut.pixel(1, 0), [200, 150, 100, 255])

        // RGB（同时覆盖滤波 1、2、3、4 的解码）
        // 4 行 × 2 像素的原始 RGB：
        // y=0: (10,20,30), (30,50,70)  -> filter 1 (Sub): (10,20,30), (20,30,40)
        // y=1: (15,25,35), (40,60,80)  -> filter 2 (Up):  (5,5,5), (10,10,10)
        // y=2: (25,35,45), (50,70,90)  -> filter 3 (Avg): (25-7=18, 35-12=23, 45-17=28), (50-32=18, 70-47=23, 90-62=28)
        // y=3: (25,35,45), (55,75,95)  -> filter 4 (Paeth): x=0 pred=Up(25,35,45) -> (0,0,0); x=1 pred=(50,70,90) -> (5,5,5)
        let filteredRGB: [UInt8] = [
            1, 10, 20, 30, 20, 30, 40,
            2, 5, 5, 5, 10, 10, 10,
            3, 18, 23, 28, 18, 23, 28,
            4, 0, 0, 0, 5, 5, 5,
        ]
        let rgb = makePNG(width: 2, height: 4, colorType: 2, scanlines: filteredRGB)
        let rgbOut = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(), to: rgb)))
        XCTAssertEqual(rgbOut.colorType, 2)
        XCTAssertEqual(rgbOut.pixel(0, 0), [10, 20, 30, 255])
        XCTAssertEqual(rgbOut.pixel(1, 0), [30, 50, 70, 255])
        XCTAssertEqual(rgbOut.pixel(0, 1), [15, 25, 35, 255])
        XCTAssertEqual(rgbOut.pixel(1, 1), [40, 60, 80, 255])
        XCTAssertEqual(rgbOut.pixel(0, 2), [25, 35, 45, 255])
        XCTAssertEqual(rgbOut.pixel(1, 2), [50, 70, 90, 255])
        XCTAssertEqual(rgbOut.pixel(0, 3), [25, 35, 45, 255])
        XCTAssertEqual(rgbOut.pixel(1, 3), [55, 75, 95, 255])

        // RGBA（含半透明，以及全不透明压回 RGB）
        let rgba = makePNG(width: 2, height: 1, colorType: 6, scanlines: plainScanlines(width: 2, height: 1, bpp: 4, pixels: [10, 20, 30, 100, 200, 150, 100, 255]))
        let rgbaOut = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(), to: rgba)))
        XCTAssertEqual(rgbaOut.colorType, 6)
        XCTAssertEqual(rgbaOut.pixel(0, 0), [10, 20, 30, 100])
        XCTAssertEqual(rgbaOut.pixel(1, 0), [200, 150, 100, 255])

        let opaqueRGBA = makePNG(width: 1, height: 1, colorType: 6, scanlines: plainScanlines(width: 1, height: 1, bpp: 4, pixels: [10, 20, 30, 255]))
        let opaqueOut = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(), to: opaqueRGBA)))
        XCTAssertEqual(opaqueOut.colorType, 2)
        XCTAssertEqual(opaqueOut.pixel(0, 0), [10, 20, 30, 255])

        // 灰度+透明（colorType 4）
        let ga = makePNG(width: 1, height: 1, colorType: 4, scanlines: plainScanlines(width: 1, height: 1, bpp: 2, pixels: [90, 120]))
        let gaOut = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(), to: ga)))
        XCTAssertEqual(gaOut.colorType, 6)
        XCTAssertEqual(gaOut.pixel(0, 0), [90, 90, 90, 120])
    }

    // MARK: 每种颜色调整的手算像素验证

    func testColorAdjustments() throws {
        func oneRGB(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ look: PictureLook) throws -> RawPNG {
            let png = makePNG(width: 1, height: 1, colorType: 2, scanlines: [0, r, g, b])
            return try readPNG(XCTUnwrap(PictureLook.apply(look, to: png)))
        }

        // 1. 亮度：+40 -> +51，-40 -> -51
        XCTAssertEqual(try oneRGB(100, 150, 220, PictureLook(brightness: 40)).pixel(0, 0), [151, 201, 255, 255])
        XCTAssertEqual(try oneRGB(30, 100, 200, PictureLook(brightness: -40)).pixel(0, 0), [0, 49, 149, 255])

        // 2. 对比度：以 128 为中心，-100->0x，-50->0.5x，+50->2x，+100->3x
        XCTAssertEqual(try oneRGB(160, 128, 100, PictureLook(contrast: 50)).pixel(0, 0), [192, 128, 72, 255])
        XCTAssertEqual(try oneRGB(160, 128, 100, PictureLook(contrast: -50)).pixel(0, 0), [144, 128, 114, 255])
        XCTAssertEqual(try oneRGB(160, 128, 100, PictureLook(contrast: 100)).pixel(0, 0), [224, 128, 44, 255])
        XCTAssertEqual(try oneRGB(160, 128, 100, PictureLook(contrast: -100)).pixel(0, 0), [128, 128, 128, 255])

        // 3. 饱和度：以 0.299R+0.587G+0.114B 为中心，(200,100,50) 的亮度 = 124.2
        XCTAssertEqual(try oneRGB(200, 100, 50, PictureLook(saturation: -100)).pixel(0, 0), [124, 124, 124, 255])
        XCTAssertEqual(try oneRGB(200, 100, 50, PictureLook(saturation: 100)).pixel(0, 0), [255, 76, 0, 255])

        // 4. 色调（YIQ 平面旋转）：180° 使红 (200,0,0) -> (0,120,120)，120° 使 (100,0,0) -> (0,73,0)，灰色不动
        XCTAssertEqual(try oneRGB(200, 0, 0, PictureLook(hue: 180)).pixel(0, 0), [0, 120, 120, 255])
        XCTAssertEqual(try oneRGB(100, 0, 0, PictureLook(hue: 120)).pixel(0, 0), [0, 73, 0, 255])
        XCTAssertEqual(try oneRGB(120, 120, 120, PictureLook(hue: 90)).pixel(0, 0), [120, 120, 120, 255])

        // 5. 着色（#4080C0）：黑仍是黑、白仍是白，明暗线性过渡
        XCTAssertEqual(try oneRGB(0, 0, 0, PictureLook(tint: "#4080C0")).pixel(0, 0), [0, 0, 0, 255])
        XCTAssertEqual(try oneRGB(255, 255, 255, PictureLook(tint: "#4080C0")).pixel(0, 0), [255, 255, 255, 255])
        XCTAssertEqual(try oneRGB(64, 64, 64, PictureLook(tint: "#4080C0")).pixel(0, 0), [32, 64, 96, 255])
        XCTAssertEqual(try oneRGB(192, 192, 192, PictureLook(tint: "#4080C0")).pixel(0, 0), [161, 192, 224, 255])

        // 6. 透明度：乘进 alpha，RGB 带透明度变为 RGBA
        let rgbFaded = try oneRGB(100, 150, 200, PictureLook(transparency: 50))
        XCTAssertEqual(rgbFaded.colorType, 6)
        XCTAssertEqual(rgbFaded.pixel(0, 0), [100, 150, 200, 128])
        let rgba = makePNG(width: 1, height: 1, colorType: 6, scanlines: [0, 100, 150, 200, 200])
        let rgbaFaded = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(transparency: 50), to: rgba)))
        XCTAssertEqual(rgbaFaded.pixel(0, 0), [100, 150, 200, 100])

        // 顺序核对：先亮度(+51 -> 151) 再对比度(×2 around 128 -> 174)
        XCTAssertEqual(try oneRGB(100, 100, 100, PictureLook(brightness: 40, contrast: 50)).pixel(0, 0), [174, 174, 174, 255])
    }

    // MARK: 裁剪与坏数据

    func testCrop() throws {
        var pixels: [UInt8] = []
        for y in 0..<4 {
            for x in 0..<4 {
                pixels += [UInt8(x * 60), UInt8(y * 60), UInt8(x * 10 + y)]
            }
        }
        let png = makePNG(width: 4, height: 4, colorType: 2, scanlines: plainScanlines(width: 4, height: 4, bpp: 3, pixels: pixels))
        let mid = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(crop: [0.25, 0.25, 0.25, 0.25]), to: png)))
        XCTAssertEqual(mid.width, 2)
        XCTAssertEqual(mid.height, 2)
        XCTAssertEqual(mid.pixel(0, 0), [60, 60, 11, 255])
        XCTAssertEqual(mid.pixel(1, 0), [120, 60, 21, 255])
        XCTAssertEqual(mid.pixel(0, 1), [60, 120, 12, 255])
        XCTAssertEqual(mid.pixel(1, 1), [120, 120, 22, 255])

        let one = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(crop: [0.5, 0.25, 0.25, 0.5]), to: png)))
        XCTAssertEqual(one.width, 1)
        XCTAssertEqual(one.height, 1)
        XCTAssertEqual(one.pixel(0, 0), [120, 60, 21, 255])

        // 对边之和超过 0.95 自动夹紧，不崩溃
        let clamped = try readPNG(XCTUnwrap(PictureLook.apply(PictureLook(crop: [0.8, 0, 0.5, 0]), to: png)))
        XCTAssertGreaterThanOrEqual(clamped.width, 1)
        XCTAssertEqual(clamped.height, 4)
    }

    func testBadDataDoesNotCrash() {
        let valid = makePNG(width: 2, height: 2, colorType: 2, scanlines: plainScanlines(width: 2, height: 2, bpp: 3, pixels: Array(repeating: 120, count: 12)))
        XCTAssertNil(PictureLook.apply(PictureLook(), to: Data()))
        XCTAssertNil(PictureLook.apply(PictureLook(), to: Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10])))
        for i in 0..<valid.count { XCTAssertNil(PictureLook.apply(PictureLook(), to: valid.prefix(i))) }

        // 坏 CRC
        var badCRC = valid
        badCRC[badCRC.count - 1] ^= 0xFF
        XCTAssertNil(PictureLook.apply(PictureLook(), to: badCRC))

        // 16 位与隔行 PNG 返回 nil
        let depth16 = makePNG(width: 1, height: 1, colorType: 2, bitDepth: 16, scanlines: [0, 0, 0, 0, 0, 0, 0])
        XCTAssertNil(PictureLook.apply(PictureLook(), to: depth16))
        let interlaced = makePNG(width: 1, height: 1, colorType: 2, interlace: 1, scanlines: [0, 10, 20, 30])
        XCTAssertNil(PictureLook.apply(PictureLook(), to: interlaced))

        // 非法滤波字节与越界调色板序号
        let badFilter = makePNG(width: 1, height: 1, colorType: 2, scanlines: [9, 10, 20, 30])
        XCTAssertNil(PictureLook.apply(PictureLook(), to: badFilter))
        let badPalette = makePNG(width: 1, height: 1, colorType: 3, scanlines: [0, 5], plte: [10, 20, 30])
        XCTAssertNil(PictureLook.apply(PictureLook(), to: badPalette))
    }

    // MARK: Document.setLook 与老数据兼容

    func testDocumentSetLookAndCompatibility() throws {
        let png = makePNG(width: 4, height: 2, colorType: 2, scanlines: plainScanlines(width: 4, height: 2, bpp: 3, pixels: Array(repeating: 100, count: 24)))
        var doc = Document(name: "测试", styles: ParagraphStyleTable())
        var fig = Figure(width: 200, height: 100)
        fig.pictures = [.init(name: "原图", frame: [10, 20, 100, 50])]
        doc.figures["图1"] = fig
        doc.pictures["原图"] = png

        XCTAssertTrue(doc.setLook(PictureLook(brightness: 20, crop: [0.2, 0.1, 0.3, 0.1]), picture: 0, of: "图1", original: png))
        let first = try XCTUnwrap(doc.figures["图1"]?.pictures?[0])
        XCTAssertEqual(first.original, "原图")
        XCTAssertEqual(first.name, "原图·调整1")
        for (a, b) in zip(first.frame, [30.0, 25.0, 50.0, 40.0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertNotNil(doc.pictures["原图"])
        XCTAssertNotNil(doc.pictures["原图·调整1"])

        // 再调一次：新名字，删掉旧调整结果，保留原图
        XCTAssertTrue(doc.setLook(PictureLook(contrast: 30, crop: [0.1, 0.2, 0.1, 0.2]), picture: 0, of: "图1", original: png))
        let second = try XCTUnwrap(doc.figures["图1"]?.pictures?[0])
        XCTAssertEqual(second.name, "原图·调整2")
        XCTAssertEqual(second.frame[0], 20, accuracy: 1e-9)
        XCTAssertEqual(second.frame[1], 30, accuracy: 1e-9)
        XCTAssertEqual(second.frame[2], 80, accuracy: 1e-9)
        XCTAssertEqual(second.frame[3], 30, accuracy: 1e-9)
        XCTAssertNil(doc.pictures["原图·调整1"])
        XCTAssertNotNil(doc.pictures["原图"])

        // 恢复原图：名字、frame 还原，清掉 original 与 look，清理调整结果
        XCTAssertTrue(doc.setLook(PictureLook(), picture: 0, of: "图1", original: png))
        let restored = try XCTUnwrap(doc.figures["图1"]?.pictures?[0])
        XCTAssertEqual(restored.name, "原图")
        XCTAssertNil(restored.original)
        XCTAssertNil(restored.look)
        for (a, b) in zip(restored.frame, [10.0, 20.0, 100.0, 50.0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertEqual(Set(doc.pictures.keys), ["原图"])

        // 老文件不含 original、look 照样可读
        let legacy = Data(#"{"name":"旧图","frame":[0,0,50,40]}"#.utf8)
        let decoded = try JSONDecoder().decode(Figure.Picture.self, from: legacy)
        XCTAssertEqual(decoded.name, "旧图")
        XCTAssertNil(decoded.original)
        XCTAssertNil(decoded.look)
    }
}
