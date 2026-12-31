import AppKit
import XCTest
@testable import EduLayout
@testable import HostMac
/// 由蓝到透明的渐变写进 PDF 后仍然透明，不会印成由蓝到红
final class GradientTests: CoreTestCase {
    func testClearGradientInPDF() throws {
        let box = CGRect(x: 0, y: 0, width: 200, height: 20), space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let colors = [CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0)]
        let gradient = try XCTUnwrap(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]))
        let data = NSMutableData()
        var page = box
        let pdf = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &page, nil))
        pdf.beginPDFPage(nil)
        drawGradient(gradient, isClear: true, from: .zero, to: CGPoint(x: 200, y: 0), in: box, on: pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        let back = try XCTUnwrap(CGContext(data: nil, width: 200, height: 20, bitsPerComponent: 8, bytesPerRow: 800, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        back.setFillColor(.white)
        back.fill(box)
        back.drawPDFPage(try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data)))?.page(at: 1)))
        let bytes = try XCTUnwrap(back.data).assumingMemoryBound(to: UInt8.self)
        func color(_ x: Int) -> [UInt8] { (0..<3).map { bytes[10 * 800 + x * 4 + $0] } }
        XCTAssertLessThan(color(4)[0], 60); XCTAssertGreaterThan(color(4)[2], 200)
        XCTAssertGreaterThan(color(196).min()!, 235, "末端应该几乎是白的：\(color(196))")
    }
}
