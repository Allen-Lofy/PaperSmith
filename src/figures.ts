// 配图的位置（plan.md 5.6）：锚点式。每张图记住“放在第几段文字前面”、环绕方式和对齐，
// 不存坐标，所以换纸张、换模板、导出都跟着文字走。录入时按图的数量和长宽比自动摆，老师可以在纸上拖动调整。

import { api } from "./api";
import type { Asset, ChoiceOption, Figure, FigureAlign, FigureWrap, WithFigures } from "./types";

export const WRAP_NAMES: Record<FigureWrap, string> = {
  none: "独占一行",
  right: "图在右，文字环绕",
  left: "图在左，文字环绕",
};

export const ALIGN_NAMES: Record<FigureAlign, string> = { left: "靠左", center: "居中", right: "靠右" };

const round = (x: number) => Math.round(x * 100) / 100;

/** 图的高度不超过栏宽的这么多倍：竖长的图自动窄一些，不会占满半页 */
const MAX_HEIGHT = 0.42;
const fit = (f: Figure, base: number) =>
  f.natural ? round(Math.min(1, f.natural)) : round(Math.max(0.12, Math.min(base, MAX_HEIGHT / (f.aspect ?? 0.75))));

/** 一栏的宽度按 15 cm（约 425 pt）算；dvisvgm 输出的 SVG 尺寸单位是 pt */
const COLUMN_PT = 425;

/** 题干分段：空行隔开的是不同段落 */
export function splitParagraphs(text: string): string[] {
  const parts = text.split(/\n[ \t]*\n/).filter((p) => p.trim());
  return parts.length ? parts : [];
}

export type PlacedFigure = Figure & { at: number; wrap: FigureWrap; align: FigureAlign };

/** 补全每张图的位置；兼容 M2 初版的整体摆法（figure_layout） */
export function placed(part: WithFigures, paragraphs: number): PlacedFigure[] {
  const legacy = part.figure_layout;
  return (part.figures ?? []).map((f) => {
    const wrap: FigureWrap = f.wrap ?? (legacy === "right" ? "right" : "none");
    const at = Math.max(0, Math.min(paragraphs, f.at ?? (wrap === "none" ? paragraphs : 0)));
    // 宽度缺省时给个稳妥的值（后端保存时会按图的尺寸补上，这里只防老数据）
    return { ...f, width: f.width ?? 0.4, wrap, at, align: f.align ?? "center" };
  });
}

/** 写回时用：位置都写进每张图，旧的整体摆法去掉 */
export function withPlacement<T extends WithFigures>(part: T, figures: Figure[], manual = true): T {
  const next = { ...part, figures } as T;
  delete next.figure_layout;
  if (manual) next.figure_auto = false;
  return next;
}

/** 同一位置几张图默认每行几张：4 张以内一行（4 张偏宽的排 2×2），5、6 张每行 3 张，再多每行 4 张 */
export function defaultColumns(figures: Figure[]): number {
  const n = figures.length;
  if (n <= 3) return Math.max(1, n);
  if (n === 4) {
    const avg = figures.reduce((s, f) => s + (f.aspect ?? 0.75), 0) / n;
    return avg < 0.6 ? 2 : 4;
  }
  if (n <= 6) return 3;
  return 4;
}

/** 某个位置的图每行几张（老师设过就用设的，最多 6 张） */
export function columnsAt(part: WithFigures, at: number, group: Figure[]): number {
  const set = part.figure_columns?.[String(at)];
  return Math.max(1, Math.min(6, set ?? defaultColumns(group)));
}

export function figureFromAsset(a: Asset): Figure {
  const aspect = a.width && a.height ? a.height / a.width : 0.75;
  const natural = a.kind === "tikz" && a.width ? round(Math.max(0.08, Math.min(1, a.width / COLUMN_PT))) : undefined;
  return { asset: a.key, width: natural ?? 0.5, caption: "", aspect: round(aspect), ...(natural ? { natural } : {}) };
}

/**
 * 自动摆放：
 * - 一张图放题干右边、文字环绕（竖长的窄一些）；很扁的图或很宽的 TikZ 图放题干末尾、居中；
 * - 2–3 张宽度相近的图在题干末尾排成一行，宽高比差太多时一张一行；
 * - 4 张以上排成一行、自动换行。
 * 图的高度不超过栏宽的 0.42 倍。
 */
export function autoArrange(figures: Figure[], paragraphs: number): { figures: Figure[]; columns?: number } {
  const n = figures.length;
  const aspect = (f: Figure) => f.aspect ?? 0.75;
  const end = { at: paragraphs, wrap: "none" as const, align: "center" as const };
  if (n === 0) return { figures };
  if (n === 1) {
    const a = aspect(figures[0]);
    // 单张图一般放在题干右边、文字环绕（卷子上的习惯）；很扁的图（数轴之类）或很宽的 TikZ 图放题干下方
    const w = fit(figures[0], a > 1.2 ? 0.3 : 0.38);
    if (a >= 0.5 && w <= 0.5) return { figures: [{ ...figures[0], width: w, at: 0, wrap: "right", align: "center" }] };
    return { figures: [{ ...figures[0], width: fit(figures[0], 0.7), ...end }] };
  }
  if (n <= 3) {
    const as = figures.map(aspect);
    if (Math.max(...as) / Math.min(...as) < 2) return { figures: figures.map((f) => ({ ...f, width: fit(f, 0.92 / n), ...end })) };
    // 宽高比差太多：一张一行
    return { figures: figures.map((f) => ({ ...f, width: fit(f, 0.5), ...end })), columns: 1 };
  }
  // 4 张以上排成网格，每张占一格
  const cols = defaultColumns(figures);
  return { figures: figures.map((f) => ({ ...f, width: fit(f, 0.94 / cols), ...end })), columns: cols };
}

/** 加图：还没手动摆过时整体重新自动摆，摆过的只把新图放到末尾 */
export function addFigures<T extends WithFigures & { stem?: string }>(part: T, added: Figure[]): T {
  const paragraphs = splitParagraphs(part.stem ?? "").length;
  const current = placed(part, paragraphs);
  if (part.figure_auto === false) {
    const extra = added.map((f) => ({ ...f, width: fit(f, 0.5), at: paragraphs, wrap: "none" as const, align: "center" as const }));
    return withPlacement(part, [...current, ...extra]);
  }
  const auto = autoArrange([...current, ...added], paragraphs);
  const next = { ...withPlacement(part, auto.figures, false), figure_auto: true };
  const columns = { ...(part.figure_columns ?? {}) };
  if (auto.columns) columns[String(paragraphs)] = auto.columns;
  else delete columns[String(paragraphs)];
  return { ...next, figure_columns: columns };
}

/** 选项全是图时排几列：图偏宽排 2 列（2×2），偏方或偏高排 4 列（1×4） */
export function figureOptionColumns(options: ChoiceOption[], aspects: Map<string, number>): 2 | 4 {
  const as = options.map((o) => (o.figure ? aspects.get(o.figure) ?? 0.75 : 0.75));
  const avg = as.reduce((s, a) => s + a, 0) / Math.max(1, as.length);
  return avg >= 0.7 && options.length === 4 ? 4 : 2;
}

/** 把选中、粘贴、拖进来的文件存进题库 */
export async function importFiles(files: Iterable<File>): Promise<Asset[]> {
  const out: Asset[] = [];
  for (const f of files) {
    if (!f.type.startsWith("image/") && !/\.(png|jpe?g|gif|webp|svg)$/i.test(f.name)) continue;
    out.push(await api.importAsset(new Uint8Array(await f.arrayBuffer())));
  }
  return out;
}

/** 剪贴板或拖放里的图片文件 */
export function imageFiles(data: DataTransfer | null): File[] {
  if (!data) return [];
  return [...data.files].filter((f) => f.type.startsWith("image/") || /\.(png|jpe?g|gif|webp|svg)$/i.test(f.name));
}
