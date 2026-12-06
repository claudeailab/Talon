import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useId,
  useLayoutEffect,
  useRef,
  useState,
  type ButtonHTMLAttributes,
  type HTMLAttributes,
  type InputHTMLAttributes,
  type ReactNode,
  type SelectHTMLAttributes,
  type Ref,
} from "react";
import { createPortal } from "react-dom";
import {
  AlertTriangle,
  CalendarDays,
  CheckCircle2,
  Clock,
  Info,
  Loader2,
  X,
  XCircle,
} from "lucide-react";
import { cx, dateFormat, dateToIso, isoToDate, timeFormat } from "../lib/format";

/* ------------------------------------------------------------------ Button */
type Variant = "primary" | "secondary" | "ghost" | "danger" | "soft" | "link";
const variants: Record<Variant, string> = {
  primary:
    "bg-brand-600 text-white shadow-sm shadow-brand-600/25 hover:bg-brand-500 active:bg-brand-700 disabled:bg-brand-600/50",
  secondary:
    "bg-white text-zinc-800 ring-1 ring-inset ring-zinc-200 shadow-xs hover:bg-zinc-50 dark:bg-white/5 dark:text-zinc-100 dark:ring-white/10 dark:hover:bg-white/10",
  ghost:
    "text-zinc-600 hover:bg-zinc-100 hover:text-zinc-900 dark:text-zinc-400 dark:hover:bg-white/5 dark:hover:text-zinc-100",
  danger:
    "bg-rose-600 text-white shadow-sm shadow-rose-600/25 hover:bg-rose-500 disabled:bg-rose-600/50",
  soft: "bg-brand-50 text-brand-700 hover:bg-brand-100 dark:bg-brand-500/10 dark:text-brand-300 dark:hover:bg-brand-500/20",
  // text only, no box: for actions in a section header
  link: "px-1! text-brand-600 hover:text-brand-500 disabled:text-zinc-400 dark:text-brand-400 dark:hover:text-brand-300 dark:disabled:text-zinc-500",
};

export function Button({
  variant = "secondary",
  size = "md",
  loading,
  icon,
  className,
  children,
  disabled,
  ...rest
}: ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: Variant;
  size?: "sm" | "md" | "lg";
  loading?: boolean;
  icon?: ReactNode;
}) {
  return (
    <button
      className={cx(
        "inline-flex items-center justify-center gap-2 rounded-xl font-medium whitespace-nowrap transition-all duration-150 disabled:cursor-not-allowed disabled:opacity-60",
        size === "sm" && "h-8 px-3 text-[13px]",
        size === "md" && "h-9.5 px-4 text-sm",
        size === "lg" && "h-11 px-5 text-[15px]",
        variants[variant],
        className,
      )}
      disabled={disabled || loading}
      {...rest}
    >
      {loading ? <Loader2 className="size-4 animate-spin" /> : icon}
      {children}
    </button>
  );
}

export function IconButton({
  label,
  className,
  children,
  ...rest
}: ButtonHTMLAttributes<HTMLButtonElement> & { label: string }) {
  return (
    <button
      aria-label={label}
      title={label}
      className={cx(
        "inline-flex size-9 items-center justify-center rounded-xl text-zinc-500 transition hover:bg-zinc-100 hover:text-zinc-900 disabled:opacity-40 dark:text-zinc-400 dark:hover:bg-white/5 dark:hover:text-white",
        className,
      )}
      {...rest}
    >
      {children}
    </button>
  );
}

/* ------------------------------------------------------------------ Card */
export function Card({
  className,
  children,
  ...rest
}: HTMLAttributes<HTMLDivElement> & { children: ReactNode }) {
  return (
    <div className={cx("card", className)} {...rest}>
      {children}
    </div>
  );
}

export function CardHeader({
  title,
  subtitle,
  icon,
  actions,
  inline,
}: {
  title: ReactNode;
  subtitle?: ReactNode;
  icon?: ReactNode;
  actions?: ReactNode;
  /** one line: a small icon, the title and the subtitle next to it (the Dashboard's cards) */
  inline?: boolean;
}) {
  if (inline)
    return (
      <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2 px-5 pt-4 pb-3">
        <div className="flex min-w-0 flex-1 items-center gap-2.5">
          {icon && (
            <div className="flex size-7 shrink-0 items-center justify-center rounded-lg bg-zinc-100 text-zinc-600 dark:bg-white/5 dark:text-zinc-300 [&>svg]:size-4">
              {icon}
            </div>
          )}
          <h3 className="flex min-w-0 flex-wrap items-baseline gap-x-2 text-[15px] font-semibold tracking-tight">
            <span className="[overflow-wrap:anywhere]">{title}</span>
            {subtitle && <span className="[overflow-wrap:anywhere] text-[13px] font-normal text-zinc-500 dark:text-zinc-400">{subtitle}</span>}
          </h3>
        </div>
        {actions && <div className="flex shrink-0 items-center gap-2">{actions}</div>}
      </div>
    );
  return (
    <div className="flex flex-wrap items-start justify-between gap-x-4 gap-y-3 px-5 pt-5 pb-3">
      {/* on narrow screens the actions move below the title instead of squeezing it */}
      <div className="flex min-w-[11rem] flex-1 items-center gap-3">
        {icon && (
          <div className="flex size-9 shrink-0 items-center justify-center rounded-xl bg-zinc-100 text-zinc-600 dark:bg-white/5 dark:text-zinc-300">
            {icon}
          </div>
        )}
        <div className="min-w-0">
          <h3 className="[overflow-wrap:anywhere] text-[15px] font-semibold tracking-tight">
            {title}
          </h3>
          {subtitle && (
            <p className="[overflow-wrap:anywhere] text-[13px] text-zinc-500 dark:text-zinc-400">
              {subtitle}
            </p>
          )}
        </div>
      </div>
      {actions && (
        <div className="flex shrink-0 items-center gap-2">{actions}</div>
      )}
    </div>
  );
}

/* ------------------------------------------------------------------ Badge */
type Tone = "neutral" | "green" | "amber" | "red" | "blue" | "violet";
const tones: Record<Tone, string> = {
  neutral:
    "bg-zinc-100 text-zinc-700 ring-zinc-200 dark:bg-white/5 dark:text-zinc-300 dark:ring-white/10",
  green:
    "bg-emerald-50 text-emerald-700 ring-emerald-600/15 dark:bg-emerald-500/10 dark:text-emerald-400 dark:ring-emerald-400/20",
  amber:
    "bg-amber-50 text-amber-700 ring-amber-600/20 dark:bg-amber-500/10 dark:text-amber-400 dark:ring-amber-400/20",
  red: "bg-rose-50 text-rose-700 ring-rose-600/15 dark:bg-rose-500/10 dark:text-rose-400 dark:ring-rose-400/20",
  blue: "bg-sky-50 text-sky-700 ring-sky-600/15 dark:bg-sky-500/10 dark:text-sky-400 dark:ring-sky-400/20",
  violet:
    "bg-brand-50 text-brand-700 ring-brand-600/15 dark:bg-brand-500/10 dark:text-brand-300 dark:ring-brand-400/20",
};

export function Badge({
  tone = "neutral",
  dot,
  children,
  className,
}: {
  tone?: Tone;
  dot?: boolean;
  children: ReactNode;
  className?: string;
}) {
  return (
    <span
      className={cx(
        "inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-xs font-medium whitespace-nowrap ring-1 ring-inset",
        tones[tone],
        className,
      )}
    >
      {dot && <span className="size-1.5 rounded-full bg-current" />}
      {children}
    </span>
  );
}

export function StatusDot({
  tone,
  pulse,
}: {
  tone: "green" | "amber" | "red" | "zinc" | "blue";
  pulse?: boolean;
}) {
  const c = {
    green: "bg-emerald-500",
    amber: "bg-amber-500",
    red: "bg-rose-500",
    zinc: "bg-zinc-400",
    blue: "bg-sky-500",
  }[tone];
  return (
    <span className="relative inline-flex size-2.5">
      {pulse && (
        <span
          className={cx(
            "absolute inline-flex h-full w-full animate-ping rounded-full opacity-60",
            c,
          )}
        />
      )}
      <span className={cx("relative inline-flex size-2.5 rounded-full", c)} />
    </span>
  );
}

/* ------------------------------------------------------------------ Progress */
export function Progress({
  value,
  tone = "brand",
  className,
  striped,
}: {
  /** null: busy, amount unknown (a sliding bar) */
  value: number | null;
  tone?: "brand" | "green" | "amber" | "red" | "blue";
  className?: string;
  striped?: boolean;
}) {
  const c = {
    brand: "bg-gradient-to-r from-brand-500 to-violet-500",
    green: "bg-emerald-500",
    amber: "bg-amber-500",
    red: "bg-rose-500",
    blue: "bg-sky-500",
  }[tone];
  return (
    <div
      className={cx(
        "h-2 overflow-hidden rounded-full bg-zinc-200/70 dark:bg-white/[0.08]",
        className,
      )}
    >
      <div
        className={cx(
          "h-full rounded-full transition-[width] duration-700 ease-out",
          c,
          striped && "animate-pulse",
        )}
        style={value === null
          ? { width: "30%", animation: "indeterminate 1.4s ease-in-out infinite" }
          : { width: `${Math.max(0, Math.min(100, value))}%` }}
      />
    </div>
  );
}

export function usageTone(p: number): "brand" | "amber" | "red" {
  return p >= 90 ? "red" : p >= 75 ? "amber" : "brand";
}

/* ------------------------------------------------------------------ Form */
export function Field({
  label,
  hint,
  error,
  children,
}: {
  label: ReactNode;
  hint?: ReactNode;
  error?: string | null;
  children: ReactNode;
}) {
  return (
    <label className="block">
      <span className="mb-1.5 block text-[13px] font-medium text-zinc-700 dark:text-zinc-300">
        {label}
      </span>
      {children}
      {error ? (
        <span className="mt-1.5 block text-xs text-rose-600 dark:text-rose-400">
          {error}
        </span>
      ) : (
        hint && (
          <span className="mt-1.5 block text-xs text-zinc-500 dark:text-zinc-400">
            {hint}
          </span>
        )
      )}
    </label>
  );
}

const inputCls =
  "block w-full rounded-xl border-0 bg-white px-3.5 py-2.5 text-sm text-zinc-900 shadow-xs ring-1 ring-inset ring-zinc-200 placeholder:text-zinc-400 transition focus:ring-2 focus:ring-brand-500 focus:outline-none disabled:opacity-60 dark:bg-white/[0.04] dark:text-white dark:ring-white/10 dark:placeholder:text-zinc-500 dark:focus:ring-brand-400";

export function Input({
  className,
  ...rest
}: InputHTMLAttributes<HTMLInputElement> & { ref?: Ref<HTMLInputElement> }) {
  return <input className={cx(inputCls, className)} {...rest} />;
}

/** A time of day ("hh:mm", 24-hour) picked from lists of hours and minutes, shown in
 *  the chosen time format (17:45 or 5:45 PM). The lists open in a portal, so a card
 *  can never cut them off. */
export function TimeInput({
  value,
  onChange,
  className,
  step = 5,
}: {
  value: string;
  onChange: (v: string) => void;
  className?: string;
  /** minutes between choices */
  step?: number;
}) {
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState<{ top: number; left: number } | null>(null);
  const btn = useRef<HTMLButtonElement>(null);
  const pop = useRef<HTMLDivElement>(null);
  const twelve = timeFormat() === "12h";
  const m = /^(\d{1,2}):(\d{2})$/.exec(value);
  const h = m ? Math.min(23, Number(m[1])) : 0;
  const min = m ? Math.min(59, Number(m[2])) : 0;
  const p2 = (n: number) => String(n).padStart(2, "0");
  const show = (hh: number, mm: number) =>
    twelve ? `${hh % 12 || 12}:${p2(mm)} ${hh < 12 ? "AM" : "PM"}` : `${p2(hh)}:${p2(mm)}`;
  const set = (hh: number, mm: number) => onChange(`${p2(hh)}:${p2(mm)}`);
  const minutes = Array.from({ length: Math.ceil(60 / step) }, (_, i) => i * step);
  if (!minutes.includes(min)) minutes.push(min), minutes.sort((x, y) => x - y);
  const hours = twelve ? [12, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11] : Array.from({ length: 24 }, (_, i) => i);
  const pm = h >= 12;
  const hourOf = (shown: number) => (twelve ? (shown % 12) + (pm ? 12 : 0) : shown);

  useLayoutEffect(() => {
    if (!open) return setPos(null);
    const t = btn.current?.getBoundingClientRect();
    const w = pop.current?.offsetWidth ?? 220;
    const ph = pop.current?.offsetHeight ?? 260;
    if (!t) return;
    const left = Math.max(8, Math.min(t.right - w, window.innerWidth - w - 8));
    const below = window.innerHeight - t.bottom - 14;
    setPos({ top: below >= ph || below > t.top ? t.bottom + 6 : t.top - 6 - ph, left });
    // the chosen hour and minute in view
    pop.current?.querySelectorAll("[data-on='1']").forEach((el) => (el as HTMLElement).scrollIntoView({ block: "center" }));
  }, [open]);
  useEffect(() => {
    if (!open) return;
    const down = (e: MouseEvent) => {
      const n = e.target as Node;
      if (!btn.current?.contains(n) && !pop.current?.contains(n)) setOpen(false);
    };
    const key = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    const away = (e: Event) => !pop.current?.contains(e.target as Node) && setOpen(false);
    document.addEventListener("mousedown", down);
    document.addEventListener("keydown", key);
    window.addEventListener("scroll", away, true);
    return () => {
      document.removeEventListener("mousedown", down);
      document.removeEventListener("keydown", key);
      window.removeEventListener("scroll", away, true);
    };
  }, [open]);

  const cell = (on: boolean) =>
    cx(
      "w-full rounded-lg px-2 py-1.5 text-center text-[13px] tabular transition",
      on ? "bg-brand-600 font-semibold text-white" : "text-zinc-700 hover:bg-zinc-100 dark:text-zinc-300 dark:hover:bg-white/10",
    );
  const column = (label: string, children: ReactNode) => (
    <div className="flex min-w-0 flex-1 flex-col">
      <div className="pb-1 text-center text-[11px] font-medium tracking-wide text-zinc-400 uppercase">{label}</div>
      <div className="max-h-52 space-y-0.5 overflow-y-auto pr-0.5">{children}</div>
    </div>
  );

  return (
    <>
      <button
        ref={btn}
        type="button"
        aria-label="Time"
        aria-haspopup="dialog"
        aria-expanded={open}
        onClick={() => setOpen(!open)}
        className={cx(inputCls, "flex items-center justify-between gap-2 text-left tabular", className)}
      >
        <span>{show(h, min)}</span>
        <Clock className="size-4 shrink-0 text-zinc-400" />
      </button>
      {open &&
        createPortal(
          <div
            ref={pop}
            role="dialog"
            aria-label="Choose a time"
            style={pos ? { top: pos.top, left: pos.left } : { visibility: "hidden", top: 0, left: 0 }}
            className={cx("fixed z-[70] flex gap-1.5 rounded-xl bg-white p-2 shadow-xl ring-1 ring-zinc-200 dark:bg-zinc-900 dark:ring-white/10", twelve ? "w-64" : "w-44")}
          >
            {column(
              "Hour",
              hours.map((x) => {
                const on = hourOf(x) === h;
                return (
                  <button key={x} type="button" data-on={on ? "1" : "0"} className={cell(on)} onClick={() => set(hourOf(x), min)}>
                    {twelve ? x : p2(x)}
                  </button>
                );
              }),
            )}
            {column(
              "Min",
              minutes.map((x) => (
                <button
                  key={x}
                  type="button"
                  data-on={x === min ? "1" : "0"}
                  className={cell(x === min)}
                  onClick={() => {
                    set(h, x);
                    setOpen(false);
                  }}
                >
                  {p2(x)}
                </button>
              )),
            )}
            {twelve &&
              column(
                "",
                (["AM", "PM"] as const).map((x) => {
                  const on = (x === "PM") === pm;
                  return (
                    <button key={x} type="button" className={cell(on)} onClick={() => set((h % 12) + (x === "PM" ? 12 : 0), min)}>
                      {x}
                    </button>
                  );
                }),
              )}
          </div>,
          document.body,
        )}
    </>
  );
}

/** A date typed in the chosen date format, with a calendar button. `value` is the text the user sees. */
export function DateInput({ value, onChange, className }: { value: string; onChange: (text: string) => void; className?: string }) {
  const picker = useRef<HTMLInputElement>(null);
  const iso = dateToIso(value) ?? "";
  return (
    <div className={cx("relative", className)}>
      <input
        value={value}
        onChange={(e) => onChange(e.target.value.replace(/[^\d./-]/g, ""))}
        placeholder={dateFormat()}
        inputMode="numeric"
        maxLength={10}
        className={cx(inputCls, "tabular pr-10")}
      />
      <button
        type="button"
        aria-label="Choose a date"
        onClick={() => {
          const el = picker.current;
          if (!el) return;
          try {
            el.showPicker();
          } catch {
            el.focus();
            el.click();
          }
        }}
        className="absolute top-1/2 right-1.5 flex size-7 -translate-y-1/2 items-center justify-center rounded-lg text-zinc-400 hover:bg-zinc-100 hover:text-zinc-600 dark:hover:bg-white/10 dark:hover:text-zinc-200"
      >
        <CalendarDays className="size-4" />
      </button>
      {/* the browser's own calendar; its value is converted to the chosen format */}
      <input
        ref={picker}
        type="date"
        tabIndex={-1}
        aria-hidden
        value={iso}
        onChange={(e) => {
          if (e.target.value) onChange(isoToDate(e.target.value));
        }}
        className="pointer-events-none absolute right-2 bottom-0 h-0 w-0 opacity-0"
      />
    </div>
  );
}

export function Select({
  className,
  children,
  ...rest
}: SelectHTMLAttributes<HTMLSelectElement>) {
  return (
    <select
      className={cx(inputCls, "appearance-auto pr-8", className)}
      {...rest}
    >
      {children}
    </select>
  );
}

export function Switch({
  checked,
  onChange,
  disabled,
  label,
}: {
  checked: boolean;
  onChange: (v: boolean) => void;
  disabled?: boolean;
  label?: string;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      aria-label={label}
      disabled={disabled}
      onClick={() => onChange(!checked)}
      className={cx(
        "relative inline-flex h-6 w-11 shrink-0 items-center rounded-full transition-colors duration-200 disabled:opacity-50",
        checked ? "bg-brand-600" : "bg-zinc-300 dark:bg-white/15",
      )}
    >
      <span
        className={cx(
          "inline-block size-5 rounded-full bg-white shadow-sm ring-1 ring-black/5 transition-transform duration-200",
          checked ? "translate-x-5.5" : "translate-x-0.5",
        )}
      />
    </button>
  );
}

export function ToggleRow({
  title,
  description,
  checked,
  onChange,
  disabled,
}: {
  title: ReactNode;
  description?: ReactNode;
  checked: boolean;
  onChange: (v: boolean) => void;
  disabled?: boolean;
}) {
  return (
    <div className="flex items-center justify-between gap-6 py-3">
      <div>
        <div className="text-sm font-medium">{title}</div>
        {description && (
          <div className="mt-0.5 text-[13px] text-zinc-500 dark:text-zinc-400">
            {description}
          </div>
        )}
      </div>
      <Switch
        checked={checked}
        onChange={onChange}
        disabled={disabled}
        label={typeof title === "string" ? title : undefined}
      />
    </div>
  );
}

/** Two or three tabs inside a card or page section, as one full-width switch. */
export function SubTabs<T extends string>({
  value,
  onChange,
  tabs,
  className,
}: {
  value: T;
  onChange: (v: T) => void;
  tabs: { value: T; label: ReactNode; count?: number }[];
  className?: string;
}) {
  return (
    <div className={cx("flex rounded-xl bg-zinc-100 p-1 dark:bg-white/5", className)} role="tablist">
      {tabs.map((t) => (
        <button
          key={t.value}
          type="button"
          role="tab"
          aria-selected={value === t.value}
          onClick={() => onChange(t.value)}
          className={cx(
            "flex flex-1 items-center justify-center gap-1.5 rounded-lg px-3 py-1.5 text-center text-[13px] font-semibold transition",
            value === t.value
              ? "bg-white text-zinc-900 shadow-sm dark:bg-white/10 dark:text-white"
              : "text-zinc-500 hover:bg-white/60 hover:text-zinc-800 dark:hover:bg-white/5 dark:hover:text-zinc-200",
          )}
        >
          {t.label}
          {t.count != null && <span className="rounded-full bg-brand-100 px-1.5 text-[11px] text-brand-700 dark:bg-brand-500/20 dark:text-brand-300">{t.count}</span>}
        </button>
      ))}
    </div>
  );
}

export function Segmented<T extends string>({
  value,
  onChange,
  options,
  size = "md",
}: {
  value: T;
  onChange: (v: T) => void;
  options: { value: T; label: ReactNode; tone?: string }[];
  size?: "sm" | "md";
}) {
  return (
    <div className="inline-flex rounded-xl bg-zinc-100 p-1 dark:bg-white/5">
      {options.map((o) => (
        <button
          type="button"
          key={o.value}
          onClick={() => onChange(o.value)}
          className={cx(
            "rounded-lg font-medium transition-all",
            size === "sm" ? "px-2.5 py-1 text-xs" : "px-3.5 py-1.5 text-[13px]",
            value === o.value
              ? cx(
                  "bg-white shadow-sm dark:bg-zinc-700/80",
                  o.tone ?? "text-zinc-900 dark:text-white",
                )
              : "text-zinc-500 hover:bg-white/60 hover:text-zinc-800 dark:text-zinc-400 dark:hover:bg-white/5 dark:hover:text-zinc-200",
          )}
        >
          {o.label}
        </button>
      ))}
    </div>
  );
}

export function Tabs<T extends string>({
  value,
  onChange,
  tabs,
}: {
  value: T;
  onChange: (v: T) => void;
  tabs: { value: T; label: ReactNode; icon?: ReactNode }[];
}) {
  // on a phone, tabs with icons become a grid of tiles; many tabs without
  // icons become a dropdown, because they do not fit in one row
  const tiles = tabs.every((t) => t.icon);
  const dropdown =
    !tiles && tabs.length > 5 && tabs.every((t) => typeof t.label === "string");
  return (
    <>
      {tiles && (
        <div className="grid gap-2 sm:hidden" style={{ gridTemplateColumns: `repeat(${Math.min(tabs.length, 4)}, minmax(0, 1fr))` }}>
          {tabs.map((t) => (
            <button
              key={t.value}
              type="button"
              onClick={() => onChange(t.value)}
              aria-pressed={value === t.value}
              className={cx(
                "flex min-w-0 flex-col items-center gap-1.5 rounded-xl px-0.5 py-3 text-[11.5px] font-medium ring-1 transition ring-inset [&>svg]:size-5",
                value === t.value
                  ? "bg-brand-600 text-white ring-brand-600 dark:bg-brand-500 dark:ring-brand-500"
                  : "bg-white text-zinc-600 ring-zinc-200 hover:bg-zinc-50 dark:bg-white/[0.04] dark:text-zinc-300 dark:ring-white/10",
              )}
            >
              {t.icon}
              <span className="flex max-w-full flex-wrap items-center justify-center gap-1 text-center">{t.label}</span>
            </button>
          ))}
        </div>
      )}
      {dropdown && (
        <Select
          value={value}
          onChange={(e) => onChange(e.target.value as T)}
          className="sm:hidden"
          aria-label="Section"
        >
          {tabs.map((t) => (
            <option key={t.value} value={t.value}>
              {t.label as string}
            </option>
          ))}
        </Select>
      )}
      <div
        className={cx(
          (dropdown || tiles) && "hidden sm:flex",
          "flex gap-1 overflow-x-auto overflow-y-hidden shadow-[inset_0_-1px_0_var(--color-zinc-200)] [scrollbar-width:none] dark:shadow-[inset_0_-1px_0_rgb(255_255_255/0.1)] [&::-webkit-scrollbar]:hidden",
        )}
      >
        {tabs.map((t) => (
          <button
            key={t.value}
            type="button"
            onClick={() => onChange(t.value)}
            className={cx(
              "flex items-center gap-2 rounded-t-lg border-b-2 px-2.5 py-2.5 text-sm font-medium whitespace-nowrap transition sm:px-3",
              value === t.value
                ? "border-brand-600 bg-brand-50/50 text-brand-700 dark:border-brand-400 dark:bg-brand-500/10 dark:text-brand-300"
                : "border-transparent text-zinc-500 hover:border-zinc-300 hover:bg-zinc-100 hover:text-zinc-800 dark:text-zinc-400 dark:hover:border-white/20 dark:hover:bg-white/5 dark:hover:text-zinc-200",
            )}
          >
            {t.label}
          </button>
        ))}
      </div>
    </>
  );
}

/* ------------------------------------------------------------------ Modal */
export function Modal({
  open,
  onClose,
  title,
  description,
  children,
  footer,
  size = "md",
  icon,
}: {
  open: boolean;
  onClose: () => void;
  title: ReactNode;
  description?: ReactNode;
  children?: ReactNode;
  footer?: ReactNode;
  size?: "sm" | "md" | "lg" | "xl";
  icon?: ReactNode;
}) {
  const id = useId();
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const prev = document.activeElement as HTMLElement | null;
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    document.addEventListener("keydown", onKey);
    document.body.style.overflow = "hidden";
    setTimeout(
      () =>
        ref.current
          ?.querySelector<HTMLElement>("input,select,textarea")
          ?.focus(),
      30,
    );
    return () => {
      document.removeEventListener("keydown", onKey);
      document.body.style.overflow = "";
      prev?.focus?.();
    };
  }, [open, onClose]);
  if (!open) return null;
  return createPortal(
    <div
      // centred on every screen; on phones a small margin all round (clear of the
      // notch and the home bar) so the dialog can use almost the whole screen
      className="fixed inset-0 z-50 flex items-center justify-center px-3 pt-[max(0.75rem,env(safe-area-inset-top))] pb-[max(0.75rem,env(safe-area-inset-bottom))] sm:p-6"
      role="dialog"
      aria-modal="true"
      aria-labelledby={id}
    >
      <div
        className="absolute inset-0 animate-in bg-zinc-950/40 backdrop-blur-[2px] dark:bg-black/60"
      />
      <div
        ref={ref}
        className={cx(
          "relative flex max-h-full w-full animate-pop flex-col overflow-hidden rounded-2xl bg-white shadow-2xl ring-1 ring-zinc-900/5 dark:bg-zinc-900 dark:ring-white/10",
          {
            sm: "sm:max-w-md",
            md: "sm:max-w-lg",
            lg: "sm:max-w-2xl",
            xl: "sm:max-w-4xl",
          }[size],
        )}
      >
        <div className="flex items-start gap-3 border-b border-zinc-100 px-6 pt-5 pb-4 dark:border-white/5">
          {icon}
          <div className="min-w-0 flex-1">
            <h2 id={id} className="text-base font-semibold tracking-tight">
              {title}
            </h2>
            {description && (
              <p className="mt-0.5 text-[13px] text-zinc-500 dark:text-zinc-400">
                {description}
              </p>
            )}
          </div>
          <IconButton label="Close" onClick={onClose} className="-mt-1 -mr-2">
            <X className="size-4.5" />
          </IconButton>
        </div>
        <div className="flex-1 overflow-y-auto px-6 py-5">{children}</div>
        {footer && (
          <div className="flex flex-wrap items-center justify-end gap-2 border-t border-zinc-100 bg-zinc-50/60 px-6 py-3.5 dark:border-white/5 dark:bg-white/[0.02]">
            {footer}
          </div>
        )}
      </div>
    </div>,
    document.body,
  );
}

/* ------------------------------------------------------------------ Confirm */
export function ConfirmDialog({
  open,
  onClose,
  onConfirm,
  title,
  message,
  confirmText = "Confirm",
  danger,
  acknowledge,
  loading,
}: {
  open: boolean;
  onClose: () => void;
  onConfirm: () => void;
  title: string;
  message: ReactNode;
  confirmText?: string;
  danger?: boolean;
  /** a box to tick first, e.g. "I understand that everything on sda is erased" */
  acknowledge?: ReactNode;
  loading?: boolean;
}) {
  const [sure, setSure] = useState(false);
  useEffect(() => setSure(false), [open]);
  const ok = !acknowledge || sure;
  return (
    <Modal
      open={open}
      onClose={onClose}
      size="sm"
      title={title}
      icon={
        danger ? (
          <div className="flex size-10 shrink-0 items-center justify-center rounded-full bg-rose-100 text-rose-600 dark:bg-rose-500/15 dark:text-rose-400">
            <AlertTriangle className="size-5" />
          </div>
        ) : undefined
      }
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            Cancel
          </Button>
          <Button
            variant={danger ? "danger" : "primary"}
            disabled={!ok}
            loading={loading}
            onClick={onConfirm}
          >
            {confirmText}
          </Button>
        </>
      }
    >
      <div className="space-y-4 text-sm text-zinc-600 dark:text-zinc-300">
        <div>{message}</div>
        {acknowledge && <Acknowledge checked={sure} onChange={setSure}>{acknowledge}</Acknowledge>}
      </div>
    </Modal>
  );
}

/** The box to tick before erasing something: "I understand that everything on sda is erased". */
export function Acknowledge({ checked, onChange, children }: { checked: boolean; onChange: (v: boolean) => void; children: ReactNode }) {
  return (
    <label className="flex cursor-pointer items-start gap-2 text-[13px] text-zinc-700 dark:text-zinc-300">
      <input type="checkbox" className="mt-0.5 size-4 shrink-0 accent-rose-600" checked={checked} onChange={(e) => onChange(e.target.checked)} />
      <span>{children}</span>
    </label>
  );
}

/* ------------------------------------------------------------------ Callout */
export function Callout({
  tone = "info",
  title,
  children,
  className,
}: {
  tone?: "info" | "warning" | "danger" | "success";
  title?: ReactNode;
  children?: ReactNode;
  className?: string;
}) {
  const s = {
    info: [
      "bg-sky-50 text-sky-900 ring-sky-200 dark:bg-sky-500/10 dark:text-sky-200 dark:ring-sky-400/20",
      Info,
    ],
    warning: [
      "bg-amber-50 text-amber-900 ring-amber-200 dark:bg-amber-500/10 dark:text-amber-200 dark:ring-amber-400/20",
      AlertTriangle,
    ],
    danger: [
      "bg-rose-50 text-rose-900 ring-rose-200 dark:bg-rose-500/10 dark:text-rose-200 dark:ring-rose-400/20",
      XCircle,
    ],
    success: [
      "bg-emerald-50 text-emerald-900 ring-emerald-200 dark:bg-emerald-500/10 dark:text-emerald-200 dark:ring-emerald-400/20",
      CheckCircle2,
    ],
  } as const;
  const [cls, Icon] = s[tone];
  return (
    <div
      className={cx(
        "flex gap-3 rounded-xl p-3.5 text-[13px] ring-1 ring-inset",
        cls,
        className,
      )}
    >
      <Icon className="mt-0.5 size-4 shrink-0" />
      <div className="min-w-0 space-y-1">
        {title && <div className="font-semibold">{title}</div>}
        {children && <div className="opacity-90">{children}</div>}
      </div>
    </div>
  );
}

/** A list or page that could not be loaded: says why, instead of an empty list or an endless spinner. */
export function LoadError({ error, className }: { error: unknown; className?: string }) {
  return (
    <Callout tone="danger" title="Could not load this" className={className}>
      {error instanceof Error ? error.message : String(error)}
    </Callout>
  );
}

/* ------------------------------------------------------------------ Empty / Spinner */
export function Empty({
  icon,
  title,
  text,
  action,
}: {
  icon: ReactNode;
  title: string;
  text?: ReactNode;
  action?: ReactNode;
}) {
  return (
    <div className="flex flex-col items-center justify-center px-6 py-16 text-center">
      <div className="mb-4 flex size-14 items-center justify-center rounded-2xl bg-gradient-to-br from-brand-50 to-violet-100 text-brand-600 ring-1 ring-brand-100 dark:from-brand-500/10 dark:to-violet-500/10 dark:text-brand-300 dark:ring-white/5">
        {icon}
      </div>
      <h3 className="text-base font-semibold text-balance">{title}</h3>
      {/* one line on anything wider than a phone */}
      {text && (
        <p className="mt-1 text-sm text-balance text-zinc-500 sm:whitespace-nowrap dark:text-zinc-400">
          {text}
        </p>
      )}
      {action && <div className="mt-5">{action}</div>}
    </div>
  );
}

export function Spinner({ className }: { className?: string }) {
  return (
    <Loader2 className={cx("size-5 animate-spin text-zinc-400", className)} />
  );
}

export function PageLoader() {
  return (
    <div className="flex h-64 items-center justify-center">
      <Spinner className="size-6" />
    </div>
  );
}

/* ------------------------------------------------------------------ Page header */
export function PageHeader({
  title,
  description,
  actions,
}: {
  title: string;
  description?: ReactNode;
  actions?: ReactNode;
}) {
  return (
    <div className="mb-5 flex min-h-10 flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
      <div className="flex flex-wrap items-baseline gap-x-3 gap-y-0.5">
        <h1 className="text-2xl font-semibold tracking-tight">{title}</h1>
        {description && (
          <p className="text-sm text-zinc-500 dark:text-zinc-400">
            {description}
          </p>
        )}
      </div>
      {actions && (
        <div className="flex shrink-0 flex-wrap gap-2">{actions}</div>
      )}
    </div>
  );
}

/* ------------------------------------------------------------------ Menu */
export function Menu({
  trigger,
  children,
  align = "right",
  placement = "bottom",
  className,
}: {
  trigger: ReactNode;
  children: ReactNode;
  align?: "left" | "right";
  placement?: "bottom" | "top";
  className?: string;
}) {
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState<{
    top: number;
    left: number;
    maxHeight?: number;
  } | null>(null);
  const ref = useRef<HTMLDivElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);

  // The menu is rendered in a portal with fixed positioning, so scrolling or
  // clipping containers (tables, cards) can never cut it off or grow scrollbars.
  useLayoutEffect(() => {
    if (!open) return setPos(null);
    const place = () => {
      const t = ref.current?.getBoundingClientRect();
      const m = menuRef.current;
      if (!t || !m) return;
      const gap = 6,
        edge = 8,
        vw = window.innerWidth,
        vh = window.innerHeight;
      const w = m.offsetWidth,
        h = m.scrollHeight;
      let left = align === "right" ? t.right - w : t.left;
      left = Math.max(edge, Math.min(left, vw - w - edge));
      const below = vh - t.bottom - gap - edge,
        above = t.top - gap - edge;
      const up =
        placement === "top"
          ? !(h > above && below > above)
          : h > below && above > below;
      const room = up ? above : below;
      const top = up ? t.top - gap - Math.min(h, room) : t.bottom + gap;
      setPos({ top, left, maxHeight: h > room ? room : undefined });
    };
    place();
    const close = (e: Event) =>
      !menuRef.current?.contains(e.target as Node) && setOpen(false);
    window.addEventListener("resize", place);
    window.addEventListener("scroll", close, true);
    return () => {
      window.removeEventListener("resize", place);
      window.removeEventListener("scroll", close, true);
    };
  }, [open, align, placement]);

  useEffect(() => {
    if (!open) return;
    const h = (e: MouseEvent) => {
      const n = e.target as Node;
      if (!ref.current?.contains(n) && !menuRef.current?.contains(n))
        setOpen(false);
    };
    const k = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    document.addEventListener("mousedown", h);
    document.addEventListener("keydown", k);
    return () => {
      document.removeEventListener("mousedown", h);
      document.removeEventListener("keydown", k);
    };
  }, [open]);

  return (
    <div className={cx("relative", className)} ref={ref}>
      <div data-menu-trigger onClick={() => setOpen((o) => !o)}>
        {trigger}
      </div>
      {open &&
        createPortal(
          <div
            ref={menuRef}
            onClick={() => setOpen(false)}
            style={{
              top: pos?.top ?? 0,
              left: pos?.left ?? 0,
              maxHeight: pos?.maxHeight,
              visibility: pos ? "visible" : "hidden",
            }}
            className={cx(
              "fixed z-50 min-w-52 animate-pop rounded-xl bg-white p-1.5 shadow-xl ring-1 ring-zinc-900/10 dark:bg-zinc-800 dark:ring-white/10",
              pos?.maxHeight !== undefined && "overflow-y-auto",
            )}
          >
            {children}
          </div>,
          document.body,
        )}
    </div>
  );
}

export function MenuSeparator() {
  return <div className="my-1 h-px bg-zinc-100 dark:bg-white/5" />;
}

export function MenuItem({
  icon,
  children,
  onClick,
  danger,
  disabled,
  hint,
  wrap,
}: {
  icon?: ReactNode;
  children: ReactNode;
  onClick?: () => void;
  danger?: boolean;
  disabled?: boolean;
  /** muted text on the right, e.g. an estimate */
  hint?: ReactNode;
  /** let long text wrap instead of truncating it */
  wrap?: boolean;
}) {
  return (
    <button
      type="button"
      disabled={disabled}
      onClick={onClick}
      className={cx(
        "flex w-full items-center gap-2.5 rounded-lg px-2.5 py-2 text-left text-[13px] font-medium transition disabled:opacity-40",
        danger
          ? "text-rose-600 hover:bg-rose-50 dark:text-rose-400 dark:hover:bg-rose-500/10"
          : "text-zinc-700 hover:bg-zinc-100 dark:text-zinc-200 dark:hover:bg-white/5",
      )}
    >
      {icon && <span className="[&>svg]:size-4">{icon}</span>}
      <span className={cx("min-w-0 flex-1", !wrap && "truncate")}>{children}</span>
      {hint && <span className="shrink-0 pl-3 text-xs font-normal text-zinc-500">{hint}</span>}
    </button>
  );
}

/* ------------------------------------------------------------------ Toasts */
type Toast = { id: number; tone: "success" | "error" | "info"; text: string };
const ToastCtx = createContext<(tone: Toast["tone"], text: string) => void>(
  () => {},
);
export const useToast = () => useContext(ToastCtx);

export function ToastProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<Toast[]>([]);
  const push = useCallback((tone: Toast["tone"], text: string) => {
    const id = Date.now() + Math.random();
    setToasts((t) => [...t, { id, tone, text }]);
    setTimeout(
      () => setToasts((t) => t.filter((x) => x.id !== id)),
      tone === "error" ? 7000 : 3500,
    );
  }, []);
  return (
    <ToastCtx.Provider value={push}>
      {children}
      {createPortal(
        <div className="pointer-events-none fixed right-4 bottom-4 z-[60] flex w-[min(92vw,380px)] flex-col gap-2">
          {toasts.map((t) => (
            <div
              key={t.id}
              className="pointer-events-auto flex animate-slide items-start gap-3 rounded-xl bg-white p-3.5 text-sm shadow-lg ring-1 ring-zinc-900/10 dark:bg-zinc-800 dark:ring-white/10"
            >
              {t.tone === "success" && (
                <CheckCircle2 className="mt-0.5 size-4.5 shrink-0 text-emerald-500" />
              )}
              {t.tone === "error" && (
                <XCircle className="mt-0.5 size-4.5 shrink-0 text-rose-500" />
              )}
              {t.tone === "info" && (
                <Info className="mt-0.5 size-4.5 shrink-0 text-sky-500" />
              )}
              <span className="min-w-0 flex-1 break-words">{t.text}</span>
              <button
                className="text-zinc-400 hover:text-zinc-600"
                onClick={() => setToasts((x) => x.filter((y) => y.id !== t.id))}
              >
                <X className="size-4" />
              </button>
            </div>
          ))}
        </div>,
        document.body,
      )}
    </ToastCtx.Provider>
  );
}
