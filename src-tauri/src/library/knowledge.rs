//! 知识点树（plan.md 第 4 节）：按学科分开，深度不限，同一层不重名。

use rusqlite::{OptionalExtension, params};
use serde::{Deserialize, Serialize};

use super::{Library, LibraryError, Result, new_uuid};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct KnowledgePoint {
    pub id: i64,
    pub uuid: String,
    pub parent_id: Option<i64>,
    pub subject: String,
    pub name: String,
    pub order: i64,
    /// 直接挂在这个知识点上的题数（不含子知识点）
    pub question_count: i64,
}

/// 某个知识点和它所有子孙的 id（递归查询），用在筛选里
pub(super) const DESCENDANTS_SQL: &str = "WITH RECURSIVE sub(id) AS (
        SELECT ?1 UNION ALL
        SELECT k.id FROM knowledge_points k JOIN sub ON k.parent_id = sub.id)
     SELECT id FROM sub";

fn clean_name(name: &str) -> Result<String> {
    let name = name.trim();
    if name.is_empty() {
        return Err(LibraryError::Invalid("知识点名称不能为空".into()));
    }
    if name.chars().count() > 60 {
        return Err(LibraryError::Invalid(
            "知识点名称太长了（最多 60 个字）".into(),
        ));
    }
    Ok(name.to_string())
}

fn duplicate(name: &str) -> LibraryError {
    LibraryError::Invalid(format!("这一层已经有“{name}”了"))
}

fn is_unique_violation(e: &rusqlite::Error) -> bool {
    matches!(e, rusqlite::Error::SqliteFailure(f, _)
        if f.extended_code == rusqlite::ffi::SQLITE_CONSTRAINT_UNIQUE)
}

impl Library {
    pub fn knowledge_points(&self, subject: Option<&str>) -> Result<Vec<KnowledgePoint>> {
        let mut stmt = self.conn.prepare(
            r#"SELECT k.id, k.uuid, k.parent_id, k.subject, k.name, k."order",
                      (SELECT COUNT(*) FROM question_knowledge_points q WHERE q.kp_id = k.id)
               FROM knowledge_points k
               WHERE ?1 IS NULL OR k.subject = ?1
               ORDER BY k.subject, k."order", k.id"#,
        )?;
        let rows = stmt.query_map([subject], |r| {
            Ok(KnowledgePoint {
                id: r.get(0)?,
                uuid: r.get(1)?,
                parent_id: r.get(2)?,
                subject: r.get(3)?,
                name: r.get(4)?,
                order: r.get(5)?,
                question_count: r.get(6)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn knowledge_point(&self, id: i64) -> Result<KnowledgePoint> {
        self.knowledge_points(None)?
            .into_iter()
            .find(|k| k.id == id)
            .ok_or_else(|| LibraryError::Missing(format!("编号为 {id} 的知识点")))
    }

    fn kp_subject(&self, id: i64) -> Result<String> {
        self.conn
            .query_row(
                "SELECT subject FROM knowledge_points WHERE id = ?1",
                [id],
                |r| r.get(0),
            )
            .optional()?
            .ok_or_else(|| LibraryError::Missing(format!("编号为 {id} 的知识点")))
    }

    /// 在 parent 下面（为空就是第一层）新建一个知识点，排在最后。
    pub fn create_knowledge_point(
        &mut self,
        subject: &str,
        parent_id: Option<i64>,
        name: &str,
    ) -> Result<KnowledgePoint> {
        let name = clean_name(name)?;
        let subject = subject.trim();
        if subject.is_empty() {
            return Err(LibraryError::Invalid("要选学科".into()));
        }
        if let Some(p) = parent_id
            && self.kp_subject(p)? != subject
        {
            return Err(LibraryError::Invalid("上级知识点属于别的学科".into()));
        }
        let order: i64 = self.conn.query_row(
            r#"SELECT ifnull(MAX("order"), 0) + 1 FROM knowledge_points
               WHERE subject = ?1 AND ifnull(parent_id, 0) = ifnull(?2, 0)"#,
            params![subject, parent_id],
            |r| r.get(0),
        )?;
        self.conn
            .execute(
                r#"INSERT INTO knowledge_points (uuid, parent_id, subject, name, "order")
                   VALUES (?1, ?2, ?3, ?4, ?5)"#,
                params![new_uuid(), parent_id, subject, name, order],
            )
            .map_err(|e| {
                if is_unique_violation(&e) {
                    duplicate(&name)
                } else {
                    e.into()
                }
            })?;
        self.knowledge_point(self.conn.last_insert_rowid())
    }

    pub fn rename_knowledge_point(&mut self, id: i64, name: &str) -> Result<KnowledgePoint> {
        let name = clean_name(name)?;
        let n = self
            .conn
            .execute(
                "UPDATE knowledge_points SET name = ?1 WHERE id = ?2",
                params![name, id],
            )
            .map_err(|e| {
                if is_unique_violation(&e) {
                    duplicate(&name)
                } else {
                    e.into()
                }
            })?;
        if n == 0 {
            return Err(LibraryError::Missing(format!("编号为 {id} 的知识点")));
        }
        self.knowledge_point(id)
    }

    /// 移到 parent 下面的第 index 个位置（从 0 数）。不能移到自己或自己的子孙下面。
    pub fn move_knowledge_point(
        &mut self,
        id: i64,
        parent_id: Option<i64>,
        index: usize,
    ) -> Result<()> {
        let subject = self.kp_subject(id)?;
        if let Some(p) = parent_id {
            if self.kp_subject(p)? != subject {
                return Err(LibraryError::Invalid("不能移到别的学科下面".into()));
            }
            let inside: bool = self.conn.query_row(
                &format!("SELECT ?2 IN ({DESCENDANTS_SQL})"),
                params![id, p],
                |r| r.get(0),
            )?;
            if inside {
                return Err(LibraryError::Invalid("不能移到它自己或它的下级里面".into()));
            }
        }
        let tx = self.conn.transaction()?;
        let siblings: Vec<i64> = {
            let mut stmt = tx.prepare(
                r#"SELECT id FROM knowledge_points
                   WHERE subject = ?1 AND ifnull(parent_id, 0) = ifnull(?2, 0) AND id != ?3
                   ORDER BY "order", id"#,
            )?;
            stmt.query_map(params![subject, parent_id, id], |r| r.get(0))?
                .collect::<rusqlite::Result<_>>()?
        };
        let mut ordered = siblings;
        ordered.insert(index.min(ordered.len()), id);
        let name: String = tx.query_row(
            "SELECT name FROM knowledge_points WHERE id = ?1",
            [id],
            |r| r.get(0),
        )?;
        tx.execute(
            "UPDATE knowledge_points SET parent_id = ?1 WHERE id = ?2",
            params![parent_id, id],
        )
        .map_err(|e| {
            if is_unique_violation(&e) {
                duplicate(&name)
            } else {
                e.into()
            }
        })?;
        for (i, kp) in ordered.iter().enumerate() {
            tx.execute(
                r#"UPDATE knowledge_points SET "order" = ?1 WHERE id = ?2"#,
                params![i as i64 + 1, kp],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    /// 删除前给界面看的影响：子孙知识点个数、挂在这些知识点上的题数（题本身不删）
    pub fn knowledge_point_usage(&self, id: i64) -> Result<(i64, i64)> {
        self.kp_subject(id)?;
        let descendants: i64 = self.conn.query_row(
            &format!("SELECT COUNT(*) - 1 FROM ({DESCENDANTS_SQL})"),
            [id],
            |r| r.get(0),
        )?;
        let questions: i64 = self.conn.query_row(
            &format!(
                "SELECT COUNT(DISTINCT question_id) FROM question_knowledge_points
                 WHERE kp_id IN ({DESCENDANTS_SQL})"
            ),
            [id],
            |r| r.get(0),
        )?;
        Ok((descendants, questions))
    }

    /// 删除知识点和它的所有下级；题目不删，只是不再挂在这些知识点上。
    pub fn delete_knowledge_point(&mut self, id: i64) -> Result<()> {
        let n = self
            .conn
            .execute("DELETE FROM knowledge_points WHERE id = ?1", [id])?;
        if n == 0 {
            return Err(LibraryError::Missing(format!("编号为 {id} 的知识点")));
        }
        Ok(())
    }

    /// 按名称路径找知识点，没有的就一路建出来，返回最后一级。MCP 录题时用（plan.md 第 6 节）。
    pub fn ensure_knowledge_point_path(
        &mut self,
        subject: &str,
        path: &[String],
    ) -> Result<KnowledgePoint> {
        if path.is_empty() {
            return Err(LibraryError::Invalid("知识点路径不能为空".into()));
        }
        let mut parent: Option<i64> = None;
        let mut last = None;
        for name in path {
            let name = clean_name(name)?;
            let found: Option<i64> = self
                .conn
                .query_row(
                    "SELECT id FROM knowledge_points
                     WHERE subject = ?1 AND ifnull(parent_id, 0) = ifnull(?2, 0) AND name = ?3",
                    params![subject, parent, name],
                    |r| r.get(0),
                )
                .optional()?;
            let id = match found {
                Some(id) => id,
                None => self.create_knowledge_point(subject, parent, &name)?.id,
            };
            parent = Some(id);
            last = Some(id);
        }
        self.knowledge_point(last.expect("路径非空"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lib() -> (tempfile::TempDir, Library) {
        let dir = tempfile::tempdir().unwrap();
        let lib = Library::open(dir.path()).unwrap();
        (dir, lib)
    }

    fn path(p: &[&str]) -> Vec<String> {
        p.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn build_rename_and_reject_duplicates() {
        let (_d, mut lib) = lib();
        let f = lib.create_knowledge_point("数学", None, " 函数 ").unwrap();
        assert_eq!(f.name, "函数");
        assert_eq!(f.uuid.len(), 36);
        let t = lib
            .create_knowledge_point("数学", Some(f.id), "三角函数")
            .unwrap();
        assert!(
            lib.create_knowledge_point("数学", Some(f.id), "三角函数")
                .is_err()
        );
        // 不同层、不同学科可以同名
        assert!(lib.create_knowledge_point("数学", None, "三角函数").is_ok());
        assert!(lib.create_knowledge_point("物理", None, "函数").is_ok());
        // 子知识点必须和上级同学科
        assert!(lib.create_knowledge_point("物理", Some(f.id), "x").is_err());
        assert!(lib.create_knowledge_point("数学", None, "  ").is_err());

        assert_eq!(
            lib.rename_knowledge_point(t.id, "三角").unwrap().name,
            "三角"
        );
        let err = lib.rename_knowledge_point(f.id, "三角函数").unwrap_err();
        assert!(err.to_string().contains("已经有"), "{err}");
    }

    #[test]
    fn ensure_path_reuses_existing() {
        let (_d, mut lib) = lib();
        let a = lib
            .ensure_knowledge_point_path("数学", &path(&["函数", "三角函数", "周期"]))
            .unwrap();
        let b = lib
            .ensure_knowledge_point_path("数学", &path(&["函数", "三角函数", "周期"]))
            .unwrap();
        assert_eq!(a.id, b.id);
        assert_eq!(lib.knowledge_points(Some("数学")).unwrap().len(), 3);
        lib.ensure_knowledge_point_path("数学", &path(&["函数", "指数函数"]))
            .unwrap();
        assert_eq!(lib.knowledge_points(Some("数学")).unwrap().len(), 4);
    }

    #[test]
    fn move_reorders_and_refuses_cycles() {
        let (_d, mut lib) = lib();
        let a = lib.create_knowledge_point("数学", None, "A").unwrap();
        let b = lib.create_knowledge_point("数学", None, "B").unwrap();
        let c = lib.create_knowledge_point("数学", None, "C").unwrap();
        let a1 = lib
            .create_knowledge_point("数学", Some(a.id), "A1")
            .unwrap();

        // C 移到最前
        lib.move_knowledge_point(c.id, None, 0).unwrap();
        let roots: Vec<String> = lib
            .knowledge_points(Some("数学"))
            .unwrap()
            .into_iter()
            .filter(|k| k.parent_id.is_none())
            .map(|k| k.name)
            .collect();
        assert_eq!(roots, ["C", "A", "B"]);

        // B 移到 A 下面
        lib.move_knowledge_point(b.id, Some(a.id), 9).unwrap();
        assert_eq!(lib.knowledge_point(b.id).unwrap().parent_id, Some(a.id));

        // A 不能移到自己或 A1 下面
        assert!(lib.move_knowledge_point(a.id, Some(a.id), 0).is_err());
        assert!(lib.move_knowledge_point(a.id, Some(a1.id), 0).is_err());
    }

    #[test]
    fn delete_removes_subtree_but_keeps_questions() {
        let (_d, mut lib) = lib();
        let leaf = lib
            .ensure_knowledge_point_path("数学", &path(&["函数", "三角函数"]))
            .unwrap();
        let root = leaf.parent_id.unwrap();
        let mut q = crate::library::questions::tests::sample("x");
        q.knowledge_points = vec![leaf.id];
        let q = lib.save_question(q).unwrap();
        assert_eq!(lib.knowledge_point(leaf.id).unwrap().question_count, 1);
        assert_eq!(lib.knowledge_point_usage(root).unwrap(), (1, 1));

        lib.delete_knowledge_point(root).unwrap();
        assert!(lib.knowledge_points(None).unwrap().is_empty());
        let q = lib.get_question(q.id.unwrap()).unwrap();
        assert!(q.knowledge_points.is_empty());
    }
}
