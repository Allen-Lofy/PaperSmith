//! 题目文字（Markdown + LaTeX 公式，plan.md 5.1）转成 LaTeX 正文。
//!
//! 和界面预览（src/render.ts）的规则一致：`$…$` 行内公式、`$$…$$` 独立公式、`\$` 是美元符号，
//! `{{blank:n}}` 是空；Markdown 支持段落、换行、加粗、斜体、代码、列表、引用、表格、`![](asset:文件名)` 图片。
//! 题目里不能直接写 HTML，原样当文字。

/// 空和图片怎么画，由调用的地方决定（学生版、教师版不同）
pub trait Inline {
    /// 第 n 个空（从 1 起）
    fn blank(&mut self, n: usize) -> String;
    /// 文字里插的图片（`![说明](asset:文件名)`）
    fn image(&mut self, key: &str, alt: &str) -> String;
}

/// 不带空和图片的普通文字
pub struct Plain;

impl Inline for Plain {
    fn blank(&mut self, _n: usize) -> String {
        "\\psblank{}".into()
    }
    fn image(&mut self, _key: &str, alt: &str) -> String {
        format!("［图 {}］", escape(alt))
    }
}

const MATH_OPEN: char = '\u{E000}';
const MATH_CLOSE: char = '\u{E001}';

struct Extracted {
    text: String,
    math: Vec<(String, bool)>,
}

/// 把公式和空取出来，换成占位符（和 render.ts 的 extractMath 一样的规则）
fn extract(source: &str) -> Extracted {
    let chars: Vec<char> = source.chars().collect();
    let mut math = Vec::new();
    let mut out = String::new();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '\\' && chars.get(i + 1) == Some(&'$') {
            out.push_str("\\$");
            i += 2;
            continue;
        }
        if c == '$' {
            let display = chars.get(i + 1) == Some(&'$');
            let len = if display { 2 } else { 1 };
            let mut j = i + len;
            let mut end = None;
            while j < chars.len() {
                if chars[j] == '\\' {
                    j += 2;
                    continue;
                }
                if chars[j] == '$' && (!display || chars.get(j + 1) == Some(&'$')) {
                    end = Some(j);
                    break;
                }
                j += 1;
            }
            if let Some(end) = end {
                let tex: String = chars[i + len..end].iter().collect();
                if !tex.trim().is_empty() {
                    out.push(MATH_OPEN);
                    out.push_str(&format!("M{}", math.len()));
                    out.push(MATH_CLOSE);
                    math.push((tex, display));
                    i = end + len;
                    continue;
                }
            }
        }
        out.push(c);
        i += 1;
    }
    // {{blank:n}}
    let mut text = String::new();
    let mut rest = out.as_str();
    while let Some(start) = rest.find("{{blank:") {
        let after = &rest[start + 8..];
        match after.find("}}") {
            Some(end) if after[..end].trim().parse::<usize>().is_ok() => {
                text.push_str(&rest[..start]);
                text.push(MATH_OPEN);
                text.push_str(&format!("B{}", after[..end].trim()));
                text.push(MATH_CLOSE);
                rest = &after[end + 2..];
            }
            _ => {
                text.push_str(&rest[..start + 8]);
                rest = after;
            }
        }
    }
    text.push_str(rest);
    Extracted { text, math }
}

/// 普通文字里的 LaTeX 特殊字符
pub fn escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\textbackslash{}"),
            '{' => out.push_str("\\{"),
            '}' => out.push_str("\\}"),
            '$' => out.push_str("\\$"),
            '&' => out.push_str("\\&"),
            '#' => out.push_str("\\#"),
            '%' => out.push_str("\\%"),
            '_' => out.push_str("\\_"),
            '^' => out.push_str("\\textasciicircum{}"),
            '~' => out.push_str("\\textasciitilde{}"),
            _ => out.push(c),
        }
    }
    out
}

fn is_cjk(c: char) -> bool {
    matches!(c as u32, 0x2E80..=0x9FFF | 0xF900..=0xFAFF | 0xFF00..=0xFFEF)
}

/// 公式里常见的 Unicode 符号换成命令（MathJax 认得，LaTeX 的数学字体里没有）
fn math_symbol(c: char) -> Option<&'static str> {
    Some(match c {
        '≤' | '⩽' => "\\le",
        '≥' | '⩾' => "\\ge",
        '≠' => "\\ne",
        '≈' => "\\approx",
        '×' => "\\times",
        '÷' => "\\div",
        '·' | '⋅' => "\\cdot",
        '±' => "\\pm",
        '∓' => "\\mp",
        '∞' => "\\infty",
        '∠' => "\\angle",
        '△' => "\\triangle",
        '⊥' => "\\perp",
        '∥' => "\\parallel",
        '∈' => "\\in",
        '∉' => "\\notin",
        '⊆' => "\\subseteq",
        '⊂' => "\\subset",
        '⊇' => "\\supseteq",
        '⊃' => "\\supset",
        '⊊' => "\\subsetneqq",
        '∩' => "\\cap",
        '∪' => "\\cup",
        '∅' => "\\varnothing",
        '→' => "\\to",
        '←' => "\\leftarrow",
        '⇒' => "\\Rightarrow",
        '⇔' => "\\Leftrightarrow",
        '°' => "{}^{\\circ}",
        '′' => "'",
        '∵' => "\\because",
        '∴' => "\\therefore",
        '∀' => "\\forall",
        '∃' => "\\exists",
        '¬' => "\\neg",
        '∧' => "\\land",
        '∨' => "\\lor",
        '≌' | '≅' => "\\cong",
        '∽' | '∼' => "\\sim",
        '≡' => "\\equiv",
        '∑' => "\\sum",
        '∫' => "\\int",
        '√' => "\\surd",
        '−' => "-",
        'Δ' | '∆' => "\\Delta",
        'α' => "\\alpha",
        'β' => "\\beta",
        'γ' => "\\gamma",
        'δ' => "\\delta",
        'ε' => "\\varepsilon",
        'θ' => "\\theta",
        'λ' => "\\lambda",
        'μ' => "\\mu",
        'π' => "\\pi",
        'ρ' => "\\rho",
        'σ' => "\\sigma",
        'φ' => "\\varphi",
        'ω' => "\\omega",
        'Ω' => "\\Omega",
        _ => return None,
    })
}

/// 公式源码整理成 LaTeX 能编译的样子：Unicode 符号换成命令，公式里直接写的汉字包进 \text{}
pub fn math(tex: &str) -> String {
    let chars: Vec<char> = tex.chars().collect();
    let mut out = String::with_capacity(tex.len() + 8);
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '\\' {
            // 命令名
            let mut j = i + 1;
            while j < chars.len() && chars[j].is_ascii_alphabetic() {
                j += 1;
            }
            if j == i + 1 && j < chars.len() {
                j += 1; // \{ \, 之类
            }
            let name: String = chars[i + 1..j].iter().collect();
            out.extend(&chars[i..j]);
            i = j;
            // 文字类命令的参数原样保留（里面的汉字本来就能排）
            if matches!(
                name.as_str(),
                "text" | "textrm" | "textbf" | "textit" | "textsf" | "mbox" | "hbox" | "ce" | "pu"
            ) {
                while i < chars.len() && chars[i] == ' ' {
                    out.push(' ');
                    i += 1;
                }
                if chars.get(i) == Some(&'{') {
                    let mut depth = 0;
                    while i < chars.len() {
                        let ch = chars[i];
                        out.push(ch);
                        i += 1;
                        if ch == '\\' && i < chars.len() {
                            out.push(chars[i]);
                            i += 1;
                            continue;
                        }
                        if ch == '{' {
                            depth += 1;
                        } else if ch == '}' {
                            depth -= 1;
                            if depth == 0 {
                                break;
                            }
                        }
                    }
                }
            }
            continue;
        }
        if is_cjk(c) {
            let mut j = i;
            while j < chars.len()
                && (is_cjk(chars[j])
                    || (chars[j] == ' ' && chars.get(j + 1).is_some_and(|&n| is_cjk(n))))
            {
                j += 1;
            }
            out.push_str("\\text{");
            out.extend(&chars[i..j]);
            out.push('}');
            i = j;
            continue;
        }
        if let Some(cmd) = math_symbol(c) {
            out.push_str(cmd);
            if cmd.starts_with('\\') && chars.get(i + 1).is_some_and(|n| n.is_ascii_alphabetic()) {
                out.push(' ');
            }
            i += 1;
            continue;
        }
        out.push(c);
        i += 1;
    }
    out
}

struct Converter<'a, I: Inline> {
    math: &'a [(String, bool)],
    inline: &'a mut I,
    /// 只排一行（选项等要量宽度的地方）：独立公式改成行内的 \displaystyle
    one_line: bool,
}

impl<I: Inline> Converter<'_, I> {
    fn placeholder(&mut self, chars: &[char], i: usize) -> Option<(String, usize)> {
        let end = chars[i..].iter().position(|&c| c == MATH_CLOSE)? + i;
        let tag: String = chars[i + 1..end].iter().collect();
        let (kind, num) = tag.split_at(1);
        let n: usize = num.parse().ok()?;
        let out = match kind {
            "M" => {
                let (tex, display) = self.math.get(n)?;
                if *display && self.one_line {
                    format!("$\\displaystyle {}$", math(tex.trim()))
                } else if *display {
                    format!("\\[{}\\]", math(tex.trim()))
                } else {
                    format!("${}$", math(tex.trim()))
                }
            }
            "B" => self.inline.blank(n),
            _ => return None,
        };
        Some((out, end + 1))
    }

    /// 行内的 Markdown：加粗、斜体、代码、图片、链接、转义
    fn inline(&mut self, s: &str) -> String {
        let chars: Vec<char> = s.chars().collect();
        let mut out = String::new();
        let mut i = 0;
        let find = |from: usize, pat: &[char]| -> Option<usize> {
            (from..chars.len().saturating_sub(pat.len() - 1))
                .find(|&k| chars[k..k + pat.len()] == *pat)
        };
        while i < chars.len() {
            let c = chars[i];
            if c == MATH_OPEN
                && let Some((text, next)) = self.placeholder(&chars, i)
            {
                out.push_str(&text);
                i = next;
                continue;
            }
            match c {
                '\\' if chars.get(i + 1).is_some_and(|n| n.is_ascii_punctuation()) => {
                    out.push_str(&escape(&chars[i + 1].to_string()));
                    i += 2;
                    continue;
                }
                '*' if chars.get(i + 1) == Some(&'*') => {
                    if let Some(end) = find(i + 2, &['*', '*']).filter(|&e| e > i + 2) {
                        let inner: String = chars[i + 2..end].iter().collect();
                        out.push_str(&format!("\\textbf{{{}}}", self.inline(&inner)));
                        i = end + 2;
                        continue;
                    }
                }
                '*' => {
                    if let Some(end) = find(i + 1, &['*']).filter(|&e| e > i + 1) {
                        let inner: String = chars[i + 1..end].iter().collect();
                        out.push_str(&format!("\\emph{{{}}}", self.inline(&inner)));
                        i = end + 1;
                        continue;
                    }
                }
                '`' => {
                    if let Some(end) = find(i + 1, &['`']) {
                        let inner: String = chars[i + 1..end].iter().collect();
                        out.push_str(&format!("\\texttt{{{}}}", escape(&inner)));
                        i = end + 1;
                        continue;
                    }
                }
                '!' | '[' => {
                    let start = if c == '!' { i + 1 } else { i };
                    if chars.get(start) == Some(&'[')
                        && let Some(close) = find(start + 1, &[']', '('])
                        && let Some(paren) = find(close + 2, &[')'])
                    {
                        let label: String = chars[start + 1..close].iter().collect();
                        let href: String = chars[close + 2..paren].iter().collect();
                        if c == '!' {
                            let href = href.trim();
                            out.push_str(&match href.strip_prefix("asset:") {
                                Some(key) => self.inline.image(key.trim(), &label),
                                None => format!(
                                    "［图 {}］",
                                    escape(if label.is_empty() { href } else { &label })
                                ),
                            });
                        } else {
                            out.push_str(&self.inline(&label));
                        }
                        i = paren + 1;
                        continue;
                    }
                }
                _ => {}
            }
            out.push_str(&escape(&c.to_string()));
            i += 1;
        }
        out
    }

    /// 一段文字里的换行（Markdown 的 breaks：单个换行就是换行）
    fn lines(&mut self, lines: &[&str]) -> String {
        lines
            .iter()
            .map(|l| self.inline(l.trim()))
            .collect::<Vec<_>>()
            .join("\\newline\n")
    }

    fn table(&mut self, rows: &[&str]) -> String {
        let cells = |row: &str| -> Vec<String> {
            let row = row.trim().trim_start_matches('|').trim_end_matches('|');
            row.split('|').map(|c| c.trim().to_string()).collect()
        };
        let aligns: Vec<char> = cells(rows[1])
            .iter()
            .map(|c| match (c.starts_with(':'), c.ends_with(':')) {
                (true, true) => 'c',
                (false, true) => 'r',
                _ => 'l',
            })
            .collect();
        let spec: String = aligns.iter().map(|a| format!("{a}|")).collect();
        let mut out = format!("\\par\\smallskip\\noindent\\begin{{tabular}}{{|{spec}}}\\hline\n");
        for (k, row) in rows.iter().enumerate() {
            if k == 1 {
                continue;
            }
            let mut cs: Vec<String> = cells(row).iter().map(|c| self.inline(c)).collect();
            cs.resize(aligns.len(), String::new());
            cs.truncate(aligns.len());
            out.push_str(&cs.join(" & "));
            out.push_str(" \\\\\\hline\n");
        }
        out.push_str("\\end{tabular}\\par\\smallskip\n");
        out
    }

    fn blocks(&mut self, text: &str) -> String {
        let lines: Vec<&str> = text.lines().collect();
        let mut out: Vec<String> = Vec::new();
        let mut i = 0;
        let list_item = |l: &str| -> Option<(bool, usize, String)> {
            let t = l.trim_start();
            for marker in ["- ", "* ", "+ "] {
                if let Some(rest) = t.strip_prefix(marker) {
                    return Some((false, 0, rest.to_string()));
                }
            }
            let digits: String = t.chars().take_while(char::is_ascii_digit).collect();
            if !digits.is_empty() {
                let rest = &t[digits.len()..];
                if let Some(rest) = rest.strip_prefix(". ").or_else(|| rest.strip_prefix(") ")) {
                    return Some((true, digits.parse().unwrap_or(1), rest.to_string()));
                }
            }
            None
        };
        while i < lines.len() {
            let line = lines[i];
            let t = line.trim();
            if t.is_empty() {
                i += 1;
                continue;
            }
            // 代码块
            if t.starts_with("```") {
                let mut body = Vec::new();
                i += 1;
                while i < lines.len() && !lines[i].trim().starts_with("```") {
                    body.push(format!(
                        "\\texttt{{{}}}",
                        escape(lines[i]).replace(' ', "~")
                    ));
                    i += 1;
                }
                i += 1;
                out.push(format!(
                    "{{\\setlength\\parindent{{0pt}}{}\\par}}",
                    body.join("\\newline\n")
                ));
                continue;
            }
            // 表格
            if t.starts_with('|')
                && lines.get(i + 1).is_some_and(|n| {
                    let n = n.trim();
                    n.starts_with('|') && n.contains('-') && n.chars().all(|c| "|-: ".contains(c))
                })
            {
                let start = i;
                while i < lines.len() && lines[i].trim().starts_with('|') {
                    i += 1;
                }
                out.push(self.table(&lines[start..i]));
                continue;
            }
            // 标题
            if t.starts_with('#') {
                let title = t.trim_start_matches('#').trim();
                out.push(format!("\\textbf{{{}}}\\par", self.inline(title)));
                i += 1;
                continue;
            }
            // 分隔线
            if t.len() >= 3 && (t.chars().all(|c| c == '-') || t.chars().all(|c| c == '*')) {
                out.push("\\par\\noindent\\rule{\\linewidth}{0.4pt}\\par".into());
                i += 1;
                continue;
            }
            // 引用
            if t.starts_with('>') {
                let mut body = Vec::new();
                while i < lines.len() && lines[i].trim_start().starts_with('>') {
                    body.push(lines[i].trim_start()[1..].to_string());
                    i += 1;
                }
                let inner = self.blocks(&body.join("\n"));
                out.push(format!("\\begin{{quote}}\n{inner}\n\\end{{quote}}"));
                continue;
            }
            // 列表
            if let Some((ordered, start, _)) = list_item(line) {
                let mut items: Vec<String> = Vec::new();
                while i < lines.len() {
                    if let Some((o, _, rest)) = list_item(lines[i]) {
                        if o != ordered {
                            break;
                        }
                        items.push(rest);
                    } else if lines[i].trim().is_empty()
                        || lines[i].starts_with("  ") && !items.is_empty()
                    {
                        if lines[i].trim().is_empty() {
                            // 空行后不是列表项就结束
                            if !lines.get(i + 1).is_some_and(|n| list_item(n).is_some()) {
                                break;
                            }
                        } else if let Some(last) = items.last_mut() {
                            last.push('\n');
                            last.push_str(lines[i].trim());
                        }
                    } else {
                        break;
                    }
                    i += 1;
                }
                let env = if ordered { "enumerate" } else { "itemize" };
                let opts = if ordered {
                    format!("[nosep,leftmargin=*,label=\\arabic*.,start={start}]")
                } else {
                    "[nosep,leftmargin=*,label=\\textbullet]".to_string()
                };
                let body: Vec<String> = items
                    .iter()
                    .map(|it| format!("\\item {}", self.lines(&it.lines().collect::<Vec<_>>())))
                    .collect();
                out.push(format!(
                    "\\begin{{{env}}}{opts}\n{}\n\\end{{{env}}}",
                    body.join("\n")
                ));
                continue;
            }
            // 普通段落：到空行或别的块为止
            let start = i;
            while i < lines.len() {
                let l = lines[i].trim();
                if l.is_empty()
                    || (i > start
                        && (l.starts_with("```")
                            || l.starts_with('#')
                            || l.starts_with('>')
                            || list_item(lines[i]).is_some()))
                {
                    break;
                }
                i += 1;
            }
            out.push(self.lines(&lines[start..i]));
        }
        out.join("\n\\par\n")
    }
}

/// 一段或几段文字 → LaTeX（段落之间是 \par）
pub fn to_latex(source: &str, inline: &mut impl Inline) -> String {
    let ex = extract(source);
    Converter {
        math: &ex.math,
        inline,
        one_line: false,
    }
    .blocks(&ex.text)
}

/// 只排一行（选项、命题）：不分段，换行当空格，独立公式改成行内的
pub fn to_latex_inline(source: &str, inline: &mut impl Inline) -> String {
    let ex = extract(source);
    let mut conv = Converter {
        math: &ex.math,
        inline,
        one_line: true,
    };
    let text: Vec<&str> = ex
        .text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    conv.inline(&text.join(" "))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tex(s: &str) -> String {
        to_latex(s, &mut Plain)
    }

    #[test]
    fn text_and_math() {
        assert_eq!(
            tex("已知 $x^2 \\ge 0$，100% & #1"),
            "已知 $x^2 \\ge 0$，100\\% \\& \\#1"
        );
        assert_eq!(tex("价格是 \\$5"), "价格是 \\$5");
        assert_eq!(tex("$$\\frac12$$"), "\\[\\frac12\\]");
        assert_eq!(tex("没闭合的 $x"), "没闭合的 \\$x");
        assert_eq!(
            tex("填 {{blank:1}} 和 {{blank: 2}}"),
            "填 \\psblank{} 和 \\psblank{}"
        );
    }

    #[test]
    fn math_cleanup() {
        assert_eq!(math("a≤b"), "a\\le b");
        assert_eq!(math("∠A=30°"), "\\angle A=30{}^{\\circ}");
        assert_eq!(math("v=10米/秒"), "v=10\\text{米}/\\text{秒}");
        assert_eq!(math("\\text{长度 米}+x"), "\\text{长度 米}+x");
        assert_eq!(math("\\{x\\mid x>1\\}"), "\\{x\\mid x>1\\}");
        assert_eq!(math("\\ce{H2O 水}"), "\\ce{H2O 水}");
    }

    #[test]
    fn markdown_blocks() {
        assert_eq!(
            tex("第一段\n第二行\n\n第二段"),
            "第一段\\newline\n第二行\n\\par\n第二段"
        );
        assert_eq!(
            tex("**粗** 和 *斜* 和 `x_1`"),
            "\\textbf{粗} 和 \\emph{斜} 和 \\texttt{x\\_1}"
        );
        let list = tex("- 甲\n- 乙");
        assert!(list.contains("\\begin{itemize}") && list.contains("\\item 乙"));
        let table = tex("| a | b |\n|---|:-:|\n| 1 | $x$ |");
        assert!(
            table.contains("{|l|c|}") && table.contains("1 & $x$"),
            "{table}"
        );
        assert!(tex("> 引用").contains("\\begin{quote}"));
    }

    #[test]
    fn images_and_links() {
        struct Img;
        impl Inline for Img {
            fn blank(&mut self, n: usize) -> String {
                format!("[{n}]")
            }
            fn image(&mut self, key: &str, _alt: &str) -> String {
                format!("<{key}>")
            }
        }
        assert_eq!(
            to_latex("看 ![图](asset:abc.png) 和 [链接](http://x)", &mut Img),
            "看 <abc.png> 和 链接"
        );
        assert_eq!(to_latex_inline("{{blank:3}}", &mut Img), "[3]");
    }
}
