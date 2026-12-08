import type { Question, QuestionType } from "../types";
import { sourceLabel } from "../body";
import { Rich } from "./Rich";

interface Props {
  items: Question[];
  types: QuestionType[];
  selectedId: number | null;
  onSelect: (id: number) => void;
}

export function QuestionList({ items, types, selectedId, onSelect }: Props) {
  const typeName = (id: string) => types.find((t) => t.id === id)?.name ?? id;
  return (
    <ul className="qlist" role="listbox" aria-label="题目">
      {items.map((q) => (
        <li
          key={q.id}
          role="option"
          aria-selected={q.id === selectedId}
          className={q.id === selectedId ? "selected" : ""}
          onClick={() => q.id !== null && onSelect(q.id)}
        >
          <div className="qlist-meta">
            <span className="chip">{typeName(q.type_id)}</span>
            {q.difficulty !== null && (
              <span className="difficulty" title={`难度 ${q.difficulty}`}>
                {"●".repeat(q.difficulty)}
                <span className="dim">{"●".repeat(5 - q.difficulty)}</span>
              </span>
            )}
            <span className="qlist-source">{sourceLabel(q)}</span>
            {q.subject !== "数学" && <span className="chip subtle">{q.subject}</span>}
          </div>
          <Rich className="qlist-stem" text={q.body.stem || "（没有题干）"} />
          {q.tags.length > 0 && (
            <div className="qlist-tags">
              {q.tags.map((t) => (
                <span key={t} className="tag">
                  {t}
                </span>
              ))}
            </div>
          )}
        </li>
      ))}
    </ul>
  );
}
