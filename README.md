<img src="qt/platform/AppIcon.svg" width="96" align="right" alt="">

# PaperSmith

给数学老师用的排版软件：写讲义、学案和试卷，Mac 和 Windows 共用一套。以后会加上题库、组卷、绘图（用 [GeoSketch](https://github.com/Allen-Lofy/GeoSketch) 的几何内核）和白板。

**现在是早期小样**，能打开和保存 `.wsd` 文档、翻页、打字、写公式、撤销、导出 PDF。还不适合日常使用，打开重要文件前请先备份。

2026 年 12 月起换了技术路线，从头重写。之前用 Tauri 写的题库版在提交历史里，最后一版是 `836c5b4`。

## 目录

| 位置 | 内容 |
|---|---|
| [core](core/README.md) | 核心：文档、读写 `.wsd`、导出 Word、排版。Swift，不依赖系统接口 |
| [core/windows](core/windows/README.md) | 把核心编成 Windows 的 DLL，在 Mac 上就能编 |
| [qt](qt/README.md) | 界面，Qt Widgets（C++） |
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
open qt/build/PaperSmith.app
```

测试：

```bash
cd core && swift build --build-tests && bash tests.sh
```

```bash
qt/build/input-tests
```

打包和编 Windows 版见 [qt/README.md](qt/README.md)。

## 许可证

[AGPL-3.0](LICENSE)，名称和图标另有[补充说明](LICENSE-ADDITIONAL.md)；用它做出来的讲义和试卷归你自己。用到的开源软件见[第三方声明](THIRD-PARTY-NOTICES.md)。
