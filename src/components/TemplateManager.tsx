// 排版模板（plan.md 5.5）：看、改自带模板（可恢复默认），新建、复制、删除自己的模板。
// 模板存在题库的 templates 文件夹里，一份试卷还可以在组卷面板里单独改几项。

import { useEffect, useState } from "react";
import { api, errorText } from "../api";
import { builtinTemplates } from "../papers";
import type { PaperSize, PaperTemplate } from "../types";
import { Icon } from "./Icon";

interface Props {
  templates: PaperTemplate[];
  initial?: string;
  onChanged: () => Promise<PaperTemplate[]>;
  onClose: () => void;
  ask: (message: string, ok: string, danger?: boolean) => Promise<boolean>;
}

const PAPER_SIZES: PaperSize[] = ["A4", "A3", "B5", "16K", "8K"];
const SIDES = ["上", "右", "下", "左"];

export function TemplateManager({ templates, initial, onChanged, onClose, ask }: Props) {
  const [selected, setSelected] = useState<string>(initial ?? templates[0]?.id ?? "");
  const [draft, setDraft] = useState<PaperTemplate | null>(null);
  const [saved, setSaved] = useState("");
  const [error, setError] = useState<string | null>(null);
  const dirty = draft !== null && JSON.stringify(draft) !== saved;

  const load = (t: PaperTemplate) => {
    setDraft(t);
    setSaved(JSON.stringify(t));
    setError(null);
  };

  useEffect(() => {
    const t = templates.find((x) => x.id === selected);
    if (t && t.id !== draft?.id) load(t);
  }, [selected, templates]); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && !document.querySelector(".modal") && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  const pick = async (id: string) => {
    if (dirty && !(await ask("这个模板改了还没保存，要放弃修改吗？", "放弃修改", true))) return;
    const t = templates.find((x) => x.id === id);
    setSelected(id);
    if (t) load(t);
  };

  const save = async () => {
    if (!draft) return;
    try {
      const t = await api.savePaperTemplate(draft);
      await onChanged();
      setSelected(t.id);
      load(t);
    } catch (e) {
      setError(errorText(e));
    }
  };

  const remove = async () => {
    if (!draft?.id) return;
    const msg = draft.builtin ? `把“${draft.name}”恢复成默认设置？` : `删除模板“${draft.name}”？用它的试卷会改用“通用试卷”。`;
    if (!(await ask(msg, draft.builtin ? "恢复默认" : "删除", !draft.builtin))) return;
    try {
      await api.deletePaperTemplate(draft.id);
      const next = await onChanged();
      const t = next.find((x) => x.id === draft.id) ?? next[0];
      setSelected(t.id);
      load(t);
    } catch (e) {
      setError(errorText(e));
    }
  };

  const set = <K extends keyof PaperTemplate>(k: K, v: PaperTemplate[K]) => draft && setDraft({ ...draft, [k]: v });
  const numField = (k: "size_title" | "size_section" | "size_body" | "size_answer" | "line_spread" | "column_sep", label: string, step = 0.5) =>
    draft && (
      <label className="field">
        <span>{label}</span>
        <input type="number" step={step} value={draft[k]} onChange={(e) => set(k, Number(e.target.value) || 0)} />
      </label>
    );
  const textField = (k: "font_cn" | "font_cn_heading" | "font_latin" | "question_number" | "part_number" | "option_label" | "section_number" | "page_number", label: string, placeholder?: string, wide = false) =>
    draft && (
      <label className={`field${wide ? " wide" : ""}`}>
        <span>{label}</span>
        <input type="text" value={draft[k]} placeholder={placeholder} onChange={(e) => set(k, e.target.value)} />
      </label>
    );
  const check = (k: "landscape" | "column_rule" | "header" | "student_info" | "section_note" | "continuous_subquestions" | "answer_space", label: string) =>
    draft && (
      <label className="check wide">
        <input type="checkbox" checked={draft[k]} onChange={(e) => set(k, e.target.checked)} />
        <span>{label}</span>
      </label>
    );

  const builtins = templates.filter((t) => t.builtin);
  const custom = templates.filter((t) => !t.builtin);

  return (
    <div className="sheet-backdrop" onMouseDown={onClose}>
      <div className="sheet" role="dialog" aria-modal="true" aria-label="排版模板" onMouseDown={(e) => e.stopPropagation()}>
        <aside className="sheet-list">
          <div className="sheet-list-head">
            <h2>排版模板</h2>
            <button
              type="button"
              className="ghost-icon"
              title="新建模板"
              onClick={() => load({ ...builtinTemplates()[0], id: "", name: "", builtin: false, modified: false })}
            >
              <Icon name="plus" />
            </button>
          </div>
          <div className="sheet-list-scroll">
            <p className="list-caption">自带</p>
            {builtins.map((t) => (
              <button key={t.id} type="button" className={`nav-row${draft?.id === t.id ? " selected" : ""}`} onClick={() => pick(t.id)}>
                <span className="nav-label">{t.name}</span>
                {t.modified && <span className="nav-count" title="改过设置">已改</span>}
              </button>
            ))}
            <p className="list-caption">自己建的</p>
            {custom.length === 0 && <p className="nav-empty">还没有。可以新建，或者复制一个自带模板再改。</p>}
            {custom.map((t) => (
              <button key={t.id} type="button" className={`nav-row${draft?.id === t.id ? " selected" : ""}`} onClick={() => pick(t.id)}>
                <span className="nav-label">{t.name}</span>
              </button>
            ))}
          </div>
        </aside>

        {draft && (
          <section className="sheet-body">
            <header className="sheet-head">
              <h3>{draft.id ? draft.name || "未命名" : "新模板"}</h3>
              <button type="button" className="ghost-icon" title="关闭（Esc）" onClick={onClose}>
                <Icon name="close" />
              </button>
            </header>
            <div className="sheet-scroll">
              {error && <div className="error-bar" role="alert">{error}</div>}

              <fieldset>
                <legend>名称</legend>
                <label className="field wide">
                  <span>模板名称</span>
                  <input type="text" value={draft.name} placeholder="如 月考卷、校本作业" onChange={(e) => set("name", e.target.value)} />
                </label>
              </fieldset>

              <fieldset>
                <legend>纸张</legend>
                <label className="field">
                  <span>纸张</span>
                  <select value={draft.paper} onChange={(e) => set("paper", e.target.value as PaperSize)}>
                    {PAPER_SIZES.map((p) => (
                      <option key={p}>{p}</option>
                    ))}
                  </select>
                </label>
                <div className="field">
                  <span>栏数</span>
                  <div className="segmented small">
                    {([1, 2] as const).map((c) => (
                      <button key={c} type="button" className={draft.columns === c ? "on" : ""} onClick={() => set("columns", c)}>
                        {c === 1 ? "单栏" : "双栏"}
                      </button>
                    ))}
                  </div>
                </div>
                {numField("column_sep", "栏间距（毫米）", 1)}
                <div className="field wide">
                  <span>页边距（毫米）</span>
                  <div className="margin-inputs">
                    {SIDES.map((side, i) => (
                      <label key={side}>
                        <span>{side}</span>
                        <input
                          type="number"
                          step={1}
                          value={draft.margins[i]}
                          onChange={(e) => {
                            const m = [...draft.margins] as PaperTemplate["margins"];
                            m[i] = Number(e.target.value) || 0;
                            set("margins", m);
                          }}
                        />
                      </label>
                    ))}
                  </div>
                </div>
                {check("landscape", "横向")}
                {check("column_rule", "双栏中间画分栏线")}
              </fieldset>

              <fieldset>
                <legend>字体</legend>
                {textField("font_cn", "中文正文", "系统默认（宋体）")}
                {textField("font_cn_heading", "中文标题", "和正文一样，加粗")}
                {textField("font_latin", "西文", "默认（Latin Modern）")}
                <p className="field wide hint-text">填这台电脑上已经装了的字体名，如 Songti SC、Kaiti SC、Times New Roman。没装的字体导出时会提示。</p>
              </fieldset>

              <fieldset>
                <legend>字号（磅）和行距</legend>
                {numField("size_title", "卷标题")}
                {numField("size_section", "大题标题")}
                {numField("size_body", "正文")}
                {numField("size_answer", "答案解析")}
                {numField("line_spread", "行距（倍）", 0.05)}
                <p className="field wide hint-text">五号 = 10.5 磅，小四 = 12 磅，四号 = 14 磅，小三 = 15 磅，三号 = 16 磅。</p>
              </fieldset>

              <fieldset>
                <legend>编号</legend>
                {textField("question_number", "题号", "{n}.")}
                {textField("part_number", "小问", "({n})")}
                {textField("option_label", "选项标签", "{l}.")}
                {textField("section_number", "大题编号", "{cn}、")}
                <p className="field wide hint-text">{"{n} 是数字，{c} 是圈数字 ①，{l} 是选项字母，{cn} 是一、二、三。"}</p>
              </fieldset>

              <fieldset>
                <legend>版面</legend>
                {check("header", "卷头（标题、考试时间、满分）")}
                {check("student_info", "考生信息栏（姓名、班级、考号）")}
                {check("section_note", "大题标题后自动写“本题共…小题，每小题…分”")}
                {check("continuous_subquestions", "题组、完形、七选五的小题接着全卷题号编（英语卷的习惯）")}
                {textField("page_number", "页码", "第 {p} 页（共 {t} 页）", true)}
                <p className="field wide hint-text">{"{p} 是当前页，{t} 是总页数；空着就不要页码。"}</p>
              </fieldset>

              <fieldset>
                <legend>答案</legend>
                <div className="field wide">
                  <span>教师版的答案放在</span>
                  <div className="segmented small">
                    <button type="button" className={draft.answers === "inline" ? "on" : ""} onClick={() => set("answers", "inline")}>
                      每题后面
                    </button>
                    <button type="button" className={draft.answers === "end" ? "on" : ""} onClick={() => set("answers", "end")}>
                      集中在卷尾
                    </button>
                  </div>
                </div>
                {check("answer_space", "学生版在解答题后留答题空白（行数在题型里设）")}
              </fieldset>
            </div>
            <footer className="sheet-foot">
              {draft.id && (!draft.builtin || draft.modified) && (
                <button type="button" className="text-button" onClick={remove}>
                  {draft.builtin ? (
                    <>
                      <Icon name="reset" size={12} /> 恢复默认
                    </>
                  ) : (
                    <>
                      <Icon name="trash" size={12} /> 删除
                    </>
                  )}
                </button>
              )}
              {draft.id && (
                <button type="button" className="text-button" onClick={() => load({ ...draft, id: "", name: `${draft.name}（副本）`, builtin: false, modified: false })}>
                  <Icon name="copy" size={12} /> 复制
                </button>
              )}
              <span className="spacer" />
              <button type="button" className="primary" disabled={!dirty} onClick={save}>
                保存
              </button>
            </footer>
          </section>
        )}
      </div>
    </div>
  );
}
