//! TikZ → SVG（plan.md 5.2）：用电脑上已装的 TeX 编译，再用 dvisvgm 转成 SVG。
//!
//! - 有汉字时用 xelatex + ctex，否则用 latex（快很多）。
//! - 关掉 shell-escape（`\write18`），读写文件限制在临时目录里，超时就停（plan.md 5.10 的安全要求）。
//! - 结果由题库按源码哈希缓存（Library::store_tikz），同样的代码不会重复编译。

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const TIMEOUT: Duration = Duration::from_secs(40);

#[derive(Debug, thiserror::Error)]
pub enum RenderError {
    #[error(
        "这台电脑上没有找到 TeX（需要 latex 和 dvisvgm），装了 TeX Live 或 MacTeX 后就能编译 TikZ"
    )]
    NoTex,
    #[error("TikZ 代码是空的")]
    Empty,
    #[error("编译出错：{0}")]
    Compile(String),
    #[error("编译超过 {0} 秒，停下了")]
    Timeout(u64),
    #[error("编译时读写文件出错：{0}")]
    Io(#[from] std::io::Error),
}

#[derive(Debug, Clone)]
pub struct TexTools {
    pub latex: PathBuf,
    pub xelatex: Option<PathBuf>,
    pub dvisvgm: PathBuf,
}

fn exe(name: &str) -> String {
    if cfg!(windows) {
        format!("{name}.exe")
    } else {
        name.to_string()
    }
}

/// 找 TeX：先看 PATH，再看常见的安装位置（从访达打开的程序拿不到终端里的 PATH）
pub fn find_tools() -> Option<TexTools> {
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).collect())
        .unwrap_or_default();
    dirs.push("/Library/TeX/texbin".into());
    dirs.push("/opt/homebrew/bin".into());
    dirs.push("/usr/local/bin".into());
    dirs.push("/usr/bin".into());
    // TeX Live 默认装在 /usr/local/texlive/<年份>/bin/<平台>
    for root in ["/usr/local/texlive", "C:\\texlive"] {
        if let Ok(years) = std::fs::read_dir(root) {
            let mut years: Vec<PathBuf> = years.flatten().map(|e| e.path()).collect();
            years.sort();
            for year in years.into_iter().rev() {
                if let Ok(plats) = std::fs::read_dir(year.join("bin")) {
                    dirs.extend(plats.flatten().map(|e| e.path()));
                }
            }
        }
    }
    let find = |name: &str| dirs.iter().map(|d| d.join(exe(name))).find(|p| p.is_file());
    Some(TexTools {
        latex: find("latex")?,
        xelatex: find("xelatex"),
        dvisvgm: find("dvisvgm")?,
    })
}

fn has_cjk(s: &str) -> bool {
    s.chars()
        .any(|c| matches!(c as u32, 0x3000..=0x9FFF | 0xFF00..=0xFFEF))
}

/// 拼成完整的 standalone 文档。代码开头的 \usepackage、\usetikzlibrary、\pgfplotsset 放进导言区；
/// 没写 tikzpicture 环境的自动包上。
pub fn document(code: &str, cjk: bool) -> String {
    let mut preamble = String::new();
    let mut body = String::new();
    for line in code.lines() {
        let t = line.trim_start();
        if t.starts_with("\\usepackage")
            || t.starts_with("\\usetikzlibrary")
            || t.starts_with("\\pgfplotsset")
        {
            preamble.push_str(line);
            preamble.push('\n');
        } else {
            body.push_str(line);
            body.push('\n');
        }
    }
    if !body.contains("\\begin{tikzpicture}") {
        body = format!("\\begin{{tikzpicture}}\n{body}\\end{{tikzpicture}}\n");
    }
    // 必须用 pgf 的 dvisvgm 驱动：默认的 dvips 驱动把线条写成 PostScript，dvisvgm 不装 Ghostscript 就转不了
    format!(
        "\\def\\pgfsysdriver{{pgfsys-dvisvgm.def}}\n\\documentclass[tikz,border=2pt]{{standalone}}\n{cjk}\\usepackage{{amsmath,amssymb}}\n\
         \\usetikzlibrary{{arrows.meta,calc,angles,quotes,intersections,patterns,positioning,decorations.markings}}\n\
         {preamble}\\begin{{document}}\n{body}\\end{{document}}\n",
        cjk = if cjk {
            "\\usepackage[UTF8]{ctex}\n"
        } else {
            ""
        },
    )
}

/// 从 TeX 日志里挑出错误：以“! ”开头的行和它后面指出位置的“l.行号”
pub(crate) fn log_error(log: &str) -> String {
    let lines: Vec<&str> = log.lines().collect();
    let Some(i) = lines.iter().position(|l| l.starts_with("! ")) else {
        return "没有生成图，请检查代码".into();
    };
    let mut msg = lines[i][2..].trim().to_string();
    if let Some(at) = lines[i..].iter().take(8).find(|l| l.starts_with("l.")) {
        msg.push_str(&format!("（{}）", at.trim()));
    }
    msg
}

pub(crate) fn run(cmd: Command, dir: &Path) -> Result<std::process::ExitStatus, RenderError> {
    run_for(cmd, dir, TIMEOUT)
}

pub(crate) fn run_for(
    mut cmd: Command,
    dir: &Path,
    timeout: Duration,
) -> Result<std::process::ExitStatus, RenderError> {
    let mut child = cmd
        .current_dir(dir)
        .env("openout_any", "p")
        .env("openin_any", "p")
        .env("shell_escape", "f")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    let start = Instant::now();
    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(status);
        }
        if start.elapsed() > timeout {
            let _ = child.kill();
            let _ = child.wait();
            return Err(RenderError::Timeout(timeout.as_secs()));
        }
        std::thread::sleep(Duration::from_millis(30));
    }
}

/// 编译 TikZ 代码，返回 SVG 文本
pub fn compile_tikz(tools: &TexTools, code: &str) -> Result<String, RenderError> {
    if code.trim().is_empty() {
        return Err(RenderError::Empty);
    }
    let dir = tempfile::tempdir()?;
    let cjk = has_cjk(code) && tools.xelatex.is_some();
    std::fs::write(dir.path().join("fig.tex"), document(code, cjk))?;

    let (engine, dvi) = if cjk {
        (tools.xelatex.clone().expect("上面检查过"), "fig.xdv")
    } else {
        (tools.latex.clone(), "fig.dvi")
    };
    let mut cmd = Command::new(&engine);
    cmd.args([
        "-interaction=nonstopmode",
        "-halt-on-error",
        "-no-shell-escape",
    ]);
    if cjk {
        cmd.arg("-no-pdf");
    }
    cmd.arg("fig.tex");
    let status = run(cmd, dir.path())?;
    if !status.success() || !dir.path().join(dvi).is_file() {
        let log = std::fs::read_to_string(dir.path().join("fig.log")).unwrap_or_default();
        return Err(RenderError::Compile(log_error(&log)));
    }

    let mut cmd = Command::new(&tools.dvisvgm);
    cmd.args([
        "--no-fonts",
        "--exact-bbox",
        "--precision=3",
        "-o",
        "fig.svg",
        dvi,
    ]);
    let status = run(cmd, dir.path())?;
    let svg = std::fs::read_to_string(dir.path().join("fig.svg")).unwrap_or_default();
    if !status.success() || !svg.contains("<svg") {
        return Err(RenderError::Compile(
            "TeX 编译成功了，但转成 SVG 失败（dvisvgm）".into(),
        ));
    }
    Ok(svg)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wraps_and_moves_preamble() {
        let doc = document("\\usetikzlibrary{3d}\n\\draw (0,0) -- (1,1);", false);
        assert!(doc.contains("\\usetikzlibrary{3d}\n\\begin{document}"));
        assert!(doc.contains("\\begin{tikzpicture}\n\\draw"));
        assert!(!doc.contains("ctex"));
        let doc = document("\\begin{tikzpicture}\\node{甲};\\end{tikzpicture}", true);
        assert_eq!(doc.matches("\\begin{tikzpicture}").count(), 1);
        assert!(doc.contains("ctex"));
    }

    #[test]
    fn reads_errors_from_log() {
        let log = "This is pdfTeX\n! Undefined control sequence.\nl.7 \\drw\n (0,0);\n";
        assert_eq!(log_error(log), "Undefined control sequence.（l.7 \\drw）");
        assert_eq!(log_error("nothing"), "没有生成图，请检查代码");
    }

    /// 需要本机装了 TeX；没装时跳过
    #[test]
    fn compiles_when_tex_is_installed() {
        let Some(tools) = find_tools() else {
            eprintln!("没有 TeX，跳过");
            return;
        };
        let svg = compile_tikz(&tools, "\\draw[->] (0,0) -- (2,1) node[right] {$A$};").unwrap();
        assert!(svg.contains("<svg") && svg.contains("<path"));
        // 线条真的画出来了（不只是字形）
        assert!(svg.contains("stroke"), "SVG 里没有线条：{svg}");

        let err = compile_tikz(&tools, "\\drawx (0,0);")
            .unwrap_err()
            .to_string();
        assert!(err.contains("Undefined control sequence"), "{err}");

        // \write18 关掉了：不会执行命令
        let marker = std::env::temp_dir().join("papersmith_shell_escape_test");
        let _ = std::fs::remove_file(&marker);
        let code = format!(
            "\\immediate\\write18{{touch {}}}\\draw (0,0)--(1,0);",
            marker.display()
        );
        let _ = compile_tikz(&tools, &code);
        assert!(!marker.exists(), "shell-escape 应该是关着的");

        if tools.xelatex.is_some() {
            let svg = compile_tikz(&tools, "\\draw (0,0) -- (1,0); \\node {图 1};").unwrap();
            assert!(
                svg.contains("<svg") && svg.contains("stroke"),
                "带汉字的 TikZ 没有线条：{svg}"
            );
        }
    }
}
