import CoreAPI
import CoreBase

// 经 C 接口打开、写回一份文档，查精简环境里的结果和 Mac 上是否相同，也用来量体积。
// CoreProbe wsd.json 输入.wsd 输出（不带扩展名）
final class Box { var data = Data() }
let args = CommandLine.arguments
guard args.count == 4, let rules = try? Data(contentsOf: URL(filePath: args[1])), let input = try? Data(contentsOf: URL(filePath: args[2])) else { print("用法：CoreProbe wsd.json 输入.wsd 输出"); exit(2) }
_ = rules.withUnsafeBytes { setConfig("wsd", $0.baseAddress!, Int64($0.count)) }
guard let doc = input.withUnsafeBytes({ openDocument($0.baseAddress!, Int64($0.count), nil, nil) }) else { print("打不开"); exit(1) }
let count = outputPages(doc)
var line = "\(count) 页 \((0..<count).map { n -> Int64 in let d = page(doc, n, 8)!; defer { freeDrawing(d) }; var size: Int64 = 0; _ = drawingBytes(d, &size); return size }) 字节指令"
for (kind, name) in [(Int32(0), "wsd"), (1, "docx")] {
    let box = Box()
    let isDone = save(doc, kind, Unmanaged.passUnretained(box).toOpaque()) { sink, bytes, count in
        Unmanaged<Box>.fromOpaque(sink!).takeUnretainedValue().data = Data(bytes: bytes!, count: Int(count))
    }
    guard isDone != 0 else { line += "，写不了 \(name)"; continue }
    try box.data.write(to: URL(filePath: args[3] + "." + name))
    line += "，\(name) \(box.data.count) 字节"
}
closeDocument(doc)
print(line)
