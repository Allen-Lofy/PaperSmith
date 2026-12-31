# Qt 界面

两个系统共用的界面，用 Qt Widgets 写。只负责显示和输入；文档、排版、文件都在 `core/`，经 C 接口 [edu.h](../core/Sources/CEdu/include/edu.h) 调用。

现在是阶段 2 的小样：打开 `.wsd`、翻页、打字（含输入法）、撤销、保存、导出 PDF。工具栏、公式面板、绘图等到阶段 4 起再搬。

| 位置 | 内容 |
|---|---|
| `src/Core` | 包装 C 接口 |
| `src/Fonts` | 选字体、量字、字形轮廓、读图片，供核心回调 |
| `src/Drawing` | 把核心给的绘图指令画出来，屏幕、缩略图、PDF 共用 |
| `src/Pdf` | 导出 PDF |
| `src/PageView` | 编辑区：按键、输入法、鼠标、光标、选区 |
| `src/PageList` | 左边的缩略图 |
| `src/MainWindow` | 菜单、工具栏、打开和保存 |
| `src/Theme` | 读 `theme.json`，生成样式表和图标 |
| `src/Platform` | 只有某个系统才有的东西 |
| `resources/commands.json` | 命令的名字、快捷键，菜单和工具栏的次序 |
| `resources/faces.json` | 各系统上字体名字对应哪种字体 |
| `tests/` | 按键、输入法、鼠标事件测试 |
| `tools/check.cpp` | 检查工具，不弹窗口，用法见文件开头 |

规则和默认值（`wsd.json`、`styles.json`、`theme.json` 等）和旧版读同一份，在 `mac-swift/app/Sources/EduEditor/Resources`，到阶段 4 整体挪出来。

## 编译

要先装 Qt 6.8 以上和 CMake（Mac 上是 `brew install qtbase qtsvg cmake`）。

```bash
cd qt && cmake -S . -B build -DCORE_DEBUG=ON && cmake --build build -j8
```

`CORE_DEBUG=ON` 时核心编调试版，改核心后只等几秒，但排版慢几倍。

## 打包

打包不用 Homebrew 的 Qt，它带着约 49 MB 用不上的库。先编一份精简的，只要做一次（约 6 分钟，另需 `brew install ninja mingw-w64`；要编 Windows 版也得先编 mac）：

```bash
bash qt/精简Qt.sh mac
```

```bash
bash qt/精简Qt.sh win
```

关掉了什么都列在脚本里。以后要用某个控件却编不过，先看是不是在这里关掉了。

Mac 版（优化编译核心约四分钟）：

```bash
bash qt/打包.sh mac
```

Windows 版，在 Mac 上编，先运行 `core/windows/build.sh`。结果是 `qt/dist/win/`，整个文件夹拷过去就能用：

```bash
bash qt/打包.sh win
```

## 检查

```bash
qt/build/input-tests
```

```bash
bash 对齐/工具/界面导出.sh 输出目录
```

导出 110 份后，用 `对齐/工具/` 的 `比对.py`、`画面.py`、`查PDF.py` 比，见 [对齐/README.md](../对齐/README.md)。

## 自动编译和测试

改了代码推到 main 时，GitHub 自动在 Mac 和 Windows 上编译、跑测试，也可以在网页的 Actions 里手动运行。两边各画一张窗口截图，在运行结果页面下载。配置在 `.github/workflows/test.yml`。

Windows 上用的是 MSYS2 的 Qt，不是打包用的精简版；打包仍在 Mac 上做。

## 要知道的

- Qt 的字号按像素只能是整数，所以统一按 1000 像素排（`Fonts::unit`），画的时候再缩小。
- Qt 导出的 PDF 有四处毛病，已绕过，换 Qt 版本时要重查：
  - 页面大小取成整数。`Pdf.cpp` 写完后改回来。
  - 几个字符共用一个字形时，复制、搜索得到的是编码最小的那个，如“页”变成部首。`Pdf.cpp` 按实际用到的字改对照表。
  - 可变字体的常规、粗体被当成同一种字体，常规字印成粗体。`Fonts.cpp` 写明粗细后分得开。
  - 半透明渐变在苹果的阅读器里整条不画。`Drawing.cpp` 先画成图片。
- 数学模式不经过输入法，变量直接输入，输入法的中英文状态原样保留。
- 第一次盖掉一份不是自己写的 `.wsd` 前，原件先复制到应用数据目录的“原件备份”；备份失败就不保存。
- 导出 PDF 后不自动打开。
- 数学模式里 `^`、`_` 后面管一个字母或一个数，一串用花括号或圆括号括起，照 LaTeX，规则写在核心的 `Editor.typeMath`。“公式”菜单从 `ribbon.json` 生成，快捷键取 `keymap.json`。
- 从二进制里依次读几项时，每项单独一行。写在同一个函数的括号里，Windows 上读的顺序会反。
- Windows 没有的字体换成什么，写在 `resources/faces.json` 的 `win` 里；公式字体 STIX Two 随程序带。
