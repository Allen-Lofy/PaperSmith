// 题目编辑：题目信息 + 按基本结构变化的内容编辑（plan.md 5.3）。

import { createContext, useContext, useEffect, useMemo, useRef, useState } from "react";
import type {
  Body, ChildBody, ChoiceBody, ChoiceOption, ClozeBody, EssayBody, FillBody, GroupBody, JudgeBody,
  KnowledgePoint, Part, Question, QuestionType, SharedChoiceBody, SolutionBody,
} from "../types";
import { ORIGIN_NAMES } from "../types";
import {
  BASE_NAMES, CIRCLED, convertBody, countBlanks, emptyChild, kpPath, labelsFor, relabel, renumberBlanks, syncBlanks, syncToBlanks,
} from "../body";
import { AutoTextarea } from "./AutoTextarea";
import { FiguresEditor } from "./FiguresEditor";
import { assetUrl, errorText } from "../api";
import { addFigures, figureFromAsset, imageFiles, importFiles } from "../figures";
import type { WithFigures } from "../types";

/** 编辑器里各处报错都交给面板顶上的错误条 */
const ErrorContext = createContext<(msg: string) => void>(() => {});
import { Icon } from "./Icon";

interface Props {
  question: Question;
  types: QuestionType[];
  subjects: string[];
  kps: KnowledgePoint[];
  onChange: (q: Question) => void;
  onError: (msg: string) => void;
}

/** 数据库里存的是 UTC 时间，显示成本地日期 */
function localDate(iso: string | null): string {
  if (!iso) return "";
  const d = new Date(iso);
  return isNaN(d.getTime()) ? iso : d.toLocaleDateString("zh-CN");
}

function splitTags(s: string): string[] {
  return s.split(/[,，、;；\s]+/).map((t) => t.trim()).filter(Boolean);
}

export function QuestionEditor({ question, types, subjects, kps, onChange, onError }: Props) {
  const set = <K extends keyof Question>(key: K, value: Question[K]) => onChange({ ...question, [key]: value });
  const qtype = types.find((t) => t.id === question.type_id);

  // 标签输入框保留用户正在打的原文（含逗号），失焦或换题时再规整
  const [tagText, setTagText] = useState(question.tags.join("，"));
  useEffect(() => setTagText(question.tags.join("，")), [question.id, question.tags.join("\u0001")]); // eslint-disable-line react-hooks/exhaustive-deps

  const changeType = (id: string) => {
    const t = types.find((x) => x.id === id);
    if (t) onChange({ ...question, type_id: id, body: convertBody(question.body, t) });
  };

  // 粘贴、拖进来的图片加到题干配图里
  const [dropping, setDropping] = useState(false);
  const addImages = async (files: File[]) => {
    if (!files.length) return;
    try {
      const assets = await importFiles(files);
      onChange({ ...question, body: addFigures(question.body, assets.map(figureFromAsset)) });
    } catch (e) {
      onError(errorText(e));
    }
  };

  return (
    <ErrorContext.Provider value={onError}>
    <div
      className={dropping ? "editor dropping" : "editor"}
      onPaste={(e) => {
        const files = imageFiles(e.clipboardData);
        if (files.length) {
          e.preventDefault();
          addImages(files);
        }
      }}
      onDragOver={(e) => {
        if (e.dataTransfer.types.includes("Files")) {
          e.preventDefault();
          setDropping(true);
        }
      }}
      onDragLeave={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget as Node)) setDropping(false);
      }}
      onDrop={(e) => {
        setDropping(false);
        if (e.defaultPrevented) return;
        const files = imageFiles(e.dataTransfer);
        if (files.length) {
          e.preventDefault();
          addImages(files);
        }
      }}
    >
      <section className="form-grid">
        <label className="field">
          <span>学科</span>
          <select value={question.subject} onChange={(e) => onChange({ ...question, subject: e.target.value, knowledge_points: [] })}>
            {subjects.map((s) => (
              <option key={s}>{s}</option>
            ))}
          </select>
        </label>
        <label className="field">
          <span>题型</span>
          <select value={question.type_id} onChange={(e) => changeType(e.target.value)}>
            {types.map((t) => (
              <option key={t.id} value={t.id}>
                {t.name}
              </option>
            ))}
          </select>
        </label>
        <label className="field">
          <span>年级</span>
          <input type="text" value={question.grade ?? ""} placeholder="高一" onChange={(e) => set("grade", e.target.value || null)} />
        </label>
        <div className="field">
          <span>难度</span>
          <div className="difficulty-picker" role="radiogroup" aria-label="难度">
            {[1, 2, 3, 4, 5].map((d) => (
              <button
                key={d}
                type="button"
                role="radio"
                aria-checked={question.difficulty === d}
                className={question.difficulty !== null && d <= question.difficulty ? "on" : ""}
                onClick={() => set("difficulty", question.difficulty === d ? null : d)}
                title={`${d} · ${["容易", "较易", "中等", "较难", "难"][d - 1]}`}
              />
            ))}
            <span className="difficulty-name">{question.difficulty ? ["容易", "较易", "中等", "较难", "难"][question.difficulty - 1] : "未定"}</span>
          </div>
        </div>
        <div className="field wide">
          <span>知识点</span>
          <KnowledgePicker kps={kps.filter((k) => k.subject === question.subject)} all={kps} value={question.knowledge_points} onChange={(v) => set("knowledge_points", v)} />
        </div>
        <label className="field wide">
          <span>标签</span>
          <input
            type="text"
            value={tagText}
            placeholder="用逗号或空格分开，如 真题，易错"
            onChange={(e) => {
              setTagText(e.target.value);
              set("tags", splitTags(e.target.value));
            }}
            onBlur={() => setTagText(question.tags.join("，"))}
          />
        </label>
      </section>

      <details className="source-block" open={!!(question.source_year || question.source_exam)}>
        <summary>来源</summary>
        <div className="form-grid">
          <label className="field">
            <span>年份</span>
            <input type="number" value={question.source_year ?? ""} placeholder="2024" onChange={(e) => set("source_year", e.target.value ? Number(e.target.value) : null)} />
          </label>
          <label className="field">
            <span>地区</span>
            <input type="text" value={question.source_region ?? ""} placeholder="全国" onChange={(e) => set("source_region", e.target.value || null)} />
          </label>
          <label className="field">
            <span>考试</span>
            <input type="text" value={question.source_exam ?? ""} placeholder="新高考Ⅰ卷" onChange={(e) => set("source_exam", e.target.value || null)} />
          </label>
          <label className="field">
            <span>题号</span>
            <input type="text" value={question.source_number ?? ""} onChange={(e) => set("source_number", e.target.value || null)} />
          </label>
        </div>
      </details>

      <BodyEditor body={question.body} qtype={qtype} onChange={(body) => onChange({ ...question, body })} />

      {question.id !== null && (
        <p className="editor-footnote">
          <span>编号 {question.id}</span>
          <span>{ORIGIN_NAMES[question.origin]}</span>
          <span>建于 {localDate(question.created_at)}</span>
          <span>改于 {localDate(question.updated_at)}</span>
          <span>第 {question.revision} 版</span>
        </p>
      )}
    </div>
    </ErrorContext.Provider>
  );
}

// ---------- 知识点选择 ----------

function KnowledgePicker({ kps, all, value, onChange }: { kps: KnowledgePoint[]; all: KnowledgePoint[]; value: number[]; onChange: (v: number[]) => void }) {
  const [open, setOpen] = useState(false);
  const [q, setQ] = useState("");
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => !ref.current?.contains(e.target as Node) && setOpen(false);
    window.addEventListener("mousedown", onDown);
    return () => window.removeEventListener("mousedown", onDown);
  }, [open]);

  // 按树的顺序排好，带深度
  const ordered = useMemo(() => {
    const out: { k: KnowledgePoint; depth: number; path: string }[] = [];
    const walk = (parent: number | null, depth: number) => {
      kps
        .filter((k) => k.parent_id === parent)
        .sort((a, b) => a.order - b.order)
        .forEach((k) => {
          out.push({ k, depth, path: kpPath(kps, k.id).join(" / ") });
          walk(k.id, depth + 1);
        });
    };
    walk(null, 0);
    return out;
  }, [kps]);

  const shown = q.trim() ? ordered.filter((o) => o.path.includes(q.trim())) : ordered;
  const toggle = (id: number) => onChange(value.includes(id) ? value.filter((x) => x !== id) : [...value, id]);

  return (
    <div className="kp-picker" ref={ref}>
      {value.map((id) => {
        const path = kpPath(all, id);
        return (
          <span key={id} className="kp-chip" title={path.join(" / ")}>
            {path.slice(-2).join(" / ") || `#${id}`}
            <button type="button" aria-label="移除" onClick={() => toggle(id)}>
              <Icon name="close" size={10} />
            </button>
          </span>
        );
      })}
      <button type="button" className="kp-add" onClick={() => setOpen(!open)}>
        <Icon name="plus" size={12} /> 知识点
      </button>
      {open && (
        <div className="popover kp-popover">
          <input type="search" autoFocus placeholder="找知识点" value={q} onChange={(e) => setQ(e.target.value)} />
          <ul>
            {shown.map(({ k, depth, path }) => (
              <li key={k.id}>
                <button
                  type="button"
                  className={value.includes(k.id) ? "on" : ""}
                  style={{ paddingLeft: 10 + (q.trim() ? 0 : depth * 14) }}
                  onClick={() => toggle(k.id)}
                  title={path}
                >
                  <span className="kp-check">{value.includes(k.id) && <Icon name="check" size={12} />}</span>
                  {q.trim() ? path : k.name}
                </button>
              </li>
            ))}
            {shown.length === 0 && <li className="nav-empty">{kps.length ? "没有找到" : "这个学科还没有知识点，在左侧栏添加。"}</li>}
          </ul>
        </div>
      )}
    </div>
  );
}

// ---------- 通用输入 ----------

function TextField({
  label,
  value,
  onChange,
  placeholder,
  textareaRef,
  tools,
}: {
  label: string;
  value: string;
  onChange: (v: string) => void;
  placeholder?: string;
  textareaRef?: React.Ref<HTMLTextAreaElement>;
  tools?: React.ReactNode;
}) {
  return (
    <div className="text-field">
      <div className="text-field-head">
        <span>{label}</span>
        {tools}
      </div>
      <AutoTextarea ref={textareaRef} value={value} placeholder={placeholder} aria-label={label} onChange={(e) => onChange(e.target.value)} />
    </div>
  );
}

const STEM_HINT = "文字 + 公式：行内 $x^2$，独立一行 $$\\int_0^1 f(x)\\,dx$$";

/** 带“插入空”按钮的题干：改动后空重新编号 */
function BlankStem({ label, stem, onStem, placeholder }: { label: string; stem: string; onStem: (s: string) => void; placeholder?: string }) {
  const ref = useRef<HTMLTextAreaElement>(null);
  const insert = () => {
    const el = ref.current;
    const at = el ? el.selectionStart : stem.length;
    const end = el ? el.selectionEnd : at;
    const ph = `{{blank:${countBlanks(stem.slice(0, at)) + 1}}}`;
    onStem(renumberBlanks(stem.slice(0, at) + ph + stem.slice(end)));
    requestAnimationFrame(() => {
      el?.focus();
      el?.setSelectionRange(at + ph.length, at + ph.length);
    });
  };
  return (
    <TextField
      label={label}
      textareaRef={ref}
      value={stem}
      placeholder={placeholder ?? "空的位置用 {{blank:1}}，或者点右边的“插入空”"}
      onChange={(s) => onStem(renumberBlanks(s))}
      tools={
        <button type="button" className="text-button" onClick={insert}>
          <Icon name="plus" size={12} /> 插入空
        </button>
      }
    />
  );
}

function ListTools({ i, n, onMove, onRemove, removeTitle }: { i: number; n: number; onMove: (d: number) => void; onRemove: () => void; removeTitle: string }) {
  return (
    <span className="row-tools always">
      <button type="button" className="ghost-icon" title="上移" disabled={i === 0} onClick={() => onMove(-1)}>
        <Icon name="up" size={13} />
      </button>
      <button type="button" className="ghost-icon" title="下移" disabled={i === n - 1} onClick={() => onMove(1)}>
        <Icon name="down" size={13} />
      </button>
      <button type="button" className="ghost-icon" title={removeTitle} onClick={onRemove}>
        <Icon name="close" size={13} />
      </button>
    </span>
  );
}

function moved<T>(list: T[], i: number, d: number): T[] {
  const next = [...list];
  [next[i], next[i + d]] = [next[i + d], next[i]];
  return next;
}

// ---------- 按结构分派 ----------

/** 题干下面的配图区 */
function Figs<T extends WithFigures>({ part, onChange, compact }: { part: T; onChange: (p: T) => void; compact?: boolean }) {
  const onError = useContext(ErrorContext);
  // FiguresEditor 给的是整个新对象（旧的整体摆法字段已去掉），直接用，不再和旧对象合并
  return <FiguresEditor part={part} compact={compact} onError={onError} onChange={(next) => onChange(next as T)} />;
}

function BodyEditor({ body, qtype, onChange }: { body: Body; qtype?: QuestionType; onChange: (b: Body) => void }) {
  switch (body.kind) {
    case "choice":
      return <ChoiceEditor body={body} qtype={qtype} onChange={onChange} />;
    case "judge":
      return <JudgeEditor body={body} onChange={onChange} />;
    case "fill":
      return <FillEditor body={body} hints={qtype?.id === "grammar_fill" || body.blanks.some((b) => b.hint)} onChange={onChange} />;
    case "solution":
      return <SolutionEditor body={body} onChange={onChange} />;
    case "group":
      return <GroupEditor body={body} onChange={onChange} />;
    case "cloze":
      return <ClozeEditor body={body} qtype={qtype} onChange={onChange} />;
    case "shared_choice":
      return <SharedChoiceEditor body={body} qtype={qtype} onChange={onChange} />;
    case "essay":
      return <EssayEditor body={body} onChange={onChange} />;
  }
}

function OptionsEditor({
  options,
  qtype,
  isCorrect,
  onToggle,
  onChange,
  hint,
}: {
  options: ChoiceOption[];
  qtype?: QuestionType;
  isCorrect?: (label: string) => boolean;
  onToggle?: (label: string) => void;
  onChange: (options: ChoiceOption[], renamed: Map<string, string>) => void;
  hint?: string;
}) {
  const onError = useContext(ErrorContext);
  const setFigure = async (i: number, files: FileList | File[] | null) => {
    if (!files || !files.length) return;
    try {
      const [a] = await importFiles(files);
      if (a) onChange(options.map((x, j) => (j === i ? { ...x, figure: a.key } : x)), new Map());
    } catch (e) {
      onError(errorText(e));
    }
  };
  // 增删后按题型的标签样式重编标签，并告诉调用方旧标签对应的新标签
  const update = (next: ChoiceOption[]) => {
    const relabeled = relabel(next, qtype);
    const renamed = new Map(next.map((o, i) => [o.label, relabeled[i].label]));
    onChange(relabeled, renamed);
  };
  return (
    <div className="options-editor">
      <div className="text-field-head">
        <span>选项</span>
        {hint && <span className="hint">{hint}</span>}
      </div>
      {options.map((o, i) => {
        const correct = isCorrect?.(o.label) ?? false;
        return (
          <div
            key={i}
            className="option-row"
            onDragOver={(e) => e.dataTransfer.types.includes("Files") && e.preventDefault()}
            onDrop={(e) => {
              const files = imageFiles(e.dataTransfer);
              if (files.length) {
                // 只 preventDefault：外层编辑区看到已经处理过，就只收起高亮、不再加到题干配图
                e.preventDefault();
                setFigure(i, files);
              }
            }}
          >
            <button
              type="button"
              className={`opt-label${correct ? " correct" : ""}`}
              disabled={!onToggle}
              title={onToggle ? (correct ? "正确答案（再点取消）" : "设为正确答案") : undefined}
              aria-pressed={correct}
              onClick={() => onToggle?.(o.label)}
            >
              {o.label}
            </button>
            <div className="option-main">
              <AutoTextarea
                value={o.text}
                aria-label={`选项 ${o.label}`}
                placeholder={o.figure ? "图下面的文字（可空）" : undefined}
                onChange={(e) => onChange(options.map((x, j) => (j === i ? { ...x, text: e.target.value } : x)), new Map())}
              />
              {o.figure && (
                <div className="option-fig">
                  <img src={assetUrl(o.figure)} alt={`选项 ${o.label} 的图`} draggable={false} />
                  <button type="button" className="ghost-icon" title="去掉这张图" onClick={() => onChange(options.map((x, j) => (j === i ? { ...x, figure: undefined } : x)), new Map())}>
                    <Icon name="close" size={12} />
                  </button>
                </div>
              )}
            </div>
            <label className="ghost-icon" title={o.figure ? "换一张图" : "选项用图（也可以把图片拖到这一行）"}>
              <Icon name="image" size={13} />
              <input type="file" accept="image/*" hidden onChange={(e) => { setFigure(i, e.target.files); e.target.value = ""; }} />
            </label>
            <button type="button" className="ghost-icon" title="删除这个选项" disabled={options.length <= 2} onClick={() => update(options.filter((_, j) => j !== i))}>
              <Icon name="close" size={13} />
            </button>
          </div>
        );
      })}
      <button type="button" className="text-button" disabled={options.length >= 10} onClick={() => update([...options, { label: "", text: "" }])}>
        <Icon name="plus" size={12} /> 添加选项
      </button>
    </div>
  );
}

function ChoiceEditor({ body, qtype, onChange }: { body: ChoiceBody; qtype?: QuestionType; onChange: (b: Body) => void }) {
  const toggle = (label: string) => {
    let answer: string[];
    if (body.multiple) {
      answer = body.answer.includes(label) ? body.answer.filter((a) => a !== label) : [...body.answer, label];
      answer.sort((a, b) => body.options.findIndex((o) => o.label === a) - body.options.findIndex((o) => o.label === b));
    } else {
      answer = body.answer[0] === label ? [] : [label];
    }
    onChange({ ...body, answer });
  };
  const statements = body.statements;
  return (
    <section className="body-editor">
      <TextField label="题干" value={body.stem} placeholder={STEM_HINT} onChange={(stem) => onChange({ ...body, stem })} />
      <Figs part={body} onChange={onChange} />
      {statements ? (
        <div className="statements-editor">
          <div className="text-field-head">
            <span>命题列表</span>
            <button type="button" className="text-button" onClick={() => onChange({ ...body, statements: undefined })}>
              不用命题列表
            </button>
          </div>
          {statements.map((s, i) => (
            <div key={i} className="option-row">
              <span className="statement-label">{CIRCLED[i] ?? i + 1}</span>
              <AutoTextarea value={s} aria-label={`命题 ${i + 1}`} onChange={(e) => onChange({ ...body, statements: statements.map((x, j) => (j === i ? e.target.value : x)) })} />
              <button type="button" className="ghost-icon" title="删除这条命题" onClick={() => onChange({ ...body, statements: statements.filter((_, j) => j !== i) })}>
                <Icon name="close" size={13} />
              </button>
            </div>
          ))}
          <button type="button" className="text-button" onClick={() => onChange({ ...body, statements: [...statements, ""] })}>
            <Icon name="plus" size={12} /> 添加命题
          </button>
        </div>
      ) : (
        <button type="button" className="text-button" onClick={() => onChange({ ...body, statements: ["", "", ""] })}>
          <Icon name="plus" size={12} /> 加命题列表（组合选择）
        </button>
      )}
      <OptionsEditor
        options={body.options}
        qtype={qtype}
        hint={body.multiple ? "点标签标出所有正确答案" : "点标签标出正确答案"}
        isCorrect={(l) => body.answer.includes(l)}
        onToggle={toggle}
        onChange={(options, renamed) =>
          onChange({
            ...body,
            options,
            answer: renamed.size ? body.answer.filter((a) => renamed.has(a)).map((a) => renamed.get(a)!) : body.answer,
          })
        }
      />
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function JudgeEditor({ body, onChange }: { body: JudgeBody; onChange: (b: Body) => void }) {
  return (
    <section className="body-editor">
      <TextField label="题干" value={body.stem} placeholder={STEM_HINT} onChange={(stem) => onChange({ ...body, stem })} />
      <Figs part={body} onChange={onChange} />
      <div className="field">
        <span>答案</span>
        <div className="segmented">
          {([[true, "对"], [false, "错"]] as const).map(([v, name]) => (
            <button key={String(v)} type="button" className={body.answer === v ? "on" : ""} onClick={() => onChange({ ...body, answer: body.answer === v ? null : v })}>
              {name}
            </button>
          ))}
        </div>
      </div>
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function FillEditor({ body, hints, onChange }: { body: FillBody; hints: boolean; onChange: (b: Body) => void }) {
  return (
    <section className="body-editor">
      <BlankStem label="题干" stem={body.stem} onStem={(stem) => onChange({ ...body, stem, blanks: syncBlanks(stem, body.blanks) })} />
      <Figs part={body} onChange={onChange} />
      {body.blanks.map((b, i) => (
        <div key={i} className={hints ? "blank-row with-hint" : "blank-row"}>
          <span className="blank-no">{i + 1}</span>
          {hints && (
            <input
              type="text"
              value={b.hint ?? ""}
              placeholder="提示词"
              aria-label={`第 ${i + 1} 空提示词`}
              onChange={(e) => onChange({ ...body, blanks: body.blanks.map((x, j) => (j === i ? { ...x, hint: e.target.value || undefined } : x)) })}
            />
          )}
          <AutoTextarea
            value={b.answer}
            placeholder="答案"
            aria-label={`第 ${i + 1} 空答案`}
            onChange={(e) => onChange({ ...body, blanks: body.blanks.map((x, j) => (j === i ? { ...x, answer: e.target.value } : x)) })}
          />
        </div>
      ))}
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function SolutionEditor({ body, onChange }: { body: SolutionBody; onChange: (b: Body) => void }) {
  const conditions = body.conditions;
  const answers = body.condition_answers ?? [];
  return (
    <section className="body-editor">
      <TextField label="题干" value={body.stem} placeholder={STEM_HINT} onChange={(stem) => onChange({ ...body, stem })} />
      <Figs part={body} onChange={onChange} />
      {conditions ? (
        <div className="statements-editor">
          <div className="text-field-head">
            <span>可选条件（结构不良题）</span>
            <button type="button" className="text-button" onClick={() => onChange({ ...body, conditions: undefined, condition_answers: undefined })}>
              不用可选条件
            </button>
          </div>
          {conditions.map((c, i) => (
            <div key={i} className="condition">
              <div className="option-row">
                <span className="statement-label">{CIRCLED[i] ?? i + 1}</span>
                <AutoTextarea
                  value={c}
                  placeholder="条件"
                  aria-label={`条件 ${i + 1}`}
                  onChange={(e) => onChange({ ...body, conditions: conditions.map((x, j) => (j === i ? e.target.value : x)) })}
                />
                <button
                  type="button"
                  className="ghost-icon"
                  title="删除这个条件"
                  onClick={() => onChange({ ...body, conditions: conditions.filter((_, j) => j !== i), condition_answers: answers.filter((_, j) => j !== i) })}
                >
                  <Icon name="close" size={13} />
                </button>
              </div>
              <AutoTextarea
                className="condition-answer"
                value={answers[i] ?? ""}
                placeholder={`选条件${CIRCLED[i] ?? i + 1}时的解答`}
                onChange={(e) => {
                  const next = conditions.map((_, j) => answers[j] ?? "");
                  next[i] = e.target.value;
                  onChange({ ...body, condition_answers: next });
                }}
              />
            </div>
          ))}
          <button type="button" className="text-button" onClick={() => onChange({ ...body, conditions: [...conditions, ""], condition_answers: [...conditions.map((_, j) => answers[j] ?? ""), ""] })}>
            <Icon name="plus" size={12} /> 添加条件
          </button>
        </div>
      ) : null}
      <PartsEditor parts={body.parts} depth={0} onChange={(parts) => onChange({ ...body, parts })} />
      {!conditions && (
        <button type="button" className="text-button" onClick={() => onChange({ ...body, conditions: ["", "", ""], condition_answers: ["", "", ""] })}>
          <Icon name="plus" size={12} /> 加可选条件（结构不良题）
        </button>
      )}
      <TextField label={body.parts.length ? "整题答案（可空）" : "答案"} value={body.answer ?? ""} onChange={(answer) => onChange({ ...body, answer })} />
      <TextField label={body.parts.length ? "整题解析（可空）" : "解析"} value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

const MAX_DEPTH = 3;
const partLabel = (depth: number, i: number) => (depth === 0 ? `(${i + 1})` : depth === 1 ? CIRCLED[i] ?? `${i + 1}` : `${i + 1}.`);

function PartsEditor({ parts, depth, onChange }: { parts: Part[]; depth: number; onChange: (p: Part[]) => void }) {
  const update = (i: number, p: Part) => onChange(parts.map((x, j) => (j === i ? p : x)));
  return (
    <div className={`parts-editor depth-${depth}`}>
      {parts.map((p, i) => (
        <div key={i} className="nested">
          <div className="nested-head">
            <span className="nested-title">{partLabel(depth, i)}</span>
            <ListTools i={i} n={parts.length} onMove={(d) => onChange(moved(parts, i, d))} onRemove={() => onChange(parts.filter((_, j) => j !== i))} removeTitle="删除这一问" />
          </div>
          <TextField label="题干" value={p.stem} onChange={(stem) => update(i, { ...p, stem })} />
          <Figs part={p} compact onChange={(np) => update(i, np)} />
          {depth + 1 < MAX_DEPTH && <PartsEditor parts={p.parts ?? []} depth={depth + 1} onChange={(sub) => update(i, { ...p, parts: sub })} />}
          <TextField label="答案" value={p.answer ?? ""} onChange={(answer) => update(i, { ...p, answer })} />
          <TextField label="解析" value={p.solution ?? ""} onChange={(solution) => update(i, { ...p, solution })} />
        </div>
      ))}
      <button type="button" className="text-button" onClick={() => onChange([...parts, { stem: "", answer: "", solution: "" }])}>
        <Icon name="plus" size={12} /> {depth === 0 ? "添加小问" : "添加下一级小问"}
      </button>
    </div>
  );
}

const CHILD_KINDS: ChildBody["kind"][] = ["choice", "judge", "fill", "solution", "essay"];

function GroupEditor({ body, onChange }: { body: GroupBody; onChange: (b: Body) => void }) {
  const update = (i: number, c: ChildBody) => onChange({ ...body, children: body.children.map((x, j) => (j === i ? c : x)) });
  return (
    <section className="body-editor">
      <TextField label="材料（各小题共用）" value={body.stem} placeholder="文章、图表说明、实验背景……" onChange={(stem) => onChange({ ...body, stem })} />
      <Figs part={body} onChange={onChange} />
      {body.children.map((c, i) => (
        <div key={i} className="nested">
          <div className="nested-head">
            <span className="nested-title">
              第 {i + 1} 小题 <span className="dim">{BASE_NAMES[c.kind]}</span>
              {c.kind === "choice" && (
                <button type="button" className="text-button" onClick={() => update(i, { ...c, multiple: !c.multiple, answer: c.multiple ? c.answer.slice(0, 1) : c.answer })}>
                  {c.multiple ? "多选" : "单选"}
                </button>
              )}
            </span>
            <ListTools
              i={i}
              n={body.children.length}
              onMove={(d) => onChange({ ...body, children: moved(body.children, i, d) })}
              onRemove={() => onChange({ ...body, children: body.children.filter((_, j) => j !== i) })}
              removeTitle="删除这道小题"
            />
          </div>
          <BodyEditor body={c} onChange={(b) => update(i, b as ChildBody)} />
        </div>
      ))}
      <div className="add-row">
        <span className="dim">添加小题</span>
        {CHILD_KINDS.map((k) => (
          <button key={k} type="button" className="text-button" onClick={() => onChange({ ...body, children: [...body.children, emptyChild(k)] })}>
            <Icon name="plus" size={12} /> {BASE_NAMES[k]}
          </button>
        ))}
      </div>
      <TextField label="整组解析（可空）" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function ClozeEditor({ body, qtype, onChange }: { body: ClozeBody; qtype?: QuestionType; onChange: (b: Body) => void }) {
  const make = () => ({ options: labelsFor(qtype, qtype?.option_count || 4).map((label) => ({ label, text: "" })), answer: null });
  return (
    <section className="body-editor">
      <BlankStem label="短文" stem={body.stem} onStem={(stem) => onChange({ ...body, stem, items: syncToBlanks(stem, body.items, make) })} />
      <Figs part={body} onChange={onChange} />
      {body.items.map((item, i) => (
        <div key={i} className="cloze-item">
          <span className="blank-no">{i + 1}</span>
          <div className="cloze-options">
            {item.options.map((o, j) => (
              <label key={j} className={`cloze-option${item.answer === o.label ? " correct" : ""}`}>
                <button
                  type="button"
                  className="opt-label small"
                  aria-pressed={item.answer === o.label}
                  title="设为正确答案"
                  onClick={() => onChange({ ...body, items: body.items.map((x, k) => (k === i ? { ...x, answer: x.answer === o.label ? null : o.label } : x)) })}
                >
                  {o.label}
                </button>
                <input
                  type="text"
                  value={o.text}
                  aria-label={`第 ${i + 1} 空选项 ${o.label}`}
                  onChange={(e) =>
                    onChange({
                      ...body,
                      items: body.items.map((x, k) => (k === i ? { ...x, options: x.options.map((y, m) => (m === j ? { ...y, text: e.target.value } : y)) } : x)),
                    })
                  }
                />
              </label>
            ))}
          </div>
        </div>
      ))}
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function SharedChoiceEditor({ body, qtype, onChange }: { body: SharedChoiceBody; qtype?: QuestionType; onChange: (b: Body) => void }) {
  return (
    <section className="body-editor">
      <BlankStem label="短文" stem={body.stem} onStem={(stem) => onChange({ ...body, stem, answers: syncToBlanks(stem, body.answers, () => null) })} />
      <Figs part={body} onChange={onChange} />
      <OptionsEditor
        options={body.options}
        qtype={qtype}
        onChange={(options, renamed) =>
          onChange({ ...body, options, answers: renamed.size ? body.answers.map((a) => (a && renamed.has(a) ? renamed.get(a)! : null)) : body.answers })
        }
      />
      {body.answers.length > 0 && (
        <div className="field">
          <span>每空的答案</span>
          <div className="answer-grid">
            {body.answers.map((a, i) => (
              <label key={i} className="answer-cell">
                <span className="blank-no">{i + 1}</span>
                <select value={a ?? ""} onChange={(e) => onChange({ ...body, answers: body.answers.map((x, j) => (j === i ? e.target.value || null : x)) })}>
                  <option value="">—</option>
                  {body.options.map((o) => (
                    <option key={o.label} value={o.label} disabled={body.answers.includes(o.label) && a !== o.label}>
                      {o.label}
                    </option>
                  ))}
                </select>
              </label>
            ))}
          </div>
        </div>
      )}
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function EssayEditor({ body, onChange }: { body: EssayBody; onChange: (b: Body) => void }) {
  const area = body.answer_area;
  return (
    <section className="body-editor">
      <TextField label="题目要求" value={body.stem} onChange={(stem) => onChange({ ...body, stem })} />
      <Figs part={body} onChange={onChange} />
      <div className="form-grid">
        <div className="field">
          <span>学生版答题区</span>
          <div className="segmented">
            <button type="button" className={area?.kind === "grid" ? "on" : ""} onClick={() => onChange({ ...body, answer_area: { kind: "grid", count: area?.kind === "grid" ? area.count : 800 } })}>
              方格
            </button>
            <button type="button" className={area?.kind === "lines" ? "on" : ""} onClick={() => onChange({ ...body, answer_area: { kind: "lines", count: area?.kind === "lines" ? area.count : 15 } })}>
              横线
            </button>
            <button type="button" className={!area ? "on" : ""} onClick={() => onChange({ ...body, answer_area: null })}>
              不留
            </button>
          </div>
        </div>
        {area && (
          <label className="field">
            <span>{area.kind === "grid" ? "格数" : "行数"}</span>
            <input type="number" min={1} max={3000} value={area.count} onChange={(e) => onChange({ ...body, answer_area: { ...area, count: Math.max(1, Number(e.target.value) || 1) } })} />
          </label>
        )}
      </div>
      <TextField label="范文（可空）" value={body.sample ?? ""} onChange={(sample) => onChange({ ...body, sample })} />
      <TextField label="写作指导（可空）" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}
