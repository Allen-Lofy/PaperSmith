//! 试卷 → LaTeX 源码（plan.md 5.4–5.6）。
//!
//! 用自己写的版式（ctexart + 几个宏），不依赖 exam-zh：模板里的纸张、字体、字号、编号都直接对应到这里。
//! - 题号用列表排，题号悬挂在左边，和界面上的纸面一样；
//! - 选择题选项在 TeX 里实测最长选项的宽度，自动排 1 / 2 / 4 列（题型指定了列数就照办）；
//! - 配图按锚点放：同一位置的几张图排成网格（每格一个 minipage，格内左中右对齐），
//!   环绕的图和它后面那几段文字左右并排（文字一栏、图一栏），不用浮动体，位置不会跑；
//! - 学生版不带答案，可以留答题空白；教师版答案用红色，放每题后面或卷尾。

use std::collections::{BTreeSet, HashMap};

use serde_json::Value;

use super::markdown::{Inline, escape, to_latex, to_latex_inline};
use crate::library::papers::item_total;
use crate::library::types::QuestionType;
use crate::library::{Asset, Paper, PaperTemplate, Question};

/// 生成 LaTeX 需要的全部材料
pub struct Source<'a> {
    pub paper: &'a Paper,
    pub template: &'a PaperTemplate,
    pub questions: &'a HashMap<i64, Question>,
    pub types: &'a [QuestionType],
    /// 题库里找得到的配图（键 → 信息）
    pub assets: &'a HashMap<String, Asset>,
}

pub struct Built {
    pub tex: String,
    /// 用到的配图（键）
    pub figures: BTreeSet<String>,
}

/// 配图在导出文件夹 figures/ 里的文件名：SVG、TikZ 转成 PDF（矢量），GIF、WebP 转成 PNG
pub fn figure_file(key: &str) -> String {
    let (stem, ext) = key.rsplit_once('.').unwrap_or((key, ""));
    match ext {
        "svg" | "tex" => format!("{stem}.pdf"),
        "gif" | "webp" => format!("{stem}.png"),
        _ => key.to_string(),
    }
}

// ---------- 小工具 ----------

fn s<'v>(v: &'v Value, k: &str) -> &'v str {
    v.get(k).and_then(Value::as_str).unwrap_or("")
}

fn arr<'v>(v: &'v Value, k: &str) -> &'v [Value] {
    v.get(k)
        .and_then(Value::as_array)
        .map_or(&[], Vec::as_slice)
}

/// 分数显示：5、2.5
pub fn num(x: f64) -> String {
    if (x - x.round()).abs() < 1e-9 {
        format!("{}", x.round() as i64)
    } else {
        let t = format!("{x:.2}");
        t.trim_end_matches('0').trim_end_matches('.').to_string()
    }
}

/// 一、二、…、九十九
pub fn chinese_number(n: usize) -> String {
    const D: [&str; 10] = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"];
    match n {
        0..=9 => D[n].to_string(),
        10..=19 => format!("十{}", if n == 10 { "" } else { D[n - 10] }),
        20..=99 => format!(
            "{}十{}",
            D[n / 10],
            if n.is_multiple_of(10) { "" } else { D[n % 10] }
        ),
        _ => n.to_string(),
    }
}

const CIRCLED: [&str; 20] = [
    "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "⑪", "⑫", "⑬", "⑭", "⑮", "⑯", "⑰", "⑱", "⑲",
    "⑳",
];

fn circled(i: usize) -> String {
    CIRCLED
        .get(i)
        .map_or_else(|| format!("({})", i + 1), |c| c.to_string())
}

/// 题干分段：空行隔开的是不同段落（和界面的 splitParagraphs 一样）
fn split_paragraphs(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur: Vec<&str> = Vec::new();
    for line in text.split('\n') {
        if line.trim().is_empty() {
            if cur.iter().any(|l| !l.trim().is_empty()) {
                out.push(cur.join("\n"));
            }
            cur.clear();
        } else {
            cur.push(line);
        }
    }
    if cur.iter().any(|l| !l.trim().is_empty()) {
        out.push(cur.join("\n"));
    }
    out
}

// ---------- 配图的位置（和 src/figures.ts 的 placed、columnsAt 一致） ----------

#[derive(Debug, Clone)]
struct Fig {
    asset: String,
    width: f64,
    caption: String,
    aspect: f64,
    at: usize,
    wrap: String,
    align: String,
}

fn placed(part: &Value, k: usize) -> Vec<Fig> {
    let legacy = s(part, "figure_layout");
    arr(part, "figures")
        .iter()
        .filter(|f| !s(f, "asset").is_empty())
        .map(|f| {
            let wrap = match f.get("wrap").and_then(Value::as_str) {
                Some(w @ ("left" | "right" | "none")) => w.to_string(),
                _ if legacy == "right" => "right".into(),
                _ => "none".into(),
            };
            let default_at = if wrap == "none" { k } else { 0 };
            let at = f
                .get("at")
                .and_then(Value::as_u64)
                .map_or(default_at, |a| a as usize)
                .min(k);
            Fig {
                asset: s(f, "asset").to_string(),
                width: f
                    .get("width")
                    .and_then(Value::as_f64)
                    .unwrap_or(0.4)
                    .clamp(0.05, 1.0),
                caption: s(f, "caption").to_string(),
                aspect: f.get("aspect").and_then(Value::as_f64).unwrap_or(0.75),
                at,
                wrap,
                align: match s(f, "align") {
                    a @ ("left" | "right") => a.to_string(),
                    _ => "center".into(),
                },
            }
        })
        .collect()
}

fn default_columns(figs: &[&Fig]) -> usize {
    let n = figs.len();
    match n {
        0..=3 => n.max(1),
        4 => {
            let avg = figs.iter().map(|f| f.aspect).sum::<f64>() / 4.0;
            if avg < 0.6 { 2 } else { 4 }
        }
        5 | 6 => 3,
        _ => 4,
    }
}

fn columns_at(part: &Value, at: usize, group: &[&Fig]) -> usize {
    part.get("figure_columns")
        .and_then(|c| c.get(at.to_string()))
        .and_then(Value::as_u64)
        .map_or_else(|| default_columns(group), |c| c as usize)
        .clamp(1, 6)
}

// ---------- 空怎么画 ----------

#[derive(Default)]
struct Blanks {
    /// 每空的答案（Markdown），教师版填在横线上
    answers: Vec<Option<String>>,
    hints: Vec<Option<String>>,
    /// 空里写编号：第 1 空显示成这个数（完形、七选五）
    number_from: Option<usize>,
}

struct Ink<'a> {
    assets: &'a HashMap<String, Asset>,
    used: &'a mut BTreeSet<String>,
    blanks: &'a Blanks,
}

impl Inline for Ink<'_> {
    fn blank(&mut self, n: usize) -> String {
        let i = n.saturating_sub(1);
        let mut inner = String::new();
        if let Some(from) = self.blanks.number_from {
            inner.push_str(&format!("\\textbf{{{}}}", from + i));
        }
        if let Some(Some(a)) = self
            .blanks
            .answers
            .get(i)
            .filter(|a| a.as_ref().is_some_and(|a| !a.trim().is_empty()))
        {
            let none = Blanks::default();
            let mut ink = Ink {
                assets: self.assets,
                used: &mut *self.used,
                blanks: &none,
            };
            if !inner.is_empty() {
                inner.push_str("\\enspace ");
            }
            inner.push_str(&format!(
                "{{\\color{{psred}}{}}}",
                to_latex_inline(a, &mut ink)
            ));
        }
        let mut out = format!("\\psblank{{{inner}}}");
        if let Some(Some(h)) = self
            .blanks
            .hints
            .get(i)
            .filter(|h| h.as_ref().is_some_and(|h| !h.trim().is_empty()))
        {
            let none = Blanks::default();
            let mut ink = Ink {
                assets: self.assets,
                used: &mut *self.used,
                blanks: &none,
            };
            out.push_str(&format!("（{}）", to_latex_inline(h, &mut ink)));
        }
        out
    }

    fn image(&mut self, key: &str, alt: &str) -> String {
        if self.assets.contains_key(key) {
            self.used.insert(key.to_string());
            format!("\\psinlinefig{{{}}}", figure_file(key))
        } else {
            format!("［图 {}］", escape(alt))
        }
    }
}

// ---------- 答案 ----------

/// 一条答案：标签（答案、解析、范文…）和内容（已经是 LaTeX）
type Answer = (String, String);

struct Writer<'a> {
    src: &'a Source<'a>,
    t: &'a PaperTemplate,
    /// 答案写在每题后面
    inline_answers: bool,
    /// 答案集中放卷尾
    end_answers: bool,
    /// 学生版留答题空白
    space: bool,
    used: BTreeSet<String>,
    /// 下一个题号
    number: usize,
    /// 卷尾答案：题号标签 → 答案
    ends: Vec<(String, Vec<Answer>)>,
    /// 用到了作文方格（要 TikZ）
    grid: bool,
    /// 接在下一段题干最前面的文字（解答题的“（12 分）”）：和题干排在同一行，不单独占一行
    lead: Option<String>,
}

impl<'a> Writer<'a> {
    fn text(&mut self, source: &str, blanks: &Blanks) -> String {
        let mut ink = Ink {
            assets: self.src.assets,
            used: &mut self.used,
            blanks,
        };
        to_latex(source, &mut ink)
    }

    fn line(&mut self, source: &str) -> String {
        let none = Blanks::default();
        let mut ink = Ink {
            assets: self.src.assets,
            used: &mut self.used,
            blanks: &none,
        };
        to_latex_inline(source, &mut ink)
    }

    fn qtype(&self, id: &str) -> Option<&'a QuestionType> {
        self.src.types.iter().find(|t| t.id == id)
    }

    fn question_label(&self, n: usize) -> String {
        escape(&self.t.question_number.replace("{n}", &n.to_string()))
    }

    fn part_label(&self, depth: usize, i: usize) -> String {
        match depth {
            0 => escape(
                &self
                    .t
                    .part_number
                    .replace("{n}", &(i + 1).to_string())
                    .replace("{c}", &circled(i)),
            ),
            1 => circled(i),
            _ => format!(
                "{}.",
                ["i", "ii", "iii", "iv", "v", "vi", "vii", "viii"]
                    .get(i)
                    .copied()
                    .unwrap_or("·")
            ),
        }
    }

    fn option_label(&self, label: &str) -> String {
        escape(&self.t.option_label.replace("{l}", label))
    }

    // ---------- 配图 ----------

    fn fig(&mut self, f: &Fig, frac: f64) -> String {
        let caption = if f.caption.trim().is_empty() {
            String::new()
        } else {
            self.line(&f.caption)
        };
        if self.src.assets.contains_key(&f.asset) {
            self.used.insert(f.asset.clone());
            format!(
                "\\psfig{{{:.3}}}{{{}}}{{{caption}}}",
                frac.min(1.0),
                figure_file(&f.asset)
            )
        } else {
            format!("\\psmissing{{{:.3}}}{{{caption}}}", frac.min(1.0))
        }
    }

    /// 同一位置独占一行的几张图：网格，每格一个 minipage，格内各自对齐
    fn grid(&mut self, group: &[&Fig], cols: usize) -> String {
        // 都是居中的：按各自的宽度靠在一起，整行居中（和预览一样）
        if group.iter().all(|f| f.align == "center") {
            return self.packed(group, cols);
        }
        let gap = 0.03;
        let cell = (1.0 - gap * (cols as f64 - 1.0)) / cols as f64;
        let mut out = String::from("\\par\\vspace{4pt}\\noindent ");
        for (i, f) in group.iter().enumerate() {
            if i > 0 && i % cols == 0 {
                out.push_str("\\par\\vspace{8pt}\\noindent ");
            } else if i > 0 {
                out.push_str(&format!("\\hspace{{{gap}\\linewidth}}"));
            }
            let align = match f.align.as_str() {
                "left" => "\\raggedright",
                "right" => "\\raggedleft",
                _ => "\\centering",
            };
            // 宽度存的是占整栏的比例，格子只有 1/cols 栏宽
            let frac = (f.width * cols as f64).min(1.0);
            let fig = self.fig(f, frac);
            out.push_str(&format!(
                "\\begin{{minipage}}[b]{{{cell:.4}\\linewidth}}{align}{fig}\\end{{minipage}}%\n"
            ));
        }
        out.push_str("\\par\\vspace{4pt}\n");
        out
    }

    /// 一行几张图靠在一起、整行居中，图之间空 4% 栏宽；一行放不下就按比例缩小
    fn packed(&mut self, group: &[&Fig], cols: usize) -> String {
        let gap = 0.04;
        let mut out = String::from("\\par\\vspace{4pt}");
        for (r, row) in group.chunks(cols.max(1)).enumerate() {
            if r > 0 {
                out.push_str("\\par\\vspace{8pt}");
            }
            let total: f64 =
                row.iter().map(|f| f.width).sum::<f64>() + gap * (row.len() as f64 - 1.0);
            let scale = if total > 1.0 { 1.0 / total } else { 1.0 };
            out.push_str("\\noindent\\hspace*{\\fill}");
            for (i, f) in row.iter().enumerate() {
                if i > 0 {
                    out.push_str(&format!("\\hspace{{{:.3}\\linewidth}}", gap * scale));
                }
                let fig = self.fig(f, 1.0);
                out.push_str(&format!(
                    "\\begin{{minipage}}[b]{{{:.4}\\linewidth}}\\centering {fig}\\end{{minipage}}%\n",
                    f.width * scale
                ));
            }
            out.push_str("\\hspace*{\\fill}");
        }
        out.push_str("\\par\\vspace{4pt}\n");
        out
    }

    /// 环绕：图和它后面那几段文字左右并排
    fn side_by_side(&mut self, left: &[&Fig], right: &[&Fig], text: &str) -> String {
        let column = |w: &mut Self, figs: &[&Fig]| -> (f64, String) {
            let width = figs.iter().map(|f| f.width).fold(0.0, f64::max).min(0.7);
            let body: Vec<String> = figs.iter().map(|f| w.fig(f, 1.0)).collect();
            (
                width,
                format!(
                    "\\begin{{minipage}}[t]{{{width:.3}\\linewidth}}\\vspace{{-0.8em}}\\centering {}\\end{{minipage}}",
                    body.join("\\par\\vspace{6pt}")
                ),
            )
        };
        let (lw, lbox) = if left.is_empty() {
            (0.0, String::new())
        } else {
            column(self, left)
        };
        let (rw, rbox) = if right.is_empty() {
            (0.0, String::new())
        } else {
            column(self, right)
        };
        let mut gaps = 0.0;
        if lw > 0.0 {
            gaps += 1.0;
        }
        if rw > 0.0 {
            gaps += 1.0;
        }
        let text_box = format!(
            "\\begin{{minipage}}[t]{{\\dimexpr\\linewidth-{:.3}\\linewidth-{gaps}\\psfigsep\\relax}}{text}\\par\\end{{minipage}}",
            lw + rw
        );
        // 题号后面直接接这一块时不能先 \\par，不然题号会单独占一行
        let mut out = String::from("\\psstartblock ");
        if !lbox.is_empty() {
            out.push_str(&lbox);
            out.push_str("\\hspace{\\psfigsep}");
        }
        out.push_str(&text_box);
        if !rbox.is_empty() {
            out.push_str("\\hspace{\\psfigsep}");
            out.push_str(&rbox);
        }
        out.push_str("\\par\\vspace{2pt}\n");
        out
    }

    /// 题干（或小问）：段落 + 锚在段落之间的配图。tail 接在最后一段后面，extra 在文字之后、末尾的图之前
    fn stem(
        &mut self,
        part: &Value,
        text: &str,
        blanks: &Blanks,
        tail: &str,
        extra: &str,
    ) -> String {
        self.stem_with(part, text, blanks, tail, extra, "")
    }

    /// 同上，after 是题干后面的内容（选项、小问）：在末尾的图之后；
    /// 图在右边（或左边）环绕、一直环绕到题干结束时，extra 和 after 都排在文字那一栏里，和图并排
    fn stem_with(
        &mut self,
        part: &Value,
        text: &str,
        blanks: &Blanks,
        tail: &str,
        extra: &str,
        after: &str,
    ) -> String {
        let paragraphs = split_paragraphs(text);
        let k = paragraphs.len();
        let figs = placed(part, k);
        let para = |w: &mut Self, i: usize| -> String {
            let mut p = w.text(&paragraphs[i], blanks);
            if let Some(lead) = w.lead.take() {
                p.insert_str(0, &lead);
            }
            if i + 1 == k {
                p.push_str(tail);
            }
            p
        };
        let mut out = String::new();
        if figs.is_empty() {
            let body: Vec<String> = (0..k).map(|i| para(self, i)).collect();
            out.push_str(&body.join("\\par\\psparskip\n"));
            if k == 0 {
                out.push_str(tail);
            }
            out.push_str("\\par\n");
            out.push_str(extra);
            out.push_str(after);
            return out;
        }
        let (mut extra_done, mut after_done) = (false, false);
        let mut g = 0;
        while g <= k {
            if g == k {
                if k == 0 {
                    out.push_str(tail);
                }
                if !extra_done {
                    out.push_str(extra);
                }
            }
            let row: Vec<&Fig> = figs
                .iter()
                .filter(|f| f.at == g && f.wrap == "none")
                .collect();
            if !row.is_empty() {
                let cols = columns_at(part, g, &row);
                out.push_str(&self.grid(&row, cols));
            }
            let left: Vec<&Fig> = figs
                .iter()
                .filter(|f| f.at == g && f.wrap == "left")
                .collect();
            let right: Vec<&Fig> = figs
                .iter()
                .filter(|f| f.at == g && f.wrap == "right")
                .collect();
            if !left.is_empty() || !right.is_empty() {
                if g < k {
                    // 文字一直排到下一个有图的位置
                    let end = (g + 1..=k)
                        .find(|h| figs.iter().any(|f| f.at == *h))
                        .unwrap_or(k);
                    let text: Vec<String> = (g..end).map(|i| para(self, i)).collect();
                    let mut text = text.join("\\par\\psparskip\n");
                    if end == k {
                        text.push_str("\\par\n");
                        text.push_str(extra);
                        extra_done = true;
                        if !figs.iter().any(|f| f.at == k) {
                            text.push_str(after);
                            after_done = true;
                        }
                    }
                    out.push_str(&self.side_by_side(&left, &right, &text));
                    g = end;
                    continue;
                }
                // 末尾环绕、后面没有文字：就靠左、靠右放
                let mut as_row: Vec<Fig> = left
                    .iter()
                    .map(|f| Fig {
                        align: "left".into(),
                        ..(*f).clone()
                    })
                    .collect();
                as_row.extend(right.iter().map(|f| Fig {
                    align: "right".into(),
                    ..(*f).clone()
                }));
                let refs: Vec<&Fig> = as_row.iter().collect();
                out.push_str(&self.grid(&refs, refs.len()));
            }
            if g < k {
                out.push_str(&para(self, g));
                out.push_str(if g + 1 < k {
                    "\\par\\psparskip\n"
                } else {
                    "\\par\n"
                });
            }
            g += 1;
        }
        if !after_done {
            out.push_str(after);
        }
        out
    }

    // ---------- 选项 ----------

    fn options(&mut self, options: &[Value], correct: &dyn Fn(&str) -> bool, fixed: u8) -> String {
        if options.is_empty() {
            return String::new();
        }
        let mark = |w: &Self, label: &str, body: String| -> (String, String) {
            let l = w.option_label(label);
            if w.inline_answers && correct(label) {
                (
                    format!("{{\\color{{psred}}\\textbf{{{l}}}}}"),
                    format!("{{\\color{{psred}}{body}}}"),
                )
            } else {
                (l, body)
            }
        };
        // 选项全是图：排成 2×2 或 1×4
        if options.iter().all(|o| !s(o, "figure").is_empty()) {
            let aspects: Vec<f64> = options
                .iter()
                .filter_map(|o| self.src.assets.get(s(o, "figure")))
                .filter_map(|a| Some(a.height? / a.width?))
                .collect();
            let avg = if aspects.is_empty() {
                0.8
            } else {
                aspects.iter().sum::<f64>() / aspects.len() as f64
            };
            let cols = if options.len() == 4 && avg >= 0.7 {
                4
            } else {
                2
            };
            let cell = if cols == 4 { 0.22 } else { 0.4 };
            let mut out = String::from("\\par\\vspace{4pt}\\noindent\\hspace*{\\psoptindent}");
            for (i, o) in options.iter().enumerate() {
                if i > 0 && i % cols == 0 {
                    out.push_str(
                        "\\hspace*{\\fill}\\par\\vspace{8pt}\\noindent\\hspace*{\\psoptindent}",
                    );
                }
                out.push_str("\\hfill");
                let text = self.line(s(o, "text"));
                let (label, text) = mark(self, s(o, "label"), text);
                let key = s(o, "figure").to_string();
                let img = if self.src.assets.contains_key(&key) {
                    self.used.insert(key.clone());
                    format!(
                        "\\includegraphics[width=\\linewidth,height=0.28\\textheight,keepaspectratio]{{figures/{}}}",
                        figure_file(&key)
                    )
                } else {
                    "\\psmissing{1}{}".to_string()
                };
                out.push_str(&format!(
                    "\\begin{{minipage}}[b]{{{cell}\\linewidth}}\\centering {img}\\par\\vspace{{2pt}}{label}\\ {text}\\end{{minipage}}"
                ));
            }
            out.push_str("\\hspace*{\\fill}\\par\\vspace{2pt}\n");
            return out;
        }
        let allow4 = options.len().is_multiple_of(4);
        let mut items = String::new();
        for o in options {
            let text = self.line(s(o, "text"));
            let (label, text) = mark(self, s(o, "label"), text);
            let key = s(o, "figure");
            let fig = if !key.is_empty() && self.src.assets.contains_key(key) {
                self.used.insert(key.to_string());
                format!(
                    "\\par\\includegraphics[width=0.8\\linewidth,height=0.2\\textheight,keepaspectratio]{{figures/{}}}",
                    figure_file(key)
                )
            } else {
                String::new()
            };
            items.push_str(&format!("\\psopt{{{label}}}{{{text}}}{{{fig}}}%\n"));
        }
        let fixed = if matches!(fixed, 1 | 2 | 4) { fixed } else { 0 };
        format!(
            "\\psoptions{{{}}}{{{fixed}}}{{%\n{items}}}\n",
            u8::from(allow4)
        )
    }

    fn answers_block(&self, answers: &[Answer]) -> String {
        answers
            .iter()
            .filter(|(_, a)| !a.trim().is_empty())
            .map(|(l, a)| format!("\\psans{{{l}}}{{{a}}}\n"))
            .collect()
    }

    /// 答案：每题后面就直接写出来，卷尾就记下来
    fn emit_answers(&mut self, label: &str, answers: Vec<Answer>) -> String {
        let answers: Vec<Answer> = answers
            .into_iter()
            .filter(|(_, a)| !a.trim().is_empty())
            .collect();
        if self.inline_answers {
            self.answers_block(&answers)
        } else {
            if self.end_answers && !answers.is_empty() {
                self.ends.push((label.to_string(), answers));
            }
            String::new()
        }
    }

    // ---------- 各种题 ----------

    fn statements(&mut self, items: &[Value]) -> String {
        if items.is_empty() {
            return String::new();
        }
        let widest = circled(items.len().saturating_sub(1));
        let mut out = format!("\\begin{{pslist}}[1em]{{{widest}\\,}}\n");
        for (i, it) in items.iter().enumerate() {
            let text = self.line(it.as_str().unwrap_or(""));
            out.push_str(&format!("\\item[{}] {text}\n", circled(i)));
        }
        out.push_str("\\end{pslist}\n");
        out
    }

    fn space(&self, lines: u8) -> String {
        if self.space && lines > 0 {
            format!("\\psspace{{{}}}\n", lines.min(30))
        } else {
            String::new()
        }
    }

    /// 小问（可以再分小问）
    fn parts(&mut self, parts: &[Value], depth: usize, label: &str) -> String {
        // 小问在题干之前排好（要放进题干旁边那一栏），分值留给题干
        let lead = self.lead.take();
        let out = self.parts_inner(parts, depth, label);
        self.lead = lead;
        out
    }

    fn parts_inner(&mut self, parts: &[Value], depth: usize, label: &str) -> String {
        if parts.is_empty() {
            return String::new();
        }
        let widest = self.part_label(depth, parts.len().saturating_sub(1));
        let mut out = format!("\\vspace{{2pt}}\\begin{{pslist}}{{{widest}\\,}}\n");
        for (i, p) in parts.iter().enumerate() {
            let lab = self.part_label(depth, i);
            let body = self.stem(p, s(p, "stem"), &Blanks::default(), "", "");
            let sub = self.parts(arr(p, "parts"), depth + 1, &format!("{label}{lab}"));
            out.push_str(&format!("\\item[{lab}] {body}{sub}"));
            let answers = vec![
                (
                    "答案".to_string(),
                    self.text(s(p, "answer"), &Blanks::default()),
                ),
                (
                    "解析".to_string(),
                    self.text(s(p, "solution"), &Blanks::default()),
                ),
            ];
            if self.inline_answers {
                out.push_str(&self.answers_block(&answers));
            } else if self.end_answers {
                let answers: Vec<Answer> = answers
                    .into_iter()
                    .filter(|(_, a)| !a.trim().is_empty())
                    .collect();
                if !answers.is_empty() {
                    self.ends.push((format!("{label}{lab}"), answers));
                }
            }
        }
        out.push_str("\\end{pslist}\n");
        out
    }

    /// 一道题（或题组里的一小题）的内容。label 是卷尾答案用的题号
    fn body(&mut self, b: &Value, qtype: Option<&QuestionType>, label: &str) -> String {
        let none = Blanks::default();
        let columns = qtype.map_or(0, |t| t.layout.option_columns);
        let answer_lines = qtype.map_or(0, |t| t.layout.answer_lines);
        match s(b, "kind") {
            "choice" => {
                let answer: Vec<String> = arr(b, "answer")
                    .iter()
                    .filter_map(|a| a.as_str().map(String::from))
                    .collect();
                let statements = self.statements(arr(b, "statements"));
                // 选择题的“（　　）”老师录题时一般已经写在题干里了，这里不再加
                let correct = |l: &str| answer.iter().any(|a| a == l);
                let options = self.options(arr(b, "options"), &correct, columns);
                let mut out = self.stem_with(b, s(b, "stem"), &none, "", &statements, &options);
                let solution = self.text(s(b, "solution"), &none);
                let answers = vec![
                    ("答案".into(), escape(&answer.join(""))),
                    ("解析".into(), solution),
                ];
                out.push_str(&self.emit_answers(label, answers));
                out
            }
            "judge" => {
                let mut out = self.stem(b, s(b, "stem"), &none, "\\psbracket", "");
                let answer = match b.get("answer").and_then(Value::as_bool) {
                    Some(true) => "对",
                    Some(false) => "错",
                    None => "",
                };
                let solution = self.text(s(b, "solution"), &none);
                out.push_str(&self.emit_answers(
                    label,
                    vec![("答案".into(), answer.into()), ("解析".into(), solution)],
                ));
                out
            }
            "fill" => {
                let blanks_v = arr(b, "blanks");
                let blanks = Blanks {
                    answers: if self.inline_answers {
                        blanks_v
                            .iter()
                            .map(|x| Some(s(x, "answer").to_string()))
                            .collect()
                    } else {
                        Vec::new()
                    },
                    hints: blanks_v
                        .iter()
                        .map(|x| Some(s(x, "hint").to_string()))
                        .collect(),
                    number_from: None,
                };
                let mut out = self.stem(b, s(b, "stem"), &blanks, "", "");
                let joined: Vec<String> =
                    blanks_v.iter().map(|x| self.line(s(x, "answer"))).collect();
                let mut answers = Vec::new();
                if !self.inline_answers {
                    answers.push(("答案".to_string(), joined.join("；")));
                }
                answers.push(("解析".into(), self.text(s(b, "solution"), &none)));
                out.push_str(&self.emit_answers(label, answers));
                out
            }
            "solution" => {
                let mut after = self.statements(arr(b, "conditions"));
                after.push_str(&self.parts(arr(b, "parts"), 0, label));
                let mut out = self.stem_with(b, s(b, "stem"), &none, "", "", &after);
                out.push_str(&self.space(answer_lines));
                let mut answers: Vec<Answer> = arr(b, "condition_answers")
                    .iter()
                    .enumerate()
                    .map(|(i, a)| {
                        (
                            format!("选{}", circled(i)),
                            self.text(a.as_str().unwrap_or(""), &none),
                        )
                    })
                    .collect();
                answers.push(("答案".into(), self.text(s(b, "answer"), &none)));
                answers.push(("解析".into(), self.text(s(b, "solution"), &none)));
                out.push_str(&self.emit_answers(label, answers));
                out
            }
            "essay" => {
                let mut out = self.stem(b, s(b, "stem"), &none, "", "");
                if self.space {
                    let area = b.get("answer_area");
                    let count = area
                        .and_then(|a| a.get("count"))
                        .and_then(Value::as_u64)
                        .unwrap_or(0)
                        .min(3000);
                    match area.map(|a| s(a, "kind")) {
                        Some("grid") if count > 0 => {
                            self.grid = true;
                            out.push_str(&format!("\\psessaygrid{{{}}}\n", count.div_ceil(20)));
                        }
                        Some("lines") if count > 0 => {
                            out.push_str(&format!("\\psrules{{{}}}\n", count.min(60)))
                        }
                        _ => out.push_str(&self.space(answer_lines)),
                    }
                }
                let answers = vec![
                    ("范文".into(), self.text(s(b, "sample"), &none)),
                    ("解析".into(), self.text(s(b, "solution"), &none)),
                ];
                out.push_str(&self.emit_answers(label, answers));
                out
            }
            "group" => {
                let mut out = self.stem(b, s(b, "stem"), &none, "", "");
                let children = arr(b, "children");
                if !children.is_empty() {
                    let widest = self.part_label(0, children.len() - 1);
                    out.push_str(&format!(
                        "\\vspace{{2pt}}\\begin{{pslist}}{{{widest}\\,}}\n"
                    ));
                    for (i, c) in children.iter().enumerate() {
                        let lab = self.part_label(0, i);
                        let body = self.body(c, None, &format!("{label}{lab}"));
                        out.push_str(&format!("\\item[{lab}] {body}"));
                    }
                    out.push_str("\\end{pslist}\n");
                }
                let solution = self.text(s(b, "solution"), &none);
                out.push_str(&self.emit_answers(label, vec![("解析".into(), solution)]));
                out
            }
            "cloze" => self.cloze(b, columns, label, 1, false),
            "shared_choice" => self.shared_choice(b, columns, label, 1, false),
            other => format!("［不认识的题目结构“{}”］\\par\n", escape(other)),
        }
    }

    /// 完形填空。first：第 1 空的编号；numbered：小题占全卷题号
    fn cloze(
        &mut self,
        b: &Value,
        columns: u8,
        label: &str,
        first: usize,
        numbered: bool,
    ) -> String {
        let items = arr(b, "items");
        let pick = |it: &Value| -> Option<String> {
            let a = it.get("answer")?.as_str()?;
            arr(it, "options")
                .iter()
                .find(|o| s(o, "label") == a)
                .map(|o| s(o, "text").to_string())
        };
        let blanks = Blanks {
            answers: if self.inline_answers {
                items.iter().map(pick).collect()
            } else {
                Vec::new()
            },
            hints: Vec::new(),
            number_from: Some(first),
        };
        let mut out = self.stem(b, s(b, "stem"), &blanks, "", "");
        if !items.is_empty() {
            let widest = format!("{}.", first + items.len() - 1);
            out.push_str(&format!(
                "\\vspace{{2pt}}\\begin{{pslist}}{{{widest}\\,}}\n"
            ));
            for (i, it) in items.iter().enumerate() {
                let answer = s(it, "answer").to_string();
                let correct = |l: &str| l == answer;
                let opts = self.options(
                    arr(it, "options"),
                    &correct,
                    if columns == 0 { 4 } else { columns },
                );
                out.push_str(&format!("\\item[{}.] {opts}", first + i));
            }
            out.push_str("\\end{pslist}\n");
        }
        let keys: Vec<String> = items
            .iter()
            .enumerate()
            .map(|(i, it)| format!("{}. {}", first + i, escape(s(it, "answer"))))
            .collect();
        let mut answers = Vec::new();
        if !self.inline_answers || numbered {
            answers.push(("答案".to_string(), keys.join("\\quad ")));
        }
        answers.push((
            "解析".into(),
            self.text(s(b, "solution"), &Blanks::default()),
        ));
        out.push_str(&self.emit_answers(label, answers));
        out
    }

    /// 七选五：几个空共用一组选项
    fn shared_choice(
        &mut self,
        b: &Value,
        columns: u8,
        label: &str,
        first: usize,
        _numbered: bool,
    ) -> String {
        let answers_v: Vec<Option<String>> = arr(b, "answers")
            .iter()
            .map(|a| a.as_str().map(String::from))
            .collect();
        let blanks = Blanks {
            answers: if self.inline_answers {
                answers_v.clone()
            } else {
                Vec::new()
            },
            hints: Vec::new(),
            number_from: Some(first),
        };
        let mut out = self.stem(b, s(b, "stem"), &blanks, "", "");
        out.push_str(&self.options(
            arr(b, "options"),
            &|_| false,
            if columns == 0 { 1 } else { columns },
        ));
        let keys: Vec<String> = answers_v
            .iter()
            .enumerate()
            .map(|(i, a)| format!("{}. {}", first + i, escape(a.as_deref().unwrap_or("—"))))
            .collect();
        let answers = vec![
            ("答案".to_string(), keys.join("\\quad ")),
            (
                "解析".into(),
                self.text(s(b, "solution"), &Blanks::default()),
            ),
        ];
        out.push_str(&self.emit_answers(label, answers));
        out
    }
}

// ---------- 大题 ----------

/// 一道题在卷里占几个题号：英语卷的题组、完形、七选五，小题接着全卷编号
fn numbers_taken(t: &PaperTemplate, q: &Question) -> usize {
    if !t.continuous_subquestions {
        return 1;
    }
    let b = &q.body;
    match s(b, "kind") {
        "group" => arr(b, "children").len().max(1),
        "cloze" => arr(b, "items").len().max(1),
        "shared_choice" => crate::library::types::blank_numbers(s(b, "stem"))
            .len()
            .max(1),
        _ => 1,
    }
}

/// 每个题号的分值
fn number_scores(score: &Value, count: usize) -> Vec<f64> {
    let parts: Vec<f64> = ["parts", "blanks"]
        .iter()
        .filter_map(|k| score.get(*k).and_then(Value::as_array))
        .flat_map(|a| a.iter().filter_map(Value::as_f64))
        .collect();
    if parts.len() == count {
        return parts;
    }
    let total = item_total(score);
    vec![total / count as f64; count]
}

/// 大题说明里的选择题规则：“在每小题给出的四个选项中，只有一项是符合题目要求的。”
fn choice_rule(types: &[&QuestionType], questions: &[&Question], each: Option<f64>) -> String {
    let Some(first) = types.first() else {
        return String::new();
    };
    if types.iter().any(|t| t.id != first.id) || first.base != "choice" {
        return String::new();
    }
    if !first.multiple {
        let counts: BTreeSet<usize> = questions
            .iter()
            .map(|q| arr(&q.body, "options").len())
            .collect();
        return match counts.iter().next() {
            Some(&n) if counts.len() == 1 && n > 0 => format!(
                "在每小题给出的{}个选项中，只有一项是符合题目要求的。",
                chinese_number(n)
            ),
            _ => "在每小题给出的选项中，只有一项是符合题目要求的。".into(),
        };
    }
    let mut out = if first.min_answers >= 2 {
        "在每小题给出的选项中，有多项符合题目要求。".to_string()
    } else {
        "在每小题给出的选项中，有一项或多项符合题目要求。".to_string()
    };
    if let Some(s) = each.filter(|s| *s > 0.0) {
        let s = num(s);
        out.push_str(&match first.scoring.partial.as_str() {
            "per_correct" => format!("全部选对的得 {s} 分，部分选对的得部分分，有选错的得 0 分。"),
            "fixed" => format!(
                "全部选对的得 {s} 分，部分选对的得 {} 分，有选错的得 0 分。",
                num(first.scoring.partial_score)
            ),
            _ => format!("全部选对的得 {s} 分，有选错或少选的得 0 分。"),
        });
    }
    out
}

pub fn build(src: &Source, teacher: bool) -> Built {
    let t = src.template;
    let mut w = Writer {
        src,
        t,
        inline_answers: teacher && t.answers == "inline",
        end_answers: teacher && t.answers == "end",
        space: !teacher && t.answer_space,
        used: BTreeSet::new(),
        number: 1,
        ends: Vec::new(),
        grid: false,
        lead: None,
    };

    // ---------- 正文 ----------
    let mut body = String::new();
    let mut total = 0.0;
    let mut max_number = 1;
    for (si, section) in src.paper.sections.iter().enumerate() {
        let items: Vec<(&crate::library::PaperItem, &Question)> = section
            .items
            .iter()
            .filter_map(|it| src.questions.get(&it.question_id).map(|q| (it, q)))
            .collect();
        let per_number: Vec<f64> = items
            .iter()
            .flat_map(|(it, q)| number_scores(&it.score, numbers_taken(t, q)))
            .collect();
        let section_total: f64 = items.iter().map(|(it, _)| item_total(&it.score)).sum();
        total += section_total;
        let uniform = per_number
            .first()
            .filter(|f| per_number.iter().all(|x| (x - **f).abs() < 1e-9))
            .copied();

        let note = match &section.note {
            Some(n) => w.line(n),
            None if t.section_note && !items.is_empty() => {
                let n = per_number.len();
                let mut note = match uniform {
                    Some(each) if each > 0.0 => format!(
                        "本题共 {n} 小题，每小题 {} 分，共 {} 分。",
                        num(each),
                        num(section_total)
                    ),
                    _ if section_total > 0.0 => {
                        format!("本题共 {n} 小题，共 {} 分。", num(section_total))
                    }
                    _ => format!("本题共 {n} 小题。"),
                };
                let types: Vec<&QuestionType> = items
                    .iter()
                    .filter_map(|(_, q)| w.qtype(&q.type_id))
                    .collect();
                let qs: Vec<&Question> = items.iter().map(|(_, q)| *q).collect();
                note.push_str(&choice_rule(&types, &qs, uniform));
                note
            }
            None => String::new(),
        };
        let mut number = escape(&t.section_number.replace("{cn}", &chinese_number(si + 1)));
        // “第一部分”这种不带标点的编号，和标题之间空一格
        if !number.ends_with(['、', '.', '．', ':', '：', ' ', '　']) {
            number.push('　');
        }
        body.push_str(&format!(
            "\n% ===== 第 {} 大题 =====\n\\pssection{{{number}{}}}{{{note}}}\n",
            si + 1,
            escape(&section.title)
        ));

        for (k, (item, q)) in items.iter().enumerate() {
            let qtype = w.qtype(&q.type_id);
            let base = s(&q.body, "kind");
            let taken = numbers_taken(t, q);
            let score = item_total(&item.score);
            if k > 0 {
                body.push_str("\\psqgap\n");
            }
            body.push_str(&format!(
                "% 题 {}（题库编号 {}）\n",
                w.number,
                q.id.unwrap_or(0)
            ));
            if t.continuous_subquestions && matches!(base, "group" | "cloze" | "shared_choice") {
                // 材料不占题号，小题接着全卷编号
                let first = w.number;
                let columns = qtype.map_or(0, |t| t.layout.option_columns);
                let range = format!("{}～{}", first, first + taken - 1);
                match base {
                    "group" => {
                        let none = Blanks::default();
                        let material = w.stem(&q.body, s(&q.body, "stem"), &none, "", "");
                        body.push_str(&format!("{material}\\par\\vspace{{2pt}}\n"));
                        for (i, c) in arr(&q.body, "children").iter().enumerate() {
                            let n = first + i;
                            let label = w.question_label(n);
                            let inner = w.body(c, None, &label);
                            if i > 0 {
                                body.push_str("\\psqgap\n");
                            }
                            body.push_str(&format!(
                                "\\begin{{psq}}{{{label}}}{inner}\\end{{psq}}\n"
                            ));
                        }
                        let solution = w.text(s(&q.body, "solution"), &none);
                        let ans = w.emit_answers(&range, vec![("解析".into(), solution)]);
                        body.push_str(&ans);
                    }
                    "cloze" => {
                        let inner = w.cloze(
                            &q.body,
                            if columns == 0 { 4 } else { columns },
                            &range,
                            first,
                            true,
                        );
                        body.push_str(&inner);
                    }
                    _ => {
                        let inner = w.shared_choice(&q.body, columns, &range, first, true);
                        body.push_str(&inner);
                    }
                }
                w.number += taken;
            } else {
                let n = w.number;
                let label = w.question_label(n);
                w.number += 1;
                let show_score = score > 0.0
                    && (matches!(base, "solution" | "essay" | "group") || uniform.is_none());
                let score_text = if show_score {
                    format!("（{} 分）", num(score))
                } else {
                    String::new()
                };
                w.lead = Some(score_text);
                let mut inner = w.body(&q.body, qtype, &label);
                if let Some(lead) = w.lead.take() {
                    inner.insert_str(0, &lead);
                }
                // 短题（选择、判断、填空）整题不拆到两栏、两页
                let (open, close) = if matches!(base, "choice" | "judge" | "fill") {
                    ("\\begin{psnobreak}", "\\end{psnobreak}")
                } else {
                    ("", "")
                };
                body.push_str(&format!(
                    "{open}\\begin{{psq}}{{{label}}}{inner}\\end{{psq}}{close}\n"
                ));
            }
            max_number = max_number.max(w.number - 1);
        }
    }

    // ---------- 卷尾答案 ----------
    let mut tail = String::new();
    if w.end_answers && !w.ends.is_empty() {
        let head = "\\pstitle{参考答案与解析}";
        if t.columns == 2 {
            tail.push_str(&format!("\\twocolumn[{{{head}\\vspace{{6pt}}}}]\n"));
        } else {
            tail.push_str(&format!("\\clearpage\n{head}\\vspace{{6pt}}\n"));
        }
        // 标签有长有短（17.、17.(1)），按最长的留宽度
        let widest = w
            .ends
            .iter()
            .map(|(l, _)| l.clone())
            .max_by_key(|l| l.chars().count())
            .unwrap_or_default();
        tail.push_str(&format!(
            "\\begin{{pslist}}{{{widest}\\hspace{{0.35em}}}}\n"
        ));
        for (label, answers) in &w.ends {
            tail.push_str(&format!("\\item[{label}] "));
            for (l, a) in answers {
                tail.push_str(&format!("\\psendans{{{l}}}{{{a}}}"));
            }
            tail.push_str("\\vspace{0.4em}\n");
        }
        tail.push_str("\\end{pslist}\n");
    }

    // ---------- 卷头 ----------
    let o = &src.paper.overrides;
    let mut head = format!("\\pstitle{{{}}}\n", escape(&src.paper.title));
    let subtitle = s(o, "subtitle").trim();
    if !subtitle.is_empty() {
        head.push_str(&format!("\\pssubtitle{{{}}}\n", escape(subtitle)));
    }
    let mut info = Vec::new();
    if let Some(d) = o
        .get("duration")
        .and_then(Value::as_f64)
        .filter(|d| *d > 0.0)
    {
        info.push(format!("考试时间：{} 分钟", num(d)));
    }
    if total > 0.0 && o.get("show_total").and_then(Value::as_bool) != Some(false) {
        info.push(format!("满分：{} 分", num(total)));
    }
    if !info.is_empty() {
        head.push_str(&format!("\\pssubtitle{{{}}}\n", info.join("\\qquad ")));
    }
    if teacher {
        head.push_str("\\pssubtitle{\\color{psred}教师版（含答案与解析）}\n");
    } else if t.student_info {
        head.push_str("\\psstudentinfo\n");
    }
    head.push_str("\\vspace{12pt}\n");
    let header = if !t.header {
        String::new()
    } else if t.columns == 2 {
        format!("\\twocolumn[{{{head}}}]\n")
    } else {
        head
    };

    let widest = w.question_label(max_number.max(9));
    let mut tex = preamble(t, w.grid);
    tex.push_str(&format!(
        "\\begin{{document}}\n\\settowidth\\psqw{{{widest}\\hspace{{0.35em}}}}\n"
    ));
    tex.push_str(&header);
    tex.push_str(&body);
    tex.push_str(&tail);
    tex.push_str("\\end{document}\n");
    Built {
        tex,
        figures: w.used,
    }
}

/// 纸张尺寸（毫米）
fn paper_size(name: &str) -> (f64, f64) {
    match name {
        "A3" => (297.0, 420.0),
        "B5" => (176.0, 250.0),
        "16K" => (185.0, 260.0),
        "8K" => (260.0, 370.0),
        _ => (210.0, 297.0),
    }
}

fn font_name(name: &str) -> String {
    name.chars()
        .filter(|c| !matches!(c, '{' | '}' | '\\' | '%' | '#' | '$' | '&' | '^' | '~'))
        .collect()
}

/// 导言区：版面、字体、字号，以及排题目用的宏
fn preamble(t: &PaperTemplate, grid: bool) -> String {
    let (mut w, mut h) = paper_size(&t.paper);
    if t.landscape {
        std::mem::swap(&mut w, &mut h);
    }
    let [top, right, bottom, left] = t.margins;
    let size = |pt: f64| format!("\\fontsize{{{pt}bp}}{{{:.2}bp}}\\selectfont", pt * 1.2);
    let mut out = String::new();
    out.push_str(&format!(
        "% 由 PaperSmith 生成。用 XeLaTeX 编译。\n\\documentclass[UTF8{}]{{ctexart}}\n",
        if t.columns == 2 { ",twocolumn" } else { "" }
    ));
    out.push_str(&format!(
        "\\usepackage[paperwidth={w}mm,paperheight={h}mm,top={top}mm,right={right}mm,bottom={bottom}mm,left={left}mm,columnsep={}mm,footskip=8mm,headheight=14pt]{{geometry}}\n",
        t.column_sep
    ));
    out.push_str("\\usepackage{amsmath,amssymb,mathtools,bm,graphicx,xcolor,calc,cancel,enumitem,fancyhdr,lastpage}\n\\usepackage[version=4]{mhchem}\n");
    if grid {
        out.push_str("\\usepackage{tikz}\n");
    }
    if !t.font_latin.trim().is_empty() {
        out.push_str(&format!("\\setmainfont{{{}}}\n", font_name(&t.font_latin)));
    }
    if !t.font_cn.trim().is_empty() {
        out.push_str(&format!(
            "\\setCJKmainfont[AutoFakeBold=2.5]{{{}}}\n",
            font_name(&t.font_cn)
        ));
    }
    if !t.font_cn_heading.trim().is_empty() {
        out.push_str(&format!(
            "\\setCJKfamilyfont{{psheading}}[AutoFakeBold=2.5]{{{}}}\n\\newcommand\\psheadingfamily{{\\CJKfamily{{psheading}}}}\n",
            font_name(&t.font_cn_heading)
        ));
    } else {
        out.push_str("\\newcommand\\psheadingfamily{}\n");
    }
    let footer = escape(&t.page_number)
        .replace("\\{p\\}", "\\thepage{}")
        .replace("\\{t\\}", "\\pageref{LastPage}");
    out.push_str(&format!(
        r#"\makeatletter
\renewcommand\normalsize{{\@setfontsize\normalsize{{{body}bp}}{{{body_skip:.2}bp}}}}
\makeatother
\linespread{{{spread}}}
\setlength\columnseprule{{{rule}}}
\setlength\parindent{{0pt}}
\setlength\parskip{{0pt}}
\setlength\emergencystretch{{3em}}
\setlength\lineskiplimit{{2pt}}\setlength\lineskip{{3pt}}
\xeCJKDeclareCharClass{{CJK}}{{"2460->"24FF,"2160->"217F,"2103,"25A0->"25FF,"2605,"2606}}
\raggedbottom
\definecolor{{psred}}{{HTML}}{{A43F2B}}
\pagestyle{{fancy}}\fancyhf{{}}\renewcommand\headrulewidth{{0pt}}
\cfoot{{\fontsize{{9bp}}{{11bp}}\selectfont {footer}}}
\fancypagestyle{{plain}}{{\fancyhf{{}}\renewcommand\headrulewidth{{0pt}}\cfoot{{\fontsize{{9bp}}{{11bp}}\selectfont {footer}}}}}
\newcommand\pstitlesize{{{title}}}
\newcommand\pssectionsize{{{section}}}
\newcommand\psanswersize{{{answer}}}
\newcommand\pscaptionsize{{{caption}}}
"#,
        body = t.size_body,
        body_skip = t.size_body * 1.2,
        spread = t.line_spread,
        rule = if t.column_rule && t.columns == 2 { "0.4pt" } else { "0pt" },
        title = size(t.size_title),
        section = size(t.size_section),
        answer = size(t.size_answer),
        caption = size((t.size_body * 0.86 * 10.0).round() / 10.0),
    ));
    out.push_str(MACROS);
    out
}

/// 排题目用的宏
const MACROS: &str = r"% ---------- PaperSmith 的排版宏 ----------
% 和预览（index.html 里 MathJax 的 macros）一致的宏
\providecommand\R{\mathbb{R}}\providecommand\N{\mathbb{N}}\providecommand\Z{\mathbb{Z}}\providecommand\Q{\mathbb{Q}}\providecommand\C{\mathbb{C}}
\providecommand\vv[1]{\overrightarrow{#1}}\providecommand\overarc[1]{\overset{\frown}{#1}}\providecommand\degree{{}^{\circ}}
\makeatletter
\newlength\psqw \newlength\pstmp \newlength\psoptmax \newlength\psoptw \newlength\psblankw
\newlength\psoptindent \setlength\psoptindent{1em}
\newlength\psfigsep \setlength\psfigsep{1.2em}
\newcount\pscols \newcount\pscol \newcount\psrow
\newcommand\psparskip{\vspace{0.25em}}
\newcommand\psqgap{\par\vspace{0.6em}}
\newcommand\pstitle[1]{\par\begin{center}{\pstitlesize\psheadingfamily\bfseries #1\par}\end{center}\vspace{-4pt}}
\newcommand\pssubtitle[1]{{\centering #1\par}}
\newcommand\psstudentinfo{\par\vspace{4pt}{\centering 姓名：\underline{\hspace{6em}}\quad 班级：\underline{\hspace{5em}}\quad 考号：\underline{\hspace{6em}}\par}}
\newcommand\pssection[2]{\par\addvspace{10pt}{\pssectionsize\psheadingfamily\bfseries #1}\ifx\relax#2\relax\else：#2\fi\par\addvspace{4pt}}
% 空：至少 5em 宽，内容长了就跟着变长
\newcommand\psblank[1]{\settowidth\psblankw{#1}\addtolength\psblankw{1em}\ifdim\psblankw<5em\setlength\psblankw{5em}\fi\underline{\makebox[\psblankw]{#1}}}
\newenvironment{psnobreak}{\par\noindent\begin{minipage}{\linewidth}}{\end{minipage}\par}
\newcommand\psstartblock{\if@inlabel\leavevmode\else\par\noindent\fi}
\newcommand\psbracket{\hfill（\hspace{2em}）}
% 列表：题号、小问、命题。#1 左边多缩进多少，#2 最宽的标签
\newenvironment{pslist}[2][0pt]{\settowidth\pstmp{#2}\begin{list}{}{\setlength\labelwidth{\pstmp}\setlength\leftmargin{\dimexpr\pstmp+#1\relax}\setlength\labelsep{0pt}\setlength\itemindent{0pt}\setlength\itemsep{0pt}\setlength\parsep{0pt}\setlength\topsep{0pt}\setlength\partopsep{0pt}\setlength\listparindent{0pt}\renewcommand\makelabel[1]{##1\hfil}}}{\end{list}}
\newenvironment{psq}[1]{\begin{list}{}{\setlength\labelwidth{\psqw}\setlength\leftmargin{\psqw}\setlength\labelsep{0pt}\setlength\itemindent{0pt}\setlength\itemsep{0pt}\setlength\parsep{0pt}\setlength\topsep{0pt}\setlength\partopsep{0pt}\setlength\listparindent{0pt}\renewcommand\makelabel[1]{##1\hfil}}\item[#1]}{\end{list}}
% 答案
\newcommand\psans[2]{\par\vspace{2pt}{\psanswersize\color{psred}\textbf{【#1】}#2\par}}
\newcommand\psendans[2]{{\textbf{【#1】}#2\par}}
\newcommand\psspace[1]{\par\vspace{#1\baselineskip}}
\newcommand\psrules[1]{\par\psrow=0 \loop\ifnum\psrow<#1 \advance\psrow by 1 \vspace{0.7em}\noindent\rule{\linewidth}{0.4pt}\par\repeat}
\newcommand\psessaygrid[1]{\par\vspace{4pt}\setlength\pstmp{\dimexpr\linewidth/20\relax}\psrow=0 \loop\ifnum\psrow<#1 \advance\psrow by 1 \noindent\begin{tikzpicture}[x=\pstmp,y=\pstmp,line width=0.4pt]\foreach\x in {0,...,20}{\draw(\x,0)--(\x,1);}\draw(0,0)--(20,0);\ifnum\psrow=1 \draw(0,1)--(20,1);\fi\end{tikzpicture}\par\nointerlineskip\repeat\vspace{4pt}}
% 配图：#1 占所在格子的比例，#2 文件，#3 图注
\newcommand\psfig[3]{\begin{minipage}[b]{#1\linewidth}\centering\includegraphics[width=\linewidth]{figures/#2}\ifx\relax#3\relax\else\par\vspace{2pt}{\pscaptionsize #3\par}\fi\end{minipage}}
\newcommand\psmissing[2]{\begin{minipage}[b]{#1\linewidth}\centering\fbox{\parbox{0.8\linewidth}{\centering\vspace{1em}［图片缺失］\vspace{1em}}}\ifx\relax#2\relax\else\par{\pscaptionsize #2\par}\fi\end{minipage}}
\newcommand\psinlinefig[1]{\raisebox{-0.3\height}{\includegraphics[height=1.6em]{figures/#1}}}
% 选项：先量最长的选项，再决定排几列（#1 选项个数是 4 的倍数，#2 指定的列数，0 是自动）
\newcommand\psoptmeasure[3]{\settowidth\pstmp{#1\ #2}\ifdim\pstmp>\psoptmax\setlength\psoptmax{\pstmp}\fi}
\newcommand\psoptlayout[3]{\ifnum\pscol=0 \if@inlabel\leavevmode\else\par\noindent\hspace*{\psoptindent}\fi\fi\begin{minipage}[t]{\psoptw}\leavevmode\settowidth\pstmp{#1\ }\hangindent=\pstmp\hangafter=1 #1\ #2#3\end{minipage}\advance\pscol by 1 \ifnum\pscol=\pscols \pscol=0 \fi}
\newcommand\psoptions[3]{\begingroup\if@inlabel\setlength\psoptindent{0pt}\else\par\fi\setlength\psoptmax{0pt}\let\psopt\psoptmeasure #3%
  \ifnum#2>0 \pscols=#2 \else
    \setlength\pstmp{\linewidth-\psoptindent}\pscols=1
    \ifdim\dimexpr\psoptmax+1.5em\relax<\dimexpr\pstmp/2\relax \pscols=2 \fi
    \ifnum#1=1 \ifdim\dimexpr\psoptmax+1.5em\relax<\dimexpr\pstmp/4\relax \pscols=4 \fi\fi
  \fi
  \setlength\psoptw{\dimexpr(\linewidth-\psoptindent)/\pscols\relax}\pscol=0 \let\psopt\psoptlayout #3\par\endgroup}
\makeatother
% ---------- 宏到这里 ----------
";
