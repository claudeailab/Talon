import { useQuery } from "@tanstack/react-query";
import { Smartphone } from "lucide-react";
import { api } from "../lib/api";
import { ago, bytes, cx, rate } from "../lib/format";
import { Link } from "../lib/router";
import { Badge, Card, CardHeader, Modal, StatusDot } from "./ui";

/** One WebDAV user (the iPhone app, Windows, Finder…) in the last day: what they are doing now. */
export type DavConnection = {
  user: string;
  app: string;
  where: string;
  status: "uploading" | "done" | "idle";
  file: string; // the file arriving now
  folder: string; // where the current (or last) batch goes
  files: number; // this batch
  bytes: number;
  speed: number; // bytes per second, while uploading
  files_today: number;
  bytes_today: number;
  last_seen: number;
  last_upload: number | null;
};

/** Live WebDAV connections; refreshed every few seconds while shown. */
export function useConnections() {
  return useQuery({
    queryKey: ["webdav-connections"],
    queryFn: () => api.get<{ enabled: boolean; connections: DavConnection[] }>("/webdav/connections"),
    refetchInterval: 3000,
  });
}

function StatusBadge({ c }: { c: DavConnection }) {
  if (c.status === "uploading")
    return (
      <Badge tone="violet" dot>
        Uploading
      </Badge>
    );
  if (c.status === "done") return <Badge tone="green">Done</Badge>;
  return <Badge>Idle</Badge>;
}

/** The line under a user's name: what arrives now, the last batch, or when they were last seen. */
function detail(c: DavConnection): React.ReactNode {
  if (c.status === "uploading")
    return (
      <>
        <div className="truncate">
          {c.file} → {c.folder}
        </div>
        <div className="tabular">
          {c.files} file{c.files === 1 ? "" : "s"} so far · {bytes(c.bytes)}
          {c.speed ? ` · ${rate(c.speed)}` : ""}
        </div>
      </>
    );
  if (c.status === "done")
    return (
      <div className="truncate">
        {c.files} file{c.files === 1 ? "" : "s"} · {bytes(c.bytes)} to {c.folder} · {ago(c.last_upload ?? c.last_seen)}
      </div>
    );
  return <div className="truncate">{c.last_upload ? `Last upload ${ago(c.last_upload)}` : `Connected ${ago(c.last_seen)}`}</div>;
}

/** Dashboard: who is sending files to the NAS right now (only while WebDAV is on). */
export function PhoneUploadsCard() {
  const { data } = useConnections();
  if (!data?.enabled) return null;
  const list = data.connections;
  const now = list.filter((c) => c.status === "uploading").length;
  return (
    <Card>
      <CardHeader
        icon={<Smartphone className="size-4.5" />}
        title="Phone uploads"
        subtitle={
          <span className="flex items-center gap-1.5">
            {now ? <StatusDot tone="green" pulse /> : null}
            {now ? `${now} uploading now` : "Nobody uploading now"}
          </span>
        }
        actions={
          <Link to="/activity?show=talon:webdav" className="text-[13px] font-medium text-brand-600 hover:text-brand-500 dark:text-brand-400">
            Activity
          </Link>
        }
      />
      {list.length ? (
        <ul className="divide-y divide-zinc-100 px-5 pb-3 dark:divide-white/5">
          {list.slice(0, 5).map((c) => (
            <li key={c.user} className="flex items-start gap-3 py-2.5">
              <span
                className={cx(
                  "flex size-8 shrink-0 items-center justify-center rounded-full text-[13px] font-semibold uppercase",
                  c.status === "uploading" ? "bg-brand-500 text-white" : "bg-zinc-100 text-zinc-600 dark:bg-white/10 dark:text-zinc-300",
                )}
              >
                {c.user.slice(0, 1)}
              </span>
              <div className="min-w-0 flex-1 text-[13px]">
                <div className="flex items-center gap-2">
                  <span className="font-medium">{c.user}</span>
                  <StatusBadge c={c} />
                </div>
                <div className="mt-0.5 text-xs text-zinc-500">{detail(c)}</div>
              </div>
            </li>
          ))}
        </ul>
      ) : (
        <p className="px-5 pb-5 text-[13px] text-zinc-500">Nobody has used WebDAV or the iPhone app in the last day.</p>
      )}
    </Card>
  );
}

/** Services → WebDAV → Connections: everyone who used WebDAV in the last day. */
export function ConnectionsModal({ onClose }: { onClose: () => void }) {
  const { data } = useConnections();
  const list = data?.connections ?? [];
  return (
    <Modal open onClose={onClose} size="xl" icon={<Smartphone className="size-5" />} title="WebDAV connections" description="The last 24 hours, updated live.">
      {list.length ? (
        <div className="-mx-1 overflow-x-auto">
          <table className="w-full text-[13px]">
            <thead>
              <tr className="text-left text-xs text-zinc-500">
                <th className="px-2 py-2 font-medium">User</th>
                <th className="px-2 py-2 font-medium">App</th>
                <th className="px-2 py-2 font-medium">Now</th>
                <th className="px-2 py-2 font-medium">Today</th>
                <th className="px-2 py-2 font-medium">Last seen</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-zinc-100 dark:divide-white/5">
              {list.map((c) => (
                <tr key={c.user} className="align-top">
                  <td className="px-2 py-2.5 font-medium">{c.user}</td>
                  <td className="px-2 py-2.5">
                    {c.app}
                    <div className="text-xs text-zinc-500">{c.where}</div>
                  </td>
                  <td className="max-w-[16rem] px-2 py-2.5">
                    <StatusBadge c={c} />
                    <div className="mt-1 text-xs text-zinc-500">{detail(c)}</div>
                  </td>
                  <td className="tabular px-2 py-2.5 whitespace-nowrap">
                    {c.files_today ? `${c.files_today} file${c.files_today === 1 ? "" : "s"} · ${bytes(c.bytes_today)}` : "—"}
                  </td>
                  <td className="px-2 py-2.5 whitespace-nowrap">
                    {c.status === "uploading" ? (
                      <span className="flex items-center gap-1.5">
                        <StatusDot tone="green" pulse /> now
                      </span>
                    ) : (
                      ago(c.last_seen)
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        <p className="py-6 text-center text-[13px] text-zinc-500">Nobody has used WebDAV or the iPhone app in the last day.</p>
      )}
    </Modal>
  );
}
