// 一套线条图标：16×16 网格，1.5 线宽，圆头圆角，颜色跟随文字。

const PATHS = {
  search: "M7 12.5a5.5 5.5 0 1 0 0-11 5.5 5.5 0 0 0 0 11ZM11 11l3.5 3.5",
  plus: "M8 3v10M3 8h10",
  minus: "M3 8h10",
  close: "M4 4l8 8M12 4l-8 8",
  check: "M3 8.5l3.2 3L13 4.5",
  trash: "M2.5 4.5h11M6 4.5V3h4v1.5M4 4.5l.7 9h6.6l.7-9M6.8 7v4.5M9.2 7v4.5",
  pencil: "M10.5 2.5l3 3L6 13H3v-3l7.5-7.5Z",
  chevronRight: "M6 3.5L10.5 8 6 12.5",
  chevronDown: "M3.5 6L8 10.5 12.5 6",
  up: "M8 13V3M4 7l4-4 4 4",
  down: "M8 3v10M4 9l4 4 4-4",
  // 一叠纸：全部题目
  stack: "M3 5.5h10v8H3zM4.5 3.5h7M6 1.8h4",
  // 收件箱：未归类
  inbox: "M2.5 9.5h3l1 1.5h3l1-1.5h3M2.5 9.5l1.6-6h7.8l1.6 6v4h-11v-4Z",
  // 树枝：知识点
  branch: "M4 2.5v11M4 6h3.5a2 2 0 0 1 2 2v0M4 10.5h3.5M11.5 8a1.5 1.5 0 1 0 0 .01M9.5 10.5a1.5 1.5 0 1 0 0 .01",
  tag: "M2.5 2.5h5.3l5.7 5.7-5.3 5.3-5.7-5.7V2.5ZM5.3 5.3h.01",
  // 版式：题型
  shapes: "M2.5 2.5h4.5v4.5H2.5zM9 2.5h4.5v4.5H9zM2.5 9h4.5v4.5H2.5zM11.25 9v4.5M9 11.25h4.5",
  sidebar: "M2.5 3h11v10h-11zM6 3v10",
  more: "M3.5 8h.01M8 8h.01M12.5 8h.01",
  dot: "M8 8h.01",
  copy: "M5.5 5.5h8v8h-8zM10.5 5.5v-3h-8v8h3",
  reset: "M3 8a5 5 0 1 0 1.5-3.6M3 2.5v2.5h2.5",
  folder: "M2.5 4V13h11V5.5H7.5L6 4H2.5Z",
  grip: "M6 4h.01M10 4h.01M6 8h.01M10 8h.01M6 12h.01M10 12h.01",
  image: "M2.5 3.5h11v9h-11zM2.5 10.5l3-3 3 3 2-2 2.5 2.5M10.5 6.2h.01",
  code: "M5.5 4.5L2 8l3.5 3.5M10.5 4.5L14 8l-3.5 3.5",
  // 一张卷子：试卷
  paper: "M3.5 1.5h6l3 3v10h-9zM9.5 1.5v3h3M5.5 7.5h5M5.5 10h5M5.5 12.5h3",
  // 往外送：导出
  export: "M8 10V2.5M5 5.5l3-3 3 3M3 9.5v4h10v-4",
  sun: "M8 10.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5ZM8 1.5v1.5M8 13v1.5M1.5 8H3M13 8h1.5M3.4 3.4l1 1M11.6 11.6l1 1M3.4 12.6l1-1M11.6 4.4l1-1",
} as const;

export type IconName = keyof typeof PATHS;

export function Icon({ name, size = 16, className }: { name: IconName; size?: number; className?: string }) {
  return (
    <svg
      className={`icon ${className ?? ""}`}
      width={size}
      height={size}
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      strokeWidth={1.5}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <path d={PATHS[name]} />
    </svg>
  );
}
