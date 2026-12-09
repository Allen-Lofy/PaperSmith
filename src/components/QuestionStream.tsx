// 试卷流：当前筛选下的题按卷面大小一道道排在一张连续的纸上。点一道题选中它，右边出现编辑面板。
// 正在编辑的题直接显示编辑中的内容，改一个字纸上马上跟着变。

import { useEffect, useRef } from "react";
import type { KnowledgePoint, Question, QuestionType } from "../types";
import { kpPath, sourceLabel } from "../body";
import { QuestionView } from "./QuestionView";
import type { WithFigures } from "../types";
import { imageFiles } from "../figures";
import { Icon } from "./Icon";

interface Props {
  title: string;
  path: string;
  items: Question[];
  total: number;
  draft: Question | null;
  types: QuestionType[];
  kps: KnowledgePoint[];
  teacher: boolean;
  empty: React.ReactNode;
  /** 纸的标题下面的提示（比如其他学科还有题） */
  notice?: React.ReactNode;
  onSelect: (id: number) => void;
  /** 在纸上调选中那道题的配图（拖宽度、换顺序、换摆法） */
  onFigures: (patch: Partial<WithFigures>) => void;
  /** 图片拖到选中的题上 */
  onDropImages: (files: File[]) => void;
  onMore?: () => void;
  /** 正在组的试卷：每道题上出现“加入试卷” */
  paperTitle?: string;
  isInPaper?: (id: number) => boolean;
  onTogglePaper?: (q: Question) => void;
}

function Meta({ q, types, kps }: { q: Question; types: QuestionType[]; kps: KnowledgePoint[] }) {
  const type = types.find((t) => t.id === q.type_id)?.name ?? q.type_id;
  const kp = q.knowledge_points[0];
  const kpName = kp !== undefined ? kpPath(kps, kp).slice(-1)[0] : undefined;
  const source = sourceLabel(q);
  return (
    <div className="sq-meta">
      <b>{type}</b>
      {q.difficulty !== null && (
        <span className="difficulty-dots" aria-label={`难度 ${q.difficulty}`}>
          {[1, 2, 3, 4, 5].map((d) => (
            <i key={d} className={d <= q.difficulty! ? "on" : ""} />
          ))}
        </span>
      )}
      {source && <span>{source}</span>}
      {kpName && <span className="sq-kp">{kpName}</span>}
      {q.tags.map((t) => (
        <span key={t}>#{t}</span>
      ))}
    </div>
  );
}

export function QuestionStream({ title, path, items, total, draft, types, kps, teacher, empty, notice, onSelect, onFigures, onDropImages, onMore, paperTitle, isInPaper, onTogglePaper }: Props) {
  const selectedRef = useRef<HTMLDivElement>(null);
  const selectedId = draft ? (draft.id ?? "new") : null;

  // 选中的题滚到看得见的地方
  useEffect(() => {
    selectedRef.current?.scrollIntoView({ block: "nearest", behavior: "smooth" });
  }, [selectedId]);

  const block = (q: Question, n: number | null, key: string | number) => {
    const selected = draft !== null && (draft.id === q.id || (q.id === null && draft.id === null));
    const shown = selected ? draft : q;
    return (
      <div
        key={key}
        ref={selected ? selectedRef : undefined}
        className={`sq${selected ? " selected" : ""}`}
        role="button"
        tabIndex={-1}
        aria-pressed={selected}
        onClick={() => q.id !== null && onSelect(q.id)}
        onDragOver={(e) => selected && e.dataTransfer.types.includes("Files") && e.preventDefault()}
        onDrop={(e) => {
          const files = imageFiles(e.dataTransfer);
          if (selected && files.length) {
            e.preventDefault();
            onDropImages(files);
          }
        }}
      >
        <Meta q={shown} types={types} kps={kps} />
        {onTogglePaper && q.id !== null && (
          <button
            type="button"
            className={`paper-toggle${isInPaper?.(q.id) ? " added" : ""}`}
            title={isInPaper?.(q.id) ? `已在“${paperTitle}”里，点一下移出` : `加入“${paperTitle}”`}
            onClick={(e) => {
              e.stopPropagation();
              onTogglePaper(q);
            }}
          >
            <Icon name={isInPaper?.(q.id) ? "check" : "plus"} size={12} />
            {isInPaper?.(q.id) ? "已加入" : "加入试卷"}
          </button>
        )}
        <span className="sq-no">{n === null ? "新" : `${n}.`}</span>
        <div className="sq-body">
          <QuestionView question={shown} teacher={teacher} qtype={types.find((t) => t.id === shown.type_id)} onFigures={selected ? onFigures : undefined} />
        </div>
      </div>
    );
  };

  return (
    <div className="desk">
      <article className="paper stream-paper">
        <header className="paper-head">
          {path && <p className="paper-path">{path}</p>}
          <h2>{title}</h2>
          <p className="paper-sub">
            共 {total} 道，{teacher ? "教师版" : "学生版"}
          </p>
          {notice && <p className="paper-notice">{notice}</p>}
        </header>
        {draft && draft.id === null && block(draft, null, "new")}
        {items.length === 0 && !(draft && draft.id === null) ? (
          <div className="paper-empty">{empty}</div>
        ) : (
          items.map((q, i) => block(q, i + 1, q.id!))
        )}
        {total > items.length && (
          <div className="paper-more">
            <button type="button" onClick={onMore}>
              再显示 {Math.min(100, total - items.length)} 道（还有 {total - items.length} 道）
            </button>
          </div>
        )}
      </article>
    </div>
  );
}
