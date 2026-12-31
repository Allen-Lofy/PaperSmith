// swift 转PNG.swift 输入.svg 输出.png [边长]：用系统接口把 SVG 画成 PNG，透明底
import AppKit
let a = CommandLine.arguments, side = a.count > 3 ? Int(a[3])! : 1024
let image = NSImage(contentsOfFile: a[1])!
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current!.imageInterpolation = .high
image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
