//! 配图（plan.md 5.2）：存进题库的 `assets/`，文件名是内容的 SHA-256 加扩展名，
//! 同一张图只存一份，换题库、打包分享时也不会重名。题目里用这个文件名引用配图：
//!
//! - `body.figures[].asset`、`parts[].figures[].asset`：题干、小问下面的配图
//! - `options[].figure`：选项是图
//! - 文字里的 `![](asset:<文件名>)`
//!
//! TikZ 配图存源码 `<哈希>.tex`，编译出的图存 `<哈希>.svg`（见 crate::render）。

use std::path::{Path, PathBuf};

use rusqlite::{OptionalExtension, params};
use serde::Serialize;
use serde_json::Value;
use sha2::{Digest, Sha256};

use super::{Library, LibraryError, Result};

/// 单个配图文件的大小上限
pub const MAX_ASSET_BYTES: usize = 20 * 1024 * 1024;

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Asset {
    /// 文件名，题目里用它引用配图
    pub key: String,
    /// image / svg / tikz
    pub kind: String,
    /// 显示用的文件（TikZ 是编译出的 SVG，其他就是 key 本身）
    pub display: String,
    pub width: Option<f64>,
    pub height: Option<f64>,
}

fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

/// 只接受 “64 位十六进制 + 扩展名” 这种文件名，防止 ../ 之类跑出 assets 文件夹
pub fn is_valid_key(key: &str) -> bool {
    let Some((stem, ext)) = key.split_once('.') else {
        return false;
    };
    stem.len() == 64
        && stem
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        && matches!(ext, "png" | "jpg" | "gif" | "webp" | "svg" | "tex")
}

/// 按文件内容判断格式，不看扩展名
fn sniff(bytes: &[u8]) -> Option<(&'static str, &'static str)> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Some(("image", "png"));
    }
    if bytes.starts_with(b"\xff\xd8\xff") {
        return Some(("image", "jpg"));
    }
    if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        return Some(("image", "gif"));
    }
    if bytes.len() > 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return Some(("image", "webp"));
    }
    let head = String::from_utf8_lossy(&bytes[..bytes.len().min(2048)]).to_lowercase();
    if head.contains("<svg") {
        return Some(("svg", "svg"));
    }
    None
}

/// 从 SVG 里读宽高：优先 viewBox，其次 width / height
pub fn svg_size(text: &str) -> Option<(f64, f64)> {
    let start = text.find("<svg")?;
    let end = text[start..].find('>')? + start;
    let tag = &text[start..end];
    let attr = |name: &str| -> Option<String> {
        let i = tag.find(&format!(" {name}="))? + name.len() + 2;
        let quote = tag[i..].chars().next()?;
        let rest = &tag[i + 1..];
        Some(rest[..rest.find(quote)?].to_string())
    };
    if let Some(vb) = attr("viewBox") {
        let nums: Vec<f64> = vb
            .split(|c: char| c == ',' || c.is_whitespace())
            .filter_map(|s| s.parse().ok())
            .collect();
        if nums.len() == 4 && nums[2] > 0.0 && nums[3] > 0.0 {
            return Some((nums[2], nums[3]));
        }
    }
    let num = |s: String| {
        s.trim_end_matches(|c: char| c.is_alphabetic())
            .parse::<f64>()
            .ok()
    };
    Some((num(attr("width")?)?, num(attr("height")?)?))
}

/// 题目内容里引用到的所有配图
pub fn collect_refs(body: &Value, out: &mut Vec<String>) {
    match body {
        Value::Object(map) => {
            for (key, v) in map {
                match (key.as_str(), v) {
                    ("asset" | "figure", Value::String(s)) if !s.is_empty() => out.push(s.clone()),
                    (_, Value::String(s)) => {
                        // 文字里的 ![](asset:xxx)
                        let mut rest = s.as_str();
                        while let Some(i) = rest.find("(asset:") {
                            let after = &rest[i + 7..];
                            match after.find(')') {
                                Some(end) => {
                                    out.push(after[..end].trim().to_string());
                                    rest = &after[end..];
                                }
                                None => break,
                            }
                        }
                    }
                    _ => collect_refs(v, out),
                }
            }
        }
        Value::Array(items) => items.iter().for_each(|v| collect_refs(v, out)),
        _ => {}
    }
}

impl Library {
    pub fn assets_dir(&self) -> PathBuf {
        self.root.join("assets")
    }

    /// 配图文件在磁盘上的位置；键不合法时为空
    pub fn asset_path(&self, key: &str) -> Option<PathBuf> {
        is_valid_key(key).then(|| self.assets_dir().join(key))
    }

    /// 存一张图（PNG / JPG / GIF / WebP / SVG），已经有同样内容的就直接返回
    pub fn import_asset(&mut self, bytes: &[u8]) -> Result<Asset> {
        if bytes.is_empty() {
            return Err(LibraryError::Invalid("图片是空的".into()));
        }
        if bytes.len() > MAX_ASSET_BYTES {
            return Err(LibraryError::Invalid("图片太大了（最大 20 MB）".into()));
        }
        let (kind, ext) = sniff(bytes).ok_or_else(|| {
            LibraryError::Invalid("不认识的图片格式，支持 PNG、JPG、GIF、WebP、SVG".into())
        })?;
        let (width, height) = if kind == "svg" {
            svg_size(&String::from_utf8_lossy(bytes)).unzip()
        } else {
            imagesize::blob_size(bytes)
                .ok()
                .map(|s| (s.width as f64, s.height as f64))
                .unzip()
        };
        let key = format!("{}.{ext}", sha256_hex(bytes));
        self.store(&key, bytes, kind, None, width, height)
    }

    /// 存 TikZ：源码和编译好的 SVG 一起存（编译在 crate::render 里做，不占着题库）
    pub fn store_tikz(&mut self, code: &str, svg: &str) -> Result<Asset> {
        let hash = sha256_hex(code.as_bytes());
        let key = format!("{hash}.tex");
        let rendered = format!("{hash}.svg");
        std::fs::write(self.assets_dir().join(&rendered), svg)?;
        let (width, height) = svg_size(svg).unzip();
        self.store(&key, code.as_bytes(), "tikz", Some(rendered), width, height)
    }

    fn store(
        &mut self,
        key: &str,
        bytes: &[u8],
        kind: &str,
        rendered: Option<String>,
        width: Option<f64>,
        height: Option<f64>,
    ) -> Result<Asset> {
        let path = self.assets_dir().join(key);
        if !path.exists() {
            // 先写临时文件再改名，写到一半断电也不会留下坏文件
            let tmp = self.assets_dir().join(format!(".{key}.tmp"));
            std::fs::write(&tmp, bytes)?;
            std::fs::rename(&tmp, &path)?;
        }
        let hash = key.split('.').next().unwrap_or_default();
        self.conn.execute(
            "INSERT INTO assets (kind, file, rendered, hash, width, height, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
             ON CONFLICT(file) DO UPDATE SET rendered = excluded.rendered,
               width = excluded.width, height = excluded.height",
            params![kind, key, rendered, hash, width, height],
        )?;
        self.asset(key)?
            .ok_or_else(|| LibraryError::Missing(format!("配图 {key}")))
    }

    pub fn asset(&self, key: &str) -> Result<Option<Asset>> {
        Ok(self
            .conn
            .query_row(
                "SELECT file, kind, rendered, width, height FROM assets WHERE file = ?1",
                [key],
                |r| {
                    let file: String = r.get(0)?;
                    let rendered: Option<String> = r.get(2)?;
                    Ok(Asset {
                        display: rendered.unwrap_or_else(|| file.clone()),
                        key: file,
                        kind: r.get(1)?,
                        width: r.get(3)?,
                        height: r.get(4)?,
                    })
                },
            )
            .optional()?)
    }

    /// 同样的 TikZ 代码已经编译过、SVG 还在，就直接用
    pub fn find_tikz(&self, code: &str) -> Result<Option<Asset>> {
        let key = format!("{}.tex", sha256_hex(code.as_bytes()));
        Ok(self
            .asset(&key)?
            .filter(|a| self.asset_path(&a.display).is_some_and(|p| p.is_file())))
    }

    /// 题库里所有 TikZ 配图的键（重新编译时用）
    pub fn tikz_keys(&self) -> Result<Vec<String>> {
        let mut stmt = self
            .conn
            .prepare("SELECT file FROM assets WHERE kind = 'tikz' ORDER BY id")?;
        let rows = stmt.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// TikZ 的源码（改图时用）
    pub fn tikz_source(&self, key: &str) -> Result<String> {
        let asset = self.asset(key)?.filter(|a| a.kind == "tikz");
        let path = asset
            .and_then(|a| self.asset_path(&a.key))
            .ok_or_else(|| LibraryError::Missing(format!("TikZ 配图 {key}")))?;
        Ok(std::fs::read_to_string(path)?)
    }

    /// 补全配图的默认值（plan.md 5.6、第 6 节）：AI 录题、导入时往往只给图和图注，
    /// 这里按题库里图的尺寸补上长宽比和大小，规则和界面的自动摆放一样：
    /// TikZ 图按原始尺寸（一栏按 425 pt 算）；其他图的高度不超过栏宽的 0.42 倍，
    /// 同一组几张时每张不超过 0.92 / 张数。位置、环绕、每行几张不写，显示时有默认值。
    pub(super) fn fill_figure_defaults(&self, value: &mut Value) -> Result<()> {
        match value {
            Value::Object(map) => {
                let legacy = map.contains_key("figure_layout");
                if let Some(Value::Array(figures)) = map.get_mut("figures") {
                    let n = figures.len().max(1) as f64;
                    let single = figures.len() == 1;
                    for f in figures.iter_mut() {
                        let Some(obj) = f.as_object_mut() else {
                            continue;
                        };
                        let Some(key) = obj.get("asset").and_then(Value::as_str).map(String::from)
                        else {
                            continue;
                        };
                        let asset = self.asset(&key)?;
                        let size = asset.as_ref().and_then(|a| a.width.zip(a.height));
                        let round = |x: f64| (x * 100.0).round() / 100.0;
                        if !obj.contains_key("aspect")
                            && let Some((w, h)) = size.filter(|(w, _)| *w > 0.0)
                        {
                            obj.insert("aspect".into(), Value::from(round(h / w)));
                        }
                        if !obj.contains_key("width") {
                            let width = match (&asset, size) {
                                (Some(a), Some((w, _))) if a.kind == "tikz" => {
                                    let natural = round((w / 425.0).clamp(0.08, 1.0));
                                    obj.insert("natural".into(), Value::from(natural));
                                    natural
                                }
                                _ => {
                                    let aspect =
                                        obj.get("aspect").and_then(Value::as_f64).unwrap_or(0.75);
                                    round((0.42 / aspect).min(0.5).min(0.92 / n).max(0.12))
                                }
                            };
                            obj.insert("width".into(), Value::from(width));
                        }
                        // 只有一张图、没说放哪：和界面的自动摆放一样，放题干右边、文字环绕
                        // （很扁的图、很宽的图除外）
                        let aspect = obj.get("aspect").and_then(Value::as_f64).unwrap_or(0.75);
                        let width = obj.get("width").and_then(Value::as_f64).unwrap_or(0.4);
                        if single
                            && !legacy
                            && !obj.contains_key("wrap")
                            && !obj.contains_key("at")
                            && aspect >= 0.5
                            && width <= 0.5
                        {
                            obj.insert("wrap".into(), Value::from("right"));
                            obj.insert("at".into(), Value::from(0));
                        }
                    }
                }
                for (_, v) in map.iter_mut() {
                    self.fill_figure_defaults(v)?;
                }
            }
            Value::Array(items) => {
                for v in items {
                    self.fill_figure_defaults(v)?;
                }
            }
            _ => {}
        }
        Ok(())
    }

    /// 保存题目前检查：引用的配图都要在题库里
    pub(super) fn check_asset_refs(&self, body: &Value) -> Result<()> {
        let mut refs = Vec::new();
        collect_refs(body, &mut refs);
        for key in refs {
            if self.asset(&key)?.is_none() {
                let short: String = key.chars().take(12).collect();
                return Err(LibraryError::Invalid(format!(
                    "题目引用的配图 {short}… 不在题库里"
                )));
            }
        }
        Ok(())
    }
}

/// 在 assets 文件夹里找文件（给自定义协议用，不需要打开数据库）
pub fn resolve_in(dir: &Path, key: &str) -> Option<PathBuf> {
    is_valid_key(key)
        .then(|| dir.join(key))
        .filter(|p| p.is_file())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const PNG_1X2: &[u8] = &[
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, b'I', b'H', b'D', b'R', 0, 0,
        0, 1, 0, 0, 0, 2, 8, 6, 0, 0, 0, 0, 0, 0, 0,
    ];
    const SVG: &str =
        r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80"><circle r="3"/></svg>"#;

    fn lib() -> (tempfile::TempDir, Library) {
        let dir = tempfile::tempdir().unwrap();
        let lib = Library::open(dir.path()).unwrap();
        (dir, lib)
    }

    #[test]
    fn imports_by_content_hash_once() {
        let (dir, mut lib) = lib();
        let a = lib.import_asset(PNG_1X2).unwrap();
        assert!(a.key.ends_with(".png") && is_valid_key(&a.key));
        assert_eq!((a.width, a.height), (Some(1.0), Some(2.0)));
        let b = lib.import_asset(PNG_1X2).unwrap();
        assert_eq!(a, b);
        assert_eq!(
            std::fs::read_dir(dir.path().join("assets"))
                .unwrap()
                .count(),
            1
        );

        let s = lib.import_asset(SVG.as_bytes()).unwrap();
        assert_eq!(s.kind, "svg");
        assert_eq!((s.width, s.height), (Some(120.0), Some(80.0)));

        assert!(lib.import_asset(b"hello").is_err());
        assert!(lib.import_asset(b"").is_err());
    }

    #[test]
    fn keys_cannot_escape_the_folder() {
        assert!(!is_valid_key("../library.sqlite"));
        assert!(!is_valid_key("abc.png"));
        assert!(!is_valid_key(&format!("{}.exe", "a".repeat(64))));
        assert!(is_valid_key(&format!("{}.svg", "a".repeat(64))));
        assert!(!is_valid_key(&format!("{}.svg", "A".repeat(64))));
    }

    #[test]
    fn svg_sizes() {
        assert_eq!(svg_size(SVG), Some((120.0, 80.0)));
        assert_eq!(
            svg_size(r#"<svg width="30pt" height="20pt">"#),
            Some((30.0, 20.0))
        );
        assert_eq!(svg_size("<p>"), None);
    }

    #[test]
    fn tikz_keeps_source_and_render() {
        let (dir, mut lib) = lib();
        let a = lib.store_tikz(r"\draw (0,0)--(1,1);", SVG).unwrap();
        assert!(a.key.ends_with(".tex") && a.display.ends_with(".svg"));
        assert!(dir.path().join("assets").join(&a.display).is_file());
        assert_eq!(lib.tikz_source(&a.key).unwrap(), r"\draw (0,0)--(1,1);");
    }

    #[test]
    fn collects_all_kinds_of_refs() {
        let body = json!({
            "stem": "见图 ![](asset:aaa.png) 和 ![](asset: bbb.svg )",
            "figures": [{"asset": "ccc.png", "width": 0.5}],
            "options": [{"label": "A", "figure": "ddd.png"}, {"label": "B", "text": "x", "figure": ""}],
            "parts": [{"figures": [{"asset": "eee.tex"}]}]
        });
        let mut refs = Vec::new();
        collect_refs(&body, &mut refs);
        refs.sort();
        assert_eq!(
            refs,
            ["aaa.png", "bbb.svg", "ccc.png", "ddd.png", "eee.tex"]
        );
    }

    #[test]
    fn fills_figure_defaults_for_ai_input() {
        let (_d, mut lib) = lib();
        let wide = lib.import_asset(SVG.as_bytes()).unwrap(); // 120 × 80
        let tall = lib
            .import_asset(br#"<svg viewBox="0 0 50 150"></svg>"#)
            .unwrap();
        let tikz = lib
            .store_tikz("\\draw (0,0)--(1,0);", r#"<svg viewBox="0 0 85 40"></svg>"#)
            .unwrap();
        // AI 只给了图和图注
        let mut q = crate::library::questions::tests::sample("见图");
        q.body["figures"] = json!([{"asset": wide.key, "caption": "图 1"}, {"asset": tall.key}, {"asset": tikz.key}]);
        let saved = lib.save_question(q).unwrap();
        let f = &saved.body["figures"];
        assert_eq!(f[0]["aspect"], json!(0.67));
        assert_eq!(f[0]["width"], json!(0.31)); // 0.92 / 3
        assert_eq!(f[1]["aspect"], json!(3.0));
        assert_eq!(f[1]["width"], json!(0.14)); // 0.42 / 3
        assert_eq!(f[2]["width"], json!(0.2)); // 85 / 425
        assert_eq!(f[2]["natural"], json!(0.2));
        // 已经给了的不改
        let mut q = crate::library::questions::tests::sample("见图");
        q.body["figures"] = json!([{"asset": wide.key, "width": 0.8, "aspect": 0.5}]);
        let saved = lib.save_question(q).unwrap();
        assert_eq!(saved.body["figures"][0]["width"], json!(0.8));
        assert_eq!(saved.body["figures"][0]["aspect"], json!(0.5));
        assert!(
            saved.body["figures"][0].get("wrap").is_none(),
            "很宽的图不自动环绕"
        );
        // 只有一张图、没说放哪：放题干右边
        let mut q = crate::library::questions::tests::sample("见图");
        q.body["figures"] = json!([{"asset": tall.key}]);
        let saved = lib.save_question(q).unwrap();
        assert_eq!(saved.body["figures"][0]["wrap"], json!("right"));
        assert_eq!(saved.body["figures"][0]["at"], json!(0));
        assert!(f[0].get("wrap").is_none(), "几张图时不自动环绕");
    }

    #[test]
    fn question_must_reference_existing_assets() {
        let (_d, mut lib) = lib();
        let a = lib.import_asset(SVG.as_bytes()).unwrap();
        let mut q = crate::library::questions::tests::sample("见图");
        q.body["figures"] = json!([{"asset": a.key, "width": 0.4}]);
        assert!(lib.save_question(q.clone()).is_ok());
        q.body["figures"] = json!([{"asset": format!("{}.png", "f".repeat(64)), "width": 0.4}]);
        let err = lib.save_question(q).unwrap_err().to_string();
        assert!(err.contains("不在题库里"), "{err}");
    }
}
