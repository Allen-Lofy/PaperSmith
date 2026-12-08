// 调用 Rust 侧的命令（src-tauri/src/commands.rs）。
// 在普通浏览器里打开时（只跑 vite，没有 Tauri）改用内存里的示例数据，方便调界面；数据不保存。

import { invoke } from "@tauri-apps/api/core";
import type { KnowledgePoint, LibraryInfo, Question, QuestionFilter, QuestionPage, QuestionType } from "./types";
import { createMockBackend } from "./mock";

export interface Backend {
  libraryInfo(): Promise<LibraryInfo>;

  listQuestions(filter: QuestionFilter): Promise<QuestionPage>;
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
}

export const inTauri = "__TAURI_INTERNALS__" in window;

const tauriBackend: Backend = {
  libraryInfo: () => invoke("library_info"),

  listQuestions: (filter) => invoke("list_questions", { filter }),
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
};

export const api: Backend = inTauri ? tauriBackend : createMockBackend();

/** 把命令返回的错误变成一句话 */
export function errorText(e: unknown): string {
  if (typeof e === "string") return e;
  if (e instanceof Error) return e.message;
  return String(e);
}
