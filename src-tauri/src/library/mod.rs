//! 题库：一个题库是一个文件夹（plan.md 第 4 节）。
//!
//! ```text
//! 我的题库/
//!   library.sqlite
//!   assets/  templates/  types/  sources/  exports/
//! ```

mod questions;
mod schema;
pub mod text;
pub mod types;

use std::path::{Path, PathBuf};

use rusqlite::Connection;

pub use questions::{Question, QuestionFilter, QuestionPage};

pub const DB_FILE: &str = "library.sqlite";
const SUBDIRS: &[&str] = &["assets", "templates", "types", "sources", "exports"];

#[derive(Debug, thiserror::Error)]
pub enum LibraryError {
    #[error("{0}")]
    Invalid(String),
    #[error("找不到编号为 {0} 的题目")]
    NotFound(i64),
    #[error("数据库出错：{0}")]
    Db(#[from] rusqlite::Error),
    #[error("读写文件出错：{0}")]
    Io(#[from] std::io::Error),
    #[error("题目内容格式不对：{0}")]
    Json(#[from] serde_json::Error),
    #[error("这个题库是更新版本的 PaperSmith 建的（结构版本 {0}），请先升级 PaperSmith")]
    TooNew(i64),
}

pub type Result<T> = std::result::Result<T, LibraryError>;

pub struct Library {
    root: PathBuf,
    conn: Connection,
}

impl Library {
    /// 打开题库文件夹；文件夹或数据库不存在就新建，结构旧了就升级。
    pub fn open(root: impl AsRef<Path>) -> Result<Self> {
        let root = root.as_ref().to_path_buf();
        std::fs::create_dir_all(&root)?;
        for dir in SUBDIRS {
            std::fs::create_dir_all(root.join(dir))?;
        }
        let conn = Connection::open(root.join(DB_FILE))?;
        conn.pragma_update(None, "foreign_keys", true)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        let mut lib = Library { root, conn };
        lib.migrate()?;
        Ok(lib)
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    fn migrate(&mut self) -> Result<()> {
        let version: i64 = self
            .conn
            .pragma_query_value(None, "user_version", |r| r.get(0))?;
        let latest = schema::MIGRATIONS.len() as i64;
        if version > latest {
            return Err(LibraryError::TooNew(version));
        }
        for (i, sql) in schema::MIGRATIONS.iter().enumerate().skip(version as usize) {
            let tx = self.conn.transaction()?;
            tx.execute_batch(sql)?;
            tx.pragma_update(None, "user_version", i as i64 + 1)?;
            tx.commit()?;
        }
        Ok(())
    }

    pub fn schema_version(&self) -> Result<i64> {
        Ok(self
            .conn
            .pragma_query_value(None, "user_version", |r| r.get(0))?)
    }

    pub fn subjects(&self) -> Result<Vec<String>> {
        let mut stmt = self
            .conn
            .prepare(r#"SELECT name FROM subjects ORDER BY "order", id"#)?;
        let rows = stmt.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
}

/// 没有指定题库时用的默认位置：文稿/PaperSmith/我的题库。
/// 开发和测试时可以用环境变量 PAPERSMITH_LIBRARY 指到别的文件夹，不碰真实题库。
pub fn default_library_path() -> PathBuf {
    if let Some(p) = std::env::var_os("PAPERSMITH_LIBRARY") {
        return PathBuf::from(p);
    }
    dirs::document_dir()
        .or_else(dirs::home_dir)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("PaperSmith")
        .join("我的题库")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn creates_folder_layout_and_schema() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("题库");
        let lib = Library::open(&root).unwrap();
        assert!(root.join(DB_FILE).is_file());
        for d in SUBDIRS {
            assert!(root.join(d).is_dir(), "{d}");
        }
        assert_eq!(
            lib.schema_version().unwrap(),
            schema::MIGRATIONS.len() as i64
        );
        assert_eq!(lib.subjects().unwrap()[0], "数学");
    }

    #[test]
    fn reopen_keeps_data_and_does_not_rerun_migrations() {
        let dir = tempfile::tempdir().unwrap();
        drop(Library::open(dir.path()).unwrap());
        let lib = Library::open(dir.path()).unwrap();
        assert_eq!(lib.subjects().unwrap().len(), 9);
    }

    #[test]
    fn refuses_newer_schema() {
        let dir = tempfile::tempdir().unwrap();
        {
            let lib = Library::open(dir.path()).unwrap();
            lib.conn.pragma_update(None, "user_version", 999).unwrap();
        }
        assert!(matches!(
            Library::open(dir.path()),
            Err(LibraryError::TooNew(999))
        ));
    }
}
