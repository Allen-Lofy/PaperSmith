// 题目编辑：题目信息 + 按基本结构变化的内容编辑（plan.md 5.3）。

import { useEffect, useRef, useState } from "react";
import type { Body, ChoiceBody, FillBody, JudgeBody, Part, Question, QuestionType, SolutionBody } from "../types";
import { ORIGIN_NAMES } from "../types";
import { convertBody, countBlanks, optionLabel, renumberBlanks, syncBlanks } from "../body";
import { AutoTextarea } from "./AutoTextarea";

interface Props {
  question: Question;
  types: QuestionType[];
  subjects: string[];
  onChange: (q: Question) => void;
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

export function QuestionEditor({ question, types, subjects, onChange }: Props) {
  const set = <K extends keyof Question>(key: K, value: Question[K]) => onChange({ ...question, [key]: value });
  const setBody = (body: Body) => onChange({ ...question, body });

  // 标签输入框保留用户正在打的原文（含逗号），失焦或换题时再规整
  const [tagText, setTagText] = useState(question.tags.join("，"));
  useEffect(() => setTagText(question.tags.join("，")), [question.id, question.tags.join("\u0001")]);

  const changeType = (id: string) => {
    const t = types.find((x) => x.id === id);
    if (!t) return;
    onChange({ ...question, type_id: id, body: convertBody(question.body, t) });
  };

  return (
    <div className="editor">
      <section className="meta-grid">
        <label>
          学科
          <select value={question.subject} onChange={(e) => set("subject", e.target.value)}>
            {subjects.map((s) => (
              <option key={s}>{s}</option>
            ))}
          </select>
        </label>
        <label>
          年级
          <input type="text" value={question.grade ?? ""} placeholder="如 高一" onChange={(e) => set("grade", e.target.value || null)} />
        </label>
        <label>
          题型
          <select value={question.type_id} onChange={(e) => changeType(e.target.value)}>
            {types.map((t) => (
              <option key={t.id} value={t.id}>
                {t.name}
              </option>
            ))}
          </select>
        </label>
        <div className="field">
          <span>难度</span>
          <div className="segmented" role="radiogroup" aria-label="难度">
            {[1, 2, 3, 4, 5].map((d) => (
              <button
                key={d}
                type="button"
                role="radio"
                aria-checked={question.difficulty === d}
                className={question.difficulty === d ? "on" : ""}
                onClick={() => set("difficulty", question.difficulty === d ? null : d)}
                title={["容易", "较易", "中等", "较难", "难"][d - 1]}
              >
                {d}
              </button>
            ))}
          </div>
        </div>
        <label className="wide">
          标签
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

      <section className="meta-grid source">
        <label>
          年份
          <input
            type="number"
            value={question.source_year ?? ""}
            placeholder="2024"
            onChange={(e) => set("source_year", e.target.value ? Number(e.target.value) : null)}
          />
        </label>
        <label>
          地区
          <input type="text" value={question.source_region ?? ""} placeholder="全国" onChange={(e) => set("source_region", e.target.value || null)} />
        </label>
        <label>
          考试
          <input type="text" value={question.source_exam ?? ""} placeholder="新高考Ⅰ卷" onChange={(e) => set("source_exam", e.target.value || null)} />
        </label>
        <label>
          题号
          <input type="text" value={question.source_number ?? ""} onChange={(e) => set("source_number", e.target.value || null)} />
        </label>
      </section>

      <BodyEditor body={question.body} onChange={setBody} />

      {question.id !== null && (
        <p className="editor-footnote">
          编号 {question.id} · {ORIGIN_NAMES[question.origin]} · 建于 {localDate(question.created_at)} · 改于{" "}
          {localDate(question.updated_at)}
        </p>
      )}
    </div>
  );
}

function TextField({
  label,
  value,
  onChange,
  placeholder,
  textareaRef,
}: {
  label: string;
  value: string;
  onChange: (v: string) => void;
  placeholder?: string;
  textareaRef?: React.Ref<HTMLTextAreaElement>;
}) {
  return (
    <label className="text-field">
      <span>{label}</span>
      <AutoTextarea ref={textareaRef} value={value} placeholder={placeholder} onChange={(e) => onChange(e.target.value)} />
    </label>
  );
}

const STEM_HINT = "文字 + 公式：行内 $x^2$，独立一行 $$\\int_0^1 f(x)\\,dx$$";

function BodyEditor({ body, onChange }: { body: Body; onChange: (b: Body) => void }) {
  switch (body.kind) {
    case "choice":
      return <ChoiceEditor body={body} onChange={onChange} />;
    case "judge":
      return <JudgeEditor body={body} onChange={onChange} />;
    case "fill":
      return <FillEditor body={body} onChange={onChange} />;
    case "solution":
      return <SolutionEditor body={body} onChange={onChange} />;
  }
}

function ChoiceEditor({ body, onChange }: { body: ChoiceBody; onChange: (b: Body) => void }) {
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
  const relabel = (options: ChoiceBody["options"]) => {
    // 标签按顺序重排，答案跟着选项走
    const map = new Map(options.map((o, i) => [o.label, optionLabel(i)]));
    onChange({
      ...body,
      options: options.map((o, i) => ({ ...o, label: optionLabel(i) })),
      answer: body.answer.filter((a) => map.has(a)).map((a) => map.get(a)!),
    });
  };
  return (
    <section className="body-editor">
      <TextField label="题干" value={body.stem} placeholder={STEM_HINT} onChange={(stem) => onChange({ ...body, stem })} />
      <div className="options-editor">
        <div className="sub-head">
          <span>选项</span>
          <span className="hint">{body.multiple ? "点字母标出所有正确答案" : "点字母标出正确答案"}</span>
        </div>
        {body.options.map((o, i) => (
          <div key={i} className="option-row">
            <button
              type="button"
              className={body.answer.includes(o.label) ? "opt-label correct" : "opt-label"}
              title={body.answer.includes(o.label) ? "正确答案（再点取消）" : "设为正确答案"}
              onClick={() => toggle(o.label)}
            >
              {o.label}
            </button>
            <AutoTextarea
              value={o.text}
              onChange={(e) => onChange({ ...body, options: body.options.map((x, j) => (j === i ? { ...x, text: e.target.value } : x)) })}
            />
            <button
              type="button"
              className="icon"
              title="删除这个选项"
              disabled={body.options.length <= 2}
              onClick={() => relabel(body.options.filter((_, j) => j !== i))}
            >
              ×
            </button>
          </div>
        ))}
        <button type="button" disabled={body.options.length >= 8} onClick={() => relabel([...body.options, { label: "", text: "" }])}>
          添加选项
        </button>
      </div>
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function JudgeEditor({ body, onChange }: { body: JudgeBody; onChange: (b: Body) => void }) {
  return (
    <section className="body-editor">
      <TextField label="题干" value={body.stem} placeholder={STEM_HINT} onChange={(stem) => onChange({ ...body, stem })} />
      <div className="field">
        <span>答案</span>
        <div className="segmented">
          {[
            [true, "对"],
            [false, "错"],
          ].map(([v, name]) => (
            <button
              key={String(v)}
              type="button"
              className={body.answer === v ? "on" : ""}
              onClick={() => onChange({ ...body, answer: body.answer === v ? null : (v as boolean) })}
            >
              {name}
            </button>
          ))}
        </div>
      </div>
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function FillEditor({ body, onChange }: { body: FillBody; onChange: (b: Body) => void }) {
  const stemRef = useRef<HTMLTextAreaElement>(null);
  const setStem = (raw: string) => {
    const stem = renumberBlanks(raw);
    onChange({ ...body, stem, blanks: syncBlanks(stem, body.blanks) });
  };
  const insertBlank = () => {
    const el = stemRef.current;
    const at = el ? el.selectionStart : body.stem.length;
    const end = el ? el.selectionEnd : at;
    const placeholder = `{{blank:${countBlanks(body.stem.slice(0, at)) + 1}}}`;
    setStem(body.stem.slice(0, at) + placeholder + body.stem.slice(end));
    requestAnimationFrame(() => {
      el?.focus();
      el?.setSelectionRange(at + placeholder.length, at + placeholder.length);
    });
  };
  return (
    <section className="body-editor">
      <TextField label="题干" textareaRef={stemRef} value={body.stem} placeholder="空的位置用 {{blank:1}}，可以点下面的“插入空”" onChange={setStem} />
      <div>
        <button type="button" onClick={insertBlank}>
          插入空
        </button>
      </div>
      {body.blanks.map((b, i) => (
        <TextField
          key={i}
          label={`第 ${i + 1} 空答案`}
          value={b.answer}
          onChange={(answer) => onChange({ ...body, blanks: body.blanks.map((x, j) => (j === i ? { ...x, answer } : x)) })}
        />
      ))}
      <TextField label="解析" value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

function SolutionEditor({ body, onChange }: { body: SolutionBody; onChange: (b: Body) => void }) {
  return (
    <section className="body-editor">
      <TextField label="题干" value={body.stem} placeholder={STEM_HINT} onChange={(stem) => onChange({ ...body, stem })} />
      <PartsEditor parts={body.parts} depth={0} onChange={(parts) => onChange({ ...body, parts })} />
      <TextField label={body.parts.length ? "整题答案（可空）" : "答案"} value={body.answer ?? ""} onChange={(answer) => onChange({ ...body, answer })} />
      <TextField label={body.parts.length ? "整题解析（可空）" : "解析"} value={body.solution ?? ""} onChange={(solution) => onChange({ ...body, solution })} />
    </section>
  );
}

const MAX_DEPTH = 3;
const DEPTH_LABEL = (depth: number, i: number) => (depth === 0 ? `(${i + 1})` : depth === 1 ? "①②③④⑤⑥⑦⑧⑨⑩"[i] ?? `${i + 1}` : `${i + 1}.`);

function PartsEditor({ parts, depth, onChange }: { parts: Part[]; depth: number; onChange: (p: Part[]) => void }) {
  const update = (i: number, p: Part) => onChange(parts.map((x, j) => (j === i ? p : x)));
  const move = (i: number, d: number) => {
    const next = [...parts];
    [next[i], next[i + d]] = [next[i + d], next[i]];
    onChange(next);
  };
  return (
    <div className={`parts-editor depth-${depth}`}>
      {parts.map((p, i) => (
        <div key={i} className="part">
          <div className="sub-head">
            <span>{depth === 0 ? "小问" : "子问"} {DEPTH_LABEL(depth, i)}</span>
            <span className="actions">
              <button type="button" className="icon" title="上移" disabled={i === 0} onClick={() => move(i, -1)}>
                ↑
              </button>
              <button type="button" className="icon" title="下移" disabled={i === parts.length - 1} onClick={() => move(i, 1)}>
                ↓
              </button>
              <button type="button" className="icon" title="删除这一问" onClick={() => onChange(parts.filter((_, j) => j !== i))}>
                ×
              </button>
            </span>
          </div>
          <TextField label="题干" value={p.stem} onChange={(stem) => update(i, { ...p, stem })} />
          {depth + 1 < MAX_DEPTH && (
            <PartsEditor parts={p.parts ?? []} depth={depth + 1} onChange={(sub) => update(i, { ...p, parts: sub })} />
          )}
          <TextField label="答案" value={p.answer ?? ""} onChange={(answer) => update(i, { ...p, answer })} />
          <TextField label="解析" value={p.solution ?? ""} onChange={(solution) => update(i, { ...p, solution })} />
        </div>
      ))}
      <button type="button" onClick={() => onChange([...parts, { stem: "", answer: "", solution: "" }])}>
        {depth === 0 ? "添加小问" : "添加子问"}
      </button>
    </div>
  );
}
