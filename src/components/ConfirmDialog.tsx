import { useEffect, useRef } from "react";

export interface ConfirmRequest {
  message: string;
  ok: string;
  danger?: boolean;
  resolve: (ok: boolean) => void;
}

/** 应用内的确认框（系统 WebView 里的 window.confirm 不一定能用） */
export function ConfirmDialog({ request }: { request: ConfirmRequest | null }) {
  const okRef = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    if (!request) return;
    okRef.current?.focus();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") request.resolve(false);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [request]);
  if (!request) return null;
  return (
    <div className="modal-backdrop" onMouseDown={() => request.resolve(false)}>
      <div className="modal" role="alertdialog" aria-modal="true" onMouseDown={(e) => e.stopPropagation()}>
        <p>{request.message}</p>
        <div className="modal-buttons">
          <button type="button" onClick={() => request.resolve(false)}>
            取消
          </button>
          <button type="button" ref={okRef} className={request.danger ? "primary danger-fill" : "primary"} onClick={() => request.resolve(true)}>
            {request.ok}
          </button>
        </div>
      </div>
    </div>
  );
}
