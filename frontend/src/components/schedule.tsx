/* Scheduled → Plan and Rules: everything Talon runs by itself, in one place. */
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { AlertTriangle, CheckCircle2, Info } from "lucide-react";
import { api } from "../lib/api";
import { clock, cx, shortDate } from "../lib/format";
import { useAction } from "../lib/hooks";
import { Link } from "../lib/router";
import { Badge, Button, Card, PageLoader, Progress, ToggleRow } from "./ui";
import { RowCard, Section } from "./rows";

export type Kind = "talon_update" | "os_update" | "backup" | "onedrive" | "onedrive_full" | "antivirus" | "script" | "system";
type Ref = { kind: string; id?: string };
export interface PlanItem {
  kind: Kind;
  name: string;
  start: number;
  end: number;
  estimated: boolean;
  restarts: "talon" | "nas" | null;
  installs: boolean;
  heavy: boolean;
  window: number;
  where: string;
  ref: Ref;
  sub: string;
  when: string;
}
export interface Conflict {
  level: "error" | "warning" | "info";
  title: string;
  text: string;
  move: { kind: Kind; name: string; ref: Ref; start: number };
  after: { name: string; end: number };
  fix: { ref: Ref; time: string; label: string } | null;
}
export interface RunningJob {
  kind: Kind;
  name: string;
  started: number | null;
  percent: number | null;
  left: number | null;
  stops: boolean;
  heavy: boolean;
}
export type Rules = { wait: boolean; one_installer: boolean; catch_up: boolean; apart: boolean; email: boolean };
export interface PendingPower {
  action: "reboot" | "poweroff";
  user: string;
  at: number;
}
interface Overview {
  now: number;
  start: number;
  end: number;
  lanes: { kind: Kind; name: string }[];
  items: PlanItem[];
  conflicts: Conflict[];
  running: RunningJob[];
  rules: Rules;
  pending_power: PendingPower | null;
}

/* one colour per kind of job, the same on every view */
const COLOR: Record<string, string> = {
  talon_update: "bg-violet-600",
  os_update: "bg-blue-600",
  backup: "bg-emerald-600",
  onedrive: "bg-sky-500",
  onedrive_full: "bg-sky-700",
  antivirus: "bg-amber-600",
  script: "bg-zinc-600 dark:bg-zinc-500",
  system: "bg-zinc-400 dark:bg-zinc-600",
};
const lane = (k: Kind) => (k === "onedrive_full" ? "onedrive" : k);

export const useOverview = (days: 1 | 7) =>
  useQuery({ queryKey: ["scheduling", days], queryFn: () => api.get<Overview>(`/scheduling?days=${days}`), refetchInterval: 30000 });

/** "41 s", "4 min", "2 h 5 min" */
export function took(seconds: number): string {
  const s = Math.max(0, Math.round(seconds));
  if (s < 60) return `${s} s`;
  if (s < 3600) return `${Math.round(s / 60)} min`;
  const h = Math.floor(s / 3600);
  const m = Math.round((s % 3600) / 60);
  return m ? `${h} h ${m} min` : `${h} h`;
}

/* ---------------------------------------------------------------- what could go wrong */

function ConflictRow({ c }: { c: Conflict }) {
  const qc = useQueryClient();
  const move = useAction((f: NonNullable<Conflict["fix"]>) => api.post("/scheduling/move", { ref: f.ref, time: f.time }), {
    success: (_r, f) => `${f.label.replace(/^Move/, "Moved")}`,
    onSuccess: () => qc.invalidateQueries({ queryKey: ["scheduling"] }),
  });
  const Icon = c.level === "info" ? Info : AlertTriangle;
  return (
    <div className="flex flex-col gap-2 py-3 sm:flex-row sm:items-start sm:gap-3">
      <Icon
        className={cx(
          "mt-0.5 hidden size-4 shrink-0 sm:block",
          c.level === "error" ? "text-rose-600" : c.level === "warning" ? "text-amber-600" : "text-sky-600",
        )}
      />
      <div className="min-w-0 flex-1">
        <div className="text-sm font-medium">{c.title}</div>
        <div className="mt-0.5 text-[13px] text-zinc-500 dark:text-zinc-400">{c.text}</div>
      </div>
      {c.fix && (
        <Button size="sm" variant={c.level === "info" ? "secondary" : "primary"} loading={move.isPending} onClick={() => move.mutate(c.fix!)}>
          {c.fix.label}
        </Button>
      )}
    </div>
  );
}

/* ---------------------------------------------------------------- running now */

export function RunningList({ jobs }: { jobs: RunningJob[] }) {
  return (
    <div className="divide-y divide-zinc-100 dark:divide-white/5">
      {jobs.map((j, i) => (
        <div key={i} className="flex items-center gap-3 py-2">
          <span className={cx("size-2.5 shrink-0 rounded-full", COLOR[j.kind])} />
          <div className="min-w-0 flex-1">
            <div className="truncate text-sm font-medium">{j.name}</div>
            <div className="text-xs text-zinc-500">
              {j.started ? `Running for ${took(Date.now() / 1000 - j.started)}` : "Running"}
              {j.left != null && j.left > 0 ? ` · about ${took(j.left)} left` : ""}
              {!j.stops && " · carries on after a restart"}
            </div>
          </div>
          {j.percent != null && (
            <div className="w-24">
              <Progress value={j.percent} />
            </div>
          )}
        </div>
      ))}
    </div>
  );
}

/* ---------------------------------------------------------------- the plan: what Talon will do */

const key = (ref: Ref, start: number) => `${JSON.stringify(ref)}@${start}`;
const DAY = 86400;

/** The days of the week picker: "Today" is the next 24 hours (tonight included), then each day. */
function dayRanges(d: Overview): { label: string; sub: string; day: number; from: number; to: number }[] {
  const out = [{ label: "Today", sub: shortDate(d.now), day: new Date(d.now * 1000).getDate(), from: d.now, to: d.now + DAY }];
  for (let n = 1; n < 7; n++) {
    const s = new Date(d.start * 1000);
    s.setDate(s.getDate() + n);
    const from = s.getTime() / 1000;
    out.push({ label: s.toLocaleDateString(undefined, { weekday: "short" }), sub: shortDate(from), day: s.getDate(), from, to: from + DAY });
  }
  return out;
}

/** One day's jobs: those that run a few times (in time order) and those that repeat all day. */
function split(items: PlanItem[], from: number, to: number) {
  const inDay = items.filter((i) => i.start >= from && i.start < to);
  const count = new Map<string, number>();
  for (const i of inDay) count.set(JSON.stringify(i.ref) + i.name, (count.get(JSON.stringify(i.ref) + i.name) ?? 0) + 1);
  const often = (i: PlanItem) => (count.get(JSON.stringify(i.ref) + i.name) ?? 0) > 2;
  const steps = inDay.filter((i) => !often(i)).sort((x, y) => x.start - y.start);
  const repeat = new Map<string, PlanItem>();
  for (const i of inDay) if (often(i) && !repeat.has(JSON.stringify(i.ref) + i.name)) repeat.set(JSON.stringify(i.ref) + i.name, i);
  return { steps, repeat: [...repeat.values()] };
}

function Step({ i, conflicts, last }: { i: PlanItem; conflicts: Conflict[]; last: boolean }) {
  const length = i.estimated ? `about ${took(i.end - i.start)}` : `took ${took(i.end - i.start)} last time`;
  return (
    <div className="flex gap-3">
      <div className="w-12 shrink-0 pt-px text-right text-sm font-semibold tabular-nums">{clock(i.start)}</div>
      <div className="relative flex w-3.5 shrink-0 justify-center">
        {!last && <span className="absolute top-2 -bottom-2 w-0.5 bg-zinc-200 dark:bg-white/10" />}
        <span className={cx("relative mt-1 size-3.5 rounded-full ring-4 ring-white dark:ring-zinc-900", COLOR[i.kind])} />
      </div>
      <div className="min-w-0 flex-1 pb-5">
        <div className="flex flex-wrap items-center gap-x-2 gap-y-1">
          <Link to={i.where} className="text-sm font-semibold [overflow-wrap:anywhere] hover:underline">
            {i.name}
          </Link>
          {i.restarts && <Badge tone="red">{i.restarts === "nas" ? "may restart the NAS" : "restarts Talon"}</Badge>}
        </div>
        <div className="text-[13px] text-zinc-500 dark:text-zinc-400">
          {[length, i.sub].filter(Boolean).join(" · ")}
        </div>
        {conflicts.map((c, n) =>
          c.level === "info" ? (
            <div key={n} className="mt-1 flex items-start gap-1.5 text-[13px] text-zinc-500 dark:text-zinc-400">
              <Info className="mt-0.5 size-3.5 shrink-0 text-sky-600" />
              {c.text}
            </div>
          ) : (
            <div
              key={n}
              className={cx(
                "mt-2 rounded-lg px-3 py-2",
                c.level === "error" ? "bg-rose-50 dark:bg-rose-500/10" : "bg-amber-50 dark:bg-amber-500/10",
              )}
            >
              <ConflictRow c={c} />
            </div>
          ),
        )}
      </div>
    </div>
  );
}

export function PlanTab() {
  const q = useOverview(7);
  const [day, setDay] = useState(0);
  if (!q.data) return <PageLoader />;
  const d = q.data;
  const days = dayRanges(d);
  const pick = days[day];
  const { steps, repeat } = split(d.items, pick.from, pick.to);
  const byItem = new Map<string, Conflict[]>();
  for (const c of d.conflicts) {
    const k = key(c.move.ref, c.move.start);
    byItem.set(k, [...(byItem.get(k) ?? []), c]);
  }
  const bad = d.conflicts.filter((c) => c.level !== "info").length;
  const kinds = d.lanes.filter((l) => d.items.some((i) => lane(i.kind) === l.kind));
  return (
    <>
      {d.running.length > 0 && (
        <Card className="mb-5 px-5 py-4">
          <h3 className="mb-1 text-[15px] font-semibold">Running now</h3>
          <RunningList jobs={d.running} />
        </Card>
      )}
      <div className="grid items-start gap-5 lg:grid-cols-[1.4fr_1fr]">
        <Card className="px-5 py-4">
          <h3 className="text-[15px] font-semibold">{day === 0 ? "In the next 24 hours, Talon will run" : `On ${pick.label} ${pick.sub}, Talon will run`}</h3>
          <div className={cx("mt-0.5 mb-4 flex items-center gap-1.5 text-[13px]", bad ? "text-amber-700 dark:text-amber-400" : "text-zinc-500")}>
            {bad ? <AlertTriangle className="size-3.5" /> : <CheckCircle2 className="size-3.5 text-emerald-600" />}
            {bad
              ? `${bad} thing${bad === 1 ? "" : "s"} could go wrong in the next 24 hours: see below`
              : "Nothing should go wrong in the next 24 hours"}
          </div>
          {steps.map((i, n) => (
            <Step key={key(i.ref, i.start) + i.name} i={i} conflicts={day === 0 || i.start < d.now + DAY ? (byItem.get(key(i.ref, i.start)) ?? []) : []} last={n === steps.length - 1} />
          ))}
          {steps.length === 0 && <div className="py-4 text-sm text-zinc-500">Nothing runs at a set time on this day.</div>}
          {repeat.length > 0 && (
            <div className="mt-1 ml-[5.375rem] text-[13px] text-zinc-500 dark:text-zinc-400">
              All day:{" "}
              {repeat.map((i, n) => (
                <span key={n}>
                  {n > 0 && " · "}
                  <Link to={i.where} className="hover:underline">
                    {i.name.replace(/^Script /, "")}
                  </Link>{" "}
                  {i.when.toLowerCase()}
                </span>
              ))}
            </div>
          )}
        </Card>
        <Card className="order-first px-5 py-4 lg:order-none">
          <h3 className="text-[15px] font-semibold">This week</h3>
          <div className="text-[13px] text-zinc-500">Pick a day to see what runs then.</div>
          <div className="mt-3 grid grid-cols-7 gap-1.5">
            {days.map((x, n) => {
              const dots = [...new Set(split(d.items, x.from, x.to).steps.map((i) => lane(i.kind)))];
              return (
                <button
                  key={n}
                  type="button"
                  onClick={() => setDay(n)}
                  className={cx(
                    "min-w-0 rounded-lg px-0.5 py-2 text-center text-xs",
                    n === day ? "bg-brand-50 ring-2 ring-brand-500 dark:bg-brand-500/15" : "bg-zinc-100 hover:bg-zinc-200 dark:bg-white/5 dark:hover:bg-white/10",
                  )}
                >
                  <div className="overflow-hidden text-[11.5px] font-semibold text-ellipsis whitespace-nowrap sm:text-[13px]">{x.label}</div>
                  <div className="text-zinc-500">{x.day}</div>
                  <div className="mt-1.5 flex min-h-2 flex-wrap justify-center gap-0.5">
                    {dots.map((k) => (
                      <span key={k} className={cx("size-2 rounded-full", COLOR[k])} />
                    ))}
                  </div>
                </button>
              );
            })}
          </div>
          <div className="mt-4 flex flex-wrap gap-x-4 gap-y-1 text-xs text-zinc-500">
            {kinds.map((k) => (
              <span key={k.kind} className="flex items-center gap-1.5">
                <i className={cx("inline-block size-2 rounded-full", COLOR[k.kind])} />
                {k.name}
              </span>
            ))}
          </div>
        </Card>
      </div>
    </>
  );
}

/* ---------------------------------------------------------------- the rules */

const RULES: { key: keyof Rules; title: string; text: string }[] = [
  {
    key: "wait",
    title: "Restarts and updates wait for running jobs",
    text: "Talon and system updates start only when no backup, virus scan or script is running, so a restart never stops one. They wait up to 3 hours, then try the next night. OneDrive carries on by itself after a restart.",
  },
  {
    key: "one_installer",
    title: "One installer at a time",
    text: "A Talon update and system updates never install at the same time: the second one waits for the first.",
  },
  {
    key: "catch_up",
    title: "Catch up after the NAS was off",
    text: "A daily backup or virus scan that was missed because the NAS was off or restarting runs when it is back, up to 12 hours later.",
  },
  {
    key: "apart",
    title: "Keep heavy jobs apart",
    text: "Backups, full OneDrive checks and virus scans wait for each other instead of reading the disks at the same time. Each one is faster, but later ones start later.",
  },
  {
    key: "email",
    title: "Email about problems",
    text: "In the evening, an email when something in the night's plan could go wrong, with a suggested time to move it to. Sent to the address under Notifications.",
  },
];

export function RulesTab() {
  const q = useOverview(1);
  const qc = useQueryClient();
  const save = useAction((r: Partial<Rules>) => api.put<Rules>("/scheduling/rules", r), {
    success: "Saved",
    onSuccess: () => qc.invalidateQueries({ queryKey: ["scheduling"] }),
  });
  if (!q.data) return <PageLoader />;
  const r = q.data.rules;
  return (
    <RowCard>
      <Section title="When jobs meet" />
      <div className="divide-y divide-zinc-100 px-5 dark:divide-white/5">
        {RULES.map((x) => (
          <ToggleRow key={x.key} title={x.title} description={x.text} checked={r[x.key]} disabled={save.isPending} onChange={(v) => save.mutate({ [x.key]: v })} />
        ))}
      </div>
    </RowCard>
  );
}
