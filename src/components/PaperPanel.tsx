// 组卷面板（plan.md 5.4、5.5）：卷头信息、模板和版式、大题、选中那道题的分值和位置、导出。
// 改动自动保存。

import { useState } from "react";
import { api, errorText } from "../api";
import type { Exported, ItemScore, Paper, PaperOverrides, PaperSize, PaperTemplate, Question, QuestionType } from "../types";
import { autoNote, itemTotal, num, paperTotal, questionCount, sectionNumber } from "../papers";
import { Icon } from "./Icon";

interface Props {
  paper: Paper;
  templates: PaperTemplate[];
  /** 模板加上这份卷的覆盖项 */
  template: PaperTemplate | undefined;
  questions: Map<number, Question>;
  types: QuestionType[];
  selected: number | null;
  saving: "idle" | "saving" | "saved";
  onChange: (p: Paper) => void;
  onSelect: (id: number | null) => void;
  onEditQuestion: (id: number) => void;
  onOpenTemplates: () => void;
  onDelete: () => void;
  onClose: () => void;
  onError: (msg: string) => void;
}

const PAPER_SIZES: PaperSize[] = ["A4", "A3", "B5", "16K", "8K"];
/** 试卷里可以单独改的版式项（其他的到模板里改） */
const LAYOUT_KEYS = ["paper", "landscape", "columns", "answers", "answer_space"] as const;

export function PaperPanel(props: Props) {
  const { paper, template, questions, types, selected, onChange, onError } = props;
  const [exporting, setExporting] = useState<string | null>(null);
  const [result, setResult] = useState<(Exported & { name: string }) | null>(null);

  const setOverride = <K extends keyof PaperOverrides>(k: K, v: PaperOverrides[K] | undefined) => {
    const overrides = { ...paper.overrides };
    if (v === undefined || v === "") delete overrides[k];
    else overrides[k] = v;
    onChange({ ...paper, overrides });
  };
  const base = props.templates.find((t) => t.id === (paper.template_id ?? "standard"));
  /** 版式项：和模板一样就去掉覆盖 */
  const setLayout = <K extends (typeof LAYOUT_KEYS)[number]>(k: K, v: PaperTemplate[K]) => setOverride(k, base && base[k] === v ? undefined : v);
  const layoutChanged = LAYOUT_KEYS.some((k) => paper.overrides[k] !== undefined);

  const setSections = (sections: Paper["sections"]) => onChange({ ...paper, sections });
  const moveSection = (i: number, d: number) => {
    const s = [...paper.sections];
    [s[i], s[i + d]] = [s[i + d], s[i]];
    setSections(s);
  };

  // 选中的题在哪
  const where = (() => {
    for (let si = 0; si < paper.sections.length; si++) {
      const ii = paper.sections[si].items.findIndex((it) => it.question_id === selected);
      if (ii >= 0) return { si, ii };
    }
    return null;
  })();
  const item = where ? paper.sections[where.si].items[where.ii] : null;
  const q = item ? questions.get(item.question_id) : undefined;
  const setScore = (score: ItemScore) =>
    where &&
    setSections(paper.sections.map((s, si) => (si === where.si ? { ...s, items: s.items.map((it, ii) => (ii === where.ii ? { ...it, score } : it)) } : s)));
  const moveItem = (d: number) => {
    if (!where) return;
    const items = [...paper.sections[where.si].items];
    const j = where.ii + d;
    if (j < 0 || j >= items.length) return;
    [items[where.ii], items[j]] = [items[j], items[where.ii]];
    setSections(paper.sections.map((s, si) => (si === where.si ? { ...s, items } : s)));
  };
  const toSection = (target: number) => {
    if (!where || !item || target === where.si) return;
    setSections(
      paper.sections.map((s, si) =>
        si === where.si ? { ...s, items: s.items.filter((_, ii) => ii !== where.ii) } : si === target ? { ...s, items: [...s.items, item] } : s,
      ),
    );
  };
  const removeItem = () => {
    if (!where) return;
    setSections(paper.sections.map((s, si) => (si === where.si ? { ...s, items: s.items.filter((_, ii) => ii !== where.ii) } : s)));
    props.onSelect(null);
  };

  // 小问 / 空可以分开给分
  const parts = q?.body.kind === "solution" ? q.body.parts.length : 0;
  const blanks = q?.body.kind === "fill" ? q.body.blanks.length : 0;
  const splitKey: "parts" | "blanks" | null = parts > 1 ? "parts" : blanks > 1 ? "blanks" : null;
  const splitCount = splitKey === "parts" ? parts : blanks;

  const doExport = async (teacher: boolean, format: "pdf" | "tex") => {
    if (paper.id === null) return;
    const name = format === "tex" ? "LaTeX 源码" : teacher ? "教师版 PDF" : "学生版 PDF";
    setExporting(name);
    setResult(null);
    try {
      const r = await api.exportPaper(paper.id, teacher, format);
      setResult({ ...r, name });
    } catch (e) {
      onError(errorText(e));
    } finally {
      setExporting(null);
    }
  };

  const total = paperTotal(paper);
  const target = paper.overrides.target_total;

  return (
    <aside className="edit-pane paper-pane">
      <header className="pane-head" data-tauri-drag-region>
        <span className="pane-title" data-tauri-drag-region>
          组卷
          <span className="pane-sub">
            {questionCount(paper)} 题，共 {num(total)} 分{props.saving === "saving" ? "，保存中…" : props.saving === "saved" ? "，已保存" : ""}
          </span>
        </span>
        <span className="head-actions">
          <button type="button" className="icon-button" onClick={props.onDelete} title="删除这份试卷" aria-label="删除试卷">
            <Icon name="trash" />
          </button>
          <button type="button" className="icon-button" onClick={props.onClose} title="回到题库" aria-label="关闭">
            <Icon name="close" />
          </button>
        </span>
      </header>

      <div className="pane-scroll paper-form">
        {item && where && (
          <section className="pane-card">
            <div className="card-head">
              <b>选中的题</b>
              <span className="row-tools always">
                <button type="button" className="ghost-icon" title="往前" disabled={where.ii === 0} onClick={() => moveItem(-1)}>
                  <Icon name="up" size={13} />
                </button>
                <button type="button" className="ghost-icon" title="往后" disabled={where.ii === paper.sections[where.si].items.length - 1} onClick={() => moveItem(1)}>
                  <Icon name="down" size={13} />
                </button>
                <button type="button" className="ghost-icon" title="移出试卷（题库里的题不受影响）" onClick={removeItem}>
                  <Icon name="close" size={13} />
                </button>
              </span>
            </div>
            <div className="form-grid">
              <label className="field">
                <span>分值</span>
                <input
                  type="number"
                  min={0}
                  step={0.5}
                  value={splitKey && item.score[splitKey] ? num(itemTotal(item.score)) : (item.score.total ?? itemTotal(item.score))}
                  disabled={!!(splitKey && item.score[splitKey])}
                  onChange={(e) => setScore({ total: Math.max(0, Number(e.target.value) || 0) })}
                />
              </label>
              <label className="field">
                <span>放在</span>
                <select value={where.si} onChange={(e) => toSection(Number(e.target.value))}>
                  {paper.sections.map((s, si) => (
                    <option key={si} value={si}>
                      {sectionNumber(template, si)}
                      {s.title}
                    </option>
                  ))}
                </select>
              </label>
            </div>
            {splitKey && (
              <div className="split-score">
                <label className="check">
                  <input
                    type="checkbox"
                    checked={!!item.score[splitKey]}
                    onChange={(e) => {
                      const t = itemTotal(item.score);
                      const each = Math.round((t / splitCount) * 2) / 2;
                      setScore(e.target.checked ? { [splitKey]: Array.from({ length: splitCount }, () => each) } : { total: t });
                    }}
                  />
                  <span>{splitKey === "parts" ? "按小问给分" : "按空给分"}</span>
                </label>
                {item.score[splitKey] && (
                  <div className="split-inputs">
                    {item.score[splitKey]!.map((v, i) => (
                      <label key={i}>
                        <span>{splitKey === "parts" ? `(${i + 1})` : `第 ${i + 1} 空`}</span>
                        <input
                          type="number"
                          min={0}
                          step={0.5}
                          value={v}
                          onChange={(e) => {
                            const arr = [...item.score[splitKey]!];
                            arr[i] = Math.max(0, Number(e.target.value) || 0);
                            setScore({ [splitKey]: arr });
                          }}
                        />
                      </label>
                    ))}
                  </div>
                )}
              </div>
            )}
            <button type="button" className="text-button" onClick={() => props.onEditQuestion(item.question_id)}>
              <Icon name="pencil" size={12} /> 在题库里改这道题
            </button>
          </section>
        )}

        <fieldset>
          <legend>卷头</legend>
          <label className="field wide">
            <span>标题</span>
            <input type="text" value={paper.title} onChange={(e) => onChange({ ...paper, title: e.target.value })} />
          </label>
          <label className="field wide">
            <span>副标题</span>
            <input type="text" value={paper.overrides.subtitle ?? ""} placeholder="如 2026 学年第一学期期中考试" onChange={(e) => setOverride("subtitle", e.target.value)} />
          </label>
          <label className="field">
            <span>考试时长（分钟）</span>
            <input type="number" min={0} value={paper.overrides.duration ?? ""} onChange={(e) => setOverride("duration", e.target.value ? Number(e.target.value) : undefined)} />
          </label>
          <label className="field">
            <span>目标总分</span>
            <input
              type="number"
              min={0}
              value={target ?? ""}
              placeholder="不设"
              onChange={(e) => setOverride("target_total", e.target.value ? Number(e.target.value) : undefined)}
            />
          </label>
          {target !== undefined && Math.abs(target - total) > 1e-9 && (
            <p className="field wide warn-text">现在共 {num(total)} 分，和目标总分 {num(target)} 分差 {num(Math.abs(target - total))} 分。</p>
          )}
        </fieldset>

        <fieldset>
          <legend>版式</legend>
          <label className="field wide">
            <span>模板</span>
            <span className="field-row">
              <select value={paper.template_id ?? "standard"} onChange={(e) => onChange({ ...paper, template_id: e.target.value })}>
                {props.templates.map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.name}
                  </option>
                ))}
              </select>
              <button type="button" className="text-button" onClick={props.onOpenTemplates}>
                调模板
              </button>
            </span>
          </label>
          <label className="field">
            <span>纸张</span>
            <select value={template?.paper ?? "A4"} onChange={(e) => setLayout("paper", e.target.value as PaperSize)}>
              {PAPER_SIZES.map((p) => (
                <option key={p}>{p}</option>
              ))}
            </select>
          </label>
          <div className="field">
            <span>方向、栏数</span>
            <span className="field-row">
              <div className="segmented small">
                <button type="button" className={!template?.landscape ? "on" : ""} onClick={() => setLayout("landscape", false)}>
                  竖
                </button>
                <button type="button" className={template?.landscape ? "on" : ""} onClick={() => setLayout("landscape", true)}>
                  横
                </button>
              </div>
              <div className="segmented small">
                <button type="button" className={template?.columns !== 2 ? "on" : ""} onClick={() => setLayout("columns", 1)}>
                  单栏
                </button>
                <button type="button" className={template?.columns === 2 ? "on" : ""} onClick={() => setLayout("columns", 2)}>
                  双栏
                </button>
              </div>
            </span>
          </div>
          <div className="field wide">
            <span>教师版的答案</span>
            <div className="segmented small">
              <button type="button" className={template?.answers !== "end" ? "on" : ""} onClick={() => setLayout("answers", "inline")}>
                每题后面
              </button>
              <button type="button" className={template?.answers === "end" ? "on" : ""} onClick={() => setLayout("answers", "end")}>
                集中在卷尾
              </button>
            </div>
          </div>
          <label className="check wide">
            <input type="checkbox" checked={template?.answer_space ?? true} onChange={(e) => setLayout("answer_space", e.target.checked)} />
            <span>学生版在解答题后留答题空白</span>
          </label>
          {layoutChanged && (
            <p className="field wide hint-text">
              这份卷改了模板的几项版式。
              <button
                type="button"
                className="link"
                onClick={() => {
                  const overrides = { ...paper.overrides };
                  for (const k of LAYOUT_KEYS) delete overrides[k];
                  onChange({ ...paper, overrides });
                }}
              >
                恢复成模板的设置
              </button>
            </p>
          )}
        </fieldset>

        <fieldset className="sections-field">
          <legend>大题</legend>
          {paper.sections.map((s, si) => (
            <div key={si} className="section-row">
              <div className="section-line">
                <span className="section-no">{sectionNumber(template, si)}</span>
                <input
                  type="text"
                  value={s.title}
                  aria-label="大题标题"
                  onChange={(e) => setSections(paper.sections.map((x, j) => (j === si ? { ...x, title: e.target.value } : x)))}
                />
                <span className="section-stat">
                  {s.items.length} 题 {num(s.items.reduce((n, it) => n + itemTotal(it.score), 0))} 分
                </span>
                <span className="row-tools always">
                  <button type="button" className="ghost-icon" title="往前" disabled={si === 0} onClick={() => moveSection(si, -1)}>
                    <Icon name="up" size={13} />
                  </button>
                  <button type="button" className="ghost-icon" title="往后" disabled={si === paper.sections.length - 1} onClick={() => moveSection(si, 1)}>
                    <Icon name="down" size={13} />
                  </button>
                  <button
                    type="button"
                    className="ghost-icon"
                    title={s.items.length ? "大题里还有题，先把题移走" : "删掉这个大题"}
                    disabled={s.items.length > 0}
                    onClick={() => setSections(paper.sections.filter((_, j) => j !== si))}
                  >
                    <Icon name="close" size={13} />
                  </button>
                </span>
              </div>
              <textarea
                className="section-note"
                rows={2}
                value={s.note ?? ""}
                placeholder={autoNote(s, questions, types, template) || "大题说明（不写就自动生成）"}
                onChange={(e) => setSections(paper.sections.map((x, j) => (j === si ? { ...x, note: e.target.value === "" ? null : e.target.value } : x)))}
              />
            </div>
          ))}
          <button type="button" className="text-button" onClick={() => setSections([...paper.sections, { title: "新大题", note: null, items: [] }])}>
            <Icon name="plus" size={12} /> 大题
          </button>
        </fieldset>

        <fieldset className="export-field">
          <legend>导出</legend>
          <div className="export-buttons">
            <button type="button" className="primary" disabled={!!exporting || paper.id === null} onClick={() => doExport(false, "pdf")}>
              学生版 PDF
            </button>
            <button type="button" className="primary" disabled={!!exporting || paper.id === null} onClick={() => doExport(true, "pdf")}>
              教师版 PDF
            </button>
            <button type="button" className="text-button" disabled={!!exporting || paper.id === null} onClick={() => doExport(false, "tex")}>
              LaTeX 源码
            </button>
          </div>
          {exporting && <p className="hint-text">正在排版{exporting}…（用 XeLaTeX 编译，要几秒钟）</p>}
          {result && (
            <div className="export-result">
              <span>
                {result.name}已导出{result.pages ? `，共 ${result.pages} 页` : ""}。
              </span>
              <span className="field-row">
                {result.path.endsWith(".pdf") && (
                  <button type="button" className="text-button" onClick={() => api.openExport(result.path).catch((e) => onError(errorText(e)))}>
                    打开
                  </button>
                )}
                <button type="button" className="text-button" onClick={() => api.revealExport(result.path).catch((e) => onError(errorText(e)))}>
                  在访达中显示
                </button>
              </span>
            </div>
          )}
        </fieldset>
      </div>
    </aside>
  );
}
