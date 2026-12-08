//! 全文搜索用的文字处理。
//!
//! SQLite FTS5 的 unicode61 分词不会切中文：一整串汉字会被当成一个词，搜“函数”就找不到“已知函数”。
//! 所以入库和搜索时都在每个汉字两边加空格，一个字一个词，再用短语查询（"函 数"）找连续的字。

use serde_json::Value;

/// 公式里去掉命令名时保留的函数名，搜 sin、log 还能找到。
const KEPT_COMMANDS: &[&str] = &[
    "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
    "log", "ln", "lg", "lim", "max", "min", "exp", "det", "gcd",
];

/// 从题目 body 里抽出所有文字（题干、选项、答案、解析、小问…），去掉公式命令，按字分开。
pub fn search_text(body: &Value) -> String {
    let mut raw = String::new();
    collect_strings(body, &mut raw);
    tokenize(&strip_latex(&raw))
}

fn collect_strings(value: &Value, out: &mut String) {
    match value {
        Value::String(s) => {
            out.push_str(s);
            out.push(' ');
        }
        Value::Array(items) => items.iter().for_each(|v| collect_strings(v, out)),
        Value::Object(map) => {
            for (key, v) in map {
                // 结构字段不是题目文字
                if matches!(key.as_str(), "kind" | "label" | "partial" | "layout") {
                    continue;
                }
                // 配图、音频是文件引用，不是文字
                if matches!(key.as_str(), "figure" | "audio" | "asset" | "figure_layout") {
                    continue;
                }
                // 选择题、七选五的答案是选项标签（["A", "C"]）；完形每空的答案也是标签
                if key == "answers"
                    || (key == "answer" && (v.is_array() || map.contains_key("options")))
                {
                    continue;
                }
                collect_strings(v, out);
            }
        }
        _ => {}
    }
}

/// 去掉 LaTeX 命令名、花括号、上下标符号，只留内容：`\frac{1}{2}` → ` 1  2 `。
pub fn strip_latex(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '\\' {
            let start = i + 1;
            let mut end = start;
            while end < chars.len() && chars[end].is_ascii_alphabetic() {
                end += 1;
            }
            if end > start {
                let name: String = chars[start..end].iter().collect();
                if KEPT_COMMANDS.contains(&name.as_str()) {
                    out.push(' ');
                    out.push_str(&name);
                }
                out.push(' ');
                i = end;
            } else {
                // \{ \, \\ 之类：跳过反斜杠和后面一个字符
                out.push(' ');
                i += 2;
            }
            continue;
        }
        if matches!(c, '{' | '}' | '$' | '^' | '_' | '&' | '~') {
            out.push(' ');
        } else {
            out.push(c);
        }
        i += 1;
    }
    out
}

fn is_cjk(c: char) -> bool {
    matches!(c as u32,
        0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x2FA1F
        | 0x3040..=0x30FF | 0xAC00..=0xD7AF)
}

/// 汉字两边加空格，连续空白合并成一个。
pub fn tokenize(text: &str) -> String {
    let mut out = String::with_capacity(text.len() * 2);
    for c in text.chars() {
        if is_cjk(c) {
            out.push(' ');
            out.push(c);
            out.push(' ');
        } else {
            out.push(c);
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// 把用户输入的搜索词变成 FTS5 查询：每个词一个短语，词之间是“且”；
/// 最后一个字是字母或数字时加前缀匹配，输入 “sin” 也能找到 “sinx”。
/// 返回 None 表示没有可搜的内容。
pub fn fts_query(input: &str) -> Option<String> {
    let mut phrases = Vec::new();
    for word in input.split_whitespace() {
        // 标点和分词器一样当作分隔：f(x) → f x
        let cleaned: String = strip_latex(word)
            .chars()
            .map(|c| if c.is_alphanumeric() { c } else { ' ' })
            .collect();
        let tokenized = tokenize(&cleaned);
        let tokens: Vec<&str> = tokenized.split(' ').filter(|t| !t.is_empty()).collect();
        if tokens.is_empty() {
            continue;
        }
        let last_is_ascii = tokens
            .last()
            .and_then(|t| t.chars().last())
            .is_some_and(|c| c.is_ascii_alphanumeric());
        let phrase = format!(
            "\"{}\"{}",
            tokens.join(" "),
            if last_is_ascii { " *" } else { "" }
        );
        phrases.push(phrase);
    }
    if phrases.is_empty() {
        None
    } else {
        Some(phrases.join(" AND "))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn strips_commands_but_keeps_functions() {
        let s = strip_latex(r"$f(x)=\sin 2x+\frac{1}{2}$");
        assert!(s.contains("sin"));
        assert!(!s.contains("frac"));
        assert!(s.contains('1') && s.contains('2'));
    }

    #[test]
    fn splits_chinese_characters() {
        assert_eq!(tokenize("已知函数f(x)"), "已 知 函 数 f(x)");
    }

    #[test]
    fn collects_nested_text() {
        let body = json!({
            "kind": "solution",
            "stem": "已知数列",
            "parts": [{ "stem": "求通项", "answer": "$a_n=2n$" }]
        });
        let text = search_text(&body);
        assert!(text.contains("已 知 数 列"));
        assert!(text.contains("求 通 项"));
        assert!(!text.contains("solution"));
    }

    #[test]
    fn skips_cloze_and_shared_answers() {
        let body = json!({
            "kind": "cloze", "stem": "短文",
            "items": [{"options": [{"label": "A", "text": "甲"}], "answer": "A"}],
            "answers": ["B"]
        });
        let text = search_text(&body);
        assert!(!text.contains('A') && !text.contains('B'), "{text}");
    }

    #[test]
    fn skips_choice_labels_and_answers() {
        let body = json!({
            "kind": "choice", "stem": "题干",
            "options": [{"label": "A", "text": "甲"}, {"label": "B", "text": "乙"}],
            "answer": ["B"]
        });
        let mut words: Vec<_> = search_text(&body).split(' ').map(String::from).collect();
        words.sort();
        let mut expected = vec!["题", "干", "甲", "乙"];
        expected.sort();
        assert_eq!(words, expected);
    }

    #[test]
    fn builds_queries() {
        assert_eq!(fts_query("函数").as_deref(), Some("\"函 数\""));
        assert_eq!(
            fts_query("函数 sin").as_deref(),
            Some("\"函 数\" AND \"sin\" *")
        );
        assert_eq!(fts_query("f(x)").as_deref(), Some("\"f x\" *"));
        assert_eq!(fts_query("\"\" ()"), None);
        assert_eq!(fts_query("   "), None);
    }
}
