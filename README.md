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

加一批测试题（覆盖全部内置题型和几个学科，都带标签“测试题”），或者把它们删掉：

```bash
cd src-tauri
cargo run --example seed                  # 加到默认题库；也可以在后面写题库文件夹
cargo run --example seed -- --remove      # 删掉所有带“测试题”标签的题
```

## 目录

```
src-tauri/src/library/   题库：表结构、题目增删改查、全文搜索、题型、知识点
src-tauri/src/commands.rs  给界面调用的命令
src/                     界面（React + MathJax）
```

## 许可证

[AGPL-3.0](LICENSE)，补充说明见 [LICENSE-ADDITIONAL.md](LICENSE-ADDITIONAL.md)：你用 PaperSmith 整理的题库、试卷、导出的文件都归你；“PaperSmith”“卷匠”的名称和图标不随许可证授权。第三方软件见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。
