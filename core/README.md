# 核心

文档、编辑、`.wsd`、Word、排版。Swift 写成，Mac 和 Windows 共用。不碰界面，不用苹果专有接口，也不用完整的 Foundation。

| 目录 | 内容 |
|---|---|
| `Sources/CoreBase` | 底层小工具：几何和路径、绘图指令、向界面要的功能（`Host`）、正则、压缩、数字和文字 |
| `Sources/EduCore` | 文档模型、编辑和撤销、`.wsd`、Word、出卷、识题。从旧版原样搬来 |
| `Sources/EduCore/Rtf` | 和 Word 复制粘贴用的 RTF。写：Word 导出的结果转成 RTF；读：还原成 Word 的结构，交给 `Docx/DocxImport`。写法照 Word 存出来的，`rtf-textutil.sh` 用系统的转换器核对文字 |
| `Sources/EduCore/Wsd/WsdClip.swift` | 和 EduEditer 复制粘贴用的格式，结构见 `wsd-format.md` 的“剪贴板”。样式表和段落借用 `.wsd` 的读写 |
| `Sources/EduLayout` | 排版，输出绘图指令。从旧版原样搬来。`ExportCheck.swift` 是导出前的检查，只读排版结果 |
| `windows/` | 编 Windows 的 `CoreAPI.dll`，见 [windows/README.md](windows/README.md) |
| `Sources/CWasm`、`Sources/CoreWasm` | 只给 `windows/` 用的转接 |
| `Sources/CoreAPI` | 给界面用的 C 接口：编辑会话、命令、绘图指令、保存。接口写在 `Sources/CEdu/include/edu.h`。`Forms/` 是右侧栏和各个窗口的内容（页面背景、母版页、主题颜色在 `PageSheets.swift`，插入整页在 `InsertPageSheet.swift`，学案和试卷模板在 `LessonSheets.swift` 和 `Lesson.swift`，内置的在 `qt/resources/lessons.json`；公式样式在 `MathLookSheet.swift`，数值存在 `EduCore/MathLook.swift`），`Settings.swift` 是默认值和用户自己的文件，`Actions.swift` 是命令，`Drawing/Parts.swift` 是部件的库、连接点和改参数，图形由 `EduCore/Part.swift` 算；`PlaySheets.swift` 是默认动画、换页效果、音视频和交给播放窗口的每一步（怎么分步由 `EduLayout/Playing.swift` 算，设置在 `EduCore/Playback.swift`，`.wsd` 的读写在 `Wsd/WsdPlay.swift`）；`Words.swift` 是助记符和词典（内置的在 `words.json`），`Bank.swift` 是题库的题和卷怎么排、怎么取回 |
| `Sources/CoreProbe` | 命令行：经 C 函数打开、写回一份文档。查精简环境、量体积用 |
| `Sources/HostMac` | 只在 Mac 上测试和比对用：CoreText 量字，把绘图指令画成 PDF |
| `Sketch/` | GeoSketch 图形和配图互转。内核是 GeoSketch 的固定版本，见 `几何内核版本.txt` |

## 和界面的分界

- 画图：`Renderer` 往 `Canvas` 里画，得到一串 `DrawCommand`。每条都带齐颜色、线型和变换，界面只管照着画，不用记状态。坐标向下。
- 量字、读图片：核心只通过 `Host.services` 去问，要的东西都列在 `CoreBase/Host.swift`。程序启动时设一次。没设时用占位的宽度，汉字一个字高，其余半个。
- 加功能先看能不能用现有的问法，尽量别往 `HostServices` 里加，每加一项 Qt 那边就要多写一项。

## 自己的文件 `.edudoc`

UTF-8 文字，能用记事本读和改。写法在 `EduCore/DocumentText.swift`，JSON 部分在 `JsonTree.swift`。

- 第一行固定是 `EduPaper 文档 格式2`，`#` 开头的行是说明。
- `【正文】` 一段一行：`〔题干 题1 一类〕内容`，公式写在 `$ $` 里。外观另起一行 `  样式 {…}`，只写和同类段落不同的几项。写不成标记的内容（图、表等）写 `  内容 […]`。
- `【题库来源】` 从题库排进来的题，一行一道：`题1 "编号 指纹"`。没有就不写这一节
- 后面依次是版面、分节、显示、图形、样式表、题目编号、段落编号，都是 JSON，没有内容的不写。图片和附带的原 `.wsd` 是 base64，放在最后。
- 早先整份是 JSON 的 `.edudoc` 照样能读。改了写法要加格式号，并保留读旧的。

## 写代码时

- 只写 `import CoreBase`，不直接引用 Foundation、AppKit、CoreGraphics。编 Windows 版时基础库只有 `windows/Essentials/` 里那几样，用了别的会编不过；正则用 `TextPattern`，不用 Swift 自带的，它要多带 1 MB。
- 正则用 `TextPattern`，位置按 UTF-16 算，写法和 `NSRegularExpression` 一样。用不到的写法会报错，不会悄悄认错。
- 题库交来的 JSON 是什么样，见 [bank/README.md](../bank/README.md)。`BankPaper` 把它排成文档、改完拆回去，`BankCollect` 从文档里收题，`Svg` 把 SVG 变成能改的图形。
- `edu_script` 把 GeoSketch 的构造脚本变成能编辑的图形，写 `scripts` 时是一组并排的图，坐标轴、比例、画框统一。`edu_script_guide` 给出脚本写法的说明。画成什么样在 `Drawing/ScriptStyle.swift`，规则照 GeoSketch 的课本样式。
- 阴影、重叠区域的求交由界面算，核心通过 `EduHost.combine` 去问。没接上时按原来的整块涂，交集阴影会涂错。
- 小数用 `fixedText`、`sixDigits`、`plainNumber`，十六进制用 `hexText`，结果和 C 的写法一样。
- `.wsd` 里带最高位的 32 位标记用 `bits32`。
- 排版的递归比较深，栈要留 8 MB（wasm 默认的栈不够时不报错，会写坏内存，表现为卡死）。Windows 主线程默认只有 1 MB，打包时记得调大。

## 命令

```bash
cd core && swift build --build-tests && bash tests.sh
```

和 EE、旧版比对，跑 12 套实验，查精简版，见 [对齐](../对齐/README.md)。
