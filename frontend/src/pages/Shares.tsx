import { useQuery } from "@tanstack/react-query";
import { useState, type ReactNode } from "react";
import { Link, navigate } from "../lib/router";
import { Check, ChevronRight, Copy, FolderTree, MoreHorizontal, FolderOpen, Globe, Lock, MonitorSmartphone, Pencil, Plus, Server, Trash2, Users as UsersIcon, X } from "lucide-react";
import { api } from "../lib/api";
import { FormHint } from "../components/rows";
import { cx, sameValue } from "../lib/format";
import { useAction } from "../lib/hooks";
import { ITEM_CARD, ITEM_LIST, ITEM_MENU, ITEM_ROW, ITEM_WRAP, ItemTitle, Stat, Stepper } from "../components/storage";
import type { Access, Group, Share, User, Volume } from "../lib/types";
import {
  Badge,
  Button,
  Callout,
  Card,
  ConfirmDialog,
  Empty,
  Field,
  IconButton,
  Menu,
  MenuItem,
  Input,
  Modal,
  PageHeader,
  PageLoader,
  Segmented,
  SubTabs,
  Select,
  Tabs,
  ToggleRow,
  useToast,
} from "../components/ui";

const USERS_GROUP = "nasusers";

const CLIENT_RE = /^(\*|[A-Za-z0-9*?.:_-]+(\/[0-9]{1,3})?)$/;

function blank(volume: string): Share {
  return {
    name: "",
    volume,
    folder: "",
    description: "",
    guest: "none",
    users: {},
    // nobody but the administrators until users are given access (here or under Users)
    groups: {},
    smb: { enabled: true, browseable: true, recycle_bin: true, time_machine: false },
    nfs: { enabled: false, clients: [], squash: "all", insecure: false },
    path: null,
  };
}

export default function SharesPage() {
  const shares = useQuery({ queryKey: ["shares"], queryFn: () => api.get<Share[]>("/shares") });
  const vols = useQuery({ queryKey: ["volumes"], queryFn: () => api.get<Volume[]>("/volumes") });
  const host = useQuery({ queryKey: ["system"], queryFn: () => api.get<{ hostname: string; addresses: { address: string; family: number }[] }>("/system") });
  // <name>.local only works with Bonjour on (Services); without it, macOS uses the IP address too
  const services = useQuery({ queryKey: ["services"], queryFn: () => api.get<{ id: string; active: boolean }[]>("/services") });
  const [edit, setEdit] = useState<Share | null>(null);
  const [wizard, setWizard] = useState(false);
  const [del, setDel] = useState<Share | null>(null);
  const remove = useAction((n: string) => api.del(`/shares/${n}`), {
    success: "Share deleted. Its files were kept on the volume.",
    invalidate: ["shares", "volumes"],
    onSuccess: () => setDel(null),
  });
  if (!shares.data || !vols.data) return <PageLoader />;
  const mounted = vols.data.filter((v) => v.mounted);
  const hostname = host.data?.hostname ?? "nas";
  const bonjour = !!services.data?.find((x) => x.id === "mdns")?.active;
  const ip = host.data?.addresses.find((a) => a.family === 4)?.address ?? hostname;

  return (
    <>
      <PageHeader
        title="Shared Folders"
        description="Folders shared over the network"
        actions={
          <Button variant="primary" icon={<Plus className="size-4" />} disabled={!mounted.length} onClick={() => setWizard(true)}>
            New share
          </Button>
        }
      />
      {mounted.length === 0 && (
        <Callout tone="info" className="mb-6" title="Create a volume first">
          Shared folders are stored on a volume. Go to Volumes & RAID to create one.
        </Callout>
      )}
      {shares.data.length === 0 ? (
        <Card>
          <Empty icon={<FolderOpen className="size-6" />} title="No shared folders" text="Make storage available on your network." />
        </Card>
      ) : (
        <div className={ITEM_LIST}>
          {shares.data.map((s) => (
            <ShareCard key={s.name} s={s} ip={ip} mac={bonjour ? `${hostname}.local` : ip} onEdit={() => setEdit(s)} onDelete={() => setDel(s)} />
          ))}
        </div>
      )}
      {edit && <ShareEditor initial={edit} onClose={() => setEdit(null)} />}
      {wizard && <ShareWizard volumes={mounted} onClose={() => setWizard(false)} />}
      <ConfirmDialog
        open={!!del}
        onClose={() => setDel(null)}
        onConfirm={() => del && remove.mutate(del.name)}
        loading={remove.isPending}
        danger
        title={`Delete share ${del?.name}?`}
        confirmText="Delete share"
        message={
          <>
            The share stops being available on the network. <b>The files are not deleted</b> — they remain in <span className="font-mono">{del?.path}</span>.
          </>
        }
      />
    </>
  );
}

/** An address to connect with; click to copy it. */
function CopyChip({ value }: { value: string }) {
  const [done, setDone] = useState(false);
  return (
    <button
      type="button"
      title="Copy"
      className="inline-flex min-w-0 items-center gap-1.5 rounded-md bg-zinc-100 px-2 py-0.5 font-mono text-[11.5px] text-zinc-700 [overflow-wrap:anywhere] hover:bg-zinc-200 dark:bg-white/5 dark:text-zinc-300 dark:hover:bg-white/10"
      onClick={() => {
        navigator.clipboard?.writeText(value).then(() => {
          setDone(true);
          setTimeout(() => setDone(false), 1200);
        });
      }}
    >
      {value}
      {done ? <Check className="size-3 shrink-0 text-emerald-500" /> : <Copy className="size-3 shrink-0 text-zinc-400" />}
    </button>
  );
}

/** A labelled line in a share's details; the labels form one column. */
function Line({ label, children }: { label: string; children: ReactNode }) {
  return (
    <>
      <span className="text-[11px] font-medium tracking-wide text-zinc-400 uppercase">{label}</span>
      <div className="flex min-w-0 flex-wrap items-center gap-1.5">{children}</div>
    </>
  );
}

function ShareCard({ s, ip, mac, onEdit, onDelete }: { s: Share; ip: string; mac: string; onEdit: () => void; onDelete: () => void }) {
  const principals = [
    ...Object.entries(s.users).map(([n, a]) => ({ n, a, g: false })),
    ...Object.entries(s.groups).map(([n, a]) => ({ n: n === USERS_GROUP ? "All users" : n, a, g: true })),
  ];
  const via = [s.smb.enabled && "SMB", s.nfs.enabled && "NFS"].filter(Boolean).join(" + ") || "Off";
  return (
    <Card className={ITEM_CARD}>
      <div className={ITEM_WRAP}>
        <div className={ITEM_ROW}>
          <ItemTitle icon={<FolderOpen />} name={s.name} badge={!s.smb.enabled && !s.nfs.enabled ? <Badge tone="red">Not shared</Badge> : undefined} note={s.description || undefined}>
            <span className="font-mono text-xs break-all">
              {s.volume}/{s.folder}
            </span>
          </ItemTitle>

          <div className="grid min-w-0 grid-cols-[auto_minmax(0,1fr)] items-center gap-x-4 gap-y-2 text-xs text-zinc-500">
              <Line label="Access">
                {principals.length === 0 && s.guest === "none" ? (
                  <span>Administrators only</span>
                ) : (
                  [...(s.guest !== "none" ? [{ n: "Guests", g: false, a: s.guest, guest: true }] : []), ...principals.map((p) => ({ ...p, guest: false }))].map((p) => (
                    <span key={(p.guest ? "guest:" : p.g ? "g:" : "u:") + p.n} className="inline-flex items-center gap-1 rounded-md bg-zinc-100 px-2 py-0.5 font-medium text-zinc-700 dark:bg-white/5 dark:text-zinc-300">
                      {p.g && <UsersIcon className="size-3 text-zinc-400" />}
                      {p.guest && <Globe className="size-3 text-zinc-400" />}
                      {p.n}
                      <span className={cx("text-[10px] font-semibold uppercase", p.a === "rw" ? "text-emerald-600 dark:text-emerald-400" : "text-sky-600 dark:text-sky-400")}>
                        {p.a === "rw" ? "RW" : "RO"}
                      </span>
                    </span>
                  ))
                )}
              </Line>
              {s.smb.enabled && (
                <>
                  <Line label="Windows">
                    <CopyChip value={`\\\\${ip}\\${s.name}`} />
                  </Line>
                  <Line label="macOS">
                    <CopyChip value={`smb://${mac}/${s.name}`} />
                  </Line>
                </>
              )}
              {s.nfs.enabled && (
                <Line label="NFS">
                  <CopyChip value={`${ip}:${s.path}`} />
                </Line>
              )}
          </div>

          <div className="grid w-60 max-w-full grid-cols-2 gap-4">
            <Stat label="Shared via" value={via} />
            <Stat label={s.smb.time_machine ? "Time Machine" : "Recycle bin"} value={s.smb.time_machine || s.smb.recycle_bin ? "On" : "Off"} />
          </div>
        </div>

        <div className={ITEM_MENU}>
          <Menu
            trigger={
              <IconButton label="Share actions">
                <MoreHorizontal className="size-5" />
              </IconButton>
            }
          >
            <MenuItem icon={<Pencil />} onClick={onEdit}>
              Edit
            </MenuItem>
            <MenuItem icon={<FolderTree />} onClick={() => navigate(`/browser?${new URLSearchParams({ volume: s.volume, path: s.folder })}`)}>
              Browse files
            </MenuItem>
            <MenuItem icon={<Trash2 />} danger onClick={onDelete}>
              Delete share
            </MenuItem>
          </Menu>
        </div>
      </div>
    </Card>
  );
}

function AccessPicker({ value, onChange }: { value: Access | "none"; onChange: (v: Access | "none") => void }) {
  return (
    <Segmented
      size="sm"
      value={value}
      onChange={onChange}
      options={[
        { value: "none", label: "No access" },
        { value: "ro", label: "Read", tone: "text-sky-700 dark:text-sky-300" },
        { value: "rw", label: "Read & write", tone: "text-emerald-700 dark:text-emerald-300" },
      ]}
    />
  );
}

function ShareEditor({ initial, onClose }: { initial: Share; onClose: () => void }) {
  const [s, setS] = useState<Share>(structuredClone(initial));
  const [tab, setTab] = useState<"general" | "perm" | "smb" | "nfs">("general");
  const [client, setClient] = useState("");
  const users = useQuery({ queryKey: ["users"], queryFn: () => api.get<User[]>("/users") });
  const groups = useQuery({ queryKey: ["groups"], queryFn: () => api.get<Group[]>("/groups") });
  const toast = useToast();
  // an NFS client typed but not added with Add yet is saved too
  const body = () => {
    const h = client.trim();
    return h && s.nfs.enabled && CLIENT_RE.test(h) ? { ...s, nfs: { ...s.nfs, clients: [...s.nfs.clients, { host: h, access: "rw" as const }] } } : s;
  };
  const save = useAction(() => api.put(`/shares/${initial.name}`, body()), {
    success: "Share saved",
    invalidate: ["shares", "volumes"],
    onSuccess: onClose,
  });
  const set = <K extends keyof Share>(k: K, v: Share[K]) => setS((x) => ({ ...x, [k]: v }));
  const setPerm = (kind: "users" | "groups", n: string, a: Access | "none") =>
    setS((x) => {
      const m = { ...x[kind] };
      if (a === "none") delete m[n];
      else m[n] = a;
      return { ...x, [kind]: m };
    });
  const nameErr = s.name && !/^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/.test(s.name) ? "Letters, digits, . _ - only (no spaces)" : null;
  const pendingClient = s.nfs.enabled ? client.trim() : "";
  const problem = !s.name
    ? "Enter a name for the shared folder"
    : nameErr
      ? "The name is not valid"
      : pendingClient && !CLIENT_RE.test(pendingClient)
        ? "The NFS client is not valid: an IP, a network like 192.168.1.0/24, a hostname or *"
        : null;
  const addClient = () => {
    const h = client.trim();
    if (!h) return;
    if (!CLIENT_RE.test(h)) {
      toast("error", "Enter an IP, a network like 192.168.1.0/24, a hostname or *");
      return;
    }
    set("nfs", { ...s.nfs, clients: [...s.nfs.clients, { host: h, access: "rw" }] });
    setClient("");
  };

  return (
    <Modal
      open
      onClose={onClose}
      size="lg"
      title={`Edit ${initial.name}`}
      footer={
        <>
          <FormHint text={problem} />
          <Button variant="ghost" onClick={onClose}>
            Cancel
          </Button>
          <Button
            variant="primary"
            loading={save.isPending}
            disabled={!!problem || (sameValue(s, initial) && !pendingClient)}
            onClick={() => save.mutate()}
          >
            Save
          </Button>
        </>
      }
    >
      <div className="-mt-2 mb-5">
        <Tabs
          value={tab}
          onChange={setTab}
          tabs={[
            { value: "general", label: "General", icon: <FolderOpen className="size-4" /> },
            { value: "perm", label: "Permissions", icon: <Lock className="size-4" /> },
            { value: "smb", label: "SMB", icon: <MonitorSmartphone className="size-4" /> },
            { value: "nfs", label: "NFS", icon: <Server className="size-4" /> },
          ]}
        />
      </div>

      {tab === "general" && (
        <div className="space-y-4">
          <Field label="Name" error={nameErr} hint="What people see on the network">
            <Input value={s.name} onChange={(e) => set("name", e.target.value)} placeholder="e.g. Media" />
          </Field>
          <Field label="Folder">
            <div className="font-mono text-[13px] text-zinc-600 dark:text-zinc-300">
              {s.volume}/{s.folder}
            </div>
          </Field>
          <Field label="Description (optional)">
            <Input value={s.description} onChange={(e) => set("description", e.target.value)} maxLength={200} />
          </Field>
        </div>
      )}

      {tab === "perm" && (
        <div className="space-y-4">
          <div className="rounded-xl ring-1 ring-zinc-200 dark:ring-white/10">
            <PermRow icon={<Globe className="size-4" />} title="Guests" subtitle="Anyone on the network, without a password">
              <Segmented
                size="sm"
                value={s.guest}
                onChange={(v) => set("guest", v)}
                options={[
                  { value: "none", label: "No access" },
                  { value: "ro", label: "Read", tone: "text-sky-700 dark:text-sky-300" },
                ]}
              />
            </PermRow>
          </div>
          <PermTabs share={s} users={users.data ?? []} groups={groups.data ?? []} setPerm={setPerm} />
        </div>
      )}

      {tab === "smb" && (
        <div className="divide-y divide-zinc-100 dark:divide-white/5">
          <ToggleRow
            title="Share over SMB"
            description="Windows, macOS, Linux, Android and iOS file managers."
            checked={s.smb.enabled}
            onChange={(v) => set("smb", { ...s.smb, enabled: v })}
          />
          <ToggleRow
            title="Visible in network browsing"
            description="When off, users must type the share name to connect."
            checked={s.smb.browseable}
            disabled={!s.smb.enabled}
            onChange={(v) => set("smb", { ...s.smb, browseable: v })}
          />
          <ToggleRow
            title="Recycle bin"
            description="Files deleted from Windows or macOS are kept for 30 days. Restore them in Browser → Recycle bin."
            checked={s.smb.recycle_bin && !s.smb.time_machine}
            disabled={!s.smb.enabled || s.smb.time_machine}
            onChange={(v) => set("smb", { ...s.smb, recycle_bin: v })}
          />
          <ToggleRow
            title="Time Machine backups"
            description="Advertise this share as a macOS Time Machine destination."
            checked={s.smb.time_machine}
            disabled={!s.smb.enabled}
            onChange={(v) => set("smb", { ...s.smb, time_machine: v, recycle_bin: v ? false : s.smb.recycle_bin })}
          />
        </div>
      )}

      {tab === "nfs" && (
        <div className="space-y-5">
          <ToggleRow
            title="Share over NFS"
            description="For Linux/Unix clients, Kodi, VMware ESXi and Proxmox. Access is granted per client address."
            checked={s.nfs.enabled}
            onChange={(v) => set("nfs", { ...s.nfs, enabled: v })}
          />
          {s.nfs.enabled && (
            <>
              <div>
                <div className="mb-1.5 text-[13px] font-medium">Allowed clients</div>
                <div className="flex gap-2">
                  <Input
                    value={client}
                    placeholder="192.168.1.0/24, 10.0.0.5, host.lan or *"
                    onChange={(e) => setClient(e.target.value)}
                    onKeyDown={(e) => e.key === "Enter" && (e.preventDefault(), addClient())}
                  />
                  <Button onClick={addClient} icon={<Plus className="size-4" />}>
                    Add
                  </Button>
                </div>
                <div className="mt-3 space-y-2">
                  {s.nfs.clients.map((c, i) => (
                    <div key={i} className="flex items-center justify-between gap-3 rounded-xl px-3 py-2 ring-1 ring-zinc-200 dark:ring-white/10">
                      <span className="font-mono text-[13px]">{c.host}</span>
                      <div className="flex items-center gap-2">
                        <Segmented
                          size="sm"
                          value={c.access}
                          onChange={(a) => set("nfs", { ...s.nfs, clients: s.nfs.clients.map((x, j) => (j === i ? { ...x, access: a } : x)) })}
                          options={[
                            { value: "ro", label: "Read" },
                            { value: "rw", label: "Read & write" },
                          ]}
                        />
                        <IconButton label="Remove" onClick={() => set("nfs", { ...s.nfs, clients: s.nfs.clients.filter((_, j) => j !== i) })}>
                          <X className="size-4" />
                        </IconButton>
                      </div>
                    </div>
                  ))}
                  {s.nfs.clients.length === 0 && <Callout tone="warning">Add at least one client network or address.</Callout>}
                </div>
              </div>
              <Field label="User mapping" hint="How file ownership from NFS clients is handled.">
                <Select value={s.nfs.squash} onChange={(e) => set("nfs", { ...s.nfs, squash: e.target.value as Share["nfs"]["squash"] })}>
                  <option value="all">Map all users to the NAS users group (simplest, recommended)</option>
                  <option value="root">Keep client user IDs, map root to nobody</option>
                  <option value="none">Keep all IDs including root (trusted hosts only)</option>
                </Select>
              </Field>
              <ToggleRow
                title="Allow unprivileged source ports"
                description="Needed for macOS Finder and some clients (NFS 'insecure' option)."
                checked={s.nfs.insecure}
                onChange={(v) => set("nfs", { ...s.nfs, insecure: v })}
              />
            </>
          )}
        </div>
      )}
    </Modal>
  );
}

function PermTabs({
  share,
  users,
  groups,
  setPerm,
}: {
  share: Share;
  users: User[];
  groups: Group[];
  setPerm: (kind: "users" | "groups", n: string, a: Access | "none") => void;
}) {
  const [view, setView] = useState<"users" | "groups">("users");
  const [search, setSearch] = useState("");
  const [onlyAccess, setOnlyAccess] = useState(false);
  const words = search.toLowerCase().split(/\s+/).filter(Boolean);
  const match = (text: string) => words.every((w) => text.toLowerCase().includes(w));
  const userCount = users.filter((u) => share.users[u.name]).length;
  const groupCount = Object.keys(share.groups).filter((g) => g === USERS_GROUP || groups.some((x) => x.name === g)).length;
  const shownUsers = users.filter((u) => match(`${u.name} ${u.full_name}`) && (!onlyAccess || share.users[u.name]));
  const allUsers = { name: USERS_GROUP, members: users.map((u) => u.name), description: "" };
  const shownGroups = [allUsers, ...groups].filter(
    (g) => match(g.name === USERS_GROUP ? "All users" : `${g.name} ${g.description}`) && (!onlyAccess || share.groups[g.name]),
  );
  return (
    <div className="space-y-3">
      <SubTabs
        value={view}
        onChange={(v) => {
          setView(v);
          setSearch("");
        }}
        tabs={[
          { value: "users", label: "Users", count: userCount },
          { value: "groups", label: "Groups", count: groupCount },
        ]}
      />
      <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
        <Input
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          placeholder={view === "users" ? "Search users" : "Search groups"}
          aria-label={view === "users" ? "Search users" : "Search groups"}
          className="min-w-0 flex-1 basis-48"
        />
        <label className="flex cursor-pointer items-center gap-2 text-[13px] text-zinc-600 dark:text-zinc-400">
          <input type="checkbox" className="size-4 rounded accent-brand-600" checked={onlyAccess} onChange={(e) => setOnlyAccess(e.target.checked)} />
          Only with access
        </label>
      </div>
      <div className="max-h-[22rem] divide-y divide-zinc-100 overflow-y-auto rounded-xl ring-1 ring-zinc-200 dark:divide-white/5 dark:ring-white/10">
        {view === "users" &&
          shownUsers.map((u) => (
            <PermRow
              key={u.name}
              icon={<span className="text-xs font-semibold uppercase">{u.name[0]}</span>}
              title={u.name}
              subtitle={u.full_name && u.full_name !== u.name ? u.full_name : undefined}
            >
              <AccessPicker value={share.users[u.name] ?? "none"} onChange={(a) => setPerm("users", u.name, a)} />
            </PermRow>
          ))}
        {view === "groups" &&
          shownGroups.map((g) => (
            <PermRow
              key={g.name}
              icon={<UsersIcon className="size-4" />}
              title={g.name === USERS_GROUP ? "All users" : g.name}
              subtitle={
                g.name === USERS_GROUP
                  ? "Everyone, including users added later"
                  : `${g.members.length} ${g.members.length === 1 ? "member" : "members"}` +
                    (g.members.length ? ` · ${g.members.slice(0, 3).join(", ")}${g.members.length > 3 ? ` +${g.members.length - 3}` : ""}` : "")
              }
            >
              <AccessPicker value={share.groups[g.name] ?? "none"} onChange={(a) => setPerm("groups", g.name, a)} />
            </PermRow>
          ))}
        {(view === "users" ? shownUsers : shownGroups).length === 0 && (
          <div className="px-4 py-3 text-sm text-zinc-500">
            {view === "groups" && !groups.length && !words.length && !onlyAccess ? "No groups yet. Create them under Users & Groups → Groups." : "Nothing matches"}
          </div>
        )}
      </div>
      <p className="text-xs text-zinc-500">Controls access over SMB. Someone with access directly and through a group gets the higher of the two.</p>
    </div>
  );
}

function PermRow({ icon, title, subtitle, children }: { icon: React.ReactNode; title: string; subtitle?: string; children: React.ReactNode }) {
  return (
    <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3">
      <div className="flex min-w-0 items-center gap-3">
        <div className="flex size-8 shrink-0 items-center justify-center rounded-full bg-zinc-100 text-zinc-500 dark:bg-white/5">{icon}</div>
        <div className="min-w-0">
          <div className="text-sm font-medium break-words">{title}</div>
          {subtitle && <div className="text-xs break-words text-zinc-500">{subtitle}</div>}
        </div>
      </div>
      {children}
    </div>
  );
}

/* ================================================================ new share: a wizard */

const SHARE_NAME_RE = /^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/;
const WIZARD_STEPS = ["Folder", "Who can open it", "Done"];

/** New share in three steps: the folder, who may open it, a summary. Everything else
 *  (guests, NFS, Time Machine…) has good defaults and is changed later with Edit. */
function ShareWizard({ volumes, onClose }: { volumes: Volume[]; onClose: () => void }) {
  const [step, setStep] = useState(0);
  const [volume, setVolume] = useState(volumes[0]?.name ?? "");
  const [path, setPath] = useState("");
  const [name, setName] = useState("");
  const [named, setNamed] = useState(false);
  // the folder whose contents are listed, and the folder clicked in it (null: share the open folder)
  const [sel, setSel] = useState<string | null>(null);
  const [access, setAccess] = useState<Record<string, Access | "none">>({});
  const [gaccess, setGaccess] = useState<Record<string, Access | "none">>({});
  const [search, setSearch] = useState("");
  const [newFolder, setNewFolder] = useState<string | null>(null);
  const users = useQuery({ queryKey: ["users"], queryFn: () => api.get<User[]>("/users") });
  const groups = useQuery({ queryKey: ["groups"], queryFn: () => api.get<Group[]>("/groups") });
  const list = useQuery({
    queryKey: ["files", volume, path],
    queryFn: () => api.get<{ items: { name: string; folder: boolean }[] }>(`/files?${new URLSearchParams({ volume, path })}`),
    enabled: !!volume,
  });
  const folders = (list.data?.items ?? []).filter((i) => i.folder);
  const parts = path ? path.split("/") : [];
  const target = sel ? (path ? `${path}/${sel}` : sel) : path;
  const autoName = (p: string) => {
    if (!named) setName(p ? p.split("/").pop()!.replace(/[^A-Za-z0-9_.-]/g, "-").replace(/^[^A-Za-z0-9]+/, "") : "");
  };
  // double-click (or the arrow) opens a folder; a single click selects it
  const open = (p: string) => {
    setPath(p);
    setSel(null);
    autoName(p);
  };
  const select = (n: string) => {
    setSel(n);
    autoName(path ? `${path}/${n}` : n);
  };
  const mkdir = useAction(
    (n: string) => api.post<{ path: string }>("/files/folder", { volume, path, name: n }),
    {
      invalidate: ["files"],
      onSuccess: (r) => {
        setNewFolder(null);
        select(r.path.split("/").pop()!);
      },
    },
  );
  const q = search.trim().toLowerCase();
  const allPeople = (users.data ?? []).filter((u) => !u.admin && !u.disabled);
  const people = allPeople.filter((u) => !q || `${u.name} ${u.full_name}`.toLowerCase().includes(q));
  const teams = [
    { name: USERS_GROUP, label: "All users", note: "Every user, also ones added later" },
    ...(groups.data ?? []).map((g) => ({ name: g.name, label: g.name, note: `${g.members.length} member${g.members.length === 1 ? "" : "s"}` })),
  ].filter((g) => !q || `${g.label} ${g.note}`.toLowerCase().includes(q));
  const create = useAction(
    () =>
      api.post("/shares", {
        ...blank(volume),
        name,
        folder: target,
        users: Object.fromEntries(Object.entries(access).filter(([, a]) => a !== "none")),
        groups: Object.fromEntries(Object.entries(gaccess).filter(([, a]) => a !== "none")),
      }),
    { success: `${name} is shared`, invalidate: ["shares", "volumes"], onSuccess: onClose },
  );
  const nameErr = name && !SHARE_NAME_RE.test(name) ? "Letters, digits, . _ - only (no spaces)" : null;
  const lvl = (a: Access | "none") => (a === "rw" ? "read & write" : "read only");
  const who = [
    ...Object.entries(access).filter(([, a]) => a !== "none").map(([u, a]) => `${u} (${lvl(a)})`),
    ...Object.entries(gaccess).filter(([, a]) => a !== "none").map(([g, a]) => `${g === USERS_GROUP ? "all users" : `group ${g}`} (${lvl(a)})`),
  ];
  const hint = step === 0 && !target ? "Select the folder to share" : step === 1 && !name ? "Enter a name" : step === 1 && nameErr ? "The name is not valid" : null;
  const level = (a: Access | "none" | undefined) => (a ?? "none") as Access | "none";
  const levels = [
    { value: "none" as const, label: "No access" },
    { value: "ro" as const, label: "Read" },
    { value: "rw" as const, label: "Read & write" },
  ];

  return (
    <Modal
      open
      onClose={onClose}
      size="lg"
      title="New shared folder"
      footer={
        <>
          <FormHint text={hint} />
          {step > 0 ? (
            <Button variant="ghost" onClick={() => setStep(step - 1)}>
              Back
            </Button>
          ) : (
            <Button variant="ghost" onClick={onClose}>
              Cancel
            </Button>
          )}
          {step < 2 ? (
            <Button variant="primary" disabled={!!hint} onClick={() => setStep(step + 1)}>
              Next
            </Button>
          ) : (
            <Button variant="primary" loading={create.isPending} onClick={() => create.mutate()}>
              Share {name}
            </Button>
          )}
        </>
      }
    >
      <Stepper steps={WIZARD_STEPS} step={step} />

      {step === 0 && (
        <div className="space-y-3">
          {volumes.length > 1 && (
            <Segmented
              value={volume}
              onChange={(v) => {
                setVolume(v);
                open("");
              }}
              options={volumes.map((v) => ({ value: v.name, label: v.name }))}
            />
          )}
          <div className="flex flex-wrap items-center gap-1 text-[13px]">
            <button type="button" className="font-medium text-brand-600 hover:underline dark:text-brand-400" onClick={() => open("")}>
              {volume}
            </button>
            {parts.map((p, i) => (
              <span key={i} className="flex items-center gap-1">
                <span className="text-zinc-400">/</span>
                <button type="button" className="font-medium text-brand-600 hover:underline dark:text-brand-400" onClick={() => open(parts.slice(0, i + 1).join("/"))}>
                  {p}
                </button>
              </span>
            ))}
          </div>
          <div className="max-h-64 divide-y divide-zinc-100 overflow-y-auto rounded-xl ring-1 ring-zinc-200 dark:divide-white/5 dark:ring-white/10">
            {folders.map((f) => {
              const into = () => open(path ? `${path}/${f.name}` : f.name);
              const on = sel === f.name;
              return (
                <div
                  key={f.name}
                  role="option"
                  aria-selected={on}
                  tabIndex={0}
                  onClick={() => select(f.name)}
                  onDoubleClick={into}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") into();
                    if (e.key === " ") {
                      e.preventDefault();
                      select(f.name);
                    }
                  }}
                  className={cx(
                    "flex w-full cursor-default select-none items-center gap-2.5 py-1.5 pl-3 pr-1.5 text-left text-[13.5px] outline-none focus-visible:bg-zinc-50 dark:focus-visible:bg-white/[0.03]",
                    on ? "bg-brand-50 font-medium text-brand-700 dark:bg-brand-500/10 dark:text-brand-300" : "hover:bg-zinc-50 dark:hover:bg-white/[0.03]",
                  )}
                >
                  {on ? <Check className="size-4 shrink-0 text-brand-600 dark:text-brand-400" strokeWidth={3} /> : <FolderOpen className="size-4 shrink-0 text-amber-500" />}
                  <span className="min-w-0 flex-1 truncate">{f.name}</span>
                  <IconButton
                    label={`Open ${f.name}`}
                    onClick={(e) => {
                      e.stopPropagation();
                      into();
                    }}
                  >
                    <ChevronRight className="size-4" />
                  </IconButton>
                </div>
              );
            })}
            {!list.isLoading && folders.length === 0 && <div className="p-3 text-[13px] text-zinc-500">No folders inside.</div>}
            {newFolder === null ? (
              <button type="button" onClick={() => setNewFolder("")} className="flex w-full items-center gap-2.5 px-3 py-2.5 text-left text-[13.5px] font-medium text-brand-600 hover:bg-zinc-50 dark:text-brand-400 dark:hover:bg-white/[0.03]">
                <Plus className="size-4 shrink-0" />
                New folder here
              </button>
            ) : (
              <form
                className="flex items-center gap-2 p-2"
                onSubmit={(e) => {
                  e.preventDefault();
                  if (newFolder.trim()) mkdir.mutate(newFolder.trim());
                }}
              >
                <Input autoFocus value={newFolder} onChange={(e) => setNewFolder(e.target.value)} placeholder="Folder name" className="h-9" />
                <Button size="sm" variant="primary" type="submit" loading={mkdir.isPending} disabled={!newFolder.trim()}>
                  Create
                </Button>
                <Button size="sm" variant="ghost" onClick={() => setNewFolder(null)}>
                  Cancel
                </Button>
              </form>
            )}
          </div>
          <p className="text-[13px] text-zinc-500">
            {target ? (
              <>
                <b className="font-semibold text-zinc-800 dark:text-zinc-200">{volume}/{target}</b> will be shared; nothing else on the volume.
              </>
            ) : (
              "Click a folder to select it, double-click to open it."
            )}
          </p>
        </div>
      )}

      {step === 1 && (
        <div className="space-y-4">
          <Field label="Name" error={nameErr} hint="What people see on the network">
            <Input
              autoFocus
              value={name}
              onChange={(e) => {
                setName(e.target.value);
                setNamed(true);
              }}
            />
          </Field>
          <div>
            <div className="mb-2 flex items-center justify-between gap-3">
              <span className="text-[13px] font-medium">Who can open it</span>
              {allPeople.length + (groups.data?.length ?? 0) > 6 && (
                <Input value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search" className="h-8 max-w-48" />
              )}
            </div>
            <div className="max-h-[26rem] overflow-y-auto rounded-xl ring-1 ring-zinc-200 dark:ring-white/10">
              <div className="bg-zinc-50 px-3 py-1.5 text-[11.5px] font-semibold uppercase tracking-wide text-zinc-500 dark:bg-white/[0.03]">Users</div>
              <div className="divide-y divide-zinc-100 dark:divide-white/5">
                {people.map((u) => (
                  <div key={u.name} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2">
                    <span className="min-w-0 truncate text-[13.5px]">
                      {u.full_name || u.name} {u.full_name && <span className="text-zinc-400">{u.name}</span>}
                    </span>
                    <Segmented size="sm" value={level(access[u.name])} onChange={(v) => setAccess({ ...access, [u.name]: v })} options={levels} />
                  </div>
                ))}
                {users.isSuccess && allPeople.length === 0 && (
                  <div className="px-3 py-2.5 text-[13px] text-zinc-500">
                    No users yet. Add them under <Link to="/users" className="font-medium text-brand-600 hover:underline dark:text-brand-400">Users & Groups</Link>, then give them access with Edit.
                  </div>
                )}
              </div>
              <div className="bg-zinc-50 px-3 py-1.5 text-[11.5px] font-semibold uppercase tracking-wide text-zinc-500 dark:bg-white/[0.03]">Groups</div>
              <div className="divide-y divide-zinc-100 dark:divide-white/5">
                {teams.map((g) => (
                  <div key={g.name} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2">
                    <span className="min-w-0 truncate text-[13.5px]">
                      {g.label} <span className="text-zinc-400">{g.note}</span>
                    </span>
                    <Segmented size="sm" value={level(gaccess[g.name])} onChange={(v) => setGaccess({ ...gaccess, [g.name]: v })} options={levels} />
                  </div>
                ))}
              </div>
            </div>
            <p className="mt-2 text-[13px] text-zinc-500">Administrators can always open it.</p>
          </div>
        </div>
      )}

      {step === 2 && (
        <dl className="space-y-2.5 rounded-xl bg-zinc-50 p-4 text-[13.5px] dark:bg-white/[0.03]">
          {[
            ["Folder", `${volume}/${target}`],
            ["Name", name],
            ["Who can open it", who.length ? who.join(", ") : "administrators only"],
          ].map(([k, v]) => (
            <div key={k} className="flex gap-3">
              <dt className="w-32 shrink-0 text-zinc-500">{k}</dt>
              <dd className="min-w-0 font-medium [overflow-wrap:anywhere]">{v}</dd>
            </div>
          ))}
          <p className="pt-1 text-[12.5px] text-zinc-500">Guest access, NFS and Time Machine can be turned on later with Edit.</p>
        </dl>
      )}
    </Modal>
  );
}
