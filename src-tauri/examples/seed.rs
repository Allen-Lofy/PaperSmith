//! 往题库里加一批测试用题，覆盖全部内置题型、几个学科、知识点树和一个自定义题型。
//! 所有测试题都带标签“测试题”，可以一键删掉。
//!
//! ```text
//! cargo run --example seed                 # 加到默认题库（文稿/PaperSmith/我的题库）
//! cargo run --example seed -- <题库文件夹>   # 加到指定题库
//! cargo run --example seed -- --remove     # 删掉所有带“测试题”标签的题
//! ```
//!
//! 题目都是为测试编写的，不是真题；来源字段里的考试名也是虚构的。

use std::path::PathBuf;

use papersmith_lib::library::types::QuestionType;
use papersmith_lib::library::{Library, Question, QuestionFilter, default_library_path};
use serde_json::{Value, json};

const TAG: &str = "测试题";

struct Seed {
    subject: &'static str,
    grade: &'static str,
    type_id: &'static str,
    difficulty: u8,
    kp: &'static [&'static str],
    tags: &'static [&'static str],
    source: Option<(i32, &'static str, &'static str, &'static str)>,
    body: Value,
}

fn opts(items: &[&str]) -> Value {
    let labels = ["A", "B", "C", "D", "E", "F", "G"];
    Value::Array(
        items
            .iter()
            .enumerate()
            .map(|(i, t)| json!({ "label": labels[i], "text": t }))
            .collect(),
    )
}

fn seeds() -> Vec<Seed> {
    vec![
        // ---------- 数学 ----------
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "single_choice",
            difficulty: 1,
            kp: &["集合与常用逻辑", "集合的运算"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": false,
                "stem": r"已知集合 $A=\{x\mid x^2-4x+3=0\}$，$B=\{1,2\}$，则 $A\cup B=$（　　）",
                "options": opts(&[r"$\{1\}$", r"$\{1,2,3\}$", r"$\{2,3\}$", r"$\{1,3\}$"]),
                "answer": ["B"],
                "solution": r"$A=\{1,3\}$，所以 $A\cup B=\{1,2,3\}$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "single_choice",
            difficulty: 2,
            kp: &["集合与常用逻辑", "充分条件与必要条件"],
            tags: &["易错"],
            source: None,
            body: json!({
                "kind": "choice", "multiple": false,
                "stem": r"“$x>1$”是“$x^2>1$”的（　　）",
                "options": opts(&["充分不必要条件", "必要不充分条件", "充要条件", "既不充分也不必要条件"]),
                "answer": ["A"],
                "solution": r"$x>1\Rightarrow x^2>1$；反过来 $x=-2$ 时 $x^2>1$ 但 $x<1$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "multi_choice",
            difficulty: 3,
            kp: &["函数", "三角函数", "三角函数的图像与性质"],
            tags: &[],
            source: Some((2025, "某市", "高一期末测试", "10")),
            body: json!({
                "kind": "choice", "multiple": true,
                "stem": r"已知函数 $f(x)=2\sin\left(2x+\dfrac{\pi}{6}\right)$，则（　　）",
                "options": opts(&[
                    r"$f(x)$ 的最小正周期为 $\pi$",
                    r"$f(x)$ 的图像关于直线 $x=\dfrac{\pi}{6}$ 对称",
                    r"$f(x)$ 在 $\left[0,\dfrac{\pi}{6}\right]$ 上单调递增",
                    r"$f(x)$ 的最大值为 $1$",
                ]),
                "answer": ["A", "B", "C"],
                "solution": r"$T=\dfrac{2\pi}{2}=\pi$；$x=\dfrac{\pi}{6}$ 时 $2x+\dfrac{\pi}{6}=\dfrac{\pi}{2}$，取最大值 $2$，所以 B 对、D 错；$x\in\left[0,\dfrac{\pi}{6}\right]$ 时 $2x+\dfrac{\pi}{6}\in\left[\dfrac{\pi}{6},\dfrac{\pi}{2}\right]$，C 对。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高二",
            type_id: "indefinite_choice",
            difficulty: 3,
            kp: &["数列", "等差数列"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": true,
                "stem": r"已知等差数列 $\{a_n\}$ 的前 $n$ 项和为 $S_n$，$a_1=9$，$S_3=21$，则下列说法正确的是（　　）",
                "options": opts(&[r"公差 $d=-2$", r"$a_5=1$", r"$S_n$ 的最大值为 $25$", r"$S_{10}=0$"]),
                "answer": ["A", "B", "C"],
                "solution": r"$S_3=3a_1+3d=21$，$d=-2$；$a_n=11-2n$，$a_5=1$；$S_n=10n-n^2$，最大值 $S_5=25$；$S_{10}=0$ 也成立。",
            }),
        },
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "combo_choice",
            difficulty: 3,
            kp: &["函数", "函数的概念与性质"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": false,
                "stem": "给出下列命题，其中正确命题的序号是（　　）",
                "statements": [
                    r"函数 $y=x^3$ 是奇函数；",
                    r"函数 $y=2^x$ 在 $\R$ 上单调递增；",
                    r"函数 $y=\dfrac{1}{x}$ 在定义域上单调递减；",
                    r"函数 $y=|x|$ 是偶函数。"
                ],
                "options": opts(&["①②", "①②④", "②③④", "①②③④"]),
                "answer": ["B"],
                "solution": r"③错：$y=\dfrac1x$ 在 $(-\infty,0)$ 和 $(0,+\infty)$ 上分别递减，但在整个定义域上不单调。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "judge",
            difficulty: 1,
            kp: &["函数", "指数函数与对数函数"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "judge",
                "stem": r"对任意 $a>0$ 且 $a\ne1$，函数 $y=\log_a x$ 的图像都经过点 $(1,0)$。",
                "answer": true,
                "solution": r"$\log_a 1=0$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "fill",
            difficulty: 2,
            kp: &["函数", "指数函数与对数函数"],
            tags: &["易错"],
            source: None,
            body: json!({
                "kind": "fill",
                "stem": r"函数 $f(x)=\sqrt{\log_{\frac12}(x-1)}$ 的定义域是{{blank:1}}。",
                "blanks": [{ "answer": r"$(1,2]$" }],
                "solution": r"需要 $x-1>0$ 且 $\log_{\frac12}(x-1)\ge0$，即 $0<x-1\le1$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高二",
            type_id: "fill",
            difficulty: 3,
            kp: &["平面向量", "数量积"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "fill",
                "stem": r"已知 $|\vv{a}|=2$，$|\vv{b}|=1$，$\vv{a}$ 与 $\vv{b}$ 的夹角为 $60^\circ$，则 $\vv{a}\cdot\vv{b}=${{blank:1}}，$|\vv{a}-2\vv{b}|=${{blank:2}}。",
                "blanks": [{ "answer": "$1$" }, { "answer": "$2$" }],
                "solution": r"$\vv{a}\cdot\vv{b}=2\times1\times\cos60^\circ=1$；$|\vv{a}-2\vv{b}|^2=4-4+4=4$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高二",
            type_id: "solution",
            difficulty: 4,
            kp: &["数列", "等比数列"],
            tags: &["压轴"],
            source: Some((2025, "某省", "高二联考测试", "18")),
            body: json!({
                "kind": "solution",
                "stem": r"已知数列 $\{a_n\}$ 满足 $a_1=1$，$a_{n+1}=2a_n+1$。",
                "parts": [
                    { "stem": r"证明：数列 $\{a_n+1\}$ 是等比数列；", "answer": "",
                      "solution": r"$a_{n+1}+1=2(a_n+1)$，且 $a_1+1=2\ne0$，所以是首项为 $2$、公比为 $2$ 的等比数列。" },
                    { "stem": r"求数列 $\{a_n\}$ 的前 $n$ 项和 $S_n$；", "answer": r"$S_n=2^{n+1}-n-2$",
                      "solution": r"$a_n=2^n-1$，$S_n=(2+4+\cdots+2^n)-n=2^{n+1}-2-n$。" },
                    { "stem": r"设 $b_n=\dfrac{2^n}{a_na_{n+1}}$，证明：$b_1+b_2+\cdots+b_n<1$。", "answer": "",
                      "solution": r"$b_n=\dfrac{1}{2^n-1}-\dfrac{1}{2^{n+1}-1}$，求和得 $1-\dfrac{1}{2^{n+1}-1}<1$。" }
                ],
                "answer": "", "solution": ""
            }),
        },
        Seed {
            subject: "数学",
            grade: "高二",
            type_id: "solution",
            difficulty: 3,
            kp: &["解三角形"],
            tags: &["结构不良"],
            source: None,
            body: json!({
                "kind": "solution",
                "stem": r"在 $\triangle ABC$ 中，内角 $A,B,C$ 的对边分别为 $a,b,c$，已知 $a=\sqrt7$，$b=2$，且＿＿＿＿。从下面三个条件中选一个补充在横线上，并求 $\triangle ABC$ 的面积。",
                "conditions": [r"$A=\dfrac{\pi}{3}$；", r"$c=3$；", r"$\cos A=\dfrac12$。"],
                "condition_answers": [
                    r"由余弦定理 $7=4+c^2-2c$，得 $c=3$，面积 $S=\dfrac12bc\sin A=\dfrac{3\sqrt3}{2}$。",
                    r"$\cos A=\dfrac{4+9-7}{12}=\dfrac12$，$S=\dfrac12\times2\times3\times\dfrac{\sqrt3}{2}=\dfrac{3\sqrt3}{2}$。",
                    r"同条件①，$S=\dfrac{3\sqrt3}{2}$。"
                ],
                "parts": [], "answer": r"$\dfrac{3\sqrt3}{2}$", "solution": ""
            }),
        },
        Seed {
            subject: "数学",
            grade: "高三",
            type_id: "solution",
            difficulty: 5,
            kp: &["导数", "导数的应用"],
            tags: &["压轴"],
            source: None,
            body: json!({
                "kind": "solution",
                "stem": r"已知函数 $f(x)=e^x-ax-1$。",
                "parts": [
                    { "stem": r"讨论 $f(x)$ 的单调性；", "answer": "",
                      "solution": r"$f'(x)=e^x-a$。$a\le0$ 时 $f(x)$ 在 $\R$ 上递增；$a>0$ 时在 $(-\infty,\ln a)$ 上递减，在 $(\ln a,+\infty)$ 上递增。" },
                    { "stem": r"若 $f(x)\ge0$ 对任意 $x\in\R$ 恒成立，求 $a$ 的值。", "answer": "$a=1$",
                      "solution": r"$a\le0$ 时 $f(-1)<0$ 不成立；$a>0$ 时最小值 $g(a)=a-a\ln a-1\ge0$，而 $g(a)\le g(1)=0$，所以 $a=1$。" }
                ],
                "answer": "", "solution": ""
            }),
        },
        Seed {
            subject: "数学",
            grade: "高二",
            type_id: "t-double",
            difficulty: 2,
            kp: &["平面向量", "数量积"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": true,
                "stem": r"已知向量 $\vv{a}=(1,2)$，$\vv{b}=(2,-1)$，则下列结论正确的有（　　）",
                "options": [
                    { "label": "甲", "text": r"$\vv{a}\perp\vv{b}$" },
                    { "label": "乙", "text": r"$|\vv{a}|=|\vv{b}|$" },
                    { "label": "丙", "text": r"$\vv{a}\parallel\vv{b}$" },
                    { "label": "丁", "text": r"$\vv{a}+\vv{b}=(3,3)$" }
                ],
                "answer": ["甲", "乙"],
                "solution": r"$\vv{a}\cdot\vv{b}=0$；$|\vv{a}|=|\vv{b}|=\sqrt5$；$\vv{a}+\vv{b}=(3,1)$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "初三",
            type_id: "single_choice",
            difficulty: 1,
            kp: &["方程与不等式", "一元二次方程"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": false,
                "stem": r"一元二次方程 $x^2-5x+6=0$ 的两个根是（　　）",
                "options": opts(&[r"$x_1=2,\ x_2=3$", r"$x_1=-2,\ x_2=-3$", r"$x_1=1,\ x_2=6$", r"$x_1=-1,\ x_2=6$"]),
                "answer": ["A"],
                "solution": r"$(x-2)(x-3)=0$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "single_choice",
            difficulty: 2,
            kp: &["函数", "函数的概念与性质"],
            tags: &["表格"],
            source: None,
            body: json!({
                "kind": "choice", "multiple": false,
                "stem": "函数 $y=f(x)$ 的对应关系如下表，则 $f(f(2))=$（　　）\n\n| $x$ | 1 | 2 | 3 |\n|---|---|---|---|\n| $f(x)$ | 3 | 1 | 2 |",
                "options": opts(&["1", "2", "3", "无法确定"]),
                "answer": ["C"],
                "solution": r"$f(2)=1$，$f(1)=3$。"
            }),
        },
        Seed {
            subject: "数学",
            grade: "高一",
            type_id: "fill",
            difficulty: 2,
            kp: &[],
            tags: &["待归类"],
            source: None,
            body: json!({
                "kind": "fill",
                "stem": r"计算：$\displaystyle\int_0^1 (2x+1)\,dx=${{blank:1}}；$\displaystyle\sum_{k=1}^{10}k=${{blank:2}}。",
                "blanks": [{ "answer": "$2$" }, { "answer": "$55$" }],
                "solution": "（这道题故意没挂知识点，用来测“未归类”）"
            }),
        },
        // ---------- 物理 ----------
        Seed {
            subject: "物理",
            grade: "高一",
            type_id: "single_choice",
            difficulty: 2,
            kp: &["力学", "牛顿运动定律"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": false,
                "stem": r"质量为 $2\ \mathrm{kg}$ 的物体在水平拉力 $F=10\ \mathrm{N}$ 作用下沿光滑水平面运动，其加速度大小为（　　）",
                "options": opts(&[r"$2\ \mathrm{m/s^2}$", r"$5\ \mathrm{m/s^2}$", r"$10\ \mathrm{m/s^2}$", r"$20\ \mathrm{m/s^2}$"]),
                "answer": ["B"],
                "solution": r"$a=\dfrac{F}{m}=5\ \mathrm{m/s^2}$。"
            }),
        },
        Seed {
            subject: "物理",
            grade: "高一",
            type_id: "group",
            difficulty: 3,
            kp: &["力学", "牛顿运动定律"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "group",
                "stem": r"质量为 $m$ 的物块从倾角为 $\theta$ 的光滑斜面顶端由静止下滑，斜面长 $L$，重力加速度为 $g$。",
                "children": [
                    { "kind": "choice", "multiple": false, "stem": "物块下滑的加速度大小为（　　）",
                      "options": opts(&["$g$", r"$g\sin\theta$", r"$g\cos\theta$", r"$g\tan\theta$"]), "answer": ["B"], "solution": "" },
                    { "kind": "fill", "stem": r"斜面对物块的支持力大小为{{blank:1}}。", "blanks": [{ "answer": r"$mg\cos\theta$" }], "solution": "" },
                    { "kind": "solution", "stem": "求物块滑到底端时的速度大小。", "parts": [],
                      "answer": r"$v=\sqrt{2gL\sin\theta}$", "solution": r"由 $v^2=2aL$，$a=g\sin\theta$。" }
                ],
                "solution": ""
            }),
        },
        Seed {
            subject: "物理",
            grade: "高二",
            type_id: "multi_choice",
            difficulty: 3,
            kp: &["电磁学", "电场"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": true,
                "stem": "关于电场线，下列说法正确的是（　　）",
                "options": opts(&["电场线越密的地方电场强度越大", "电场线是电荷运动的轨迹", "沿电场线方向电势逐渐降低", "两条电场线可以相交"]),
                "answer": ["A", "C"],
                "solution": "电场线不是轨迹，也不会相交。"
            }),
        },
        // ---------- 化学 ----------
        Seed {
            subject: "化学",
            grade: "高一",
            type_id: "judge",
            difficulty: 1,
            kp: &["化学反应", "氧化还原反应"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "judge",
                "stem": r"反应 $\ce{2Na + 2H2O -> 2NaOH + H2 ^}$ 中，水是氧化剂。",
                "answer": true,
                "solution": r"水中 H 由 $+1$ 价降到 $0$ 价，被还原。"
            }),
        },
        Seed {
            subject: "化学",
            grade: "高一",
            type_id: "fill",
            difficulty: 2,
            kp: &["化学反应", "离子反应"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "fill",
                "stem": r"写出碳酸钙与稀盐酸反应的离子方程式：{{blank:1}}。",
                "blanks": [{ "answer": r"$\ce{CaCO3 + 2H+ -> Ca^2+ + H2O + CO2 ^}$" }],
                "solution": "碳酸钙难溶，写化学式。"
            }),
        },
        // ---------- 生物 ----------
        Seed {
            subject: "生物",
            grade: "高一",
            type_id: "single_choice",
            difficulty: 1,
            kp: &["细胞", "细胞的结构"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "choice", "multiple": false,
                "stem": "下列细胞器中，具有双层膜结构的是（　　）",
                "options": opts(&["核糖体", "线粒体", "高尔基体", "中心体"]),
                "answer": ["B"], "solution": ""
            }),
        },
        // ---------- 语文 ----------
        Seed {
            subject: "语文",
            grade: "高一",
            type_id: "reading",
            difficulty: 2,
            kp: &["现代文阅读"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "group",
                "stem": "阅读下面的文字，完成后面的题目。\n\n清晨的雾还没有散，河面上浮着一层薄薄的白。老人撑着竹篙，船头轻轻划开水面，像在一张宣纸上写下一笔淡墨。岸边的柳树还睡着，只有几只早起的麻雀，在枝头说着谁也听不懂的话。",
                "children": [
                    { "kind": "choice", "multiple": false, "stem": "下列对文中画线句子的理解，最恰当的一项是（　　）",
                      "options": opts(&["运用比喻，写出了船行水面的轻柔", "运用夸张，突出了河面的宽阔", "运用对比，表现老人的孤独", "运用排比，增强语势"]),
                      "answer": ["A"], "solution": "" },
                    { "kind": "solution", "stem": "文中写麻雀有什么作用？请简要分析。", "parts": [],
                      "answer": "以动衬静，衬托清晨河边的宁静；拟人手法增添生气。", "solution": "" }
                ],
                "solution": ""
            }),
        },
        Seed {
            subject: "语文",
            grade: "高一",
            type_id: "essay",
            difficulty: 3,
            kp: &["写作"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "essay",
                "stem": "以“一扇窗”为题，写一篇不少于 800 字的文章。要求：立意自定，文体自选（诗歌除外），不得抄袭。",
                "answer_area": { "kind": "grid", "count": 1000 },
                "sample": "", "solution": "可以写真实的窗，也可以写看世界的方式。"
            }),
        },
        // ---------- 英语 ----------
        Seed {
            subject: "英语",
            grade: "高一",
            type_id: "cloze",
            difficulty: 2,
            kp: &["完形填空"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "cloze",
                "stem": "When I was ten, my father gave me an old bicycle. At first I {{blank:1}} every time I tried to ride it. But he never {{blank:2}} me. \"Try again,\" he said. A week later, I could ride all the way to school by {{blank:3}}.",
                "items": [
                    { "options": opts(&["fell", "laughed", "won", "stopped"]), "answer": "A" },
                    { "options": opts(&["blamed", "helped", "followed", "forgot"]), "answer": "A" },
                    { "options": opts(&["bus", "myself", "chance", "mistake"]), "answer": "B" }
                ],
                "solution": ""
            }),
        },
        Seed {
            subject: "英语",
            grade: "高一",
            type_id: "seven_five",
            difficulty: 3,
            kp: &["七选五"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "shared_choice",
                "stem": "How to Build a Reading Habit\n\nReading every day is easier than you think. {{blank:1}} Even ten minutes before bed is a good start.\n\nChoose books you really enjoy. {{blank:2}} If a book bores you, put it down and pick another.\n\nKeep a book with you. {{blank:3}}",
                "options": opts(&[
                    "Start small.",
                    "Reading should feel like fun, not homework.",
                    "Then you can read while waiting in line.",
                    "Libraries are often closed on Sundays.",
                    "Many people prefer watching films.",
                    "Write down every new word you see.",
                    "Some books are very expensive."
                ]),
                "answers": ["A", "B", "C"],
                "solution": ""
            }),
        },
        Seed {
            subject: "英语",
            grade: "高一",
            type_id: "grammar_fill",
            difficulty: 2,
            kp: &["语法填空"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "fill",
                "stem": "Last summer, I {{blank:1}} (visit) a small village in the mountains. The people there were very {{blank:2}} (friend), and the air was much {{blank:3}} (clean) than in the city.",
                "blanks": [
                    { "answer": "visited", "hint": "visit" },
                    { "answer": "friendly", "hint": "friend" },
                    { "answer": "cleaner", "hint": "clean" }
                ],
                "solution": ""
            }),
        },
        Seed {
            subject: "英语",
            grade: "高一",
            type_id: "essay",
            difficulty: 3,
            kp: &["书面表达"],
            tags: &[],
            source: None,
            body: json!({
                "kind": "essay",
                "stem": "假定你是李华，你的英国朋友 Tom 想了解你们学校的读书节活动。请给他写一封邮件，介绍活动内容并邀请他参加。\n\n注意：词数 80 左右。",
                "answer_area": { "kind": "lines", "count": 10 },
                "sample": "Dear Tom,\n\nI'm glad to tell you that our school will hold a Reading Festival next month...",
                "solution": ""
            }),
        },
    ]
}

fn double_choice_type() -> QuestionType {
    QuestionType {
        id: String::new(),
        name: "双选题（测试）".into(),
        multiple: true,
        min_answers: 2,
        label_style: "tiangan".into(),
        ..Default::default()
    }
}

fn main() {
    let mut args = std::env::args().skip(1).collect::<Vec<_>>();
    let remove = args.iter().any(|a| a == "--remove");
    args.retain(|a| a != "--remove");
    let path = args
        .first()
        .map(PathBuf::from)
        .unwrap_or_else(default_library_path);

    let mut lib = match Library::open(&path) {
        Ok(lib) => lib,
        Err(e) => {
            eprintln!("打不开题库“{}”：{e}", path.display());
            std::process::exit(1);
        }
    };
    let tagged = |lib: &Library| {
        lib.list_questions(&QuestionFilter {
            tag: Some(TAG.into()),
            limit: Some(500),
            ..Default::default()
        })
        .expect("读题失败")
        .items
    };

    if remove {
        let items = tagged(&lib);
        for q in &items {
            lib.delete_question(q.id.unwrap()).expect("删除失败");
        }
        println!(
            "删掉了 {} 道测试题（题库：{}）。知识点和题型没有动，需要的话在界面里删。",
            items.len(),
            path.display()
        );
        return;
    }

    if !tagged(&lib).is_empty() {
        println!(
            "这个题库里已经有测试题了，没有重复添加。要重新加，先运行：cargo run --example seed -- --remove"
        );
        return;
    }

    // 自定义题型：甲乙丙丁标签的双选题
    let double = lib
        .question_types()
        .into_iter()
        .find(|t| t.name == double_choice_type().name)
        .unwrap_or_else(|| {
            lib.save_question_type(double_choice_type())
                .expect("建题型失败")
        });

    let mut added = 0;
    for s in seeds() {
        let kp = if s.kp.is_empty() {
            vec![]
        } else {
            let path: Vec<String> = s.kp.iter().map(|x| x.to_string()).collect();
            vec![
                lib.ensure_knowledge_point_path(s.subject, &path)
                    .expect("建知识点失败")
                    .id,
            ]
        };
        let mut tags: Vec<String> = s.tags.iter().map(|t| t.to_string()).collect();
        tags.push(TAG.into());
        let q = Question {
            id: None,
            uuid: None,
            revision: 0,
            subject: s.subject.into(),
            grade: Some(s.grade.into()),
            type_id: if s.type_id == "t-double" {
                double.id.clone()
            } else {
                s.type_id.into()
            },
            difficulty: Some(s.difficulty),
            body: s.body,
            fields: json!({}),
            source_year: s.source.map(|x| x.0),
            source_region: s.source.map(|x| x.1.into()),
            source_exam: s.source.map(|x| x.2.into()),
            source_number: s.source.map(|x| x.3.into()),
            origin: "manual".into(),
            tags,
            knowledge_points: kp,
            created_at: None,
            updated_at: None,
        };
        let stem: String = q.body["stem"]
            .as_str()
            .unwrap_or("")
            .chars()
            .take(20)
            .collect();
        match lib.save_question(q) {
            Ok(_) => added += 1,
            Err(e) => {
                eprintln!("没加进去：{stem}……：{e}");
                std::process::exit(1);
            }
        }
    }
    println!(
        "加了 {added} 道测试题和题型“{}”（题库：{}）。都带标签“{TAG}”。",
        double.name,
        path.display()
    );
}
