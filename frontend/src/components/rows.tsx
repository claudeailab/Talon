import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { AlertCircle, Info } from "lucide-react";
import { cx } from "../lib/format";
import { Button, Card } from "./ui";

/** Settings layout: one card of rows with small section headers, and a Save bar at the bottom. */
export function RowCard({ children, className }: { children: ReactNode; className?: string }) {
  return <Card className={cx("overflow-hidden", className)}>{children}</Card>;
}

export function Section({ title, badge, right }: { title: ReactNode; badge?: ReactNode; right?: ReactNode }) {
  return (
    <div className="flex min-h-9 flex-wrap items-center justify-between gap-x-3 gap-y-1 border-t border-zinc-100 bg-zinc-50/80 px-5 py-1.5 first:border-t-0 dark:border-white/5 dark:bg-white/[0.02]">
      <div className="flex min-w-0 flex-wrap items-center gap-2">
        <span className="text-[11px] font-semibold tracking-wider text-zinc-400 uppercase dark:text-zinc-500">{title}</span>
        {badge}
      </div>
      {right && <div className="flex items-center gap-2">{right}</div>}
    </div>
  );
}

/** A name with an optional hint on the left, the control on the right (stacked on a phone). */
export function Row({
  label,
  hint,
  tip,
  children,
  className,
  inline,
}: {
  label: ReactNode;
  hint?: ReactNode;
  /** an explanation behind an (i) next to the name: shown on hover, or on a tap */
  tip?: ReactNode;
  children?: ReactNode;
  className?: string;
  /** keep the control on the right on a phone too (a switch) */
  inline?: boolean;
}) {
  return (
    <div
      className={cx(
        "flex min-h-13 gap-2 border-t border-zinc-100 px-5 py-2.5 first:border-t-0 sm:gap-6 dark:border-white/5",
        inline ? "flex-row items-center justify-between gap-4" : "flex-col sm:flex-row sm:items-center sm:justify-between",
        className,
      )}
    >
      <div className="min-w-0">
        <div className="flex min-w-0 items-center text-[13.5px] font-medium break-words">
          <span className="min-w-0">{label}</span>
          {tip && <Tip label={typeof label === "string" ? label : "this setting"}>{tip}</Tip>}
        </div>
        {hint && <div className="text-xs break-words text-zinc-500 dark:text-zinc-400">{hint}</div>}
      </div>
      {children && <div className="flex min-w-0 shrink-0 flex-wrap items-center gap-2 sm:justify-end">{children}</div>}
    </div>
  );
}

/** Full-width content inside the card (a callout, a list, a progress bar). */
export function RowBlock({ children, className }: { children: ReactNode; className?: string }) {
  return <div className={cx("border-t border-zinc-100 px-5 py-3 first:border-t-0 dark:border-white/5", className)}>{children}</div>;
}

/**
 * The bar at the bottom of every settings card: Discard and Save, greyed out until something
 * changed. While a required value is missing or one is not valid, Save stays greyed out and
 * the bar says what to fix.
 */
export function SaveBar({
  dirty,
  problem,
  onSave,
  onDiscard,
  loading,
  note,
  saveText = "Save",
  className,
}: {
  /** something was changed */
  dirty: boolean;
  /** what is missing or wrong, e.g. "Enter the sender address"; null when it can be saved */
  problem?: string | null;
  onSave: () => void;
  onDiscard?: () => void;
  loading?: boolean;
  /** shown instead of "Unsaved changes" */
  note?: ReactNode;
  saveText?: string;
  className?: string;
}) {
  const blocked = dirty && !!problem;
  return (
    <div className={cx("flex flex-wrap items-center justify-end gap-2 border-t border-zinc-100 bg-zinc-50/80 px-5 py-2.5 dark:border-white/5 dark:bg-white/[0.02]", className)}>
      <span className={cx("mr-auto flex min-w-0 items-center gap-1.5 text-xs", blocked ? "font-medium text-amber-700 dark:text-amber-400" : "text-zinc-500")}>
        {blocked && <AlertCircle className="size-3.5 shrink-0" />}
        {!dirty ? "No unsaved changes" : blocked ? problem : (note ?? "Unsaved changes")}
      </span>
      {onDiscard && (
        <Button size="sm" disabled={!dirty || loading} onClick={onDiscard}>
          Discard
        </Button>
      )}
      <Button size="sm" variant="primary" disabled={!dirty || !!problem} loading={loading} onClick={onSave}>
        {saveText}
      </Button>
    </div>
  );
}

/** In a dialog's footer, left of the buttons: why the Save (or Next) button is off. */
export function FormHint({ text }: { text?: string | null }) {
  if (!text) return null;
  return (
    <span className="mr-auto flex min-w-0 items-center gap-1.5 text-xs font-medium text-amber-700 dark:text-amber-400">
      <AlertCircle className="size-3.5 shrink-0" />
      {text}
    </span>
  );
}

/**
 * An (i) after a name; its text shows while the mouse is over it, or after a tap (a tap
 * elsewhere or Escape closes it). Drawn above the page, so a card's edge does not cut it off.
 */
export function Tip({ label, children }: { label: string; children: ReactNode }) {
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState<{ left: number; top: number; up: boolean } | null>(null);
  const btn = useRef<HTMLButtonElement>(null);
  const box = useRef<HTMLSpanElement>(null);
  useLayoutEffect(() => {
    if (!open || !btn.current) return setPos(null);
    const r = btn.current.getBoundingClientRect();
    const w = Math.min(288, window.innerWidth - 24);
    const left = Math.max(12, Math.min(r.left + r.width / 2 - w / 2, window.innerWidth - w - 12));
    const up = r.bottom + 120 > window.innerHeight && r.top > 120;
    setPos({ left, top: up ? r.top - 6 : r.bottom + 6, up });
  }, [open]);
  useEffect(() => {
    if (!open) return;
    const away = (e: PointerEvent) => {
      if (!btn.current?.contains(e.target as Node) && !box.current?.contains(e.target as Node)) setOpen(false);
    };
    const esc = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    const close = () => setOpen(false);
    document.addEventListener("pointerdown", away);
    document.addEventListener("keydown", esc);
    window.addEventListener("scroll", close, true);
    window.addEventListener("resize", close);
    return () => {
      document.removeEventListener("pointerdown", away);
      document.removeEventListener("keydown", esc);
      window.removeEventListener("scroll", close, true);
      window.removeEventListener("resize", close);
    };
  }, [open]);
  return (
    <>
      <button
        ref={btn}
        type="button"
        aria-label={`About ${label}`}
        aria-expanded={open}
        onPointerEnter={(e) => e.pointerType === "mouse" && setOpen(true)}
        onPointerLeave={(e) => e.pointerType === "mouse" && setOpen(false)}
        onClick={() => setOpen((o) => !o)}
        className="ml-1 inline-flex size-5 shrink-0 items-center justify-center rounded-full text-zinc-400 transition hover:text-brand-600 focus-visible:ring-2 focus-visible:ring-brand-500/40 focus-visible:outline-none dark:text-zinc-500 dark:hover:text-brand-400"
      >
        <Info className="size-3.5" />
      </button>
      {open &&
        pos &&
        createPortal(
          <span
            ref={box}
            role="tooltip"
            style={{ left: pos.left, top: pos.top, width: Math.min(288, window.innerWidth - 24) }}
            className={cx(
              "fixed z-50 rounded-lg bg-zinc-900 px-3 py-2 text-xs leading-relaxed font-normal text-white shadow-lg dark:bg-zinc-700",
              pos.up && "-translate-y-full",
            )}
          >
            {children}
          </span>,
          document.body,
        )}
    </>
  );
}
