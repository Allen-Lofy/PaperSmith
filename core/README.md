# 核心

文档、编辑、`.wsd`、Word、排版。Swift 写成，Mac 和 Windows 共用。不碰界面，不用苹果专有接口，也不用完整的 Foundation。

| 目录 | 内容 |
|---|---|
| `Sources/CoreBase` | 底层小工具：几何和路径、绘图指令、向界面要的功能（`Host`）、正则、压缩、数字和文字 |
| `Sources/EduCore` | 文档模型、编辑和撤销、`.wsd`、Word、出卷、识题。从旧版原样搬来 |
| `Sources/EduLayout` | 排版，输出绘图指令。从旧版原样搬来 |
| `windows/` | 编 Windows 的 `CoreAPI.dll`，见 [windows/README.md](windows/README.md) |
| `Sources/CWasm`、`Sources/CoreWasm` | 只给 `windows/` 用的转接 |
| `Sources/CoreAPI` | 给界面用的 C 接口：编辑会话、命令、绘图指令、保存。接口写在 `Sources/CEdu/include/edu.h` |
| `Sources/CoreProbe` | 命令行：经 C 函数打开、写回一份文档。查精简环境、量体积用 |
| `Sources/HostMac` | 只在 Mac 上测试和比对用：CoreText 量字，把绘图指令画成 PDF |
| `Sketch/` | GeoSketch 图形和配图互转。单独成包，因为几何内核还用着完整的 Foundation。内核是 GeoSketch 的固定版本，见 `几何内核版本.txt` |

## 和界面的分界

- 画图：`Renderer` 往 `Canvas` 里画，得到一串 `DrawCommand`。每条都带齐颜色、线型和变换，界面只管照着画，不用记状态。坐标向下。
- 量字、读图片：核心只通过 `Host.services` 去问，要的东西都列在 `CoreBase/Host.swift`。程序启动时设一次。没设时用占位的宽度，汉字一个字高，其余半个。
- 加功能先看能不能用现有的问法，尽量别往 `HostServices` 里加，每加一项 Qt 那边就要多写一项。

## 写代码时

- 只写 `import CoreBase`，不直接引用 Foundation、AppKit、CoreGraphics。哪里不小心用了，精简版会编不过。
- 正则用 `TextPattern`，位置按 UTF-16 算，写法和 `NSRegularExpression` 一样。用不到的写法会报错，不会悄悄认错。
- 小数用 `fixedText`、`sixDigits`、`plainNumber`，十六进制用 `hexText`，结果和 C 的写法一样。
- `.wsd` 里带最高位的 32 位标记用 `bits32`。
- 排版的递归比较深，栈要留 8 MB（wasm 默认的栈不够时不报错，会写坏内存，表现为卡死）。Windows 主线程默认只有 1 MB，打包时记得调大。

## 命令

```bash
cd core && swift build --build-tests && bash tests.sh
```

```bash
cd core/Sketch && swift test
```

和 EE、旧版比对，跑 12 套实验，查精简版，见 [对齐](../对齐/README.md)。
