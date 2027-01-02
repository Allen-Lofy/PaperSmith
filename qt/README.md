# Qt 界面

两个系统共用的界面，用 Qt Widgets 写。只负责显示和输入；文档、排版、文件都在 `core/`，经 C 接口 [edu.h](../core/Sources/CEdu/include/edu.h) 调用。

现在做到阶段 6：编辑、样式、出卷，题库和组卷，绘图和 GeoSketch 互通。功能区里灰着的按钮还没做。

| 位置 | 内容 |
|---|---|
| `src/Core` | 包装 C 接口 |
| `src/Fonts` | 选字体、量字、字形轮廓、读图片，供核心回调 |
| `src/Drawing` | 把核心给的绘图指令画出来，屏幕、缩略图、PDF 共用 |
| `src/Pdf` | 导出 PDF |
| `src/PageView` | 编辑区：按键、输入法、鼠标、光标、选区 |
| `src/WordList` | 公式提示的候选列表和预览，浮在光标下面，不抢焦点。常用程度、分族、打字成形的规则在 `hints.json` |
| `src/PageList` | 左边的缩略图 |
| `src/MainWindow` | 菜单、工具栏、打开和保存 |
| `src/Ribbon` | 功能区，页签和按钮全部读 `ribbon.json` |
| `src/FormView` | 照核心给的说明画一串控件：选项、数字、颜色、卡片、小图、表格。右侧栏和各个窗口都用它 |
| `src/SheetWindow` | 弹出的窗口，内容是 `FormView`，拼版和学案模板时旁边加纸面预览 |
| `src/ExportCheckDialog` | 导出、打印前查出的问题：缺字、坏图、超出纸面先问一声；没答案、题号不连只在状态栏提醒 |
| `src/Clipboard.h` | 复制时放哪几种格式、粘进来的 RTF 怎么收，编辑页、改题窗口、题库共用 |
| `src/Side` | 左侧导航、右侧栏 |
| `src/StartPanel` | 白纸上的开头，卡片写在 `resources/commands.json` 的 `start` |
| `src/MathGuide` | 打数学时右下角的小抄，内容在 `resources/help.json` 的 `math` |
| `src/Guides` | “帮助”里的说明页（`docs/` 里的同一份），示例卷和示例题（`resources/samples.json`） |
| `src/Help` | 按钮的说明、变灰的原因、搜索用的别的说法、状态栏跟着光标的一句话，文字都在 `resources/help.json` |
| `src/SearchBar`、`src/Finder` | 查找替换；按名字找命令 |
| `src/Ruler` | 标尺和制表位种类 |
| `src/Storage` | 用户的模板、样式、收藏，没保存的草稿，原件备份 |
| `src/Theme` | 读 `theme.json`，生成样式表和图标 |
| `src/Platform` | 只有某个系统才有的东西，和 GeoSketch、EduEditer 的剪贴板格式、打开方式也在这里 |
| `src/play/` | 播放：`Player` 全屏窗口和翻页、步骤、滚动，`Effects` 入场和换页的画法，`Ink` 画笔，`MediaView`（`Media_mac.mm`、`Media_win.cpp`）放音视频，`MediaBar` 是控件，`Playing` 把核心给的步骤接过来。效果的名字、画笔、时间都在 `play.json` |
| `src/bank/` | 题库，嵌在主窗口里，左边那条切换：`BankWindow` 是外壳，`BankTree`、`QuestionList`、`BankSide` 是左中右三栏，`QuestionSheet` 改题，`ShareSheet` 存出和导入题目包，`PaperPane` 是编辑页左侧的“组卷”，`CollectSheet` 从编辑器收题，`FilesPage` 是资料页和加文件的窗口，`SystemFile_*` 靠系统看资料的样子、取文字、打开，`BankSettings` 设置。入库：`ReadingPage` 是入库页（选文件夹、后台复制、导入汇总在 `ReadingBatch.cpp`），`ScanView` 画原卷、题框和可拖的配图框，`ReadingQueue` 在后台排队识别，`DocIntake` 在本机认 Word、`.wsd`、`.edudoc`，`DraftHelper` 在后台写解析、重绘配图，`TopicSorter` 归章节（提示词在 `resources/sorting.txt`，`edu-check sort` 能真的跑一遍算准确率），`Solving` 是写解析要问哪几遍，`DraftAnswers` 读它们的回答，`QuestionSolver` 是编辑页的“AI 写解析”，`AiSheet` 填识别服务和两个开关。规则和数据在 [bank/](../bank/README.md) |
| `src/scan/` | 认卷子，不依赖界面：`PdfPages_*` 把 PDF 画成图，`Layout` 找行和图，`Clean` 分版、盖姓名栏、去彩色笔迹、认答题纸，`Reader` 准备图片、对行、裁配图、比较两遍的结果，`Reading` 是一页的流程，`Reply` 把回答变成题目，`Ai` 和 `Web_*` 发请求。提示词是 `reading.txt`、`closeup.txt`、`judging.txt`、`small.txt`（放大认分数指数），服务商在 `ai.json` |
| `resources/commands.json` | 命令的名字、快捷键，菜单和工具栏的次序 |
| `resources/icons/ribbon/` | 功能区的图标，文件名就是 `ribbon.json` 里写的图标名。都是自己画的，20×20 的线条，`currentColor` 随深浅色换 |
| `resources/faces.json` | 各系统上字体名字对应哪种字体 |
| `tests/` | `InputTests` 是按键、输入法、鼠标，`WindowTests` 是面板、窗口和几份文档，`LibraryTests` 是题库的界面（含入库页，识别用假的），`ReaderTests`、`AiTests`、`QueueTests`、`HelperTests` 是认卷子、请求、排队、写解析和重绘，全用现画的假卷子和本机的假服务，`SystemFileTests` 是靠系统看资料 |
| `tools/check.cpp` | 检查工具，不弹窗口，用法见文件开头 |

规则和默认值（`wsd.json`、`styles.json`、`theme.json` 等）和旧版读同一份，在 `mac-swift/app/Sources/EduEditor/Resources`，到阶段 4 整体挪出来。

## 编译

要先装 Qt 6.8 以上和 CMake（Mac 上是 `brew install qtbase qtsvg cmake`）。

```bash
cd qt && cmake -S . -B build -DCORE_DEBUG=ON && cmake --build build -j8
```

`CORE_DEBUG=ON` 时核心编调试版，改核心后只等几秒，但排版慢几倍。

## 自动更新

- 规则在 `src/Updater`，窗口在 `src/UpdateSheet`，地址、允许的主机、多久查一次在 `resources/update.json`。版本号只写在 `CMakeLists.txt` 的 `project(EduPaper VERSION …)`。
- 从 GitHub 的最新正式发布里找 `EduPaper-版本-Mac.zip`、`EduPaper-版本-Windows.zip`，**附件名不能改**。大小和 GitHub 给的 SHA-256 对得上才装；草稿和预发布不算。
- 新版解压到程序自己的文件夹，由新程序带 `--finish-update` 启动，等旧程序退出后换上去；换不成就放回旧版，下次打开说明原因。Windows 只换压缩包里有的文件。
- 可信的根据是 GitHub 账号和 HTTPS，程序本身没有开发者签名。
- 发布以后连真的 GitHub 走一遍：`EDU_UPDATE_LIVE=1 qt/build/update-tests live`。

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
qt/build/input-tests && qt/build/window-tests && qt/build/library-tests && qt/build/bank/bank-tests && qt/build/bank/files-tests && qt/build/bank/imports-tests && qt/build/systemfile-tests && qt/build/layout-tests && qt/build/web-tests && qt/build/update-tests && qt/build/ai-tests && qt/build/reader-tests && qt/build/queue-tests && qt/build/helper-tests && qt/build/play-tests && qt/build/media-tests
```

`media-tests` 用 ffmpeg 现做几段影音，没有就跳过。在 Mac 上设 `MEDIA_FILES=文件夹` 跑一遍，再把同一个文件夹给 Wine，Windows 版也能真放。Wine 要用空的显示驱动（注册表 `Software\Wine\Drivers` 的 `Graphics` 设成 `null`），窗口才建得起来又不上屏幕。

在 Mac 上的 Wine 里，Qt 读到的线程编号都是 0（`gs:0x48` 没有填），会把所有线程当成同一个，跨线程的事件有时送不到。有时还会报“Thread tried to wait on itself”然后崩（`library-tests` 的 `materials` 约五次一次），重跑能过就是它。真的 Windows 没有这个问题。所以在 Wine 里 `library-tests` 要一项一个进程地跑（后面写测试名），靠监视线程的几项会自己跳过。

看播放的画面，不弹窗口：

```bash
qt/build/edu-check play 文件.edudoc 图.png 'hit 0,next,pen 180 420 480 420,wait 500'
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
- 平时编用的是完整的 Qt，打包用精简的。用了新的控件要跑一次 `打包.sh`，精简版里可能关掉了。
- 题库的窗口出错时在底栏提示，不弹窗口。所有写入都经过 `Bank`，会抛 `BankError`，用 `tried` 包着。
- `f()["键"]` 不能直接用 `auto` 接：得到的是指向临时数据的引用，写明 `const QJsonValue`。
- 加一个窗口或面板：在核心的 `CoreAPI/Forms/` 里写有哪些项、改了做什么，界面不用动。要由界面去做的事（选文件、打印）用命令名交给 `MainWindow::ask`。
- 用户文件只有正式程序会读写。测试先用 `Storage::use(临时文件夹)`，不设就什么都不存。
- 键位先看 `commands.json`，没写的取 `keymap.json`。单按左 Alt、双按 Control、空格组合键在 `PageView`、`MainWindow::eventFilter` 里认，时间长短在 `input.json`。
- 编辑区每打一个字都会重画，别在 `paintEvent` 里画整张纸那么大的圆角或半透明图形，很慢。`edu-check speed 文件` 可以量。
- 数学模式里 `^`、`_` 后面管一个字母或一个数，一串用花括号或圆括号括起，照 LaTeX，规则写在核心的 `Editor.typeMath`。“公式”菜单从 `ribbon.json` 生成，快捷键取 `keymap.json`。
- 从二进制里依次读几项时，每项单独一行。写在同一个函数的括号里，Windows 上读的顺序会反。
- Windows 没有的字体换成什么，写在 `resources/faces.json` 的 `win` 里；公式字体 STIX Two 随程序带。
