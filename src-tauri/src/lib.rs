mod commands;
pub mod export;
pub mod library;
pub mod render;

use std::path::PathBuf;
use std::sync::Mutex;

use library::Library;

/// 当前打开的题库。打不开时存下错误，界面上显示原因。
pub struct AppState {
    pub library: Mutex<Result<Library, String>>,
    /// 题库的 assets 文件夹；给界面取图用，不用锁数据库
    pub assets_dir: PathBuf,
    /// 电脑上的 TeX（启动时找一次）
    pub tex: Option<render::TexTools>,
}

/// 配图的 MIME 类型
fn mime(key: &str) -> &'static str {
    match key.rsplit('.').next() {
        Some("png") => "image/png",
        Some("jpg") => "image/jpeg",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("svg") => "image/svg+xml",
        _ => "application/octet-stream",
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let path = library::default_library_path();
    let library = Library::open(&path).map_err(|e| format!("打不开题库“{}”：{e}", path.display()));

    let assets_dir = path.join("assets");

    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .manage(AppState {
            library: Mutex::new(library),
            assets_dir: assets_dir.clone(),
            tex: render::find_tools(),
        })
        // 界面用 psasset://localhost/<文件名> 取题库里的配图（Windows 上是 http://psasset.localhost/）
        .register_uri_scheme_protocol("psasset", move |_ctx, request| {
            let key = request.uri().path().trim_start_matches('/');
            let key = key.split('/').next_back().unwrap_or_default().to_string();
            let response = tauri::http::Response::builder();
            match library::assets::resolve_in(&assets_dir, &key).and_then(|p| std::fs::read(p).ok())
            {
                Some(bytes) => response
                    .header("Content-Type", mime(&key))
                    // 不缓存：TikZ 重新编译后文件名不变、内容会变；本地文件读起来很快
                    .header("Cache-Control", "no-cache")
                    .body(bytes),
                None => response.status(404).body(Vec::new()),
            }
            .expect("构造响应失败")
        })
        .invoke_handler(tauri::generate_handler![
            commands::library_info,
            commands::list_question_types,
            commands::list_questions,
            commands::list_grades,
            commands::get_question,
            commands::save_question,
            commands::delete_question,
            commands::save_question_type,
            commands::question_type_usage,
            commands::delete_question_type,
            commands::list_knowledge_points,
            commands::create_knowledge_point,
            commands::rename_knowledge_point,
            commands::move_knowledge_point,
            commands::knowledge_point_usage,
            commands::delete_knowledge_point,
            commands::import_asset,
            commands::asset_info,
            commands::tex_status,
            commands::render_tikz,
            commands::tikz_source,
            commands::list_papers,
            commands::get_paper,
            commands::save_paper,
            commands::delete_paper,
            commands::papers_with_question,
            commands::list_paper_templates,
            commands::save_paper_template,
            commands::delete_paper_template,
            commands::export_paper,
            commands::open_export,
            commands::reveal_export,
        ])
        .run(tauri::generate_context!())
        .expect("PaperSmith 启动失败");
}
