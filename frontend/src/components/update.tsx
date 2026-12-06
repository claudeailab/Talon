import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useRef, useState } from "react";
import { ChevronDown, Sparkles } from "lucide-react";
import { api, setUpdating } from "../lib/api";
import { cx } from "../lib/format";
import { useFollow } from "../lib/hooks";
import type { UpdateStatus } from "../lib/types";
import { Button } from "./ui";
import { clock, Halo } from "./halo";

const STEPS: { id: string; label: string; doing: string }[] = [
  { id: "download", label: "Download", doing: "Downloading the update" },
  { id: "backup", label: "Back up", doing: "Backing up the current version" },
  { id: "install", label: "Install", doing: "Installing the update" },
  { id: "restart", label: "Restart", doing: "Restarting Talon" },
];

/**
 * How far the update is, from how long each step took on this NAS the last times
 * (status.expect): the ring follows the clock and a step that takes longer than usual
 * holds at its end instead of running ahead. Without that (the first update) there is no
 * number: the ring turns and the steps are counted.
 */
function timeLeft(st: UpdateStatus, idx: number, now: number, finished: boolean, seenAt: number) {
  const ex = st.expect;
  if (!ex) return null;
  const ids = STEPS.map((s) => s.id as keyof typeof ex);
  const total = ids.reduce((n, k) => n + (ex[k] || 0), 0);
  if (total <= 0) return null;
  if (finished) return { pct: 100, left: 0, late: false, within: 1 };
  // the NAS's own time, or (while it restarts and cannot say) when this page saw the step begin
  const begun = st.times?.[ids[idx]] ?? seenAt;
  const spent = Math.max(0, now - begun);
  const cur = ex[ids[idx]] || 0;
  const before = ids.slice(0, idx).reduce((n, k) => n + (ex[k] || 0), 0);
  const late = spent > cur;
  const doneSecs = before + Math.min(spent, cur * 0.97);
  return { pct: Math.min(99, (doneSecs / total) * 100), left: Math.max(0, total - before - spent), late, within: cur > 0 ? Math.min(0.95, spent / cur) : 0.95 };
}

/** "About 15 s left", "About 2 min left" */
function leftText(s: number) {
  if (s < 5) return "Almost done";
  if (s < 60) return `About ${Math.ceil(s / 5) * 5} s left`;
  return `About ${Math.round(s / 60)} min left`;
}

/** Re-renders every half second while active. */
function useNow(active: boolean) {
  const [now, setNow] = useState(() => Date.now() / 1000);
  useEffect(() => {
    if (!active) return;
    const t = setInterval(() => setNow(Date.now() / 1000), 500);
    return () => clearInterval(t);
  }, [active]);
  return now;
}

/**
 * The halo shown while an update runs: the Talon logo in a ring that fills up, one
 * sentence about what is happening and the four steps as dashes. It keeps working while
 * the server restarts (requests fail for a few seconds), survives page reloads (the server
 * reports the running update), and reloads the page into the new version when done.
 */
export function UpdateOverlay() {
  const qc = useQueryClient();
  const [watching, setWatching] = useState(false);
  const [offline, setOffline] = useState(false);
  const [showLog, setShowLog] = useState(false);
  const last = useRef<UpdateStatus | null>(null);

  const status = useQuery({
    queryKey: ["update-status"],
    queryFn: () => api.get<UpdateStatus>("/update/status"),
    refetchInterval: watching ? 1500 : 20000,
    // keep asking while the tab is in the background, so it finishes without being looked at
    refetchIntervalInBackground: true,
    retry: false,
  });
  const health = useQuery({
    queryKey: ["health"],
    queryFn: () => api.get<{ version: string; updating: boolean }>("/health"),
    enabled: watching,
    refetchInterval: 1500,
    // keep asking while the tab is in the background, so it finishes without being looked at
    refetchIntervalInBackground: true,
    retry: false,
  });

  if (status.data) last.current = status.data;
  const st = last.current;

  useEffect(() => {
    if (st?.state === "running") setWatching(true);
  }, [st?.state]);
  useEffect(() => {
    setOffline(watching && (status.isError || health.isError));
  }, [watching, status.isError, health.isError, status.dataUpdatedAt, health.dataUpdatedAt]);

  // the page does not reload by itself for the new version while this screen shows (api.ts)
  useEffect(() => setUpdating(watching), [watching]);

  // finished as soon as the NAS answers with the new version (the updater's own last check),
  // also when the update's status cannot be read just then: reload into the new UI
  const done = watching && !!st?.target && st.state !== "failed" && health.data?.version === st.target;
  useEffect(() => {
    if (!done) return;
    const t = setTimeout(() => location.reload(), 3000);
    return () => clearTimeout(t);
  }, [done]);

  const failed = st?.state === "failed";
  // the update failed and the previous version is being put back: not one of the four steps
  const rolling = !failed && st?.step === "rollback";
  const idx = !st || rolling ? 0 : offline || st.step === "restart" || st.step === "done" ? 3 : Math.max(0, STEPS.findIndex((s) => s.id === st.step));
  const now = useNow(watching && !done && !failed);
  const seen = useRef<Record<number, number>>({});
  if (seen.current[idx] == null) seen.current[idx] = now;

  if (!watching || !st) return null;
  const elapsed = st.started ? Math.max(0, now - st.started) : null;
  const est = rolling ? null : timeLeft(st, idx, now, done, seen.current[idx]);
  const pct = failed ? 100 : est ? est.pct : done ? 100 : null;
  return (
    <Halo
      tone={failed ? "failed" : done ? "done" : "run"}
      pct={pct}
      label={failed ? "ROLLED BACK" : rolling ? "RESTORING" : done ? "DONE" : est ? (est.late ? "TAKING A LITTLE LONGER" : leftText(est.left).toUpperCase()) : `STEP ${idx + 1} OF ${STEPS.length}`}
      title={failed ? "The update didn't finish" : rolling ? "Restoring the previous version" : done ? `Talon ${st.target} is installed` : STEPS[idx].doing}
      subtitle={
        failed ? (
          <>{st.from ? `Talon ${st.from} was restored.` : "The previous version was restored."} Your data and shared folders were not affected.</>
        ) : done ? (
          <>Reloading the page…</>
        ) : (
          <>
            Talon {st.from ? `${st.from} → ` : ""}
            <b className="font-semibold text-white">{st.target}</b>
            {elapsed != null && <span className="tabular-nums"> · {clock(elapsed)}</span>}
            {idx === 3 && offline && <> · waiting for the service</>}
          </>
        )
      }
      steps={failed || rolling ? undefined : STEPS.map((s) => s.label)}
      step={idx}
      within={done ? 1 : est ? est.within : 0}
    >
      {!failed && !done && est && (
        <div className="relative mt-4 max-w-xs text-xs text-indigo-200/60">Based on how long the last updates took on this NAS.</div>
      )}
      {failed && st.error && (
        <div className="relative mt-6 w-full max-w-md rounded-2xl bg-rose-500/10 px-4 py-3 text-left text-[13px] text-rose-200 ring-1 ring-rose-400/25">{st.error}</div>
      )}
      {done && (
        <div className="relative mt-7">
          <Button variant="primary" onClick={() => location.reload()}>
            Reload now
          </Button>
        </div>
      )}
      {failed && (
        <div className="relative mt-6">
          <Button
            variant="primary"
            onClick={() => {
              setWatching(false);
              qc.invalidateQueries();
            }}
          >
            Close
          </Button>
        </div>
      )}
      {(st.log?.length ?? 0) > 0 && (
        <div className="relative mt-6 w-full max-w-xl">
          <button onClick={() => setShowLog((v) => !v)} className="inline-flex items-center gap-1 text-xs font-medium text-indigo-300/80 hover:text-white">
            <ChevronDown className={cx("size-3.5 transition", showLog && "rotate-180")} /> Details
          </button>
          {showLog && <UpdateLog text={st.log!.slice(-80).join("\n")} />}
        </div>
      )}
    </Halo>
  );
}

/** The update's log, scrolled to the newest line. */
function UpdateLog({ text }: { text: string }) {
  const follow = useFollow<HTMLPreElement>(text);
  return (
            <pre {...follow} className="mt-2 max-h-48 overflow-auto rounded-xl bg-black/40 p-3 text-left font-mono text-[11px] leading-relaxed whitespace-pre-wrap text-zinc-300 ring-1 ring-white/10 [overflow-wrap:anywhere]">
              {text}
            </pre>
  );
}

/** Shown instead of the login page when the server is temporarily unreachable. */
export function Reconnecting({ onBack }: { onBack: () => void }) {
  useEffect(() => {
    const t = setInterval(onBack, 2000);
    return () => clearInterval(t);
  }, [onBack]);
  return <Halo tone="run" pct={null} title="Reconnecting to Talon" subtitle="The NAS is restarting or temporarily unreachable. This page reconnects by itself." />;
}

export function UpdatePill({ onClick, version }: { onClick: () => void; version: string }) {
  return (
    <button
      onClick={onClick}
      className="flex w-full items-center justify-center gap-1.5 rounded-full bg-gradient-to-r from-brand-600 to-violet-600 px-3 py-1.5 text-xs font-medium text-white shadow-sm shadow-brand-600/30 transition hover:brightness-110"
    >
      <Sparkles className="size-3.5" /> Update {version} available
    </button>
  );
}
