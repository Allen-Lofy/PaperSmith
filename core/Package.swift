// swift-tools-version:5.10
// 新版的核心：文档、排版、文件读写。Mac 和 Windows 共用。用法见 README.md
import PackageDescription

/// wasm 默认的栈太小，排版的递归会写坏内存。放在内存最前面，用完会马上报错
let stack = ["-Xlinker", "-z", "-Xlinker", "stack-size=8388608", "-Xlinker", "--stack-first", "-Xlinker", "--global-base=8392704", "-Xlinker", "--gc-sections"]

let package = Package(
    name: "EduCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CoreAPI", type: .dynamic, targets: ["CoreAPI"]),
        // 供 Sketch/ 用
        .library(name: "EduModel", targets: ["EduCore", "CoreBase"]),
        .library(name: "HostMac", targets: ["HostMac"]),
    ],
    targets: [
        // 系统差别、几何、绘图指令、正则、压缩。上面几层只引用它，不直接用系统接口
        .target(name: "CoreBase"),
        // 文档模型、命令逻辑、.wsd、Word
        .target(name: "EduCore", dependencies: ["CoreBase"]),
        // 排版，输出绘图指令
        .target(name: "EduLayout", dependencies: ["EduCore", "CoreBase"]),
        // 给界面用的 C 函数
        .target(name: "CEdu"),
        .target(name: "CoreAPI", dependencies: ["EduLayout", "EduCore", "CoreBase", "CEdu"]),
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
        .testTarget(name: "EduLayoutTests", dependencies: ["EduLayout", "EduCore", "CoreBase", "HostMac"]),
    ]
)
