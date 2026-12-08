mod commands;
pub mod library;

use std::sync::Mutex;

use library::Library;

/// 当前打开的题库。打不开时存下错误，界面上显示原因。
pub struct AppState {
    pub library: Mutex<Result<Library, String>>,
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let path = library::default_library_path();
    let library = Library::open(&path).map_err(|e| format!("打不开题库“{}”：{e}", path.display()));

    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .manage(AppState {
            library: Mutex::new(library),
        })
        .invoke_handler(tauri::generate_handler![
            commands::library_info,
            commands::list_question_types,
            commands::list_questions,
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
        ])
        .run(tauri::generate_context!())
        .expect("PaperSmith 启动失败");
}
