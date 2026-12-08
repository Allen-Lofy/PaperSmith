// TikZ 编辑（plan.md 5.2）：左边代码、右边预览，停止输入 0.6 秒后自动编译。
// 编译用电脑上的 TeX；同样的代码编译过就直接用缓存。

import { useEffect, useRef, useState } from "react";
import { api, assetUrl, errorText } from "../api";
import type { Asset } from "../types";
import { Icon } from "./Icon";

const EXAMPLE = String.raw`\draw[->] (-0.5,0) -- (3,0) node[right] {$x$};
\draw[->] (0,-0.5) -- (0,2.5) node[above] {$y$};
\draw[thick, domain=0:2.6, smooth] plot (\x, {0.3*\x*\x});
\node[below left] at (0,0) {$O$};`;

export function TikzDialog({ initial, onDone, onClose }: { initial?: string; onDone: (a: Asset) => void; onClose: () => void }) {
  const [code, setCode] = useState(initial ?? EXAMPLE);
  const [result, setResult] = useState<Asset | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [tex, setTex] = useState<{ available: boolean; engine: string | null } | null>(null);
  const seq = useRef(0);

  useEffect(() => {
    api.texStatus().then(setTex).catch(() => setTex({ available: false, engine: null }));
  }, []);

  // 停止输入 0.6 秒后编译；只用最后一次的结果
  useEffect(() => {
    if (!tex?.available) return;
    const n = ++seq.current;
    const t = setTimeout(async () => {
      setBusy(true);
      try {
        const a = await api.renderTikz(code);
        if (n === seq.current) {
          setResult(a);
          setError(null);
        }
      } catch (e) {
        if (n === seq.current) setError(errorText(e));
      } finally {
        if (n === seq.current) setBusy(false);
      }
    }, 600);
    return () => clearTimeout(t);
  }, [code, tex?.available]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  return (
    <div className="sheet-backdrop" onMouseDown={onClose}>
      <div className="sheet tikz-sheet" role="dialog" aria-modal="true" aria-label="TikZ 配图" onMouseDown={(e) => e.stopPropagation()}>
        <header className="sheet-head">
          <h3>TikZ 配图</h3>
          <button type="button" className="ghost-icon" title="关闭（Esc）" onClick={onClose}>
            <Icon name="close" />
          </button>
        </header>
        <div className="tikz-body">
          <div className="tikz-code">
            <textarea value={code} onChange={(e) => setCode(e.target.value)} spellCheck={false} autoFocus aria-label="TikZ 代码" />
            <p className="hint-text">
              只写 tikzpicture 里面的内容也行；开头的 \usepackage、\usetikzlibrary 会放进导言区。有汉字时自动用 xelatex。
            </p>
          </div>
          <div className="tikz-preview">
            {tex && !tex.available ? (
              <p className="tikz-msg">没有找到 TeX，编译不了 TikZ。装了 TeX Live 或 MacTeX 后重新打开 PaperSmith 就能用。</p>
            ) : (
              <>
                <div className={`tikz-canvas${busy ? " busy" : ""}`}>
                  {result ? <img src={assetUrl(result.key)} alt="TikZ 预览" /> : <p className="tikz-msg">{busy ? "编译中…" : "写好代码后自动编译"}</p>}
                </div>
                <p className={error ? "tikz-status error" : "tikz-status"}>{error ?? (busy ? "编译中…" : result ? "编译成功" : "")}</p>
              </>
            )}
          </div>
        </div>
        <footer className="sheet-foot">
          <span className="hint-text">{tex?.engine ? `用的是 ${tex.engine}` : ""}</span>
          <span className="spacer" />
          <button type="button" onClick={onClose}>
            取消
          </button>
          <button type="button" className="primary" disabled={!result || !!error || busy} onClick={() => result && onDone(result)}>
            用这张图
          </button>
        </footer>
      </div>
    </div>
  );
}
