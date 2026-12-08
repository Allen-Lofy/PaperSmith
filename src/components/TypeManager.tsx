// 题型管理（plan.md 5.9）：看、改内置题型（可恢复默认），新建、复制、删除自建题型。
// 改题型不会改已经录好的题：题目里存的是录入时的实际内容。

import { useEffect, useState } from "react";
import { api, errorText } from "../api";
import { BASE_NAMES, LABEL_STYLE_NAMES, labelsFor } from "../body";
import type { BaseKind, LabelStyle, QuestionType } from "../types";
import { Icon } from "./Icon";

interface Props {
  types: QuestionType[];
  onChanged: () => Promise<QuestionType[]>;
  onClose: () => void;
  ask: (message: string, ok: string, danger?: boolean) => Promise<boolean>;
}

const OPTION_BASES: BaseKind[] = ["choice", "cloze", "shared_choice"];

function blankType(): QuestionType {
  return {
    id: "", name: "", base: "choice", builtin: false, modified: false, multiple: false, min_answers: 1,
    option_count: 4, label_style: "upper", custom_labels: "", shuffle: true, statements: false,
    scoring: { full: 0, partial: "none", partial_score: 0, per_blank: 0 },
    layout: { option_columns: 0, answer_lines: 0, section_title: "" },
  };
}

export function TypeManager({ types, onChanged, onClose, ask }: Props) {
  const [selected, setSelected] = useState<string>(types[0]?.id ?? "");
  const [draft, setDraft] = useState<QuestionType | null>(null);
  const [saved, setSaved] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [usage, setUsage] = useState<number | null>(null);

  const dirty = draft !== null && JSON.stringify(draft) !== saved;

  const load = (t: QuestionType) => {
    setDraft(t);
    setSaved(JSON.stringify(t));
    setError(null);
    setUsage(null);
    if (t.id) api.questionTypeUsage(t.id).then(setUsage).catch(() => {});
  };

  useEffect(() => {
    const t = types.find((x) => x.id === selected);
    if (t && t.id !== draft?.id) load(t);
  }, [selected, types]); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && !document.querySelector(".modal") && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  const pick = async (id: string) => {
    if (dirty && !(await ask("这个题型改了还没保存，要放弃修改吗？", "放弃修改", true))) return;
    const t = types.find((x) => x.id === id);
    setSelected(id);
    if (t) load(t);
  };

  const save = async () => {
    if (!draft) return;
    try {
      const t = await api.saveQuestionType(draft);
      await onChanged();
      setSelected(t.id);
      load(t);
    } catch (e) {
      setError(errorText(e));
    }
  };

  const duplicate = () => {
    if (!draft) return;
    load({ ...draft, id: "", name: `${draft.name}（副本）`, builtin: false, modified: false });
  };

  const remove = async () => {
    if (!draft?.id) return;
    const msg = draft.builtin
      ? `把“${draft.name}”恢复成默认设置？已经录好的题不受影响。`
      : `删除题型“${draft.name}”？`;
    if (!(await ask(msg, draft.builtin ? "恢复默认" : "删除", !draft.builtin))) return;
    try {
      await api.deleteQuestionType(draft.id);
      const next = await onChanged();
      const t = next.find((x) => x.id === draft.id) ?? next[0];
      setSelected(t.id);
      load(t);
    } catch (e) {
      setError(errorText(e));
    }
  };

  const set = <K extends keyof QuestionType>(k: K, v: QuestionType[K]) => draft && setDraft({ ...draft, [k]: v });
  const builtins = types.filter((t) => t.builtin);
  const custom = types.filter((t) => !t.builtin);

  return (
    <div className="sheet-backdrop" onMouseDown={onClose}>
      <div className="sheet" role="dialog" aria-modal="true" aria-label="题型" onMouseDown={(e) => e.stopPropagation()}>
        <aside className="sheet-list">
          <div className="sheet-list-head">
            <h2>题型</h2>
            <button type="button" className="ghost-icon" title="新建题型" onClick={() => load(blankType())}>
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
            {custom.length === 0 && <p className="nav-empty">还没有。可以新建，或者复制一个自带题型再改。</p>}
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
              <h3>{draft.id ? draft.name || "未命名" : "新题型"}</h3>
              <button type="button" className="ghost-icon" title="关闭（Esc）" onClick={onClose}>
                <Icon name="close" />
              </button>
            </header>
            <div className="sheet-scroll">
              {error && <div className="error-bar" role="alert">{error}</div>}
              <p className="hint-text">
                改题型只影响以后新录的题，已经录好的题不会变。
                {usage !== null && usage > 0 && ` 现在有 ${usage} 道题是这个题型。`}
              </p>

              <fieldset>
                <legend>基本</legend>
                <label className="field">
                  <span>名称</span>
                  <input type="text" value={draft.name} onChange={(e) => set("name", e.target.value)} placeholder="如 双选题、作图题" />
                </label>
                <label className="field">
                  <span>基本结构</span>
                  <select value={draft.base} disabled={!!draft.id} onChange={(e) => set("base", e.target.value as BaseKind)}>
                    {(Object.keys(BASE_NAMES) as BaseKind[]).map((b) => (
                      <option key={b} value={b}>
                        {BASE_NAMES[b]}
                      </option>
                    ))}
                  </select>
                </label>
              </fieldset>

              {OPTION_BASES.includes(draft.base) && (
                <fieldset>
                  <legend>选项</legend>
                  <label className="field">
                    <span>默认个数</span>
                    <input
                      type="number"
                      min={2}
                      max={10}
                      value={draft.option_count}
                      onChange={(e) => set("option_count", Math.max(2, Math.min(10, Number(e.target.value) || 2)))}
                    />
                  </label>
                  <label className="field">
                    <span>标签</span>
                    <select value={draft.label_style} onChange={(e) => set("label_style", e.target.value as LabelStyle)}>
                      {(Object.keys(LABEL_STYLE_NAMES) as LabelStyle[]).map((s) => (
                        <option key={s} value={s}>
                          {LABEL_STYLE_NAMES[s]}
                        </option>
                      ))}
                    </select>
                  </label>
                  {draft.label_style === "custom" && (
                    <label className="field wide">
                      <span>自己的标签（空格分开）</span>
                      <input type="text" value={draft.custom_labels} onChange={(e) => set("custom_labels", e.target.value)} placeholder="如 Ⅰ Ⅱ Ⅲ Ⅳ" />
                    </label>
                  )}
                  <div className="field wide">
                    <span>效果</span>
                    <div className="label-preview">
                      {labelsFor(draft, draft.option_count).map((l, i) => (
                        <span key={i}>{l}</span>
                      ))}
                    </div>
                  </div>
                  {draft.base === "choice" && (
                    <>
                      <div className="field">
                        <span>答案</span>
                        <div className="segmented">
                          <button type="button" className={!draft.multiple ? "on" : ""} onClick={() => setDraft({ ...draft, multiple: false, min_answers: 1 })}>
                            单选
                          </button>
                          <button type="button" className={draft.multiple ? "on" : ""} onClick={() => setDraft({ ...draft, multiple: true, min_answers: Math.max(1, draft.min_answers) })}>
                            多选
                          </button>
                        </div>
                      </div>
                      {draft.multiple && (
                        <label className="field">
                          <span>至少几个答案</span>
                          <input type="number" min={1} max={draft.option_count} value={draft.min_answers} onChange={(e) => set("min_answers", Math.max(1, Number(e.target.value) || 1))} />
                        </label>
                      )}
                      <label className="check wide">
                        <input type="checkbox" checked={draft.statements} onChange={(e) => set("statements", e.target.checked)} />
                        题干带命题列表 ①②③（组合选择）
                      </label>
                    </>
                  )}
                  <label className="check wide">
                    <input type="checkbox" checked={draft.shuffle} onChange={(e) => set("shuffle", e.target.checked)} />
                    出 AB 卷时可以打乱选项顺序
                  </label>
                </fieldset>
              )}

              <fieldset>
                <legend>评分</legend>
                <label className="field">
                  <span>满分</span>
                  <input
                    type="number"
                    min={0}
                    step={0.5}
                    value={draft.scoring.full || ""}
                    placeholder="组卷时再定"
                    onChange={(e) => set("scoring", { ...draft.scoring, full: Number(e.target.value) || 0 })}
                  />
                </label>
                {draft.base === "choice" && draft.multiple && (
                  <>
                    <label className="field">
                      <span>部分选对</span>
                      <select value={draft.scoring.partial} onChange={(e) => set("scoring", { ...draft.scoring, partial: e.target.value as QuestionType["scoring"]["partial"] })}>
                        <option value="none">不给分</option>
                        <option value="per_correct">按选对的个数给分</option>
                        <option value="fixed">给固定分</option>
                      </select>
                    </label>
                    {draft.scoring.partial !== "none" && (
                      <label className="field">
                        <span>{draft.scoring.partial === "fixed" ? "给几分" : "每选对一个给几分"}</span>
                        <input
                          type="number"
                          min={0}
                          step={0.5}
                          value={draft.scoring.partial_score || ""}
                          placeholder={draft.scoring.partial === "per_correct" ? "满分平均分" : ""}
                          onChange={(e) => set("scoring", { ...draft.scoring, partial_score: Number(e.target.value) || 0 })}
                        />
                      </label>
                    )}
                  </>
                )}
                {draft.base === "fill" && (
                  <label className="field">
                    <span>每空几分</span>
                    <input
                      type="number"
                      min={0}
                      step={0.5}
                      value={draft.scoring.per_blank || ""}
                      placeholder="满分平均分"
                      onChange={(e) => set("scoring", { ...draft.scoring, per_blank: Number(e.target.value) || 0 })}
                    />
                  </label>
                )}
              </fieldset>

              <fieldset>
                <legend>排版</legend>
                <label className="field">
                  <span>大题标题里的名称</span>
                  <input
                    type="text"
                    value={draft.layout.section_title}
                    placeholder={draft.name || "用题型名"}
                    onChange={(e) => set("layout", { ...draft.layout, section_title: e.target.value })}
                  />
                </label>
                {OPTION_BASES.includes(draft.base) && (
                  <label className="field">
                    <span>选项排几列</span>
                    <select
                      value={draft.layout.option_columns}
                      onChange={(e) => set("layout", { ...draft.layout, option_columns: Number(e.target.value) as 0 | 1 | 2 | 4 })}
                    >
                      <option value={0}>按长度自动</option>
                      <option value={1}>1 列</option>
                      <option value={2}>2 列</option>
                      <option value={4}>4 列</option>
                    </select>
                  </label>
                )}
                {(draft.base === "solution" || draft.base === "essay" || draft.base === "group") && (
                  <label className="field">
                    <span>学生版留几行答题区</span>
                    <input
                      type="number"
                      min={0}
                      max={60}
                      value={draft.layout.answer_lines}
                      onChange={(e) => set("layout", { ...draft.layout, answer_lines: Math.max(0, Number(e.target.value) || 0) })}
                    />
                  </label>
                )}
              </fieldset>
            </div>
            <footer className="sheet-foot">
              {draft.id && (
                <button type="button" className={draft.builtin ? "" : "danger"} onClick={remove} disabled={draft.builtin && !draft.modified}>
                  {draft.builtin ? "恢复默认" : "删除"}
                </button>
              )}
              {draft.id && (
                <button type="button" onClick={duplicate}>
                  复制为新题型
                </button>
              )}
              <span className="spacer" />
              <button type="button" className="primary" onClick={save} disabled={!dirty && !!draft.id}>
                {draft.id ? "保存" : "建好了"}
              </button>
            </footer>
          </section>
        )}
      </div>
    </div>
  );
}
