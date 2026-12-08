// 和 Rust 侧（src-tauri/src/library）一致的数据结构。题目内容的结构见 plan.md 5.3。

export interface ChoiceOption {
  label: string;
  text: string;
}

export interface ChoiceBody {
  kind: "choice";
  multiple?: boolean;
  stem: string;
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
  answer?: string;
  solution?: string;
}

export type Body = ChoiceBody | JudgeBody | FillBody | SolutionBody;
export type BaseKind = Body["kind"];

export type Origin = "manual" | "recognized" | "imported" | "ai";

export interface Question {
  id: number | null;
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
  created_at: string | null;
  updated_at: string | null;
}

export interface QuestionType {
  id: string;
  name: string;
  base: BaseKind;
  builtin: boolean;
  multiple: boolean;
  option_count: number;
}

export interface QuestionFilter {
  query?: string;
  subject?: string;
  type_id?: string;
  difficulty?: number;
  tag?: string;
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
}

export const ORIGIN_NAMES: Record<Origin, string> = {
  manual: "手录",
  recognized: "识别",
  imported: "导入",
  ai: "AI 生成",
};
