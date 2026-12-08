import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { api, errorText, inTauri } from "./api";
import { kpPath, newQuestion } from "./body";
import { addFigures, figureFromAsset, importFiles } from "./figures";
import type { GradeGroup, KnowledgePoint, LibraryInfo, Question, QuestionFilter, QuestionPage, QuestionType } from "./types";
import { QuestionStream } from "./components/QuestionStream";
import { QuestionEditor } from "./components/QuestionEditor";
import { ConfirmDialog, type ConfirmRequest } from "./components/ConfirmDialog";
import { Sidebar, type Scope } from "./components/Sidebar";
import { TypeManager } from "./components/TypeManager";
import { Icon } from "./components/Icon";

const PAGE_SIZE = 100;
const SUBJECT_KEY = "papersmith.subject";

export default function App() {
  const [info, setInfo] = useState<LibraryInfo | null>(null);
  const [types, setTypes] = useState<QuestionType[]>([]);
  const [kps, setKps] = useState<KnowledgePoint[]>([]);
  const [fatal, setFatal] = useState<string | null>(null);

  const [subject, setSubject] = useState(() => localStorage.getItem(SUBJECT_KEY) ?? "数学");
  const [scope, setScope] = useState<Scope>({ kind: "all" });
  const [tag, setTag] = useState<string | undefined>();
  const [typeFilter, setTypeFilter] = useState<string | undefined>();
  const [difficulty, setDifficulty] = useState<number | undefined>();
  const [query, setQuery] = useState("");
  const [debouncedQuery, setDebouncedQuery] = useState("");
  const [page, setPage] = useState<QuestionPage>({ items: [], total: 0 });
  const [limit, setLimit] = useState(PAGE_SIZE);

  const [draft, setDraft] = useState<Question | null>(null);
  const [saved, setSaved] = useState<string>("");
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [teacher, setTeacher] = useState(true);
  const [confirm, setConfirm] = useState<ConfirmRequest | null>(null);
  const [typesOpen, setTypesOpen] = useState(false);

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

  const reloadTypes = useCallback(async () => {
    const t = await api.listQuestionTypes();
    setTypes(t);
    return t;
  }, []);
  const reloadKps = useCallback(() => api.listKnowledgePoints().then(setKps).catch((e) => setError(errorText(e))), []);
  // 按年级看：当前学科每个年级的题数和各知识点题数；题目、知识点变了都要重新取
  const [grades, setGrades] = useState<GradeGroup[]>([]);
  const [gradesVersion, setGradesVersion] = useState(0);
  useEffect(() => {
    api.listGrades(subject || undefined).then(setGrades).catch(() => {});
  }, [subject, gradesVersion, kps]);
  const reloadGrades = () => setGradesVersion((v) => v + 1);
  const reloadInfo = useCallback(() => api.libraryInfo().then(setInfo).catch(() => {}), []);

  // 启动
  useEffect(() => {
    Promise.all([api.libraryInfo(), reloadTypes(), api.listKnowledgePoints()])
      .then(([i, , k]) => {
        setInfo(i);
        setKps(k);
      })
      .catch((e) => setFatal(errorText(e)));
  }, [reloadTypes]);

  useEffect(() => localStorage.setItem(SUBJECT_KEY, subject), [subject]);

  // 搜索框停止输入 0.2 秒后再搜
  useEffect(() => {
    const t = setTimeout(() => setDebouncedQuery(query.trim()), 200);
    return () => clearTimeout(t);
  }, [query]);

  const filter: QuestionFilter = useMemo(
    () => ({
      query: debouncedQuery || undefined,
      subject: subject || undefined,
      type_id: typeFilter,
      difficulty,
      tag,
      knowledge_point: scope.kind === "kp" ? scope.id : scope.kind === "grade" ? scope.kp : undefined,
      unclassified: scope.kind === "unclassified" || undefined,
      grade: scope.kind === "grade" && scope.grade !== null ? scope.grade : undefined,
      ungraded: (scope.kind === "grade" && scope.grade === null) || undefined,
    }),
    [debouncedQuery, subject, typeFilter, difficulty, tag, scope],
  );

  const reload = useCallback(async () => {
    try {
      setPage(await api.listQuestions({ ...filter, limit }));
    } catch (e) {
      setError(errorText(e));
    }
  }, [filter, limit]);

  // 换了筛选条件就回到只显示前 100 道
  useEffect(() => setLimit(PAGE_SIZE), [filter]);

  // 按标签、搜索、题型、难度筛选时，看看别的学科还有没有符合条件的题
  const [otherSubjects, setOtherSubjects] = useState(0);
  useEffect(() => {
    const narrowing = filter.query || filter.tag || filter.type_id || filter.difficulty;
    if (!info || !filter.subject || !narrowing || filter.knowledge_point || filter.unclassified) {
      setOtherSubjects(0);
      return;
    }
    let alive = true;
    api
      .listQuestions({ ...filter, subject: undefined, limit: 1 })
      .then((all) => alive && setOtherSubjects(Math.max(0, all.total - page.total)))
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, [info, filter, page.total]);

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

  const close = async () => {
    if (await confirmDiscard()) open(null);
  };

  const create = async () => {
    if (!(await confirmDiscard())) return;
    const t = types.find((x) => x.id === (typeFilter ?? "single_choice")) ?? types[0];
    const kpId = scope.kind === "kp" ? scope.id : scope.kind === "grade" ? scope.kp : undefined;
    const kp = kpId !== undefined ? kps.find((k) => k.id === kpId) : undefined;
    if (!t) return;
    const q = newQuestion(t, kp?.subject ?? (subject || "数学"), kp ? [kp.id] : []);
    // 在某个年级下新建：自动填上这个年级
    if (scope.kind === "grade" && scope.grade) q.grade = scope.grade;
    open(q);
  };

  const save = async () => {
    if (!draft || !dirty) return;
    try {
      const q = await api.saveQuestion(draft);
      open(q);
      flash("已保存");
      reload();
      reloadKps();
      reloadGrades();
      reloadInfo();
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
      reloadKps();
      reloadGrades();
    } catch (e) {
      setError(errorText(e));
    }
  };

  // ⌘S 保存、⌘N 新建（Windows 上是 Ctrl）
  // ↑ ↓ 换上一道、下一道题，Esc 关闭编辑面板（光标在输入框里时不管）
  const step = (d: number) => {
    const items = page.items;
    if (!items.length) return;
    const i = draft ? items.findIndex((q) => q.id === draft.id) : -1;
    const next = items[Math.max(0, Math.min(items.length - 1, i + d))];
    if (next?.id != null) select(next.id);
  };
  const keys = useRef({ save, create, step, close });
  keys.current = { save, create, step, close };
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const typing = e.target instanceof HTMLElement && e.target.closest("input, textarea, select, [contenteditable]");
      const overlay = document.querySelector(".modal, .sheet");
      if (!typing && !overlay && !e.metaKey && !e.ctrlKey && !e.altKey) {
        if (e.key === "ArrowDown" || e.key === "ArrowUp") {
          e.preventDefault();
          keys.current.step(e.key === "ArrowDown" ? 1 : -1);
          return;
        }
        if (e.key === "Escape") {
          keys.current.close();
          return;
        }
      }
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

  const subjectKps = useMemo(() => kps.filter((k) => k.subject === subject), [kps, subject]);

  const gradeName = (g: string | null) => g ?? "未填年级";
  const scopeTitle =
    scope.kind === "all"
      ? "全部题目"
      : scope.kind === "unclassified"
        ? "未归类"
        : scope.kind === "kp"
          ? kpPath(kps, scope.id).slice(-1)[0] ?? "知识点"
          : scope.kp !== undefined
            ? kpPath(kps, scope.kp).slice(-1)[0] ?? "知识点"
            : gradeName(scope.grade);
  const scopePath =
    scope.kind === "kp"
      ? [subject, ...kpPath(kps, scope.id).slice(0, -1)].filter(Boolean).join(" / ")
      : scope.kind === "grade"
        ? [subject || "所有学科", ...(scope.kp !== undefined ? [gradeName(scope.grade), ...kpPath(kps, scope.kp).slice(0, -1)] : [])].join(" / ")
        : subject || "所有学科";
  const filtering = !!(filter.query || filter.type_id || filter.difficulty || filter.tag);

  if (fatal) {
    return (
      <div className="fatal">
        <h1>打不开题库</h1>
        <p>{fatal}</p>
      </div>
    );
  }

  return (
    <div className="app">
      <Sidebar
        subjects={info?.subjects ?? []}
        subject={subject}
        onSubject={(s) => {
          setSubject(s);
          setScope({ kind: "all" });
        }}
        kps={subjectKps}
        grades={grades}
        onKpsChanged={reloadKps}
        scope={scope}
        onScope={setScope}
        tags={info?.tags ?? []}
        tag={tag}
        onTag={setTag}
        onOpenTypes={() => setTypesOpen(true)}
        ask={ask}
        onError={setError}
      />

      <main className="stream-pane">
        <header className="stream-bar" data-tauri-drag-region>
          <label className="search">
            <Icon name="search" />
            <input type="search" placeholder={`在“${scopeTitle}”里搜索`} value={query} onChange={(e) => setQuery(e.target.value)} />
          </label>
          <select className="bar-select" value={typeFilter ?? ""} onChange={(e) => setTypeFilter(e.target.value || undefined)} aria-label="题型">
            <option value="">所有题型</option>
            {types.map((t) => (
              <option key={t.id} value={t.id}>
                {t.name}
              </option>
            ))}
          </select>
          <select className="bar-select" value={difficulty ?? ""} onChange={(e) => setDifficulty(e.target.value ? Number(e.target.value) : undefined)} aria-label="难度">
            <option value="">所有难度</option>
            {[1, 2, 3, 4, 5].map((d) => (
              <option key={d} value={d}>
                难度 {d}
              </option>
            ))}
          </select>
          {tag && (
            <button type="button" className="filter-chip" onClick={() => setTag(undefined)} title="取消标签筛选">
              #{tag} <Icon name="close" size={10} />
            </button>
          )}
          <span className="spacer" data-tauri-drag-region />
          <div className="segmented">
            <button type="button" className={!teacher ? "on" : ""} onClick={() => setTeacher(false)}>
              学生版
            </button>
            <button type="button" className={teacher ? "on" : ""} onClick={() => setTeacher(true)}>
              教师版
            </button>
          </div>
          <button type="button" className="primary new-button" onClick={create} title="新建题目（⌘N）">
            <Icon name="plus" size={14} /> 新题
          </button>
        </header>
        {!draft && error && (
          <div className="error-bar" role="alert">
            <span>{error}</span>
            <button type="button" className="ghost-icon" onClick={() => setError(null)} title="关闭">
              <Icon name="close" size={12} />
            </button>
          </div>
        )}
        <QuestionStream
          title={scopeTitle}
          notice={
            otherSubjects > 0 && (
              <>
                其他学科还有 {otherSubjects} 道符合条件的题。
                <button type="button" className="link" onClick={() => setSubject("")}>
                  看全部学科
                </button>
              </>
            )
          }
          path={scopePath}
          items={page.items}
          total={page.total}
          draft={draft}
          types={types}
          kps={kps}
          teacher={teacher}
          onSelect={select}
          onFigures={(patch) => {
            if (!draft) return;
            const body = { ...draft.body, ...patch };
            delete body.figure_layout;
            setDraft({ ...draft, body });
          }}
          onDropImages={async (files) => {
            if (!draft) return;
            try {
              const assets = await importFiles(files);
              setDraft((d) => (d ? { ...d, body: addFigures(d.body, assets.map(figureFromAsset)) } : d));
            } catch (e) {
              setError(errorText(e));
            }
          }}
          onMore={() => setLimit((n) => n + PAGE_SIZE)}
          empty={
            filtering ? (
              <p>没有符合条件的题。</p>
            ) : (
              <>
                <p>这里还没有题。</p>
                <button type="button" className="text-button" onClick={create}>
                  <Icon name="plus" size={12} /> 录一道
                </button>
                <p className="library-path" title={info?.path}>
                  {inTauri ? `题库：${info?.path ?? ""}` : info?.path}
                </p>
              </>
            )
          }
        />
      </main>

      {draft && (
        <aside className="edit-pane">
          <header className="pane-head" data-tauri-drag-region>
            <span className="pane-title" data-tauri-drag-region>
              {draft.id === null ? "新题" : `第 ${Math.max(1, page.items.findIndex((q) => q.id === draft.id) + 1)} 题`}
              {dirty && <span className="dirty-dot" title="有未保存的修改" />}
            </span>
            <span className="head-actions">
              {notice && <span className="notice">{notice}</span>}
              <button type="button" className="icon-button" onClick={remove} title={draft.id === null ? "放弃这道新题" : "删除这道题"} aria-label="删除">
                <Icon name="trash" />
              </button>
              <button type="button" className="icon-button" onClick={close} title="关闭（Esc）" aria-label="关闭">
                <Icon name="close" />
              </button>
              <button type="button" className="primary" onClick={save} disabled={!dirty} title="保存（⌘S）">
                保存
              </button>
            </span>
          </header>
          {error && (
            <div className="error-bar" role="alert">
              <span>{error}</span>
              <button type="button" className="ghost-icon" onClick={() => setError(null)} title="关闭">
                <Icon name="close" size={12} />
              </button>
            </div>
          )}
          <QuestionEditor
            question={draft}
            types={types}
            subjects={info?.subjects ?? []}
            kps={kps}
            onChange={(q) => {
              setDraft(q);
              setError(null);
            }}
            onError={setError}
          />
        </aside>
      )}

      {typesOpen && <TypeManager types={types} onChanged={reloadTypes} onClose={() => setTypesOpen(false)} ask={ask} />}
      <ConfirmDialog request={confirm} />
    </div>
  );
}
