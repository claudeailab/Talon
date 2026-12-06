import { useQuery } from "@tanstack/react-query";
import { useEffect, useMemo, useRef, useState } from "react";
import { ChevronDown, ChevronUp, Copy, FileText, Lightbulb, RotateCcw, Search, Square, Undo2 } from "lucide-react";
import { api } from "../lib/api";
import { bytes, cx, dateTime, shortDate } from "../lib/format";
import { useAction } from "../lib/hooks";
import type { User } from "../lib/types";
import { Badge, Button, Callout, Card, LoadError, Modal, PageHeader, PageLoader, Progress, Select } from "../components/ui";

type DFile = { path: string; modified: number; writable: boolean };
type Group = { id: string; size: number; keep: number; reason: string; fixable: boolean; files: DFile[] };
type Fix = { id: string; at: number; by: string; bytes: number; skipped: number; undone: number | null; count: number };
type Info = {
  user: string;
  folders: { share: string; access: "ro" | "rw" }[];
  progress: {
    state: "idle" | "busy" | "scanning" | "fixing" | "done" | "stopped" | "fixed" | "error";
    user?: string;
    phase?: string;
    done?: number;
    total?: number;
    file?: string;
    error?: string;
    moved?: number;
    fix?: string;
    skipped?: number;
  };
  result: { id: string; at: number; files: number; stopped: boolean; groups: Group[] } | null;
  fixes: Fix[];
};

/** what the page does with a group: the copy to keep, or null to leave it as it is */
type Choice = number | null;

/** the copies a choice moves: every other copy the user may change */
function moving(g: Group, keep: Choice): DFile[] {
  return keep === null ? [] : g.files.filter((f, i) => i !== keep && f.writable);
}

export default function DuplicatesPage() {
  const users = useQuery({ queryKey: ["users"], queryFn: () => api.get<User[]>("/users") });
  const [user, setUser] = useState("");
  useEffect(() => {
    if (!user && users.data?.length) setUser((users.data.find((u) => !u.admin) ?? users.data[0]).name);
  }, [users.data, user]);
  const q = useQuery({
    queryKey: ["duplicates", user],
    queryFn: () => api.get<Info>(`/duplicates?user=${encodeURIComponent(user)}`),
    enabled: !!user,
    refetchInterval: (query) => (["scanning", "fixing", "busy"].includes(query.state.data?.progress.state ?? "") ? 1000 : false),
  });
  const scan = useAction(() => api.post("/duplicates/scan", { user }), { invalidate: ["duplicates"] });
  const stop = useAction(() => api.post("/duplicates/stop"), { invalidate: ["duplicates"] });
  const failed = users.error ?? q.error;
  if (failed && (!users.data || (user && !q.data)))
    return (
      <>
        <PageHeader title="Duplicates" description="Find the same file stored more than once" />
        <LoadError error={failed} />
      </>
    );
  if (!users.data || (user && !q.data)) return <PageLoader />;
  const d = q.data;
  const p = d?.progress;
  const running = p?.state === "scanning" || p?.state === "fixing";
  const who = users.data.find((u) => u.name === user);
  return (
    <>
      <PageHeader title="Duplicates" description="Find the same file stored more than once" />
      <Card className="p-5">
        <div className="flex flex-col gap-5 lg:flex-row lg:items-end">
          <label className="block lg:w-72">
            <span className="mb-1.5 block text-[13px] font-semibold text-zinc-600 dark:text-zinc-300">Whose files</span>
            <Select value={user} onChange={(e) => setUser(e.target.value)} disabled={running}>
              {users.data.map((u) => (
                <option key={u.name} value={u.name}>
                  {u.name}
                  {u.full_name ? ` · ${u.full_name}` : ""}
                </option>
              ))}
            </Select>
          </label>
          <div className="min-w-0 flex-1">
            <span className="mb-1.5 block text-[13px] font-semibold text-zinc-600 dark:text-zinc-300">Searched: the shared folders {user} can open</span>
            <div className="flex min-h-9.5 flex-wrap items-center gap-2">
              {d?.folders.length ? (
                d.folders.map((f) => (
                  <Badge key={f.share} tone={f.access === "rw" ? "green" : "blue"}>
                    {f.share} · {f.access === "rw" ? "read & write" : "read only"}
                  </Badge>
                ))
              ) : (
                <span className="text-sm text-zinc-500">None</span>
              )}
            </div>
          </div>
          {running && p?.user === user ? (
            <Button icon={<Square className="size-4" />} onClick={() => stop.mutate()} loading={stop.isPending} disabled={p?.state === "fixing"}>
              Stop
            </Button>
          ) : (
            <Button
              variant="primary"
              size="lg"
              icon={<Search className="size-4.5" />}
              onClick={() => scan.mutate()}
              loading={scan.isPending}
              disabled={!d?.folders.length || p?.state === "busy"}
            >
              {d?.result ? "Search again" : "Find duplicates"}
            </Button>
          )}
        </div>
        {running && p?.user === user && (
          <div className="mt-5">
            <div className="mb-2 flex justify-between text-sm font-medium">
              <span>
                {p.phase}
                {p.total ? ` · ${p.done?.toLocaleString()} of ${p.total.toLocaleString()}` : p.done ? ` · ${p.done.toLocaleString()} files` : ""}
              </span>
              {p.total ? <span className="text-zinc-500">{Math.round(((p.done ?? 0) / p.total) * 100)}%</span> : null}
            </div>
            <Progress value={p.total ? ((p.done ?? 0) / p.total) * 100 : null} />
            {p.file && <div className="mt-2 truncate font-mono text-xs text-zinc-500">{p.file}</div>}
          </div>
        )}
        {p?.state === "busy" && <p className="mt-4 text-sm text-zinc-500">A search for {p.user} is running. Wait for it to finish.</p>}
      </Card>
      <p className="mt-2 mb-5 px-1 text-[12.5px] text-zinc-500">
        Searching changes nothing. Only files with exactly the same contents count. Files in read-only folders are listed, but only copies in read &amp; write folders can be moved.
        {who?.admin ? " Administrators can open every shared folder." : ""} Time Machine backups, links and app folders are left alone.
      </p>
      {p?.state === "error" && (
        <Callout tone="danger" className="mb-5" title="The search stopped with an error">
          {p.error}
        </Callout>
      )}
      {p?.state === "fixed" && p.user === user && !d?.fixes.find((f) => f.id === p.fix)?.undone && (
        <Callout tone="success" className="mb-5">
          Moved {p.moved} cop{p.moved === 1 ? "y" : "ies"} to the recycle bin.
          {p.skipped ? ` Skipped ${p.skipped} that changed since the search or cannot be changed.` : ""} You can undo it below.
        </Callout>
      )}
      {d?.result ? (
        <Results key={d.result.id} user={user} info={d} disabled={running || p?.state === "busy"} />
      ) : (
        !running && (
          <Card className="px-6 py-14 text-center">
            <div className="mx-auto mb-4 flex size-14 items-center justify-center rounded-2xl bg-brand-50 text-brand-600 dark:bg-brand-500/15 dark:text-brand-300">
              <Copy className="size-6" />
            </div>
            <div className="text-lg font-semibold">No search yet for {user}</div>
            <p className="mx-auto mt-2 max-w-lg text-sm text-zinc-500">
              Talon compares the files' contents, not just their names, so a renamed copy is found too. You choose what happens to each duplicate before anything changes.
            </p>
          </Card>
        )
      )}
      {!!d?.fixes.length && <Fixes user={user} fixes={d.fixes} />}
    </>
  );
}

function Results({ user, info, disabled }: { user: string; info: Info; disabled: boolean }) {
  const r = info.result!;
  const initial = () => Object.fromEntries(r.groups.map((g) => [g.id, g.fixable ? g.keep : null]));
  const [choice, setChoice] = useState<Record<string, Choice>>(initial);
  // the groups changed (files fixed, changed or gone since): start again from the suggested copies
  const groupsKey = r.groups.map((g) => `${g.id}:${g.keep}:${g.fixable}:${g.files.map((f) => f.path).join("|")}`).join("\n");
  const firstKey = useRef(groupsKey);
  useEffect(() => {
    if (groupsKey === firstKey.current) return;
    firstKey.current = groupsKey;
    setChoice(initial());
  }, [groupsKey]); // eslint-disable-line react-hooks/exhaustive-deps
  const [open, setOpen] = useState<string | null>((r.groups.find((g) => g.fixable) ?? r.groups[0])?.id ?? null);
  const [confirm, setConfirm] = useState(false);
  const [limit, setLimit] = useState(50);
  const apply = useAction(
    () =>
      api.post("/duplicates/apply", {
        user,
        scan: r.id,
        choices: r.groups.filter((g) => moving(g, choice[g.id]).length).map((g) => ({ group: g.id, keep: choice[g.id] })),
      }),
    { invalidate: ["duplicates"], onSuccess: () => setConfirm(false) },
  );
  const extra = r.groups.reduce((n, g) => n + g.files.length - 1, 0);
  // what the suggested fixes can free: copies in read-only folders stay
  const free = r.groups.reduce((n, g) => n + g.size * moving(g, g.fixable ? g.keep : null).length, 0);
  const chosen = r.groups.filter((g) => moving(g, choice[g.id]).length);
  const moveCount = chosen.reduce((n, g) => n + moving(g, choice[g.id]).length, 0);
  const moveBytes = chosen.reduce((n, g) => n + g.size * moving(g, choice[g.id]).length, 0);
  const fixable = r.groups.filter((g) => g.fixable);
  const all = fixable.length > 0 && fixable.every((g) => choice[g.id] !== null);
  const toggleAll = () => setChoice(Object.fromEntries(r.groups.map((g) => [g.id, !all && g.fixable ? g.keep : null])));
  return (
    <>
      <div className="mb-1 px-1 text-sm text-zinc-500">
        Searched {dateTime(r.at)} · {r.files.toLocaleString()} files{r.stopped ? " · stopped before the end" : ""}
      </div>
      <div className="mb-4 grid gap-3 sm:grid-cols-3">
        <Stat label="Duplicate groups" value={r.groups.length.toLocaleString()} />
        <Stat label="Extra copies" value={`${extra.toLocaleString()} file${extra === 1 ? "" : "s"}`} />
        <Stat label="Space you can free" value={bytes(free)} accent />
      </div>
      {r.groups.length === 0 ? (
        <Card className="px-6 py-12 text-center text-sm text-zinc-500">No duplicates found in {user}'s shared folders.</Card>
      ) : (
        <Card className="overflow-hidden pb-0">
          <div className="flex flex-wrap items-center gap-3 border-b border-zinc-100 px-5 py-3 dark:border-white/5">
            <input type="checkbox" className="size-4 accent-brand-600" checked={all} onChange={toggleAll} disabled={disabled || !fixable.length} aria-label="Select all" />
            <span className="font-semibold">
              {chosen.length} of {r.groups.length} selected
            </span>
            <span className="text-[13px] text-zinc-500">· suggested fixes, change any of them</span>
          </div>
          {r.groups.slice(0, limit).map((g) => (
            <GroupRow
              key={g.id}
              g={g}
              choice={choice[g.id]}
              setChoice={(c) => setChoice((o) => ({ ...o, [g.id]: c }))}
              open={open === g.id}
              toggle={() => setOpen(open === g.id ? null : g.id)}
              disabled={disabled}
            />
          ))}
          {r.groups.length > limit && (
            <div className="px-5 py-3 text-center">
              <Button variant="ghost" size="sm" onClick={() => setLimit(limit + 100)}>
                Show more ({(r.groups.length - limit).toLocaleString()} left)
              </Button>
            </div>
          )}
          <div className="sticky bottom-0 flex flex-wrap items-center gap-3 border-t border-zinc-200 bg-white/95 px-5 py-3 backdrop-blur dark:border-white/10 dark:bg-zinc-900/95">
            <span className="font-semibold">
              {moveCount.toLocaleString()} cop{moveCount === 1 ? "y" : "ies"} · frees {bytes(moveBytes)}
            </span>
            <span className="text-[13px] text-zinc-500">Nothing changes until you approve.</span>
            <Button variant="primary" className="ml-auto" disabled={!moveCount || disabled} onClick={() => setConfirm(true)}>
              Review and approve…
            </Button>
          </div>
        </Card>
      )}
      <Modal
        open={confirm}
        onClose={() => setConfirm(false)}
        title={`Approve the fixes for ${user}`}
        footer={
          <>
            <Button onClick={() => setConfirm(false)}>Back</Button>
            <Button variant="primary" loading={apply.isPending} onClick={() => apply.mutate()}>
              Move {moveCount.toLocaleString()} cop{moveCount === 1 ? "y" : "ies"} to the recycle bin
            </Button>
          </>
        }
      >
        <div className="space-y-4 text-sm">
          <div className="flex gap-3">
            <Badge tone="red" className="w-28 justify-center">
              Recycle bin
            </Badge>
            <div>
              <div className="font-semibold">
                {moveCount.toLocaleString()} extra cop{moveCount === 1 ? "y" : "ies"} · {bytes(moveBytes)}
              </div>
              <div className="text-zinc-500">Moved to the volume's recycle bin and kept 30 days. Undo puts them all back in one click.</div>
            </div>
          </div>
          <div className="flex gap-3">
            <Badge tone="green" className="w-28 justify-center">
              Kept
            </Badge>
            <div>
              <div className="font-semibold">
                {chosen.length.toLocaleString()} file{chosen.length === 1 ? "" : "s"}, one of each
              </div>
              <div className="text-zinc-500">Not touched.</div>
            </div>
          </div>
          <Callout tone="warning">
            Right before each copy is moved, Talon compares it with the kept file again, byte by byte. A copy that changed since the search is skipped.
          </Callout>
        </div>
      </Modal>
    </>
  );
}

function Stat({ label, value, accent }: { label: string; value: string; accent?: boolean }) {
  return (
    <Card className="px-5 py-4">
      <div className="text-[13px] text-zinc-500">{label}</div>
      <div className={cx("mt-1 text-2xl font-semibold", accent && "text-brand-600 dark:text-brand-300")}>{value}</div>
    </Card>
  );
}

function GroupRow({
  g,
  choice,
  setChoice,
  open,
  toggle,
  disabled,
}: {
  g: Group;
  choice: Choice;
  setChoice: (c: Choice) => void;
  open: boolean;
  toggle: () => void;
  disabled: boolean;
}) {
  const name = g.files[g.keep].path.split("/").pop();
  const moves = moving(g, choice);
  const folders = [...new Set(g.files.map((f) => f.path.split("/").slice(0, -1).join("/")))];
  return (
    <div className={cx("border-b border-zinc-100 px-5 py-3 dark:border-white/5", open && "bg-zinc-50/60 dark:bg-white/[0.02]", !g.fixable && "opacity-70")}>
      <div className="flex items-center gap-3">
        <input
          type="checkbox"
          className="size-4 accent-brand-600"
          checked={choice !== null}
          disabled={disabled || !g.fixable}
          onChange={(e) => setChoice(e.target.checked ? g.keep : null)}
          aria-label={`Fix ${name}`}
        />
        <button className="flex min-w-0 flex-1 items-center gap-3 text-left" onClick={toggle}>
          <FileText className="size-5 shrink-0 text-zinc-400" />
          <span className="min-w-0 truncate">
            <span className="font-semibold">{name}</span>
            <span className="text-[13px] text-zinc-500">
              {" "}
              · {g.files.length} copies · {bytes(g.size)} each · {folders.join(", ")}
            </span>
          </span>
        </button>
        {!g.fixable ? (
          <Badge>Read only · can't fix</Badge>
        ) : moves.length ? (
          <Badge tone="red">{moves.length} to recycle bin</Badge>
        ) : (
          <Badge>Leave as is</Badge>
        )}
        <span className="hidden w-24 text-right text-[13px] text-zinc-500 sm:block">{moves.length ? `frees ${bytes(g.size * moves.length)}` : "—"}</span>
        <button onClick={toggle} className="text-zinc-400" aria-label={open ? "Hide the copies" : "Show the copies"}>
          {open ? <ChevronUp className="size-4" /> : <ChevronDown className="size-4" />}
        </button>
      </div>
      {open && (
        <div className="mt-3 ml-7 sm:ml-12">
          <div className="overflow-hidden rounded-xl bg-white ring-1 ring-zinc-200 dark:bg-white/5 dark:ring-white/10">
            {g.files.map((f, i) => {
              const keep = choice === i;
              const goes = choice !== null && !keep && f.writable;
              return (
                <label key={f.path} className={cx("flex items-center gap-3 border-b border-zinc-100 px-4 py-2.5 last:border-0 dark:border-white/5", g.fixable && !disabled && "cursor-pointer")}>
                  <input
                    type="radio"
                    name={`keep-${g.id}`}
                    className="size-4 accent-brand-600"
                    checked={keep}
                    disabled={disabled || !g.fixable}
                    onChange={() => setChoice(i)}
                    aria-label={`Keep ${f.path}`}
                  />
                  <span className="min-w-0 flex-1 truncate font-mono text-[12.5px]">{f.path}</span>
                  <span className="hidden text-[12.5px] text-zinc-500 sm:inline">{shortDate(f.modified)}</span>
                  {keep ? <Badge tone="green">Keep</Badge> : goes ? <Badge tone="red">Recycle bin</Badge> : <Badge>{f.writable ? "Stays" : "Read only · stays"}</Badge>}
                </label>
              );
            })}
          </div>
          {g.fixable && (
            <div className="mt-2 flex items-center gap-1.5 text-[12.5px] text-zinc-500">
              <Lightbulb className="size-3.5 text-amber-500" />
              Suggested: {g.reason.charAt(0).toLowerCase() + g.reason.slice(1)}.
              {choice !== null && (
                <button className="ml-2 text-brand-600 hover:underline dark:text-brand-300" onClick={() => setChoice(null)} disabled={disabled}>
                  Leave as is
                </button>
              )}
            </div>
          )}
        </div>
      )}
    </div>
  );
}

function Fixes({ user, fixes }: { user: string; fixes: Fix[] }) {
  const [undoing, setUndoing] = useState<Fix | null>(null);
  const undo = useAction((f: Fix) => api.post<{ restored: number; missing: number; renamed: number }>("/duplicates/undo", { user, fix: f.id }), {
    invalidate: ["duplicates"],
    success: (r) =>
      `Put back ${r.restored} file${r.restored === 1 ? "" : "s"}` +
      (r.renamed ? `, ${r.renamed} as "(restored)" because a new file has the name` : "") +
      (r.missing ? `; ${r.missing} no longer in the recycle bin` : ""),
    onSuccess: () => setUndoing(null),
  });
  const list = useMemo(() => fixes.slice(0, 10), [fixes]);
  return (
    <Card className="mt-5 overflow-hidden">
      <div className="border-b border-zinc-100 px-5 py-3 font-semibold dark:border-white/5">Fixes for {user}</div>
      {list.map((f) => (
        <div key={f.id} className="flex flex-wrap items-center gap-3 border-b border-zinc-100 px-5 py-3 text-sm last:border-0 dark:border-white/5">
          <RotateCcw className="size-4 text-zinc-400" />
          <span className="font-medium">
            {f.count.toLocaleString()} cop{f.count === 1 ? "y" : "ies"} to the recycle bin · {bytes(f.bytes)}
          </span>
          <span className="text-zinc-500">
            {dateTime(f.at)} by {f.by}
            {f.skipped ? ` · ${f.skipped} skipped` : ""}
          </span>
          {f.undone ? (
            <Badge className="ml-auto">Undone {dateTime(f.undone)}</Badge>
          ) : (
            <Button size="sm" className="ml-auto" icon={<Undo2 className="size-4" />} onClick={() => setUndoing(f)} disabled={!f.count}>
              Undo
            </Button>
          )}
        </div>
      ))}
      <Modal
        open={!!undoing}
        onClose={() => setUndoing(null)}
        title="Undo this fix?"
        size="sm"
        footer={
          <>
            <Button onClick={() => setUndoing(null)}>Cancel</Button>
            <Button variant="primary" loading={undo.isPending} onClick={() => undoing && undo.mutate(undoing)}>
              Put them back
            </Button>
          </>
        }
      >
        <p className="text-sm text-zinc-600 dark:text-zinc-300">
          The {undoing?.count.toLocaleString()} copies go back where they were. If a new file has the same name now, the copy comes back as “name (restored)” and nothing is overwritten.
        </p>
      </Modal>
    </Card>
  );
}
