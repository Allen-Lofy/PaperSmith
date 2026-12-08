import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { mathReady } from "./render";
import { inTauri } from "./api";
import "./styles.css";

// Mac 上标题栏融进窗口（tauri.conf.json 的 titleBarStyle: Overlay），左上角要给红绿灯留位置
if (inTauri && /Mac/.test(navigator.userAgent)) document.documentElement.classList.add("mac");

// 等 MathJax 准备好再画界面，公式第一次就能显示；它加载失败时公式显示成源码
mathReady()
  .catch(() => {})
  .finally(() => {
    ReactDOM.createRoot(document.getElementById("root") as HTMLElement).render(
      <React.StrictMode>
        <App />
      </React.StrictMode>,
    );
  });
