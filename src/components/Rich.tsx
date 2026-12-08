import { useMemo } from "react";
import { renderRich, type RenderOptions } from "../render";

/** 显示 Markdown + 公式 */
export function Rich({
  text,
  inline,
  blankAnswers,
  className,
}: { text: string; className?: string } & RenderOptions) {
  const html = useMemo(
    () => renderRich(text, { inline, blankAnswers }),
    [text, inline, blankAnswers],
  );
  const Tag = inline ? "span" : "div";
  return <Tag className={`rich ${className ?? ""}`} dangerouslySetInnerHTML={{ __html: html }} />;
}
