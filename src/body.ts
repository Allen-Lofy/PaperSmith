// 题目内容的辅助函数：新建、换题型、填空数同步、选项标签。

import type { BaseKind, Blank, Body, ChildBody, ChoiceOption, KnowledgePoint, LabelStyle, Question, QuestionType } from "./types";

const LABEL_SETS: Record<Exclude<LabelStyle, "custom">, string[]> = {
  upper: "ABCDEFGHIJ".split(""),
  lower: "abcdefghij".split(""),
  circled: "①②③④⑤⑥⑦⑧⑨⑩".split(""),
  tiangan: "甲乙丙丁戊己庚辛壬癸".split(""),
};

export const LABEL_STYLE_NAMES: Record<LabelStyle, string> = {
  upper: "A B C D",
  lower: "a b c d",
  circled: "① ② ③ ④",
  tiangan: "甲 乙 丙 丁",
  custom: "自己输入",
};

/** 和 Rust 的 option_labels 一致 */
export function optionLabels(style: LabelStyle = "upper", custom = "", n: number): string[] {
  const set = style === "custom" ? custom.split(/[\s,，、]+/).filter(Boolean) : LABEL_SETS[style] ?? LABEL_SETS.upper;
  return Array.from({ length: n }, (_, i) => set[i] ?? String(i + 1));
}

export function labelsFor(t: QuestionType | undefined, n: number): string[] {
  return optionLabels(t?.label_style, t?.custom_labels, n);
}

/** 按题型的标签样式给选项重新编标签 */
export function relabel(options: ChoiceOption[], t: QuestionType | undefined): ChoiceOption[] {
  const labels = labelsFor(t, options.length);
  return options.map((o, i) => ({ ...o, label: labels[i] }));
}

export const CIRCLED = LABEL_SETS.circled;

const BLANK_RE = /\{\{blank:\s*\d+\s*\}\}/g;

/** 题干里 {{blank:n}} 的个数 */
export function countBlanks(stem: string): number {
  return (stem.match(BLANK_RE) ?? []).length;
}

/** 让列表长度和题干里的空一致：多了截掉，少了补 */
export function syncToBlanks<T>(stem: string, list: T[], make: () => T): T[] {
  const n = countBlanks(stem);
  if (list.length === n) return list;
  const out = list.slice(0, n);
  while (out.length < n) out.push(make());
  return out;
}

export function syncBlanks(stem: string, blanks: Blank[]): Blank[] {
  return syncToBlanks(stem, blanks, () => ({ answer: "" }));
}

/** 按出现顺序把空重新编号为 1, 2, 3… */
export function renumberBlanks(stem: string): string {
  let i = 0;
  return stem.replace(BLANK_RE, () => `{{blank:${++i}}}`);
}

function options(t: QuestionType | undefined, n: number): ChoiceOption[] {
  return labelsFor(t, n).map((label) => ({ label, text: "" }));
}

export function emptyBody(t: QuestionType, stem = "", solution = ""): Body {
  const n = t.option_count || 4;
  switch (t.base) {
    case "choice":
      return {
        kind: "choice",
        multiple: t.multiple,
        stem,
        ...(t.statements ? { statements: ["", "", ""] } : {}),
        options: options(t, n),
        answer: [],
        solution,
      };
    case "judge":
      return { kind: "judge", stem, answer: null, solution };
    case "fill":
      return { kind: "fill", stem, blanks: syncBlanks(stem, []), solution };
    case "solution":
      return { kind: "solution", stem, parts: [], answer: "", solution };
    case "group":
      return { kind: "group", stem, children: [], solution };
    case "cloze":
      return { kind: "cloze", stem, items: syncToBlanks(stem, [], () => ({ options: options(t, n), answer: null })), solution };
    case "shared_choice":
      return { kind: "shared_choice", stem, options: options(t, n), answers: syncToBlanks(stem, [], () => null), solution };
    case "essay":
      return { kind: "essay", stem, answer_area: { kind: "grid", count: 800 }, sample: "", solution };
  }
}

/** 题组里新加一道小题 */
export function emptyChild(kind: ChildBody["kind"]): ChildBody {
  const base = { id: kind, name: kind, base: kind, option_count: 4, label_style: "upper", multiple: false } as QuestionType;
  return emptyBody(base) as ChildBody;
}

/** 换题型：题干、解析保留；同是选择题时选项也保留 */
export function convertBody(body: Body, t: QuestionType): Body {
  if (body.kind === "choice" && t.base === "choice") {
    // 选项按新题型的标签样式重编，答案跟着选项走
    const options = relabel(body.options, t);
    const renamed = new Map(body.options.map((o, i) => [o.label, options[i].label]));
    const mapped = body.answer.filter((a) => renamed.has(a)).map((a) => renamed.get(a)!);
    const answer = t.multiple ? mapped : mapped.slice(0, 1);
    const statements = t.statements ? (body.statements?.length ? body.statements : ["", "", ""]) : body.statements;
    return { ...body, multiple: t.multiple, options, answer, statements };
  }
  if (body.kind === t.base) return body;
  return emptyBody(t, body.stem, body.solution ?? "");
}

export function newQuestion(t: QuestionType, subject: string, knowledgePoints: number[] = []): Question {
  return {
    id: null,
    uuid: null,
    revision: 0,
    subject,
    grade: null,
    type_id: t.id,
    difficulty: null,
    body: emptyBody(t),
    fields: {},
    source_year: null,
    source_region: null,
    source_exam: null,
    source_number: null,
    origin: "manual",
    tags: [],
    knowledge_points: knowledgePoints,
    created_at: null,
    updated_at: null,
  };
}

/** 来源的简短说明：2024 全国 高考甲卷 第 3 题 */
export function sourceLabel(q: Question): string {
  const parts = [q.source_year, q.source_region, q.source_exam].filter(Boolean).map(String);
  if (q.source_number) parts.push(`第 ${q.source_number} 题`);
  return parts.join(" ");
}

/** 知识点的完整路径：函数 / 三角函数 / 周期 */
export function kpPath(kps: KnowledgePoint[], id: number): string[] {
  const byId = new Map(kps.map((k) => [k.id, k]));
  const out: string[] = [];
  let cur = byId.get(id);
  while (cur) {
    out.unshift(cur.name);
    cur = cur.parent_id === null ? undefined : byId.get(cur.parent_id);
  }
  return out;
}

export const BASE_NAMES: Record<BaseKind, string> = {
  choice: "选择",
  judge: "判断",
  fill: "填空",
  solution: "解答",
  group: "题组",
  cloze: "完形填空",
  shared_choice: "共用选项",
  essay: "作文",
};
