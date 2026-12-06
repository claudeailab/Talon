import { useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import ReactGridLayout, { verticalCompactor, type Compactor, type Layout, type LayoutItem } from "react-grid-layout";
import "react-grid-layout/css/styles.css";
import { LayoutDashboard, MoreHorizontal, Pencil, Plus, X } from "lucide-react";
import { cx } from "../lib/format";
import {
  arrangeWidths,
  autoArrange,
  cardName,
  DEFAULT_LAYOUT,
  GAP,
  isPlaced,
  ROW_H,
  ROW_UNIT,
  saveDashLayout,
  requestArrange,
  setDashEditing,
  takeArrange,
  useArrangeRequest,
  useDashLayout,
  type DashItem,
  type DashLayout,
} from "../lib/dashlayout";
import { navigate } from "../lib/router";
import { api } from "../lib/api";
import { Button, Menu, MenuItem, MenuSeparator, useToast } from "./ui";

/*
 * The Dashboard's cards. Until someone customizes it, the cards simply flow on a
 * 12-column grid with their natural height. Customize turns what is on screen into a free
 * grid: every card gets a column, a row, a width and a height of its own, so a card can be
 * put anywhere (gaps stay where you leave them), dragged, and resized from its right edge,
 * bottom edge or corner. While dragging, a highlighted box shows where the card will land
 * and the cards in the way glide aside. On narrow screens the cards stack in the same order.
 */

const COLS = 12;
/** height in rows for a card added back into a free layout */
const ADD_H: Record<string, number> = { cpu: 9, mem: 9, net: 9, disk: 9, storage: 15, system: 14, disks: 15, services: 15, uploads: 9 };

function useXl() {
  const q = () => matchMedia("(min-width: 1280px)").matches;
  const [xl, setXl] = useState(q);
  useEffect(() => {
    const on = () => setXl(q());
    window.addEventListener("resize", on);
    return () => window.removeEventListener("resize", on);
  }, []);
  return xl;
}

/**
 * The width of the cards' area. The area is a different element in each view (the fitted
 * cards, the free grid while editing), so it is measured on whichever element is attached
 * now, and again whenever it changes size (react-grid-layout's own hook keeps measuring the
 * first element only, and the cards were then laid out for a width that no longer applied).
 */
function useAreaWidth() {
  const [width, setWidth] = useState(0);
  const node = useRef<HTMLDivElement | null>(null);
  const watch = useRef<ResizeObserver | null>(null);
  const attach = useCallback((el: HTMLDivElement | null) => {
    watch.current?.disconnect();
    watch.current = null;
    node.current = el;
    if (!el) return;
    const measure = () => {
      const cs = getComputedStyle(el);
      const w = Math.round(el.clientWidth - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0));
      if (w > 0) setWidth((old) => (old === w ? old : w));
    };
    measure();
    watch.current = new ResizeObserver(measure);
    watch.current.observe(el);
  }, []);
  useEffect(() => () => watch.current?.disconnect(), []);
  return { width, containerRef: node, attach, mounted: width > 0 };
}

/** cards starting side by side whose heights differ by at most this much get the same height */
const EVEN_UP = 24;

type Spot = { left: number; top: number; width: number; height: number };

/**
 * A saved layout as shown (not while editing): each card keeps its column and width and
 * the order top to bottom, but is exactly as tall as its content, and the cards below move
 * up, so no card has empty space at its bottom. Cards that start side by side with nearly the
 * same height are evened up, so a row stays tidy.
 */
function fitLayout(items: DashItem[], content: Record<string, number>, width: number): { spots: Map<string, Spot>; height: number } {
  const col = (width - GAP * (COLS - 1)) / COLS;
  const order = [...items].sort((a, b) => (a.y ?? 0) - (b.y ?? 0) || (a.x ?? 0) - (b.x ?? 0));
  const natural = (it: DashItem) => content[it.id] ?? Math.max(48, (it.h ?? 10) * ROW_UNIT - GAP);
  const place = (heightOf: (it: DashItem) => number) => {
    const bottoms = new Array<number>(COLS).fill(0);
    const spots = new Map<string, Spot>();
    for (const it of order) {
      const x = Math.min(Math.max(it.x ?? 0, 0), COLS - 1);
      const w = Math.max(1, Math.min(it.w, COLS - x));
      let top = 0;
      for (let c = x; c < x + w; c++) top = Math.max(top, bottoms[c]);
      const height = heightOf(it);
      spots.set(it.id, { left: x * (col + GAP), top, width: w * col + (w - 1) * GAP, height });
      for (let c = x; c < x + w; c++) bottoms[c] = top + height + GAP;
    }
    return spots;
  };
  // evening up one row moves the cards below it, which can line up a new row: a few rounds
  let shown = new Map(order.map((it) => [it.id, natural(it)] as const));
  let spots = place((it) => shown.get(it.id)!);
  for (let round = 0; round < 4; round++) {
    const next = new Map<string, number>();
    for (const it of order) {
      const top = spots.get(it.id)!.top;
      const row = order.filter((o) => Math.abs(spots.get(o.id)!.top - top) < 1);
      const tallest = Math.max(...row.map(natural));
      next.set(it.id, tallest - natural(it) <= EVEN_UP ? tallest : natural(it));
    }
    const settled = order.every((it) => next.get(it.id) === shown.get(it.id));
    shown = next;
    spots = place((it) => shown.get(it.id)!);
    if (settled) break;
  }
  let height = 0;
  spots.forEach((p) => (height = Math.max(height, p.top + p.height)));
  return { spots, height };
}

/** The height of a card's content: its children (cards never stretch them) and its padding. */
function contentHeight(card: HTMLElement): number {
  const top = card.getBoundingClientRect().top;
  let bottom = 0;
  for (const c of Array.from(card.children)) bottom = Math.max(bottom, c.getBoundingClientRect().bottom - top);
  const cs = getComputedStyle(card);
  return Math.ceil(bottom + (parseFloat(cs.paddingBottom) || 0) + (parseFloat(cs.borderBottomWidth) || 0));
}

const bottomOf = (items: DashItem[]) => items.reduce((m, i) => Math.max(m, (i.y ?? 0) + (i.h ?? 0)), 0);

export function DashGrid({ cards, layout, editing }: { cards: Record<string, ReactNode | null>; layout: DashLayout; editing: boolean }) {
  const qc = useQueryClient();
  const toast = useToast();
  const save = (l: DashLayout) => void saveDashLayout(qc, l).catch((e: Error) => toast("error", `The layout could not be saved: ${e.message}`));
  const xl = useXl();
  const { width, containerRef, attach, mounted } = useAreaWidth();
  const flow = useRef<HTMLDivElement>(null);
  const els = useRef(new Map<string, HTMLDivElement>());
  const [draft, setDraft] = useState<DashLayout | null>(null);
  /** the draft as Customize started, so Done saves only a real change */
  const started = useRef<DashLayout | null>(null);
  const [adding, setAdding] = useState(false);
  const inner = useRef(new Map<string, HTMLDivElement>());
  // nothing moves by itself: the grid never pushes or packs cards; drops are resolved below
  const [compactor] = useState<Compactor>(() => ({ type: null, allowOverlap: true, compact: (l: Layout) => l }));
  /** while dragging: the card a drop would swap with, or that the spot is taken by several */
  const [hint, setHint] = useState<{ drag?: string; swap?: string; blocked?: boolean }>({});
  /** bumped to make the grid re-read the layout after a refused drop or resize */
  const [rev, setRev] = useState(0);
  const visible = (l: DashLayout) => l.items.filter((i) => cards[i.id] != null);

  // ---------------------------------------------------------------- Auto arrange
  // Every card is drawn once, out of sight, at each width it may get, to learn the height
  // its content needs; then autoArrange places them all and the cards glide there.
  const [arranging, setArranging] = useState<{ save: boolean; width: number } | null>(null);
  const probe = useRef<HTMLDivElement>(null);
  const want = useArrangeRequest();
  const startArrange = (save: boolean) => {
    const w = flow.current?.clientWidth || containerRef.current?.clientWidth || width;
    if (w > 0) setArranging({ save, width: w });
  };
  useEffect(() => {
    if (!want || arranging) return;
    takeArrange();
    startArrange(!editing);
  }, [want]);
  const arrangeIds = (editing && draft ? draft : layout).items.map((i) => i.id).filter((id) => cards[id] != null);
  const tileCount = arrangeIds.filter((id) => arrangeWidths(id, 4).length === 1).length;
  // the newest of these when the measuring is done (a card may have appeared meanwhile)
  const now = useRef({ arrangeIds, base: layout });
  now.current = { arrangeIds, base: editing && draft ? draft : layout };
  const colPx = (w: number) => (((arranging?.width ?? 0) - GAP * (COLS - 1)) / COLS) * w + GAP * (w - 1);
  useEffect(() => {
    if (!arranging) return;
    const t = setTimeout(() => {
      const hs = new Map<string, number>();
      probe.current?.querySelectorAll<HTMLElement>("[data-probe]").forEach((el) => {
        hs.set(el.dataset.probe!, Math.max(3, Math.ceil((el.getBoundingClientRect().height + GAP) / ROW_UNIT - 0.05)));
      });
      const { arrangeIds, base } = now.current;
      const ids = arrangeIds.filter((id) => [...hs.keys()].some((k) => k.startsWith(id + ":")));
      const placed = autoArrange(ids, (id, w) => hs.get(`${id}:${w}`) ?? ADD_H[id] ?? 10);
      let bottom = bottomOf(placed);
      const items = base.items.map((it) => {
        const p = placed.find((q) => q.id === it.id);
        if (p) return p;
        const h = it.h ?? ADD_H[it.id] ?? 10; // not shown now (e.g. Phone uploads while WebDAV is off): below the rest
        const out = { ...it, x: 0, y: bottom, h };
        bottom += h;
        return out;
      });
      const next = { items, hidden: base.hidden };
      if (arranging.save) save(next);
      else setDraft(next);
      setArranging(null);
    }, 400);
    return () => clearTimeout(t);
  }, [arranging]);
  const probeView = arranging && (
    <div ref={probe} aria-hidden className="pointer-events-none invisible fixed top-0 left-0 -z-10 overflow-hidden" style={{ width: arranging.width, height: 1 }}>
      {arrangeIds.flatMap((id) =>
        arrangeWidths(id, tileCount).map((w) => (
          <div key={`${id}:${w}`} data-probe={`${id}:${w}`} style={{ width: colPx(w) }}>
            {cards[id]}
          </div>
        )),
      )}
    </div>
  );

  /** A saved layout as shown now (cards as tall as their content), in rows of the free grid. */
  const asShown = (l: DashLayout): DashLayout => {
    if (!Object.keys(fit).length) return l;
    const order = [...l.items].sort((a, b) => (a.y ?? 0) - (b.y ?? 0) || (a.x ?? 0) - (b.x ?? 0));
    const bottoms = new Array<number>(COLS).fill(0);
    const rows = new Map<string, { y: number; h: number }>();
    for (const it of order) {
      if (cards[it.id] == null || it.x == null) continue;
      const x = Math.min(Math.max(it.x, 0), COLS - 1);
      const w = Math.max(1, Math.min(it.w, COLS - x));
      const px = fit[it.id];
      const h = px ? Math.max(3, Math.ceil((px + GAP) / ROW_UNIT - 0.05)) : (it.h ?? 10);
      let y = 0;
      for (let c = x; c < x + w; c++) y = Math.max(y, bottoms[c]);
      rows.set(it.id, { y, h });
      for (let c = x; c < x + w; c++) bottoms[c] = y + h;
    }
    return { ...l, items: l.items.map((it) => (rows.has(it.id) ? { ...it, ...rows.get(it.id)! } : it)) };
  };

  /** What is on screen now, as places on the free grid (so Customize starts from it). */
  const measure = (l: DashLayout): DashLayout => {
    const g = flow.current;
    if (!g) return l;
    const col = (g.clientWidth - GAP * (COLS - 1)) / COLS;
    const at = g.getBoundingClientRect();
    const items = l.items.map((it) => {
      const el = els.current.get(it.id);
      if (!el) return it;
      const r = el.getBoundingClientRect();     // relative to the cards' area, not the page
      const w = Math.max(2, Math.min(COLS, Math.round((r.width + GAP) / (col + GAP))));
      const x = Math.max(0, Math.min(COLS - w, Math.round((r.left - at.left) / (col + GAP))));
      return { ...it, x, w, y: Math.round((r.top - at.top) / ROW_UNIT), h: Math.max(3, Math.ceil((r.height + GAP) / ROW_UNIT - 0.05)) }; // up: a card always fits
    });
    let bottom = bottomOf(items);
    const placed = items.map((it) => {
      if (it.x != null && it.y != null && it.h != null) return it;
      const h = ADD_H[it.id] ?? 10;
      const out = { ...it, x: 0, y: bottom, h };
      bottom += h;
      return out;
    });
    // close the gaps that rounding leaves between rows, once, so it looks exactly as before
    const packed = verticalCompactor.compact(
      placed.map((i) => ({ i: i.id, x: i.x!, y: i.y!, w: i.w, h: i.h! })),
      COLS,
    );
    return { ...l, items: placed.map((i) => ({ ...i, y: packed.find((p) => p.i === i.id)?.y ?? i.y })) };
  };

  // Customize: a draft from what is shown; leaving edit mode drops it
  useLayoutEffect(() => {
    if (editing && !draft) {
      started.current = isPlaced(layout) ? asShown(layout) : measure(layout);
      setDraft(started.current);
    }
    if (!editing && draft) setDraft(null);
    setAdding(false);
  }, [editing]);

  const toRgl = (l: DashLayout): Layout =>
    visible(l).map((i) => ({ i: i.id, x: i.x ?? 0, y: i.y ?? 0, w: i.w, h: i.h ?? 10, minW: 2, minH: 3 }));

  // Only the card you touch moves. Dropped on empty space: it goes there. Dropped on one
  // card: the two swap places. Dropped on several cards (or a resize into another card):
  // refused, the card goes back. Nothing else is ever pushed around.
  type Box = { x: number; y: number; w: number; h: number };
  const overlap = (a: Box, b: Box) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
  const boxOf = (i: DashItem): Box => ({ x: i.x ?? 0, y: i.y ?? 0, w: i.w, h: i.h ?? 10 });
  const othersOf = (id: string) => (draft ? visible(draft).filter((i) => i.id !== id) : []);
  const hitsAt = (id: string, b: Box) => othersOf(id).filter((o) => overlap(b, boxOf(o)));
  const refuse = () => setRev((r) => r + 1);
  const setBox = (d: DashLayout, id: string, b: Box): DashLayout => ({ ...d, items: d.items.map((i) => (i.id === id ? { ...i, ...b } : i)) });

  const onDrag = (_l: Layout, _o: LayoutItem | null, n: LayoutItem | null) => {
    if (!n) return;
    const hits = hitsAt(n.i, n);
    const next: { drag?: string; swap?: string; blocked?: boolean } = { drag: n.i, swap: hits.length === 1 ? hits[0].id : undefined, blocked: hits.length > 1 };
    if (next.drag !== hint.drag || next.swap !== hint.swap || !!next.blocked !== !!hint.blocked) setHint(next);
  };
  const onDragStop = (_l: Layout, o: LayoutItem | null, n: LayoutItem | null) => {
    setHint({});
    if (!o || !n || !draft) return;
    const me = { x: n.x, y: n.y, w: n.w, h: n.h };
    const hits = hitsAt(n.i, me);
    if (!hits.length) return setDraft(setBox(draft, n.i, me));
    if (hits.length === 1) {
      const other = hits[0];
      const ob = boxOf(other);
      const a: Box = { x: Math.min(ob.x, COLS - o.w), y: ob.y, w: o.w, h: o.h };            // into its place
      const b: Box = { x: Math.min(o.x, COLS - ob.w), y: o.y, w: ob.w, h: ob.h };           // it takes ours
      const rest = othersOf(n.i).filter((i) => i.id !== other.id).map(boxOf);
      if (!overlap(a, b) && !rest.some((r) => overlap(r, a) || overlap(r, b))) {
        return setDraft(setBox(setBox(draft, n.i, a), other.id, b));
      }
    }
    refuse();
  };
  const onResizeStop = (_l: Layout, o: LayoutItem | null, n: LayoutItem | null) => {
    if (!o || !n || !draft) return;
    const me = { x: n.x, y: n.y, w: n.w, h: n.h };
    if (hitsAt(n.i, me).length) return refuse();
    setDraft(setBox(draft, n.i, me));
  };

  const hide = (id: string) => setDraft((d) => d && { items: d.items.filter((i) => i.id !== id), hidden: [...d.hidden, id] });
  const unhide = (id: string) => {
    setDraft((d) => {
      if (!d) return d;
      const w = DEFAULT_LAYOUT.items.find((i) => i.id === id)?.w ?? 4;
      return { items: [...d.items, { id, w, x: 0, y: bottomOf(d.items), h: ADD_H[id] ?? 10 }], hidden: d.hidden.filter((h) => h !== id) };
    });
    setAdding(false);
  };
  const done = () => {
    if (draft && JSON.stringify(draft) !== JSON.stringify(started.current)) save(draft);
    setDashEditing(false);
  };
  useEffect(() => {
    if (!editing) return;
    const key = (e: KeyboardEvent) => e.key === "Escape" && !document.querySelector(".react-draggable-dragging") && setDashEditing(false);
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [editing]);

  // One-time repair (Talon 1.0.241 grew cards in a loop): a card far taller than its
  // content goes back to its content's height and the rows close up again. Runs once per
  // browser; it never grows anything, so it cannot run away.
  const showingPlaced = !editing && xl && isPlaced(layout);
  /** each shown card's content height in pixels (follows the content as it changes) */
  const [fit, setFit] = useState<Record<string, number>>({});
  useEffect(() => {
    if (!showingPlaced) return;
    const read = () => {
      const next: Record<string, number> = {};
      inner.current.forEach((el, id) => {
        const card = el.firstElementChild as HTMLElement | null;
        if (card) next[id] = contentHeight(card);
      });
      setFit((old) => {
        const keys = Object.keys(next);
        const same = keys.length === Object.keys(old).length && keys.every((k) => Math.abs((old[k] ?? -1) - next[k]) < 1);
        return same ? old : next;
      });
    };
    const sizes = new ResizeObserver(read);
    const watch = () => {
      sizes.disconnect();
      inner.current.forEach((el) => {
        const card = el.firstElementChild;
        if (card) for (const c of Array.from(card.children)) sizes.observe(c);
      });
    };
    // content that appears or goes (a new upload, a volume) changes which elements to watch
    const changes = new MutationObserver(() => {
      watch();
      read();
    });
    inner.current.forEach((el) => changes.observe(el, { childList: true, subtree: true }));
    watch();
    read();
    return () => {
      sizes.disconnect();
      changes.disconnect();
    };
  }, [showingPlaced, layout, width, mounted]);
  useEffect(() => {
    if (!showingPlaced || localStorage.getItem("talon-dash-fix-241")) return;
    const t = setTimeout(() => {
      localStorage.setItem("talon-dash-fix-241", "1");
      let changed = false;
      const items = layout.items.map((it) => {
        const card = inner.current.get(it.id)?.firstElementChild as HTMLElement | null;
        if (!card || it.h == null) return it;
        const top = card.getBoundingClientRect().top;
        let bottom = 0;
        for (const c of Array.from(card.children)) bottom = Math.max(bottom, c.getBoundingClientRect().bottom - top);
        bottom += parseFloat(getComputedStyle(card).paddingBottom) || 0;
        const fit = Math.max(3, Math.ceil((bottom + GAP) / ROW_UNIT - 0.05));
        if (it.h <= fit * 1.6 + 2) return it;
        changed = true;
        return { ...it, h: fit };
      });
      if (!changed) return;
      const packed = verticalCompactor.compact(items.map((i) => ({ i: i.id, x: i.x!, y: i.y!, w: i.w, h: i.h! })), COLS);
      saveDashLayout(qc, { ...layout, items: items.map((i) => ({ ...i, y: packed.find((p) => p.i === i.id)?.y ?? i.y })) }).catch(() => {}); // tried again next time
    }, 1200);
    return () => clearTimeout(t);
  }, [showingPlaced, layout, width]);

  // ---------------------------------------------------------------- a saved layout, shown: every card as tall as its content
  if (showingPlaced) {
    const { spots, height } = fitLayout(visible(layout), fit, width);
    return (
      <>
        <div ref={attach} className="dashgrid relative w-full" style={{ height }}>
          {mounted &&
            visible(layout).map((it) => {
              const p = spots.get(it.id)!;
              return (
                <div key={it.id} className="absolute" style={{ left: p.left, top: p.top, width: p.width, height: p.height }}>
                  <div
                    ref={(el) => {
                      if (el) inner.current.set(it.id, el);
                      else inner.current.delete(it.id);
                    }}
                    className="h-full [&>*]:h-full"
                  >
                    {cards[it.id]}
                  </div>
                </div>
              );
            })}
        </div>
        {probeView}
      </>
    );
  }

  // ---------------------------------------------------------------- free grid (editing)
  const free = editing ? draft : null;
  if (free) {
    const col = (width - GAP * (COLS - 1)) / COLS;
    const guides = editing
      ? {
          backgroundImage: `repeating-linear-gradient(to right, rgb(99 102 241 / .07) 0 ${col}px, transparent ${col}px ${col + GAP}px)`,
          minHeight: (bottomOf(visible(free)) + 12) * ROW_UNIT,
        }
      : undefined;
    return (
      <>
        <div ref={attach} className={cx("dashgrid -mx-0.5 rounded-2xl", editing && "editing", hint.blocked && "blocked")} style={guides}>
          {mounted && (
            <ReactGridLayout
              key={rev}
              width={width}
              layout={toRgl(free)}
              gridConfig={{ cols: COLS, rowHeight: ROW_H, margin: [GAP, GAP], containerPadding: [0, 0] }}
              dragConfig={{ enabled: editing, cancel: "[data-nodrag]", threshold: 4 }}
              resizeConfig={{ enabled: editing, handles: ["e"] }}
              compactor={compactor}
              onDrag={onDrag}
              onDragStop={onDragStop}
              onResizeStop={onResizeStop}
            >
              {visible(free).map((it) => (
                <div key={it.id} className={cx("group/card relative", editing && "cursor-grab select-none active:cursor-grabbing")}>
                  <div
                    ref={(el) => {
                      if (el) inner.current.set(it.id, el);
                      else inner.current.delete(it.id);
                    }}
                    className={cx(
                      // a scrollbar only when the content really does not fit, and only on hover
                      "h-full [&>*]:h-full [&>*]:overflow-hidden [&>*]:[scrollbar-width:thin] hover:[&>*]:overflow-y-auto",
                      editing && "pointer-events-none rounded-2xl outline-[1.5px] -outline-offset-1 outline-brand-400/50 outline-dashed",
                    )}
                  >
                    {cards[it.id]}
                  </div>
                  {hint.drag === it.id && (hint.swap || hint.blocked) && (
                    <div className="pointer-events-none absolute inset-x-0 bottom-3 z-20 flex justify-center">
                      <span className={cx("rounded-full px-3 py-1 text-[12px] font-semibold text-white shadow-lg", hint.blocked ? "bg-rose-600" : "bg-brand-600")}>
                        {hint.blocked ? "Too many cards here" : `Swap with ${cardName(hint.swap!)}`}
                      </span>
                    </div>
                  )}
                  {hint.swap === it.id && (
                    <div className="pointer-events-none absolute inset-0 z-10 flex items-center justify-center rounded-2xl bg-brand-500/10 ring-2 ring-brand-500">
                      <span className="rounded-full bg-brand-600 px-3 py-1 text-[12px] font-semibold text-white shadow">Swap</span>
                    </div>
                  )}
                  {editing && (
                    <button
                      data-nodrag
                      type="button"
                      aria-label={`Hide ${cardName(it.id)}`}
                      title="Hide"
                      onClick={() => hide(it.id)}
                      className="absolute -top-2 -right-2 z-10 flex size-6 items-center justify-center rounded-full bg-white text-zinc-500 shadow-md ring-1 ring-zinc-200 transition hover:scale-110 hover:text-rose-500 dark:bg-zinc-700 dark:text-zinc-200 dark:ring-white/10"
                    >
                      <X className="size-3" />
                    </button>
                  )}
                </div>
              ))}
            </ReactGridLayout>
          )}
        </div>
        {probeView}
        {editing && (
          <EditBar xl={xl} hidden={free.hidden.filter((h) => cards[h] != null)} adding={adding} setAdding={setAdding} onAdd={unhide} onArrange={() => startArrange(false)} arranging={!!arranging} onDone={done} />
        )}
      </>
    );
  }

  // ---------------------------------------------------------------- flowing cards (default, and narrow screens)
  const order = isPlaced(layout) ? [...visible(layout)].sort((a, b) => (a.y ?? 0) - (b.y ?? 0) || (a.x ?? 0) - (b.x ?? 0)) : visible(layout);
  const span = (w: number) => (xl ? w : w <= 6 ? 6 : 12);
  return (
    <>
    {probeView}
    <div ref={flow} className="grid grid-cols-1 items-start gap-4 sm:grid-cols-12">
      {order.map((it) => (
        <div
          key={it.id}
          ref={(el) => {
            if (el) els.current.set(it.id, el);
            else els.current.delete(it.id);
          }}
          className="min-w-0 sm:[grid-column:span_var(--span)/span_var(--span)]"
          style={{ "--span": span(it.w) } as React.CSSProperties}
        >
          {cards[it.id]}
        </div>
      ))}
    </div>
    </>
  );
}

function EditBar({
  xl,
  hidden,
  adding,
  setAdding,
  onAdd,
  onArrange,
  arranging,
  onDone,
}: {
  xl: boolean;
  hidden: string[];
  adding: boolean;
  setAdding: (f: (v: boolean) => boolean) => void;
  onAdd: (id: string) => void;
  onArrange: () => void;
  arranging: boolean;
  onDone: () => void;
}) {
  return (
    <div className="fixed bottom-5 left-1/2 z-40 flex -translate-x-1/2 items-center gap-2 rounded-2xl border border-zinc-200 bg-white/90 p-2 shadow-2xl backdrop-blur-md dark:border-white/10 dark:bg-zinc-900/90">
      <span className="hidden px-2 text-[12.5px] text-zinc-500 md:inline">
        {xl ? "Drag a card anywhere · drag its right edge to resize" : "Customize works on wide screens"}
      </span>
      {hidden.length > 0 && (
        <div className="relative">
          <Button size="sm" variant="secondary" icon={<Plus className="size-3.5" />} onClick={() => setAdding((v) => !v)}>
            Add card
          </Button>
          {adding && (
            <div className="absolute bottom-11 left-0 w-56 rounded-xl border border-zinc-200 bg-white p-1.5 shadow-xl dark:border-white/10 dark:bg-zinc-900">
              {hidden.map((h) => (
                <button key={h} type="button" onClick={() => onAdd(h)} className="flex w-full items-center gap-2 rounded-lg px-2.5 py-2 text-left text-[13px] hover:bg-zinc-100 dark:hover:bg-white/5">
                  <Plus className="size-3.5 text-brand-500" /> {cardName(h)}
                </button>
              ))}
            </div>
          )}
        </div>
      )}
      <Button size="sm" variant="ghost" icon={<LayoutDashboard className="size-3.5" />} onClick={onArrange} disabled={arranging || !xl}>
        Auto arrange
      </Button>
      <Button size="sm" variant="ghost" onClick={() => setDashEditing(false)}>
        Cancel
      </Button>
      <Button size="sm" variant="primary" onClick={onDone}>
        Done
      </Button>
    </div>
  );
}

/** Sidebar → Dashboard ···: customize, bring back a hidden card, auto arrange. */
export function DashMenu({ onPick }: { onPick?: () => void }) {
  const qc = useQueryClient();
  const toast = useToast();
  const { layout } = useDashLayout();
  // Customize places cards on the wide grid; on a narrower window the cards are stacked
  const xl = useXl();
  // the Phone uploads card is only there while WebDAV is on
  const dav = useQuery({ queryKey: ["webdav-connections"], queryFn: () => api.get<{ enabled: boolean }>("/webdav/connections"), staleTime: 30_000 });
  const go = (fn: () => void) => {
    onPick?.();
    fn();
  };
  const addBack = (h: string) => {
    const w = DEFAULT_LAYOUT.items.find((i) => i.id === h)?.w ?? 4;
    const item: DashItem = isPlaced(layout) ? { id: h, w, x: 0, y: bottomOf(layout.items), h: ADD_H[h] ?? 10 } : { id: h, w };
    saveDashLayout(qc, { items: [...layout.items, item], hidden: layout.hidden.filter((x) => x !== h) }).catch((e: Error) => toast("error", `The layout could not be saved: ${e.message}`));
  };
  return (
    <Menu
      align="left"
      trigger={
        <button
          type="button"
          aria-label="Dashboard options"
          className="flex size-6 items-center justify-center rounded-md text-zinc-400 transition hover:bg-zinc-200/70 hover:text-zinc-700 dark:hover:bg-white/10 dark:hover:text-zinc-200"
        >
          <MoreHorizontal className="size-4" />
        </button>
      }
    >
      <MenuItem
        icon={<Pencil className="size-4" />}
        disabled={!xl}
        hint={xl ? undefined : "wider window"}
        onClick={() =>
          go(() => {
            navigate("/");
            setDashEditing(true);
          })
        }
      >
        Customize dashboard
      </MenuItem>
      {layout.hidden.map((h) => (
        <MenuItem
          key={h}
          icon={<Plus className="size-4" />}
          hint={h === "uploads" && dav.data && !dav.data.enabled ? "WebDAV is off" : "hidden"}
          disabled={h === "uploads" && !!dav.data && !dav.data.enabled}
          onClick={() => go(() => addBack(h))}
        >
          Add {cardName(h)}
        </MenuItem>
      ))}
      <MenuSeparator />
      <MenuItem
        icon={<LayoutDashboard className="size-4" />}
        onClick={() =>
          go(() => {
            navigate("/");
            requestArrange();
          })
        }
      >
        Auto arrange
      </MenuItem>
    </Menu>
  );
}
