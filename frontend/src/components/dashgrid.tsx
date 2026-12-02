import { useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { MoreHorizontal, Pencil, Plus, RotateCcw, X } from "lucide-react";
import { cx } from "../lib/format";
import { cardName, DEFAULT_LAYOUT, saveDashLayout, setDashEditing, useDashLayout, type DashItem, type DashLayout } from "../lib/dashlayout";
import { navigate } from "../lib/router";
import { Button, Menu, MenuItem, MenuSeparator } from "./ui";

/*
 * The Dashboard's cards on a 12-column grid. Normally just the cards; in edit mode
 * (Dashboard ··· → Customize dashboard) every card can be dragged to a new place and
 * resized from its corner, snapping to the columns. Cards keep their natural height.
 *
 * Smoothness: the dragged card is a copy that follows the pointer with a GPU transform
 * (no React render per pointer move); when the order or a width changes, every card that
 * moved glides from its old place to the new one (FLIP), and on drop the copy glides into
 * its slot. Positions use offsetLeft/Top, which ignore running animations, so a card that
 * is still gliding never confuses where the pointer is.
 */

const GAP = 16; // gap-4
const MIN_W = 3;
const EASE = "cubic-bezier(.2,.8,.2,1)";

type Box = { x: number; y: number; w: number; h: number };

function useWide() {
  const q = () => ({ xl: matchMedia("(min-width: 1280px)").matches, sm: matchMedia("(min-width: 640px)").matches });
  const [m, setM] = useState(q);
  useEffect(() => {
    const on = () => setM(q());
    window.addEventListener("resize", on);
    return () => window.removeEventListener("resize", on);
  }, []);
  return m;
}

export function DashGrid({ cards, layout, editing }: { cards: Record<string, ReactNode | null>; layout: DashLayout; editing: boolean }) {
  const qc = useQueryClient();
  const wide = useWide();
  const [draft, setDraft] = useState<DashLayout>(layout);
  const [drag, setDrag] = useState<{ id: string; w: number; h: number } | null>(null);
  const [resizing, setResizing] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const grid = useRef<HTMLDivElement>(null);
  const els = useRef(new Map<string, HTMLDivElement>());
  const ghost = useRef<HTMLDivElement>(null);
  const before = useRef<Map<string, Box> | null>(null);

  // outside edit mode the saved layout is shown; entering edit mode starts a draft from it
  useEffect(() => {
    if (!editing) setDraft(layout);
  }, [layout, editing]);
  const shown = editing ? draft : layout;
  const items = shown.items.filter((i) => cards[i.id] != null);

  const span = (w: number) => (wide.xl ? w : wide.sm ? (w <= 6 ? 6 : 12) : 12);
  const boxes = () => {
    const m = new Map<string, Box>();
    els.current.forEach((el, id) => m.set(id, { x: el.offsetLeft, y: el.offsetTop, w: el.offsetWidth, h: el.offsetHeight }));
    return m;
  };

  /** Change the draft; the cards that move glide to their new place. */
  const change = useCallback((fn: (d: DashLayout) => DashLayout) => {
    before.current = boxes();
    setDraft(fn);
  }, []);

  useLayoutEffect(() => {
    const prev = before.current;
    before.current = null;
    if (!prev) return;
    els.current.forEach((el, id) => {
      const a = prev.get(id);
      if (!a) {
        el.animate([{ opacity: 0, transform: "scale(.96)" }, { opacity: 1, transform: "none" }], { duration: 260, easing: EASE });
        return;
      }
      const dx = a.x - el.offsetLeft;
      const dy = a.y - el.offsetTop;
      const resized = Math.abs(a.w - el.offsetWidth) > 1;
      if (!dx && !dy && !resized) return;
      const from: Keyframe = { transform: `translate(${dx}px, ${dy}px)` };
      const to: Keyframe = { transform: "none" };
      if (resized) {
        from.width = `${a.w}px`;
        to.width = `${el.offsetWidth}px`;
      }
      el.animate([from, to], { duration: 240, easing: EASE });
    });
  });

  // ---------------------------------------------------------------- drag to move
  const startDrag = (e: React.PointerEvent, id: string) => {
    if (!editing || e.button !== 0 || (e.target as HTMLElement).closest("[data-nodrag]")) return;
    const el = els.current.get(id);
    const g = grid.current;
    if (!el || !g) return;
    e.preventDefault();
    const r = el.getBoundingClientRect();
    const grab = { x: e.clientX - r.left, y: e.clientY - r.top };
    const start = { x: e.clientX, y: e.clientY };
    const order0 = draft.items;
    let moving = false;
    let px = e.clientX;
    let py = e.clientY;
    let frame = 0;
    let lastSwap = 0;

    const place = () => {
      const gh = ghost.current;
      if (gh) gh.style.transform = `translate(${px - grab.x}px, ${py - grab.y}px) scale(1.03) rotate(-0.6deg)`;
    };
    const tick = () => {
      frame = 0;
      place();
      // scroll near the top or bottom edge
      if (py < 70) window.scrollBy(0, -12);
      else if (py > innerHeight - 70) window.scrollBy(0, 12);
      // which card is under the pointer (in grid coordinates, ignoring running animations)
      const gr = g.getBoundingClientRect();
      const gx = px - gr.left;
      const gy = py - gr.top;
      if (performance.now() - lastSwap < 160) return;
      for (const [other, el2] of els.current) {
        if (other === id) continue;
        const b = { x: el2.offsetLeft, y: el2.offsetTop, w: el2.offsetWidth, h: el2.offsetHeight };
        if (gx < b.x || gx > b.x + b.w || gy < b.y || gy > b.y + b.h) continue;
        const after = gx > b.x + b.w / 2;
        setDraft((d) => {
          const list = d.items.filter((i) => i.id !== id);
          const me = d.items.find((i) => i.id === id)!;
          const at = list.findIndex((i) => i.id === other) + (after ? 1 : 0);
          const next = [...list.slice(0, at), me, ...list.slice(at)];
          if (next.every((i, k) => i.id === d.items[k].id)) return d;
          before.current = boxes();
          lastSwap = performance.now();
          return { ...d, items: next };
        });
        break;
      }
    };
    const move = (ev: PointerEvent) => {
      px = ev.clientX;
      py = ev.clientY;
      if (!moving) {
        if (Math.hypot(px - start.x, py - start.y) < 4) return;
        moving = true;
        setDrag({ id, w: r.width, h: r.height });
        document.body.style.cursor = "grabbing";
      }
      if (!frame) frame = requestAnimationFrame(tick);
    };
    const end = (cancel: boolean) => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      window.removeEventListener("pointercancel", up);
      window.removeEventListener("keydown", key);
      cancelAnimationFrame(frame);
      document.body.style.cursor = "";
      if (!moving) return;
      if (cancel) change((d) => ({ ...d, items: order0 }));
      // the copy glides into the card's slot, then the card shows again
      requestAnimationFrame(() => {
        const slot = els.current.get(id)?.getBoundingClientRect();
        const gh = ghost.current;
        if (!slot || !gh) return setDrag(null);
        const a = gh.animate(
          [{ transform: gh.style.transform }, { transform: `translate(${slot.left}px, ${slot.top}px) scale(1) rotate(0deg)` }],
          { duration: 220, easing: EASE, fill: "forwards" },
        );
        a.onfinish = () => setDrag(null);
      });
    };
    const up = () => end(false);
    const key = (ev: KeyboardEvent) => ev.key === "Escape" && end(true);
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
    window.addEventListener("pointercancel", up);
    window.addEventListener("keydown", key);
  };

  // position the copy at once when it appears (before the first pointer move paints)
  useLayoutEffect(() => {
    if (!drag || !ghost.current) return;
    const el = els.current.get(drag.id);
    if (el && !ghost.current.style.transform) {
      const r = el.getBoundingClientRect();
      ghost.current.style.transform = `translate(${r.left}px, ${r.top}px)`;
    }
  }, [drag]);

  // ---------------------------------------------------------------- resize from the corner
  const startResize = (e: React.PointerEvent, item: DashItem) => {
    e.preventDefault();
    e.stopPropagation();
    const el = els.current.get(item.id);
    const g = grid.current;
    if (!el || !g) return;
    const col = (g.clientWidth - GAP * 11) / 12;
    const left = el.getBoundingClientRect().left;
    const right = g.getBoundingClientRect().right;
    const reach = Math.round((right - left + GAP) / (col + GAP)); // the columns left in its row
    let last = item.w;
    setResizing(item.id);
    document.body.style.cursor = "nwse-resize";
    const move = (ev: PointerEvent) => {
      let w = Math.max(MIN_W, Math.min(12, Math.round((ev.clientX - left + GAP) / (col + GAP))));
      if (w >= reach && ev.clientX > right - 6) w = 12; // pulled past the edge: full width, on a row of its own
      if (w === last) return;
      last = w;
      change((d) => ({ ...d, items: d.items.map((i) => (i.id === item.id ? { ...i, w } : i)) }));
    };
    const up = () => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      document.body.style.cursor = "";
      setResizing(null);
    };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
  };

  // ---------------------------------------------------------------- edit actions
  const hide = (id: string) => change((d) => ({ items: d.items.filter((i) => i.id !== id), hidden: [...d.hidden, id] }));
  const unhide = (id: string) => {
    const w = DEFAULT_LAYOUT.items.find((i) => i.id === id)?.w ?? 4;
    change((d) => ({ items: [...d.items, { id, w }], hidden: d.hidden.filter((h) => h !== id) }));
    setAdding(false);
  };
  const done = () => {
    void saveDashLayout(qc, draft);
    setDashEditing(false);
  };
  const cancel = () => {
    setDraft(layout);
    setDashEditing(false);
  };
  useEffect(() => {
    if (!editing) return;
    const key = (e: KeyboardEvent) => e.key === "Escape" && !drag && !adding && cancel();
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  });

  const hiddenNow = shown.hidden.filter((h) => cards[h] != null);
  const dragged = drag ? items.find((i) => i.id === drag.id) : null;

  return (
    <>
      <div ref={grid} className="relative grid grid-cols-12 items-start gap-4">
        {items.map((it) => {
          const isDrag = drag?.id === it.id;
          return (
            <div
              key={it.id}
              ref={(el) => {
                if (el) els.current.set(it.id, el);
                else els.current.delete(it.id);
              }}
              style={{ gridColumn: `span ${span(it.w)} / span ${span(it.w)}` }}
              onPointerDown={(e) => startDrag(e, it.id)}
              className={cx(
                "relative min-w-0",
                editing && "cursor-grab touch-none select-none",
                editing && !isDrag && "rounded-2xl outline-[1.5px] -outline-offset-1 outline-brand-400/50 outline-dashed",
                resizing === it.id && "outline-brand-500 outline-solid",
              )}
            >
              {isDrag ? (
                <div className="rounded-2xl border-2 border-dashed border-brand-400/70 bg-brand-500/[0.06]" style={{ height: drag.h }} />
              ) : (
                <>
                  <div className={cx(editing && "pointer-events-none")}>{cards[it.id]}</div>
                  {editing && (
                    <>
                      <span className="pointer-events-none absolute top-2 left-1/2 h-1 w-9 -translate-x-1/2 rounded-full bg-zinc-300 dark:bg-white/15" />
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
                      <span
                        data-nodrag
                        role="separator"
                        aria-label={`Resize ${cardName(it.id)}`}
                        onPointerDown={(e) => startResize(e, it)}
                        className="absolute right-1 bottom-1 size-5 cursor-nwse-resize touch-none"
                      >
                        <span className="absolute right-1 bottom-1 size-2.5 rounded-br-[5px] border-r-[2.5px] border-b-[2.5px] border-brand-500" />
                      </span>
                      {resizing === it.id && (
                        <span className="pointer-events-none absolute right-3 bottom-7 rounded-md bg-zinc-900 px-2 py-0.5 text-[11px] font-medium text-white tabular dark:bg-zinc-700">
                          {it.w} of 12 columns
                        </span>
                      )}
                    </>
                  )}
                </>
              )}
            </div>
          );
        })}
      </div>

      {/* the card being dragged follows the pointer */}
      {drag && dragged && (
        <div
          ref={ghost}
          className="pointer-events-none fixed top-0 left-0 z-50 rounded-2xl shadow-[0_30px_60px_-12px_rgba(0,0,0,.45)] ring-[1.5px] ring-brand-400 will-change-transform"
          style={{ width: drag.w }}
        >
          {cards[dragged.id]}
        </div>
      )}

      {editing && (
        <div className="fixed bottom-5 left-1/2 z-40 flex -translate-x-1/2 items-center gap-2 rounded-2xl border border-zinc-200 bg-white/90 p-2 shadow-2xl backdrop-blur-md dark:border-white/10 dark:bg-zinc-900/90">
          <span className="hidden px-2 text-[12.5px] text-zinc-500 md:inline">
            {wide.xl ? "Drag to move · drag the corner to resize" : "Drag to move · widths apply on wide screens"}
          </span>
          {hiddenNow.length > 0 && (
            <div className="relative">
              <Button size="sm" variant="secondary" icon={<Plus className="size-3.5" />} onClick={() => setAdding((v) => !v)}>
                Add card
              </Button>
              {adding && (
                <div className="absolute bottom-11 left-0 w-56 rounded-xl border border-zinc-200 bg-white p-1.5 shadow-xl dark:border-white/10 dark:bg-zinc-900">
                  {hiddenNow.map((h) => (
                    <button key={h} type="button" onClick={() => unhide(h)} className="flex w-full items-center gap-2 rounded-lg px-2.5 py-2 text-left text-[13px] hover:bg-zinc-100 dark:hover:bg-white/5">
                      <Plus className="size-3.5 text-brand-500" /> {cardName(h)}
                    </button>
                  ))}
                </div>
              )}
            </div>
          )}
          <Button size="sm" variant="ghost" icon={<RotateCcw className="size-3.5" />} onClick={() => change(() => DEFAULT_LAYOUT)}>
            Reset
          </Button>
          <Button size="sm" variant="ghost" onClick={cancel}>
            Cancel
          </Button>
          <Button size="sm" variant="primary" onClick={done}>
            Done
          </Button>
        </div>
      )}
    </>
  );
}

/** Sidebar → Dashboard ···: customize, bring back a hidden card, reset. */
export function DashMenu({ onPick }: { onPick?: () => void }) {
  const qc = useQueryClient();
  const { layout, customized } = useDashLayout();
  const go = (fn: () => void) => {
    onPick?.();
    fn();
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
          hint="hidden"
          onClick={() =>
            go(() => {
              const w = DEFAULT_LAYOUT.items.find((i) => i.id === h)?.w ?? 4;
              void saveDashLayout(qc, { items: [...layout.items, { id: h, w }], hidden: layout.hidden.filter((x) => x !== h) });
            })
          }
        >
          Add {cardName(h)}
        </MenuItem>
      ))}
      <MenuSeparator />
      <MenuItem
        icon={<RotateCcw className="size-4" />}
        disabled={!customized}
        onClick={() =>
          go(() => {
            setDashEditing(false);
            void saveDashLayout(qc, null);
          })
        }
      >
        Reset to default
      </MenuItem>
    </Menu>
  );
}
