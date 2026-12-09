// 和 Rust 侧（src-tauri/src/library）一致的数据结构。题目内容的结构见 plan.md 5.3。

/** 图和文字的关系：独占一行 / 图在左、文字环绕 / 图在右、文字环绕 */
export type FigureWrap = "none" | "left" | "right";
export type FigureAlign = "left" | "center" | "right";

/**
 * 配图（plan.md 5.2、5.6）。asset 是题库里配图的文件名。
 * 位置是“锚点式”的：at 表示放在第几段文字前面（0 = 开头，段数 = 末尾），不存坐标，
 * 换纸张、换模板、导出 Word / PDF 都跟着文字走，不会跑位。
 */
export interface Figure {
  asset: string;
  /** 占栏宽的比例，0.05–1 */
  width: number;
  caption?: string;
  /** 高 / 宽，自动摆放时用 */
  aspect?: number;
  /** TikZ 图按原始尺寸算出的宽度比例（栏宽按 15 cm 算），自动摆放时优先用它，图里的字才和正文一样大 */
  natural?: number;
  /** 放在第几段文字前面；不写就是末尾（环绕的图不写就是开头） */
  at?: number;
  wrap?: FigureWrap;
  /** 在自己的格子里靠左、居中、靠右（同一位置的几张图排成网格，每张一格） */
  align?: FigureAlign;
}

/** 旧的整体摆法（M2 初版）：题干下方 / 并排一行 / 右侧。现在每张图有自己的位置，这个只用来兼容老数据 */
export type FigureLayout = "below" | "row" | "right";

/** 能带配图的部分（题干、小问） */
export interface WithFigures {
  figures?: Figure[];
  figure_layout?: FigureLayout;
  /** 还是自动摆法：老师手动改过摆法或宽度后变成 false，再加图也不自动改 */
  figure_auto?: boolean;
  /** 同一位置独占一行的几张图排成网格：每行几张，键是位置（at）。不写就按图的数量自动定 */
  figure_columns?: Record<string, number>;
}

export interface Asset {
  key: string;
  kind: "image" | "svg" | "tikz";
  /** 显示用的文件（TikZ 是编译出的 SVG） */
  display: string;
  width: number | null;
  height: number | null;
}

export interface ChoiceOption {
  label: string;
  text: string;
  /** 选项是图（M2 接入配图） */
  figure?: string;
}

export interface ChoiceBody extends WithFigures {
  kind: "choice";
  multiple?: boolean;
  stem: string;
  /** 组合选择：命题列表 ①②③… */
  statements?: string[];
  options: ChoiceOption[];
  answer: string[];
  solution?: string;
  lock_options?: boolean;
}

export interface JudgeBody extends WithFigures {
  kind: "judge";
  stem: string;
  answer: boolean | null;
  solution?: string;
}

export interface Blank {
  answer: string;
  /** 语法填空的提示词 */
  hint?: string;
}

export interface FillBody extends WithFigures {
  kind: "fill";
  /** 用 {{blank:n}} 标空 */
  stem: string;
  blanks: Blank[];
  solution?: string;
}

export interface Part extends WithFigures {
  stem: string;
  answer?: string;
  solution?: string;
  parts?: Part[];
}

export interface SolutionBody extends WithFigures {
  kind: "solution";
  stem: string;
  parts: Part[];
  /** 结构不良题：可选条件 */
  conditions?: string[];
  condition_answers?: string[];
  answer?: string;
  solution?: string;
}

export type ChildBody = ChoiceBody | JudgeBody | FillBody | SolutionBody | EssayBody;

export interface GroupBody extends WithFigures {
  kind: "group";
  /** 共享的材料 */
  stem: string;
  children: ChildBody[];
  audio?: string;
  solution?: string;
}

export interface ClozeItem {
  options: ChoiceOption[];
  answer: string | null;
}

export interface ClozeBody extends WithFigures {
  kind: "cloze";
  stem: string;
  items: ClozeItem[];
  solution?: string;
}

export interface SharedChoiceBody extends WithFigures {
  kind: "shared_choice";
  stem: string;
  options: ChoiceOption[];
  answers: (string | null)[];
  solution?: string;
}

export interface EssayBody extends WithFigures {
  kind: "essay";
  stem: string;
  answer_area?: { kind: "lines" | "grid"; count: number } | null;
  sample?: string;
  solution?: string;
}

export type Body = ChoiceBody | JudgeBody | FillBody | SolutionBody | GroupBody | ClozeBody | SharedChoiceBody | EssayBody;
export type BaseKind = Body["kind"];

export type Origin = "manual" | "recognized" | "imported" | "ai";

export interface Question {
  id: number | null;
  uuid: string | null;
  revision: number;
  subject: string;
  grade: string | null;
  type_id: string;
  difficulty: number | null;
  body: Body;
  fields: Record<string, unknown>;
  source_year: number | null;
  source_region: string | null;
  source_exam: string | null;
  source_number: string | null;
  origin: Origin;
  tags: string[];
  knowledge_points: number[];
  created_at: string | null;
  updated_at: string | null;
}

export type LabelStyle = "upper" | "lower" | "circled" | "tiangan" | "custom";

export interface QuestionType {
  id: string;
  name: string;
  base: BaseKind;
  builtin: boolean;
  modified: boolean;
  multiple: boolean;
  min_answers: number;
  option_count: number;
  label_style: LabelStyle;
  custom_labels: string;
  shuffle: boolean;
  statements: boolean;
  scoring: { full: number; partial: "none" | "per_correct" | "fixed"; partial_score: number; per_blank: number };
  layout: { option_columns: 0 | 1 | 2 | 4; answer_lines: number; section_title: string };
}

export interface KnowledgePoint {
  id: number;
  uuid: string;
  parent_id: number | null;
  subject: string;
  name: string;
  order: number;
  question_count: number;
}

export interface QuestionFilter {
  query?: string;
  subject?: string;
  type_id?: string;
  difficulty?: number;
  tag?: string;
  grade?: string;
  /** 只看没填年级的题 */
  ungraded?: boolean;
  knowledge_point?: number;
  unclassified?: boolean;
  limit?: number;
  offset?: number;
}

/** 一个年级：题数，以及每个知识点直接挂了几道这个年级的题（[知识点 id, 题数]） */
export interface GradeGroup {
  /** null 表示没填年级 */
  grade: string | null;
  count: number;
  knowledge_points: [number, number][];
}

export interface QuestionPage {
  items: Question[];
  total: number;
}

export interface LibraryInfo {
  path: string;
  subjects: string[];
  tags: string[];
  bases: [BaseKind, string][];
}

export const ORIGIN_NAMES: Record<Origin, string> = {
  manual: "手录",
  recognized: "识别",
  imported: "导入",
  ai: "AI 生成",
};

// ---------- 试卷、模板（plan.md 5.4、5.5） ----------

/** 一道题在试卷里的分值：总分，或者按小问、按空 */
export interface ItemScore {
  total?: number;
  parts?: number[];
  blanks?: number[];
}

export interface PaperItem {
  question_id: number;
  score: ItemScore;
  figure_overrides?: unknown;
}

export interface PaperSection {
  id?: number | null;
  /** 如“单项选择题”；编号（一、二、）由模板加 */
  title: string;
  /** 大题说明；null 就自动生成“本题共…小题，每小题…分”，空字符串是不要说明 */
  note: string | null;
  items: PaperItem[];
}

/** 试卷自己的设置：卷头信息，以及覆盖模板的几项（字段名和模板一样） */
export interface PaperOverrides extends Partial<Omit<PaperTemplate, "id" | "name" | "builtin" | "modified">> {
  subtitle?: string;
  /** 考试时长，分钟 */
  duration?: number;
  show_total?: boolean;
  /** 目标总分：和题目分值加起来对不上时提示 */
  target_total?: number;
}

export interface Paper {
  id: number | null;
  uuid: string | null;
  title: string;
  template_id: string | null;
  overrides: PaperOverrides;
  sections: PaperSection[];
  created_at: string | null;
  updated_at: string | null;
}

export interface PaperSummary {
  id: number;
  uuid: string;
  title: string;
  template_id: string | null;
  question_count: number;
  total_score: number;
  created_at: string;
  updated_at: string;
}

export type PaperSize = "A4" | "A3" | "B5" | "16K" | "8K";

export interface PaperTemplate {
  id: string;
  name: string;
  builtin: boolean;
  modified: boolean;
  paper: PaperSize;
  landscape: boolean;
  /** 上、右、下、左，毫米 */
  margins: [number, number, number, number];
  columns: 1 | 2;
  column_sep: number;
  column_rule: boolean;
  font_cn: string;
  font_cn_heading: string;
  font_latin: string;
  size_title: number;
  size_section: number;
  size_body: number;
  size_answer: number;
  line_spread: number;
  question_number: string;
  part_number: string;
  option_label: string;
  section_number: string;
  header: boolean;
  student_info: boolean;
  page_number: string;
  section_note: boolean;
  continuous_subquestions: boolean;
  answers: "inline" | "end";
  answer_space: boolean;
}

export interface Exported {
  path: string;
  pages: number | null;
}
