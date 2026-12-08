// 题目的近似排版预览（HTML + MathJax）。真正的版式在 M3 由模板决定。

import type { ChoiceBody, Part, Question } from "../types";
import { visibleLength } from "../render";
import { Rich } from "./Rich";

const CIRCLED = "①②③④⑤⑥⑦⑧⑨⑩";

function partLabel(depth: number, i: number): string {
  if (depth === 0) return `(${i + 1})`;
  if (depth === 1) return CIRCLED[i] ?? `(${i + 1})`;
  return `${["i", "ii", "iii", "iv", "v", "vi"][i] ?? i + 1}.`;
}

/** 选项排几列：按最长选项的大致宽度（1 / 2 / 4 列，plan.md 5.4）。M3 改成按模板栏宽实测。 */
export function optionColumns(body: ChoiceBody): 1 | 2 | 4 {
  const longest = Math.max(0, ...body.options.map((o) => visibleLength(o.text) + 3));
  if (body.options.length === 4 && longest <= 12) return 4;
  if (longest <= 26) return 2;
  return 1;
}

function Answer({ label, text }: { label: string; text?: string }) {
  if (!text?.trim()) return null;
  return (
    <div className="qv-answer">
      <span className="qv-answer-label">{label}</span>
      <Rich text={text} />
    </div>
  );
}

function Parts({ parts, depth, teacher }: { parts: Part[]; depth: number; teacher: boolean }) {
  return (
    <ol className="qv-parts">
      {parts.map((p, i) => (
        <li key={i}>
          <span className="qv-part-label">{partLabel(depth, i)}</span>
          <div className="qv-part-body">
            <Rich text={p.stem} />
            {p.parts && p.parts.length > 0 && <Parts parts={p.parts} depth={depth + 1} teacher={teacher} />}
            {teacher && <Answer label="答案" text={p.answer} />}
            {teacher && <Answer label="解析" text={p.solution} />}
          </div>
        </li>
      ))}
    </ol>
  );
}

export function QuestionView({ question, teacher }: { question: Question; teacher: boolean }) {
  const body = question.body;
  switch (body.kind) {
    case "choice": {
      const cols = optionColumns(body);
      return (
        <div className="qv">
          <Rich text={body.stem} />
          <div className={`qv-options cols-${cols}`}>
            {body.options.map((o) => (
              <div key={o.label} className={teacher && body.answer.includes(o.label) ? "qv-option correct" : "qv-option"}>
                <span className="qv-option-label">{o.label}.</span>
                <Rich text={o.text} inline />
              </div>
            ))}
          </div>
          {teacher && <Answer label="答案" text={body.answer.join("")} />}
          {teacher && <Answer label="解析" text={body.solution} />}
        </div>
      );
    }
    case "judge":
      return (
        <div className="qv">
          <Rich text={body.stem} />
          {teacher && <Answer label="答案" text={body.answer === null ? "" : body.answer ? "对" : "错"} />}
          {teacher && <Answer label="解析" text={body.solution} />}
        </div>
      );
    case "fill":
      return (
        <div className="qv">
          <Rich text={body.stem} blankAnswers={teacher ? body.blanks.map((b) => b.answer) : undefined} />
          {teacher && <Answer label="解析" text={body.solution} />}
        </div>
      );
    case "solution":
      return (
        <div className="qv">
          <Rich text={body.stem} />
          {body.parts.length > 0 && <Parts parts={body.parts} depth={0} teacher={teacher} />}
          {teacher && <Answer label="答案" text={body.answer} />}
          {teacher && <Answer label="解析" text={body.solution} />}
        </div>
      );
  }
}
