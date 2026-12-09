//! 题库数据库的表结构（plan.md 第 4 节）。
//!
//! 每个版本一段 SQL，按顺序执行；`PRAGMA user_version` 记录已经执行到哪一版。
//! 已发布的版本不要再改，要改结构就往后加一版。

pub const MIGRATIONS: &[&str] = &[
    // 第 1 版：第 4 节的全部表
    r#"
CREATE TABLE subjects (
    id      INTEGER PRIMARY KEY,
    name    TEXT NOT NULL UNIQUE,
    "order" INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE knowledge_points (
    id        INTEGER PRIMARY KEY,
    parent_id INTEGER REFERENCES knowledge_points(id) ON DELETE CASCADE,
    subject   TEXT NOT NULL,
    name      TEXT NOT NULL,
    "order"   INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX knowledge_points_parent ON knowledge_points(parent_id);

CREATE TABLE questions (
    id             INTEGER PRIMARY KEY,
    subject        TEXT NOT NULL,
    grade          TEXT,
    type_id        TEXT NOT NULL,
    difficulty     INTEGER CHECK (difficulty BETWEEN 1 AND 5),
    body           TEXT NOT NULL,
    fields         TEXT NOT NULL DEFAULT '{}',
    source_year    INTEGER,
    source_region  TEXT,
    source_exam    TEXT,
    source_number  TEXT,
    origin         TEXT NOT NULL DEFAULT 'manual'
                   CHECK (origin IN ('manual', 'recognized', 'imported', 'ai')),
    created_at     TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
    updated_at     TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);
CREATE INDEX questions_type ON questions(type_id);
CREATE INDEX questions_subject ON questions(subject);

CREATE TABLE question_knowledge_points (
    question_id INTEGER NOT NULL REFERENCES questions(id) ON DELETE CASCADE,
    kp_id       INTEGER NOT NULL REFERENCES knowledge_points(id) ON DELETE CASCADE,
    PRIMARY KEY (question_id, kp_id)
);

CREATE TABLE tags (
    id   INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);

CREATE TABLE question_tags (
    question_id INTEGER NOT NULL REFERENCES questions(id) ON DELETE CASCADE,
    tag_id      INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    PRIMARY KEY (question_id, tag_id)
);

CREATE TABLE assets (
    id          INTEGER PRIMARY KEY,
    question_id INTEGER REFERENCES questions(id) ON DELETE SET NULL,
    kind        TEXT NOT NULL CHECK (kind IN ('image', 'svg', 'tikz', 'geosketch')),
    file        TEXT NOT NULL,
    rendered    TEXT,
    hash        TEXT NOT NULL
);

CREATE TABLE papers (
    id          INTEGER PRIMARY KEY,
    title       TEXT NOT NULL,
    template_id TEXT,
    overrides   TEXT NOT NULL DEFAULT '{}',
    created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);

CREATE TABLE paper_sections (
    id       INTEGER PRIMARY KEY,
    paper_id INTEGER NOT NULL REFERENCES papers(id) ON DELETE CASCADE,
    title    TEXT NOT NULL,
    "order"  INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE paper_items (
    paper_id         INTEGER NOT NULL REFERENCES papers(id) ON DELETE CASCADE,
    section_id       INTEGER NOT NULL REFERENCES paper_sections(id) ON DELETE CASCADE,
    question_id      INTEGER NOT NULL REFERENCES questions(id) ON DELETE RESTRICT,
    "order"          INTEGER NOT NULL DEFAULT 0,
    score            TEXT NOT NULL DEFAULT '{}',
    options_order    TEXT,
    figure_overrides TEXT,
    PRIMARY KEY (section_id, question_id)
);

CREATE TABLE usage (
    question_id INTEGER NOT NULL REFERENCES questions(id) ON DELETE CASCADE,
    paper_id    INTEGER REFERENCES papers(id) ON DELETE SET NULL,
    used_at     TEXT NOT NULL,
    class       TEXT
);

CREATE TABLE documents (
    id          INTEGER PRIMARY KEY,
    mode        TEXT NOT NULL DEFAULT 'copy' CHECK (mode IN ('copy', 'link', 'snippets_only')),
    file        TEXT,
    hash        TEXT NOT NULL,
    size        INTEGER NOT NULL,
    bookmark    BLOB,
    status      TEXT NOT NULL DEFAULT 'ok' CHECK (status IN ('ok', 'missing', 'changed')),
    kind        TEXT NOT NULL CHECK (kind IN ('pdf', 'docx', 'image')),
    pages       INTEGER,
    title       TEXT,
    year        INTEGER,
    region      TEXT,
    exam        TEXT,
    imported_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);
CREATE INDEX documents_hash ON documents(hash);

CREATE TABLE question_sources (
    question_id   INTEGER NOT NULL REFERENCES questions(id) ON DELETE CASCADE,
    document_id   INTEGER NOT NULL REFERENCES documents(id) ON DELETE RESTRICT,
    page          INTEGER,
    rects         TEXT NOT NULL DEFAULT '[]',
    snippet_asset INTEGER NOT NULL REFERENCES assets(id)
);

-- 全文搜索：rowid = questions.id；text 是 search_text() 抽出的纯文本，汉字之间加了空格
CREATE VIRTUAL TABLE questions_fts USING fts5(text, tokenize = 'unicode61 remove_diacritics 2');

INSERT INTO subjects (name, "order") VALUES
    ('数学', 1), ('物理', 2), ('化学', 3), ('生物', 4),
    ('语文', 5), ('英语', 6), ('历史', 7), ('地理', 8), ('政治', 9);
"#,
    // 第 2 版：为共享和同步留 uuid、revision（plan.md 第 4 节、5.10）；
    // 已有的行由 Library::backfill_uuids 补上 uuid。知识点同一层不重名。
    r#"
ALTER TABLE questions ADD COLUMN uuid TEXT;
ALTER TABLE questions ADD COLUMN revision INTEGER NOT NULL DEFAULT 1;
ALTER TABLE knowledge_points ADD COLUMN uuid TEXT;
ALTER TABLE papers ADD COLUMN uuid TEXT;
ALTER TABLE tags ADD COLUMN uuid TEXT;
CREATE UNIQUE INDEX questions_uuid ON questions(uuid);
CREATE UNIQUE INDEX knowledge_points_uuid ON knowledge_points(uuid);
CREATE UNIQUE INDEX papers_uuid ON papers(uuid);
CREATE UNIQUE INDEX tags_uuid ON tags(uuid);
CREATE UNIQUE INDEX knowledge_points_sibling_name
    ON knowledge_points(subject, ifnull(parent_id, 0), name);
"#,
    // 第 3 版：配图（plan.md 5.2）。文件按内容哈希命名（<sha256>.<扩展名>），同一张图只存一份；
    // file 就是题目里引用配图用的“键”。TikZ 存源码（.tex），rendered 是编译出的 SVG。
    r#"
ALTER TABLE assets ADD COLUMN width REAL;
ALTER TABLE assets ADD COLUMN height REAL;
ALTER TABLE assets ADD COLUMN created_at TEXT;
CREATE UNIQUE INDEX assets_file ON assets(file);
"#,
    // 第 4 版：组卷（plan.md 5.4）。试卷记修改时间；大题可以写自己的说明（不写就自动生成“本题共…”）
    r#"
ALTER TABLE papers ADD COLUMN updated_at TEXT;
ALTER TABLE paper_sections ADD COLUMN note TEXT;
UPDATE papers SET updated_at = created_at WHERE updated_at IS NULL;
"#,
];

/// 有 uuid 列的表（第 2 版起）
pub const UUID_TABLES: &[&str] = &["questions", "knowledge_points", "papers", "tags"];
