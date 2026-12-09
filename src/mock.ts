// 浏览器预览用的假后端：内存里几道示例题，数据不保存。正式程序走 Rust（api.ts）。
// 题型、知识点的规则只做了个大概，以 Rust 为准。

import type { Backend } from "./api";
import type { Asset, BaseKind, KnowledgePoint, Paper, Question, QuestionType } from "./types";
import { builtinTemplates, itemTotal } from "./papers";
import inclineSvg from "../src-tauri/examples/figures/incline.svg?raw";
import vtSvg from "../src-tauri/examples/figures/vt-graph.svg?raw";
import optA from "../src-tauri/examples/figures/opt-a.svg?raw";
import optB from "../src-tauri/examples/figures/opt-b.svg?raw";
import optC from "../src-tauri/examples/figures/opt-c.svg?raw";
import optD from "../src-tauri/examples/figures/opt-d.svg?raw";

// ---------- 配图：存在内存里，用 data URL 显示 ----------

const assets = new Map<string, { asset: Asset; url: string }>();

export function mockAssetUrl(key: string): string {
  return assets.get(key)?.url ?? "";
}

function hex(buf: ArrayBuffer): string {
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function sniff(bytes: Uint8Array): [Asset["kind"], string, string] | null {
  const b = (i: number) => bytes[i];
  if (b(0) === 0x89 && b(1) === 0x50) return ["image", "png", "image/png"];
  if (b(0) === 0xff && b(1) === 0xd8) return ["image", "jpg", "image/jpeg"];
  if (b(0) === 0x47 && b(1) === 0x49) return ["image", "gif", "image/gif"];
  const head = new TextDecoder().decode(bytes.slice(0, 2048)).toLowerCase();
  if (head.includes("<svg")) return ["svg", "svg", "image/svg+xml"];
  return null;
}

async function storeAsset(bytes: Uint8Array, knownKey?: string): Promise<Asset> {
  const kind = sniff(bytes);
  if (!kind) throw "不认识的图片格式，支持 PNG、JPG、GIF、WebP、SVG";
  const key = knownKey ?? `${hex(await crypto.subtle.digest("SHA-256", bytes as BufferSource))}.${kind[1]}`;
  const hit = assets.get(key);
  if (hit) return hit.asset;
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: kind[2] }));
  const size = await new Promise<[number, number] | null>((resolve) => {
    const img = new Image();
    img.onload = () => resolve([img.naturalWidth, img.naturalHeight]);
    img.onerror = () => resolve(null);
    img.src = url;
  });
  const asset: Asset = { key, kind: kind[0], display: key, width: size?.[0] ?? null, height: size?.[1] ?? null };
  assets.set(key, { asset, url });
  return asset;
}

// 示例题用的图：固定的键，开局就放进去
const fake = (n: number, ext: string) => `${String(n).padStart(64, "0")}.${ext}`;
const SAMPLE_FIGURES: [string, string][] = [
  [fake(1, "svg"), inclineSvg], [fake(2, "svg"), vtSvg],
  [fake(3, "svg"), optA], [fake(4, "svg"), optB], [fake(5, "svg"), optC], [fake(6, "svg"), optD],
];
const samplesReady = Promise.all(SAMPLE_FIGURES.map(([key, svg]) => storeAsset(new TextEncoder().encode(svg), key)));

const SUBJECTS = ["数学", "物理", "化学", "生物", "语文", "英语", "历史", "地理", "政治"];
const BASES: [BaseKind, string][] = [
  ["choice", "选择"], ["judge", "判断"], ["fill", "填空"], ["solution", "解答"],
  ["group", "题组"], ["cloze", "完形填空"], ["shared_choice", "共用选项"], ["essay", "作文"],
];

function type(id: string, name: string, base: BaseKind, extra: Partial<QuestionType> = {}): QuestionType {
  return {
    id, name, base, builtin: true, modified: false, multiple: false, min_answers: 1, option_count: 4,
    label_style: "upper", custom_labels: "", shuffle: true, statements: false,
    scoring: { full: 0, partial: "none", partial_score: 0, per_blank: 0 },
    layout: { option_columns: 0, answer_lines: 0, section_title: "" },
    ...extra,
  };
}

function builtinTypes(): QuestionType[] {
  return [
    type("single_choice", "单选题", "choice"),
    type("multi_choice", "多选题", "choice", { multiple: true, min_answers: 2, scoring: { full: 6, partial: "per_correct", partial_score: 0, per_blank: 0 } }),
    type("indefinite_choice", "不定项选择题", "choice", { multiple: true }),
    type("combo_choice", "组合选择题", "choice", { statements: true, shuffle: false }),
    type("judge", "判断题", "judge", { option_count: 0 }),
    type("fill", "填空题", "fill"),
    type("solution", "解答题", "solution", { layout: { option_columns: 0, answer_lines: 8, section_title: "" } }),
    type("group", "题组", "group"),
    type("reading", "阅读理解", "group"),
    type("cloze", "完形填空", "cloze", { layout: { option_columns: 4, answer_lines: 0, section_title: "" } }),
    type("seven_five", "七选五", "shared_choice", { option_count: 7, shuffle: false }),
    type("grammar_fill", "语法填空", "fill"),
    type("essay", "作文", "essay", { layout: { option_columns: 0, answer_lines: 15, section_title: "" } }),
  ];
}

const KPS: [number, number | null, string, string][] = [
  [1, null, "数学", "集合与常用逻辑"],
  [2, null, "数学", "函数"],
  [3, 2, "数学", "函数的概念与性质"],
  [4, 2, "数学", "三角函数"],
  [5, 4, "数学", "三角函数的图像与性质"],
  [6, 2, "数学", "指数函数与对数函数"],
  [7, null, "数学", "数列"],
  [8, 7, "数学", "等比数列"],
  [9, null, "化学", "氧化还原反应"],
];

function q(id: number, partial: Partial<Question> & Pick<Question, "type_id" | "body">): Question {
  const t = `2026-12-0${id}T08:00:00Z`;
  return {
    id, uuid: `mock-${id}`, revision: 1, subject: "数学", grade: "高一", difficulty: 3, fields: {},
    source_year: null, source_region: null, source_exam: null, source_number: null,
    origin: "manual", tags: [], knowledge_points: [], created_at: t, updated_at: t,
    ...partial,
  };
}

function samples(): Question[] {
  return [
    q(1, {
      type_id: "multi_choice", difficulty: 3, source_year: 2024, source_region: "全国", source_exam: "新高考Ⅰ卷",
      source_number: "9", tags: ["真题"], knowledge_points: [5],
      body: {
        kind: "choice", multiple: true, stem: "已知函数 $f(x)=\\sin 2x$，则（　　）",
        options: [
          { label: "A", text: "$f(x)$ 的最小正周期为 $\\pi$" },
          { label: "B", text: "$f(x)$ 的图像关于直线 $x=\\dfrac{\\pi}{2}$ 对称" },
          { label: "C", text: "$f(x)$ 在 $\\left(0,\\dfrac{\\pi}{4}\\right)$ 上单调递增" },
          { label: "D", text: "$f(x)$ 的最大值为 $2$" },
        ],
        answer: ["A", "C"], solution: "$T=\\dfrac{2\\pi}{2}=\\pi$，A 对；最大值为 $1$，D 错。",
      },
    }),
    q(2, {
      type_id: "single_choice", difficulty: 1, knowledge_points: [1],
      body: {
        kind: "choice", multiple: false,
        stem: "设集合 $A=\\{x\\mid x^2-3x+2=0\\}$，$B=\\{1,3\\}$，则 $A\\cap B=$（　　）",
        options: [
          { label: "A", text: "$\\{1\\}$" }, { label: "B", text: "$\\{2\\}$" },
          { label: "C", text: "$\\{1,2\\}$" }, { label: "D", text: "$\\{1,2,3\\}$" },
        ],
        answer: ["A"], solution: "$A=\\{1,2\\}$，所以 $A\\cap B=\\{1\\}$。",
      },
    }),
    q(3, {
      type_id: "combo_choice", difficulty: 3, knowledge_points: [3], grade: null,
      body: {
        kind: "choice", multiple: false, stem: "给出下列命题，其中正确的是（　　）",
        statements: ["函数 $y=x^3$ 是奇函数；", "函数 $y=2^x$ 在 $\\R$ 上单调递增；", "函数 $y=\\dfrac1x$ 在定义域上单调递减。"],
        options: [{ label: "A", text: "①②" }, { label: "B", text: "①③" }, { label: "C", text: "②③" }, { label: "D", text: "①②③" }],
        answer: ["A"], solution: "③错：$y=\\dfrac1x$ 在 $(-\\infty,0)$ 和 $(0,+\\infty)$ 上分别递减，但在定义域上不单调。",
      },
    }),
    q(4, {
      type_id: "fill", difficulty: 2, tags: ["易错"], knowledge_points: [6],
      body: {
        kind: "fill", stem: "函数 $y=\\log_2(x-1)$ 的定义域是{{blank:1}}，值域是{{blank:2}}。",
        blanks: [{ answer: "$(1,+\\infty)$" }, { answer: "$\\R$" }], solution: "",
      },
    }),
    q(5, {
      type_id: "solution", difficulty: 4, knowledge_points: [8], grade: "高二",
      body: {
        kind: "solution", stem: "已知数列 $\\{a_n\\}$ 满足 $a_1=1$，$a_{n+1}=2a_n+1$。",
        parts: [
          { stem: "证明：$\\{a_n+1\\}$ 是等比数列；", answer: "", solution: "$a_{n+1}+1=2(a_n+1)$，且 $a_1+1=2\\ne0$。" },
          { stem: "求数列 $\\{a_n\\}$ 的前 $n$ 项和 $S_n$。", answer: "$S_n=2^{n+1}-n-2$", solution: "" },
        ],
        answer: "", solution: "",
      },
    }),
    q(6, {
      subject: "化学", type_id: "judge", difficulty: 1, knowledge_points: [9],
      body: { kind: "judge", stem: "反应 $\\ce{2H2 + O2 -> 2H2O}$ 中，氢气是还原剂。", answer: true, solution: "" },
    }),
    q(7, {
      subject: "英语", type_id: "cloze", difficulty: 2,
      body: {
        kind: "cloze",
        stem: "When I was young, I {{blank:1}} to be a teacher. My mother always {{blank:2}} me to read.",
        items: [
          { options: [{ label: "A", text: "wanted" }, { label: "B", text: "refused" }, { label: "C", text: "forgot" }, { label: "D", text: "hated" }], answer: "A" },
          { options: [{ label: "A", text: "stopped" }, { label: "B", text: "encouraged" }, { label: "C", text: "warned" }, { label: "D", text: "allowed" }], answer: "B" },
        ],
        solution: "",
      },
    }),
    q(8, {
      subject: "物理", type_id: "solution", difficulty: 3, tags: ["多图"],
      body: {
        kind: "solution",
        stem: "如图 1，质量为 $m$ 的物块从倾角为 $\\theta$ 的光滑斜面顶端由静止下滑，其速度随时间变化的关系如图 2 所示。",
        figures: [
          { asset: fake(1, "svg"), width: 0.42, caption: "", aspect: 150 / 240 },
          { asset: fake(2, "svg"), width: 0.38, caption: "", aspect: 150 / 220 },
        ],
        figure_layout: "row",
        figure_auto: true,
        parts: [
          { stem: "求物块下滑的加速度大小；", answer: "$a=g\\sin\\theta$", solution: "" },
          { stem: "求图 2 中 $t_1$ 时刻之后物块做什么运动。", answer: "匀速直线运动", solution: "" },
        ],
        answer: "",
        solution: "",
      },
    }),
    q(9, {
      subject: "物理", type_id: "single_choice", difficulty: 2, tags: ["多图"],
      body: {
        kind: "choice", multiple: false,
        stem: "物体由静止开始做匀加速直线运动，下列 $v$–$t$ 图像中正确的是（　　）",
        options: [
          { label: "A", text: "", figure: fake(3, "svg") },
          { label: "B", text: "", figure: fake(4, "svg") },
          { label: "C", text: "", figure: fake(5, "svg") },
          { label: "D", text: "", figure: fake(6, "svg") },
        ],
        answer: ["B"],
        solution: "初速度为零的匀加速直线运动，$v=at$，图像是过原点的倾斜直线。",
      },
    }),
  ];
}

export function createMockBackend(): Backend {
  let questions = samples();
  let nextId = questions.length + 1;
  let types = builtinTypes();
  let kps: KnowledgePoint[] = KPS.map(([id, parent_id, subject, name], i) => ({
    id, uuid: `kp-${id}`, parent_id, subject, name, order: i, question_count: 0,
  }));
  let nextKp = kps.length + 1;
  let papers: Paper[] = [];
  let nextPaper = 1;
  let templates = builtinTemplates();

  const clone = <T,>(x: T): T => (x === undefined ? x : JSON.parse(JSON.stringify(x)));
  const delay = <T,>(x: T) => new Promise<T>((r) => setTimeout(() => r(clone(x)), 20));
  const tags = () => [...new Set(questions.flatMap((x) => x.tags))].sort();
  const descendants = (id: number): number[] => [id, ...kps.filter((k) => k.parent_id === id).flatMap((k) => descendants(k.id))];
  const counted = () => kps.map((k) => ({ ...k, question_count: questions.filter((x) => x.knowledge_points.includes(k.id)).length }));
  const kp = (id: number) => {
    const k = kps.find((x) => x.id === id);
    if (!k) throw `找不到编号为 ${id} 的知识点`;
    return k;
  };
  const sibling = (subject: string, parent: number | null, name: string, except?: number) =>
    kps.some((k) => k.subject === subject && k.parent_id === parent && k.name === name && k.id !== except);

  return {
    listPapers: async () =>
      delay(
        papers.map((p) => ({
          id: p.id!, uuid: p.uuid!, title: p.title, template_id: p.template_id,
          question_count: p.sections.reduce((n, s) => n + s.items.length, 0),
          total_score: p.sections.reduce((n, s) => n + s.items.reduce((m, it) => m + itemTotal(it.score), 0), 0),
          created_at: p.created_at!, updated_at: p.updated_at!,
        })),
      ),
    async getPaper(id) {
      const p = papers.find((x) => x.id === id);
      if (!p) throw `找不到编号为 ${id} 的试卷`;
      return delay(p);
    },
    async savePaper(paper) {
      if (!paper.title.trim()) throw "试卷要有标题";
      if (paper.sections.some((s) => !s.title.trim())) throw "大题要有标题，如“单项选择题”";
      const now = new Date().toISOString();
      const p: Paper = { ...clone(paper), id: paper.id ?? nextPaper++, uuid: paper.uuid ?? `paper-${Date.now()}`, created_at: paper.created_at ?? now, updated_at: now };
      papers = [p, ...papers.filter((x) => x.id !== p.id)];
      return delay(p);
    },
    async deletePaper(id) {
      papers = papers.filter((x) => x.id !== id);
      return delay(undefined);
    },
    papersWithQuestion: async (id) =>
      delay(papers.filter((p) => p.sections.some((s) => s.items.some((it) => it.question_id === id))).map((p) => [p.id!, p.title] as [number, string])),
    listPaperTemplates: async () => delay(templates),
    async savePaperTemplate(t) {
      const saved = { ...t, id: t.id || `tpl-${Date.now()}`, modified: t.builtin };
      templates = templates.some((x) => x.id === saved.id) ? templates.map((x) => (x.id === saved.id ? saved : x)) : [...templates, saved];
      return delay(saved);
    },
    async deletePaperTemplate(id) {
      const b = builtinTemplates().find((x) => x.id === id);
      templates = b ? templates.map((x) => (x.id === id ? b : x)) : templates.filter((x) => x.id !== id);
      return delay(undefined);
    },
    exportPaper: async () => {
      throw "浏览器预览里不能导出，请在桌面程序里试";
    },
    openExport: async () => {},
    revealExport: async () => {},

    async importAsset(bytes) {
      return storeAsset(bytes);
    },
    assetInfo: async (key) => assets.get(key)?.asset ?? null,
    texStatus: async () => ({ available: false, engine: null }),
    renderTikz: async () => {
      throw "浏览器预览里不能编译 TikZ，请在桌面程序里试";
    },
    tikzSource: async () => {
      throw "浏览器预览里没有 TikZ 源码";
    },

    libraryInfo: () => samplesReady.then(() => delay({ path: "浏览器预览：示例数据，不保存", subjects: SUBJECTS, tags: tags(), bases: BASES })),

    async listQuestions(f) {
      const words = (f.query ?? "").split(/\s+/).filter(Boolean);
      const under = f.knowledge_point ? descendants(f.knowledge_point) : null;
      const hits = questions
        .filter((x) => words.every((w) => JSON.stringify(x.body).includes(w)))
        .filter((x) => !f.subject || x.subject === f.subject)
        .filter((x) => !f.type_id || x.type_id === f.type_id)
        .filter((x) => !f.difficulty || x.difficulty === f.difficulty)
        .filter((x) => !f.tag || x.tags.includes(f.tag))
        .filter((x) => !f.grade || x.grade === f.grade)
        .filter((x) => !f.ungraded || !x.grade)
        .filter((x) => !under || x.knowledge_points.some((k) => under.includes(k)))
        .filter((x) => !f.unclassified || x.knowledge_points.length === 0)
        .sort((a, b) => (b.updated_at ?? "").localeCompare(a.updated_at ?? "") || (b.id ?? 0) - (a.id ?? 0));
      const offset = f.offset ?? 0;
      return delay({ items: hits.slice(offset, offset + (f.limit ?? 50)), total: hits.length });
    },
    async listGrades(subject) {
      const groups = new Map<string | null, { count: number; kps: Map<number, number> }>();
      for (const x of questions.filter((q) => !subject || q.subject === subject)) {
        const g = x.grade || null;
        const e = groups.get(g) ?? { count: 0, kps: new Map() };
        e.count++;
        x.knowledge_points.forEach((k) => e.kps.set(k, (e.kps.get(k) ?? 0) + 1));
        groups.set(g, e);
      }
      const order = ["初一", "初二", "初三", "高一", "高二", "高三"];
      const rank = (g: string | null) => (g === null ? 99 : order.indexOf(g) === -1 ? 50 : order.indexOf(g));
      return delay(
        [...groups.entries()]
          .sort((a, b) => rank(a[0]) - rank(b[0]))
          .map(([grade, e]) => ({ grade, count: e.count, knowledge_points: [...e.kps.entries()] as [number, number][] })),
      );
    },
    async getQuestion(id) {
      const found = questions.find((x) => x.id === id);
      if (!found) throw `找不到编号为 ${id} 的题目`;
      return delay(found);
    },
    async saveQuestion(input) {
      const t = types.find((x) => x.id === input.type_id);
      if (!t) throw `没有“${input.type_id}”这个题型`;
      const body = input.body;
      if (body.kind === "choice") {
        const labels = body.options.map((o) => o.label);
        const bad = body.answer.find((a) => !labels.includes(a));
        if (bad) throw `答案“${bad}”不是已有的选项`;
        if (t.multiple && body.answer.length > 0 && body.answer.length < t.min_answers) throw `${t.name}的答案至少要 ${t.min_answers} 个`;
        if (!t.multiple && body.answer.length > 1) throw `${t.name}只能有一个答案`;
      }
      const now = new Date().toISOString().replace(/\.\d+Z$/, "Z");
      const saved: Question = {
        ...clone(input),
        id: input.id ?? nextId++,
        uuid: input.uuid ?? crypto.randomUUID(),
        revision: input.revision + 1,
        tags: [...new Set(input.tags.map((x) => x.trim()).filter(Boolean))],
        knowledge_points: [...new Set(input.knowledge_points)].sort((a, b) => a - b),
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

    listQuestionTypes: () => delay(types),
    async saveQuestionType(input) {
      const name = input.name.trim();
      if (!name) throw "题型要有名称";
      if (types.some((x) => x.id !== input.id && x.name === name)) throw `已经有叫“${name}”的题型了`;
      const isNew = !input.id;
      const saved: QuestionType = {
        ...clone(input),
        name,
        id: isNew ? `t-${crypto.randomUUID().slice(0, 8)}` : input.id,
        builtin: !isNew && input.builtin,
        modified: !isNew && input.builtin,
      };
      types = isNew ? [...types, saved] : types.map((x) => (x.id === saved.id ? saved : x));
      return delay(saved);
    },
    questionTypeUsage: async (id) => delay(questions.filter((x) => x.type_id === id).length),
    async deleteQuestionType(id) {
      const t = types.find((x) => x.id === id);
      if (!t) throw `没有“${id}”这个题型`;
      if (t.builtin) {
        const original = builtinTypes().find((x) => x.id === id)!;
        types = types.map((x) => (x.id === id ? original : x));
      } else {
        const n = questions.filter((x) => x.type_id === id).length;
        if (n) throw `有 ${n} 道题是“${t.name}”，先把它们改成别的题型再删`;
        types = types.filter((x) => x.id !== id);
      }
      return delay(undefined);
    },

    listKnowledgePoints: async (subject) =>
      delay(counted().filter((k) => !subject || k.subject === subject).sort((a, b) => a.order - b.order)),
    async createKnowledgePoint(subject, parentId, name) {
      name = name.trim();
      if (!name) throw "知识点名称不能为空";
      if (sibling(subject, parentId, name)) throw `这一层已经有“${name}”了`;
      const k: KnowledgePoint = { id: nextKp++, uuid: crypto.randomUUID(), parent_id: parentId, subject, name, order: kps.length, question_count: 0 };
      kps = [...kps, k];
      return delay(k);
    },
    async renameKnowledgePoint(id, name) {
      name = name.trim();
      const k = kp(id);
      if (!name) throw "知识点名称不能为空";
      if (sibling(k.subject, k.parent_id, name, id)) throw `这一层已经有“${name}”了`;
      kps = kps.map((x) => (x.id === id ? { ...x, name } : x));
      return delay({ ...k, name });
    },
    async moveKnowledgePoint(id, parentId, index) {
      const k = kp(id);
      if (parentId !== null && descendants(id).includes(parentId)) throw "不能移到它自己或它的下级里面";
      if (sibling(k.subject, parentId, k.name, id)) throw `这一层已经有“${k.name}”了`;
      const siblings = kps.filter((x) => x.subject === k.subject && x.parent_id === parentId && x.id !== id).sort((a, b) => a.order - b.order);
      siblings.splice(Math.min(index, siblings.length), 0, { ...k, parent_id: parentId });
      const order = new Map(siblings.map((x, i) => [x.id, i]));
      kps = kps.map((x) => (x.id === id ? { ...x, parent_id: parentId, order: order.get(id)! } : order.has(x.id) ? { ...x, order: order.get(x.id)! } : x));
      return delay(undefined);
    },
    async knowledgePointUsage(id) {
      const all = descendants(id);
      return delay({ descendants: all.length - 1, questions: questions.filter((x) => x.knowledge_points.some((k) => all.includes(k))).length });
    },
    async deleteKnowledgePoint(id) {
      const all = descendants(id);
      kps = kps.filter((x) => !all.includes(x.id));
      questions = questions.map((x) => ({ ...x, knowledge_points: x.knowledge_points.filter((k) => !all.includes(k)) }));
      return delay(undefined);
    },
  };
}
