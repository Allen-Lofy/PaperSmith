<img src="qt/platform/AppIcon.svg" width="96" align="right" alt="">

# EduPaper

给数学老师用的软件：写讲义、学案和试卷，管题库，组卷，画图。Mac 和 Windows 共用一套，装好几十兆，不用网页组件。原来叫 PaperSmith。

**现在是 0.1.0 试用版，[点这里下载](https://github.com/Allen-Lofy/EduPaper/releases/latest)。** Mac 要 Apple 芯片、macOS 14 以上，Windows 要 64 位的 10 或 11。打开重要文件前请先备份；Windows 版还没有在很多电脑上试过。以后有新版，软件里会提醒，点一下就能更新。

- **排版**：公式、选项、题号自动排；学生卷和教师卷一键切换；导出 PDF 和 Word。
- **题库**：按知识点或按试卷整理，查重，组卷自动分大题、编题号、算分值。题库就是一个普通文件夹，存在自己电脑上。
- **入库**：Word 在本机识别；扫描件、照片、PDF 用你自己的 AI 密钥识别。识别完先校对再存。
- **画图**：坐标轴、函数图象、几何图，能和 [GeoSketch](https://github.com/Allen-Lofy/GeoSketch) 来回编辑。
- **文件**：自己的 `.edudoc` 是能直接读的文字；也能打开和保存 EduEditer 的 `.wsd`。

怎么用见[出题组卷教程](docs/组卷教程.md)、[从 EE 过来](docs/从EE过来.md)、[AI 密钥怎么弄](docs/AI密钥.md)。

本项目和 EduEditer、MathType、微软没有关系，提到它们只为说明能打开哪些文件。

## 目录

| 位置 | 内容 |
|---|---|
| [core](core/README.md) | 核心：文档、读写 `.wsd`、导出 Word、排版。Swift，不依赖系统接口 |
| [core/windows](core/windows/README.md) | 把核心编成 Windows 的 DLL，在 Mac 上就能编 |
| [qt](qt/README.md) | 界面，Qt Widgets（C++） |
| [bank](bank/README.md) | 题库的规则和数据，C++ 和 SQLite |
| `mac-swift/app/Sources/EduEditor/Resources` | 两边共用的规则和默认值（JSON），以后会搬进 `qt/` |

各份说明里提到的 `对齐/`、`重构计划.md`、`wsd-format.md` 和样本没有公开。

## 编译

需要 macOS 14 以上、Xcode 命令行工具：

```bash
brew install qtbase qtsvg cmake
```

```bash
cd qt && cmake -S . -B build -DCORE_DEBUG=ON && cmake --build build -j8
```

```bash
open qt/build/EduPaper.app
```

测试：

```bash
cd core && swift build --build-tests && bash tests.sh
```

```bash
qt/build/input-tests && qt/build/window-tests && qt/build/library-tests && qt/build/bank/bank-tests
```

打包和编 Windows 版见 [qt/README.md](qt/README.md)。

## 许可证

[AGPL-3.0](LICENSE)，名称和图标另有[补充说明](LICENSE-ADDITIONAL.md)；用它做出来的讲义和试卷归你自己。用到的开源软件见[第三方声明](THIRD-PARTY-NOTICES.md)。
