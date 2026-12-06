/* Scheduled → Tonight, Week, All jobs and Rules: everything Talon runs by itself, in one place. */
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { AlertTriangle, ArrowRight, CheckCircle2, Info } from "lucide-react";
import { api } from "../lib/api";
import { clock, cx, shortDate } from "../lib/format";
import { useAction } from "../lib/hooks";
import { Link, navigate } from "../lib/router";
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

function itemTip(i: PlanItem): string {
  return [
    i.name,
    `${clock(i.start)}–${clock(i.end)} · ${i.estimated ? "expected about" : "took"} ${took(i.end - i.start)}${i.estimated ? "" : " last time"}`,
    i.restarts === "nas" ? "Restarts the NAS" : i.restarts === "talon" ? "Restarts Talon" : "",
    i.sub,
  ]
    .filter(Boolean)
    .join("\n");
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

function Conflicts({ list }: { list: Conflict[] }) {
  const [showInfo, setShowInfo] = useState(false);
  const bad = list.filter((c) => c.level !== "info");
  const info = list.filter((c) => c.level === "info");
  const error = bad.some((c) => c.level === "error");
  return (
    <Card
      className={cx(
        "mb-5 px-5 py-4",
        bad.length ? (error ? "ring-rose-200 dark:ring-rose-500/30" : "ring-amber-200 dark:ring-amber-500/30") : "",
      )}
    >
      <div className="flex items-center gap-2">
        {bad.length ? (
          <AlertTriangle className={cx("size-5", error ? "text-rose-600" : "text-amber-600")} />
        ) : (
          <CheckCircle2 className="size-5 text-emerald-600" />
        )}
        <h3 className="text-[15px] font-semibold">
          {bad.length
            ? `${bad.length} thing${bad.length === 1 ? "" : "s"} could go wrong in the next 24 hours`
            : "Nothing should go wrong in the next 24 hours"}
        </h3>
      </div>
      {bad.length > 0 && <div className="mt-1 divide-y divide-zinc-100 dark:divide-white/5">{bad.map((c, i) => <ConflictRow key={i} c={c} />)}</div>}
      {info.length > 0 && (
        <div className="mt-2">
          <button type="button" onClick={() => setShowInfo(!showInfo)} className="text-[13px] font-medium text-brand-600 hover:underline dark:text-brand-400">
            {showInfo ? "Hide" : "Show"} {info.length} job{info.length === 1 ? "" : "s"} that will wait for another (the rules handle {info.length === 1 ? "it" : "them"})
          </button>
          {showInfo && <div className="divide-y divide-zinc-100 dark:divide-white/5">{info.map((c, i) => <ConflictRow key={i} c={c} />)}</div>}
        </div>
      )}
    </Card>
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

/* ---------------------------------------------------------------- the timeline */

function hourTicks(start: number, end: number, every: number): number[] {
  const d = new Date(start * 1000);
  d.setMinutes(0, 0, 0);
  const out: number[] = [];
  for (let t = d.getTime() / 1000 + 3600; t < end; t += 3600) if (new Date(t * 1000).getHours() % every === 0) out.push(t);
  return out;
}

function Bar({ i, start, span, problem, week }: { i: PlanItem; start: number; span: number; problem?: "error" | "warning"; week?: boolean }) {
  const left = ((i.start - start) / span) * 100;
  const width = ((i.end - i.start) / span) * 100;
  const win = i.window && !week ? ((i.window * 3600) / span) * 100 : 0;
  return (
    <>
      {win > 0 && (
        <div
          className="absolute top-2 h-6 rounded-md bg-violet-100/70 dark:bg-violet-500/10"
          style={{ left: `${left}%`, width: `${Math.min(win, 100 - left)}%` }}
          title={`May start until ${clock(i.start + i.window * 3600)} while it waits for running jobs`}
        />
      )}
      <button
        type="button"
        onClick={() => navigate(i.where)}
        title={itemTip(i)}
        className={cx(
          "absolute top-2 flex h-6 min-w-1.5 items-center overflow-hidden rounded-md px-1.5 text-[11px] whitespace-nowrap text-white",
          COLOR[i.kind],
          i.estimated && "bg-[repeating-linear-gradient(45deg,rgba(255,255,255,.25)_0_4px,transparent_4px_8px)] opacity-70",
          problem === "error" && "outline-2 outline-offset-1 outline-rose-600",
          problem === "warning" && "outline-2 outline-offset-1 outline-amber-500",
        )}
        style={{ left: `${left}%`, width: `${Math.max(Math.min(width, 100 - left), 0.4)}%` }}
      >
        {width > 6 ? i.name.replace(/^(Backup|Script|OneDrive:) /, "").replace(/[“”]/g, "") : ""}
      </button>
      {i.restarts && !week && (
        <span
          className="absolute top-1 h-8 w-0.5 rounded bg-rose-600"
          style={{ left: `${Math.min(left + width, 99.7)}%` }}
          title={i.restarts === "nas" ? "Restarts the NAS when a restart is needed" : "Restarts Talon"}
        />
      )}
    </>
  );
}

function Timeline({ d }: { d: Overview }) {
  const span = d.end - d.start;
  const problems = new Map<string, "error" | "warning">();
  for (const c of d.conflicts)
    if (c.level !== "info") {
      const k = `${JSON.stringify(c.move.ref)}@${c.move.start}`;
      if (problems.get(k) !== "error") problems.set(k, c.level as "error" | "warning");
    }
  const lanes = d.lanes.filter((l) => d.items.some((i) => lane(i.kind) === l.kind));
  const ticks = hourTicks(d.start, d.end, 3);
  return (
    <Card className="mb-5 overflow-x-auto px-5 py-4">
      <div className="min-w-[640px]">
        <div className="relative ml-36 h-5 text-[11px] text-zinc-400">
          {ticks.map((t) => (
            <span key={t} className="absolute -translate-x-1/2" style={{ left: `${((t - d.start) / span) * 100}%` }}>
              {clock(t)}
            </span>
          ))}
        </div>
        {lanes.map((l) => {
          const items = d.items.filter((i) => lane(i.kind) === l.kind);
          const names = [...new Set(items.map((i) => i.name))];
          return (
            <div key={l.kind} className="flex h-10 items-center border-t border-zinc-100 dark:border-white/5">
              <div className="w-36 shrink-0 pr-2">
                <div className="truncate text-[13px] font-medium">{l.name}</div>
                <div className="truncate text-[11px] text-zinc-400">{names.length === 1 ? items[0].when || items[0].sub : `${names.length} jobs`}</div>
              </div>
              <div className="relative h-full flex-1 overflow-hidden">
                {ticks.map((t) => (
                  <span key={t} className="absolute inset-y-0 w-px bg-zinc-100 dark:bg-white/5" style={{ left: `${((t - d.start) / span) * 100}%` }} />
                ))}
                {items.map((i, n) => (
                  <Bar key={n} i={i} start={d.start} span={span} problem={problems.get(`${JSON.stringify(i.ref)}@${i.start}`)} />
                ))}
              </div>
            </div>
          );
        })}
        {lanes.length === 0 && <div className="py-6 text-center text-sm text-zinc-500">Nothing is scheduled in the next 24 hours.</div>}
        <div className="mt-3 flex flex-wrap gap-x-5 gap-y-1 text-xs text-zinc-500">
          <span className="flex items-center gap-1.5">
            <i className="inline-block h-2.5 w-4 rounded-sm bg-emerald-600" />
            took this long last time
          </span>
          <span className="flex items-center gap-1.5">
            <i className="inline-block h-2.5 w-4 rounded-sm bg-emerald-600 opacity-60" />
            expected (not seen yet)
          </span>
          <span className="flex items-center gap-1.5">
            <i className="inline-block h-3 w-0.5 rounded bg-rose-600" />
            restarts Talon or the NAS
          </span>
          <span className="flex items-center gap-1.5">
            <i className="inline-block h-2.5 w-4 rounded-sm bg-violet-100 dark:bg-violet-500/20" />
            may start later while it waits
          </span>
          <span className="flex items-center gap-1.5">
            <i className="inline-block h-2.5 w-4 rounded-sm outline-2 outline-rose-600" />
            could go wrong
          </span>
        </div>
      </div>
    </Card>
  );
}

export function TonightTab() {
  const q = useOverview(1);
  if (!q.data) return <PageLoader />;
  const d = q.data;
  return (
    <>
      <Conflicts list={d.conflicts} />
      {d.running.length > 0 && (
        <Card className="mb-5 px-5 py-4">
          <h3 className="mb-1 text-[15px] font-semibold">Running now</h3>
          <RunningList jobs={d.running} />
        </Card>
      )}
      <Timeline d={d} />
    </>
  );
}

/* ---------------------------------------------------------------- the week */

export function WeekTab() {
  const q = useOverview(7);
  if (!q.data) return <PageLoader />;
  const d = q.data;
  const days = Array.from({ length: 7 }, (_, n) => {
    const s = new Date(d.start * 1000);
    s.setDate(s.getDate() + n);
    return s.getTime() / 1000;
  });
  const kinds = d.lanes.filter((l) => d.items.some((i) => lane(i.kind) === l.kind));
  return (
    <Card className="overflow-x-auto px-5 py-4">
      <div className="min-w-[640px]">
        <div className="relative ml-28 h-5 text-[11px] text-zinc-400">
          {[0, 3, 6, 9, 12, 15, 18, 21].map((h) => (
            <span key={h} className="absolute -translate-x-1/2" style={{ left: `${(h / 24) * 100}%` }}>
              {clock(days[0] + h * 3600)}
            </span>
          ))}
        </div>
        {days.map((s, n) => {
          const e = n < 6 ? days[n + 1] : d.end;
          const items = d.items.filter((i) => i.start >= s && i.start < e);
          const span = e - s;
          return (
            <div key={s} className="flex h-10 items-center border-t border-zinc-100 dark:border-white/5">
              <div className="w-28 shrink-0 text-[13px] font-medium">
                {new Date(s * 1000).toLocaleDateString(undefined, { weekday: "short" })} <span className="font-normal text-zinc-400">{shortDate(s)}</span>
              </div>
              <div className="relative h-full flex-1 overflow-hidden">
                {[3, 6, 9, 12, 15, 18, 21].map((h) => (
                  <span key={h} className="absolute inset-y-0 w-px bg-zinc-100 dark:bg-white/5" style={{ left: `${(h / 24) * 100}%` }} />
                ))}
                {n === 0 && d.now > s && d.now < e && (
                  <span className="absolute inset-y-0 z-10 w-0.5 bg-brand-500" style={{ left: `${((d.now - s) / span) * 100}%` }} title="Now" />
                )}
                {items.map((i, k) => (
                  <Bar key={k} i={i} start={s} span={span} week />
                ))}
              </div>
            </div>
          );
        })}
        <div className="mt-3 flex flex-wrap gap-x-5 gap-y-1 text-xs text-zinc-500">
          {kinds.map((k) => (
            <span key={k.kind} className="flex items-center gap-1.5">
              <i className={cx("inline-block h-2.5 w-4 rounded-sm", COLOR[k.kind])} />
              {k.name}
            </span>
          ))}
        </div>
      </div>
    </Card>
  );
}

/* ---------------------------------------------------------------- every job, one line each */

export function AllJobsTab() {
  const q = useOverview(7);
  if (!q.data) return <PageLoader />;
  const seen = new Map<string, PlanItem>();
  // the next run of each job: runs that already started today are not "next"
  for (const i of q.data.items) {
    if (i.start < q.data.now) continue;
    const k = `${JSON.stringify(i.ref)}|${i.name}`;
    if (!seen.has(k) || i.start < seen.get(k)!.start) seen.set(k, i);
  }
  const jobs = [...seen.values()];
  const order = q.data.lanes.map((l) => l.kind as string);
  jobs.sort((a, b) => order.indexOf(lane(a.kind)) - order.indexOf(lane(b.kind)) || a.start - b.start);
  return (
    <Card className="overflow-hidden">
      <div className="overflow-x-auto">
        <table className="w-full text-sm">
          <thead>
            <tr className="border-b border-zinc-100 text-left text-xs font-medium text-zinc-500 dark:border-white/5">
              <th className="px-5 py-3">Job</th>
              <th className="hidden px-3 py-3 md:table-cell">Schedule</th>
              <th className="px-3 py-3">Next run</th>
              <th className="hidden px-3 py-3 sm:table-cell">Takes</th>
              <th className="px-3 py-3" />
            </tr>
          </thead>
          <tbody className="divide-y divide-zinc-100 dark:divide-white/5">
            {jobs.map((i) => (
              <tr key={`${JSON.stringify(i.ref)}|${i.name}`}>
                <td className="px-5 py-3">
                  <div className="flex items-center gap-2">
                    <span className={cx("size-2.5 shrink-0 rounded-full", COLOR[i.kind])} />
                    <span className="font-medium [overflow-wrap:anywhere]">{i.name}</span>
                    {i.restarts && <Badge tone="red">{i.restarts === "nas" ? "Restarts the NAS" : "Restarts Talon"}</Badge>}
                  </div>
                  {i.sub && <div className="mt-0.5 ml-4.5 text-xs text-zinc-500">{i.sub}</div>}
                  <div className="mt-0.5 ml-4.5 text-xs text-zinc-500 md:hidden">{i.when}</div>
                </td>
                <td className="hidden px-3 whitespace-nowrap text-zinc-600 md:table-cell dark:text-zinc-400">{i.when}</td>
                <td className="px-3 whitespace-nowrap text-zinc-600 dark:text-zinc-400">
                  {shortDate(i.start)} {clock(i.start)}
                </td>
                <td className="hidden px-3 whitespace-nowrap text-zinc-600 sm:table-cell dark:text-zinc-400">
                  {i.estimated ? `about ${took(i.end - i.start)}` : took(i.end - i.start)}
                </td>
                <td className="px-3 text-right">
                  <Link to={i.where} className="inline-flex items-center gap-1 text-[13px] font-medium whitespace-nowrap text-brand-600 hover:underline dark:text-brand-400">
                    Change <ArrowRight className="size-3.5" />
                  </Link>
                </td>
              </tr>
            ))}
            {jobs.length === 0 && (
              <tr>
                <td colSpan={5} className="px-5 py-8 text-center text-zinc-500">
                  Nothing is scheduled in the next 7 days.
                </td>
              </tr>
            )}
          </tbody>
        </table>
      </div>
    </Card>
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
