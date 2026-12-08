import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { mathReady } from "./render";
import "./styles.css";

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
