//! 给界面调用的命令。错误一律转成中文文字。

use serde::Serialize;
use tauri::State;

use crate::AppState;
use crate::library::types::{BASES, QuestionType};
use crate::library::{KnowledgePoint, Library, Question, QuestionFilter, QuestionPage};

type CmdResult<T> = Result<T, String>;

fn with_library<T>(
    state: &State<AppState>,
    f: impl FnOnce(&mut Library) -> crate::library::Result<T>,
) -> CmdResult<T> {
    let mut guard = state
        .library
        .lock()
        .map_err(|_| "题库被锁住了，请重启 PaperSmith".to_string())?;
    let lib = guard.as_mut().map_err(|e| e.clone())?;
    f(lib).map_err(|e| e.to_string())
}

#[derive(Serialize)]
pub struct LibraryInfo {
    path: String,
    subjects: Vec<String>,
    tags: Vec<String>,
    /// 基本结构：[id, 中文名]
    bases: Vec<(String, String)>,
}

#[tauri::command]
pub fn library_info(state: State<AppState>) -> CmdResult<LibraryInfo> {
    with_library(&state, |lib| {
        Ok(LibraryInfo {
            path: lib.root().display().to_string(),
            subjects: lib.subjects()?,
            tags: lib.tags()?,
            bases: BASES
                .iter()
                .map(|(a, b)| (a.to_string(), b.to_string()))
                .collect(),
        })
    })
}

// ---------- 题目 ----------

#[tauri::command]
pub fn list_questions(state: State<AppState>, filter: QuestionFilter) -> CmdResult<QuestionPage> {
    with_library(&state, |lib| lib.list_questions(&filter))
}

#[tauri::command]
pub fn get_question(state: State<AppState>, id: i64) -> CmdResult<Question> {
    with_library(&state, |lib| lib.get_question(id))
}

#[tauri::command]
pub fn save_question(state: State<AppState>, question: Question) -> CmdResult<Question> {
    with_library(&state, |lib| lib.save_question(question))
}

#[tauri::command]
pub fn delete_question(state: State<AppState>, id: i64) -> CmdResult<()> {
    with_library(&state, |lib| lib.delete_question(id))
}

// ---------- 题型 ----------

#[tauri::command]
pub fn list_question_types(state: State<AppState>) -> CmdResult<Vec<QuestionType>> {
    with_library(&state, |lib| Ok(lib.question_types()))
}

#[tauri::command]
pub fn save_question_type(
    state: State<AppState>,
    question_type: QuestionType,
) -> CmdResult<QuestionType> {
    with_library(&state, |lib| lib.save_question_type(question_type))
}

#[tauri::command]
pub fn question_type_usage(state: State<AppState>, id: String) -> CmdResult<i64> {
    with_library(&state, |lib| lib.question_type_usage(&id))
}

#[tauri::command]
pub fn delete_question_type(state: State<AppState>, id: String) -> CmdResult<()> {
    with_library(&state, |lib| lib.delete_question_type(&id))
}

// ---------- 知识点 ----------

#[tauri::command]
pub fn list_knowledge_points(
    state: State<AppState>,
    subject: Option<String>,
) -> CmdResult<Vec<KnowledgePoint>> {
    with_library(&state, |lib| lib.knowledge_points(subject.as_deref()))
}

#[tauri::command]
pub fn create_knowledge_point(
    state: State<AppState>,
    subject: String,
    parent_id: Option<i64>,
    name: String,
) -> CmdResult<KnowledgePoint> {
    with_library(&state, |lib| {
        lib.create_knowledge_point(&subject, parent_id, &name)
    })
}

#[tauri::command]
pub fn rename_knowledge_point(
    state: State<AppState>,
    id: i64,
    name: String,
) -> CmdResult<KnowledgePoint> {
    with_library(&state, |lib| lib.rename_knowledge_point(id, &name))
}

#[tauri::command]
pub fn move_knowledge_point(
    state: State<AppState>,
    id: i64,
    parent_id: Option<i64>,
    index: usize,
) -> CmdResult<()> {
    with_library(&state, |lib| lib.move_knowledge_point(id, parent_id, index))
}

#[derive(Serialize)]
pub struct KnowledgePointUsage {
    descendants: i64,
    questions: i64,
}

#[tauri::command]
pub fn knowledge_point_usage(state: State<AppState>, id: i64) -> CmdResult<KnowledgePointUsage> {
    with_library(&state, |lib| {
        let (descendants, questions) = lib.knowledge_point_usage(id)?;
        Ok(KnowledgePointUsage {
            descendants,
            questions,
        })
    })
}

#[tauri::command]
pub fn delete_knowledge_point(state: State<AppState>, id: i64) -> CmdResult<()> {
    with_library(&state, |lib| lib.delete_knowledge_point(id))
}
