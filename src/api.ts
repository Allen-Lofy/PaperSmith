// 调用 Rust 侧的命令（src-tauri/src/commands.rs）。
// 在普通浏览器里打开时（只跑 vite，没有 Tauri）改用内存里的示例数据，方便调界面；数据不保存。

import { invoke } from "@tauri-apps/api/core";
import type { LibraryInfo, Question, QuestionFilter, QuestionPage, QuestionType } from "./types";
import { createMockBackend } from "./mock";

export interface Backend {
  libraryInfo(): Promise<LibraryInfo>;
  listQuestionTypes(): Promise<QuestionType[]>;
  listQuestions(filter: QuestionFilter): Promise<QuestionPage>;
  getQuestion(id: number): Promise<Question>;
  saveQuestion(question: Question): Promise<Question>;
  deleteQuestion(id: number): Promise<void>;
}

export const inTauri = "__TAURI_INTERNALS__" in window;

const tauriBackend: Backend = {
  libraryInfo: () => invoke("library_info"),
  listQuestionTypes: () => invoke("list_question_types"),
  listQuestions: (filter) => invoke("list_questions", { filter }),
  getQuestion: (id) => invoke("get_question", { id }),
  saveQuestion: (question) => invoke("save_question", { question }),
  deleteQuestion: (id) => invoke("delete_question", { id }),
};

export const api: Backend = inTauri ? tauriBackend : createMockBackend();

/** 把命令返回的错误变成一句话 */
export function errorText(e: unknown): string {
  if (typeof e === "string") return e;
  if (e instanceof Error) return e.message;
  return String(e);
}
