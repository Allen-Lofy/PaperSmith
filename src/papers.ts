// 组卷的辅助函数：分值、大题说明、题号，和 Rust 侧（src-tauri/src/export/paper.rs）的规则一致。

import type { ItemScore, Paper, PaperSection, PaperTemplate, Question, QuestionType } from "./types";


/** 一道题的总分：total，或者小问 / 空的分值之和 */
export function itemTotal(score: ItemScore | undefined): number {
  if (!score) return 0;
  if (typeof score.total === "number") return score.total;
  return [...(score.parts ?? []), ...(score.blanks ?? [])].reduce((a, b) => a + b, 0);
}

export function sectionTotal(s: PaperSection): number {
  return s.items.reduce((n, it) => n + itemTotal(it.score), 0);
}

export function paperTotal(p: Paper): number {
  return p.sections.reduce((n, s) => n + sectionTotal(s), 0);
}

export function questionCount(p: Paper): number {
  return p.sections.reduce((n, s) => n + s.items.length, 0);
}

/** 分数显示：5、2.5 */
export function num(x: number): string {
  return Number.isInteger(x) ? String(x) : String(Math.round(x * 100) / 100);
}

const DIGITS = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"];

/** 一、二、…、九十九 */
export function chineseNumber(n: number): string {
  if (n < 10) return DIGITS[n];
  if (n < 20) return `十${n === 10 ? "" : DIGITS[n - 10]}`;
  if (n < 100) return `${DIGITS[Math.floor(n / 10)]}十${n % 10 ? DIGITS[n % 10] : ""}`;
  return String(n);
}

/** 模板加上试卷的覆盖项 */
export function effectiveTemplate(base: PaperTemplate, paper: Paper): PaperTemplate {
  const t = { ...base } as Record<string, unknown>;
  for (const [k, v] of Object.entries(paper.overrides ?? {})) {
    if (k in t && !["id", "name", "builtin", "modified"].includes(k) && v !== undefined) t[k] = v;
  }
  return t as unknown as PaperTemplate;
}

/** 大题编号：“一、”“第一部分　” */
export function sectionNumber(t: PaperTemplate | undefined, i: number): string {
  const n = (t?.section_number ?? "{cn}、").replace("{cn}", chineseNumber(i + 1));
  return /[、.．:：\s　]$/.test(n) ? n : `${n}　`;
}

export function questionLabel(t: PaperTemplate | undefined, n: number): string {
  return (t?.question_number ?? "{n}.").replace("{n}", String(n));
}

/** 题组、完形、七选五在英语卷里占几个题号（小题接着全卷编号） */
export function numbersTaken(t: PaperTemplate | undefined, q: Question | undefined): number {
  if (!t?.continuous_subquestions || !q) return 1;
  const b = q.body;
  if (b.kind === "group") return Math.max(1, b.children.length);
  if (b.kind === "cloze") return Math.max(1, b.items.length);
  if (b.kind === "shared_choice") return Math.max(1, b.answers.length);
  return 1;
}

function perNumber(score: ItemScore, count: number): number[] {
  const parts = [...(score.parts ?? []), ...(score.blanks ?? [])];
  if (parts.length === count) return parts;
  return Array.from({ length: count }, () => itemTotal(score) / count);
}

/** 自动生成的大题说明：“本题共 8 小题，每小题 5 分，共 40 分。”（选择题再加规则） */
export function autoNote(s: PaperSection, questions: Map<number, Question>, types: QuestionType[], t: PaperTemplate | undefined): string {
  const items = s.items.filter((it) => questions.has(it.question_id));
  if (items.length === 0) return "";
  const scores = items.flatMap((it) => perNumber(it.score, numbersTaken(t, questions.get(it.question_id))));
  const total = sectionTotal(s);
  const each = scores.every((x) => Math.abs(x - scores[0]) < 1e-9) ? scores[0] : null;
  let note =
    each !== null && each > 0
      ? `本题共 ${scores.length} 小题，每小题 ${num(each)} 分，共 ${num(total)} 分。`
      : total > 0
        ? `本题共 ${scores.length} 小题，共 ${num(total)} 分。`
        : `本题共 ${scores.length} 小题。`;
  const qtypes = items.map((it) => types.find((x) => x.id === questions.get(it.question_id)!.type_id));
  const first = qtypes[0];
  if (first && first.base === "choice" && qtypes.every((x) => x?.id === first.id)) {
    if (!first.multiple) {
      const counts = new Set(items.map((it) => (questions.get(it.question_id)!.body as { options?: unknown[] }).options?.length ?? 0));
      const n = counts.size === 1 ? [...counts][0] : 0;
      note += n > 0 ? `在每小题给出的${chineseNumber(n)}个选项中，只有一项是符合题目要求的。` : "在每小题给出的选项中，只有一项是符合题目要求的。";
    } else {
      note += first.min_answers >= 2 ? "在每小题给出的选项中，有多项符合题目要求。" : "在每小题给出的选项中，有一项或多项符合题目要求。";
      if (each && each > 0) {
        const s = num(each);
        note +=
          first.scoring.partial === "per_correct"
            ? `全部选对的得 ${s} 分，部分选对的得部分分，有选错的得 0 分。`
            : first.scoring.partial === "fixed"
              ? `全部选对的得 ${s} 分，部分选对的得 ${num(first.scoring.partial_score)} 分，有选错的得 0 分。`
              : `全部选对的得 ${s} 分，有选错或少选的得 0 分。`;
      }
    }
  }
  return note;
}

/** 新加进来的题默认几分：题型设了满分就用它 */
export function defaultScore(q: Question, t: QuestionType | undefined): number {
  if (t && t.scoring.full > 0) return t.scoring.full;
  switch (q.body.kind) {
    case "solution":
      return 12;
    case "essay":
      return 25;
    case "group":
      return 10;
    default:
      return 5;
  }
}

/** 大题标题：题型设了“大题标题”就用它，否则用题型名 */
export function sectionTitleFor(t: QuestionType | undefined): string {
  return t?.layout.section_title.trim() || t?.name || "其他";
}

/** 把一道题加进试卷：放进同名的大题；没有就新开一个大题，按题型列表的顺序插（选择在前、解答在后） */
export function addToPaper(p: Paper, q: Question, t: QuestionType | undefined, types: QuestionType[] = []): Paper {
  if (q.id === null || p.sections.some((s) => s.items.some((it) => it.question_id === q.id))) return p;
  const title = sectionTitleFor(t);
  const item = { question_id: q.id, score: { total: defaultScore(q, t) } };
  const i = p.sections.findIndex((s) => s.title === title);
  const sections =
    i >= 0
      ? p.sections.map((s, j) => (j === i ? { ...s, items: [...s.items, item] } : s))
      : (() => {
          const order = (name: string) => {
            const k = types.findIndex((x) => sectionTitleFor(x) === name);
            return k < 0 ? Infinity : k;
          };
          const at = p.sections.findIndex((s) => order(s.title) > order(title));
          const next = [...p.sections];
          next.splice(at < 0 ? next.length : at, 0, { title, note: null, items: [item] });
          return next;
        })();
  return { ...p, sections };
}

export function inPaper(p: Paper | null, id: number | null): boolean {
  return !!p && id !== null && p.sections.some((s) => s.items.some((it) => it.question_id === id));
}

export function removeFromPaper(p: Paper, id: number): Paper {
  return { ...p, sections: p.sections.map((s) => ({ ...s, items: s.items.filter((it) => it.question_id !== id) })) };
}

export function newPaper(title = "未命名试卷"): Paper {
  return { id: null, uuid: null, title, template_id: "standard", overrides: {}, sections: [], created_at: null, updated_at: null };
}

/** 和 Rust 的 builtin_templates 一致（大概） */
export function builtinTemplates(): PaperTemplate[] {
  const base: PaperTemplate = {
    id: "", name: "", builtin: true, modified: false, paper: "A4", landscape: false, margins: [20, 20, 20, 20],
    columns: 1, column_sep: 10, column_rule: false, font_cn: "", font_cn_heading: "", font_latin: "",
    size_title: 16, size_section: 11, size_body: 10.5, size_answer: 10.5, line_spread: 1.35,
    question_number: "{n}.", part_number: "({n})", option_label: "{l}.", section_number: "{cn}、",
    header: true, student_info: true, page_number: "第 {p} 页（共 {t} 页）", section_note: true,
    continuous_subquestions: false, answers: "inline", answer_space: true,
  };
  return [
    { ...base, id: "standard", name: "通用试卷" },
    { ...base, id: "gaokao", name: "高考样式（A3 双栏）", paper: "A3", landscape: true, columns: 2, column_sep: 14, column_rule: true, margins: [18, 18, 18, 18], size_title: 18, answers: "end" },
    { ...base, id: "handout", name: "讲义", size_body: 11, line_spread: 1.45, student_info: false, section_note: false, answer_space: false, page_number: "{p}" },
    { ...base, id: "worksheet", name: "学案", size_body: 12, size_title: 18, line_spread: 1.6, section_note: false },
    { ...base, id: "english", name: "英语卷", font_latin: "Times New Roman", size_body: 11, size_section: 12, line_spread: 1.3, section_number: "第{cn}部分", continuous_subquestions: true, answers: "end" },
  ];
}
