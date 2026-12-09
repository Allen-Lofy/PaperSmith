// 左侧栏：学科、全部 / 未归类、知识点树（新建、改名、拖动、删除）、标签、题型管理入口。

import { useEffect, useMemo, useRef, useState } from "react";
import { api, errorText } from "../api";
import type { GradeGroup, KnowledgePoint, PaperSummary } from "../types";
import { num } from "../papers";
import { Icon } from "./Icon";

export type Scope =
  | { kind: "all" }
  | { kind: "unclassified" }
  | { kind: "kp"; id: number }
  /** 某个年级（null = 没填年级），可以再选这个年级下的某个知识点 */
  | { kind: "grade"; grade: string | null; kp?: number };

interface Props {
  subjects: string[];
  subject: string;
  onSubject: (s: string) => void;
  kps: KnowledgePoint[];
  onKpsChanged: () => void;
  scope: Scope;
  onScope: (s: Scope) => void;
  tags: string[];
  tag: string | undefined;
  onTag: (t: string | undefined) => void;
  /** 按年级看：每个年级的题数和各知识点的题数 */
  grades: GradeGroup[];
  onOpenTypes: () => void;
  /** 试卷 */
  papers: PaperSummary[];
  /** 正在看的试卷（看题库时是 null） */
  openPaper: number | null;
  onOpenPaper: (id: number) => void;
  onNewPaper: () => void;
  ask: (message: string, ok: string, danger?: boolean) => Promise<boolean>;
  onError: (msg: string) => void;
}

const FOLD_KEY = "papersmith.sidebar.folded";

type Drop = { id: number; zone: "before" | "inside" | "after" } | null;

export function Sidebar(props: Props) {
  const { kps, subject, scope, onScope, onKpsChanged, onError, ask } = props;
  const [expanded, setExpanded] = useState<Set<number>>(new Set());
  const [editing, setEditing] = useState<number | "new-root" | { parent: number } | null>(null);
  const [menu, setMenu] = useState<number | null>(null);
  const [dragging, setDragging] = useState<number | null>(null);
  // 侧栏各组折叠起来的，记在本机
  const [folded, setFolded] = useState<Set<string>>(() => {
    try {
      return new Set(JSON.parse(localStorage.getItem(FOLD_KEY) ?? "[]"));
    } catch {
      return new Set();
    }
  });
  const toggleFold = (name: string) =>
    setFolded((f) => {
      const n = new Set(f);
      if (n.has(name)) n.delete(name);
      else n.add(name);
      localStorage.setItem(FOLD_KEY, JSON.stringify([...n]));
      return n;
    });
  // 年级下面展开了哪些（年级本身，以及年级里的知识点），键如 "高一"、"高一/12"
  const [gradeOpen, setGradeOpen] = useState<Set<string>>(new Set());
  const toggleGrade = (key: string) =>
    setGradeOpen((s) => {
      const n = new Set(s);
      if (n.has(key)) n.delete(key);
      else n.add(key);
      return n;
    });
  const [drop, setDrop] = useState<Drop>(null);

  const children = useMemo(() => {
    const m = new Map<number | null, KnowledgePoint[]>();
    for (const k of kps) {
      const list = m.get(k.parent_id) ?? [];
      list.push(k);
      m.set(k.parent_id, list);
    }
    for (const list of m.values()) list.sort((a, b) => a.order - b.order || a.id - b.id);
    return m;
  }, [kps]);

  // 含下级的题数（一道题挂在多个子知识点上会重复计，只作参考）
  const totals = useMemo(() => {
    const memo = new Map<number, number>();
    const total = (k: KnowledgePoint): number => {
      const hit = memo.get(k.id);
      if (hit !== undefined) return hit;
      const n = k.question_count + (children.get(k.id) ?? []).reduce((s, c) => s + total(c), 0);
      memo.set(k.id, n);
      return n;
    };
    kps.forEach(total);
    return memo;
  }, [kps, children]);

  // 换学科（或第一次拿到知识点）时默认展开第一层
  const expandedFor = useRef<string | null>(null);
  useEffect(() => {
    const roots = children.get(null) ?? [];
    if (expandedFor.current === subject || roots.length === 0) return;
    expandedFor.current = subject;
    setExpanded(new Set(roots.map((k) => k.id)));
  }, [subject, children]);

  const toggle = (id: number) =>
    setExpanded((s) => {
      const n = new Set(s);
      if (n.has(id)) n.delete(id);
      else n.add(id);
      return n;
    });

  const run = async (f: () => Promise<unknown>) => {
    try {
      await f();
      onKpsChanged();
      return true;
    } catch (e) {
      onError(errorText(e));
      return false;
    }
  };

  const create = (parent: number | null, name: string) =>
    run(async () => {
      if (!name.trim()) return;
      const k = await api.createKnowledgePoint(subject, parent, name);
      if (parent !== null) setExpanded((s) => new Set(s).add(parent));
      onScope({ kind: "kp", id: k.id });
    });

  const remove = async (k: KnowledgePoint) => {
    setMenu(null);
    const u = await api.knowledgePointUsage(k.id);
    const parts = [u.descendants ? `连同 ${u.descendants} 个下级知识点` : "", u.questions ? `${u.questions} 道题会变成未归类（题不会删）` : ""].filter(Boolean);
    const ok = await ask(`删除知识点“${k.name}”？${parts.length ? parts.join("，") + "。" : ""}`, "删除", true);
    if (!ok) return;
    if (await run(() => api.deleteKnowledgePoint(k.id))) {
      if (scope.kind === "kp") onScope({ kind: "all" });
    }
  };

  const applyDrop = async (d: NonNullable<Drop>, id: number) => {
    if (d.id === id) return;
    const target = kps.find((k) => k.id === d.id)!;
    if (d.zone === "inside") {
      const n = (children.get(target.id) ?? []).filter((c) => c.id !== id).length;
      await run(() => api.moveKnowledgePoint(id, target.id, n));
      setExpanded((s) => new Set(s).add(target.id));
    } else {
      const siblings = (children.get(target.parent_id) ?? []).filter((c) => c.id !== id);
      const i = siblings.findIndex((c) => c.id === target.id) + (d.zone === "after" ? 1 : 0);
      await run(() => api.moveKnowledgePoint(id, target.parent_id, i));
    }
  };

  /** 按住知识点拖动：移动超过 5 像素才开始；落在别的知识点的上部、中间、下部 = 放到它前面、里面、后面。
   *  用鼠标事件自己处理，不用浏览器拖放（Mac 程序里浏览器拖放不稳定）。 */
  const startDrag = (e: React.PointerEvent, k: KnowledgePoint) => {
    if (e.button !== 0 || editing === k.id || (e.target as HTMLElement).closest("button, input")) return;
    const row = e.currentTarget as HTMLElement;
    const sx = e.clientX;
    const sy = e.clientY;
    let started = false;
    let current: Drop = null;
    const zoneAt = (x: number, y: number): Drop => {
      const el = document.elementFromPoint(x, y)?.closest<HTMLElement>("[data-kp]");
      if (!el) return null;
      const id = Number(el.dataset.kp);
      if (id === k.id) return null;
      const r = el.getBoundingClientRect();
      const t = (y - r.top) / r.height;
      return { id, zone: t < 0.28 ? "before" : t > 0.72 ? "after" : "inside" };
    };
    const move = (ev: PointerEvent) => {
      if (!started && Math.hypot(ev.clientX - sx, ev.clientY - sy) < 5) return;
      if (!started) {
        started = true;
        setDragging(k.id);
        try {
          row.setPointerCapture(ev.pointerId);
        } catch {
          // 没有指针捕获也能拖
        }
      }
      current = zoneAt(ev.clientX, ev.clientY);
      setDrop(current);
    };
    const stop = () => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      window.removeEventListener("keydown", esc);
      setDragging(null);
      setDrop(null);
    };
    const up = () => {
      const d = current;
      const was = started;
      stop();
      if (was && d) {
        // 拖完后的那次点击不要当成“选中知识点”
        suppressClick.current = true;
        applyDrop(d, k.id);
      }
    };
    const esc = (ev: KeyboardEvent) => ev.key === "Escape" && stop();
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
    window.addEventListener("keydown", esc);
  };
  const suppressClick = useRef(false);

  /** 一组的标题：点一下折叠或展开，折叠时显示数量 */
  const sectionHead = (name: string, title: string, count?: number, tools?: React.ReactNode) => (
    <div className="nav-section">
      <button type="button" className="section-toggle" aria-expanded={!folded.has(name)} onClick={() => toggleFold(name)}>
        <Icon name={folded.has(name) ? "chevronRight" : "chevronDown"} size={11} />
        <span>{title}</span>
        {count !== undefined && folded.has(name) && <span className="nav-count">{count}</span>}
      </button>
      {!folded.has(name) && tools}
    </div>
  );

  /** 年级下面的知识点：只列这个年级有题的（含下级），数量只算这个年级 */
  const renderGrade = (g: GradeGroup) => {
    const key = g.grade ?? "";
    const direct = new Map(g.knowledge_points);
    const memo = new Map<number, number>();
    const total = (k: KnowledgePoint): number => {
      const hit = memo.get(k.id);
      if (hit !== undefined) return hit;
      const n = (direct.get(k.id) ?? 0) + (children.get(k.id) ?? []).reduce((s, c) => s + total(c), 0);
      memo.set(k.id, n);
      return n;
    };
    const open = gradeOpen.has(key);
    const selected = scope.kind === "grade" && scope.grade === g.grade && scope.kp === undefined;
    const node = (k: KnowledgePoint, depth: number): React.ReactNode => {
      if (total(k) === 0) return null;
      const kids = (children.get(k.id) ?? []).filter((c) => total(c) > 0);
      const kkey = `${key}/${k.id}`;
      const kOpen = gradeOpen.has(kkey);
      const sel = scope.kind === "grade" && scope.grade === g.grade && scope.kp === k.id;
      return (
        <li key={k.id}>
          <div
            className={`nav-row tree-row${sel ? " selected" : ""}`}
            style={{ paddingLeft: 8 + depth * 14 }}
            onClick={() => onScope({ kind: "grade", grade: g.grade, kp: k.id })}
          >
            <button
              type="button"
              className={`twisty${kids.length ? "" : " empty"}`}
              tabIndex={-1}
              aria-label={kOpen ? "收起" : "展开"}
              onClick={(e) => {
                e.stopPropagation();
                toggleGrade(kkey);
              }}
            >
              {kids.length > 0 && <Icon name={kOpen ? "chevronDown" : "chevronRight"} size={12} />}
            </button>
            <span className="nav-label" title={k.name}>
              {k.name}
            </span>
            <span className="nav-count">{total(k)}</span>
          </div>
          {kOpen && kids.length > 0 && <ul role="group">{kids.map((c) => node(c, depth + 1))}</ul>}
        </li>
      );
    };
    const tops = (children.get(null) ?? []).filter((k) => total(k) > 0);
    return (
      <li key={key}>
        <div className={`nav-row tree-row${selected ? " selected" : ""}`} style={{ paddingLeft: 8 }} onClick={() => onScope({ kind: "grade", grade: g.grade })}>
          <button
            type="button"
            className={`twisty${tops.length ? "" : " empty"}`}
            tabIndex={-1}
            aria-label={open ? "收起" : "展开"}
            onClick={(e) => {
              e.stopPropagation();
              toggleGrade(key);
            }}
          >
            {tops.length > 0 && <Icon name={open ? "chevronDown" : "chevronRight"} size={12} />}
          </button>
          <span className="nav-label">{g.grade ?? "未填年级"}</span>
          <span className="nav-count">{g.count}</span>
        </div>
        {open && tops.length > 0 && <ul role="group">{tops.map((k) => node(k, 1))}</ul>}
      </li>
    );
  };

  const renderNode = (k: KnowledgePoint, depth: number) => {
    const kids = children.get(k.id) ?? [];
    const open = expanded.has(k.id);
    const selected = scope.kind === "kp" && scope.id === k.id;
    const dropClass = drop?.id === k.id ? ` drop-${drop.zone}` : "";
    return (
      <li key={k.id} role="treeitem" aria-expanded={kids.length ? open : undefined} aria-selected={selected}>
        <div
          className={`nav-row tree-row${selected ? " selected" : ""}${dropClass}`}
          style={{ paddingLeft: 8 + depth * 14 }}
          data-kp={k.id}
          onPointerDown={(e) => startDrag(e, k)}
          onClick={() => {
            if (suppressClick.current) {
              suppressClick.current = false;
              return;
            }
            onScope({ kind: "kp", id: k.id });
          }}
          onDoubleClick={() => setEditing(k.id)}
        >
          <button
            type="button"
            className={`twisty${kids.length ? "" : " empty"}`}
            tabIndex={-1}
            aria-label={open ? "收起" : "展开"}
            onClick={(e) => {
              e.stopPropagation();
              toggle(k.id);
            }}
          >
            {kids.length > 0 && <Icon name={open ? "chevronDown" : "chevronRight"} size={12} />}
          </button>
          {editing === k.id ? (
            <InlineInput
              initial={k.name}
              onDone={async (name) => {
                setEditing(null);
                if (name !== null && name.trim() && name.trim() !== k.name) await run(() => api.renameKnowledgePoint(k.id, name));
              }}
            />
          ) : (
            <span className="nav-label" title={k.name}>
              {k.name}
            </span>
          )}
          <span className="nav-count">{totals.get(k.id) || ""}</span>
          <span className="row-tools">
            <button
              type="button"
              className="ghost-icon"
              title="添加下级知识点"
              onClick={(e) => {
                e.stopPropagation();
                setExpanded((s) => new Set(s).add(k.id));
                setEditing({ parent: k.id });
              }}
            >
              <Icon name="plus" size={13} />
            </button>
            <button
              type="button"
              className="ghost-icon"
              title="更多"
              onClick={(e) => {
                e.stopPropagation();
                setMenu(menu === k.id ? null : k.id);
              }}
            >
              <Icon name="more" size={13} />
            </button>
          </span>
          {menu === k.id && (
            <Menu onClose={() => setMenu(null)}>
              <button type="button" onClick={() => (setMenu(null), setEditing(k.id))}>
                <Icon name="pencil" size={13} /> 改名
              </button>
              <button type="button" className="danger" onClick={() => remove(k)}>
                <Icon name="trash" size={13} /> 删除
              </button>
            </Menu>
          )}
        </div>
        {open && (kids.length > 0 || (typeof editing === "object" && editing?.parent === k.id)) && (
          <ul role="group">
            {kids.map((c) => renderNode(c, depth + 1))}
            {typeof editing === "object" && editing?.parent === k.id && (
              <li>
                <div className="nav-row tree-row" style={{ paddingLeft: 8 + (depth + 1) * 14 }}>
                  <span className="twisty empty" />
                  <InlineInput
                    initial=""
                    placeholder="知识点名称"
                    onDone={async (name) => {
                      setEditing(null);
                      if (name) await create(k.id, name);
                    }}
                  />
                </div>
              </li>
            )}
          </ul>
        )}
      </li>
    );
  };

  const roots = children.get(null) ?? [];

  return (
    <nav className={`sidebar${props.openPaper !== null ? " paper-mode" : ""}`} aria-label="题库导航">
      <div className="sidebar-top" data-tauri-drag-region>
        <select className="subject-select" value={props.subject} onChange={(e) => props.onSubject(e.target.value)} aria-label="学科">
          <option value="">全部学科</option>
          {props.subjects.map((s) => (
            <option key={s}>{s}</option>
          ))}
        </select>
      </div>

      <div className="sidebar-scroll">
        <ul className="nav-list">
          <li>
            <button type="button" className={`nav-row${scope.kind === "all" ? " selected" : ""}`} onClick={() => onScope({ kind: "all" })}>
              <Icon name="stack" />
              <span className="nav-label">全部题目</span>
            </button>
          </li>
          <li>
            <button
              type="button"
              className={`nav-row${scope.kind === "unclassified" ? " selected" : ""}`}
              onClick={() => onScope({ kind: "unclassified" })}
            >
              <Icon name="inbox" />
              <span className="nav-label">未归类</span>
            </button>
          </li>
        </ul>

        {sectionHead(
          "kp",
          "知识点",
          kps.length,
          subject && (
            <button type="button" className="ghost-icon" title="添加知识点" onClick={() => setEditing("new-root")}>
              <Icon name="plus" size={13} />
            </button>
          ),
        )}
        {folded.has("kp") ? null : subject ? (
          <ul className={`nav-list tree${dragging !== null ? " dragging" : ""}`} role="tree">
            {roots.map((k) => renderNode(k, 0))}
            {editing === "new-root" && (
              <li>
                <div className="nav-row tree-row" style={{ paddingLeft: 8 }}>
                  <span className="twisty empty" />
                  <InlineInput
                    initial=""
                    placeholder="知识点名称"
                    onDone={async (name) => {
                      setEditing(null);
                      if (name) await create(null, name);
                    }}
                  />
                </div>
              </li>
            )}
            {roots.length === 0 && editing !== "new-root" && (
              <li className="nav-empty">
                还没有知识点。
                <button type="button" className="link" onClick={() => setEditing("new-root")}>
                  添加第一个
                </button>
              </li>
            )}
          </ul>
        ) : (
          <p className="nav-empty">先在上面选一个学科，再整理它的知识点。</p>
        )}

        {props.grades.length > 0 && (
          <>
            {sectionHead("grade", "年级", props.grades.length)}
            {!folded.has("grade") && <ul className="nav-list tree">{props.grades.map(renderGrade)}</ul>}
          </>
        )}

        {props.tags.length > 0 && (
          <>
            {sectionHead("tag", "标签", props.tags.length)}
            {!folded.has("tag") && (
            <ul className="nav-list">
              {props.tags.map((t) => (
                <li key={t}>
                  <button
                    type="button"
                    className={`nav-row${props.tag === t ? " selected" : ""}`}
                    onClick={() => props.onTag(props.tag === t ? undefined : t)}
                  >
                    <Icon name="tag" />
                    <span className="nav-label">{t}</span>
                  </button>
                </li>
              ))}
            </ul>
            )}
          </>
        )}

        {sectionHead(
          "paper",
          "试卷",
          props.papers.length,
          <span className="row-tools always">
            <button type="button" className="ghost-icon" title="新建试卷" onClick={props.onNewPaper}>
              <Icon name="plus" size={13} />
            </button>
          </span>,
        )}
        {!folded.has("paper") && (
          <ul className="nav-list papers">
            {props.papers.map((p) => (
              <li key={p.id}>
                <button
                  type="button"
                  className={`nav-row${props.openPaper === p.id ? " selected" : ""}`}
                  title={`${p.question_count} 题，共 ${num(p.total_score)} 分`}
                  onClick={() => props.onOpenPaper(p.id)}
                >
                  <Icon name="paper" />
                  <span className="nav-label">{p.title}</span>
                  <span className="nav-count">{p.question_count}</span>
                </button>
              </li>
            ))}
            {props.papers.length === 0 && <li className="nav-empty">还没有试卷。点 ＋ 新建一份，再到题库里挑题。</li>}
          </ul>
        )}
      </div>

      <div className="sidebar-bottom">
        <button type="button" className="nav-row" onClick={props.onOpenTypes}>
          <Icon name="shapes" />
          <span className="nav-label">题型</span>
        </button>
      </div>
    </nav>
  );
}

/** 原地输入：回车确定，Esc 或点别处取消（点别处时有内容也算确定） */
function InlineInput({ initial, placeholder, onDone }: { initial: string; placeholder?: string; onDone: (v: string | null) => void }) {
  const ref = useRef<HTMLInputElement>(null);
  const done = useRef(false);
  useEffect(() => {
    ref.current?.focus();
    ref.current?.select();
  }, []);
  const finish = (v: string | null) => {
    if (done.current) return;
    done.current = true;
    onDone(v);
  };
  return (
    <input
      ref={ref}
      className="inline-input"
      defaultValue={initial}
      placeholder={placeholder}
      onClick={(e) => e.stopPropagation()}
      onKeyDown={(e) => {
        if (e.key === "Enter") finish(e.currentTarget.value);
        if (e.key === "Escape") finish(null);
      }}
      onBlur={(e) => finish(e.currentTarget.value.trim() ? e.currentTarget.value : null)}
    />
  );
}

/** 小菜单：点别处关闭 */
export function Menu({ children, onClose }: { children: React.ReactNode; onClose: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const onDown = (e: MouseEvent) => {
      if (!ref.current?.contains(e.target as Node)) onClose();
    };
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    // 下一轮再监听，免得打开菜单的那次点击把它关掉
    const timer = setTimeout(() => window.addEventListener("mousedown", onDown));
    window.addEventListener("keydown", onKey);
    return () => {
      clearTimeout(timer);
      window.removeEventListener("mousedown", onDown);
      window.removeEventListener("keydown", onKey);
    };
  }, [onClose]);
  return (
    <div ref={ref} className="menu" role="menu" onClick={(e) => e.stopPropagation()}>
      {children}
    </div>
  );
}
