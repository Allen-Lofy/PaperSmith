import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { api, errorText, inTauri } from "./api";
import { newQuestion } from "./body";
import type { LibraryInfo, Question, QuestionFilter, QuestionPage, QuestionType } from "./types";
import { QuestionList } from "./components/QuestionList";
import { QuestionEditor } from "./components/QuestionEditor";
import { QuestionView } from "./components/QuestionView";
import { ConfirmDialog, type ConfirmRequest } from "./components/ConfirmDialog";

const PAGE_SIZE = 100;

export default function App() {
  const [info, setInfo] = useState<LibraryInfo | null>(null);
  const [types, setTypes] = useState<QuestionType[]>([]);
  const [fatal, setFatal] = useState<string | null>(null);

  const [filter, setFilter] = useState<QuestionFilter>({});
  const [query, setQuery] = useState("");
  const [page, setPage] = useState<QuestionPage>({ items: [], total: 0 });

  const [draft, setDraft] = useState<Question | null>(null);
  const [saved, setSaved] = useState<string>("");
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [teacher, setTeacher] = useState(true);
  const [confirm, setConfirm] = useState<ConfirmRequest | null>(null);

  const dirty = draft !== null && JSON.stringify(draft) !== saved;

  const ask = useCallback(
    (message: string, ok: string, danger = false) =>
      new Promise<boolean>((resolve) =>
        setConfirm({
          message,
          ok,
          danger,
          resolve: (v) => {
            setConfirm(null);
            resolve(v);
          },
        }),
      ),
    [],
  );

  // 启动：题库信息和题型
  useEffect(() => {
    Promise.all([api.libraryInfo(), api.listQuestionTypes()])
      .then(([i, t]) => {
        setInfo(i);
        setTypes(t);
      })
      .catch((e) => setFatal(errorText(e)));
  }, []);

  // 搜索框停止输入 0.2 秒后再搜
  useEffect(() => {
    const t = setTimeout(() => setFilter((f) => ({ ...f, query: query.trim() || undefined })), 200);
    return () => clearTimeout(t);
  }, [query]);

  const reload = useCallback(async () => {
    try {
      setPage(await api.listQuestions({ ...filter, limit: PAGE_SIZE }));
    } catch (e) {
      setError(errorText(e));
    }
  }, [filter]);

  useEffect(() => {
    if (info) reload();
  }, [info, reload]);

  const flash = (msg: string) => {
    setNotice(msg);
    setTimeout(() => setNotice((n) => (n === msg ? null : n)), 1800);
  };

  const confirmDiscard = async () => !dirty || (await ask("这道题改了还没保存，要放弃修改吗？", "放弃修改", true));

  const open = (q: Question | null) => {
    setDraft(q);
    setSaved(q ? JSON.stringify(q) : "");
    setError(null);
  };

  const select = async (id: number) => {
    if (id === draft?.id || !(await confirmDiscard())) return;
    try {
      open(await api.getQuestion(id));
    } catch (e) {
      setError(errorText(e));
    }
  };

  const create = async () => {
    if (!(await confirmDiscard())) return;
    const t = types.find((x) => x.id === (filter.type_id ?? "single_choice")) ?? types[0];
    if (t) open(newQuestion(t, filter.subject ?? "数学"));
  };

  const save = async () => {
    if (!draft) return;
    try {
      const q = await api.saveQuestion(draft);
      open(q);
      flash("已保存");
      reload();
      api.libraryInfo().then(setInfo).catch(() => {});
    } catch (e) {
      setError(errorText(e));
    }
  };

  const remove = async () => {
    if (!draft) return;
    if (draft.id === null) {
      if (await confirmDiscard()) open(null);
      return;
    }
    if (!(await ask(`删除这道题（编号 ${draft.id}）？删除后不能恢复。`, "删除", true))) return;
    try {
      await api.deleteQuestion(draft.id);
      open(null);
      flash("已删除");
      reload();
    } catch (e) {
      setError(errorText(e));
    }
  };

  // ⌘S 保存、⌘N 新建（Windows 上是 Ctrl）
  const keys = useRef({ save, create });
  keys.current = { save, create };
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!(e.metaKey || e.ctrlKey) || e.altKey || e.shiftKey) return;
      if (e.key === "s") {
        e.preventDefault();
        keys.current.save();
      } else if (e.key === "n") {
        e.preventDefault();
        keys.current.create();
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const typeName = useMemo(() => new Map(types.map((t) => [t.id, t.name])), [types]);

  if (fatal) {
    return (
      <div className="fatal">
        <h1>PaperSmith 打不开题库</h1>
        <p>{fatal}</p>
      </div>
    );
  }

  return (
    <div className="app">
      <header className="toolbar">
        <div className="brand">PaperSmith 卷匠</div>
        <input
          className="search"
          type="search"
          placeholder="搜索题干、选项、答案、解析"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
        />
        <button type="button" className="primary" onClick={create} title="新建题目（⌘N）">
          新建题目
        </button>
      </header>

      <main className="workspace">
        <aside className="list-pane">
          <div className="filters">
            <select value={filter.subject ?? ""} onChange={(e) => setFilter({ ...filter, subject: e.target.value || undefined })} aria-label="学科">
              <option value="">全部学科</option>
              {info?.subjects.map((s) => (
                <option key={s}>{s}</option>
              ))}
            </select>
            <select value={filter.type_id ?? ""} onChange={(e) => setFilter({ ...filter, type_id: e.target.value || undefined })} aria-label="题型">
              <option value="">全部题型</option>
              {types.map((t) => (
                <option key={t.id} value={t.id}>
                  {t.name}
                </option>
              ))}
            </select>
            <select
              value={filter.difficulty ?? ""}
              onChange={(e) => setFilter({ ...filter, difficulty: e.target.value ? Number(e.target.value) : undefined })}
              aria-label="难度"
            >
              <option value="">全部难度</option>
              {[1, 2, 3, 4, 5].map((d) => (
                <option key={d} value={d}>
                  难度 {d}
                </option>
              ))}
            </select>
            <select value={filter.tag ?? ""} onChange={(e) => setFilter({ ...filter, tag: e.target.value || undefined })} aria-label="标签">
              <option value="">全部标签</option>
              {info?.tags.map((t) => (
                <option key={t}>{t}</option>
              ))}
            </select>
          </div>
          <div className="list-count">
            {page.total} 道题{page.total > page.items.length ? `，显示前 ${page.items.length} 道` : ""}
          </div>
          {page.items.length > 0 ? (
            <QuestionList items={page.items} types={types} selectedId={draft?.id ?? null} onSelect={select} />
          ) : (
            <div className="empty">
              {filter.query || filter.subject || filter.type_id || filter.difficulty || filter.tag ? "没有符合条件的题" : "题库还是空的，点“新建题目”录第一道题"}
            </div>
          )}
        </aside>

        {draft ? (
          <>
            <section className="edit-pane">
              <div className="pane-head">
                <span className="pane-title">
                  {draft.id === null ? "新题" : `编辑 · ${typeName.get(draft.type_id) ?? ""}`}
                  {dirty && <span className="dirty" title="有未保存的修改"> ●</span>}
                </span>
                <span className="actions">
                  {notice && <span className="notice">{notice}</span>}
                  <button type="button" className="danger" onClick={remove}>
                    {draft.id === null ? "放弃" : "删除"}
                  </button>
                  <button type="button" className="primary" onClick={save} disabled={!dirty} title="保存（⌘S）">
                    保存
                  </button>
                </span>
              </div>
              {error && (
                <div className="error-bar" role="alert">
                  {error}
                  <button type="button" className="icon" onClick={() => setError(null)} title="关闭">
                    ×
                  </button>
                </div>
              )}
              <QuestionEditor
                question={draft}
                types={types}
                subjects={info?.subjects ?? []}
                onChange={(q) => {
                  setDraft(q);
                  setError(null);
                }}
              />
            </section>
            <section className="preview-pane">
              <div className="pane-head">
                <span className="pane-title">预览</span>
                <div className="segmented">
                  <button type="button" className={!teacher ? "on" : ""} onClick={() => setTeacher(false)}>
                    学生版
                  </button>
                  <button type="button" className={teacher ? "on" : ""} onClick={() => setTeacher(true)}>
                    教师版
                  </button>
                </div>
              </div>
              <div className="paper">
                <QuestionView question={draft} teacher={teacher} />
              </div>
            </section>
          </>
        ) : (
          <section className="placeholder">
            <p>在左边选一道题，或者新建一道。</p>
            <p className="dim">⌘N 新建 · ⌘S 保存</p>
          </section>
        )}
      </main>

      <footer className="statusbar">
        <span title={info?.path}>{inTauri ? `题库：${info?.path ?? "…"}` : info?.path}</span>
      </footer>
      <ConfirmDialog request={confirm} />
    </div>
  );
}
