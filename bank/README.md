# 题库

题目、章节、试卷、配图、查重的规则和数据。C++，只用 Qt Core 和 SQLite，不碰界面。接口全在 [Bank.h](src/Bank.h)，界面在 `qt/src/bank/`，由 `qt/CMakeLists.txt` 一起编。

题型默认值在 `types.json`，章节目录在 `outlines/`。

## 题目内容

一棵 JSON 树，`kind` 决定有哪些项：choice、judge、fill、solution、group、cloze、shared_choice、essay。各种都有 `stem`、`solution`，可以有 `brief`、`figures`；解答题的小问在 `parts`，题组的小题在 `children`。

文字里 `$…$` 是公式，空一行分段，`{{blank:1}}` 是空，`![](asset:文件名)` 是图，还有 `**粗体**` 和 `| 表格 |`。

配图按内容命名，放在 `assets/`。在编辑器里画的图形，或者挪动、缩放过的图片，整个存成 `.figure`（位置、大小、里面的图片都在），取出来还能接着改。

## 交给核心的试卷

`Bank::sheet` 生成，核心的 `BankPaper` 读：

`{title, subtitle, sections: [{title, note, questions: [{body, number, score, columns, lines, source}]}], answers: {place, detail}, pictures: {文件名: base64}, width, isEditing}`

`source` 是“编号 指纹”，指纹取自题目内容。排进文档后跟着题走，`Bank::find(source, &isChanged)` 用它看题库里是不是改过。

- `place`：none、hidden、each、section、end、only；`detail`：answer、brief、full。
- `score` 是几分，`subtitle` 不给时写几题、多少分。分值在卷面上怎么写、怎么读回来都在核心的 `Scores.swift`。
- `width` 是毫米，单独画一道题时用；`isEditing` 是改题，没填的项也留一段。

## 从编辑器收题

核心的 `questions` 查询给出标好的试题，`Bank::collected` 变成题目。自定的规则：有两个以上选项的是选择题，有空又不是三类题的是填空题，其余算解答题；答案认不出来时放进解析。几个空的答案用分号隔开，没用分号时逗号、顿号正好分得匀也认，公式里和括号里的不算；解答题的小问留在题干里，不拆开；甲乙丙丁这样的自定选项标签按普通文字收。

## 资料

接口见 [Files.h](src/Files.h)。学案、原卷和课件存在题库的 `资料/`，可以直接在访达或资源管理器里整理。
第 7 版数据库记相对路径、章节、资料标签、题目出处和搜索索引。路径用 `/`，文件名按 NFC 比较。资料标签随文件关联存放。
复制保留目录和修改时间。同名同内容跳过，同名不同内容加 ` (2)` 等编号。取消时保留已复制好的文件。
跳过隐藏项、下载临时项、iCloud 的点开头占位、快捷方式和符号链接。新名字须符合 Windows 的命名规则。
扫描先认原路径，再用 SHA‑256 核对移动。只有能唯一对应才自动接回。同类候选可人工确认，缺失资料保留原关联。
全文搜索用题库的中文分词。正文由调用方提交，文件内容变化后会重新列入待提取清单。
移到废纸篓后，题目和出处都保留。监听将 300 毫秒内的事件合并，并每 5 秒核对文件夹修改时间。

## 原卷识别入库

接口见 [Imports.h](src/Imports.h)。第 8 版用 `reading_jobs`、`reading_pages`、`reading_drafts` 存卷子、逐页识别原稿和校对草稿。
卷子关联资料编号，改名或移动后继续使用原进度；资料缺失时保留草稿并停派识别。
页码从 1 开始，零页也能建卷。按建卷时间和页码派活，暂停后停派，重开题库时正在识别的页回到待识别。
失败页可重试。重试成功前保留上次原稿，明确跳过的页记为空页，须先重试才接收新的识别结果。
首题标记 `goesOn` 时接到前一个有题页末尾。识别次序任意，前面有未知页时等它出结果再拼。
编辑、手动拆合、跳过或入库后固定草稿。重新识别优先按唯一题号认出原片段，题号缺失或重复时按页内次序认。
拆合时重排空号和配图路径。按题干拆时用字数比例估算题框分界，位置不明的正文配图留在前题。
同卷同题优先标为 `twin`，其他草稿沿用题库查重。题库或草稿变化后重新查。
批量入库保留卷面题号、使用默认来源和章节并关联资料，一次提交。重新校对后再入库会更新原来的题。
`gather` 把已入库的题按卷头上的名字收成一份份卷，大题、题号照原卷排，分几次入库会补进同一份；`reuse` 把草稿记成题库里已有的那道，不存第二份。
删除入库记录会删掉该卷的进度和草稿，资料文件和已入库的题仍可使用。

第 9 版的 `draft_help` 记每道草稿的写解析（`solve`）和重绘配图（`redraw`）：排队、进行中、做完、失败，以及得到的结果。`want` 排一项，`helps` 列要做的，`helped` 写回结果，`helpFailed` 记原因，`undoHelp` 去掉结果。已有解析的题不自动写，印着的答案不改。结果另存，显示和入库时才和草稿合起来；人改过的那几处会锁住，不再被盖掉。

一批卷子记在 `reading_batches`、`reading_batch_items`：先把要复制的全记下（`startBatch`），后台一份份取（`nextCopy`）、复制（`Files::copyForReading`）、登记（`finishCopy`）。复制好、还没改成正式名字时用 `preparedCopy` 记一笔，中途断掉重开接着做。排队时先不打开文件（`startPending`），轮到了再补页数（`opened`）。`accept` 带 `asPaper` 时，存题和收成卷是同一步。

后台复制另开一个数据库连接，所以要写的步骤一开始就占住写锁（`Transaction` 的第二个参数），免得两边读完再写时撞上。

## 归章节

[Sorting.cpp](src/Sorting.cpp)，第 11 版的 `draft_topics` 记每道草稿的进度和结果。`takeSortings` 领几批（一份卷子同时一批），`sorted` 收结果并收拾，`sortingFailed`、`releaseSorting` 放回去。结果里是章节编号，或者要新建的从上到下的名字；`accept` 时才由 `topicAt` 建出来。已经入库、还没有章节的题也会领到。

## 题目包

接口见 [Share.h](src/Share.h)。`.psq` 是 UTF-8 JSON。文件开头记格式、版本、软件、题数和 UTC 导出时间，接着是题目与题型，最后是按内容命名、用 base64 编码的配图。同一配图只存一次。章节用学科和逐级名称，题型和变式用包内顺序关联。资料文件、卷内记录和题库内部编号不随包分享。可编辑图形中的本机音视频链接会在导出时去掉。

可分别省去答案解析和来源。导入先预览题型、章节、大小和已有同题数。默认按学科和名称合并章节、新建缺少的层级，并用题库的精确指纹跳过同题。也可把新题全放进待归类、另存同题，或给新增题加一个标签。同名题型的设置有差异时，用带序号的名字存一份。

单张配图最多 20 MiB，所有配图的原始数据合计最多 256 MiB，包文件最多 384 MiB。配图逐张读取，核对内容后才可入库。数据库写入使用一个事务，失败时收回新配图和题型文件。若进程在导入时中断，重开题库会清理没有提交的文件。导出写完临时文件才换成正式文件。

## 测试

在仓库根目录编译和测试题库、资料、识别入库。资料测试使用临时目录和模拟废纸篓。

```bash
cmake -S . -B build && cmake --build build -j8 && build/bank/bank-tests && build/bank/files-tests && build/bank/imports-tests
```

```bash
cd qt && build/bank/bank-tests && build/bank/share-tests && QT_QPA_PLATFORM=offscreen build/library-tests
```

`library-tests` 是题库界面的测试，用 `tests/示例题库.json`（自编的题）。
