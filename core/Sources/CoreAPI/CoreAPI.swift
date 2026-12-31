import CEdu
import CoreBase
import EduCore
import EduLayout

// edu.h 里各个函数的实现，说明都写在那边。这里只转换类型，做事的是 Editor 和 Commands

private func editor(_ p: OpaquePointer) -> Editor { Unmanaged<Editor>.fromOpaque(UnsafeRawPointer(p)).takeUnretainedValue() }
private func drawing(_ p: OpaquePointer) -> Drawing { Unmanaged<Drawing>.fromOpaque(UnsafeRawPointer(p)).takeUnretainedValue() }
private func give(_ data: Data, _ sink: UnsafeMutableRawPointer?, _ give: EduGive?) { data.withUnsafeBytes { give?(sink, $0.baseAddress, Int64($0.count)) } }
private func reason(_ error: Error) -> Data { Data(units: (error as? LocalizedError)?.errorDescription ?? "\(error)") }
private func string(_ text: UnsafePointer<UInt16>?, _ count: Int32) -> String { text.map { String(decoding: UnsafeBufferPointer(start: $0, count: Int(count)), as: UTF16.self) } ?? "" }

@_cdecl("edu_host")
public func setHost(_ host: UnsafePointer<EduHost>) { Host.services = BridgedHost(host.pointee) }

@_cdecl("edu_config")
public func setConfig(_ name: UnsafePointer<CChar>, _ json: UnsafeRawPointer, _ count: Int64) -> Int32 {
    Settings.shared.load(String(cString: name), Data(bytes: json, count: Int(count))) ? 1 : 0
}

@_cdecl("edu_new")
public func newDocument() -> OpaquePointer? { OpaquePointer(Unmanaged.passRetained(Editor()).toOpaque()) }

@_cdecl("edu_open")
public func openDocument(_ bytes: UnsafeRawPointer, _ count: Int64, _ sink: UnsafeMutableRawPointer?, _ note: EduGive?) -> OpaquePointer? {
    do { return OpaquePointer(Unmanaged.passRetained(try Editor.open(Data(bytes: bytes, count: Int(count)))).toOpaque()) } catch {
        give(reason(error), sink, note)
        return nil
    }
}
@_cdecl("edu_close")
public func closeDocument(_ e: OpaquePointer) { Unmanaged<Editor>.fromOpaque(UnsafeRawPointer(e)).release() }

@_cdecl("edu_save")
public func save(_ e: OpaquePointer, _ kind: Int32, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) -> Int32 {
    guard let format = Editor.Format(rawValue: kind) else { return 0 }
    do { give(try editor(e).data(format), sink, out); return 1 } catch { give(reason(error), sink, out); return 0 }
}
@_cdecl("edu_saved")
public func saved(_ e: OpaquePointer) { editor(e).markSaved() }

@_cdecl("edu_state")
public func state(_ e: OpaquePointer, _ out: UnsafeMutablePointer<EduState>) {
    let e = editor(e), layout = e.layout, caret = layout.rect(of: e.visibleCaret)
    let r = caret?.rect ?? .zero
    out.pointee = EduState(revision: e.revision, pages: Int32(layout.pages.count), caretPage: Int32(caret?.page ?? 0),
                           pageWidth: layout.pageSize.width, pageHeight: layout.pageSize.height,
                           caret: EduRect(x: r.minX, y: r.minY, width: r.width, height: r.height),
                           isMath: e.mode == .math ? 1 : 0, hasSelection: e.text.isEmpty ? 0 : 1, isComposing: e.composition == nil ? 0 : 1,
                           canUndo: e.undos.isEmpty ? 0 : 1, canRedo: e.redos.isEmpty ? 0 : 1, isModified: e.isModified ? 1 : 0)
}

@_cdecl("edu_output_pages")
public func outputPages(_ e: OpaquePointer) -> Int32 { Int32(editor(e).outputLayout.pages.count) }

@_cdecl("edu_page")
public func page(_ e: OpaquePointer, _ page: Int32, _ options: Int32) -> OpaquePointer? {
    let e = editor(e), n = Int(page)
    let commands = options & 8 != 0 ? e.drawOutput(page: n) : e.draw(page: n, aid: options & 1 != 0, marks: options & 2 != 0, guides: options & 4 != 0)
    return OpaquePointer(Unmanaged.passRetained(Drawing(commands)).toOpaque())
}

@_cdecl("edu_rects")
public func rects(_ e: OpaquePointer, _ what: Int32, _ page: Int32, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) {
    let e = editor(e)
    let rects = (what == 0 ? e.selectionRects(page: Int(page)) : e.compositionRects(page: Int(page))).map { EduRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
    rects.withUnsafeBytes { out?(sink, $0.baseAddress, Int64($0.count)) }
}

@_cdecl("edu_drawing_bytes")
public func drawingBytes(_ d: OpaquePointer, _ count: UnsafeMutablePointer<Int64>) -> UnsafeRawPointer? {
    let bytes = drawing(d).bytes
    count.pointee = Int64(bytes.count)
    return UnsafeRawPointer(bytes.baseAddress)
}
@_cdecl("edu_drawing_picture")
public func drawingPicture(_ d: OpaquePointer, _ picture: Int64, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) {
    if let data = drawing(d).pictures[Int(picture)]?.data { give(data, sink, out) }
}
@_cdecl("edu_drawing_free")
public func freeDrawing(_ d: OpaquePointer) { Unmanaged<Drawing>.fromOpaque(UnsafeRawPointer(d)).release() }

@_cdecl("edu_command")
public func command(_ e: OpaquePointer, _ name: UnsafePointer<CChar>, _ extend: Int32) -> Int32 { Commands.run(String(cString: name), in: editor(e), extend: extend != 0) ? 1 : 0 }

@_cdecl("edu_type")
public func type(_ e: OpaquePointer, _ text: UnsafePointer<UInt16>?, _ count: Int32) { editor(e).type(string(text, count)) }

@_cdecl("edu_insert")
public func insert(_ e: OpaquePointer, _ markup: UnsafePointer<UInt16>?, _ count: Int32) { editor(e).insert(markup: string(markup, count)) }

@_cdecl("edu_compose")
public func compose(_ e: OpaquePointer, _ text: UnsafePointer<UInt16>?, _ count: Int32, _ caret: Int32) {
    // 光标按 UTF-16 给，文档里按字算
    editor(e).compose(string(text, count), caret: string(text, min(max(caret, 0), count)).count)
}

@_cdecl("edu_click")
public func click(_ e: OpaquePointer, _ page: Int32, _ x: Double, _ y: Double, _ kind: Int32) {
    if let kind = Editor.Click(rawValue: kind) { editor(e).click(page: Int(page), at: CGPoint(x: x, y: y), kind) }
}

@_cdecl("edu_surrounding")
public func surrounding(_ e: OpaquePointer, _ place: UnsafeMutablePointer<Int32>, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) {
    let s = editor(e).surrounding
    (place[0], place[1]) = (Int32(s.caret), Int32(s.anchor))
    give(Data(units: s.text), sink, out)
}
@_cdecl("edu_copy")
public func copy(_ e: OpaquePointer, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) { give(Data(units: editor(e).plainSelection), sink, out) }
