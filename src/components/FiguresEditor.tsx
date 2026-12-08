// 编辑面板里的配图：加图片、加 TikZ、改大小和图注，以及每张图的位置、环绕、对齐。
// 位置也可以直接在纸上拖；图片也可以粘贴或拖进编辑面板（见 QuestionEditor）。

import { useRef, useState } from "react";
import { api, assetUrl, errorText } from "../api";
import { addFigures, ALIGN_NAMES, columnsAt, figureFromAsset, importFiles, placed, splitParagraphs, withPlacement, WRAP_NAMES } from "../figures";
import type { Asset, FigureAlign, FigureWrap, WithFigures } from "../types";
import { Icon } from "./Icon";
import { TikzDialog } from "./TikzDialog";

type Part = WithFigures & { stem?: string };

interface Props {
  part: Part;
  onChange: (next: Part) => void;
  onError: (msg: string) => void;
  /** 小问里的配图用更紧凑的样子 */
  compact?: boolean;
}

export function FiguresEditor({ part, onChange, onError, compact }: Props) {
  const k = splitParagraphs(part.stem ?? "").length;
  const figures = placed(part, k);
  const fileRef = useRef<HTMLInputElement>(null);
  const [tikz, setTikz] = useState<{ index: number | null; code?: string } | null>(null);

  const set = (next: typeof figures, manual = true) => onChange(withPlacement(part, next, manual));
  const patch = (i: number, p: Partial<(typeof figures)[number]>, manual = true) => set(figures.map((x, j) => (j === i ? { ...x, ...p } : x)), manual);
  const add = (assets: Asset[]) => assets.length && onChange(addFigures(part, assets.map(figureFromAsset)));

  const pickFiles = async (files: FileList | null) => {
    if (!files) return;
    try {
      add(await importFiles(files));
    } catch (e) {
      onError(errorText(e));
    }
  };

  const editTikz = async (i: number) => {
    try {
      setTikz({ index: i, code: await api.tikzSource(figures[i].asset) });
    } catch (e) {
      onError(errorText(e));
    }
  };

  const move = (i: number, d: number) => {
    const next = [...figures];
    [next[i], next[i + d]] = [next[i + d], next[i]];
    set(next);
  };

  // 位置选项：开头、第 n 段后、末尾
  const positions = Array.from({ length: k + 1 }, (_, g) => [g, g === 0 ? (k === 0 ? "题干处" : "题干开头") : g === k ? "题干末尾" : `第 ${g} 段后`] as const);

  return (
    <div className={compact ? "figures-editor compact" : "figures-editor"}>
      <div className="text-field-head">
        <span>配图</span>
        <span className="row-tools always">
          <button type="button" className="text-button" onClick={() => fileRef.current?.click()}>
            <Icon name="image" size={13} /> 图片
          </button>
          <button type="button" className="text-button" onClick={() => setTikz({ index: null })}>
            <Icon name="code" size={13} /> TikZ
          </button>
        </span>
      </div>
      <input
        ref={fileRef}
        type="file"
        accept="image/png,image/jpeg,image/gif,image/webp,image/svg+xml"
        multiple
        hidden
        onChange={(e) => {
          pickFiles(e.target.files);
          e.target.value = "";
        }}
      />

      {positions
        .map(([g, name]) => [g, name, figures.filter((f) => f.at === g && f.wrap === "none")] as const)
        .filter(([, , group]) => group.length >= 2)
        .map(([g, name, group]) => {
          const cols = columnsAt(part, g, group);
          return (
            <div key={g} className="group-cols">
              <span>
                {k > 0 ? `${name}的 ${group.length} 张图` : `${group.length} 张图`}，每行
              </span>
              <div className="segmented small">
                {Array.from({ length: Math.min(6, group.length) }, (_, j) => j + 1).map((c) => (
                  <button
                    key={c}
                    type="button"
                    className={c === cols ? "on" : ""}
                    onClick={() => onChange({ ...withPlacement(part, figures), figure_columns: { ...(part.figure_columns ?? {}), [String(g)]: c } })}
                  >
                    {c}
                  </button>
                ))}
              </div>
              <span>张</span>
            </div>
          );
        })}

      {figures.map((f, i) => (
        <div key={`${f.asset}-${i}`} className="figure-row">
          <div className="figure-thumb">
            <img src={assetUrl(f.asset)} alt={f.caption || `图 ${i + 1}`} draggable={false} />
          </div>
          <div className="figure-fields">
            <input type="text" value={f.caption ?? ""} placeholder="图注，如 图 1、甲" aria-label={`第 ${i + 1} 张图的图注`} onChange={(e) => patch(i, { caption: e.target.value }, false)} />
            <label className="width-field">
              <span>大小</span>
              <input
                type="range"
                min={10}
                max={100}
                step={1}
                value={Math.round(f.width * 100)}
                aria-label={`第 ${i + 1} 张图的大小`}
                onChange={(e) => patch(i, { width: Number(e.target.value) / 100 })}
              />
              <span className="width-value">{Math.round(f.width * 100)}%</span>
            </label>
            <div className="placement">
              {k > 0 && (
                <select value={f.at} aria-label="位置" onChange={(e) => patch(i, { at: Number(e.target.value) })}>
                  {positions.map(([g, name]) => (
                    <option key={g} value={g}>
                      {name}
                    </option>
                  ))}
                </select>
              )}
              <select value={f.wrap} aria-label="环绕" onChange={(e) => patch(i, { wrap: e.target.value as FigureWrap })}>
                {(Object.keys(WRAP_NAMES) as FigureWrap[]).map((w) => (
                  <option key={w} value={w}>
                    {WRAP_NAMES[w]}
                  </option>
                ))}
              </select>
              {f.wrap === "none" && (
                <div className="segmented small" role="radiogroup" aria-label="对齐">
                  {(Object.keys(ALIGN_NAMES) as FigureAlign[]).map((a) => (
                    <button
                      key={a}
                      type="button"
                      className={f.align === a ? "on" : ""}
                      title={`在自己的格子里${ALIGN_NAMES[a]}`}
                      onClick={() => patch(i, { align: a })}
                    >
                      {ALIGN_NAMES[a].slice(1)}
                    </button>
                  ))}
                </div>
              )}
            </div>
          </div>
          <div className="figure-tools">
            {f.asset.endsWith(".tex") && (
              <button type="button" className="ghost-icon" title="改 TikZ 代码" onClick={() => editTikz(i)}>
                <Icon name="code" size={13} />
              </button>
            )}
            <button type="button" className="ghost-icon" title="往前" disabled={i === 0} onClick={() => move(i, -1)}>
              <Icon name="up" size={13} />
            </button>
            <button type="button" className="ghost-icon" title="往后" disabled={i === figures.length - 1} onClick={() => move(i, 1)}>
              <Icon name="down" size={13} />
            </button>
            <button type="button" className="ghost-icon" title="去掉这张图" onClick={() => set(figures.filter((_, j) => j !== i))}>
              <Icon name="close" size={13} />
            </button>
          </div>
        </div>
      ))}
      {figures.length > 0 && !compact && <p className="hint-text">位置也可以直接在纸上拖：拖到两段之间、左右边缘（文字环绕），拖右下角改大小。</p>}
      {figures.length === 0 && !compact && <p className="hint-text">也可以直接把图片粘贴（⌘V）或拖进来。</p>}

      {tikz && (
        <TikzDialog
          initial={tikz.code}
          onClose={() => setTikz(null)}
          onDone={(a) => {
            const index = tikz.index;
            setTikz(null);
            if (index === null) add([a]);
            else patch(index, { asset: a.key, aspect: figureFromAsset(a).aspect }, false);
          }}
        />
      )}
    </div>
  );
}
