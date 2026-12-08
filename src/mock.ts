// 浏览器预览用的假后端：内存里几道示例题，数据不保存。正式程序走 Rust（api.ts）。

import type { Backend } from "./api";
import type { Question, QuestionType } from "./types";

const TYPES: QuestionType[] = [
  { id: "single_choice", name: "单选题", base: "choice", builtin: true, multiple: false, option_count: 4 },
  { id: "multi_choice", name: "多选题", base: "choice", builtin: true, multiple: true, option_count: 4 },
  { id: "judge", name: "判断题", base: "judge", builtin: true, multiple: false, option_count: 0 },
  { id: "fill", name: "填空题", base: "fill", builtin: true, multiple: false, option_count: 0 },
  { id: "solution", name: "解答题", base: "solution", builtin: true, multiple: false, option_count: 0 },
];

const SUBJECTS = ["数学", "物理", "化学", "生物", "语文", "英语", "历史", "地理", "政治"];

function q(id: number, partial: Partial<Question> & Pick<Question, "type_id" | "body">): Question {
  const t = `2026-12-0${id}T08:00:00Z`;
  return {
    id,
    subject: "数学",
    grade: "高一",
    difficulty: 3,
    fields: {},
    source_year: null,
    source_region: null,
    source_exam: null,
    source_number: null,
    origin: "manual",
    tags: [],
    created_at: t,
    updated_at: t,
    ...partial,
  };
}

function samples(): Question[] {
  return [
    q(1, {
      type_id: "multi_choice",
      difficulty: 3,
      source_year: 2024,
      source_region: "全国",
      source_exam: "新高考Ⅰ卷",
      source_number: "9",
      tags: ["真题"],
      body: {
        kind: "choice",
        multiple: true,
        stem: "已知函数 $f(x)=\\sin 2x$，则（　　）",
        options: [
          { label: "A", text: "$f(x)$ 的最小正周期为 $\\pi$" },
          { label: "B", text: "$f(x)$ 的图像关于直线 $x=\\dfrac{\\pi}{2}$ 对称" },
          { label: "C", text: "$f(x)$ 在 $\\left(0,\\dfrac{\\pi}{4}\\right)$ 上单调递增" },
          { label: "D", text: "$f(x)$ 的最大值为 $2$" },
        ],
        answer: ["A", "C"],
        solution: "$T=\\dfrac{2\\pi}{2}=\\pi$，A 对；最大值为 $1$，D 错。",
      },
    }),
    q(2, {
      type_id: "single_choice",
      difficulty: 1,
      body: {
        kind: "choice",
        multiple: false,
        stem: "设集合 $A=\\{x\\mid x^2-3x+2=0\\}$，$B=\\{1,3\\}$，则 $A\\cap B=$（　　）",
        options: [
          { label: "A", text: "$\\{1\\}$" },
          { label: "B", text: "$\\{2\\}$" },
          { label: "C", text: "$\\{1,2\\}$" },
          { label: "D", text: "$\\{1,2,3\\}$" },
        ],
        answer: ["A"],
        solution: "$A=\\{1,2\\}$，所以 $A\\cap B=\\{1\\}$。",
      },
    }),
    q(3, {
      type_id: "fill",
      difficulty: 2,
      tags: ["易错"],
      body: {
        kind: "fill",
        stem: "函数 $y=\\log_2(x-1)$ 的定义域是{{blank:1}}，值域是{{blank:2}}。",
        blanks: [{ answer: "$(1,+\\infty)$" }, { answer: "$\\R$" }],
        solution: "",
      },
    }),
    q(4, {
      type_id: "solution",
      difficulty: 4,
      body: {
        kind: "solution",
        stem: "已知数列 $\\{a_n\\}$ 满足 $a_1=1$，$a_{n+1}=2a_n+1$。",
        parts: [
          { stem: "证明：$\\{a_n+1\\}$ 是等比数列；", answer: "", solution: "$a_{n+1}+1=2(a_n+1)$，且 $a_1+1=2\\ne0$。" },
          { stem: "求数列 $\\{a_n\\}$ 的前 $n$ 项和 $S_n$。", answer: "$S_n=2^{n+1}-n-2$", solution: "" },
        ],
        answer: "",
        solution: "",
      },
    }),
    q(5, {
      subject: "化学",
      type_id: "judge",
      difficulty: 1,
      body: {
        kind: "judge",
        stem: "反应 $\\ce{2H2 + O2 -> 2H2O}$ 中，氢气是还原剂。",
        answer: true,
        solution: "",
      },
    }),
  ];
}

export function createMockBackend(): Backend {
  let questions = samples();
  let nextId = questions.length + 1;
  const plain = (x: Question) => JSON.stringify(x.body);
  const tags = () => [...new Set(questions.flatMap((x) => x.tags))].sort();
  const clone = <T,>(x: T): T => (x === undefined ? x : JSON.parse(JSON.stringify(x)));
  const delay = <T,>(x: T) => new Promise<T>((r) => setTimeout(() => r(clone(x)), 30));

  return {
    libraryInfo: () => delay({ path: "（浏览器预览：示例数据，不保存）", subjects: SUBJECTS, tags: tags() }),
    listQuestionTypes: () => delay(TYPES),
    async listQuestions(f) {
      const words = (f.query ?? "").split(/\s+/).filter(Boolean);
      const hits = questions
        .filter((x) => words.every((w) => plain(x).includes(w)))
        .filter((x) => !f.subject || x.subject === f.subject)
        .filter((x) => !f.type_id || x.type_id === f.type_id)
        .filter((x) => !f.difficulty || x.difficulty === f.difficulty)
        .filter((x) => !f.tag || x.tags.includes(f.tag))
        .sort((a, b) => (b.updated_at ?? "").localeCompare(a.updated_at ?? "") || (b.id ?? 0) - (a.id ?? 0));
      const offset = f.offset ?? 0;
      return delay({ items: hits.slice(offset, offset + (f.limit ?? 50)), total: hits.length });
    },
    async getQuestion(id) {
      const found = questions.find((x) => x.id === id);
      if (!found) throw `找不到编号为 ${id} 的题目`;
      return delay(found);
    },
    async saveQuestion(input) {
      const body = input.body;
      if (body.kind === "choice") {
        const labels = body.options.map((o) => o.label);
        const bad = body.answer.find((a) => !labels.includes(a));
        if (bad) throw `答案“${bad}”不是已有的选项`;
        if (body.multiple && body.answer.length === 1) throw "多选题的答案至少要两个";
      }
      const now = new Date().toISOString().replace(/\.\d+Z$/, "Z");
      const saved: Question = {
        ...clone(input),
        id: input.id ?? nextId++,
        tags: [...new Set(input.tags.map((t) => t.trim()).filter(Boolean))],
        created_at: input.created_at ?? now,
        updated_at: now,
      };
      questions = [saved, ...questions.filter((x) => x.id !== saved.id)];
      return delay(saved);
    },
    async deleteQuestion(id) {
      questions = questions.filter((x) => x.id !== id);
      return delay(undefined);
    },
  };
}
