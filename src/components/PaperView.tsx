// 一份试卷的纸面：卷头、大题、连续的题号和分值，和导出的 PDF 结构一致（版式细节以 PDF 为准）。
// 点一道题选中它，右边组卷面板里可以改分值、换位置、移出试卷。

import { useEffect, useRef } from "react";
import type { Paper, PaperTemplate, Question, QuestionType } from "../types";
import { autoNote, itemTotal, num, numbersTaken, paperTotal, questionLabel, sectionNumber } from "../papers";
import { QuestionView } from "./QuestionView";
import { Icon } from "./Icon";

interface Props {
  paper: Paper;
  template: PaperTemplate | undefined;
  questions: Map<number, Question>;
  types: QuestionType[];
  teacher: boolean;
  selected: number | null;
  onSelect: (id: number | null) => void;
  onBrowse: () => void;
}

export function PaperView({ paper, template, questions, types, teacher, selected, onSelect, onBrowse }: Props) {
  const selectedRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    selectedRef.current?.scrollIntoView({ block: "nearest", behavior: "smooth" });
  }, [selected]);

  const total = paperTotal(paper);
  const info = [
    paper.overrides.duration ? `考试时间：${num(paper.overrides.duration)} 分钟` : "",
    total > 0 && paper.overrides.show_total !== false ? `满分：${num(total)} 分` : "",
  ].filter(Boolean);

  let n = 1;
  const empty = paper.sections.every((s) => s.items.length === 0);

  return (
    <div className="desk" onClick={() => onSelect(null)}>
      <article className="paper stream-paper exam-paper">
        <header className="paper-head exam-head">
          <h2>{paper.title}</h2>
          {paper.overrides.subtitle && <p className="exam-sub">{paper.overrides.subtitle}</p>}
          {info.length > 0 && <p className="exam-sub">{info.join("　　")}</p>}
          {teacher ? (
            <p className="exam-sub teacher-mark">教师版（含答案与解析）</p>
          ) : (
            template?.student_info !== false && <p className="exam-sub exam-student">姓名：<u />　班级：<u />　考号：<u /></p>
          )}
        </header>

        {empty && (
          <div className="paper-empty">
            <p>这份试卷还没有题。</p>
            <p>到题库里挑题：每道题右上角有“加入试卷”。</p>
            <button
              type="button"
              className="text-button"
              onClick={(e) => {
                e.stopPropagation();
                onBrowse();
              }}
            >
              <Icon name="stack" size={12} /> 去题库挑题
            </button>
          </div>
        )}

        {paper.sections.map((s, si) => {
          const note = s.note ?? (template?.section_note === false ? "" : autoNote(s, questions, types, template));
          return (
            <section key={s.id ?? `new-${si}`} className="exam-section">
              <h3 className="exam-section-title">
                <b>
                  {sectionNumber(template, si)}
                  {s.title}
                </b>
                {note && <span>：{note}</span>}
              </h3>
              {s.items.length === 0 && <p className="exam-section-empty">这个大题还没有题。</p>}
              {s.items.map((it) => {
                const q = questions.get(it.question_id);
                const taken = numbersTaken(template, q);
                const label = taken > 1 ? `${n}～${n + taken - 1}` : questionLabel(template, n);
                n += taken;
                const score = itemTotal(it.score);
                const isSel = selected === it.question_id;
                return (
                  <div
                    key={it.question_id}
                    ref={isSel ? selectedRef : undefined}
                    className={`sq${isSel ? " selected" : ""}`}
                    role="button"
                    tabIndex={-1}
                    aria-pressed={isSel}
                    onClick={(e) => {
                      e.stopPropagation();
                      onSelect(it.question_id);
                    }}
                  >
                    <div className="sq-meta">
                      <b>{types.find((t) => t.id === q?.type_id)?.name ?? ""}</b>
                      <span>{num(score)} 分</span>
                    </div>
                    <span className="sq-no">{label}</span>
                    <div className="sq-body">
                      {q ? <QuestionView question={q} teacher={teacher} qtype={types.find((t) => t.id === q.type_id)} /> : <p className="exam-missing">题目读取中…</p>}
                    </div>
                  </div>
                );
              })}
            </section>
          );
        })}
      </article>
    </div>
  );
}
