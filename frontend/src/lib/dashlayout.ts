import { useSyncExternalStore } from "react";
import { useQuery, type QueryClient } from "@tanstack/react-query";
import { api } from "./api";

/** One Dashboard card: its id and width in columns of 12; once placed freely (after
 * Customize) also its column x, row y and height h, in rows of ROW_UNIT pixels. */
export type DashItem = { id: string; w: number; x?: number; y?: number; h?: number };
export type DashLayout = { items: DashItem[]; hidden: string[] };

/** Every card the Dashboard has, in the default order and width, with the name shown in menus. */
export const DASH_CARDS: { id: string; w: number; name: string }[] = [
  { id: "cpu", w: 3, name: "CPU" },
  { id: "mem", w: 3, name: "Memory" },
  { id: "net", w: 3, name: "Network" },
  { id: "disk", w: 3, name: "Disk activity" },
  { id: "storage", w: 8, name: "Storage" },
  { id: "system", w: 4, name: "System" },
  { id: "disks", w: 8, name: "Disks" },
  { id: "services", w: 4, name: "Services" },
  { id: "uploads", w: 4, name: "Phone uploads" },
];
export const DEFAULT_LAYOUT: DashLayout = { items: DASH_CARDS.map(({ id, w }) => ({ id, w })), hidden: [] };
export const cardName = (id: string) => DASH_CARDS.find((c) => c.id === id)?.name ?? id;

/** Free placement: rows of ROW_H pixels with GAP between cards, so one row step is ROW_UNIT. */
export const ROW_H = 8;
export const GAP = 16;
export const ROW_UNIT = ROW_H + GAP;
/** Placed freely (x, y and height saved for every card), not just ordered. */
export const isPlaced = (l: DashLayout) => l.items.length > 0 && l.items.every((i) => i.x != null && i.y != null && i.h != null);

/** A saved layout made whole: unknown cards dropped, cards added in a later Talon appended. */
function complete(saved: DashLayout | null): DashLayout {
  if (!saved?.items) return DEFAULT_LAYOUT;
  const known = new Set(DASH_CARDS.map((c) => c.id));
  const items = saved.items.filter((i) => known.has(i.id));
  const hidden = (saved.hidden ?? []).filter((h) => known.has(h) && !items.some((i) => i.id === h));
  for (const c of DASH_CARDS) if (!items.some((i) => i.id === c.id) && !hidden.includes(c.id)) items.push({ id: c.id, w: c.w });
  return { items, hidden };
}

/** The signed-in administrator's layout, kept on the NAS (so it follows them to every browser). */
export function useDashLayout() {
  const q = useQuery({
    queryKey: ["dash-layout"],
    queryFn: () => api.get<DashLayout | null>("/prefs/dashboard"),
    staleTime: Infinity,
  });
  const saved = q.data ?? null;
  return { layout: complete(saved), customized: saved != null, loaded: q.isSuccess };
}

export async function saveDashLayout(qc: QueryClient, layout: DashLayout | null) {
  qc.setQueryData(["dash-layout"], layout);
  await api.put("/prefs/dashboard", layout ?? { items: null });
}

/* ---------------------------------------------------------------- edit mode (shared with the menu) */
let editing = false;
const listeners = new Set<() => void>();
export function setDashEditing(on: boolean) {
  editing = on;
  listeners.forEach((l) => l());
}
export function useDashEditing() {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => editing,
  );
}
