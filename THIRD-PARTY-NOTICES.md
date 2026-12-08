# 第三方软件

PaperSmith 用到下面这些开源软件，随程序分发的部分保留它们各自的许可证。

| 软件 | 用途 | 许可证 |
|---|---|---|
| [Tauri](https://tauri.app) | 桌面外壳 | MIT / Apache-2.0 |
| [React](https://react.dev) | 界面 | MIT |
| [MathJax](https://www.mathjax.org) | 公式显示 | Apache-2.0 |
| [marked](https://marked.js.org) | Markdown | MIT |
| [SQLite](https://sqlite.org)（经 [rusqlite](https://github.com/rusqlite/rusqlite)） | 题库数据库 | 公有领域 / MIT |
| [serde](https://serde.rs)、[thiserror](https://github.com/dtolnay/thiserror)、[dirs](https://github.com/dirs-dev/dirs-rs) | Rust 基础库 | MIT / Apache-2.0 |

完整的依赖清单见 `package-lock.json` 和 `src-tauri/Cargo.lock`。
