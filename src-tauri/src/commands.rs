//! 给界面调用的命令。错误一律转成中文文字。

use serde::Serialize;
use tauri::State;

use crate::AppState;
use crate::export;
use crate::library::types::{BASES, QuestionType};
use crate::library::{
    Asset, GradeGroup, KnowledgePoint, Library, Paper, PaperSummary, PaperTemplate, Question,
    QuestionFilter, QuestionPage,
};
use crate::render;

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

/// 按年级看题库（某个学科，不给就是全部学科）：每个年级的题数和各知识点的题数
#[tauri::command]
pub fn list_grades(state: State<AppState>, subject: Option<String>) -> CmdResult<Vec<GradeGroup>> {
    with_library(&state, |lib| lib.grade_overview(subject.as_deref()))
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

// ---------- 配图 ----------

/// 存一张图：请求体就是图片的原始字节（界面用 invoke 传 Uint8Array）
#[tauri::command]
pub fn import_asset(state: State<AppState>, request: tauri::ipc::Request) -> CmdResult<Asset> {
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else {
        return Err("没有收到图片数据".into());
    };
    with_library(&state, |lib| lib.import_asset(bytes))
}

#[tauri::command]
pub fn asset_info(state: State<AppState>, key: String) -> CmdResult<Option<Asset>> {
    with_library(&state, |lib| lib.asset(&key))
}

#[derive(Serialize)]
pub struct TexStatus {
    available: bool,
    /// 找到的 latex 在哪
    engine: Option<String>,
}

#[tauri::command]
pub fn tex_status(state: State<AppState>) -> TexStatus {
    TexStatus {
        available: state.tex.is_some(),
        engine: state.tex.as_ref().map(|t| t.latex.display().to_string()),
    }
}

/// 编译 TikZ 并存进题库。同样的代码编译过就直接用缓存。编译在后台线程里做，不占着题库。
#[tauri::command]
pub async fn render_tikz(state: State<'_, AppState>, code: String) -> CmdResult<Asset> {
    let code = code.trim().to_string();
    let cached = with_library(&state, |lib| lib.find_tikz(&code))?;
    if let Some(asset) = cached {
        return Ok(asset);
    }
    let tools = state
        .tex
        .clone()
        .ok_or_else(|| render::RenderError::NoTex.to_string())?;
    let source = code.clone();
    let svg = tauri::async_runtime::spawn_blocking(move || render::compile_tikz(&tools, &source))
        .await
        .map_err(|e| format!("编译线程出错：{e}"))?
        .map_err(|e| e.to_string())?;
    with_library(&state, |lib| lib.store_tikz(&code, &svg))
}

#[tauri::command]
pub fn tikz_source(state: State<AppState>, key: String) -> CmdResult<String> {
    with_library(&state, |lib| lib.tikz_source(&key))
}

// ---------- 试卷 ----------

#[tauri::command]
pub fn list_papers(state: State<AppState>) -> CmdResult<Vec<PaperSummary>> {
    with_library(&state, |lib| lib.list_papers())
}

#[tauri::command]
pub fn get_paper(state: State<AppState>, id: i64) -> CmdResult<Paper> {
    with_library(&state, |lib| lib.get_paper(id))
}

#[tauri::command]
pub fn save_paper(state: State<AppState>, paper: Paper) -> CmdResult<Paper> {
    with_library(&state, |lib| lib.save_paper(paper))
}

#[tauri::command]
pub fn delete_paper(state: State<AppState>, id: i64) -> CmdResult<()> {
    with_library(&state, |lib| lib.delete_paper(id))
}

/// 哪些试卷用了这道题：[试卷编号, 标题]
#[tauri::command]
pub fn papers_with_question(state: State<AppState>, id: i64) -> CmdResult<Vec<(i64, String)>> {
    with_library(&state, |lib| lib.papers_with_question(id))
}

// ---------- 排版模板 ----------

#[tauri::command]
pub fn list_paper_templates(state: State<AppState>) -> CmdResult<Vec<PaperTemplate>> {
    with_library(&state, |lib| Ok(lib.paper_templates()))
}

#[tauri::command]
pub fn save_paper_template(
    state: State<AppState>,
    template: PaperTemplate,
) -> CmdResult<PaperTemplate> {
    with_library(&state, |lib| lib.save_paper_template(template))
}

#[tauri::command]
pub fn delete_paper_template(state: State<AppState>, id: String) -> CmdResult<()> {
    with_library(&state, |lib| lib.delete_paper_template(&id))
}

// ---------- 导出 ----------

/// 导出试卷：format 是 pdf（编译成 PDF）或 tex（只要 LaTeX 源码）。生成在题库的 exports 文件夹里
#[tauri::command]
pub async fn export_paper(
    state: State<'_, AppState>,
    id: i64,
    teacher: bool,
    format: String,
) -> CmdResult<export::Exported> {
    let job = with_library(&state, |lib| Ok(export::prepare(lib, id, teacher)))?
        .map_err(|e| e.to_string())?;
    let tools = state.tex.clone();
    tauri::async_runtime::spawn_blocking(move || {
        if format == "tex" {
            export::save_source(&job)
        } else {
            export::compile(tools.as_ref(), &job)
        }
    })
    .await
    .map_err(|e| format!("导出线程出错：{e}"))?
    .map_err(|e| e.to_string())
}

/// 导出的文件只能在题库的 exports 文件夹里打开
fn export_path(state: &State<AppState>, path: &str) -> CmdResult<std::path::PathBuf> {
    let exports = with_library(state, |lib| Ok(lib.root().join("exports")))?;
    let p = std::path::PathBuf::from(path);
    let ok = p
        .canonicalize()
        .ok()
        .zip(exports.canonicalize().ok())
        .is_some_and(|(p, e)| p.starts_with(e));
    if ok {
        Ok(p)
    } else {
        Err("只能打开题库导出文件夹里的文件".into())
    }
}

/// 用系统默认的程序打开导出的 PDF
#[tauri::command]
pub fn open_export(app: tauri::AppHandle, state: State<AppState>, path: String) -> CmdResult<()> {
    use tauri_plugin_opener::OpenerExt;
    let p = export_path(&state, &path)?;
    app.opener()
        .open_path(p.display().to_string(), None::<&str>)
        .map_err(|e| format!("打不开：{e}"))
}

/// 在访达里显示导出的文件
#[tauri::command]
pub fn reveal_export(app: tauri::AppHandle, state: State<AppState>, path: String) -> CmdResult<()> {
    use tauri_plugin_opener::OpenerExt;
    let p = export_path(&state, &path)?;
    app.opener()
        .reveal_item_in_dir(p)
        .map_err(|e| format!("打不开：{e}"))
}
