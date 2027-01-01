import CoreBase
import HostMac
import XCTest
import CoreGraphics
import ImageIO
@testable import EduCore

/// 所有记录在这里按小端拼出。取样用左上角为原点的 100 × 100 坐标。
final class MetafileTests: CoreTestCase {
    private let red = 0xff0000, blue = 0x0000ff, green = 0x00ff00, white = 0xffffff
    private func words(_ a: [Int]) -> Data { Data(a.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }) }
    private func longs(_ a: [Int]) -> Data { words(a.flatMap { [$0, $0 >> 16] }) }
    private func floats(_ a: [Float]) -> Data { longs(a.map { Int($0.bitPattern) }) }
    private func em(_ id: Int, _ fields: [Int] = [], _ tail: Data = Data()) -> Data {
        var d = longs(fields) + tail
        while d.count % 4 != 0 { d.append(0) }
        return longs([id, 8 + d.count]) + d
    }
    private func emf(_ records: [Data], bounds: [Int] = [0,0,100,100]) -> Data {
        let body = records.reduce(Data(), +) + em(14, [0,0,20])
        let header = bounds + [0,0,0,0,0x464d4520,0x10000,88 + body.count,records.count + 2,32,0,0,0,960,960,254,254]
        return em(1, header) + body
    }
    private func wm(_ id: Int, _ fields: [Int] = [], _ tail: Data = Data()) -> Data {
        var d = words([id] + fields) + tail
        if d.count % 2 == 1 { d.append(0) }
        return longs([2 + d.count / 2]) + d
    }
    private func wmf(_ records: [Data], placeable: Bool = true) -> Data {
        let body = records.reduce(Data(), +) + wm(0)
        let box = [0xcdd7,0x9ac6,0,0,0,100,100,96,0,0]
        var d = placeable ? words(box + [box.reduce(0, ^)]) : Data()
        d += words([1,9,0x300]) + longs([9 + body.count / 2])
        d += words([16]) + longs([body.count / 2]) + words([0])
        return d + body
    }
    private func brush(_ bgr: Int = 255, _ id: Int = 1) -> [Data] {
        [em(39,[id,0,bgr,0]), em(37,[id]), em(37,[0x80000008])]
    }
    private var square: Data { em(43,[10,10,40,40]) }
    private typealias Pixel = (Int, Int) -> Int
    private func render(_ data: Data, missing: Set<String> = [], file: StaticString = #filePath, line: UInt = #line) throws -> Pixel {
        let image = try XCTUnwrap(Metafile.decode(data), file: file, line: line)
        XCTAssertEqual(image.unsupported, missing, file: file, line: line)
        let c = try XCTUnwrap(CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 800,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        c.translateBy(x: 0, y: 200)
        c.scaleBy(x: 200 / image.size.width, y: -200 / image.size.height)
        MacHost.shared.draw(image.commands, in: c)
        let bytes = Data(bytes: c.data!, count: 160000)
        return { x, y in
            let i = y * 1600 + x * 8
            return Int(bytes[i]) << 16 | Int(bytes[i+1]) << 8 | Int(bytes[i+2])
        }
    }

    func testMappingAndState() throws {
        let state = [em(17,[8]), em(9,[50,50]), em(10,[5,5]), em(11,[100,-100]), em(12,[0,100])]
        let world = [em(33), em(35,[],floats([1,0,0,1,10,0])), em(36,[],floats([1,0,0,1,5,0]) + longs([2]))]
        let p = try render(emf(brush() + state + world + [em(43,[10,10,20,20]), em(34,[-1]), em(43,[5,5,10,10])]))
        XCTAssertEqual(p(45,80), red)
        XCTAssertEqual(p(5,95), red)
        XCTAssertEqual(p(15,80), white)
        XCTAssertEqual(p(45,20), white)
        let q = try render(emf(brush() + [em(17,[3]), em(12,[0,100]), em(43,[0,0,1270,1270])]))
        XCTAssertEqual(q(40,60), red)
        XCTAssertEqual(q(50,50), white)
    }

    func testPensAndLines() throws {
        let base = [em(17,[8]),em(9,[50,50]),em(11,[100,100])]
        let geometric = em(95,[1,0,0,0,0,0x10000,4,0,255,0,0])
        let pen = em(38,[2,0,0,0,0xff0000])
        let p = try render(emf(base + [geometric, em(37,[1]), em(27,[5,10]), em(54,[40,10]),
                                     pen, em(37,[2]), em(40,[1]), em(27,[5,30]), em(54,[40,30])]))
        XCTAssertEqual(p(30,23), red)
        XCTAssertEqual(p(30,25), white)
        XCTAssertEqual(p(30,60), blue)
        XCTAssertEqual(p(30,61), white)
        // 几何笔的虚线按线宽的倍数：线段 3、空 1
        let q = try render(emf([em(95,[1,0,0,0,0,0x10201,4,0,255,0,0]), em(37,[1]), em(27,[10,10]), em(54,[90,10])]))
        XCTAssertEqual(q(14,10), red)
        XCTAssertEqual(q(24,10), white)
        XCTAssertEqual(q(30,10), red)
    }

    /// 细笔的虚线按像素算（线段 18、空 6），比一个单位粗的普通笔画实线（和 EE 的窗口比过）
    func testDashes() throws {
        func row(_ pen: [Int]) throws -> [Bool] {
            let at = try render(emf([em(38, pen), em(37, [1]), em(27, [10, 50]), em(54, [90, 50])]))
            return (10..<90).map { at($0, 50) != white || at($0, 49) != white }
        }
        let thin = try row([1, 1, 1, 0, 0])
        XCTAssertTrue(thin[2...15].allSatisfy { $0 })
        XCTAssertFalse(thin[20])
        XCTAssertTrue(thin[26...40].allSatisfy { $0 })
        XCTAssertTrue(try row([1, 1, 4, 0, 0]).dropFirst().dropLast().allSatisfy { $0 })
    }

    /// 坐标坏掉的虚线不能画上千万段：曾经卡住两分钟
    func testHugeDashedShapeIsQuick() throws {
        let data = emf([em(38, [1, 1, 1, 0, 0]), em(37, [1]), em(42, [10, 10, 900_000_000, 40]), square])
        let start = Date()
        _ = try XCTUnwrap(Metafile.decode(data)).png()
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    /// 设备单位很细的旧图，一个单位宽的笔也看得见
    func testHairlinesStayVisible() throws {
        let box = [0xcdd7, 0x9ac6, 0, 0, 0, 14400, 14400, 1440, 0, 0]
        let body = wm(0x2fa, [0, 1, 0, 0, 0]) + wm(0x12d, [0]) + wm(0x214, [7200, 0]) + wm(0x213, [7200, 14400]) + wm(0)
        let data = words(box + [box.reduce(0, ^)]) + words([1, 9, 0x300]) + longs([9 + body.count / 2]) + words([1]) + longs([8]) + words([0]) + body
        let png = try XCTUnwrap(Metafile.decode(data)?.png()), image = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let bytes = try XCTUnwrap(image.dataProvider?.data as Data?), x = image.width / 2
        XCTAssertGreaterThan((0..<image.height).map { Int(bytes[bytes.startIndex + $0 * image.bytesPerRow + x * 4 + 3]) }.max() ?? 0, 100)
    }

    func testShapesAndHatch() throws {
        let p = try render(emf(brush() + [square, em(44,[50,10,90,40,20,20]), em(42,[10,50,40,90]),
                                          em(39,[2,2,0xff0000,0]), em(37,[2]), em(18,[1]), em(43,[50,50,90,90])]))
        XCTAssertEqual(p(20,20), red)
        XCTAssertEqual(p(51,11), white)
        XCTAssertEqual(p(70,11), red)
        XCTAssertEqual(p(25,70), red)
        XCTAssertEqual(p(11,51), white)
        XCTAssertEqual(p(60,64), blue)
        XCTAssertEqual(p(60,68), white)
    }

    func testArcs() throws {
        let box = [10,10,90,90,90,50,50,10]
        let p = try render(emf(brush() + [em(47,box)]))
        XCTAssertEqual(p(60,40), red)
        XCTAssertEqual(p(40,60), white)
        let q = try render(emf(brush() + [em(46,box)]))
        XCTAssertEqual(q(75,25), red)
        XCTAssertEqual(q(60,40), white)
        let a = try render(emf([em(38,[1,0,5,0,255]),em(37,[1]),em(45,box)]))
        XCTAssertEqual(a(78,22), red)
        XCTAssertEqual(a(60,40), white)
    }

    func testPolyRecords() throws {
        for short in [false, true] {
            func poly(_ id: Int, _ xy: [Int], groups: [Int] = []) -> Data {
                var head = [0,0,100,100]
                if !groups.isEmpty { head.append(groups.count) }
                head += [xy.count / 2] + groups
                return em(id + (short ? 83 : 0), head, short ? words(xy) : longs(xy))
            }
            let a = poly(3,[10,10,40,10,10,40]), b = poly(8,[50,10,90,10,90,40,60,15,80,15,80,25], groups: [3,3])
            let lines = [poly(4,[5,50,45,50]), poly(7,[50,50,90,50,50,60,90,60], groups: [2,2]),
                         poly(2,[5,70,15,70,30,70,45,70]), em(27,[50,80]), poly(5,[60,80,65,80,75,80]), poly(6,[95,80])]
            let p = try render(emf(brush() + [a,b,em(38,[2,0,3,0,0xff0000]),em(37,[2])] + lines))
            XCTAssertEqual(p(15,15), red)
            XCTAssertEqual(p(75,18), white)
            XCTAssertEqual(p(85,18), red)
            for (x,y) in [(30,50),(70,50),(70,60),(20,70),(60,80),(85,80)] { XCTAssertEqual(p(x,y), blue) }
        }
    }

    func testPathsAndClip() throws {
        let triangle = [em(59), em(27,[10,10]), em(54,[90,10]), em(54,[10,90]), em(61), em(60)]
        let p = try render(emf(brush() + triangle + [em(67,[5]), em(30,[20,20,90,90]), em(29,[30,30,40,40]), em(43,[0,0,100,100])]))
        XCTAssertEqual(p(25,25), red)
        for (x,y) in [(15,15),(35,35),(70,70)] { XCTAssertEqual(p(x,y), white) }
        for op in 62...64 {
            let q = try render(emf(brush() + [em(19,[2]),em(38,[2,0,4,0,0xff0000]),em(37,[2])] + triangle + [em(op,[0,0,100,100])]))
            XCTAssertEqual(q(20,20), op == 64 ? white : red)
            XCTAssertEqual(q(40,10), op == 62 ? red : blue)
        }
    }


    func testTextAndSpacing() throws {
        func font(_ angle: Int) -> Data {
            em(82, [1,-18,0,angle,angle,400,0,0], words([65,114,105,97,108] + Array(repeating: 0, count: 27)))
        }
        func text(_ wide: Bool, _ x: Int, _ y: Int) -> Data {
            let head = [0,0,100,100,1,0,0,x,y,2,76,0,0,0,0,0,80]
            return em(wide ? 84 : 83, head, (wide ? words([72,72]) : Data([72,72,0,0])) + longs([40,20]))
        }
        let setup = [em(24,[255]),em(25,[0xff0000]),em(18,[2]),em(22,[24]),font(0),em(37,[1])]
        let p = try render(emf(setup + [text(true,10,30), em(22,[0]), text(false,10,60)]))
        XCTAssertEqual(p(35,25), blue)
        XCTAssertEqual(p(35,45), white)
        XCTAssertEqual(p(35,65), blue)
        func ink(_ p: Pixel, _ x: Int, _ y: Int) -> Bool {
            (x..<x+15).contains { i in (y..<y+15).contains { j in p(i,j) == red } }
        }
        XCTAssertTrue(ink(p,10,15))
        XCTAssertTrue(ink(p,50,15))
        XCTAssertFalse(ink(p,28,15))
        XCTAssertTrue(ink(p,50,60))
        let rotated = try render(emf([font(900),em(37,[1]),em(24,[255]),em(18,[1]),em(22,[24]),text(true,60,90)]))
        XCTAssertTrue(ink(rotated,45,75))
        XCTAssertTrue(ink(rotated,45,35))
        XCTAssertFalse(ink(rotated,60,75))
    }

    func testWMF() throws {
        let objects = [wm(0x2fc,[0,255,0,0]), wm(0x12d,[0]), wm(0x12d,[0x8008])]
        let shapes = [wm(0x1e),wm(0x416,[50,50,0,0]),wm(0x41b,[90,90,10,10]),wm(0x127,[-1]),
                      wm(0x418,[90,90,60,60]),wm(0x1f0,[0]),wm(0x2fa,[0,4,0,0,255]),wm(0x12d,[0]),
                      wm(0x214,[55,10]),wm(0x213,[55,90])]
        for header in [true,false] {
            let p = try render(wmf([wm(0x103,[8]),wm(0x20b,[0,0]),wm(0x20c,[100,100])] + objects + shapes, placeable: header))
            XCTAssertEqual(p(20,20), red)
            XCTAssertEqual(p(60,20), white)
            XCTAssertEqual(p(75,75), red)
            XCTAssertEqual(p(30,55), blue)
        }
        let q = try render(wmf(objects + [wm(0x324,[3,10,10,40,10,10,40]),wm(0x538,[1,3,50,50,90,50,50,90])]))
        XCTAssertEqual(q(15,15), red)
        XCTAssertEqual(q(55,55), red)
    }

    func testWMFText() throws {
        let font = wm(0x2fb,[-16,0,0,0,400,0,0,0,0],Data("Arial\0".utf8))
        let records = [font,wm(0x12d,[0]),wm(0x209,[255,0]),wm(0x102,[1]),wm(0x12e,[24]),
                       wm(0x521,[1,72,30,10]),wm(0xa32,[70,10,2,0,0x4848,40,15])]
        let p = try render(wmf(records))
        for (x,y) in [(10,30),(10,70),(50,70)] {
            XCTAssertTrue((x..<x+15).contains { i in (y-15..<y).contains { j in p(i,j) == red } })
        }
    }

    func testReversedYAndChinese() throws {
        let font = em(82,[1,-20,0,0,0,400,0x86000000,0],words([0x5b8b,0x4f53,0]))
        let setup = [em(17,[8]),em(9,[100,100]),em(11,[100,-100]),em(12,[0,100]),font,em(37,[1]),
                     em(18,[1]),em(22,[24]),em(24,[255])]
        let head = [0,0,100,100,1,0,0,10,50,2,76,0,0,0,0,0,80]
        let text = em(84,head,words([0x4e2d,0x6587]) + longs([50,20]))
        let p = try render(emf(setup + [text]))
        for x in [10,60] {
            XCTAssertTrue((x..<x+20).contains { i in (30..<50).contains { j in p(i,j) < 0xff8888 } })
            XCTAssertEqual(p(x+5,60),white)
        }
    }

    func testUnknownWMFAndShiftedBounds() throws {
        let w = wmf([wm(0xffff),wm(0x12d,[0x8004]),wm(0x41b,[90,90,10,10])])
        XCTAssertEqual(try render(w, missing: ["META_FFFF"])(20,20),0)
        let e = emf(brush() + [em(43,[-30,40,10,60])],bounds: [-50,10,50,110])
        let p = try render(e)
        XCTAssertEqual(p(25,35),red)
        XCTAssertEqual(p(10,35),white)
    }

    func testBareWMFLine() throws {
        let data = wmf([wm(0x214,[15,20]),wm(0x213,[15,80])],placeable: false)
        let p = try render(data)
        XCTAssertEqual(p(50,50),0)
        XCTAssertEqual(p(50,10),white)
    }

    private var dib: Data {
        // 两行分别为红、蓝。正高度 DIB 先放下面一行。
        longs([40,1,2,0x180001,0,8,0,0,0,0]) + Data([255,0,0,0,0,0,255,0])
    }

    func testBitmaps() throws {
        let box = [0,0,100,100], copy = 0xcc0020
        let stretch = em(81,box + [10,10,0,0,1,2,80,40,124,8,0,copy,80,80],dib.prefix(40) + longs([0]) + dib.suffix(8))
        let blt = box + [10,10,80,80,copy,0,0,0x3f800000,0,0,0x3f800000,0,0,0,0]
        let simple = em(76,box + [10,10,1,2,copy,0,0,0x3f800000,0,0,0x3f800000,0,0,0,0,100,40,140,8],dib)
        let t = em(35,[],floats([80,0,0,40,-790,-390]))
        let other = em(77,blt + [108,40,148,8,1,2],dib)
        let w = wm(0xf43,[0x20,0xcc,0,2,1,0,0,80,80,10,10],dib)
        let u = wm(0xb41,[0x20,0xcc,2,1,0,0,80,80,10,10],dib)
        for data in [emf([stretch]),emf([t,simple]),emf([other]),wmf([w]),wmf([u])] {
            let p = try render(data)
            XCTAssertEqual(p(50,15), red)
            XCTAssertEqual(p(50,85), blue)
            XCTAssertEqual(p(5,50), white)
        }
    }

    func testUnsupportedAndPlus() throws {
        func plus(_ flag: Int) -> Data { em(70,[32,0x2b464d45,0x4001 + flag * 65536,28,16,0xdbc01001,1,96,96]) }
        var note = ""
        XCTAssertNil(Metafile.decode(emf([plus(0)])) { note = $0 })
        XCTAssertTrue(note.contains("EMF+"))
        let data = emf([plus(1)] + brush() + [square,em(114),em(114),em(999)])
        let p = try render(data, missing: ["AlphaBlend","EMR_999"])
        XCTAssertEqual(p(20,20), red)
        let first = Metafile.decode(data) { note = $0 }
        XCTAssertEqual(note,"图片里有 2 种内容没有显示")
        XCTAssertTrue(first === Metafile.decode(data))
    }

    func testDamaged() throws {
        for data in [emf(brush() + [square]),wmf([wm(0x41b,[50,50,0,0])])] {
            for i in 0..<data.count { XCTAssertNil(Metafile.decode(data.prefix(i))) }
        }
        let values = [longs([43,0]),em(3,[0,0,0,0,0xffffffff]),em(8,[0,0,0,0,0xffffffff,0xffffffff]),
                      em(95,[1,0,0,0,0,0,0,0,0,0,0xffffffff]),em(35,[],floats([.infinity,0,0,1,0,0])),
                      em(84,[0,0,100,100,1,0,0,0,0,0xffffffff,76,0,0,0,0,0,0]),
                      em(81,[0,0,1,1,0,0,0,0,1,1,80,40,120,8,0,0xcc0020,50,50],longs([40,0x7fffffff,0x7fffffff,0x180001,0,8,0,0,0,0,0,0]))]
        for record in values { XCTAssertNil(Metafile.decode(emf([record]))) }
        XCTAssertNil(Metafile.decode(emf(Array(repeating: em(33), count: 2000))))
        XCTAssertNil(Metafile.decode(wmf([longs([0,0])])))
        XCTAssertNil(Metafile.decode(wmf([wm(0x324,[65535,1,1])])))
        let bad = emf([em(37,[999]), em(40,[888])] + brush() + [square])
        XCTAssertEqual(try render(bad, missing: ["SelectObject","DeleteObject"])(20,20), red)
    }

    private var map: WsdMap {
        var m = WsdMap()
        m.fonts = ["宋体": .init(cjk: "Songti SC"), "Times New Roman": .init(latin: "Times New Roman")]
        return m
    }

    func testWsdPreservesOriginal() throws {
        let data = emf(brush() + [square,em(118)])
        var d = Document(name: "试卷", styles: ParagraphStyleTable()), f = Figure(width: 100, height: 100)
        f.pictures = [.init(name: "图", frame: [0,0,100,100])]
        d.figures = ["图":f]
        d.pictures = ["图":data]
        d.paragraphs = [.init(kind: .body, content: [.figure("图")], style: ParagraphStyle()),
                        .init(kind: .body, content: [.text("甲",.normal)], style: ParagraphStyle())]
        let file = try d.wsdData(map: map)
        var back = try Document.wsd(file, name: "试卷", map: map)
        XCTAssertEqual(back.pictures.values.first, data)
        XCTAssertTrue(back.source?.notes.contains("图片里有 1 种内容没有显示") == true)
        XCTAssertEqual(try back.wsdData(), file)
        back.paragraphs[1].content = [.text("乙",.normal)]
        let changed = try Document.wsd(back.wsdData(), name: "试卷", map: map)
        XCTAssertEqual(changed.paragraphs[1].plainText, "乙")
        XCTAssertEqual(changed.pictures.values.first, data)
        XCTAssertEqual(try render(XCTUnwrap(changed.pictures.values.first), missing: ["GradientFill"])(20,20),red)
    }

    func testWordAndDocumentFile() throws {
        let vector = emf(brush() + [square])
        let old = wmf([wm(0x2fc,[0,255,0,0]),wm(0x12d,[0]),wm(0x41b,[40,40,10,10])])
        for (data,ext) in [(vector,"emf"),(old,"wmf")] {
            var zip = Zip()
            let xml = #"<w:document xmlns:w="w" xmlns:v="v" xmlns:r="r"><w:body><w:p><w:r><w:pict><v:shape style="width:100pt;height:100pt"><v:imagedata r:id="i"/></v:shape></w:pict></w:r></w:p></w:body></w:document>"#
            zip.add("word/document.xml",Data(xml.utf8))
            zip.add("word/_rels/document.xml.rels",Data("<Relationships><Relationship Id=\"i\" Target=\"media/1.\(ext)\"/></Relationships>".utf8))
            zip.add("word/media/1.\(ext)",data)
            let (doc,notes) = try Document.docx(zip.data,name: "图",styles: ParagraphStyleTable(),symbols: map)
            XCTAssertEqual(notes,[])
            let saved = try DocumentFile(doc,markup: Markup()).data(markup: Markup())
            let back = try DocumentFile.read(saved,markup: Markup(),map: map)
            let name = try XCTUnwrap(back.figures.values.first?.pictures?.first?.name)
            XCTAssertEqual(back.pictures[name],data)
            XCTAssertEqual(try render(XCTUnwrap(back.pictures[name]))(20,20),red)
            let wsd = try Document.wsd(back.wsdData(map: map),name: "图",map: map)
            let stored = try XCTUnwrap(wsd.pictures.values.first)
            if ext == "emf" { XCTAssertEqual(stored,data) }
            else { XCTAssertTrue(stored.starts(with: [137,80,78,71])) }
        }
    }

    func testWordCrop() throws {
        let data = emf(brush() + [square])
        var zip = Zip()
        let xml = """
        <w:document xmlns:w="w" xmlns:wp="wp" xmlns:pic="pic" xmlns:a="a" xmlns:r="r">
        <w:body><w:p><w:r><w:drawing><wp:inline><wp:extent cx="635000" cy="635000"/>
        <pic:pic><a:blip r:embed="i"/><a:srcRect r="50000" b="50000"/></pic:pic>
        </wp:inline></w:drawing></w:r></w:p></w:body></w:document>
        """
        zip.add("word/document.xml",Data(xml.utf8))
        zip.add("word/_rels/document.xml.rels",Data(#"<Relationships><Relationship Id="i" Target="media/1.emf"/></Relationships>"#.utf8))
        zip.add("word/media/1.emf",data)
        let (doc,notes) = try Document.docx(zip.data,name: "裁剪",styles: ParagraphStyleTable(),symbols: map)
        XCTAssertEqual(notes,[])
        XCTAssertEqual(doc.pictures.values.first,data)
        XCTAssertEqual(doc.figures.values.first?.pictures?.first?.crop,[0,0,0.5,0.5])
        let wsd = try Document.wsd(doc.wsdData(map: map),name: "图",map: map)
        let png = try XCTUnwrap(wsd.pictures.values.first)
        XCTAssertTrue(png.starts(with: [137,80,78,71]))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData,nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        let c = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(image,in: CGRect(x: -50,y: -50,width: 100,height: 100))
        XCTAssertGreaterThan(c.data!.load(as: UInt8.self),220)
    }
}
