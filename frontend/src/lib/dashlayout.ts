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

/** Shown at once; if the NAS does not take it, the layout goes back and the error is passed on. */
export async function saveDashLayout(qc: QueryClient, layout: DashLayout | null) {
  const before = qc.getQueryData(["dash-layout"]);
  qc.setQueryData(["dash-layout"], layout);
  try {
    await api.put("/prefs/dashboard", layout ?? { items: null });
  } catch (e) {
    qc.setQueryData(["dash-layout"], before);
    throw e;
  }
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

/* ---------------------------------------------------------------- Auto arrange (asked for from the menu) */
let arrangePending = false;
const arrangeListeners = new Set<() => void>();
const ping = () => arrangeListeners.forEach((l) => l());
/** The menu asks the Dashboard to arrange its cards (it may still be opening). */
export function requestArrange() {
  arrangePending = true;
  ping();
}
export function takeArrange() {
  arrangePending = false;
  ping();
}
export function useArrangeRequest() {
  return useSyncExternalStore(
    (l) => {
      arrangeListeners.add(l);
      return () => arrangeListeners.delete(l);
    },
    () => arrangePending,
  );
}

/** Cards by role: live tiles in a row on top, big cards in a wide column, the rest beside them. */
const TILES = ["cpu", "mem", "net", "disk"];
const WIDE = ["storage", "disks"];
const roleOf = (id: string): "tile" | "wide" | "narrow" => {
  if (TILES.includes(id)) return "tile";
  if (WIDE.includes(id)) return "wide";
  const w = DASH_CARDS.find((c) => c.id === id)?.w ?? 4;
  return w <= 3 ? "tile" : w >= 8 ? "wide" : "narrow";
};
/** The widths (in columns) a card may get from autoArrange, so its height can be measured at each. */
export function arrangeWidths(id: string, tiles: number): number[] {
  const r = roleOf(id);
  if (r === "tile") return [12 / Math.min(4, Math.max(1, tiles))];
  if (r === "wide") return [8, 12];
  return [4, 6, 8, 12];
}

/**
 * A tidy layout for the cards shown, in a logical order: the live tiles in one even row,
 * the big cards (Storage, Disks) in a wide column on the left and the others (System,
 * Services, Phone uploads) in a narrow column on the right. A card moves from the narrow
 * column to the bottom of the wide one when that balances them better, and the shorter
 * column's last card grows a little so both end on the same line. No gaps anywhere.
 * height(id, w) is the height in rows the card's content needs at w columns.
 */
export function autoArrange(ids: string[], height: (id: string, w: number) => number): DashItem[] {
  const order = [...ids].sort((a, b) => {
    const i = (x: string) => {
      const k = DASH_CARDS.findIndex((c) => c.id === x);
      return k < 0 ? 99 : k;
    };
    return i(a) - i(b);
  });
  const out: DashItem[] = [];
  let y = 0;
  const row = (list: string[]) => {
    const w = 12 / list.length;
    const h = Math.max(...list.map((id) => height(id, w)));
    list.forEach((id, j) => out.push({ id, w, x: j * w, y, h }));
    y += h;
  };
  const tiles = order.filter((id) => roleOf(id) === "tile");
  const wide = order.filter((id) => roleOf(id) === "wide");
  const narrow = order.filter((id) => roleOf(id) === "narrow");
  for (let i = 0; i < tiles.length; i += 4) row(tiles.slice(i, i + 4));
  if (wide.length && narrow.length) {
    const sum = (l: string[], w: number) => l.reduce((s, id) => s + height(id, w), 0);
    const main = [...wide];
    const side = [...narrow];
    let mainH = sum(main, 8);
    const moved: string[] = [];
    while (side.length > 1) {
      const last = side[side.length - 1];
      const sideH = sum(side, 4);
      if (Math.abs(sideH - height(last, 4) - (mainH + height(last, 8))) >= Math.abs(sideH - mainH)) break;
      side.pop();
      moved.unshift(last);
      mainH += height(last, 8);
    }
    const stack = (list: string[], x: number, w: number) => {
      let at = y;
      for (const id of list) {
        const h = height(id, w);
        out.push({ id, w, x, y: at, h });
        at += h;
      }
      return at;
    };
    const left = [...main, ...moved];
    const mainEnd = stack(left, 0, 8);
    const sideEnd = stack(side, 8, 4);
    const diff = mainEnd - sideEnd;
    const shorter = diff > 0 ? side : left;
    const last = out.find((o) => o.id === shorter[shorter.length - 1]);
    if (diff && last?.h != null && Math.abs(diff) <= Math.max(8, last.h)) last.h += Math.abs(diff);
    y = Math.max(mainEnd, sideEnd);
  } else {
    for (const id of wide) row([id]);
    for (let i = 0; i < narrow.length; i += 3) row(narrow.slice(i, i + 3));
  }
  return out;
}
