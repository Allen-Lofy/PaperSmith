// 题目内容的辅助函数：新建、换题型、填空数同步。

import type { Body, Blank, Question, QuestionType } from "./types";

const UPPER = "ABCDEFGHIJ";

export function optionLabel(i: number): string {
  return UPPER[i] ?? String(i + 1);
}

/** 题干里 {{blank:n}} 的个数 */
export function countBlanks(stem: string): number {
  return (stem.match(/\{\{blank:\s*\d+\s*\}\}/g) ?? []).length;
}

/** 让 blanks 的个数和题干里的空一致：多了截掉，少了补空答案 */
export function syncBlanks(stem: string, blanks: Blank[]): Blank[] {
  const n = countBlanks(stem);
  if (blanks.length === n) return blanks;
  const out = blanks.slice(0, n);
  while (out.length < n) out.push({ answer: "" });
  return out;
}

/** 按出现顺序把空重新编号为 1, 2, 3… */
export function renumberBlanks(stem: string): string {
  let i = 0;
  return stem.replace(/\{\{blank:\s*\d+\s*\}\}/g, () => `{{blank:${++i}}}`);
}

export function emptyBody(t: QuestionType, stem = "", solution = ""): Body {
  switch (t.base) {
    case "choice":
      return {
        kind: "choice",
        multiple: t.multiple,
        stem,
        options: Array.from({ length: t.option_count || 4 }, (_, i) => ({
          label: optionLabel(i),
          text: "",
        })),
        answer: [],
        solution,
      };
    case "judge":
      return { kind: "judge", stem, answer: null, solution };
    case "fill":
      return { kind: "fill", stem, blanks: syncBlanks(stem, []), solution };
    case "solution":
      return { kind: "solution", stem, parts: [], answer: "", solution };
  }
}

/** 换题型：题干、解析保留；同是选择题时选项也保留 */
export function convertBody(body: Body, t: QuestionType): Body {
  if (body.kind === "choice" && t.base === "choice") {
    const answer = t.multiple ? body.answer : body.answer.slice(0, 1);
    return { ...body, multiple: t.multiple, answer };
  }
  return emptyBody(t, body.stem, body.solution ?? "");
}

export function newQuestion(t: QuestionType, subject: string): Question {
  return {
    id: null,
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
