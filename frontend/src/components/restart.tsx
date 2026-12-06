import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useRef, useState } from "react";
import { AlertTriangle } from "lucide-react";
import { api } from "../lib/api";
import { useAction } from "../lib/hooks";
import { clock, Halo, useEasedProgress } from "./halo";
import { RunningList, type PendingPower, type RunningJob } from "./schedule";
import { Button, LoadError, Modal, Segmented } from "./ui";

const EVENT = "talon-restart";
type Health = { version: string; started: number };

async function health(): Promise<Health | null> {
  try {
    const r = await fetch("/api/health", { cache: "no-store" });
    return r.ok ? ((await r.json()) as Health) : null;
  } catch {
    return null;
  }
}

/** Restart the NAS and show the restart screen until Talon is back. With "idle" it waits
 * for the backups, scans, scripts and updates running now (returns true while it waits). */
export async function restartNas(when: "now" | "idle" = "now"): Promise<boolean> {
  const before = await health();
  const r = await api.post<{ waiting?: boolean }>("/system/power", { action: "reboot", when });
  if (r?.waiting) {
    sessionStorage.setItem("talon-restart-before", String(before?.started ?? 0));
    return true;
  }
  window.dispatchEvent(new CustomEvent(EVENT, { detail: before?.started ?? 0 }));
  return false;
}

type Running = { running: RunningJob[]; blocking: RunningJob[]; pending_power: PendingPower | null };
const useRunning = (enabled: boolean, every: number) =>
  useQuery({ queryKey: ["power-running"], queryFn: () => api.get<Running>("/scheduling/running"), enabled, refetchInterval: every });

/**
 * "Restart the NAS?" / "Shut down the NAS?": lists the jobs a restart would stop, and waits
 * for them by default.
 */
export function PowerDialog({ action, onClose }: { action: "reboot" | "poweroff" | null; onClose: () => void }) {
  const q = useRunning(!!action, 3000);
  const qc = useQueryClient();
  const [when, setWhen] = useState<"idle" | "now">("idle");
  useEffect(() => setWhen("idle"), [action]);
  const restart = action === "reboot";
  const go = useAction(
    async () => {
      if (restart) return restartNas(busy ? when : "now");
      const r = await api.post<{ waiting?: boolean }>("/system/power", { action: "poweroff", when: busy ? when : "now" });
      return !!r?.waiting;
    },
    {
      success: (waiting) => (waiting ? `The NAS ${restart ? "restarts" : "shuts down"} when the jobs are done` : restart ? "" : "Shutting down…"),
      onSuccess: () => {
        qc.invalidateQueries({ queryKey: ["power-running"] });
        onClose();
      },
    },
  );
  const blocking = q.data?.blocking ?? [];
  const busy = blocking.length > 0;
  const other = (q.data?.running ?? []).filter((j) => !j.stops);
  const word = restart ? "Restart" : "Shut down";
  return (
    <Modal
      open={!!action}
      onClose={onClose}
      size="sm"
      title={restart ? "Restart the NAS?" : "Shut down the NAS?"}
      icon={
        !restart || busy ? (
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
          <Button variant={!restart || (busy && when === "now") ? "danger" : "primary"} loading={go.isPending} disabled={!q.data && !q.error} onClick={() => go.mutate()}>
            {busy ? (when === "idle" ? `${word} when they finish` : `${word} now`) : word}
          </Button>
        </>
      }
    >
      <div className="space-y-4 text-sm text-zinc-600 dark:text-zinc-300">
        {!q.data && q.error && <LoadError error={q.error} />}
        {busy && (
          <div>
            <div className="mb-1 font-medium text-zinc-900 dark:text-white">
              {blocking.length === 1 ? "This job is running and would be stopped:" : `These ${blocking.length} jobs are running and would be stopped:`}
            </div>
            <RunningList jobs={blocking} />
            <div className="mt-3">
              <Segmented
                value={when}
                onChange={setWhen}
                options={[
                  { value: "idle", label: "When they finish" },
                  { value: "now", label: "Now", tone: "text-rose-600 dark:text-rose-400" },
                ]}
              />
            </div>
            {when === "now" && blocking.some((j) => j.kind === "backup") && (
              <p className="mt-2 text-[13px] text-rose-600 dark:text-rose-400">A backup that is stopped leaves an unfinished backup version.</p>
            )}
          </div>
        )}
        <p>
          {restart
            ? "Shared folders and this web interface are unavailable for a minute or two while the system restarts."
            : "Shared folders become unavailable. You will need physical access to switch it back on."}
          {other.length > 0 && ` ${other.map((j) => j.name).join(", ")} carries on by itself afterwards.`}
        </p>
      </div>
    </Modal>
  );
}

/** "The NAS restarts when … finish": shown on every page while a restart or shut-down waits. */
export function PendingPowerBar() {
  const q = useRunning(true, 10000);
  const qc = useQueryClient();
  const seen = useRef<PendingPower | null>(null);
  const cancelled = useRef(false);
  const cancel = useAction(() => api.del("/system/power"), {
    success: "Cancelled",
    onSuccess: () => {
      cancelled.current = true;
      qc.invalidateQueries({ queryKey: ["power-running"] });
    },
  });
  const pending = q.data?.pending_power ?? null;
  useEffect(() => {
    if (pending) {
      seen.current = pending;
      cancelled.current = false;
    } else if (seen.current && q.data && !cancelled.current) {
      // it went ahead: show the restart screen until the NAS is back
      if (seen.current.action === "reboot") {
        const before = Number(sessionStorage.getItem("talon-restart-before") || 0);
        window.dispatchEvent(new CustomEvent(EVENT, { detail: before }));
      }
      seen.current = null;
    } else seen.current = null;
  }, [pending, q.data]);
  if (!pending) return null;
  const names = (q.data?.blocking ?? []).map((j) => j.name);
  return (
    <div className="mb-4 flex flex-wrap items-center gap-3 rounded-xl bg-amber-50 px-4 py-3 text-[13px] text-amber-900 ring-1 ring-amber-200 ring-inset dark:bg-amber-500/10 dark:text-amber-200 dark:ring-amber-400/20">
      <AlertTriangle className="size-4 shrink-0" />
      <span className="min-w-0 flex-1">
        The NAS {pending.action === "reboot" ? "restarts" : "shuts down"} when {names.length ? names.join(", ") : "the running jobs"}{" "}
        {names.length === 1 ? "finishes" : "finish"}.
      </span>
      <Button size="sm" variant="ghost" loading={cancel.isPending} onClick={() => cancel.mutate()}>
        Cancel
      </Button>
    </div>
  );
}

const STEPS = ["Shut down", "Start up", "Reconnect"];
const DOING = ["Shutting down", "Starting up", "Reconnecting"];
/* where each step starts on the ring (%), and how fast the ring eases within it (s) */
const START = [0, 15, 92, 100];
const PACE = [6, 45, 2];

/**
 * The halo shown while the NAS restarts: it keeps asking Talon whether it is back (a new
 * start time) and reloads the page when it is.
 */
export function RestartOverlay() {
  const [since, setSince] = useState<number | null>(null);          // Talon's start time before the restart
  const [step, setStep] = useState(0);
  const [back, setBack] = useState(false);
  const began = useRef(0);
  useEffect(() => {
    const on = (e: Event) => {
      setSince((e as CustomEvent<number>).detail);
      setStep(0);
      setBack(false);
      began.current = Date.now();
    };
    window.addEventListener(EVENT, on);
    return () => window.removeEventListener(EVENT, on);
  }, []);
  useEffect(() => {
    if (since == null || back) return;
    let stop = false;
    const tick = async () => {
      const h = await health();
      if (stop) return;
      if (!h) setStep((s) => Math.max(s, 1));                       // not answering: it is restarting
      else if (h.started !== since) {
        setStep(2);
        setBack(true);
        setTimeout(() => location.reload(), 1500);
      }
    };
    const t = setInterval(tick, 2000);
    tick();
    return () => {
      stop = true;
      clearInterval(t);
    };
  }, [since, back]);
  const { pct, within, now } = useEasedProgress(step, START, PACE, back, since != null && !back);
  if (since == null) return null;
  const elapsed = Math.max(0, (now - began.current) / 1000);
  const slow = elapsed > 300 && !back;
  return (
    <Halo
      tone={back ? "done" : "run"}
      pct={pct}
      label={`${Math.round(pct)}%`}
      title={back ? "The NAS is back" : `${DOING[step]}`}
      subtitle={
        back ? (
          "Reloading the page…"
        ) : slow ? (
          <span className="text-amber-300">
            Taking longer than usual ({clock(elapsed)}). Check that the NAS is switched on and connected to the network; this page keeps trying.
          </span>
        ) : (
          <>
            Restarting the NAS · usually 1–3 minutes · <span className="tabular-nums">{clock(elapsed)}</span>
          </>
        )
      }
      steps={STEPS}
      step={step}
      within={within}
    />
  );
}
