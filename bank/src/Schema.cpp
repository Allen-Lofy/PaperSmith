#include "Schema.h"

// 题库的表结构。每一版一段 SQL，按次序执行，PRAGMA user_version 记着做到第几版。
// 前 5 版和旧 PaperSmith 一字不差，所以能打开它的题库。发布过的版本不再改，要改就往后加。
const std::vector<const char *> &migrations() {
    static const std::vector<const char *> all{
        // 第 1 版：全部表
        R"sql(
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
)sql",
        // 第 2 版：为共享和同步留 uuid、revision；
        // 已有的行由 Bank::fillUuids 补上 uuid。知识点同一层不重名。
        R"sql(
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
)sql",
        // 第 3 版：配图。文件按内容哈希命名（<sha256>.<扩展名>），同一张图只存一份；
        // file 就是题目里引用配图用的“键”。TikZ 存源码（.tex），rendered 是编译出的 SVG。
        R"sql(
ALTER TABLE assets ADD COLUMN width REAL;
ALTER TABLE assets ADD COLUMN height REAL;
ALTER TABLE assets ADD COLUMN created_at TEXT;
CREATE UNIQUE INDEX assets_file ON assets(file);
)sql",
        // 第 4 版：组卷。试卷记修改时间；大题可以写自己的说明（不写就自动生成“本题共…”）
        R"sql(
ALTER TABLE papers ADD COLUMN updated_at TEXT;
ALTER TABLE paper_sections ADD COLUMN note TEXT;
UPDATE papers SET updated_at = created_at WHERE updated_at IS NULL;
)sql",
        // 第 5 版：导入。原卷存在 sources/，documents 记一份；
        // 每页的识别状态，识别出的草稿（校对后入库，记住出处）。坐标都按页面宽高的比例存。
        R"sql(
ALTER TABLE documents ADD COLUMN importing INTEGER NOT NULL DEFAULT 1;
CREATE TABLE import_pages (
    document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    page        INTEGER NOT NULL,
    status      TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'done', 'empty', 'error')),
    error       TEXT,
    PRIMARY KEY (document_id, page)
);
CREATE TABLE import_drafts (
    id          INTEGER PRIMARY KEY,
    document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    page        INTEGER NOT NULL,
    idx         INTEGER NOT NULL,
    question    TEXT NOT NULL,
    layout      TEXT NOT NULL DEFAULT '{}',
    status      TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'saved', 'skipped')),
    question_id INTEGER REFERENCES questions(id) ON DELETE SET NULL
);
CREATE INDEX import_drafts_page ON import_drafts(document_id, page);
)sql",
        // 第 6 版（新版 PaperSmith）：
        // 回收站；变式记着原题的 uuid；带格式的一份正文，只在 rich_revision 等于 revision 时能用；
        // 试卷分“自己组的”和“收进来的原卷”，记年级和考试日期；章节可以带年级；查重用的指纹。
        R"sql(
ALTER TABLE questions ADD COLUMN deleted_at TEXT;
ALTER TABLE questions ADD COLUMN variant_of TEXT;
ALTER TABLE questions ADD COLUMN rich TEXT;
ALTER TABLE questions ADD COLUMN rich_revision INTEGER;
ALTER TABLE knowledge_points ADD COLUMN grade TEXT;
ALTER TABLE papers ADD COLUMN kind TEXT NOT NULL DEFAULT 'made' CHECK (kind IN ('made', 'collected'));
ALTER TABLE papers ADD COLUMN grade TEXT;
ALTER TABLE papers ADD COLUMN held_on TEXT;
CREATE TABLE prints (
    question_id INTEGER PRIMARY KEY REFERENCES questions(id) ON DELETE CASCADE,
    exact       TEXT NOT NULL,
    shape       TEXT NOT NULL,
    sketch      BLOB NOT NULL
);
CREATE INDEX prints_exact ON prints(exact);
CREATE INDEX prints_shape ON prints(shape);
CREATE INDEX paper_items_question ON paper_items(question_id);
CREATE INDEX question_knowledge_points_kp ON question_knowledge_points(kp_id);
CREATE INDEX questions_updated ON questions(updated_at DESC, id DESC);
)sql",
        // 第 7 版：资料在磁盘上，暂时找不到的文件保留关联。
        R"sql(
CREATE TABLE material_files (
    id         INTEGER PRIMARY KEY,
    path       TEXT NOT NULL,
    size       INTEGER NOT NULL,
    modified   INTEGER NOT NULL,
    hash       BLOB NOT NULL,
    kind       TEXT NOT NULL,
    missing    INTEGER NOT NULL DEFAULT 0,
    has_text   INTEGER NOT NULL DEFAULT 0,
    scan_group INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX material_live_path ON material_files(path) WHERE missing = 0;
CREATE INDEX material_old_path ON material_files(path, missing, hash);
CREATE INDEX material_scan_group ON material_files(missing, kind, scan_group);
CREATE TABLE material_folders (path TEXT PRIMARY KEY);
CREATE TABLE material_topics (
    file_id INTEGER NOT NULL REFERENCES material_files(id) ON DELETE CASCADE,
    kp_id   INTEGER NOT NULL REFERENCES knowledge_points(id) ON DELETE CASCADE,
    PRIMARY KEY (file_id, kp_id)
);
CREATE INDEX material_topics_kp ON material_topics(kp_id, file_id);
CREATE TABLE material_tags (
    file_id INTEGER NOT NULL REFERENCES material_files(id) ON DELETE CASCADE,
    tag     TEXT NOT NULL,
    PRIMARY KEY (file_id, tag)
);
CREATE TABLE material_questions (
    file_id     INTEGER NOT NULL REFERENCES material_files(id) ON DELETE CASCADE,
    question_id INTEGER NOT NULL REFERENCES questions(id) ON DELETE CASCADE,
    PRIMARY KEY (file_id, question_id)
);
CREATE INDEX material_questions_question ON material_questions(question_id, file_id);
CREATE VIRTUAL TABLE material_fts USING fts5(name, body, tokenize = 'unicode61 remove_diacritics 2');
CREATE TRIGGER material_delete AFTER DELETE ON material_files BEGIN
    DELETE FROM material_fts WHERE rowid = old.id;
END;
)sql",
        // 第 8 版：识别原稿和校对草稿分开存。
        R"sql(
CREATE TABLE reading_jobs (
    id       INTEGER PRIMARY KEY AUTOINCREMENT,
    file_id  INTEGER NOT NULL UNIQUE REFERENCES material_files(id) ON DELETE CASCADE,
    paused   INTEGER NOT NULL DEFAULT 0,
    defaults TEXT NOT NULL DEFAULT '{}'
);
CREATE TABLE reading_pages (
    job_id INTEGER NOT NULL REFERENCES reading_jobs(id) ON DELETE CASCADE,
    page   INTEGER NOT NULL,
    status TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'reading', 'done', 'empty', 'failed')),
    error  TEXT,
    raw    TEXT,
    skipped INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (job_id, page)
);
CREATE TABLE reading_drafts (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    job_id      INTEGER NOT NULL,
    page        INTEGER NOT NULL,
    idx         INTEGER NOT NULL,
    seq         INTEGER NOT NULL DEFAULT 0,
    question    TEXT NOT NULL,
    layout      TEXT NOT NULL,
    members     TEXT NOT NULL,
    fixed       INTEGER NOT NULL DEFAULT 0,
    status      TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'saved', 'skipped')),
    question_id INTEGER REFERENCES questions(id) ON DELETE SET NULL,
    FOREIGN KEY (job_id, page) REFERENCES reading_pages(job_id, page) ON DELETE CASCADE
);
CREATE INDEX reading_drafts_order ON reading_drafts(job_id, page, idx, seq);
)sql",
        // 第 9 版：草稿帮手的进度和结果独立于识别原稿。
        R"sql(
CREATE TABLE draft_help (
    draft_id INTEGER NOT NULL REFERENCES reading_drafts(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('solve', 'redraw')),
    status TEXT NOT NULL CHECK (status IN ('', 'waiting', 'working', 'done', 'failed')),
    requested INTEGER NOT NULL DEFAULT 0,
    ticket INTEGER NOT NULL DEFAULT 0,
    error TEXT NOT NULL DEFAULT '',
    result TEXT NOT NULL DEFAULT '{}',
    PRIMARY KEY (draft_id, kind)
);
)sql",
        // 第 10 版：整批放卷的清单和已经复制的位置。
        R"sql(
CREATE INDEX material_live_hash ON material_files(hash) WHERE missing = 0;
ALTER TABLE reading_jobs ADD COLUMN needs_open INTEGER NOT NULL DEFAULT 0;
ALTER TABLE reading_jobs ADD COLUMN collected_paper INTEGER REFERENCES papers(id) ON DELETE SET NULL;
CREATE TABLE reading_batches (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    defaults TEXT NOT NULL,
    skipped TEXT NOT NULL
);
CREATE TABLE reading_batch_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    batch INTEGER NOT NULL REFERENCES reading_batches(id) ON DELETE CASCADE,
    sources TEXT NOT NULL,
    target TEXT NOT NULL,
    prepared TEXT NOT NULL DEFAULT '',
    hash BLOB,
    photos BLOB,
    assembled_hash BLOB,
    job INTEGER REFERENCES reading_jobs(id) ON DELETE SET NULL,
    error TEXT NOT NULL DEFAULT '',
    pending INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX reading_batch_pending ON reading_batch_items(pending, id);
CREATE INDEX reading_batch_items_batch ON reading_batch_items(batch, id);
CREATE INDEX reading_batch_items_job ON reading_batch_items(job);
CREATE INDEX reading_batch_photo_set ON reading_batch_items(photos) WHERE photos IS NOT NULL;
)sql",
        // 第 11 版：给草稿归章节的进度和结果。result 里是章节编号，或者要新建的从上到下的名字
        R"sql(
CREATE TABLE draft_topics (
    draft_id INTEGER PRIMARY KEY REFERENCES reading_drafts(id) ON DELETE CASCADE,
    status TEXT NOT NULL CHECK (status IN ('', 'waiting', 'working', 'done', 'failed')),
    requested INTEGER NOT NULL DEFAULT 0,
    ticket INTEGER NOT NULL DEFAULT 0,
    error TEXT NOT NULL DEFAULT '',
    result TEXT NOT NULL DEFAULT '[]'
);
CREATE INDEX draft_topics_ticket ON draft_topics(ticket);
)sql",
    };
    return all;
}
