//! 题目的增删改查和搜索。

use rusqlite::{OptionalExtension, Row, ToSql, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::text::{fts_query, search_text};
use super::types::{find_type, validate_body};
use super::{Library, LibraryError, Result};

const ORIGINS: &[&str] = &["manual", "recognized", "imported", "ai"];

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Question {
    /// 新题为空，保存后由数据库分配
    #[serde(default)]
    pub id: Option<i64>,
    pub subject: String,
    #[serde(default)]
    pub grade: Option<String>,
    pub type_id: String,
    /// 1–5
    #[serde(default)]
    pub difficulty: Option<u8>,
    /// 题目内容，结构见 plan.md 5.3
    pub body: Value,
    /// 自定义字段的值（5.9）
    #[serde(default = "empty_object")]
    pub fields: Value,
    #[serde(default)]
    pub source_year: Option<i32>,
    #[serde(default)]
    pub source_region: Option<String>,
    #[serde(default)]
    pub source_exam: Option<String>,
    #[serde(default)]
    pub source_number: Option<String>,
    /// manual / recognized / imported / ai
    #[serde(default = "manual")]
    pub origin: String,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub created_at: Option<String>,
    #[serde(default)]
    pub updated_at: Option<String>,
}

fn empty_object() -> Value {
    Value::Object(Default::default())
}

fn manual() -> String {
    "manual".into()
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct QuestionFilter {
    /// 全文搜索的关键词，空格分开表示“且”
    pub query: Option<String>,
    pub subject: Option<String>,
    pub type_id: Option<String>,
    pub difficulty: Option<u8>,
    pub tag: Option<String>,
    /// 默认 50，最多 500
    pub limit: Option<u32>,
    pub offset: Option<u32>,
}

#[derive(Debug, Clone, Serialize)]
pub struct QuestionPage {
    pub items: Vec<Question>,
    /// 符合条件的总数（不受 limit 影响）
    pub total: i64,
}

const COLUMNS: &str = "id, subject, grade, type_id, difficulty, body, fields, source_year, \
     source_region, source_exam, source_number, origin, created_at, updated_at";

fn from_row(row: &Row) -> rusqlite::Result<(Question, String, String)> {
    let q = Question {
        id: Some(row.get(0)?),
        subject: row.get(1)?,
        grade: row.get(2)?,
        type_id: row.get(3)?,
        difficulty: row.get(4)?,
        body: Value::Null,
        fields: Value::Null,
        source_year: row.get(7)?,
        source_region: row.get(8)?,
        source_exam: row.get(9)?,
        source_number: row.get(10)?,
        origin: row.get(11)?,
        tags: Vec::new(),
        created_at: row.get(12)?,
        updated_at: row.get(13)?,
    };
    Ok((q, row.get(5)?, row.get(6)?))
}

/// 空字符串当作没填。
fn blank_to_none(s: Option<String>) -> Option<String> {
    s.map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn normalize(mut q: Question) -> Result<Question> {
    q.subject = q.subject.trim().to_string();
    if q.subject.is_empty() {
        return Err(LibraryError::Invalid("要选学科".into()));
    }
    let qtype = find_type(&q.type_id)
        .ok_or_else(|| LibraryError::Invalid(format!("没有“{}”这个题型", q.type_id)))?;
    if q.difficulty.is_some_and(|d| !(1..=5).contains(&d)) {
        return Err(LibraryError::Invalid("难度应该是 1 到 5".into()));
    }
    if !ORIGINS.contains(&q.origin.as_str()) {
        return Err(LibraryError::Invalid(format!(
            "不认识的来源方式“{}”",
            q.origin
        )));
    }
    if q.fields.is_null() {
        q.fields = empty_object();
    }
    if !q.fields.is_object() {
        return Err(LibraryError::Invalid("自定义字段应该是一个对象".into()));
    }
    validate_body(&qtype, &q.body)?;
    q.grade = blank_to_none(q.grade);
    q.source_region = blank_to_none(q.source_region);
    q.source_exam = blank_to_none(q.source_exam);
    q.source_number = blank_to_none(q.source_number);
    let mut tags: Vec<String> = Vec::new();
    for t in q.tags.drain(..) {
        let t = t.trim().to_string();
        if !t.is_empty() && !tags.contains(&t) {
            tags.push(t);
        }
    }
    q.tags = tags;
    Ok(q)
}

impl Library {
    /// 新建或修改一道题（id 为空就是新建），返回存好的题。
    pub fn save_question(&mut self, q: Question) -> Result<Question> {
        let q = normalize(q)?;
        let body = serde_json::to_string(&q.body)?;
        let fields = serde_json::to_string(&q.fields)?;
        let tx = self.conn.transaction()?;
        let id =
            match q.id {
                Some(id) => {
                    let n = tx.execute(
                    "UPDATE questions SET subject = ?1, grade = ?2, type_id = ?3, difficulty = ?4,
                       body = ?5, fields = ?6, source_year = ?7, source_region = ?8,
                       source_exam = ?9, source_number = ?10, origin = ?11,
                       updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
                     WHERE id = ?12",
                    params![
                        q.subject, q.grade, q.type_id, q.difficulty, body, fields, q.source_year,
                        q.source_region, q.source_exam, q.source_number, q.origin, id
                    ],
                )?;
                    if n == 0 {
                        return Err(LibraryError::NotFound(id));
                    }
                    id
                }
                None => {
                    tx.execute(
                        "INSERT INTO questions (subject, grade, type_id, difficulty, body, fields,
                       source_year, source_region, source_exam, source_number, origin)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
                        params![
                            q.subject,
                            q.grade,
                            q.type_id,
                            q.difficulty,
                            body,
                            fields,
                            q.source_year,
                            q.source_region,
                            q.source_exam,
                            q.source_number,
                            q.origin
                        ],
                    )?;
                    tx.last_insert_rowid()
                }
            };

        tx.execute("DELETE FROM questions_fts WHERE rowid = ?1", [id])?;
        tx.execute(
            "INSERT INTO questions_fts (rowid, text) VALUES (?1, ?2)",
            params![id, search_text(&q.body)],
        )?;

        tx.execute("DELETE FROM question_tags WHERE question_id = ?1", [id])?;
        for tag in &q.tags {
            tx.execute("INSERT OR IGNORE INTO tags (name) VALUES (?1)", [tag])?;
            tx.execute(
                "INSERT INTO question_tags (question_id, tag_id)
                 SELECT ?1, id FROM tags WHERE name = ?2",
                params![id, tag],
            )?;
        }
        tx.commit()?;
        self.get_question(id)
    }

    pub fn get_question(&self, id: i64) -> Result<Question> {
        let row = self
            .conn
            .query_row(
                &format!("SELECT {COLUMNS} FROM questions WHERE id = ?1"),
                [id],
                from_row,
            )
            .optional()?
            .ok_or(LibraryError::NotFound(id))?;
        self.finish(row)
    }

    fn finish(&self, (mut q, body, fields): (Question, String, String)) -> Result<Question> {
        q.body = serde_json::from_str(&body)?;
        q.fields = serde_json::from_str(&fields)?;
        let mut stmt = self.conn.prepare_cached(
            "SELECT t.name FROM question_tags qt JOIN tags t ON t.id = qt.tag_id
             WHERE qt.question_id = ?1 ORDER BY t.name",
        )?;
        q.tags = stmt
            .query_map([q.id], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(q)
    }

    /// 删除一道题。已经组进试卷的题不能删，要先从试卷里移出。
    pub fn delete_question(&mut self, id: i64) -> Result<()> {
        let papers: i64 = self.conn.query_row(
            "SELECT COUNT(DISTINCT paper_id) FROM paper_items WHERE question_id = ?1",
            [id],
            |r| r.get(0),
        )?;
        if papers > 0 {
            return Err(LibraryError::Invalid(format!(
                "这道题在 {papers} 份试卷里，先从试卷里移出再删"
            )));
        }
        let tx = self.conn.transaction()?;
        let n = tx.execute("DELETE FROM questions WHERE id = ?1", [id])?;
        if n == 0 {
            return Err(LibraryError::NotFound(id));
        }
        tx.execute("DELETE FROM questions_fts WHERE rowid = ?1", [id])?;
        tx.commit()?;
        Ok(())
    }

    /// 按条件列出题目，最近改过的在前。
    pub fn list_questions(&self, filter: &QuestionFilter) -> Result<QuestionPage> {
        let mut conditions: Vec<&str> = Vec::new();
        let mut args: Vec<Box<dyn ToSql>> = Vec::new();

        if let Some(query) = filter.query.as_deref().and_then(fts_query) {
            conditions.push("id IN (SELECT rowid FROM questions_fts WHERE questions_fts MATCH ?)");
            args.push(Box::new(query));
        }
        if let Some(s) = filter.subject.clone().filter(|s| !s.is_empty()) {
            conditions.push("subject = ?");
            args.push(Box::new(s));
        }
        if let Some(t) = filter.type_id.clone().filter(|s| !s.is_empty()) {
            conditions.push("type_id = ?");
            args.push(Box::new(t));
        }
        if let Some(d) = filter.difficulty {
            conditions.push("difficulty = ?");
            args.push(Box::new(d));
        }
        if let Some(tag) = filter.tag.clone().filter(|s| !s.is_empty()) {
            conditions.push(
                "id IN (SELECT qt.question_id FROM question_tags qt
                        JOIN tags t ON t.id = qt.tag_id WHERE t.name = ?)",
            );
            args.push(Box::new(tag));
        }
        let where_sql = if conditions.is_empty() {
            String::new()
        } else {
            format!("WHERE {}", conditions.join(" AND "))
        };
        let arg_refs: Vec<&dyn ToSql> = args.iter().map(|a| a.as_ref()).collect();

        let total: i64 = self.conn.query_row(
            &format!("SELECT COUNT(*) FROM questions {where_sql}"),
            arg_refs.as_slice(),
            |r| r.get(0),
        )?;

        let limit = filter.limit.unwrap_or(50).clamp(1, 500);
        let offset = filter.offset.unwrap_or(0);
        let sql = format!(
            "SELECT {COLUMNS} FROM questions {where_sql}
             ORDER BY updated_at DESC, id DESC LIMIT {limit} OFFSET {offset}"
        );
        let mut stmt = self.conn.prepare(&sql)?;
        let rows: Vec<_> = stmt
            .query_map(arg_refs.as_slice(), from_row)?
            .collect::<rusqlite::Result<_>>()?;
        drop(stmt);
        let items = rows
            .into_iter()
            .map(|row| self.finish(row))
            .collect::<Result<_>>()?;
        Ok(QuestionPage { items, total })
    }

    /// 题库里用过的所有标签。
    pub fn tags(&self) -> Result<Vec<String>> {
        let mut stmt = self.conn.prepare(
            "SELECT name FROM tags WHERE id IN (SELECT tag_id FROM question_tags) ORDER BY name",
        )?;
        let rows = stmt.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn lib() -> (tempfile::TempDir, Library) {
        let dir = tempfile::tempdir().unwrap();
        let lib = Library::open(dir.path()).unwrap();
        (dir, lib)
    }

    fn choice(stem: &str) -> Question {
        Question {
            id: None,
            subject: "数学".into(),
            grade: Some("高一".into()),
            type_id: "single_choice".into(),
            difficulty: Some(2),
            body: json!({
                "kind": "choice", "multiple": false, "stem": stem,
                "options": [{"label": "A", "text": "$1$"}, {"label": "B", "text": "$2$"}],
                "answer": ["A"], "solution": "略"
            }),
            fields: json!({}),
            source_year: Some(2024),
            source_region: Some("全国".into()),
            source_exam: Some("高考甲卷".into()),
            source_number: Some("3".into()),
            origin: "manual".into(),
            tags: vec!["真题".into(), " 真题 ".into(), "".into()],
            created_at: None,
            updated_at: None,
        }
    }

    fn search(lib: &Library, query: &str) -> i64 {
        lib.list_questions(&QuestionFilter {
            query: Some(query.into()),
            ..Default::default()
        })
        .unwrap()
        .total
    }

    #[test]
    fn create_read_update_delete() {
        let (_d, mut lib) = lib();
        let saved = lib
            .save_question(choice("已知函数 $f(x)=\\sin 2x$"))
            .unwrap();
        let id = saved.id.unwrap();
        assert_eq!(saved.tags, vec!["真题"]);
        assert!(saved.created_at.is_some());
        assert_eq!(lib.get_question(id).unwrap(), saved);

        let mut edited = saved.clone();
        edited.body["stem"] = json!("已知数列 $\\{a_n\\}$");
        edited.tags = vec!["易错".into()];
        edited.source_region = Some("  ".into());
        let edited = lib.save_question(edited).unwrap();
        assert_eq!(edited.id, Some(id));
        assert_eq!(edited.tags, vec!["易错"]);
        assert_eq!(edited.source_region, None);
        assert_eq!(lib.tags().unwrap(), vec!["易错"]);

        // 搜索索引跟着更新
        assert_eq!(search(&lib, "函数"), 0);
        assert_eq!(search(&lib, "数列"), 1);

        lib.delete_question(id).unwrap();
        assert!(matches!(
            lib.get_question(id),
            Err(LibraryError::NotFound(_))
        ));
        assert_eq!(search(&lib, "数列"), 0);
        assert!(matches!(
            lib.delete_question(id),
            Err(LibraryError::NotFound(_))
        ));
    }

    #[test]
    fn rejects_invalid_questions() {
        let (_d, mut lib) = lib();
        let mut q = choice("x");
        q.type_id = "nope".into();
        assert!(lib.save_question(q).is_err());

        let mut q = choice("x");
        q.difficulty = Some(6);
        assert!(lib.save_question(q).is_err());

        let mut q = choice("x");
        q.body["answer"] = json!(["Z"]);
        let err = lib.save_question(q).unwrap_err().to_string();
        assert!(err.contains("Z"), "{err}");

        let mut q = choice("x");
        q.id = Some(12345);
        assert!(matches!(
            lib.save_question(q),
            Err(LibraryError::NotFound(12345))
        ));
        assert_eq!(
            lib.list_questions(&QuestionFilter::default())
                .unwrap()
                .total,
            0
        );
    }

    #[test]
    fn full_text_search_and_filters() {
        let (_d, mut lib) = lib();
        lib.save_question(choice("已知函数 $f(x)=\\sin 2x$，则最小正周期为"))
            .unwrap();
        lib.save_question(choice("已知集合 $A=\\{1,2\\}$")).unwrap();
        let mut fill = choice("");
        fill.type_id = "fill".into();
        fill.difficulty = Some(4);
        fill.tags = vec!["易错".into()];
        fill.body = json!({"kind": "fill", "stem": "函数 $y=\\log_2 x$ 的定义域是{{blank:1}}",
                           "blanks": [{"answer": "$(0,+\\infty)$"}]});
        lib.save_question(fill).unwrap();

        assert_eq!(search(&lib, "已知"), 2);
        assert_eq!(search(&lib, "函数"), 2);
        assert_eq!(search(&lib, "函数 周期"), 1);
        assert_eq!(search(&lib, "sin"), 1);
        assert_eq!(search(&lib, "log"), 1);
        assert_eq!(search(&lib, "定义域"), 1);
        assert_eq!(search(&lib, "知函"), 1);
        assert_eq!(search(&lib, "frac"), 0);
        // 只有标点的搜索词等于不搜
        assert_eq!(search(&lib, "\"("), 3);

        let by = |f: QuestionFilter| lib.list_questions(&f).unwrap().total;
        assert_eq!(
            by(QuestionFilter {
                type_id: Some("fill".into()),
                ..Default::default()
            }),
            1
        );
        assert_eq!(
            by(QuestionFilter {
                difficulty: Some(2),
                ..Default::default()
            }),
            2
        );
        assert_eq!(
            by(QuestionFilter {
                tag: Some("易错".into()),
                ..Default::default()
            }),
            1
        );
        assert_eq!(
            by(QuestionFilter {
                subject: Some("物理".into()),
                ..Default::default()
            }),
            0
        );
        assert_eq!(
            by(QuestionFilter {
                query: Some("函数".into()),
                type_id: Some("single_choice".into()),
                ..Default::default()
            }),
            1
        );

        let page = lib
            .list_questions(&QuestionFilter {
                limit: Some(2),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.items.len(), 2);
        assert_eq!(page.total, 3);
    }

    #[test]
    fn question_in_paper_cannot_be_deleted() {
        let (_d, mut lib) = lib();
        let id = lib.save_question(choice("x")).unwrap().id.unwrap();
        lib.conn
            .execute_batch(&format!(
                "INSERT INTO papers (id, title) VALUES (1, '月考');
                 INSERT INTO paper_sections (id, paper_id, title) VALUES (1, 1, '一、单选题');
                 INSERT INTO paper_items (paper_id, section_id, question_id) VALUES (1, 1, {id});"
            ))
            .unwrap();
        let err = lib.delete_question(id).unwrap_err().to_string();
        assert!(err.contains("1 份试卷"), "{err}");
        assert!(lib.get_question(id).is_ok());
    }
}
