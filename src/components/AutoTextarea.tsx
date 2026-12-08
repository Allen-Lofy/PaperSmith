import { forwardRef, useLayoutEffect, useRef, type TextareaHTMLAttributes } from "react";

/** 随内容自动变高的输入框 */
export const AutoTextarea = forwardRef<HTMLTextAreaElement, TextareaHTMLAttributes<HTMLTextAreaElement>>(
  function AutoTextarea(props, outerRef) {
    const inner = useRef<HTMLTextAreaElement | null>(null);
    useLayoutEffect(() => {
      const el = inner.current;
      if (!el) return;
      el.style.height = "auto";
      el.style.height = `${el.scrollHeight + 2}px`;
    }, [props.value]);
    return (
      <textarea
        rows={1}
        spellCheck={false}
        {...props}
        ref={(el) => {
          inner.current = el;
          if (typeof outerRef === "function") outerRef(el);
          else if (outerRef) outerRef.current = el;
        }}
      />
    );
  },
);
