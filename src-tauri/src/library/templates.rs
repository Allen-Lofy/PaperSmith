//! 排版模板（plan.md 5.5）：纸张、字体、字号、编号、卷头、答案放哪。
//!
//! 内置几套写在代码里；改过的内置模板和自己建的模板存在题库的 `templates/<id>.json`，删掉文件就恢复默认。
//! 单份试卷可以在 `overrides` 里再覆盖几项（比如这次用 A3 双栏），不改模板本身。

use std::path::PathBuf;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::{Library, LibraryError, Result};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct PaperTemplate {
    pub id: String,
    pub name: String,
    #[serde(skip_deserializing)]
    pub builtin: bool,
    #[serde(skip_deserializing)]
    pub modified: bool,

    // ---------- 纸张 ----------
    /// A4 / A3 / B5 / 16K / 8K
    pub paper: String,
    pub landscape: bool,
    /// 上、右、下、左，毫米
    pub margins: [f64; 4],
    /// 1 或 2 栏
    pub columns: u8,
    /// 栏间距，毫米
    pub column_sep: f64,
    pub column_rule: bool,

    // ---------- 字体（空 = 用系统默认的宋体 / 黑体） ----------
    pub font_cn: String,
    pub font_cn_heading: String,
    pub font_latin: String,

    // ---------- 字号（磅）和行距 ----------
    pub size_title: f64,
    pub size_section: f64,
    pub size_body: f64,
    pub size_answer: f64,
    /// 行距倍数
    pub line_spread: f64,

    // ---------- 编号 ----------
    /// 题号：{n} 换成数字，如 "{n}." "{n}、" "第{n}题"
    pub question_number: String,
    /// 小问：{n} 数字，{c} 圈数字 ①，如 "({n})" "{c}"
    pub part_number: String,
    /// 选项标签：{l} 换成 A、B…，如 "{l}." "({l})"
    pub option_label: String,
    /// 大题编号：{cn} 换成一、二…，如 "{cn}、" "第{cn}部分"
    pub section_number: String,

    // ---------- 版面元素 ----------
    /// 卷头：标题、考试信息（考试名称、时长、总分）
    pub header: bool,
    /// 考生信息栏：姓名、班级、考号
    pub student_info: bool,
    /// 页码：{p} 当前页，{t} 总页数；空就不要页码
    pub page_number: String,
    /// 大题标题后自动写“本题共…小题，每小题…分，共…分”
    pub section_note: bool,
    /// 题组、完形、七选五的小题接着全卷题号编（英语卷的习惯）；否则小题在题内编 (1)(2)
    pub continuous_subquestions: bool,

    // ---------- 答案 ----------
    /// 教师版答案放哪：inline 每题后面 / end 卷尾
    pub answers: String,
    /// 学生版在解答题后面留答题空白（行数按题型设置）
    pub answer_space: bool,
}

impl Default for PaperTemplate {
    fn default() -> Self {
        PaperTemplate {
            id: String::new(),
            name: String::new(),
            builtin: false,
            modified: false,
            paper: "A4".into(),
            landscape: false,
            margins: [20.0, 20.0, 20.0, 20.0],
            columns: 1,
            column_sep: 10.0,
            column_rule: false,
            font_cn: String::new(),
            font_cn_heading: String::new(),
            font_latin: String::new(),
            size_title: 16.0,
            size_section: 11.0,
            size_body: 10.5,
            size_answer: 10.5,
            line_spread: 1.35,
            question_number: "{n}.".into(),
            part_number: "({n})".into(),
            option_label: "{l}.".into(),
            section_number: "{cn}、".into(),
            header: true,
            student_info: true,
            page_number: "第 {p} 页（共 {t} 页）".into(),
            section_note: true,
            continuous_subquestions: false,
            answers: "inline".into(),
            answer_space: true,
        }
    }
}

fn builtin(id: &str, name: &str, f: impl FnOnce(&mut PaperTemplate)) -> PaperTemplate {
    let mut t = PaperTemplate {
        id: id.into(),
        name: name.into(),
        builtin: true,
        ..Default::default()
    };
    f(&mut t);
    t
}

pub fn builtin_templates() -> Vec<PaperTemplate> {
    vec![
        builtin("standard", "通用试卷", |_| {}),
        builtin("gaokao", "高考样式（A3 双栏）", |t| {
            t.paper = "A3".into();
            t.landscape = true;
            t.columns = 2;
            t.column_sep = 14.0;
            t.column_rule = true;
            t.margins = [18.0, 18.0, 18.0, 18.0];
            t.size_title = 18.0;
            t.answers = "end".into();
        }),
        builtin("handout", "讲义", |t| {
            t.size_body = 11.0;
            t.line_spread = 1.45;
            t.student_info = false;
            t.section_note = false;
            t.answer_space = false;
            t.page_number = "{p}".into();
        }),
        builtin("worksheet", "学案", |t| {
            t.size_body = 12.0;
            t.size_title = 18.0;
            t.line_spread = 1.6;
            t.section_note = false;
        }),
        builtin("english", "英语卷", |t| {
            t.font_latin = "Times New Roman".into();
            t.size_body = 11.0;
            t.size_section = 12.0;
            t.line_spread = 1.3;
            t.section_number = "第{cn}部分".into();
            t.continuous_subquestions = true;
            t.answers = "end".into();
        }),
    ]
}

const PAPERS: &[&str] = &["A4", "A3", "B5", "16K", "8K"];

fn invalid(msg: impl Into<String>) -> LibraryError {
    LibraryError::Invalid(msg.into())
}

/// 检查模板参数是否合理
pub fn check_template(t: &PaperTemplate) -> Result<()> {
    if t.name.trim().is_empty() {
        return Err(invalid("模板要有名称"));
    }
    if !PAPERS.contains(&t.paper.as_str()) {
        return Err(invalid(format!("纸张只能是 {}", PAPERS.join("、"))));
    }
    if !matches!(t.columns, 1 | 2) {
        return Err(invalid("只能是单栏或双栏"));
    }
    if t.margins.iter().any(|m| !(5.0..=60.0).contains(m)) {
        return Err(invalid("页边距应该在 5 到 60 毫米之间"));
    }
    for (name, size) in [
        ("卷标题", t.size_title),
        ("大题标题", t.size_section),
        ("正文", t.size_body),
        ("答案", t.size_answer),
    ] {
        if !(6.0..=40.0).contains(&size) {
            return Err(invalid(format!("{name}字号应该在 6 到 40 磅之间")));
        }
    }
    if !(1.0..=3.0).contains(&t.line_spread) {
        return Err(invalid("行距应该在 1 到 3 倍之间"));
    }
    if !t.question_number.contains("{n}") {
        return Err(invalid("题号格式里要有 {n}"));
    }
    if !(t.part_number.contains("{n}") || t.part_number.contains("{c}")) {
        return Err(invalid("小问编号格式里要有 {n} 或 {c}"));
    }
    if !t.option_label.contains("{l}") {
        return Err(invalid("选项标签格式里要有 {l}"));
    }
    if !t.section_number.contains("{cn}") {
        return Err(invalid("大题编号格式里要有 {cn}"));
    }
    if !matches!(t.answers.as_str(), "inline" | "end") {
        return Err(invalid("答案位置只能是每题后面或卷尾"));
    }
    Ok(())
}

impl Library {
    fn templates_dir(&self) -> PathBuf {
        self.root.join("templates")
    }

    fn read_template_file(&self, id: &str) -> Option<PaperTemplate> {
        let text = std::fs::read_to_string(self.templates_dir().join(format!("{id}.json"))).ok()?;
        match serde_json::from_str::<PaperTemplate>(&text) {
            Ok(mut t) => {
                t.id = id.to_string();
                Some(t)
            }
            Err(e) => {
                eprintln!("模板文件 templates/{id}.json 读不了，先跳过：{e}");
                None
            }
        }
    }

    /// 全部模板：内置的在前（改过的用题库里的设置），自建的按名称排在后面
    pub fn paper_templates(&self) -> Vec<PaperTemplate> {
        let builtins = builtin_templates();
        let mut out: Vec<PaperTemplate> = builtins
            .iter()
            .map(|b| match self.read_template_file(&b.id) {
                Some(mut f) => {
                    f.builtin = true;
                    f.modified = true;
                    f
                }
                None => b.clone(),
            })
            .collect();
        let mut custom: Vec<PaperTemplate> = std::fs::read_dir(self.templates_dir())
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| {
                let name = e.file_name().to_string_lossy().to_string();
                let id = name.strip_suffix(".json")?.to_string();
                if builtins.iter().any(|b| b.id == id) {
                    return None;
                }
                self.read_template_file(&id)
            })
            .collect();
        custom.sort_by(|a, b| a.name.cmp(&b.name));
        out.extend(custom);
        out
    }

    pub fn paper_template(&self, id: &str) -> Result<PaperTemplate> {
        self.paper_templates()
            .into_iter()
            .find(|t| t.id == id)
            .ok_or_else(|| invalid(format!("没有“{id}”这个模板")))
    }

    /// 新建（id 为空）或修改模板
    pub fn save_paper_template(&mut self, mut t: PaperTemplate) -> Result<PaperTemplate> {
        t.name = t.name.trim().to_string();
        check_template(&t)?;
        let existing = self.paper_templates();
        if t.id.is_empty() {
            t.id = format!("tpl-{}", &super::new_uuid()[..8]);
        } else if !existing.iter().any(|x| x.id == t.id) {
            return Err(invalid(format!("没有“{}”这个模板", t.id)));
        }
        if existing.iter().any(|x| x.id != t.id && x.name == t.name) {
            return Err(invalid(format!("已经有叫“{}”的模板了", t.name)));
        }
        let mut value = serde_json::to_value(&t)?;
        if let Some(map) = value.as_object_mut() {
            map.remove("builtin");
            map.remove("modified");
        }
        std::fs::write(
            self.templates_dir().join(format!("{}.json", t.id)),
            serde_json::to_string_pretty(&value)?,
        )?;
        self.paper_template(&t.id)
    }

    /// 自建模板：删掉；内置模板：恢复默认
    pub fn delete_paper_template(&mut self, id: &str) -> Result<()> {
        self.paper_template(id)?;
        let file = self.templates_dir().join(format!("{id}.json"));
        if file.exists() {
            std::fs::remove_file(file)?;
        }
        Ok(())
    }
}

/// 模板加上试卷的覆盖项：overrides 里和模板同名的字段替换掉模板的值（其他字段是卷头信息，不管）
pub fn effective_template(base: &PaperTemplate, overrides: &Value) -> Result<PaperTemplate> {
    let mut value = serde_json::to_value(base)?;
    if let (Some(map), Some(over)) = (value.as_object_mut(), overrides.as_object()) {
        for (k, v) in over {
            if map.contains_key(k) && !matches!(k.as_str(), "id" | "name" | "builtin" | "modified")
            {
                map.insert(k.clone(), v.clone());
            }
        }
    }
    let mut t: PaperTemplate = serde_json::from_value(value)?;
    t.builtin = base.builtin;
    check_template(&t).map_err(|e| invalid(format!("这份试卷改过的版式有问题：{e}")))?;
    Ok(t)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn builtins_are_valid() {
        for t in builtin_templates() {
            check_template(&t).unwrap_or_else(|e| panic!("{}：{e}", t.name));
        }
    }

    #[test]
    fn templates_on_disk() {
        let dir = tempfile::tempdir().unwrap();
        let mut lib = Library::open(dir.path()).unwrap();
        let n = lib.paper_templates().len();

        let mut t = lib.paper_template("standard").unwrap();
        t.size_body = 12.0;
        let t = lib.save_paper_template(t).unwrap();
        assert!(t.modified && t.size_body == 12.0);
        lib.delete_paper_template("standard").unwrap();
        assert_eq!(lib.paper_template("standard").unwrap().size_body, 10.5);

        let mine = PaperTemplate {
            name: "我的模板".into(),
            columns: 2,
            ..Default::default()
        };
        let mine = lib.save_paper_template(mine).unwrap();
        assert!(mine.id.starts_with("tpl-"));
        assert_eq!(lib.paper_templates().len(), n + 1);
        assert!(
            lib.save_paper_template(PaperTemplate {
                name: "通用试卷".into(),
                ..Default::default()
            })
            .is_err()
        );
        assert!(
            lib.save_paper_template(PaperTemplate {
                name: "x".into(),
                columns: 3,
                ..Default::default()
            })
            .is_err()
        );
        lib.delete_paper_template(&mine.id).unwrap();
        assert_eq!(lib.paper_templates().len(), n);
    }

    #[test]
    fn overrides_apply_only_to_template_fields() {
        let base = builtin_templates().remove(0);
        let t = effective_template(
            &base,
            &json!({"columns": 2, "paper": "A3", "exam": "月考", "name": "改名"}),
        )
        .unwrap();
        assert_eq!(
            (t.columns, t.paper.as_str(), t.name.as_str()),
            (2, "A3", "通用试卷")
        );
        assert!(effective_template(&base, &json!({"columns": 5})).is_err());
    }
}
