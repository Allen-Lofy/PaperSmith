# 第三方软件和字体

PaperSmith 用到下面这些，它们保留各自的许可证。

| 名称 | 用途 | 许可证 |
|---|---|---|
| [Qt](https://www.qt.io) 6.12.1（qtbase、qtsvg） | 界面 | LGPL-3.0。动态链接，可以自己替换；源码从 Qt 官网取，编译方法见 [精简Qt.sh](qt/精简Qt.sh)，改动见 [qt.patch](qt/platform/qt.patch) |
| [SQLite](https://sqlite.org) | 题库的数据库。Mac 用系统自带的，Windows 版编进程序 | 公有领域 |
| [Swift](https://swift.org) 标准库 | 核心的运行库，只编进 Windows 版 | Apache-2.0，带运行库例外 |
| [GeoSketch](https://github.com/Allen-Lofy/GeoSketch) | 几何内核，以及 wasm 转 C 的工具 | AGPL-3.0，同一作者 |
| [STIX Two](https://github.com/stipub/stixfonts) | 公式字体，随 Windows 版带 | SIL OFL 1.1，全文见 [OFL.txt](qt/resources/fonts/OFL.txt)。正文字体由可变字体拆成四个固定字重 |
| [New Computer Modern](https://ctan.org/pkg/newcomputermodern) 数学字体 | 默认的公式字体，编进程序。由 [裁数学字体.py](qt/platform/裁数学字体.py) 只留用得上的字并改名 PaperSmith Math，字形没有改动 | GUST Font License（即 LPPL 1.3c），全文见 [GUST-FONT-LICENSE.txt](qt/resources/fonts/math/GUST-FONT-LICENSE.txt) |
