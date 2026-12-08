// 调用 Rust 侧的命令（src-tauri/src/commands.rs）。
// 在普通浏览器里打开时（只跑 vite，没有 Tauri）改用内存里的示例数据，方便调界面；数据不保存。

import { convertFileSrc, invoke } from "@tauri-apps/api/core";
import type { Asset, GradeGroup, KnowledgePoint, LibraryInfo, Question, QuestionFilter, QuestionPage, QuestionType } from "./types";
import { createMockBackend, mockAssetUrl } from "./mock";

export interface Backend {
  libraryInfo(): Promise<LibraryInfo>;

  listQuestions(filter: QuestionFilter): Promise<QuestionPage>;
  /** 按年级看题库：每个年级的题数和各知识点的题数 */
  listGrades(subject?: string): Promise<GradeGroup[]>;
  getQuestion(id: number): Promise<Question>;
  saveQuestion(question: Question): Promise<Question>;
  deleteQuestion(id: number): Promise<void>;

  listQuestionTypes(): Promise<QuestionType[]>;
  saveQuestionType(t: QuestionType): Promise<QuestionType>;
  questionTypeUsage(id: string): Promise<number>;
  deleteQuestionType(id: string): Promise<void>;

  listKnowledgePoints(subject?: string): Promise<KnowledgePoint[]>;
  createKnowledgePoint(subject: string, parentId: number | null, name: string): Promise<KnowledgePoint>;
  renameKnowledgePoint(id: number, name: string): Promise<KnowledgePoint>;
  moveKnowledgePoint(id: number, parentId: number | null, index: number): Promise<void>;
  knowledgePointUsage(id: number): Promise<{ descendants: number; questions: number }>;
  deleteKnowledgePoint(id: number): Promise<void>;

  /** 存一张图（PNG / JPG / GIF / WebP / SVG），同样的图只存一份 */
  importAsset(bytes: Uint8Array): Promise<Asset>;
  assetInfo(key: string): Promise<Asset | null>;
  texStatus(): Promise<{ available: boolean; engine: string | null }>;
  /** 编译 TikZ 并存进题库（编译过的直接用缓存） */
  renderTikz(code: string): Promise<Asset>;
  tikzSource(key: string): Promise<string>;
}

export const inTauri = "__TAURI_INTERNALS__" in window;

const tauriBackend: Backend = {
  libraryInfo: () => invoke("library_info"),

  listQuestions: (filter) => invoke("list_questions", { filter }),
  listGrades: (subject) => invoke("list_grades", { subject: subject ?? null }),
  getQuestion: (id) => invoke("get_question", { id }),
  saveQuestion: (question) => invoke("save_question", { question }),
  deleteQuestion: (id) => invoke("delete_question", { id }),

  listQuestionTypes: () => invoke("list_question_types"),
  saveQuestionType: (questionType) => invoke("save_question_type", { questionType }),
  questionTypeUsage: (id) => invoke("question_type_usage", { id }),
  deleteQuestionType: (id) => invoke("delete_question_type", { id }),

  listKnowledgePoints: (subject) => invoke("list_knowledge_points", { subject: subject ?? null }),
  createKnowledgePoint: (subject, parentId, name) => invoke("create_knowledge_point", { subject, parentId, name }),
  renameKnowledgePoint: (id, name) => invoke("rename_knowledge_point", { id, name }),
  moveKnowledgePoint: (id, parentId, index) => invoke("move_knowledge_point", { id, parentId, index }),
  knowledgePointUsage: (id) => invoke("knowledge_point_usage", { id }),
  deleteKnowledgePoint: (id) => invoke("delete_knowledge_point", { id }),

  importAsset: (bytes) => invoke("import_asset", bytes),
  assetInfo: (key) => invoke("asset_info", { key }),
  texStatus: () => invoke("tex_status"),
  renderTikz: (code) => invoke("render_tikz", { code }),
  tikzSource: (key) => invoke("tikz_source", { key }),
};

export const api: Backend = inTauri ? tauriBackend : createMockBackend();

/** 配图显示用的文件：TikZ 显示编译出的 SVG */
export function displayKey(key: string): string {
  return key.endsWith(".tex") ? key.slice(0, -4) + ".svg" : key;
}

/** 配图在界面里的地址（Rust 侧用 psasset 协议提供文件） */
export function assetUrl(key: string): string {
  const display = displayKey(key);
  return inTauri ? convertFileSrc(display, "psasset") : mockAssetUrl(display);
}

/** 把命令返回的错误变成一句话 */
export function errorText(e: unknown): string {
  if (typeof e === "string") return e;
  if (e instanceof Error) return e.message;
  return String(e);
}
