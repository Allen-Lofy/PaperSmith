//! 试卷（plan.md 5.4）：试卷 → 大题 → 题；每题的分值可以细到每个小问、每个空。
//!
//! 保存时整份试卷一起写（大题和题先删后插，在一个事务里），界面上怎么拖、怎么改都只要最后存一次。

use rusqlite::{OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::{Library, LibraryError, Result, new_uuid};

fn empty_object() -> Value {
    Value::Object(Default::default())
}

/// 一道题在试卷里的分值：
/// `{"total": 5}`，或者按小问 `{"parts": [4, 6]}`、按空 `{"blanks": [3, 2]}`（总分是它们的和）
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PaperItem {
    pub question_id: i64,
    #[serde(default = "empty_object")]
    pub score: Value,
    /// 这份卷里单独改的配图大小等（不影响题库里的原题，plan.md 5.6）
    #[serde(default)]
    pub figure_overrides: Option<Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PaperSection {
    #[serde(default)]
    pub id: Option<i64>,
    /// 如“单项选择题”；编号（一、二、）由模板加
    pub title: String,
    /// 大题说明；不写就自动生成“本题共 8 小题，每小题 5 分，共 40 分”
    #[serde(default)]
    pub note: Option<String>,
    #[serde(default)]
    pub items: Vec<PaperItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Paper {
    #[serde(default)]
    pub id: Option<i64>,
    #[serde(default)]
    pub uuid: Option<String>,
    pub title: String,
    /// 用哪个模板（templates 里的 id）
    #[serde(default)]
    pub template_id: Option<String>,
    /// 这份卷覆盖的模板参数，以及卷头信息（学校、考试、时长、目标总分…）
    #[serde(default = "empty_object")]
    pub overrides: Value,
    #[serde(default)]
    pub sections: Vec<PaperSection>,
    #[serde(default)]
    pub created_at: Option<String>,
    #[serde(default)]
    pub updated_at: Option<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct PaperSummary {
    pub id: i64,
    pub uuid: String,
    pub title: String,
    pub template_id: Option<String>,
    pub question_count: i64,
    pub total_score: f64,
    pub created_at: String,
    pub updated_at: String,
}

/// 一道题的总分：total，或者 parts / blanks 之和
pub fn item_total(score: &Value) -> f64 {
    if let Some(t) = score.get("total").and_then(Value::as_f64) {
        return t;
    }
    ["parts", "blanks"]
        .iter()
        .filter_map(|k| score.get(*k).and_then(Value::as_array))
        .flat_map(|a| a.iter().filter_map(Value::as_f64))
        .sum()
}

fn check_score(score: &Value, n: usize) -> Result<()> {
    let bad = || LibraryError::Invalid(format!("第 {n} 题的分值格式不对"));
    let Some(map) = score.as_object() else {
        return Err(bad());
    };
    for (k, v) in map {
        match k.as_str() {
            "total" => {
                if !v.as_f64().is_some_and(|x| (0.0..=1000.0).contains(&x)) {
                    return Err(LibraryError::Invalid(format!(
                        "第 {n} 题的分值应该是 0 到 1000 之间的数"
                    )));
                }
            }
            "parts" | "blanks" => {
                let ok = v
                    .as_array()
                    .is_some_and(|a| a.iter().all(|x| x.as_f64().is_some_and(|x| x >= 0.0)));
                if !ok {
                    return Err(bad());
                }
            }
            _ => {}
        }
    }
    Ok(())
}

impl Library {
    pub fn list_papers(&self) -> Result<Vec<PaperSummary>> {
        let mut stmt = self.conn.prepare(
            "SELECT p.id, p.uuid, p.title, p.template_id, p.created_at, ifnull(p.updated_at, p.created_at),
                    (SELECT COUNT(*) FROM paper_items i WHERE i.paper_id = p.id)
             FROM papers p ORDER BY ifnull(p.updated_at, p.created_at) DESC, p.id DESC",
        )?;
        let mut out: Vec<PaperSummary> = stmt
            .query_map([], |r| {
                Ok(PaperSummary {
                    id: r.get(0)?,
                    uuid: r.get(1)?,
                    title: r.get(2)?,
                    template_id: r.get(3)?,
                    created_at: r.get(4)?,
                    updated_at: r.get(5)?,
                    question_count: r.get(6)?,
                    total_score: 0.0,
                })
            })?
            .collect::<rusqlite::Result<_>>()?;
        let mut stmt = self
            .conn
            .prepare_cached("SELECT score FROM paper_items WHERE paper_id = ?1")?;
        for p in &mut out {
            p.total_score = stmt
                .query_map([p.id], |r| r.get::<_, String>(0))?
                .filter_map(|s| s.ok())
                .filter_map(|s| serde_json::from_str::<Value>(&s).ok())
                .map(|v| item_total(&v))
                .sum();
        }
        Ok(out)
    }

    pub fn get_paper(&self, id: i64) -> Result<Paper> {
        let row = self
            .conn
            .query_row(
                "SELECT uuid, title, template_id, overrides, created_at, ifnull(updated_at, created_at) FROM papers WHERE id = ?1",
                [id],
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, Option<String>>(2)?,
                        r.get::<_, String>(3)?,
                        r.get::<_, String>(4)?,
                        r.get::<_, String>(5)?,
                    ))
                },
            )
            .optional()?
            .ok_or_else(|| LibraryError::Missing(format!("编号为 {id} 的试卷")))?;
        let mut stmt = self
            .conn
            .prepare(r#"SELECT id, title, note FROM paper_sections WHERE paper_id = ?1 ORDER BY "order", id"#)?;
        let mut sections: Vec<PaperSection> = stmt
            .query_map([id], |r| {
                Ok(PaperSection {
                    id: Some(r.get(0)?),
                    title: r.get(1)?,
                    note: r.get(2)?,
                    items: Vec::new(),
                })
            })?
            .collect::<rusqlite::Result<_>>()?;
        let mut stmt = self.conn.prepare(
            r#"SELECT question_id, score, figure_overrides FROM paper_items WHERE section_id = ?1 ORDER BY "order""#,
        )?;
        for sec in &mut sections {
            sec.items = stmt
                .query_map([sec.id], |r| {
                    Ok((
                        r.get::<_, i64>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, Option<String>>(2)?,
                    ))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?
                .into_iter()
                .map(|(question_id, score, fo)| PaperItem {
                    question_id,
                    score: serde_json::from_str(&score).unwrap_or_else(|_| empty_object()),
                    figure_overrides: fo.and_then(|s| serde_json::from_str(&s).ok()),
                })
                .collect();
        }
        Ok(Paper {
            id: Some(id),
            uuid: Some(row.0),
            title: row.1,
            template_id: row.2,
            overrides: serde_json::from_str(&row.3).unwrap_or_else(|_| empty_object()),
            sections,
            created_at: Some(row.4),
            updated_at: Some(row.5),
        })
    }

    /// 新建或保存整份试卷（id 为空就是新建）
    pub fn save_paper(&mut self, p: Paper) -> Result<Paper> {
        let title = p.title.trim().to_string();
        if title.is_empty() {
            return Err(LibraryError::Invalid("试卷要有标题".into()));
        }
        if !p.overrides.is_object() {
            return Err(LibraryError::Invalid("试卷的设置格式不对".into()));
        }
        // 题号跨大题连续，一道题在一份卷里只能出现一次
        let mut seen = std::collections::HashSet::new();
        let mut n = 0;
        for sec in &p.sections {
            if sec.title.trim().is_empty() {
                return Err(LibraryError::Invalid("大题要有标题，如“单项选择题”".into()));
            }
            for item in &sec.items {
                n += 1;
                if !seen.insert(item.question_id) {
                    return Err(LibraryError::Invalid(format!("第 {n} 题和前面的题重复了")));
                }
                check_score(&item.score, n)?;
                let exists: bool = self.conn.query_row(
                    "SELECT EXISTS (SELECT 1 FROM questions WHERE id = ?1)",
                    [item.question_id],
                    |r| r.get(0),
                )?;
                if !exists {
                    return Err(LibraryError::NotFound(item.question_id));
                }
            }
        }
        let overrides = serde_json::to_string(&p.overrides)?;
        let tx = self.conn.transaction()?;
        let id = match p.id {
            Some(id) => {
                let changed = tx.execute(
                    "UPDATE papers SET title = ?1, template_id = ?2, overrides = ?3,
                       updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now') WHERE id = ?4",
                    params![title, p.template_id, overrides, id],
                )?;
                if changed == 0 {
                    return Err(LibraryError::Missing(format!("编号为 {id} 的试卷")));
                }
                tx.execute("DELETE FROM paper_sections WHERE paper_id = ?1", [id])?;
                id
            }
            None => {
                tx.execute(
                    "INSERT INTO papers (uuid, title, template_id, overrides, updated_at)
                     VALUES (?1, ?2, ?3, ?4, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))",
                    params![
                        p.uuid
                            .clone()
                            .filter(|u| !u.is_empty())
                            .unwrap_or_else(new_uuid),
                        title,
                        p.template_id,
                        overrides
                    ],
                )?;
                tx.last_insert_rowid()
            }
        };
        for (si, sec) in p.sections.iter().enumerate() {
            tx.execute(
                r#"INSERT INTO paper_sections (paper_id, title, note, "order") VALUES (?1, ?2, ?3, ?4)"#,
                params![id, sec.title.trim(), sec.note.as_deref().map(str::trim).filter(|s| !s.is_empty()), si as i64],
            )?;
            let sid = tx.last_insert_rowid();
            for (ii, item) in sec.items.iter().enumerate() {
                tx.execute(
                    r#"INSERT INTO paper_items (paper_id, section_id, question_id, "order", score, figure_overrides)
                       VALUES (?1, ?2, ?3, ?4, ?5, ?6)"#,
                    params![
                        id,
                        sid,
                        item.question_id,
                        ii as i64,
                        serde_json::to_string(&item.score)?,
                        item.figure_overrides.as_ref().map(serde_json::to_string).transpose()?
                    ],
                )?;
            }
        }
        tx.commit()?;
        self.get_paper(id)
    }

    pub fn delete_paper(&mut self, id: i64) -> Result<()> {
        let n = self
            .conn
            .execute("DELETE FROM papers WHERE id = ?1", [id])?;
        if n == 0 {
            return Err(LibraryError::Missing(format!("编号为 {id} 的试卷")));
        }
        Ok(())
    }

    /// 这道题在哪些试卷里（组卷时提示“用过”，plan.md 5.4）
    pub fn papers_with_question(&self, question_id: i64) -> Result<Vec<(i64, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT DISTINCT p.id, p.title FROM papers p JOIN paper_items i ON i.paper_id = p.id
             WHERE i.question_id = ?1 ORDER BY p.id DESC",
        )?;
        let rows = stmt.query_map([question_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn lib_with_questions(n: usize) -> (tempfile::TempDir, Library, Vec<i64>) {
        let dir = tempfile::tempdir().unwrap();
        let mut lib = Library::open(dir.path()).unwrap();
        let ids = (0..n)
            .map(|i| {
                lib.save_question(crate::library::questions::tests::sample(&format!(
                    "第 {i} 题"
                )))
                .unwrap()
                .id
                .unwrap()
            })
            .collect();
        (dir, lib, ids)
    }

    fn paper(ids: &[i64]) -> Paper {
        Paper {
            id: None,
            uuid: None,
            title: " 高一月考 ".into(),
            template_id: Some("standard".into()),
            overrides: json!({"exam": "第一次月考", "duration": 120}),
            sections: vec![
                PaperSection {
                    id: None,
                    title: "单项选择题".into(),
                    note: None,
                    items: ids[..2]
                        .iter()
                        .map(|&q| PaperItem {
                            question_id: q,
                            score: json!({"total": 5}),
                            figure_overrides: None,
                        })
                        .collect(),
                },
                PaperSection {
                    id: None,
                    title: "解答题".into(),
                    note: Some("解答应写出文字说明。".into()),
                    items: vec![PaperItem {
                        question_id: ids[2],
                        score: json!({"parts": [4, 6]}),
                        figure_overrides: None,
                    }],
                },
            ],
            created_at: None,
            updated_at: None,
        }
    }

    #[test]
    fn save_read_update_delete() {
        let (_d, mut lib, ids) = lib_with_questions(4);
        let saved = lib.save_paper(paper(&ids)).unwrap();
        let id = saved.id.unwrap();
        assert_eq!(saved.title, "高一月考");
        assert_eq!(saved.sections.len(), 2);
        assert_eq!(saved.sections[0].items.len(), 2);
        assert_eq!(
            saved.sections[1].note.as_deref(),
            Some("解答应写出文字说明。")
        );
        assert_eq!(lib.get_paper(id).unwrap(), saved);

        let list = lib.list_papers().unwrap();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].question_count, 3);
        assert_eq!(list[0].total_score, 20.0);

        // 改：换顺序、加题
        let mut edited = saved.clone();
        edited.sections.swap(0, 1);
        edited.sections[1].items.push(PaperItem {
            question_id: ids[3],
            score: json!({"total": 5}),
            figure_overrides: None,
        });
        let edited = lib.save_paper(edited).unwrap();
        assert_eq!(edited.sections[0].title, "解答题");
        assert_eq!(edited.sections[1].items.len(), 3);
        assert_eq!(
            lib.papers_with_question(ids[3]).unwrap(),
            vec![(id, "高一月考".to_string())]
        );

        // 组进试卷的题不能删
        assert!(lib.delete_question(ids[0]).is_err());
        lib.delete_paper(id).unwrap();
        assert!(lib.get_paper(id).is_err());
        assert!(lib.delete_question(ids[0]).is_ok());
    }

    #[test]
    fn rejects_bad_papers() {
        let (_d, mut lib, ids) = lib_with_questions(3);
        let mut p = paper(&ids);
        p.title = "  ".into();
        assert!(lib.save_paper(p).is_err());

        let mut p = paper(&ids);
        p.sections[1].items[0].question_id = ids[0];
        let err = lib.save_paper(p).unwrap_err().to_string();
        assert!(err.contains("重复"), "{err}");

        let mut p = paper(&ids);
        p.sections[0].items[0].score = json!({"total": -1});
        assert!(lib.save_paper(p).is_err());

        let mut p = paper(&ids);
        p.sections[0].items[0].question_id = 9999;
        assert!(lib.save_paper(p).is_err());
        assert!(lib.list_papers().unwrap().is_empty());
    }

    #[test]
    fn item_totals() {
        assert_eq!(item_total(&json!({"total": 6})), 6.0);
        assert_eq!(item_total(&json!({"parts": [4, 6.5]})), 10.5);
        assert_eq!(item_total(&json!({"blanks": [2, 3]})), 5.0);
        assert_eq!(item_total(&json!({})), 0.0);
    }
}
