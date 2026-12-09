// 配图的显示和纸上拖动（plan.md 5.6）。
//
// 题干按段落排，图插在它的锚点上：同一个位置的几张图排成网格（每行几张可调，每张在自己的格子里
// 靠左、居中或靠右），环绕的图浮在左边或右边，后面的文字绕开它继续排。
// 选中的题可以直接在纸上调：拖图到两段之间或左右边缘、拖右下角改宽度，拖的时候显示落点。
// 拖动用鼠标事件自己处理，不用浏览器的拖放：Mac 程序用的系统网页内核对拖放支持不稳定，常常收不到“放下”。

import { useId, useRef, useState, type ReactNode } from "react";
import { assetUrl } from "../api";
import { ALIGN_NAMES, columnsAt, placed, splitParagraphs, type PlacedFigure } from "../figures";
import type { FigureAlign, FigureWrap, WithFigures } from "../types";
import { Rich } from "./Rich";

export interface FigureEdit {
  onChange: (patch: Partial<WithFigures>) => void;
}

type Target = {
  gap: number;
  wrap: FigureWrap;
  align: FigureAlign;
  /** 插到哪张图前面；空 = 放到这个位置的最后 */
  before: number | null;
  y: number;
  /** 落在网格的某一格时，那一格的位置（高亮用） */
  cell?: { left: number; top: number; width: number; height: number; n: number; insert?: boolean };
};

/** 靠在一起的一行图之间空多少（占栏宽的比例），和导出的 PDF 一样 */
const PACK_GAP = 0.04;

function chunk<T>(items: T[], n: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += Math.max(1, n)) out.push(items.slice(i, i + Math.max(1, n)));
  return out;
}

function FigureImage({ asset, alt }: { asset: string; alt: string }) {
  const [broken, setBroken] = useState(false);
  if (broken) {
    return <span className="fig-missing">{asset.endsWith(".tex") ? "TikZ 图还没编译" : "图片缺失"}</span>;
  }
  return <img src={assetUrl(asset)} alt={alt} draggable={false} onError={() => setBroken(true)} />;
}

export function FigureBlock({
  part,
  text,
  render,
  extra,
  edit,
}: {
  part: WithFigures;
  /** 题干原文（按空行分段） */
  text: string;
  /** 一段文字怎么画 */
  render: (paragraph: string) => ReactNode;
  /** 题干后面紧跟的内容（命题列表等） */
  extra?: ReactNode;
  edit?: FigureEdit;
}) {
  const block = useId();
  const rootRef = useRef<HTMLDivElement>(null);
  const [target, setTarget] = useState<Target | null>(null);
  // 拖动时跟着鼠标走的影子
  const [ghost, setGhost] = useState<{ x: number; y: number; w: number; src: string; i: number } | null>(null);
  // 拖宽度时先在本地改，松手再提交
  const [live, setLive] = useState<{ i: number; w: number } | null>(null);

  const paragraphs = splitParagraphs(text);
  const k = paragraphs.length;
  const figures = placed(part, k).map((f, i) => (live && live.i === i ? { ...f, width: live.w } : f));

  if (figures.length === 0) {
    return (
      <>
        {paragraphs.map((p, i) => (
          <div key={i} className="fb-para">
            {render(p)}
          </div>
        ))}
        {extra}
      </>
    );
  }

  const commit = (next: PlacedFigure[]) => edit?.onChange({ figures: next, figure_layout: undefined, figure_auto: false });

  // ---------- 拖大小 ----------
  const startResize = (e: React.PointerEvent, i: number) => {
    e.preventDefault();
    e.stopPropagation();
    const root = rootRef.current;
    if (!root) return;
    const total = root.getBoundingClientRect().width;
    const startX = e.clientX;
    const f0 = figures[i];
    const start = f0.width;
    // 居中的图两边一起变，所以拖动距离算两倍；靠右、图在右时往左拖是变大
    const factor = f0.wrap === "right" || (f0.wrap === "none" && f0.align === "right") ? -1 : f0.wrap === "none" && f0.align === "center" ? 2 : 1;
    const handle = e.currentTarget as HTMLElement;
    try {
      handle.setPointerCapture(e.pointerId);
    } catch {
      // 拿不到指针捕获时照样能拖
    }
    const width = (ev: PointerEvent) => Math.min(1, Math.max(0.1, Math.round((start + ((ev.clientX - startX) * factor) / total) * 100) / 100));
    const move = (ev: PointerEvent) => setLive({ i, w: width(ev) });
    const up = (ev: PointerEvent) => {
      handle.removeEventListener("pointermove", move);
      handle.removeEventListener("pointerup", up);
      setLive(null);
      commit(figures.map((f, j) => (j === i ? { ...f, width: width(ev) } : f)));
    };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", up);
  };

  // ---------- 拖位置 ----------
  const locate = (clientX: number, clientY: number, from: number): Target | null => {
    const root = rootRef.current;
    if (!root) return null;
    const box = root.getBoundingClientRect();
    const x = clientX - box.left;
    const y = clientY - box.top;
    const w = box.width;
    const gapY = (g: number) => {
      const el = root.querySelector(`[data-gap="${CSS.escape(`${block}-${g}`)}"]`);
      return el ? el.getBoundingClientRect().top - box.top : 0;
    };
    // 先找指针上方最近的位置；指针在某段的下半部分就算放到这一段后面
    let gap = 0;
    for (let i = 0; i <= k; i++) if (gapY(i) <= y + 1) gap = i;
    const para = root.querySelector(`[data-para="${CSS.escape(`${block}-${gap}`)}"]`);
    if (para) {
      const r = para.getBoundingClientRect();
      if (clientY > r.top + r.height / 2 && clientY < r.bottom) gap = Math.min(k, gap + 1);
    }
    const third = (dx: number, width: number): FigureAlign => (dx < width / 3 ? "left" : dx > (width * 2) / 3 ? "right" : "center");
    // 这个位置已经有一组图：看落在网格的哪一格，插到那一格，后面的图依次往后挪
    const group = root.querySelector<HTMLElement>(`[data-grid="${CSS.escape(`${block}-${gap}`)}"]`);
    const grid = group?.querySelector<HTMLElement>(".fb-grid");
    // 靠在一起的一行图：看落在哪一行、在哪两张图之间，插在那里（还是居中）
    if (group && grid && group.dataset.packed && x >= 8 && x <= w - 8) {
      const cols = Number(group.dataset.cols) || 1;
      const rows = [...grid.children] as HTMLElement[];
      const rest = figures.map((f, i) => ({ f, i })).filter(({ f, i }) => f.at === gap && f.wrap === "none" && i !== from);
      const cellsOf = (row: HTMLElement) =>
        ([...row.children] as HTMLElement[])
          .map((c) => ({ c, i: Number(c.querySelector<HTMLElement>("[data-index]")?.dataset.index) }))
          .filter((x) => x.i !== from);
      let r = 0;
      rows.forEach((row, j) => {
        if (clientY >= row.getBoundingClientRect().top - 6) r = j;
      });
      const gr = grid.getBoundingClientRect();
      const lastFull = rest.length % cols === 0;
      let idx: number;
      let bar: { left: number; top: number; height: number };
      if (clientY > gr.bottom + 6 && lastFull) {
        idx = rest.length;
        bar = { left: gr.left + gr.width / 2 - 2, top: gr.bottom + 4, height: 40 };
      } else {
        const before = rows.slice(0, r).reduce((n, row) => n + cellsOf(row).length, 0);
        const cells = cellsOf(rows[r]);
        const pos = cells.filter(({ c }) => {
          const b = c.getBoundingClientRect();
          return clientX > b.left + b.width / 2;
        }).length;
        idx = Math.min(before + pos, rest.length);
        const rb = rows[r].getBoundingClientRect();
        const edge = cells[pos] ? cells[pos].c.getBoundingClientRect().left - 6 : cells.length ? cells[cells.length - 1].c.getBoundingClientRect().right + 4 : rb.left + rb.width / 2;
        bar = { left: edge, top: rb.top, height: rb.height };
      }
      return {
        gap,
        wrap: "none",
        align: "center",
        before: rest[idx]?.i ?? null,
        y: bar.top - box.top,
        cell: { left: bar.left - box.left - 2, top: bar.top - box.top, width: 4, height: bar.height, n: idx + 1, insert: true },
      };
    }
    // 只要这个位置已经有一组图，拖到它上方、中间、下方都按格子算：
    // 在上方算第一行，在下方算最后一行（最后一行满了就另起一行），横向位置决定第几格
    if (group && grid && x >= 8 && x <= w - 8) {
      const r = grid.getBoundingClientRect();
      const cols = Number(group.dataset.cols) || 1;
      const cw = r.width / cols;
      const col = Math.max(0, Math.min(cols - 1, Math.floor((clientX - r.left) / cw)));
      const cells = [...grid.children] as HTMLElement[];
      let rowStart = 0;
      for (let j = 0; j < cells.length; j += cols) if (clientY >= cells[j].getBoundingClientRect().top - 6) rowStart = j;
      const lastFull = cells.length % cols === 0;
      const below = clientY > r.bottom + 6;
      if (below && lastFull) rowStart = cells.length;
      const rest = figures.map((f, i) => ({ f, i })).filter(({ f, i }) => f.at === gap && f.wrap === "none" && i !== from);
      // 被拖的图原来占的格子不算（rest 里没有它），落点最多排到这组的最后
      const idx = Math.min(rowStart + col, rest.length);
      // 高亮放下后它真正所在的那一格
      const hcol = idx % cols;
      const rowBox = cells[idx - hcol]?.getBoundingClientRect();
      const top = rowBox ? rowBox.top - box.top : r.bottom - box.top + 6;
      const height = rowBox?.height ?? cells[0]?.getBoundingClientRect().height ?? 60;
      return {
        gap,
        wrap: "none",
        align: third(clientX - r.left - col * cw, cw),
        before: rest[idx]?.i ?? null,
        y: top,
        cell: { left: r.left - box.left + hcol * cw, top, width: cw, height, n: idx + 1 },
      };
    }
    // 拖出文字区域、到纸的左右留白里：文字环绕，从这一段开始
    if (x < 8 || x > w - 8) {
      const g = Math.min(gap, Math.max(0, k - 1));
      return { gap: g, wrap: x < 8 ? "left" : "right", align: "center", before: null, y: gapY(g) };
    }
    return { gap, wrap: "none", align: third(x, w), before: null, y: gapY(gap) };
  };

  const drop = (t: Target, from: number) => {
    const moving = { ...figures[from], at: t.gap, wrap: t.wrap, align: t.wrap === "none" ? t.align : figures[from].align };
    const rest = figures.filter((_, j) => j !== from);
    let pos = rest.length;
    if (t.before !== null && t.before !== from) pos = rest.indexOf(figures[t.before]);
    rest.splice(pos < 0 ? rest.length : pos, 0, moving);
    commit(rest);
  };

  // 按住图拖动：移动超过 5 像素才算开始拖（只是点一下不算）；松手在题目附近才放下，Esc 取消
  const startMove = (e: React.PointerEvent, i: number) => {
    if (!edit || e.button !== 0 || (e.target as HTMLElement).closest(".fig-handle")) return;
    e.preventDefault();
    const el = e.currentTarget as HTMLElement;
    const rect = el.getBoundingClientRect();
    const sx = e.clientX;
    const sy = e.clientY;
    const src = el.querySelector("img")?.src ?? "";
    let started = false;
    try {
      el.setPointerCapture(e.pointerId);
    } catch {
      // 拿不到指针捕获时照样能拖
    }
    const move = (ev: PointerEvent) => {
      if (!started && Math.hypot(ev.clientX - sx, ev.clientY - sy) < 5) return;
      started = true;
      setGhost({ x: ev.clientX - (sx - rect.left), y: ev.clientY - (sy - rect.top), w: rect.width, src, i });
      setTarget(locate(ev.clientX, ev.clientY, i));
    };
    const stop = () => {
      el.removeEventListener("pointermove", move);
      el.removeEventListener("pointerup", up);
      el.removeEventListener("pointercancel", cancel);
      window.removeEventListener("keydown", esc);
      setGhost(null);
      setTarget(null);
    };
    const up = (ev: PointerEvent) => {
      stop();
      const box = rootRef.current?.getBoundingClientRect();
      const near = box && ev.clientY > box.top - 60 && ev.clientY < box.bottom + 60 && ev.clientX > box.left - 120 && ev.clientX < box.right + 120;
      if (!started || !near) return;
      const t = locate(ev.clientX, ev.clientY, i);
      if (t) drop(t, i);
    };
    const cancel = () => stop();
    const esc = (ev: KeyboardEvent) => ev.key === "Escape" && stop();
    el.addEventListener("pointermove", move);
    el.addEventListener("pointerup", up);
    el.addEventListener("pointercancel", cancel);
    window.addEventListener("keydown", esc);
  };

  // ---------- 画 ----------
  /** cols：所在网格每行几张。宽度存的是占整栏的比例，格子只有 1/cols 栏宽，所以要换算 */
  const fig = (f: PlacedFigure, i: number, cols = 1, fill = false) => (
    <figure
      key={`${f.asset}-${i}`}
      data-fig={block}
      data-index={i}
      className={`fig${f.wrap !== "none" ? ` fig-wrap-${f.wrap}` : ""}${edit ? " editable" : ""}${ghost?.i === i ? " dragged" : ""}`}
      style={{ width: fill ? "100%" : `${Math.min(100, f.width * cols * 100)}%` }}
      onPointerDown={(e) => startMove(e, i)}
    >
      <FigureImage asset={f.asset} alt={f.caption || `图 ${i + 1}`} />
      {f.caption && <figcaption>{f.caption}</figcaption>}
      {edit && (
        <span className="fig-handle" title="拖动改大小" onPointerDown={(e) => startResize(e, i)} onMouseDown={(e) => e.preventDefault()}>
          <span className="fig-width">{Math.round(f.width * 100)}%</span>
        </span>
      )}
    </figure>
  );

  /** 同一位置的一组图：网格，每张一格，格子里各自对齐 */
  const grid = (g: number, row: (readonly [PlacedFigure, number])[]) => {
    const cols = columnsAt(part, g, row.map(([f]) => f));
    const packed = row.every(([f]) => f.align === "center");
    return (
      <div className="fb-group" data-grid={`${block}-${g}`} data-cols={cols} data-packed={packed ? "1" : undefined}>
        {edit && row.length >= 2 && (
          <div className="fig-cols" onClick={(e) => e.stopPropagation()}>
            <span>每行</span>
            {Array.from({ length: Math.min(6, row.length) }, (_, j) => j + 1).map((c) => (
              <button
                key={c}
                type="button"
                className={c === cols ? "on" : ""}
                onClick={() => edit.onChange({ figure_columns: { ...(part.figure_columns ?? {}), [String(g)]: c }, figure_auto: false })}
              >
                {c}
              </button>
            ))}
            <span>张</span>
          </div>
        )}
        {packed ? (
          // 都是居中的：按各自的宽度靠在一起，整行居中（和导出的 PDF 一样）
          <div className="fb-grid packed">
            {chunk(row, cols).map((line, r) => {
              const total = line.reduce((n, [f]) => n + f.width, 0) + PACK_GAP * (line.length - 1);
              const scale = total > 1 ? 1 / total : 1;
              return (
                <div key={r} className="fb-row" style={{ columnGap: `${PACK_GAP * scale * 100}%` }}>
                  {line.map(([f, i]) => (
                    <div key={`${f.asset}-${i}`} className="fb-cell" style={{ width: `${f.width * scale * 100}%` }}>
                      {fig(f, i, 1, true)}
                    </div>
                  ))}
                </div>
              );
            })}
          </div>
        ) : (
          <div className="fb-grid" style={{ gridTemplateColumns: `repeat(${cols}, minmax(0, 1fr))` }}>
            {row.map(([f, i]) => (
              <div key={`${f.asset}-${i}`} className={`fb-cell align-${f.align}`}>
                {fig(f, i, cols)}
              </div>
            ))}
          </div>
        )}
      </div>
    );
  };

  const gapContent = (g: number) => {
    const floats = figures.map((f, i) => [f, i] as const).filter(([f]) => f.at === g && f.wrap !== "none");
    const row = figures.map((f, i) => [f, i] as const).filter(([f]) => f.at === g && f.wrap === "none");
    return (
      <>
        <span className="fb-gap" data-gap={`${block}-${g}`} />
        {floats.map(([f, i]) => fig(f, i))}
        {row.length > 0 && grid(g, row)}
      </>
    );
  };

  return (
    <div ref={rootRef} className={`fb${edit ? " editing" : ""}${ghost ? " moving" : ""}`}>
      {paragraphs.map((p, i) => (
        <div key={i} className="fb-seg">
          {gapContent(i)}
          <div className="fb-para" data-para={`${block}-${i}`}>
            {render(p)}
          </div>
        </div>
      ))}
      {extra}
      {gapContent(k)}
      {target?.cell && (
        <div
          className={`fb-target cell${target.cell.insert ? " insert" : ""}`}
          style={{ left: target.cell.left, top: target.cell.top, width: target.cell.width, height: target.cell.height }}
        >
          <span>{target.cell.insert ? `插到这里，第 ${target.cell.n} 张` : `第 ${target.cell.n} 格，${ALIGN_NAMES[target.align]}`}</span>
        </div>
      )}
      {target && !target.cell && (
        <div className={`fb-target ${target.wrap === "none" ? `bar align-${target.align}` : `side side-${target.wrap}`}`} style={{ top: target.y }}>
          <span>{target.wrap === "none" ? `放在这里，${ALIGN_NAMES[target.align]}` : target.wrap === "right" ? "图在右，文字环绕" : "图在左，文字环绕"}</span>
        </div>
      )}
      {ghost && (
        <div className="fig-ghost" style={{ left: ghost.x, top: ghost.y, width: ghost.w }}>
          <img src={ghost.src} alt="" />
        </div>
      )}
    </div>
  );
}

/** 选项是图（plan.md 5.6）：全是图时排成 2×2 或 1×4，看图的宽窄 */
export function FigureOptions({
  options,
  correct,
  teacher,
}: {
  options: { label: string; figure?: string; text: string }[];
  correct: (label: string) => boolean;
  teacher: boolean;
}) {
  const [aspects, setAspects] = useState<Record<string, number>>({});
  const known = options.filter((o) => o.figure && aspects[o.figure] !== undefined);
  const avg = known.length ? known.reduce((s, o) => s + aspects[o.figure!], 0) / known.length : 0.8;
  const cols = options.length === 4 && avg >= 0.7 ? 4 : 2;
  return (
    <div className={`fig-options cols-${cols}`}>
      {options.map((o) => (
        <div key={o.label} className={teacher && correct(o.label) ? "fig-option correct" : "fig-option"}>
          {o.figure && (
            <img
              src={assetUrl(o.figure)}
              alt={`选项 ${o.label}`}
              draggable={false}
              onLoad={(e) => {
                const img = e.currentTarget;
                if (img.naturalWidth) setAspects((a) => ({ ...a, [o.figure!]: img.naturalHeight / img.naturalWidth }));
              }}
            />
          )}
          <span className="fig-option-label">
            {o.label}. {o.text && <Rich text={o.text} inline />}
          </span>
        </div>
      ))}
    </div>
  );
}
