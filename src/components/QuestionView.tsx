// 题目的近似排版预览（HTML + MathJax）。真正的版式在 M3 由模板决定。
// 教师版里答案用“红笔”色，学生版不显示答案。

import type { Body, ChoiceOption, Part, Question, QuestionType } from "../types";
import { CIRCLED } from "../body";
import { visibleLength } from "../render";
import { Rich } from "./Rich";
import { FigureBlock, FigureOptions, type FigureEdit } from "./Figures";
import { assetUrl } from "../api";

function partLabel(depth: number, i: number): string {
  if (depth === 0) return `(${i + 1})`;
  if (depth === 1) return CIRCLED[i] ?? `(${i + 1})`;
  return `${["i", "ii", "iii", "iv", "v", "vi"][i] ?? i + 1}.`;
}

/** 选项排几列：题型指定了就照办，否则按最长选项的大致宽度（1 / 2 / 4 列，plan.md 5.4）。M3 改成按模板栏宽实测。 */
export function optionColumns(options: ChoiceOption[], fixed = 0): 1 | 2 | 4 {
  if (fixed === 1 || fixed === 2 || fixed === 4) return fixed;
  const longest = Math.max(0, ...options.map((o) => visibleLength(o.text) + 3));
  if (options.length % 4 === 0 && longest <= 12) return 4;
  if (longest <= 26) return 2;
  return 1;
}

function Answer({ label, text, children }: { label: string; text?: string; children?: React.ReactNode }) {
  if (!children && !text?.trim()) return null;
  return (
    <div className="qv-answer">
      <span className="qv-answer-label">{label}</span>
      {children ?? <Rich text={text!} />}
    </div>
  );
}

function Options({ options, correct, teacher, columns }: { options: ChoiceOption[]; correct: (l: string) => boolean; teacher: boolean; columns: number }) {
  // 选项全是图：按图排成 2×2 或 1×4
  if (options.length > 0 && options.every((o) => o.figure)) {
    return <FigureOptions options={options} correct={correct} teacher={teacher} />;
  }
  return (
    <div className={`qv-options cols-${optionColumns(options, columns)}`}>
      {options.map((o) => (
        <div key={o.label} className={teacher && correct(o.label) ? "qv-option correct" : "qv-option"}>
          <span className="qv-option-label">{o.label}.</span>
          <span>
            <Rich text={o.text} inline />
            {o.figure && <img className="qv-option-fig" src={assetUrl(o.figure)} alt={`选项 ${o.label}`} draggable={false} />}
          </span>
        </div>
      ))}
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
            <FigureBlock part={p} text={p.stem} render={(t) => <Rich text={t} />} />
            {p.parts && p.parts.length > 0 && <Parts parts={p.parts} depth={depth + 1} teacher={teacher} />}
            {teacher && <Answer label="答" text={p.answer} />}
            {teacher && <Answer label="析" text={p.solution} />}
          </div>
        </li>
      ))}
    </ol>
  );
}

function AnswerSpace({ lines }: { lines: number }) {
  if (lines <= 0) return null;
  return <div className="qv-space" style={{ height: `${Math.min(lines, 12) * 1.9}em` }} aria-label={`答题区 ${lines} 行`} />;
}

function BodyView({ body, teacher, qtype, edit }: { body: Body; teacher: boolean; qtype?: QuestionType; edit?: FigureEdit }) {
  const columns = qtype?.layout.option_columns ?? 0;
  switch (body.kind) {
    case "choice":
      return (
        <>
          <FigureBlock
            part={body}
            edit={edit}
            text={body.stem}
            render={(t) => <Rich text={t} />}
            extra={
              body.statements &&
              body.statements.length > 0 && (
                <ol className="qv-statements">
                  {body.statements.map((s, i) => (
                    <li key={i}>
                      <span>{CIRCLED[i] ?? i + 1}</span>
                      <Rich text={s} inline />
                    </li>
                  ))}
                </ol>
              )
            }
          />
          <Options options={body.options} correct={(l) => body.answer.includes(l)} teacher={teacher} columns={columns} />
          {teacher && <Answer label="答" text={body.answer.join("")} />}
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    case "judge":
      return (
        <>
          <FigureBlock
            part={body}
            edit={edit}
            text={body.stem}
            render={(t) => <Rich text={t} />}
            extra={!teacher && <span className="qv-judge">（　　）</span>}
          />
          {teacher && <Answer label="答" text={body.answer === null ? "" : body.answer ? "对" : "错"} />}
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    case "fill":
      return (
        <>
          <FigureBlock
            part={body}
            edit={edit}
            text={body.stem}
            render={(t) => <Rich text={t} blankAnswers={teacher ? body.blanks.map((b) => b.answer) : undefined} blankHints={body.blanks.map((b) => b.hint)} />}
          />
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    case "solution":
      return (
        <>
          <FigureBlock part={body} edit={edit} text={body.stem} render={(t) => <Rich text={t} />} />
          {body.conditions && body.conditions.length > 0 && (
            <ol className="qv-statements">
              {body.conditions.map((c, i) => (
                <li key={i}>
                  <span>{CIRCLED[i] ?? i + 1}</span>
                  <Rich text={c} inline />
                </li>
              ))}
            </ol>
          )}
          {body.parts.length > 0 && <Parts parts={body.parts} depth={0} teacher={teacher} />}
          {!teacher && <AnswerSpace lines={qtype?.layout.answer_lines ?? 0} />}
          {teacher &&
            body.conditions?.map((_, i) =>
              body.condition_answers?.[i]?.trim() ? <Answer key={i} label={`选${CIRCLED[i] ?? i + 1}`} text={body.condition_answers[i]} /> : null,
            )}
          {teacher && <Answer label="答" text={body.answer} />}
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    case "group":
      return (
        <>
          <FigureBlock part={body} edit={edit} text={body.stem} render={(t) => <Rich text={t} className="qv-material" />} />
          <ol className="qv-children">
            {body.children.map((c, i) => (
              <li key={i}>
                <span className="qv-child-no">{i + 1}.</span>
                <div className="qv-part-body">
                  <BodyView body={c} teacher={teacher} />
                </div>
              </li>
            ))}
          </ol>
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    case "cloze":
      return (
        <>
          <FigureBlock
            part={body}
            edit={edit}
            text={body.stem}
            render={(t) => <Rich text={t} numberBlanks blankAnswers={teacher ? body.items.map((it) => it.options.find((o) => o.label === it.answer)?.text) : undefined} />}
          />
          <ol className="qv-children">
            {body.items.map((it, i) => (
              <li key={i}>
                <span className="qv-child-no">{i + 1}.</span>
                <div className="qv-part-body">
                  <Options options={it.options} correct={(l) => it.answer === l} teacher={teacher} columns={columns || 4} />
                </div>
              </li>
            ))}
          </ol>
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    case "shared_choice":
      return (
        <>
          <FigureBlock part={body} edit={edit} text={body.stem} render={(t) => <Rich text={t} numberBlanks blankAnswers={teacher ? body.answers : undefined} />} />
          <Options options={body.options} correct={(l) => body.answers.includes(l)} teacher={false} columns={columns || 1} />
          {teacher && <Answer label="答" text={body.answers.map((a, i) => `${i + 1}. ${a ?? "—"}`).join("　")} />}
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    case "essay": {
      const area = body.answer_area;
      return (
        <>
          <FigureBlock part={body} edit={edit} text={body.stem} render={(t) => <Rich text={t} />} />
          {!teacher && area?.kind === "grid" && (
            <div className="qv-grid" aria-label={`作文格 ${area.count} 格`}>
              {Array.from({ length: 40 }, (_, i) => (
                <span key={i} />
              ))}
              <p className="qv-note">共 {area.count} 格（预览只画前两行）</p>
            </div>
          )}
          {!teacher && area?.kind === "lines" && <AnswerSpace lines={area.count} />}
          {teacher && <Answer label="范文" text={body.sample} />}
          {teacher && <Answer label="析" text={body.solution} />}
        </>
      );
    }
  }
}

export function QuestionView({
  question,
  teacher,
  qtype,
  onFigures,
}: {
  question: Question;
  teacher: boolean;
  qtype?: QuestionType;
  /** 给了就能在纸上直接调题干配图（选中的题） */
  onFigures?: FigureEdit["onChange"];
}) {
  return (
    <div className="qv">
      <BodyView body={question.body} teacher={teacher} qtype={qtype} edit={onFigures ? { onChange: onFigures } : undefined} />
    </div>
  );
}
