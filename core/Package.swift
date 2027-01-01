// swift-tools-version:5.10
// 新版的核心：文档、排版、文件读写。Mac 和 Windows 共用。用法见 README.md
import PackageDescription

/// wasm 默认的栈太小，排版的递归会写坏内存。放在内存最前面，用完会马上报错
let stack = ["-Xlinker", "-z", "-Xlinker", "stack-size=8388608", "-Xlinker", "--stack-first", "-Xlinker", "--global-base=8392704", "-Xlinker", "--gc-sections"]

/// 几何内核用着 Foundation：Mac 上用系统的，编 Windows 版时换成 windows/Foundation 里的小替代
let isWasm = Context.environment["EDU_WASM"] != nil
let foundation: [Target] = isWasm ? [.target(name: "Foundation", dependencies: ["CoreBase"], path: "windows/Foundation")]
    // Mac 上只拿来和系统的对照
    : [.testTarget(name: "EssentialsTests", dependencies: ["Essentials"])]
/// 系统的精简基础库编进去有 4 MB 多，编 Windows 版时用自己的一小份
let small: [SwiftSetting] = isWasm ? [.define("EDU_SMALL")] : []

/// 几何内核里这边没有入口的：模板库、GeoGebra 导入、三维脚本和增量编辑、动图、三视图、拖动立体。二维构造脚本和诊断已编入
let unused = ["TemplateLibrary", "Templates", "SpaceTemplates", "GeoGebraImport", "GeoGebraSpaceImport", "MiniXML",
              "SpaceScript", "SketchEdit", "SpaceEdit", "SpaceThreeViews", "GIFEncoder", "SpaceAngleEdit", "SolidDrag"].map { "GeoKernel/\($0).swift" }

let package = Package(
    name: "EduCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CoreAPI", type: .dynamic, targets: ["CoreAPI"]),
    ],
    targets: foundation + [
        // 系统差别、几何、绘图指令、正则、压缩。上面几层只引用它，不直接用系统接口
        .target(name: "Essentials", path: "windows/Essentials"),
        .target(name: "CoreBase", dependencies: isWasm ? ["Essentials"] : [], swiftSettings: small),
        // 文档模型、命令逻辑、.wsd、Word
        .target(name: "EduCore", dependencies: ["CoreBase"]),
        // 排版，输出绘图指令
        .target(name: "EduLayout", dependencies: ["EduCore", "CoreBase"]),
        // GeoSketch 的几何内核，原样复制，只在那边改，版本见 Sketch/几何内核版本.txt。模板库要读写文件，用不着
        .target(name: "GeoKernel", dependencies: isWasm ? ["Foundation"] : [], path: "Sketch/Sources", exclude: ["EduSketch"] + unused, sources: ["GeoKernel", "Stubs"]),
        // 画板和配图互相转换
        .target(name: "EduSketch", dependencies: ["GeoKernel", "EduCore", "CoreBase"], path: "Sketch/Sources/EduSketch"),
        // 给界面用的 C 函数
        .target(name: "CEdu"),
        .target(name: "CoreAPI", dependencies: ["EduSketch", "GeoKernel", "EduLayout", "EduCore", "CoreBase", "CEdu"]),
        // 经 C 函数打开、写回一份文档，查精简环境，量体积
        .executableTarget(name: "CoreProbe", dependencies: ["CoreAPI", "CoreBase"],
                          linkerSettings: [.unsafeFlags(stack, .when(platforms: [.wasi]))]),
        // 编成 wasm 再翻成 Windows 的 DLL，见 windows/
        .target(name: "CWasm", dependencies: ["CEdu"]),
        .executableTarget(name: "CoreWasm", dependencies: ["CoreAPI", "CWasm"], linkerSettings: [.unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"] + stack, .when(platforms: [.wasi]))]),
        // 只在 Mac 上比对、测试用：用 CoreText 量字，把绘图指令画成 PDF。正式界面由 Qt 实现
        .target(name: "HostMac", dependencies: ["EduLayout", "CoreBase"]),
        .testTarget(name: "CoreBaseTests", dependencies: ["CoreBase", "HostMac"]),
        .testTarget(name: "EduCoreTests", dependencies: ["EduCore", "CoreBase", "HostMac"]),
        .testTarget(name: "CoreAPITests", dependencies: ["CoreAPI", "EduLayout", "EduCore", "CoreBase", "CEdu", "HostMac"]),
        .testTarget(name: "EduSketchTests", dependencies: ["EduSketch", "GeoKernel", "EduCore", "CoreBase", "HostMac"], path: "Sketch/Tests/EduSketchTests"),
        .testTarget(name: "EduLayoutTests", dependencies: ["EduLayout", "EduCore", "CoreBase", "HostMac"]),
    ]
)
