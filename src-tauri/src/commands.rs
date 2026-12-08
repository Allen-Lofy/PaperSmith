//! 给界面调用的命令。错误一律转成中文文字。

use serde::Serialize;
use tauri::State;

use crate::AppState;
use crate::library::types::{QuestionType, builtin_types};
use crate::library::{Library, Question, QuestionFilter, QuestionPage};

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
}

#[tauri::command]
pub fn library_info(state: State<AppState>) -> CmdResult<LibraryInfo> {
    with_library(&state, |lib| {
        Ok(LibraryInfo {
            path: lib.root().display().to_string(),
            subjects: lib.subjects()?,
            tags: lib.tags()?,
        })
    })
}

#[tauri::command]
pub fn list_question_types() -> Vec<QuestionType> {
    builtin_types()
}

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
