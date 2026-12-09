//! 排版样张：把一个题库里的题按题型分成大题组一份卷，导出学生版、教师版 PDF，看排版效果用。
//!
//! ```text
//! cargo run --example export_demo -- <题库文件夹> [模板 id] [学科]
//! ```
//!
//! 会在这个题库里新建一份叫“排版样张”的试卷（已经有就先删掉重建）。
//! 想不动真实题库，就先把题库文件夹复制一份，对着副本运行。

use std::collections::BTreeMap;

use papersmith_lib::export;
use papersmith_lib::library::{Library, Paper, PaperItem, PaperSection, QuestionFilter};
use papersmith_lib::render;
use serde_json::json;

fn main() {
    let mut args = std::env::args().skip(1);
    let Some(root) = args.next() else {
        eprintln!("用法：cargo run --example export_demo -- <题库文件夹> [模板 id] [学科]");
        std::process::exit(2);
    };
    let template = args.next().unwrap_or_else(|| "standard".into());
    let subject = args.next().unwrap_or_else(|| "数学".into());
    let mut lib = Library::open(&root).expect("打不开题库");

    for p in lib.list_papers().unwrap() {
        if p.title == "排版样张" {
            lib.delete_paper(p.id).unwrap();
        }
    }
    let page = lib
        .list_questions(&QuestionFilter {
            subject: Some(subject.clone()),
            limit: Some(500),
            ..Default::default()
        })
        .unwrap();
    let types = lib.question_types();
    // 按题型分大题，顺序跟题型列表一样
    let mut groups: BTreeMap<usize, Vec<i64>> = BTreeMap::new();
    for q in &page.items {
        let order = types.iter().position(|t| t.id == q.type_id).unwrap_or(99);
        groups.entry(order).or_default().push(q.id.unwrap());
    }
    let sections: Vec<PaperSection> = groups
        .iter()
        .map(|(order, ids)| {
            let t = types.get(*order);
            let score = match t.map(|t| t.base.as_str()) {
                Some("solution") => 12.0,
                Some("essay") => 25.0,
                _ if t.is_some_and(|t| t.multiple) => 6.0,
                _ => 5.0,
            };
            PaperSection {
                id: None,
                title: t.map_or("其他".into(), |t| t.name.clone()),
                note: None,
                items: ids
                    .iter()
                    .map(|id| PaperItem {
                        question_id: *id,
                        score: json!({ "total": score }),
                        figure_overrides: None,
                    })
                    .collect(),
            }
        })
        .collect();
    let paper = lib
        .save_paper(Paper {
            id: None,
            uuid: None,
            title: "排版样张".into(),
            template_id: Some(template),
            overrides: json!({ "subtitle": format!("{subject}（测试用）"), "duration": 120 }),
            sections,
            created_at: None,
            updated_at: None,
        })
        .unwrap();
    let tools = render::find_tools();
    for teacher in [false, true] {
        let job = export::prepare(&lib, paper.id.unwrap(), teacher).unwrap();
        match export::compile(tools.as_ref(), &job) {
            Ok(out) => println!("{}（{} 页）", out.path, out.pages.unwrap_or(0)),
            Err(e) => {
                let src = export::save_source(&job).unwrap();
                eprintln!("{e}\n源码在 {}", src.path);
            }
        }
    }
}
