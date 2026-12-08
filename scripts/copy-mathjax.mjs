// 把 MathJax 复制到 public/vendor，界面离线也能显示公式（不走网络）。
import { copyFileSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const from = join(root, "node_modules/mathjax/es5/tex-svg-full.js");
const to = join(root, "public/vendor/tex-svg-full.js");
mkdirSync(dirname(to), { recursive: true });
copyFileSync(from, to);
