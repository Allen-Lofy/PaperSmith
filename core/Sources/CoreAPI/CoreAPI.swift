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

/// 交给界面的 JSON。键按次序写，两个系统的结果才一样
func json<T: Encodable>(_ value: T) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try? encoder.encode(value)
}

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
                           isMath: e.mode == .math ? 1 : 0, hasSelection: e.hasSelection ? 1 : 0, isComposing: e.composition == nil ? 0 : 1,
                           canUndo: e.undos.isEmpty ? 0 : 1, canRedo: e.redos.isEmpty ? 0 : 1, isModified: e.isModified ? 1 : 0)
}

@_cdecl("edu_output_pages")
public func outputPages(_ e: OpaquePointer) -> Int32 { Int32(editor(e).outputLayout.pages.count) }

@_cdecl("edu_page")
public func page(_ e: OpaquePointer, _ page: Int32, _ options: Int32) -> OpaquePointer? {
    let e = editor(e), n = Int(page)
    let commands = options & 32 != 0 ? e.drawGrids(page: n) : options & 64 != 0 ? e.drawBoard(page: n) : options & 16 != 0 ? e.drawSheet(page: n) : options & 8 != 0 ? e.drawOutput(page: n) : e.draw(page: n, aid: options & 1 != 0, marks: options & 2 != 0, guides: options & 4 != 0)
    return OpaquePointer(Unmanaged.passRetained(Drawing(commands)).toOpaque())
}

@_cdecl("edu_play_step")
public func playStep(_ e: OpaquePointer, _ page: Int32, _ step: Int32) -> OpaquePointer? {
    OpaquePointer(Unmanaged.passRetained(Drawing(editor(e).drawPlay(page: Int(page), step: Int(step)))).toOpaque())
}

@_cdecl("edu_rects")
public func rects(_ e: OpaquePointer, _ what: Int32, _ page: Int32, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) {
    let e = editor(e)
    let rects = (what == 0 ? e.selectionRects(page: Int(page)) : what == 1 ? e.compositionRects(page: Int(page)) : e.matchRects(page: Int(page))).map { EduRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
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

@_cdecl("edu_command_state")
public func commandState(_ e: OpaquePointer, _ name: UnsafePointer<CChar>) -> Int32 {
    guard let command = Commands.all[String(cString: name)] else { return 0 }
    let e = editor(e)
    return 1 | (command.isEnabled(e) ? 2 : 0) | (command.isOn(e) ? 4 : 0)
}
@_cdecl("edu_set")
public func set(_ e: OpaquePointer, _ name: UnsafePointer<CChar>, _ value: UnsafePointer<UInt16>?, _ count: Int32) -> Int32 { editor(e).set(String(cString: name), string(value, count)) ? 1 : 0 }
@_cdecl("edu_query")
public func query(_ e: OpaquePointer, _ name: UnsafePointer<CChar>, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) { if let data = editor(e).query(String(cString: name)) { give(data, sink, out) } }

@_cdecl("edu_snippet")
public func snippet(_ markup: UnsafePointer<UInt16>?, _ count: Int32, _ size: Double, _ color: UnsafePointer<CChar>, _ box: UnsafeMutablePointer<Double>) -> OpaquePointer? {
    let engine = Settings.shared.engine, canvas = Canvas()
    let snippet = engine.snippet(engine.markup.parse(string(markup, count)), size: size, hex: String(cString: color))
    snippet.draw(in: canvas, at: .zero, options: RenderOptions())
    (box[0], box[1]) = (snippet.size.width, snippet.size.height)
    return OpaquePointer(Unmanaged.passRetained(Drawing(canvas.finish())).toOpaque())
}

@_cdecl("edu_paper")
public func openPaper(_ json: UnsafeRawPointer, _ count: Int64, _ sink: UnsafeMutableRawPointer?, _ note: EduGive?) -> OpaquePointer? {
    do { return OpaquePointer(Unmanaged.passRetained(try Editor.open(paper: Data(bytes: json, count: Int(count)))).toOpaque()) } catch {
        give(reason(error), sink, note)
        return nil
    }
}
@_cdecl("edu_question")
public func question(_ json: UnsafeRawPointer, _ count: Int64, _ box: UnsafeMutablePointer<Double>) -> OpaquePointer? {
    guard let drawn = bankDrawing(Data(bytes: json, count: Int(count))) else { return nil }
    (box[0], box[1]) = (drawn.size.width, drawn.size.height)
    return OpaquePointer(Unmanaged.passRetained(Drawing(drawn.commands)).toOpaque())
}

@_cdecl("edu_script")
public func runScript(_ json: UnsafeRawPointer?, _ count: Int64, _ sink: UnsafeMutableRawPointer?, _ out: EduGive?) -> Int32 {
    let data = json.flatMap { count > 0 && count <= 2 * 1024 * 1024 ? Data(bytes: $0, count: Int(count)) : nil }
    let (ok, payload) = scriptFigure(data)
    give(payload, sink, out)
    return ok ? 1 : 0
}

@_cdecl("edu_script_guide")
public func scriptGuide(_ sink: UnsafeMutableRawPointer?, _ out: EduGive?) {
    give(Data(scriptGuideText.utf8), sink, out)
}

@_cdecl("edu_picture")
public func picture(_ e: OpaquePointer, _ form: UnsafePointer<CChar>, _ index: Int32, _ box: UnsafeMutablePointer<Double>) -> OpaquePointer? {
    guard let p = editor(e).picture(Int(index), in: String(cString: form)) else { return nil }
    let canvas = Canvas()
    p.draw(canvas)
    (box[0], box[1]) = (p.size.width, p.size.height)
    return OpaquePointer(Unmanaged.passRetained(Drawing(canvas.finish())).toOpaque())
}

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
