"""Everything Talon runs by itself, in one place: what is planned (Talon and system updates,
backups, OneDrive, virus scans, scripts), what runs now, and what could go wrong when two of
them meet. One set of rules decides how they give way to each other:

- wait:          restarts and updates start only when no backup, scan, script or other
                 installer is running (up to WAIT_HOURS after their time, then the next night)
- one_installer: Talon and system updates never install at the same time
- catch_up:      a backup or scan missed while the NAS was off or restarting runs when it is back
- apart:         backups, full OneDrive checks and virus scans wait for each other
- email:         an email in the evening when tonight's plan has something that could go wrong

OneDrive runs are not waited for: they carry on by themselves after a restart."""
import datetime
import threading
import time
from typing import Dict, List, Optional, Tuple

from .scheduler import next_run, schedule_label
from .util import UserError

RULE_DEFAULTS = {"wait": True, "one_installer": True, "catch_up": True, "apart": False, "email": True}
WAIT_HOURS = 3            # how long a restart or update waits for running jobs before the next night
CATCH_UP_HOURS = 12       # a missed backup or scan still starts this long after its time
EMAIL_HOUR = 18           # the evening email about tonight
HEAVY = ("backup", "antivirus", "onedrive_full")

# how long a job takes when Talon has not seen it run yet (seconds)
GUESS = {"talon_update": 5 * 60, "os_update": 15 * 60, "backup": 30 * 60, "onedrive": 10 * 60,
         "onedrive_full": 30 * 60, "antivirus": 60 * 60, "script": 5 * 60, "system": 2 * 60}

LANES = [("talon_update", "Talon update"), ("os_update", "System updates"), ("backup", "Backup"),
         ("onedrive", "OneDrive"), ("antivirus", "Antivirus"), ("script", "Scripts"), ("system", "System")]


def last_occurrence(hhmm: str, now: float, weekday: Optional[int] = None) -> float:
    """The latest hh:mm (on that weekday, 0 = Monday, when given) at or before now."""
    h, m = (int(x) for x in hhmm.split(":"))
    d = datetime.datetime.fromtimestamp(now).replace(hour=h, minute=m, second=0, microsecond=0)
    for _ in range(8):
        if d.timestamp() <= now and (weekday is None or d.weekday() == weekday):
            return d.timestamp()
        d -= datetime.timedelta(days=1)
    return d.timestamp()


def occurrences(hhmm: str, start: float, end: float, weekday: Optional[int] = None) -> List[float]:
    """Every hh:mm (on that weekday when given) from start up to end."""
    h, m = (int(x) for x in hhmm.split(":"))
    d = datetime.datetime.fromtimestamp(start).replace(hour=h, minute=m, second=0, microsecond=0)
    if d.timestamp() < start:
        d += datetime.timedelta(days=1)
    out = []
    while d.timestamp() < end and len(out) < 400:
        if weekday is None or d.weekday() == weekday:
            out.append(d.timestamp())
        d += datetime.timedelta(days=1)
        d = d.replace(hour=h, minute=m)
    return out


def hhmm(ts: float) -> str:
    return time.strftime("%H:%M", time.localtime(ts))


WEEKDAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]


def _label(s: dict) -> str:
    try:
        return schedule_label(s)
    except Exception:   # noqa: BLE001
        return ""


def _join(names: List[str]) -> str:
    names = list(dict.fromkeys(names))
    return names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]


class Coordinator:
    def __init__(self, nas):
        self.nas = nas
        self.state = nas.state
        self.updater = None                  # set by the app (it makes the updater)
        self.pending_power: Optional[dict] = None
        self.started = time.time()           # when Talon started: a job due before then was missed
        self._lock = threading.Lock()
        self.power = None                    # restart or shut down (set by the app; else the platform's)
        self._said: Dict[str, float] = {}    # what was last logged as waiting, so it is said once

    # ------------------------------------------------------------ rules
    def rules(self) -> dict:
        r = self.state.get("scheduling") or {}
        return {k: bool(r.get(k, d)) for k, d in RULE_DEFAULTS.items()}

    def save_rules(self, data: dict, user: str) -> dict:
        cur = self.rules()
        new = {k: bool(data.get(k, cur[k])) for k in RULE_DEFAULTS}
        self.state.update(lambda d: d.__setitem__("scheduling", new))
        changed = [k for k in new if new[k] != cur[k]]
        if changed:
            self.state.log_activity(user, "Scheduling rules changed: " + ", ".join(
                f"{k.replace('_', ' ')} {'on' if new[k] else 'off'}" for k in changed), "info", "settings")
        return new

    # ------------------------------------------------------------ what runs now
    def running(self) -> List[dict]:
        """The jobs running now. `stops`: a restart would stop (and lose) it; OneDrive carries on."""
        n = self.nas
        out: List[dict] = []
        now = time.time()
        tasks = n.backup._tasks()
        for tid, p in list(n.backup.progress.items()):
            if p.get("state") == "running":
                t = tasks.get(tid) or {}
                took = ((t.get("last") or {}).get("duration")) or 0
                left = max(0, p["started"] + took - now) if took else None
                out.append({"kind": "backup", "name": f"Backup “{t.get('name', tid)}”", "started": p.get("started"),
                            "percent": p.get("percent"), "left": left, "stops": True, "heavy": True})
        od_tasks = (n.cloud._od().get("tasks") or {})
        for tid, r in list(n.cloud._running.items()):
            t = od_tasks.get(tid) or {}
            full = r.get("mode") == "full"
            out.append({"kind": "onedrive_full" if full else "onedrive",
                        "name": f"OneDrive: {t.get('name', tid)}" + (" (full check)" if full else ""),
                        "started": r.get("started"), "percent": None, "left": None, "stops": False, "heavy": full})
        scripts = n.scheduler._tasks()
        for tid, r in list(n.scheduler._running.items()):
            t = scripts.get(tid) or {}
            out.append({"kind": "script", "name": f"Script “{t.get('name', tid)}”", "started": r.get("started"),
                        "percent": (r.get("progress") or {}).get("percent"), "left": None, "stops": True, "heavy": False})
        av = n.antivirus.progress or {}
        if av.get("state") == "running":
            total = av.get("total") or 0
            out.append({"kind": "antivirus", "name": "Virus scan", "started": av.get("started"),
                        "percent": round(av.get("done", 0) / total * 100, 1) if total else None, "left": None,
                        "stops": True, "heavy": True})
        if (n.osupdate.progress or {}).get("state") == "running":
            out.append({"kind": "os_update", "name": "System updates are being installed",
                        "started": n.osupdate.progress.get("started"), "percent": n.osupdate.progress.get("percent"),
                        "left": None, "stops": True, "heavy": False, "installs": True})
        if self.updater is not None and self.updater.running():
            st = self.updater.status()
            out.append({"kind": "talon_update", "name": f"Talon update to {st.get('target', '')}".strip(),
                        "started": st.get("started"), "percent": None, "left": None, "stops": True, "heavy": False,
                        "installs": True})
        return out

    def blocking(self, exclude: str = "") -> List[dict]:
        """What a restart or an update has to wait for (not OneDrive: it carries on after)."""
        return [j for j in self.running() if j["stops"] and j["kind"] != exclude]

    # ------------------------------------------------------------ asked by the jobs
    def may_start(self, kind: str, restarts: bool = True) -> Tuple[bool, List[dict]]:
        """May an update (that restarts Talon or the NAS, or installs) start now?"""
        r = self.rules()
        busy = self.running()
        waits = [j for j in busy if j["stops"] and j["kind"] != kind] if (r["wait"] and restarts) else []
        if r["one_installer"]:
            waits += [j for j in busy if j.get("installs") and j["kind"] != kind and j not in waits]
        if waits:
            self._say_waiting(kind, waits)
        return (not waits), waits

    def may_start_heavy(self, kind: str) -> bool:
        """Backups, full OneDrive checks and scans wait for each other (rule "apart"), and for
        updates being installed."""
        busy = self.running()
        if any(j.get("installs") for j in busy):
            return False
        if not self.rules()["apart"]:
            return True
        return not any(j["heavy"] and j["kind"] != kind for j in busy)

    def window_hours(self, base: float = 2.0) -> float:
        """How long after its time an update may still start (longer while it waits)."""
        return max(base, WAIT_HOURS) if self.rules()["wait"] else base

    def catch_up_hours(self, occ: Optional[float] = None) -> float:
        """How late a backup or scan due at occ may still start: up to CATCH_UP_HOURS after the
        NAS was off or restarting (rule "catch_up"); while Talon was running at that time it only
        waited for other jobs, which it may do up to WAIT_HOURS."""
        if self.rules()["catch_up"]:
            return CATCH_UP_HOURS
        return WAIT_HOURS if occ is not None and self.started <= occ else 0.1

    def _say_waiting(self, kind: str, waits: List[dict]) -> None:
        if time.time() - self._said.get(kind, 0) < 3600:
            return
        self._said[kind] = time.time()
        what = dict(LANES).get(kind, kind)
        self.state.log_activity("talon", f"{what} waits for: " + ", ".join(j["name"] for j in waits), "info", "updates")

    # ------------------------------------------------------------ restart or shut down when idle
    def request_power(self, action: str, when: str, user: str) -> dict:
        if action not in ("reboot", "poweroff"):
            raise UserError("Invalid power action")
        if when == "idle" and self.blocking():
            with self._lock:
                self.pending_power = {"action": action, "user": user, "at": time.time()}
            word = "Restart" if action == "reboot" else "Shut down"
            self.state.log_activity(user, f"{word} requested: waits for " +
                                    ", ".join(j["name"] for j in self.blocking()), "warning")
            return {"ok": True, "waiting": True}
        return {"ok": True, "waiting": False}

    def cancel_power(self, user: str) -> None:
        with self._lock:
            had = self.pending_power
            self.pending_power = None
        if had:
            self.state.log_activity(user, "Cancelled the waiting restart or shut down", "info")

    def power_due(self) -> Optional[dict]:
        """The waiting restart or shut down, once nothing it waits for runs any more."""
        with self._lock:
            p = self.pending_power
            if p and not self.blocking():
                self.pending_power = None
                return p
        return None

    # ------------------------------------------------------------ the plan
    def _script_took(self, tid: str) -> Optional[float]:
        try:
            for r in self.nas.scheduler.runs(tid):
                if r.get("status") == "success" and r.get("finished"):
                    return r["finished"] - r["started"]
        except Exception:   # noqa: BLE001
            return None
        return None

    def plan(self, start: float, end: float) -> List[dict]:
        """Everything planned from start to end: one entry per run, with its expected length
        (the last run's, or a guess), whether it restarts Talon or the NAS, and where it is set."""
        n = self.nas
        items: List[dict] = []

        def add(kind, name, at, secs, *, guess, where, ref, restarts=None, installs=False, heavy=False,
                window=0, sub="", when=""):
            items.append({"when": when, "kind": kind, "name": name, "start": at, "end": at + max(60, secs or GUESS[kind]),
                          "estimated": guess or not secs, "restarts": restarts, "installs": installs,
                          "heavy": heavy, "window": window, "where": where, "ref": ref, "sub": sub})

        # Talon update: installs and restarts Talon (only when a new version is out)
        if self.updater is not None and self.updater.auto_install():
            for at in occurrences(self.updater.auto_time(), start, end):
                add("talon_update", "Talon update", at, None, guess=True, where="/updates",
                    ref={"kind": "talon_update"}, restarts="talon", installs=True,
                    window=self.window_hours(), sub="when a new version is out",
                    when=f"Daily {self.updater.auto_time()}")
        # system updates: install, and restart the NAS when asked and needed
        a = n.osupdate.auto_settings()
        if a["mode"] != "off":
            last = (n.osupdate._saved().get("last_auto") or {})
            for at in occurrences(a["time"], start, end):
                add("os_update", "System updates", at, last.get("duration"), guess=False, where="/updates",
                    ref={"kind": "os_update"}, restarts="nas" if a["restart"] else None, installs=True,
                    window=self.window_hours(), sub=("security updates" if a["mode"] == "security" else "all updates")
                    + (", then restart" if a["restart"] else ""), when=f"Daily {a['time']}")
        # backups to USB or SATA disks
        for t in n.backup._tasks().values():
            if t.get("when") in ("daily", "both"):
                for at in occurrences(t["time"], start, end):
                    add("backup", f"Backup “{t['name']}”", at, (t.get("last") or {}).get("duration"), guess=False,
                        where="/backup", ref={"kind": "backup", "id": t["id"]}, heavy=True, sub=f"to {t['disk_name']}" if t.get("disk_name") else "",
                        when=f"Daily {t['time']}" + (" and when plugged in" if t.get("when") == "both" else ""))
        # OneDrive
        od = n.cloud._od()
        if od.get("enabled") and od.get("token"):
            for t in (od.get("tasks") or {}).values():
                last = t.get("last") or {}
                took = (last.get("finished") or 0) - (last.get("started") or 0) if last.get("finished") else None
                s = t.get("schedule") or {}
                if s.get("kind") == "daily":
                    for at in occurrences(s["time"], start, end):
                        add("onedrive", f"OneDrive: {t['name']}", at, took, guess=False, where="/onedrive",
                            ref={"kind": "onedrive", "id": t["id"]}, when=f"Daily {s['time']}")
                elif s.get("kind") == "interval":
                    step = s["minutes"] * 60
                    at = max(last.get("started") or 0, t.get("created", 0)) + step
                    while at < start:
                        at += step
                    while at < end and len(items) < 2000:
                        add("onedrive", f"OneDrive: {t['name']}", at, took, guess=False, where="/onedrive",
                            ref={"kind": "onedrive", "id": t["id"]}, when=schedule_label(s))
                        at += step
                full = t.get("full_check") or {"kind": "never"}
                if full.get("kind") != "never":
                    lv = t.get("last_verify") or {}
                    ftook = (lv.get("finished") or 0) - (lv.get("started") or 0) if lv.get("mode") == "full" and lv.get("finished") else None
                    at = next_run(full, start - 1)
                    while at is not None and at < end:
                        add("onedrive_full", f"OneDrive: {t['name']} (full check)", at, ftook, guess=False,
                            where="/onedrive", ref={"kind": "onedrive_full", "id": t["id"]}, heavy=True,
                            when=_label(full))
                        at = next_run(full, at)
        # virus scans
        av = n.antivirus
        s = av.settings()
        if s["schedule"] != "off" and av.enabled():
            took = (av._saved().get("last_scan") or {}).get("duration")
            wd = s["weekday"] if s["schedule"] == "weekly" else None
            for at in occurrences(s["time"], start, end, wd):
                add("antivirus", "Virus scan", at, took, guess=False, where="/antivirus", ref={"kind": "antivirus"},
                    heavy=True, sub=", ".join(s.get("volumes") or []),
                    when=(f"Weekly · {WEEKDAYS[wd]} {s['time']}" if wd is not None else f"Daily {s['time']}"))
        # scripts
        for t in n.scheduler._tasks().values():
            sch = t.get("schedule") or {}
            if not t.get("enabled", True) or sch.get("kind") in ("manual", "startup"):
                continue
            took = self._script_took(t["id"])
            try:
                at = next_run(sch, start - 1)
            except Exception:   # noqa: BLE001
                continue
            count = 0
            while at is not None and at < end and count < 200:
                add("script", f"Script “{t['name']}”", at, took, guess=False, where="/scheduled",
                    ref={"kind": "script", "id": t["id"]}, when=_label(sch))
                at = next_run(sch, at)
                count += 1
        # the system's own: logs kept in memory are written to disk at night
        # (only with SD-card protection on)
        from .ramlog import SYNC_TIME
        if n.ramlog.active():
            for at in occurrences(SYNC_TIME, start, end):
                add("system", "Logs written to disk", at, 60, guess=True, where="/services", ref={"kind": "system"},
                    when=f"Daily {SYNC_TIME}")
        items.sort(key=lambda i: i["start"])
        return items

    # ------------------------------------------------------------ what could go wrong
    def conflicts(self, items: List[dict]) -> List[dict]:
        """Where jobs in the plan meet, worst first, each with a time that avoids it.
        level "error": something can break or fail; "warning": slower, or it may not get to run
        tonight; "info": a rule makes one wait for the other, nothing breaks."""
        r = self.rules()
        out: List[dict] = []

        def overlap(a, b):
            return a["start"] < b["end"] and b["start"] < a["end"]

        # a restart, or an install, while jobs a restart would stop are running
        for a in items:
            if not (a["restarts"] or a["installs"]):
                continue
            hit = [b for b in items if b is not a and b["kind"] in ("backup", "antivirus", "script") and overlap(a, b)]
            if not hit or not a["restarts"]:
                continue
            until = max(b["end"] for b in hit)
            names = _join([b["name"] for b in hit])
            restart = "restarts the NAS" if a["restarts"] == "nas" else "restarts Talon"
            title = f"{a['name']} at {hhmm(a['start'])} {restart} while {names} {'runs' if len(hit) == 1 else 'run'}"
            if r["wait"]:
                if until > a["start"] + WAIT_HOURS * 3600:
                    level, text = "warning", (f"{'It is' if len(hit) == 1 else 'They are'} expected to run until about {hhmm(until)}. The update waits "
                                              f"at most {WAIT_HOURS} hours, so it may only run the next night.")
                else:
                    level, text = "info", (f"It waits until {'it is' if len(hit) == 1 else 'they are'} done, about {hhmm(until)} "
                                           "(rule: restarts wait for running jobs).")
            else:
                broken = " and leave an unfinished backup version" if any(b["kind"] == "backup" for b in hit) else ""
                level, text = "error", (f"{'It is' if len(hit) == 1 else 'They are'} expected to run until about {hhmm(until)}. "
                                         f"The restart would stop {'it' if len(hit) == 1 else 'them'}{broken}.")
            out.append(self._with_fix({"level": level, "title": title, "text": text, "move": a, "notify": level != "info",
                                       "after": {"name": names, "end": until}}, items))
        # two installers at the same time
        done = set()
        for a in items:
            for b in items:
                if a is b or not (a["installs"] and b["installs"]) or a["kind"] == b["kind"] or not overlap(a, b):
                    continue
                key = tuple(sorted((a["name"], b["name"]))) + (min(a["start"], b["start"]),)
                if key in done:
                    continue
                done.add(key)
                first, second = sorted((a, b), key=lambda i: (i["start"], i["kind"] != "os_update"))
                at = hhmm(max(a["start"], b["start"]))
                if r["one_installer"]:
                    level, text = "info", f"Both install software: {second['name']} waits for {first['name']} (rule: one installer at a time)."
                else:
                    level, text = "error", "Both install software at the same time: one of them can fail."
                out.append(self._with_fix({"level": level, "title": f"{first['name']} and {second['name']} both start around {at}",
                                           "text": text, "move": second, "after": first,
                                           "notify": level == "error"}, items))
        # heavy jobs reading the disks at the same time
        done = set()
        for a in items:
            for b in items:
                if a is b or not (a["heavy"] and b["heavy"]) or not overlap(a, b) or (a["start"], a["name"]) > (b["start"], b["name"]):
                    continue
                key = (a["name"], b["name"], a["start"])
                if key in done:
                    continue
                done.add(key)
                if r["apart"]:
                    level, text = "info", f"{b['name']} waits until {a['name']} is done (rule: keep heavy jobs apart)."
                else:
                    level, text = "warning", "Both read the disks at the same time, so both take longer."
                out.append(self._with_fix({"level": level, "title": f"{a['name']} and {b['name']} overlap at {hhmm(b['start'])}",
                                           "text": text, "move": b, "after": a, "notify": False}, items))
        order = {"error": 0, "warning": 1, "info": 2}
        out.sort(key=lambda c: (order[c["level"]], c["move"]["start"]))
        for c in out:
            c["move"] = {k: c["move"][k] for k in ("kind", "name", "ref", "start")}
            c["after"] = {k: c["after"][k] for k in ("name", "end")}
        return out

    def _with_fix(self, c: dict, items: List[dict]) -> dict:
        """A time for the job to move to: after what it meets, where it meets nothing heavy."""
        m = c["move"]
        if m["ref"]["kind"] in ("onedrive", "system") or not self._movable(m):
            c["fix"] = None
            return c
        length = m["end"] - m["start"]
        others = [i for i in items if i["ref"] != m["ref"] and (i["heavy"] or i["restarts"] or i["installs"]
                                                                  or i["kind"] in ("backup", "script"))]
        t = c["after"]["end"]
        t = t - t % 1800 + 1800                         # the next half hour
        for _ in range(48):
            if not any(t < o["end"] and o["start"] < t + length for o in others):
                c["fix"] = {"ref": m["ref"], "time": hhmm(t), "label": f"Move {m['name']} to {hhmm(t)}"}
                return c
            t += 1800
        c["fix"] = None
        return c

    def _movable(self, item: dict) -> bool:
        if item["kind"] == "script":
            t = self.nas.scheduler._tasks().get(item["ref"].get("id")) or {}
            return (t.get("schedule") or {}).get("kind") in ("daily", "weekly", "monthly")
        if item["kind"] == "onedrive_full":
            return False
        return True

    def apply_fix(self, ref: dict, new_time: str, user: str) -> None:
        """Moves a job to another time of day, through its own page's setting."""
        import re
        if not re.match(r"^([01]\d|2[0-3]):[0-5]\d$", str(new_time or "")):
            raise UserError("Enter the time as hh:mm (24-hour)")
        n = self.nas
        kind = ref.get("kind")
        if kind == "talon_update":
            if self.updater is None:
                raise UserError("Not available")
            self.updater.set_auto_time(new_time)
        elif kind == "os_update":
            n.osupdate.set_auto({"time": new_time}, user)
        elif kind == "backup":
            n.backup.update(str(ref.get("id")), {"time": new_time}, user)
        elif kind == "antivirus":
            n.antivirus.save_settings({**n.antivirus.settings(), "time": new_time}, user)
        elif kind == "script":
            t = n.scheduler._tasks().get(str(ref.get("id")))
            if not t:
                raise UserError("No such task")
            n.scheduler.update(t["id"], {**t, "schedule": {**t["schedule"], "time": new_time}}, user)
        else:
            raise UserError("This job can't be moved here")
        self.state.log_activity(user, f"Moved a scheduled job to {new_time} (Scheduled → Tonight)", "info", "settings")

    def overview(self, days: int = 1) -> dict:
        now = time.time()
        start = now if days == 1 else time.mktime(datetime.date.today().timetuple())
        end = start + days * 86400
        items = self.plan(start, end)
        return {"now": now, "start": start, "end": end, "lanes": [{"kind": k, "name": v} for k, v in LANES],
                "items": items, "conflicts": self.conflicts([i for i in items if i["start"] < now + 86400]),
                "running": self.running(), "rules": self.rules(),
                "pending_power": self.pending_power}

    # ------------------------------------------------------------ in the background
    def evening_email(self, now: Optional[float] = None) -> Optional[List[dict]]:
        """Once a day after EMAIL_HOUR: an email when tonight's plan can break something, or an
        update may not get to run."""
        now = now or time.time()
        if not self.rules()["email"] or time.localtime(now).tm_hour < EMAIL_HOUR:
            return None
        day = time.strftime("%Y-%m-%d", time.localtime(now))
        if (self.state.get("scheduling_mail") or "") == day:
            return None
        self.state.update(lambda d: d.__setitem__("scheduling_mail", day))
        bad = [c for c in self.conflicts(self.plan(now, now + 18 * 3600)) if c["notify"]]
        if bad:
            body = "\n\n".join(f"- {c['title']}\n  {c['text']}" + (f"\n  Suggested: {c['fix']['label']}" if c.get("fix") else "")
                               for c in bad)
            self.nas.notifier.send("schedule", f"{len(bad)} scheduled job(s) could go wrong tonight",
                                   body + "\n\nSee Talon under Scheduled.")
        return bad

    def background_loop(self, stop: threading.Event, power) -> None:
        while not stop.wait(30):
            try:
                p = self.power_due()
                if p:
                    word = "Restarting" if p["action"] == "reboot" else "Shutting down"
                    self.state.log_activity(p["user"], f"{word}: the jobs it waited for are done", "warning")
                    (self.power or power)(p["action"])
                self.nas.osupdate.restart_if_waiting(self)
                self.evening_email()
            except Exception:   # noqa: BLE001 - the loop must keep running
                pass

