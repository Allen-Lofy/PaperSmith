//! 题型（plan.md 5.3、5.9）。
//!
//! 基本结构（choice、judge、fill、solution…）由代码实现；题型 = 名称 + 基本结构 + 默认设置。
//! 现在只有内置题型；自定义题型（题库里的 types/*.json）在 M1 加。

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::LibraryError;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct QuestionType {
    pub id: String,
    pub name: String,
    /// 基本结构：choice / judge / fill / solution
    pub base: String,
    pub builtin: bool,
    /// 选择题：是否多选
    #[serde(default)]
    pub multiple: bool,
    /// 选择题：默认选项个数
    #[serde(default)]
    pub option_count: u8,
}

fn builtin(id: &str, name: &str, base: &str, multiple: bool, option_count: u8) -> QuestionType {
    QuestionType {
        id: id.into(),
        name: name.into(),
        base: base.into(),
        builtin: true,
        multiple,
        option_count,
    }
}

pub fn builtin_types() -> Vec<QuestionType> {
    vec![
        builtin("single_choice", "单选题", "choice", false, 4),
        builtin("multi_choice", "多选题", "choice", true, 4),
        builtin("judge", "判断题", "judge", false, 0),
        builtin("fill", "填空题", "fill", false, 0),
        builtin("solution", "解答题", "solution", false, 0),
    ]
}

pub fn find_type(id: &str) -> Option<QuestionType> {
    builtin_types().into_iter().find(|t| t.id == id)
}

fn invalid(msg: impl Into<String>) -> LibraryError {
    LibraryError::Invalid(msg.into())
}

fn str_field<'a>(body: &'a Value, key: &str) -> Result<&'a str, LibraryError> {
    match body.get(key) {
        None | Some(Value::Null) => Ok(""),
        Some(Value::String(s)) => Ok(s),
        Some(_) => Err(invalid(format!("“{key}”应该是文字"))),
    }
}

/// 检查题目内容是否符合题型的基本结构。界面保存和 MCP 写入都走这里（5.9）。
/// 答案可以先空着（录入时常常还没有答案），但写了就要对得上。
pub fn validate_body(qtype: &QuestionType, body: &Value) -> Result<(), LibraryError> {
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

    match qtype.base.as_str() {
        "choice" => validate_choice(qtype, body),
        "judge" => match body.get("answer") {
            None | Some(Value::Null) | Some(Value::Bool(_)) => Ok(()),
            Some(_) => Err(invalid("判断题的答案应该是“对”或“错”")),
        },
        "fill" => validate_fill(body),
        "solution" => validate_parts(body, "题"),
        other => Err(invalid(format!("不认识的基本结构“{other}”"))),
    }
}

fn validate_choice(qtype: &QuestionType, body: &Value) -> Result<(), LibraryError> {
    let options = body
        .get("options")
        .and_then(Value::as_array)
        .ok_or_else(|| invalid("选择题要有选项"))?;
    if options.len() < 2 {
        return Err(invalid("选择题至少要有两个选项"));
    }
    let mut labels = Vec::new();
    for (i, opt) in options.iter().enumerate() {
        let label = opt
            .get("label")
            .and_then(Value::as_str)
            .filter(|l| !l.trim().is_empty())
            .ok_or_else(|| invalid(format!("第 {} 个选项没有标签", i + 1)))?;
        if labels.contains(&label) {
            return Err(invalid(format!("选项标签“{label}”重复了")));
        }
        labels.push(label);
        str_field(opt, "text")?;
    }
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
    if qtype.multiple && answer.len() == 1 {
        return Err(invalid(format!("{}的答案至少要两个", qtype.name)));
    }
    Ok(())
}

/// 题干里 `{{blank:n}}` 的个数要和 blanks 的个数一致。
fn validate_fill(body: &Value) -> Result<(), LibraryError> {
    let stem = str_field(body, "stem")?;
    let count = blank_numbers(stem).len();
    let blanks = match body.get("blanks") {
        None | Some(Value::Null) => 0,
        Some(Value::Array(b)) => {
            for blank in b {
                str_field(blank, "answer")?;
            }
            b.len()
        }
        Some(_) => return Err(invalid("填空题的“blanks”应该是列表")),
    };
    if count == 0 {
        return Err(invalid("填空题的题干里要用 {{blank:1}} 标出空"));
    }
    if blanks != count {
        return Err(invalid(format!(
            "题干里有 {count} 个空，答案有 {blanks} 个"
        )));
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

fn validate_parts(body: &Value, owner: &str) -> Result<(), LibraryError> {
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
                validate_parts(part, &name)?;
            }
            Ok(())
        }
        Some(_) => Err(invalid("小问“parts”应该是列表")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn t(id: &str) -> QuestionType {
        find_type(id).unwrap()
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
    }

    #[test]
    fn kind_must_match_type() {
        let err = validate_body(&t("fill"), &choice(json!(["A"]))).unwrap_err();
        assert!(err.to_string().contains("fill"));
    }

    #[test]
    fn fill_blanks_match_stem() {
        let ok = json!({"kind": "fill", "stem": "$1+1=${{blank:1}}，$2+2=${{blank:2}}",
                        "blanks": [{"answer": "2"}, {"answer": "4"}]});
        assert!(validate_body(&t("fill"), &ok).is_ok());
        let bad = json!({"kind": "fill", "stem": "{{blank:1}}", "blanks": []});
        assert!(validate_body(&t("fill"), &bad).is_err());
        assert_eq!(
            blank_numbers("a{{blank:1}}b{{blank: 2 }}c{{blank:"),
            vec![1, 2]
        );
    }

    #[test]
    fn nested_parts() {
        let body = json!({"kind": "solution", "stem": "已知…",
            "parts": [{"stem": "(1)", "parts": [{"stem": "①"}]}, {"stem": "(2)"}]});
        assert!(validate_body(&t("solution"), &body).is_ok());
        let bad = json!({"kind": "solution", "parts": [{"stem": 3}]});
        assert!(validate_body(&t("solution"), &bad).is_err());
    }
}
