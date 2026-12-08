import { useMemo } from "react";
import { renderRich, type RenderOptions } from "../render";

/** 显示 Markdown + 公式 */
export function Rich({
  text,
  inline,
  blankAnswers,
  blankHints,
  numberBlanks,
  className,
}: { text: string; className?: string } & RenderOptions) {
  const key = JSON.stringify([blankAnswers, blankHints]);
  const html = useMemo(
    () => renderRich(text, { inline, blankAnswers, blankHints, numberBlanks }),
    [text, inline, key, numberBlanks], // eslint-disable-line react-hooks/exhaustive-deps
  );
  const Tag = inline ? "span" : "div";
  return <Tag className={`rich ${className ?? ""}`} dangerouslySetInnerHTML={{ __html: html }} />;
}
