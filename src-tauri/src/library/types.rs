//! 题型（plan.md 5.3、5.9）。
//!
//! 基本结构（base）由代码实现：choice、judge、fill、solution、group、cloze、shared_choice、essay。
//! 题型 = 名称 + 基本结构 + 一组默认设置。内置题型写在代码里；老师改过的内置题型、自己建的题型
//! 存在题库的 `types/<id>.json`，删掉文件就恢复默认。

use std::path::PathBuf;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::{Library, LibraryError, Result};

/// 基本结构和它们的中文名
pub const BASES: &[(&str, &str)] = &[
    ("choice", "选择"),
    ("judge", "判断"),
    ("fill", "填空"),
    ("solution", "解答"),
    ("group", "题组"),
    ("cloze", "完形填空"),
    ("shared_choice", "共用选项"),
    ("essay", "作文"),
];

/// 题组里的小题可以用的结构
const GROUP_CHILD_BASES: &[&str] = &["choice", "judge", "fill", "solution", "essay"];

/// 选项标签样式
pub const LABEL_STYLES: &[&str] = &["upper", "lower", "circled", "tiangan", "custom"];

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct Scoring {
    /// 满分；0 表示组卷时再定
    pub full: f64,
    /// 多选的部分得分：none（全对才给分）/ per_correct（按选对的个数）/ fixed（选对一部分给固定分）
    pub partial: String,
    /// partial = fixed 时给几分；per_correct 时每选对一个给几分（0 表示满分平均分）
    pub partial_score: f64,
    /// 填空题每空几分；0 表示平均分
    pub per_blank: f64,
}

impl Default for Scoring {
    fn default() -> Self {
        Scoring {
            full: 0.0,
            partial: "none".into(),
            partial_score: 0.0,
            per_blank: 0.0,
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct TypeLayout {
    /// 选项排几列：0 自动，1 / 2 / 4
    pub option_columns: u8,
    /// 学生版答题区留几行，0 不留
    pub answer_lines: u8,
    /// 大题标题里的名称，如“多项选择题”；空就用题型名
    pub section_title: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct QuestionType {
    pub id: String,
    pub name: String,
    pub base: String,
    /// 内置题型（不能删，只能恢复默认）
    #[serde(skip_deserializing)]
    pub builtin: bool,
    /// 内置题型被改过
    #[serde(skip_deserializing)]
    pub modified: bool,

    // 选择类（choice、cloze、shared_choice）
    pub multiple: bool,
    /// 多选时答案至少几个（多选题 2，不定项 1）
    pub min_answers: u8,
    pub option_count: u8,
    pub label_style: String,
    /// label_style = custom 时，用空格或逗号分开的标签
    pub custom_labels: String,
    /// AB 卷时可以打乱选项
    pub shuffle: bool,
    /// 组合选择：题干带命题列表 ①②③…
    pub statements: bool,

    pub scoring: Scoring,
    pub layout: TypeLayout,
}

impl Default for QuestionType {
    fn default() -> Self {
        QuestionType {
            id: String::new(),
            name: String::new(),
            base: "choice".into(),
            builtin: false,
            modified: false,
            multiple: false,
            min_answers: 1,
            option_count: 4,
            label_style: "upper".into(),
            custom_labels: String::new(),
            shuffle: true,
            statements: false,
            scoring: Scoring::default(),
            layout: TypeLayout::default(),
        }
    }
}

fn t(id: &str, name: &str, base: &str) -> QuestionType {
    QuestionType {
        id: id.into(),
        name: name.into(),
        base: base.into(),
        builtin: true,
        ..Default::default()
    }
}

pub fn builtin_types() -> Vec<QuestionType> {
    let mut multi = t("multi_choice", "多选题", "choice");
    multi.multiple = true;
    multi.min_answers = 2;
    multi.scoring = Scoring {
        full: 6.0,
        partial: "per_correct".into(),
        ..Default::default()
    };
    let mut indefinite = t("indefinite_choice", "不定项选择题", "choice");
    indefinite.multiple = true;
    indefinite.scoring.partial = "per_correct".into();
    let mut combo = t("combo_choice", "组合选择题", "choice");
    combo.statements = true;
    combo.shuffle = false;
    let mut judge = t("judge", "判断题", "judge");
    judge.option_count = 0;
    let mut cloze = t("cloze", "完形填空", "cloze");
    cloze.layout.option_columns = 4;
    let mut seven = t("seven_five", "七选五", "shared_choice");
    seven.option_count = 7;
    seven.shuffle = false;
    let mut essay = t("essay", "作文", "essay");
    essay.layout.answer_lines = 15;
    let mut solution = t("solution", "解答题", "solution");
    solution.layout.answer_lines = 8;
    vec![
        t("single_choice", "单选题", "choice"),
        multi,
        indefinite,
        combo,
        judge,
        t("fill", "填空题", "fill"),
        solution,
        t("group", "题组", "group"),
        t("reading", "阅读理解", "group"),
        cloze,
        seven,
        t("grammar_fill", "语法填空", "fill"),
        essay,
    ]
}

/// 某个基本结构的默认题型（题组里的小题用）
fn default_for_base(base: &str, multiple: bool) -> QuestionType {
    let mut q = t(base, base, base);
    q.multiple = multiple;
    q.name = BASES
        .iter()
        .find(|b| b.0 == base)
        .map_or(base, |b| b.1)
        .to_string();
    q
}

/// 按样式生成 n 个选项标签
pub fn option_labels(style: &str, custom: &str, n: usize) -> Vec<String> {
    let pick = |set: &[&str]| {
        (0..n)
            .map(|i| {
                set.get(i)
                    .map_or_else(|| (i + 1).to_string(), |s| s.to_string())
            })
            .collect()
    };
    match style {
        "lower" => pick(&["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"]),
        "circled" => pick(&["①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩"]),
        "tiangan" => pick(&["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"]),
        "custom" => {
            let parts: Vec<&str> = custom
                .split([' ', ',', '，', '、'])
                .filter(|s| !s.is_empty())
                .collect();
            pick(&parts)
        }
        _ => pick(&["A", "B", "C", "D", "E", "F", "G", "H", "I", "J"]),
    }
}

fn invalid(msg: impl Into<String>) -> LibraryError {
    LibraryError::Invalid(msg.into())
}

// ---------- 题库里的题型文件 ----------

impl Library {
    fn types_dir(&self) -> PathBuf {
        self.root.join("types")
    }

    fn read_type_file(&self, id: &str) -> Option<QuestionType> {
        let text = std::fs::read_to_string(self.types_dir().join(format!("{id}.json"))).ok()?;
        match serde_json::from_str::<QuestionType>(&text) {
            Ok(mut t) => {
                t.id = id.to_string();
                Some(t)
            }
            Err(e) => {
                eprintln!("题型文件 types/{id}.json 读不了，先跳过：{e}");
                None
            }
        }
    }

    /// 全部题型：内置的在前（改过的用题库里的设置），自建的按名称排在后面。
    pub fn question_types(&self) -> Vec<QuestionType> {
        let builtins = builtin_types();
        let mut out: Vec<QuestionType> = builtins
            .iter()
            .map(|b| match self.read_type_file(&b.id) {
                Some(mut f) => {
                    f.base = b.base.clone();
                    f.builtin = true;
                    f.modified = true;
                    f
                }
                None => b.clone(),
            })
            .collect();
        let mut custom: Vec<QuestionType> = std::fs::read_dir(self.types_dir())
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| {
                let name = e.file_name().to_string_lossy().to_string();
                let id = name.strip_suffix(".json")?.to_string();
                if builtins.iter().any(|b| b.id == id) {
                    return None;
                }
                self.read_type_file(&id)
            })
            .filter(|t| BASES.iter().any(|b| b.0 == t.base))
            .collect();
        custom.sort_by(|a, b| a.name.cmp(&b.name));
        out.extend(custom);
        out
    }

    pub fn question_type(&self, id: &str) -> Result<QuestionType> {
        self.question_types()
            .into_iter()
            .find(|t| t.id == id)
            .ok_or_else(|| invalid(format!("没有“{id}”这个题型")))
    }

    /// 新建（id 为空）或修改题型。内置题型的基本结构不能改。
    pub fn save_question_type(&mut self, mut t: QuestionType) -> Result<QuestionType> {
        t.name = t.name.trim().to_string();
        if t.name.is_empty() {
            return Err(invalid("题型要有名称"));
        }
        if !BASES.iter().any(|b| b.0 == t.base) {
            return Err(invalid(format!("不认识的基本结构“{}”", t.base)));
        }
        if !LABEL_STYLES.contains(&t.label_style.as_str()) {
            return Err(invalid(format!("不认识的标签样式“{}”", t.label_style)));
        }
        if matches!(t.base.as_str(), "choice" | "cloze" | "shared_choice")
            && !(2..=10).contains(&t.option_count)
        {
            return Err(invalid("选项个数应该在 2 到 10 之间"));
        }
        if t.label_style == "custom"
            && t.custom_labels
                .split([' ', ',', '，', '、'])
                .all(str::is_empty)
        {
            return Err(invalid("自定义标签要填几个，用空格分开"));
        }
        if t.multiple {
            t.min_answers = t.min_answers.max(1);
        } else {
            t.min_answers = 1;
        }
        if !matches!(t.layout.option_columns, 0 | 1 | 2 | 4) {
            return Err(invalid("选项列数只能是自动、1、2、4"));
        }
        if !matches!(t.scoring.partial.as_str(), "none" | "per_correct" | "fixed") {
            return Err(invalid("不认识的部分得分规则"));
        }

        let existing = self.question_types();
        if t.id.is_empty() {
            t.id = format!("t-{}", &super::new_uuid()[..8]);
            t.builtin = false;
        } else {
            let old = existing
                .iter()
                .find(|x| x.id == t.id)
                .ok_or_else(|| invalid(format!("没有“{}”这个题型", t.id)))?;
            if old.builtin && old.base != t.base {
                return Err(invalid("内置题型不能换基本结构，可以复制一个再改"));
            }
            t.builtin = old.builtin;
        }
        if existing.iter().any(|x| x.id != t.id && x.name == t.name) {
            return Err(invalid(format!("已经有叫“{}”的题型了", t.name)));
        }
        // builtin、modified 由程序推算，不写进文件
        let mut value = serde_json::to_value(&t)?;
        if let Some(map) = value.as_object_mut() {
            map.remove("builtin");
            map.remove("modified");
        }
        let json = serde_json::to_string_pretty(&value)?;
        std::fs::write(self.types_dir().join(format!("{}.json", t.id)), json)?;
        self.question_type(&t.id)
    }

    /// 用这个题型的题有几道
    pub fn question_type_usage(&self, id: &str) -> Result<i64> {
        Ok(self.conn.query_row(
            "SELECT COUNT(*) FROM questions WHERE type_id = ?1",
            [id],
            |r| r.get(0),
        )?)
    }

    /// 自建题型：没有题在用时才能删。内置题型：恢复默认设置。
    pub fn delete_question_type(&mut self, id: &str) -> Result<()> {
        let t = self.question_type(id)?;
        if !t.builtin {
            let n = self.question_type_usage(id)?;
            if n > 0 {
                return Err(invalid(format!(
                    "有 {n} 道题是“{}”，先把它们改成别的题型再删",
                    t.name
                )));
            }
        }
        let file = self.types_dir().join(format!("{id}.json"));
        if file.exists() {
            std::fs::remove_file(file)?;
        }
        Ok(())
    }
}

// ---------- 题目内容校验 ----------

fn str_field<'a>(body: &'a Value, key: &str) -> Result<&'a str> {
    match body.get(key) {
        None | Some(Value::Null) => Ok(""),
        Some(Value::String(s)) => Ok(s),
        Some(_) => Err(invalid(format!("“{key}”应该是文字"))),
    }
}

fn string_list<'a>(body: &'a Value, key: &str, what: &str) -> Result<Vec<&'a str>> {
    match body.get(key) {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Array(items)) => items
            .iter()
            .map(|v| {
                v.as_str()
                    .ok_or_else(|| invalid(format!("{what}应该是文字")))
            })
            .collect(),
        Some(_) => Err(invalid(format!("{what}应该是列表"))),
    }
}

/// 检查一组选项：至少两个、标签不空不重复。返回标签。
fn check_options<'a>(options: Option<&'a Value>, owner: &str) -> Result<Vec<&'a str>> {
    let options = options
        .and_then(Value::as_array)
        .ok_or_else(|| invalid(format!("{owner}要有选项")))?;
    if options.len() < 2 {
        return Err(invalid(format!("{owner}至少要有两个选项")));
    }
    let mut labels = Vec::new();
    for (i, opt) in options.iter().enumerate() {
        let label = opt
            .get("label")
            .and_then(Value::as_str)
            .filter(|l| !l.trim().is_empty())
            .ok_or_else(|| invalid(format!("{owner}第 {} 个选项没有标签", i + 1)))?;
        if labels.contains(&label) {
            return Err(invalid(format!("{owner}的选项标签“{label}”重复了")));
        }
        labels.push(label);
        str_field(opt, "text")?;
        str_field(opt, "figure")?;
    }
    Ok(labels)
}

/// 检查题目内容是否符合题型的基本结构。界面保存和 MCP 写入都走这里（5.9）。
/// 答案可以先空着（录入时常常还没有答案），但写了就要对得上。
pub fn validate_body(qtype: &QuestionType, body: &Value) -> Result<()> {
    if !body.is_object() {
        return Err(invalid("题目内容应该是一个对象"));
    }
    let kind = body.get("kind").and_then(Value::as_str).unwrap_or("");
    if kind != qtype.base {
        return Err(invalid(format!(
            "题型“{}”的内容应该是 {} 结构，现在是“{}”",
            qtype.name, qtype.base, kind
        )));
    }
    str_field(body, "stem")?;
    str_field(body, "solution")?;
    validate_figures(body)?;

    match qtype.base.as_str() {
        "choice" => validate_choice(qtype, body),
        "judge" => match body.get("answer") {
            None | Some(Value::Null) | Some(Value::Bool(_)) => Ok(()),
            Some(_) => Err(invalid("判断题的答案应该是“对”或“错”")),
        },
        "fill" => validate_fill(body),
        "solution" => validate_solution(body),
        "group" => validate_group(body),
        "cloze" => validate_cloze(body),
        "shared_choice" => validate_shared_choice(body),
        "essay" => validate_essay(body),
        other => Err(invalid(format!("不认识的基本结构“{other}”"))),
    }
}

fn validate_choice(qtype: &QuestionType, body: &Value) -> Result<()> {
    string_list(body, "statements", "命题")?;
    let labels = check_options(body.get("options"), "选择题")?;
    let answer = match body.get("answer") {
        None | Some(Value::Null) => return Ok(()),
        Some(Value::Array(a)) => a,
        Some(_) => return Err(invalid("选择题的答案应该是选项标签的列表")),
    };
    for a in answer {
        let a = a
            .as_str()
            .ok_or_else(|| invalid("选择题的答案应该是选项标签"))?;
        if !labels.contains(&a) {
            return Err(invalid(format!("答案“{a}”不是已有的选项")));
        }
    }
    if !qtype.multiple && answer.len() > 1 {
        return Err(invalid(format!("{}只能有一个答案", qtype.name)));
    }
    if qtype.multiple && !answer.is_empty() && answer.len() < qtype.min_answers as usize {
        return Err(invalid(format!(
            "{}的答案至少要 {} 个",
            qtype.name, qtype.min_answers
        )));
    }
    Ok(())
}

/// 配图的摆法（plan.md 5.6）
pub const FIGURE_LAYOUTS: &[&str] = &["below", "row", "right"];

/// 配图：figures 是列表，每张图有 asset（配图文件名）、width（占栏宽的比例）、可选的图注
fn validate_figures(body: &Value) -> Result<()> {
    match body.get("figure_layout") {
        None | Some(Value::Null) => {}
        Some(Value::String(l)) if FIGURE_LAYOUTS.contains(&l.as_str()) => {}
        Some(_) => {
            return Err(invalid(
                "配图摆法只能是题干下方（below）、并排（row）、右侧（right）",
            ));
        }
    }
    match body.get("figure_columns") {
        None | Some(Value::Null) => {}
        Some(Value::Object(map)) => {
            for (at, n) in map {
                if at.parse::<u32>().is_err() || !n.as_u64().is_some_and(|n| (1..=6).contains(&n)) {
                    return Err(invalid("每行几张图应该是 1 到 6"));
                }
            }
        }
        Some(_) => return Err(invalid("“figure_columns”应该是对象")),
    }
    let figures = match body.get("figures") {
        None | Some(Value::Null) => return Ok(()),
        Some(Value::Array(f)) => f,
        Some(_) => return Err(invalid("配图“figures”应该是列表")),
    };
    for (i, f) in figures.iter().enumerate() {
        let n = i + 1;
        if f.get("asset")
            .and_then(Value::as_str)
            .is_none_or(str::is_empty)
        {
            return Err(invalid(format!("第 {n} 张图没有指定图片")));
        }
        match f.get("width") {
            None | Some(Value::Null) => {}
            Some(w) => {
                let w = w
                    .as_f64()
                    .ok_or_else(|| invalid(format!("第 {n} 张图的宽度应该是数字")))?;
                if !(0.05..=1.0).contains(&w) {
                    return Err(invalid(format!("第 {n} 张图的宽度应该在 5% 到 100% 之间")));
                }
            }
        }
        str_field(f, "caption")?;
        match f.get("at") {
            None | Some(Value::Null) => {}
            Some(v) if v.as_u64().is_some() => {}
            Some(_) => {
                return Err(invalid(format!(
                    "第 {n} 张图的位置应该是段落序号（0、1、2…）"
                )));
            }
        }
        match f.get("wrap").and_then(Value::as_str) {
            None | Some("none" | "left" | "right")
                if f.get("wrap").is_none_or(Value::is_string) => {}
            _ => {
                return Err(invalid(format!(
                    "第 {n} 张图的环绕方式只能是 none、left、right"
                )));
            }
        }
        match f.get("align").and_then(Value::as_str) {
            None | Some("left" | "center" | "right")
                if f.get("align").is_none_or(Value::is_string) => {}
            _ => {
                return Err(invalid(format!(
                    "第 {n} 张图的对齐只能是 left、center、right"
                )));
            }
        }
    }
    Ok(())
}

/// 题干里的空的编号，按出现顺序。
pub fn blank_numbers(stem: &str) -> Vec<u32> {
    let mut out = Vec::new();
    let mut rest = stem;
    while let Some(start) = rest.find("{{blank:") {
        let after = &rest[start + 8..];
        match after.find("}}") {
            Some(end) => {
                if let Ok(n) = after[..end].trim().parse() {
                    out.push(n);
                }
                rest = &after[end + 2..];
            }
            None => break,
        }
    }
    out
}

fn blanks_in(body: &Value, what: &str) -> Result<usize> {
    let n = blank_numbers(str_field(body, "stem")?).len();
    if n == 0 {
        return Err(invalid(format!(
            "{what}的题干里要用 {{{{blank:1}}}} 标出空"
        )));
    }
    Ok(n)
}

/// 题干里 `{{blank:n}}` 的个数要和 blanks 的个数一致。
fn validate_fill(body: &Value) -> Result<()> {
    let count = blanks_in(body, "填空题")?;
    let blanks = match body.get("blanks") {
        None | Some(Value::Null) => 0,
        Some(Value::Array(b)) => {
            for blank in b {
                str_field(blank, "answer")?;
                str_field(blank, "hint")?;
            }
            b.len()
        }
        Some(_) => return Err(invalid("填空题的“blanks”应该是列表")),
    };
    if blanks != count {
        return Err(invalid(format!(
            "题干里有 {count} 个空，答案有 {blanks} 个"
        )));
    }
    Ok(())
}

fn validate_solution(body: &Value) -> Result<()> {
    let conditions = string_list(body, "conditions", "条件")?;
    let answers = string_list(body, "condition_answers", "按条件给的答案")?;
    if !answers.is_empty() && answers.len() != conditions.len() {
        return Err(invalid(format!(
            "有 {} 个可选条件，按条件给的答案有 {} 个",
            conditions.len(),
            answers.len()
        )));
    }
    validate_parts(body, "题")
}

fn validate_parts(body: &Value, owner: &str) -> Result<()> {
    str_field(body, "answer")?;
    match body.get("parts") {
        None | Some(Value::Null) => Ok(()),
        Some(Value::Array(parts)) => {
            for (i, part) in parts.iter().enumerate() {
                let name = format!("第 ({}) 问", i + 1);
                if !part.is_object() {
                    return Err(invalid(format!("{owner}的{name}格式不对")));
                }
                str_field(part, "stem")?;
                str_field(part, "solution")?;
                validate_figures(part).map_err(|e| invalid(format!("{name}：{e}")))?;
                validate_parts(part, &name)?;
            }
            Ok(())
        }
        Some(_) => Err(invalid("小问“parts”应该是列表")),
    }
}

fn validate_group(body: &Value) -> Result<()> {
    str_field(body, "audio")?;
    let children = match body.get("children") {
        None | Some(Value::Null) => return Ok(()),
        Some(Value::Array(c)) => c,
        Some(_) => return Err(invalid("题组的小题应该是列表")),
    };
    for (i, child) in children.iter().enumerate() {
        let kind = child.get("kind").and_then(Value::as_str).unwrap_or("");
        if !GROUP_CHILD_BASES.contains(&kind) {
            return Err(invalid(format!(
                "题组的第 {} 小题结构不对（“{kind}”）",
                i + 1
            )));
        }
        let multiple = child
            .get("multiple")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        validate_body(&default_for_base(kind, multiple), child)
            .map_err(|e| invalid(format!("题组的第 {} 小题：{e}", i + 1)))?;
    }
    Ok(())
}

/// 完形填空：短文里每个空是一道小选择题（items）
fn validate_cloze(body: &Value) -> Result<()> {
    let count = blanks_in(body, "完形填空")?;
    let items = body
        .get("items")
        .and_then(Value::as_array)
        .ok_or_else(|| invalid("完形填空要有每个空的选项（items）"))?;
    if items.len() != count {
        return Err(invalid(format!(
            "短文里有 {count} 个空，小题有 {} 道",
            items.len()
        )));
    }
    for (i, item) in items.iter().enumerate() {
        let owner = format!("第 {} 空", i + 1);
        let labels = check_options(item.get("options"), &owner)?;
        match item.get("answer") {
            None | Some(Value::Null) => {}
            Some(Value::String(a)) if labels.contains(&a.as_str()) => {}
            Some(_) => return Err(invalid(format!("{owner}的答案不是已有的选项"))),
        }
    }
    Ok(())
}

/// 七选五：若干空共用一组选项，每空的答案指向一个选项，不能重复
fn validate_shared_choice(body: &Value) -> Result<()> {
    let count = blanks_in(body, "这道题")?;
    let labels = check_options(body.get("options"), "共用选项")?;
    if labels.len() < count {
        return Err(invalid(format!(
            "有 {count} 个空，选项只有 {} 个",
            labels.len()
        )));
    }
    let answers = match body.get("answers") {
        None | Some(Value::Null) => return Ok(()),
        Some(Value::Array(a)) => a,
        Some(_) => return Err(invalid("答案应该是列表，每空一个")),
    };
    if answers.len() != count {
        return Err(invalid(format!(
            "有 {count} 个空，答案有 {} 个",
            answers.len()
        )));
    }
    let mut used = Vec::new();
    for (i, a) in answers.iter().enumerate() {
        match a {
            Value::Null => {}
            Value::String(a) if labels.contains(&a.as_str()) => {
                if used.contains(&a.as_str()) {
                    return Err(invalid(format!("选项“{a}”用了两次")));
                }
                used.push(a.as_str());
            }
            _ => return Err(invalid(format!("第 {} 空的答案不是已有的选项", i + 1))),
        }
    }
    Ok(())
}

fn validate_essay(body: &Value) -> Result<()> {
    str_field(body, "sample")?;
    if let Some(area) = body.get("answer_area").filter(|v| !v.is_null()) {
        let kind = area.get("kind").and_then(Value::as_str).unwrap_or("");
        if !matches!(kind, "lines" | "grid") {
            return Err(invalid("答题区只能是横线（lines）或方格（grid）"));
        }
        let n = area.get("count").and_then(Value::as_u64).unwrap_or(0);
        if n > 3000 {
            return Err(invalid("答题区太大了"));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn t(id: &str) -> QuestionType {
        builtin_types().into_iter().find(|t| t.id == id).unwrap()
    }

    fn choice(answer: Value) -> Value {
        json!({
            "kind": "choice",
            "stem": "下列正确的是（　　）",
            "options": [
                {"label": "A", "text": "1"}, {"label": "B", "text": "2"},
                {"label": "C", "text": "3"}, {"label": "D", "text": "4"}
            ],
            "answer": answer
        })
    }

    #[test]
    fn choice_answers() {
        assert!(validate_body(&t("single_choice"), &choice(json!(["A"]))).is_ok());
        assert!(validate_body(&t("single_choice"), &choice(json!([]))).is_ok());
        assert!(validate_body(&t("single_choice"), &choice(json!(["A", "B"]))).is_err());
        assert!(validate_body(&t("single_choice"), &choice(json!(["E"]))).is_err());
        assert!(validate_body(&t("multi_choice"), &choice(json!(["A", "C"]))).is_ok());
        assert!(validate_body(&t("multi_choice"), &choice(json!(["A"]))).is_err());
        // 不定项：一个也行
        assert!(validate_body(&t("indefinite_choice"), &choice(json!(["A"]))).is_ok());
    }

    #[test]
    fn combo_choice_statements() {
        let mut body = choice(json!(["A"]));
        body["statements"] = json!(["命题一", "命题二"]);
        assert!(validate_body(&t("combo_choice"), &body).is_ok());
        body["statements"] = json!([1]);
        assert!(validate_body(&t("combo_choice"), &body).is_err());
    }

    #[test]
    fn kind_must_match_type() {
        let err = validate_body(&t("fill"), &choice(json!(["A"]))).unwrap_err();
        assert!(err.to_string().contains("fill"));
    }

    #[test]
    fn fill_blanks_match_stem() {
        let ok = json!({"kind": "fill", "stem": "$1+1=${{blank:1}}，$2+2=${{blank:2}}",
                        "blanks": [{"answer": "2"}, {"answer": "4", "hint": "four"}]});
        assert!(validate_body(&t("fill"), &ok).is_ok());
        let bad = json!({"kind": "fill", "stem": "{{blank:1}}", "blanks": []});
        assert!(validate_body(&t("fill"), &bad).is_err());
        assert_eq!(
            blank_numbers("a{{blank:1}}b{{blank: 2 }}c{{blank:"),
            vec![1, 2]
        );
    }

    #[test]
    fn nested_parts_and_conditions() {
        let body = json!({"kind": "solution", "stem": "已知…",
            "parts": [{"stem": "(1)", "parts": [{"stem": "①"}]}, {"stem": "(2)"}]});
        assert!(validate_body(&t("solution"), &body).is_ok());
        let bad = json!({"kind": "solution", "parts": [{"stem": 3}]});
        assert!(validate_body(&t("solution"), &bad).is_err());
        let cond =
            json!({"kind": "solution", "conditions": ["①", "②"], "condition_answers": ["x"]});
        assert!(validate_body(&t("solution"), &cond).is_err());
    }

    #[test]
    fn group_children_are_checked() {
        let body = json!({"kind": "group", "stem": "阅读下面的材料",
            "children": [choice(json!(["B"])), {"kind": "judge", "stem": "对吗", "answer": true}]});
        assert!(validate_body(&t("reading"), &body).is_ok());
        let bad = json!({"kind": "group", "children": [choice(json!(["Z"]))]});
        let err = validate_body(&t("group"), &bad).unwrap_err().to_string();
        assert!(err.contains("第 1 小题"), "{err}");
        let nested = json!({"kind": "group", "children": [{"kind": "group"}]});
        assert!(validate_body(&t("group"), &nested).is_err());
    }

    #[test]
    fn cloze_and_seven_five() {
        let opts = json!([{"label": "A", "text": "a"}, {"label": "B", "text": "b"}]);
        let cloze = json!({"kind": "cloze", "stem": "I {{blank:1}} a {{blank:2}}.",
            "items": [{"options": opts, "answer": "A"}, {"options": opts, "answer": null}]});
        assert!(validate_body(&t("cloze"), &cloze).is_ok());
        let short = json!({"kind": "cloze", "stem": "{{blank:1}}{{blank:2}}", "items": [{"options": opts}]});
        assert!(validate_body(&t("cloze"), &short).is_err());

        let seven = json!({"kind": "shared_choice", "stem": "{{blank:1}} {{blank:2}}",
            "options": [{"label": "A", "text": "x"}, {"label": "B", "text": "y"}, {"label": "C", "text": "z"}],
            "answers": ["C", "A"]});
        assert!(validate_body(&t("seven_five"), &seven).is_ok());
        let mut dup = seven.clone();
        dup["answers"] = json!(["A", "A"]);
        assert!(validate_body(&t("seven_five"), &dup).is_err());
    }

    #[test]
    fn figures_are_checked() {
        let mut body = choice(json!(["A"]));
        body["figures"] = json!([{"asset": "a.png", "width": 0.5, "caption": "图 1"}]);
        body["figure_layout"] = json!("row");
        assert!(validate_body(&t("single_choice"), &body).is_ok());
        body["figure_layout"] = json!("left");
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figure_layout"] = json!("below");
        body["figures"] = json!([{"asset": "a.png", "width": 2}]);
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figures"] = json!([{"width": 0.5}]);
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figures"] =
            json!([{"asset": "a.png", "width": 0.3, "at": 0, "wrap": "right", "align": "center"}]);
        assert!(validate_body(&t("single_choice"), &body).is_ok());
        body["figures"] = json!([{"asset": "a.png", "wrap": "float"}]);
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figures"] = json!([{"asset": "a.png", "at": -1}]);
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figures"] = json!([{"asset": "a.png", "align": 3}]);
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figures"] = json!([{"asset": "a.png"}, {"asset": "b.png"}]);
        body["figure_columns"] = json!({"1": 2});
        assert!(validate_body(&t("single_choice"), &body).is_ok());
        body["figure_columns"] = json!({"1": 9});
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figure_columns"] = json!({"x": 2});
        assert!(validate_body(&t("single_choice"), &body).is_err());
        body["figure_columns"] = json!(null);
        let part =
            json!({"kind": "solution", "parts": [{"stem": "x", "figures": [{"asset": ""}]}]});
        let err = validate_body(&t("solution"), &part)
            .unwrap_err()
            .to_string();
        assert!(err.contains("第 (1) 问"), "{err}");
    }

    #[test]
    fn essay_area() {
        let ok = json!({"kind": "essay", "stem": "以“光”为题", "answer_area": {"kind": "grid", "count": 800}});
        assert!(validate_body(&t("essay"), &ok).is_ok());
        let bad = json!({"kind": "essay", "answer_area": {"kind": "box"}});
        assert!(validate_body(&t("essay"), &bad).is_err());
    }

    #[test]
    fn labels_by_style() {
        assert_eq!(option_labels("upper", "", 3), ["A", "B", "C"]);
        assert_eq!(option_labels("circled", "", 2), ["①", "②"]);
        assert_eq!(option_labels("tiangan", "", 4), ["甲", "乙", "丙", "丁"]);
        assert_eq!(option_labels("custom", "p, q 、r", 4), ["p", "q", "r", "4"]);
    }

    #[test]
    fn custom_types_on_disk() {
        let dir = tempfile::tempdir().unwrap();
        let mut lib = Library::open(dir.path()).unwrap();
        let n = lib.question_types().len();

        // 新建：双选题
        let mut double = QuestionType {
            name: "双选题".into(),
            multiple: true,
            min_answers: 2,
            ..Default::default()
        };
        double.label_style = "tiangan".into();
        let double = lib.save_question_type(double).unwrap();
        assert!(double.id.starts_with("t-") && !double.builtin);
        assert!(
            dir.path()
                .join(format!("types/{}.json", double.id))
                .is_file()
        );
        assert_eq!(lib.question_types().len(), n + 1);

        // 重名、坏设置
        let dup = QuestionType {
            name: "单选题".into(),
            ..Default::default()
        };
        assert!(lib.save_question_type(dup).is_err());
        let bad = QuestionType {
            name: "x".into(),
            option_count: 1,
            ..Default::default()
        };
        assert!(lib.save_question_type(bad).is_err());

        // 改内置题型，再恢复默认
        let mut single = lib.question_type("single_choice").unwrap();
        single.option_count = 5;
        let single = lib.save_question_type(single).unwrap();
        assert!(single.builtin && single.modified);
        assert_eq!(single.option_count, 5);
        let mut wrong = single.clone();
        wrong.base = "fill".into();
        assert!(lib.save_question_type(wrong).is_err());
        lib.delete_question_type("single_choice").unwrap();
        let single = lib.question_type("single_choice").unwrap();
        assert!(!single.modified);
        assert_eq!(single.option_count, 4);

        // 有题在用就不能删
        let mut q = crate::library::questions::tests::sample("x");
        q.type_id = double.id.clone();
        q.body["answer"] = json!(["A", "B"]);
        lib.save_question(q).unwrap();
        let err = lib
            .delete_question_type(&double.id)
            .unwrap_err()
            .to_string();
        assert!(err.contains("1 道题"), "{err}");

        // 坏文件跳过，不影响其他题型
        std::fs::write(dir.path().join("types/broken.json"), "{not json").unwrap();
        assert_eq!(lib.question_types().len(), n + 1);
    }
}
