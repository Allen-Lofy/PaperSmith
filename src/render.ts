// 题目文字 = Markdown + LaTeX 公式（plan.md 5.1）。
// 先把公式和 {{blank:n}} 换成占位符，再交给 Markdown，最后把占位符换成 MathJax 画好的 SVG。

import { Marked } from "marked";
import { assetUrl } from "./api";

declare global {
  interface Window {
    MathJax?: {
      tex2svg: (tex: string, opts: { display: boolean }) => HTMLElement;
      svgStylesheet: () => HTMLStyleElement;
      startup: { promise: Promise<void> };
    };
  }
}

/** MathJax 加载完成后，把它的样式表放进页面（隐藏给读屏用的 MathML、公式居中等） */
export async function mathReady(): Promise<void> {
  const mj = window.MathJax;
  if (!mj?.startup?.promise) return;
  await mj.startup.promise;
  const sheet = mj.svgStylesheet?.();
  if (sheet && !document.getElementById("MJX-SVG-styles")) {
    sheet.id = "MJX-SVG-styles";
    document.head.appendChild(sheet);
  }
}

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
}

// 题目里不允许直接写 HTML：原样显示成文字
const md = new Marked({ gfm: true, breaks: true });
md.use({
  renderer: {
    html: ({ text }) => escapeHtml(text),
    // 文字里的 ![](asset:文件名) 显示题库里的配图；其他地址不加载（题目不该依赖网络）
    image: ({ href, text }) =>
      href.startsWith("asset:")
        ? `<img class="inline-fig" src="${escapeHtml(assetUrl(href.slice(6).trim()))}" alt="${escapeHtml(text)}">`
        : `<span class="img-placeholder">［图 ${escapeHtml(text || href)}］</span>`,
  },
});

export interface MathPiece {
  tex: string;
  display: boolean;
}

/** 把文字里的公式取出来。`\$` 是普通的美元符号；没有闭合的 `$` 原样保留。 */
export function extractMath(text: string): { text: string; math: MathPiece[] } {
  const math: MathPiece[] = [];
  let out = "";
  let i = 0;
  while (i < text.length) {
    const c = text[i];
    if (c === "\\" && text[i + 1] === "$") {
      out += "\\$";
      i += 2;
      continue;
    }
    if (c === "$") {
      const display = text[i + 1] === "$";
      const delim = display ? "$$" : "$";
      let j = i + delim.length;
      let end = -1;
      while (j < text.length) {
        if (text[j] === "\\") {
          j += 2;
          continue;
        }
        if (text.startsWith(delim, j)) {
          end = j;
          break;
        }
        j++;
      }
      const tex = end >= 0 ? text.slice(i + delim.length, end) : "";
      if (end >= 0 && tex.trim()) {
        out += `\uE000M${math.length}\uE001`;
        math.push({ tex, display });
        i = end + delim.length;
        continue;
      }
    }
    out += c;
    i++;
  }
  return { text: out, math };
}

const cache = new Map<string, string>();

export function texToHtml(tex: string, display: boolean): string {
  const key = (display ? "D" : "I") + tex;
  const hit = cache.get(key);
  if (hit !== undefined) return hit;
  let html: string;
  const mj = window.MathJax;
  if (!mj?.tex2svg) {
    return `<span class="math-pending">${escapeHtml(tex)}</span>`;
  }
  try {
    html = mj.tex2svg(tex, { display }).outerHTML;
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    html = `<span class="math-error" title="${escapeHtml(msg)}">${escapeHtml(tex)}</span>`;
  }
  if (cache.size > 2000) cache.clear();
  cache.set(key, html);
  return html;
}

export interface RenderOptions {
  /** 只渲染行内（选项、小问标题），不包 <p> */
  inline?: boolean;
  /** 填空题每空的答案；给了就在横线上显示答案（教师版） */
  blankAnswers?: (string | null | undefined)[];
  /** 语法填空的提示词，显示在空后面的括号里 */
  blankHints?: (string | undefined)[];
  /** 空里写上编号（完形、七选五） */
  numberBlanks?: boolean;
}

export function renderRich(source: string, opts: RenderOptions = {}): string {
  if (!source) return "";
  const { text, math } = extractMath(source);
  const withBlanks = text.replace(/\{\{blank:\s*(\d+)\s*\}\}/g, (_, n) => `\uE000B${n}\uE001`);
  let html = opts.inline ? (md.parseInline(withBlanks) as string) : (md.parse(withBlanks) as string);
  html = html.replace(/\uE000M(\d+)\uE001/g, (_, i) => {
    const m = math[Number(i)];
    return texToHtml(m.tex, m.display);
  });
  html = html.replace(/\uE000B(\d+)\uE001/g, (_, n) => {
    const i = Number(n) - 1;
    const answer = opts.blankAnswers?.[i];
    const hint = opts.blankHints?.[i];
    const no = opts.numberBlanks ? `<span class="blank-number">${n}</span>` : "";
    const inner = answer ? renderRich(answer, { inline: true }) : "";
    const hintHtml = hint ? `<span class="blank-hint">（${renderRich(hint, { inline: true })}）</span>` : "";
    // 放一个零宽字符：空着的空和填了答案的空，下划线都落在同一个位置
    return `<span class="blank${answer ? " filled" : ""}">\u200b${no}${inner}</span>${hintHtml}`;
  });
  return html;
}

/** 去掉公式和 Markdown 记号后的大致长度，用来决定选项排几列 */
export function visibleLength(source: string): number {
  const { text, math } = extractMath(source);
  const mathLen = math.reduce((n, m) => n + m.tex.replace(/\\[a-zA-Z]+|[{}^_\s]/g, "").length, 0);
  const plain = text.replace(/\uE000M\d+\uE001/g, "").replace(/[*_`#>]/g, "");
  let len = mathLen;
  for (const ch of plain) len += /[　-鿿＀-￯]/.test(ch) ? 2 : 1;
  return len;
}
