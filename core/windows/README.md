# Windows 的核心

在 Mac 或 Linux 上把 Swift 核心编成 `CoreAPI.dll`（Windows 64 位）：先编成 wasm，翻译成 C，再用 clang、lld 编成 DLL。对外的函数和 Mac 版完全一样，都是 [edu.h](../Sources/CEdu/include/edu.h)。

| 文件 | 内容 |
|---|---|
| `build.sh` | 全部步骤。结果在 `core/.build/windows/`，没改过就跳过 |
| `wasm2c.py`、`rt.c`、`rt.h`、`env.h` | wasm 翻译成 C，以及内存、出错时的处理。抄自 GeoSketch 的 `windows/kernel/`，那边修了问题要看这里要不要跟着改 |
| `bridge.c` | 转接：外面的指针、回调和核心里 32 位的位置互相换。另一半在 `Sources/CWasm/shim.c` |
| `probe.c`、`check.sh` | 对照检查：同一个小程序在 Mac 和 Wine 里各跑一遍 110 份，比结果 |

工具链借用 GeoSketch 的 `build/wasm-toolchain`（只读），换地方用 `EDU_WASM_TOOLCHAIN`。自动编译时在 Linux 上用官方的 Swift 镜像，见 `.github/workflows/test.yml`。

```bash
bash core/windows/build.sh
```

```bash
EDU_WINE=wine程序的位置 bash core/windows/check.sh 输出目录
```

改了 `edu.h`：`Sources/CWasm/shim.c`、`bridge.c`、`probe.c` 三处都要跟着加。

- 核心出错（越界、嵌套太深）时弹出提示并退出，和 Mac 上崩溃一样，没保存的内容会丢。以后做自动保存时要管这里。
- 只能在一个线程里用。程序的主线程栈要有 8 MB。
- 三角函数最后一位和 Mac 不同，有旋转图形的页，画图坐标会差约 1e-11 磅。
