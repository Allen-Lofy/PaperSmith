//! 导出试卷（plan.md 5.4、5.5）：生成 LaTeX 源码，用电脑上的 XeLaTeX 编译成 PDF。
//!
//! 分两步：`prepare` 在题库锁里读数据、生成源码、把配图转好放进临时文件夹（很快）；
//! `compile` 不占着题库，在后台线程里跑 XeLaTeX（几秒）。成品放进题库的 exports/ 文件夹。

pub mod markdown;
pub mod paper;

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use serde::Serialize;

use crate::library::templates::effective_template;
use crate::library::{Library, LibraryError, Question};
use crate::render::{self, RenderError, TexTools};

#[derive(Debug, thiserror::Error)]
pub enum ExportError {
    #[error("{0}")]
    Library(#[from] LibraryError),
    #[error(
        "这台电脑上没有找到 XeLaTeX，装了 TeX Live 或 MacTeX 后就能导出 PDF；也可以先导出 LaTeX 源码"
    )]
    NoTex,
    #[error("{0}")]
    Compile(String),
    #[error("{0}")]
    Render(#[from] RenderError),
    #[error("读写文件出错：{0}")]
    Io(#[from] std::io::Error),
    #[error("配图 {0} 转换失败：{1}")]
    Figure(String, String),
}

pub type Result<T> = std::result::Result<T, ExportError>;

/// 准备好、等着编译的一份试卷
pub struct Prepared {
    pub dir: tempfile::TempDir,
    pub title: String,
    pub teacher: bool,
    /// 题库的 exports 文件夹
    pub exports: PathBuf,
}

#[derive(Debug, Clone, Serialize)]
pub struct Exported {
    /// 生成的文件（PDF，或 LaTeX 源码文件夹）
    pub path: String,
    pub pages: Option<u32>,
}

fn version_name(teacher: bool) -> &'static str {
    if teacher { "教师版" } else { "学生版" }
}

/// 文件名里不能用的字符换掉
fn safe_name(title: &str) -> String {
    let name: String = title
        .trim()
        .chars()
        .map(|c| {
            if matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') || c.is_control() {
                '_'
            } else {
                c
            }
        })
        .collect();
    let name = name.trim_matches('.').trim().to_string();
    if name.is_empty() {
        "未命名试卷".into()
    } else {
        name.chars().take(60).collect()
    }
}

/// 读试卷、生成 LaTeX、转好配图，放进一个临时文件夹（main.tex + figures/）
pub fn prepare(lib: &Library, paper_id: i64, teacher: bool) -> Result<Prepared> {
    let paper = lib.get_paper(paper_id)?;
    let base = lib
        .paper_template(paper.template_id.as_deref().unwrap_or("standard"))
        .or_else(|_| lib.paper_template("standard"))?;
    let template = effective_template(&base, &paper.overrides)?;
    let mut questions: HashMap<i64, Question> = HashMap::new();
    for s in &paper.sections {
        for it in &s.items {
            questions.insert(it.question_id, lib.get_question(it.question_id)?);
        }
    }
    let types = lib.question_types();
    let mut assets = HashMap::new();
    for q in questions.values() {
        let mut keys = Vec::new();
        crate::library::assets::collect_refs(&q.body, &mut keys);
        for key in keys {
            if let Some(a) = lib.asset(&key)?
                && lib.asset_path(&a.display).is_some_and(|p| p.is_file())
            {
                assets.insert(key, a);
            }
        }
    }
    let built = paper::build(
        &paper::Source {
            paper: &paper,
            template: &template,
            questions: &questions,
            types: &types,
            assets: &assets,
        },
        teacher,
    );
    let dir = tempfile::tempdir()?;
    std::fs::write(dir.path().join("main.tex"), &built.tex)?;
    let figures = dir.path().join("figures");
    std::fs::create_dir_all(&figures)?;
    for key in &built.figures {
        let a = &assets[key];
        let src = lib.asset_path(&a.display).expect("上面检查过");
        convert_figure(&src, &figures.join(paper::figure_file(key)))
            .map_err(|e| ExportError::Figure(key.clone(), e))?;
    }
    Ok(Prepared {
        dir,
        title: paper.title,
        teacher,
        exports: lib.root().join("exports"),
    })
}

fn fontdb() -> Arc<svg2pdf::usvg::fontdb::Database> {
    static DB: OnceLock<Arc<svg2pdf::usvg::fontdb::Database>> = OnceLock::new();
    DB.get_or_init(|| {
        let mut db = svg2pdf::usvg::fontdb::Database::new();
        db.load_system_fonts();
        Arc::new(db)
    })
    .clone()
}

/// SVG（含 TikZ 编译出的）转成矢量 PDF，GIF、WebP 转成 PNG，PNG、JPG 直接复制
fn convert_figure(src: &Path, dst: &Path) -> std::result::Result<(), String> {
    let ext = src.extension().and_then(|e| e.to_str()).unwrap_or("");
    match ext {
        "svg" => {
            let data = std::fs::read(src).map_err(|e| e.to_string())?;
            let mut opt = svg2pdf::usvg::Options {
                fontdb: fontdb(),
                ..Default::default()
            };
            opt.resources_dir = src.parent().map(Path::to_path_buf);
            let tree = svg2pdf::usvg::Tree::from_data(&data, &opt).map_err(|e| e.to_string())?;
            let pdf = svg2pdf::to_pdf(
                &tree,
                svg2pdf::ConversionOptions::default(),
                svg2pdf::PageOptions::default(),
            )
            .map_err(|e| e.to_string())?;
            std::fs::write(dst, pdf).map_err(|e| e.to_string())
        }
        "gif" | "webp" => {
            let img = image::open(src).map_err(|e| e.to_string())?;
            img.save_with_format(dst, image::ImageFormat::Png)
                .map_err(|e| e.to_string())
        }
        _ => std::fs::copy(src, dst)
            .map(|_| ())
            .map_err(|e| e.to_string()),
    }
}

/// 编译出错时，从日志里找出错的那一行，再往前找它属于哪一题
fn explain(log: &str, tex: &str) -> String {
    // 字体找不到
    if let Some(line) = log
        .lines()
        .find(|l| l.contains("cannot be found") || l.contains("not found"))
        && let Some(font) = line.split('"').nth(1)
    {
        return format!("这台电脑上没有字体“{font}”，请在版式里换一个字体");
    }
    let lines: Vec<&str> = log.lines().collect();
    let Some(i) = lines
        .iter()
        .position(|l| l.starts_with("! ") || l.contains(".tex:") && l.contains(": "))
    else {
        return "编译失败，没有生成 PDF".into();
    };
    // -file-line-error 的格式：./main.tex:123: Undefined control sequence.
    let (line_no, msg) = match lines[i].strip_prefix("! ") {
        Some(m) => {
            let at = lines[i..]
                .iter()
                .take(10)
                .find_map(|l| l.strip_prefix("l."))
                .and_then(|l| l.split_whitespace().next()?.parse::<usize>().ok());
            (at, m.to_string())
        }
        None => {
            let mut parts = lines[i].splitn(3, ':');
            let _file = parts.next();
            let n = parts.next().and_then(|n| n.trim().parse().ok());
            (n, parts.next().unwrap_or("").trim().to_string())
        }
    };
    let context = lines[i..]
        .iter()
        .take(12)
        .find(|l| l.starts_with("l."))
        .copied()
        .unwrap_or("");
    let mut out = if msg.contains("Undefined control sequence") {
        // 出错的命令：l.164 那一行里最后一个 \命令
        let cmd = context
            .rsplit('\\')
            .next()
            .map(|t| {
                t.chars()
                    .take_while(char::is_ascii_alphabetic)
                    .collect::<String>()
            })
            .filter(|c| !c.is_empty());
        match cmd {
            Some(c) => format!("有 LaTeX 不认识的命令 \\{c}"),
            None => "有 LaTeX 不认识的命令".to_string(),
        }
    } else {
        let at = context.split_once(' ').map_or("", |(_, t)| t).trim();
        if at.is_empty() {
            format!("LaTeX 报错：{msg}")
        } else {
            format!("LaTeX 报错：{msg}（在“{at}”附近）")
        }
    };
    if let Some(n) = line_no {
        let marker = tex
            .lines()
            .take(n)
            .filter(|l| l.starts_with("% 题 ") || l.starts_with("% ===== "))
            .last();
        if let Some(m) = marker.and_then(|m| m.strip_prefix("% 题 ")) {
            let (no, rest) = m.split_once('（').unwrap_or((m, ""));
            out = format!(
                "第 {no} 题{}{out}",
                if rest.is_empty() {
                    String::new()
                } else {
                    format!("（{rest}")
                }
            );
        }
    }
    out
}

fn compile_in(tools: &TexTools, dir: &Path) -> Result<PathBuf> {
    let xelatex = tools.xelatex.clone().ok_or(ExportError::NoTex)?;
    let tex = std::fs::read_to_string(dir.join("main.tex"))?;
    // 页码要“共几页”时得编译两遍
    let runs = if tex.contains("LastPage") { 2 } else { 1 };
    for _ in 0..runs {
        let mut cmd = Command::new(&xelatex);
        cmd.args([
            "-interaction=nonstopmode",
            "-halt-on-error",
            "-no-shell-escape",
            "-file-line-error",
            "main.tex",
        ]);
        let status = render::run_for(cmd, dir, Duration::from_secs(150))?;
        if !status.success() {
            let log = std::fs::read_to_string(dir.join("main.log")).unwrap_or_default();
            return Err(ExportError::Compile(explain(&log, &tex)));
        }
    }
    let pdf = dir.join("main.pdf");
    if !pdf.is_file() {
        return Err(ExportError::Compile("编译结束了，但没有生成 PDF".into()));
    }
    Ok(pdf)
}

/// 页数：XeLaTeX 日志最后一行“Output written on main.pdf (3 pages, …)”
fn count_pages(dir: &Path) -> Option<u32> {
    let log = std::fs::read_to_string(dir.join("main.log")).ok()?;
    let line = log
        .lines()
        .rev()
        .find(|l| l.starts_with("Output written on"))?;
    line.split('(')
        .nth(1)?
        .split_whitespace()
        .next()?
        .parse()
        .ok()
}

/// 编译成 PDF，放到 exports/<试卷名>/<试卷名>（学生版）.pdf
pub fn compile(tools: Option<&TexTools>, job: &Prepared) -> Result<Exported> {
    let tools = tools.ok_or(ExportError::NoTex)?;
    let pdf = compile_in(tools, job.dir.path())?;
    let folder = job.exports.join(safe_name(&job.title));
    std::fs::create_dir_all(&folder)?;
    let target = folder.join(format!(
        "{}（{}）.pdf",
        safe_name(&job.title),
        version_name(job.teacher)
    ));
    std::fs::copy(&pdf, &target)?;
    Ok(Exported {
        pages: count_pages(job.dir.path()),
        path: target.display().to_string(),
    })
}

/// 只要 LaTeX 源码：main.tex + figures/ 复制到 exports/<试卷名>/<试卷名>（学生版）-LaTeX/
pub fn save_source(job: &Prepared) -> Result<Exported> {
    let folder = job.exports.join(safe_name(&job.title)).join(format!(
        "{}（{}）-LaTeX",
        safe_name(&job.title),
        version_name(job.teacher)
    ));
    if folder.exists() {
        std::fs::remove_dir_all(&folder)?;
    }
    std::fs::create_dir_all(folder.join("figures"))?;
    std::fs::copy(job.dir.path().join("main.tex"), folder.join("main.tex"))?;
    for e in std::fs::read_dir(job.dir.path().join("figures"))?.flatten() {
        std::fs::copy(e.path(), folder.join("figures").join(e.file_name()))?;
    }
    Ok(Exported {
        path: folder.display().to_string(),
        pages: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::library::questions::tests::sample;
    use crate::library::{Paper, PaperItem, PaperSection};
    use serde_json::json;

    fn item(id: i64, score: f64) -> PaperItem {
        PaperItem {
            question_id: id,
            score: json!({ "total": score }),
            figure_overrides: None,
        }
    }

    /// 建一个临时题库，放几种题，组一份卷
    fn library_with_paper() -> (tempfile::TempDir, Library, i64) {
        let dir = tempfile::tempdir().unwrap();
        let mut lib = Library::open(dir.path()).unwrap();
        let svg = br#"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect x="5" y="5" width="110" height="70" fill="none" stroke="black"/><text x="20" y="45">A</text></svg>"#;
        let fig = lib.import_asset(svg).unwrap();

        let mut q1 = sample("已知集合 $A=\\{x\\mid x^2-1=0\\}$，则（　　）");
        q1.body = json!({"kind": "choice", "stem": "已知集合 $A=\\{x\\mid x^2-1=0\\}$，则（　　）",
            "options": [{"label": "A", "text": "$1\\in A$"}, {"label": "B", "text": "$-1\\notin A$"},
                        {"label": "C", "text": "$\\varnothing=A$"}, {"label": "D", "text": "$A\\subseteq\\varnothing$"}],
            "answer": ["A"], "solution": "解方程得 $x=\\pm1$。",
            "figures": [{"asset": fig.key, "width": 0.3, "caption": "图 1", "wrap": "right", "at": 0}]});
        let q1 = lib.save_question(q1).unwrap();

        let mut q2 = sample("填空");
        q2.type_id = "fill".into();
        q2.body = json!({"kind": "fill", "stem": "函数 $y=\\log_2 x$ 的定义域是 {{blank:1}}，100% & #1。", "blanks": [{"answer": "$(0,+\\infty)$"}]});
        let q2 = lib.save_question(q2).unwrap();

        let mut q3 = sample("解答");
        q3.type_id = "solution".into();
        q3.body = json!({"kind": "solution", "stem": "如图，在 △ABC 中，∠A=60°。\n\n第二段文字。",
            "parts": [{"stem": "求 $\\sin B$；", "answer": "$\\frac{\\sqrt3}{2}$"}, {"stem": "求面积。", "parts": [{"stem": "小小问"}]}],
            "figures": [{"asset": fig.key, "width": 0.25}, {"asset": fig.key, "width": 0.25, "align": "left"}]});
        let q3 = lib.save_question(q3).unwrap();

        let paper = lib
            .save_paper(Paper {
                id: None,
                uuid: None,
                title: "测试卷：集合与函数".into(),
                template_id: Some("standard".into()),
                overrides: json!({"subtitle": "高一数学", "duration": 120}),
                sections: vec![
                    PaperSection {
                        id: None,
                        title: "单项选择题".into(),
                        note: None,
                        items: vec![item(q1.id.unwrap(), 5.0)],
                    },
                    PaperSection {
                        id: None,
                        title: "填空题".into(),
                        note: None,
                        items: vec![item(q2.id.unwrap(), 5.0)],
                    },
                    PaperSection {
                        id: None,
                        title: "解答题".into(),
                        note: None,
                        items: vec![item(q3.id.unwrap(), 12.0)],
                    },
                ],
                created_at: None,
                updated_at: None,
            })
            .unwrap();
        (dir, lib, paper.id.unwrap())
    }

    #[test]
    fn builds_latex_and_converts_figures() {
        let (_dir, lib, id) = library_with_paper();
        let job = prepare(&lib, id, false).unwrap();
        let tex = std::fs::read_to_string(job.dir.path().join("main.tex")).unwrap();
        assert!(tex.contains("\\pssection{一、单项选择题}{本题共 1 小题，每小题 5 分，共 5 分。在每小题给出的四个选项中，只有一项是符合题目要求的。}"), "{tex}");
        assert!(tex.contains("满分：22 分") && tex.contains("考试时间：120 分钟"));
        assert!(tex.contains("\\psopt{A.}{$1\\in A$}"));
        assert!(tex.contains("100\\% \\& \\#1"));
        assert!(tex.contains("\\triangle ABC") || tex.contains("△ABC"));
        assert!(!tex.contains("psred}\\textbf{A.}"), "学生版不标答案");
        assert!(tex.contains("\\psspace{8}"), "解答题留空");
        let figs: Vec<_> = std::fs::read_dir(job.dir.path().join("figures"))
            .unwrap()
            .flatten()
            .collect();
        assert_eq!(figs.len(), 1);
        assert!(std::fs::read(figs[0].path()).unwrap().starts_with(b"%PDF"));

        let teacher = prepare(&lib, id, true).unwrap();
        let tex = std::fs::read_to_string(teacher.dir.path().join("main.tex")).unwrap();
        assert!(
            tex.contains("\\psans{答案}{A}") && tex.contains("{\\color{psred}$(0,+\\infty)$}"),
            "{tex}"
        );
        assert!(tex.contains("教师版"));
    }

    #[test]
    fn explains_errors_with_question_number() {
        let tex = "a\n% 题 3（题库编号 7）\n\\begin{psq}{3.}\n$\\foo$\n";
        let log = "./main.tex:4: Undefined control sequence.\nl.4 $\\foo\n";
        let msg = explain(log, tex);
        assert_eq!(msg, "第 3 题（题库编号 7）有 LaTeX 不认识的命令 \\foo");
        assert!(
            explain(
                "! Package fontspec Error: The font \"Foo Sans\" cannot be found.",
                ""
            )
            .contains("Foo Sans")
        );
    }

    /// 真的用 XeLaTeX 编译一遍（电脑上没有 TeX 就跳过）
    #[test]
    fn compiles_pdf_when_tex_is_installed() {
        let Some(tools) = render::find_tools().filter(|t| t.xelatex.is_some()) else {
            eprintln!("没有 XeLaTeX，跳过");
            return;
        };
        let (_dir, mut lib, id) = library_with_paper();
        for teacher in [false, true] {
            let job = prepare(&lib, id, teacher).unwrap();
            let out = compile(Some(&tools), &job).unwrap_or_else(|e| {
                let tex = std::fs::read_to_string(job.dir.path().join("main.tex")).unwrap();
                panic!("{e}\n{tex}")
            });
            assert!(out.path.ends_with(if teacher {
                "（教师版）.pdf"
            } else {
                "（学生版）.pdf"
            }));
            assert!(out.pages.unwrap_or(0) >= 1);
        }
        // A3 双栏、答案在卷尾
        let mut paper = lib.get_paper(id).unwrap();
        paper.template_id = Some("gaokao".into());
        lib.save_paper(paper).unwrap();
        let job = prepare(&lib, id, true).unwrap();
        compile(Some(&tools), &job).unwrap();
        let src = save_source(&job).unwrap();
        assert!(Path::new(&src.path).join("main.tex").is_file());
    }
}
