// 和 Rust 侧（src-tauri/src/library）一致的数据结构。题目内容的结构见 plan.md 5.3。

export interface ChoiceOption {
  label: string;
  text: string;
  /** 选项是图（M2 接入配图） */
  figure?: string;
}

export interface ChoiceBody {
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

export interface JudgeBody {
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

export interface FillBody {
  kind: "fill";
  /** 用 {{blank:n}} 标空 */
  stem: string;
  blanks: Blank[];
  solution?: string;
}

export interface Part {
  stem: string;
  answer?: string;
  solution?: string;
  parts?: Part[];
}

export interface SolutionBody {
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

export interface GroupBody {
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

export interface ClozeBody {
  kind: "cloze";
  stem: string;
  items: ClozeItem[];
  solution?: string;
}

export interface SharedChoiceBody {
  kind: "shared_choice";
  stem: string;
  options: ChoiceOption[];
  answers: (string | null)[];
  solution?: string;
}

export interface EssayBody {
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
  knowledge_point?: number;
  unclassified?: boolean;
  limit?: number;
  offset?: number;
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
