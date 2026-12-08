# PaperSmith（卷匠）

开源、本地优先的题库与排版桌面应用：把题目录进自己的题库，再排成试卷、讲义、学案；自带 MCP 服务，AI 可以直接录题、搜题、组卷。

计划和进度见 [plan.md](plan.md)。

## 开发

需要 Node.js 和 Rust（[rustup](https://rustup.rs)）。

```bash
npm install
npm run tauri dev      # 运行桌面程序
npm test               # Rust 测试（题库、搜索、题型校验）
npm run dev            # 只在浏览器里看界面，用内存里的示例数据，不保存
```

默认题库在“文稿/PaperSmith/我的题库”。开发时可以用环境变量 `PAPERSMITH_LIBRARY` 指到别的文件夹，不碰真实题库：

```bash
PAPERSMITH_LIBRARY=/tmp/测试题库 npm run tauri dev
```

## 目录

```
src-tauri/src/library/   题库：表结构、题目增删改查、全文搜索、题型校验
src-tauri/src/commands.rs  给界面调用的命令
src/                     界面（React + MathJax）
```
