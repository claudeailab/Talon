"""Operating system updates: Debian / Ubuntu / Raspberry Pi OS packages.

Updates → System lists the waiting package updates (security
updates first), installs them with a progress bar instead of a terminal, says when
a restart is needed, and installs updates by itself when that is on: all of them or
only security updates, every day at a chosen time (03:00 by default), with an optional
restart right after them when an update needs one. Talon runs these itself (not unattended-upgrades) so every run, and why one
installed nothing or failed, is shown under Updates → Settings and in Activity.

Everything runs through apt-get with DEBIAN_FRONTEND=noninteractive: configuration
files that were changed keep their current version, and services are not
restarted behind Talon's back (needrestart is told to only list them)."""
from __future__ import annotations

import os
import re
import threading
import time
from typing import Callable, Dict, List, Optional

from .util import TIME_RE, UserError, daily_window, read_file, run, write_atomic

ENV = {"DEBIAN_FRONTEND": "noninteractive", "NEEDRESTART_MODE": "l", "NEEDRESTART_SUSPEND": "1",
       "APT_LISTCHANGES_FRONTEND": "none", "LC_ALL": "C"}
APT_OPTS = ["-o", "Dpkg::Options::=--force-confdef", "-o", "Dpkg::Options::=--force-confold",
            "-o", "DPkg::Lock::Timeout=120"]
AUTO_FILE = "/etc/apt/apt.conf.d/20auto-upgrades"
TALON_FILE = "/etc/apt/apt.conf.d/52talon-unattended-upgrades"
UU_LOG = "/var/log/unattended-upgrades/unattended-upgrades.log"
RESTART_PACKAGES = re.compile(r"^(linux-image|linux-headers|raspberrypi-kernel|linux-.*rpi|libc6$|systemd$|dbus$|firmware-)")
INST_RE = re.compile(r"^Inst (\S+)(?: \[([^\]]+)\])? \((\S+) ([^\[)]*?)(?: \[[^\]]*\])?\)")
CHECK_HOURS = 24                       # default; changeable under Updates → Settings
INTERVAL_CHOICES = (0, 1, 6, 12, 24, 168)   # hours; 0 = only when "Check now" is clicked
AUTO_MODES = {"off": "off", "security": "security updates only", "all": "all updates"}
AUTO_TIME = "03:00"                    # automatic installs start at this time (changeable)


def parse_simulation(text: str) -> List[dict]:
    """Packages from `apt-get -s full-upgrade`: "Inst name [old] (new origin [arch])"."""
    out = []
    for line in text.splitlines():
        m = INST_RE.match(line.strip())
        if not m:
            continue
        name, old, new, origin = m.group(1), m.group(2) or "", m.group(3), m.group(4)
        out.append({"name": name, "old": old, "new": new,
                    "security": "security" in origin.lower(),
                    "restart": bool(RESTART_PACKAGES.match(name))})
    out.sort(key=lambda p: (not p["security"], p["name"]))
    return out


def parse_status(line: str) -> Optional[dict]:
    """apt's machine-readable progress (APT::Status-Fd): "pmstatus:pkg:42.5:Installing pkg"."""
    m = re.match(r"^(pmstatus|dlstatus):(.+?):(\d+(?:\.\d+)?):(.*)$", line.strip())
    if not m:
        return None
    return {"phase": "download" if m.group(1) == "dlstatus" else "install",
            "package": m.group(2).split(":")[0], "percent": float(m.group(3)), "text": m.group(4)}


class OsUpdate:
    def __init__(self, state, notifier=None, demo: bool = False):
        self.state = state
        self.notifier = notifier
        self.demo = demo
        self._lock = threading.Lock()
        self.progress: dict = {"state": "idle"}
        self.checking: dict = {"state": "idle"}       # Check now: downloading the package lists
        self.coord = None                             # the rules for scheduled jobs (coordinate.py)

    # ------------------------------------------------------------ status
    def _saved(self) -> dict:
        return self.state.get("os_updates") or {}

    def info(self) -> dict:
        s = self._saved()
        pk = s.get("packages") or []
        return {"os": self._os_name(), "checked_at": s.get("checked_at"), "error": s.get("error"),
                "packages": pk, "security": sum(1 for p in pk if p["security"]),
                "restart_needed": self.restart_needed(), "progress": self.progress, "checking": self.checking,
                "auto": self.auto_settings(), "last_install": s.get("last_install"),
                "last_auto": s.get("last_auto"), "next_auto": self.next_auto()}

    def _os_name(self) -> str:
        if self.demo:
            return "Debian GNU/Linux 13 (trixie)"
        m = re.search(r'^PRETTY_NAME="?([^"\n]+)', read_file("/etc/os-release") or "", re.M)
        return m.group(1) if m else "Linux"

    def restart_needed(self) -> bool:
        if self.demo:
            return bool(self._saved().get("demo_restart"))
        if os.path.exists("/run/reboot-required") or os.path.exists("/var/run/reboot-required"):
            return True
        # Debian has no reboot-required file: a newer installed kernel than the running one
        running = os.uname().release
        try:
            kernels = [k for k in os.listdir("/lib/modules") if os.path.exists(f"/lib/modules/{k}/modules.dep")]
        except OSError:
            return False
        flavour = running.split("-", 2)[-1] if running.count("-") >= 2 else ""
        same = [k for k in kernels if not flavour or k.endswith(flavour)]
        return bool(same) and _vkey(max(same, key=_vkey)) > _vkey(running)

    # ------------------------------------------------------------ check
    def start_check(self) -> dict:
        """Check now: runs in the background; the page shows its progress."""
        with self._lock:
            if self.checking.get("state") == "running" or self.progress.get("state") == "running":
                return self.info()
            self.checking = {"state": "running", "percent": 0, "text": "Contacting the package servers", "started": time.time()}
        threading.Thread(target=self._check_bg, daemon=True, name="os-update-check-now").start()
        return self.info()

    def _check_bg(self) -> None:
        try:
            self.check()
            self.checking.update(state="success", percent=100, finished=time.time())
        except Exception as e:   # noqa: BLE001 - shown in the page
            self.checking.update(state="error", error=str(e), finished=time.time())

    def check(self) -> dict:
        if self.progress.get("state") == "running":
            return self.info()
        c = self.checking
        if self.demo:
            for n in range(1, 6):
                c.update(percent=n * 17, text=f"Downloading package lists · {n} of 5")
                time.sleep(0.25)
            c.update(percent=95, text="Working out what can be updated")
            pk = [] if self._saved().get("demo_installed") else DEMO_PACKAGES
            self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}),
                                                                     "checked_at": time.time(), "packages": pk, "error": None}))
            return self.info()

        def on_line(line: str) -> None:
            st = parse_status(line)
            if st and st["phase"] == "download":
                m = re.search(r"file (\d+) of (\d+)", st["text"])
                frac = int(m.group(1)) / max(int(m.group(2)), 1) if m else 0
                pct = max(st["percent"], frac * 100)
                c.update(percent=round(min(90, pct * 0.9), 1),
                         text=f"Downloading package lists · {m.group(1)} of {m.group(2)}" if m else "Downloading package lists")

        rc, err = _stream(["apt-get", "update", "-q", "-o", "DPkg::Lock::Timeout=120", "-o", "APT::Status-Fd=1"], on_line)
        error = None
        if rc != 0:
            error = _first_error(err) or "apt-get update failed"
        c.update(percent=92, text="Working out what can be updated")
        sim = run(["apt-get", "-s", "-q", "full-upgrade"], check=False, timeout=300, env=ENV)
        pk = parse_simulation(sim.stdout or "") if sim.returncode == 0 else []
        if sim.returncode != 0 and not error:
            error = _first_error(sim.stderr or sim.stdout) or "Could not list the updates"
        old = {p["name"] for p in self._saved().get("packages") or [] if p["security"]}
        self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}),
                                                                 "checked_at": time.time(), "packages": pk, "error": error}))
        new_security = [p["name"] for p in pk if p["security"] and p["name"] not in old]
        if new_security and self.notifier and self.auto_settings()["mode"] == "off":
            self.notifier.send("os_updates", f"{len(new_security)} security update(s) for the operating system",
                               "Security updates are waiting: " + ", ".join(new_security) +
                               "\nInstall them in Talon under Updates → System.")
        return self.info()

    # ------------------------------------------------------------ install
    def install(self, actor: str, only: Optional[List[str]] = None, auto: bool = False) -> dict:
        """Install every update, or only the packages in `only` (security updates at night)."""
        with self._lock:
            if self.progress.get("state") == "running":
                raise UserError("Updates are already being installed")
            if not auto and self.coord and self.coord.rules()["one_installer"] and self.coord.updater \
                    and self.coord.updater.running():
                raise UserError("Talon is being updated. Install the system updates when it is done.")
            total = len(only) if only is not None else len(self._saved().get("packages") or [])
            if not total:
                raise UserError("There are no updates to install")
            self.progress = {"state": "running", "phase": "download", "percent": 0, "package": "",
                             "done": 0, "total": total, "started": time.time(), "log": []}
        self.state.log_activity(actor, f"Started installing {total} operating system update(s)", "info", "updates")
        threading.Thread(target=self._install, args=(actor, total, only, auto), daemon=True, name="os-update").start()
        return self.info()

    def _install(self, actor: str, total: int, only: Optional[List[str]] = None, auto: bool = False) -> None:
        p = self.progress
        seen: set = set()

        def on_line(line: str) -> None:
            st = parse_status(line)
            if st:
                p["phase"], p["package"] = st["phase"], st["package"]
                if st["phase"] == "download":
                    p["percent"] = round(st["percent"] * 0.3, 1)        # downloading: the first 30%
                else:
                    p["percent"] = round(30 + st["percent"] * 0.7, 1)
                    if st["package"] not in seen and st["text"].lower().startswith("installed"):
                        seen.add(st["package"])
                        p["done"] = min(total, len(seen))
            elif line.strip():
                p["log"].append(line.rstrip())
                del p["log"][:-400]

        try:
            if self.demo:
                for i, pkg in enumerate(DEMO_PACKAGES):
                    p.update(phase="install", package=pkg["name"], done=i + 1, percent=round((i + 1) / len(DEMO_PACKAGES) * 100, 1))
                    time.sleep(0.6)
                self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "packages": [],
                                                                         "demo_installed": True, "demo_restart": True}))
                rc, err = 0, ""
            else:
                cmd = ["full-upgrade"] if only is None else ["install", "--only-upgrade", *only]
                rc, err = _stream(["apt-get", "-y", "-q", *APT_OPTS, "-o", "APT::Status-Fd=1", *cmd], on_line)
            if rc != 0:
                raise UserError(_first_error(err) or _first_error("\n".join(p["log"])) or f"apt-get failed (exit code {rc})")
            # what was installed leaves the list until the next check says otherwise
            done = set(only or [])
            self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "packages":
                [x for x in (d.get("os_updates") or {}).get("packages") or [] if only is not None and x["name"] not in done]}))
            p.update(state="success", percent=100, finished=time.time())
            self.state.log_activity(actor, f"Installed {total} operating system update(s)", "info", "updates")
        except Exception as e:   # noqa: BLE001 - reported in the page and the activity log
            p.update(state="error", error=str(e), finished=time.time())
            self.state.log_activity(actor, f"Installing operating system updates failed: {e}", "error", "updates")
        finally:
            run_info = {"at": time.time(), "ok": p["state"] == "success", "count": total, "error": p.get("error"),
                        "duration": round(time.time() - p.get("started", time.time()))}
            self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "last_install": run_info,
                                                                     **({"last_auto": {**run_info, "mode": self.auto_settings()["mode"],
                                                                                       "result": "installed" if run_info["ok"] else "failed"}} if auto else {})}))
            if auto:
                self._after_auto(p["state"] == "success", total, p.get("error"))
            if not self.demo and p["state"] != "success":
                try:
                    self.check()
                except Exception:   # noqa: BLE001
                    pass

    # ------------------------------------------------------------ automatic security updates
    def auto_settings(self) -> dict:
        a = self._saved().get("auto") or {}
        mode = a.get("mode", "off")
        h = a.get("interval_hours", CHECK_HOURS)
        t = a.get("time")
        return {"mode": mode if mode in AUTO_MODES else "off",
                "time": t if isinstance(t, str) and TIME_RE.match(t) else AUTO_TIME,
                # restart right after the night's updates, when one of them needs it
                "restart": bool(a.get("restart")),
                "interval_hours": h if h in INTERVAL_CHOICES else CHECK_HOURS}

    def set_auto(self, data: dict, actor: str) -> dict:
        cur = self.auto_settings()
        mode = data.get("mode", cur["mode"])
        if mode not in AUTO_MODES:
            raise UserError("Invalid choice")
        restart = bool(data.get("restart", cur["restart"])) and mode != "off"
        t = str(data.get("time", cur["time"])).strip()
        if not TIME_RE.match(t):
            raise UserError("Enter the time as hh:mm (24-hour)")
        try:
            hours = int(data.get("interval_hours", cur["interval_hours"]))
        except (TypeError, ValueError):
            hours = -1
        if hours not in INTERVAL_CHOICES:
            raise UserError("Choose how often to check for updates")
        if not self.demo:
            self._apply_auto(mode, restart, t)
        self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}),
                                                                 "auto": {"mode": mode, "time": t, "restart": restart,
                                                                          "interval_hours": hours}}))
        if mode != cur["mode"]:
            self.state.log_activity(actor, f"Automatic updates: {AUTO_MODES[mode]}", "info", "updates")
        if hours != cur["interval_hours"]:
            self.state.log_activity(actor, "System update checks: " + (f"every {hours} hour(s)" if hours else "only when checked manually"), "info", "updates")
        if mode != "off" and t != cur["time"]:
            self.state.log_activity(actor, f"Automatic updates install at {t}", "info", "updates")
        if restart != cur["restart"]:
            self.state.log_activity(actor, f"Restart after automatic updates: {'on' if restart else 'off'}", "info", "updates")
        return self.info()

    def _apply_auto(self, mode: str, restart: bool, t: str) -> None:
        """Talon installs at night itself; the distribution's own automatic upgrades
        (unattended-upgrades, on apt's timers) are switched off so they do not run as well."""
        if os.path.exists(AUTO_FILE) or mode != "off":
            write_atomic(AUTO_FILE, 'APT::Periodic::Update-Package-Lists "0";\nAPT::Periodic::Unattended-Upgrade "0";\n')
        try:
            os.remove(TALON_FILE)
        except OSError:
            pass

    # ------------------------------------------------------------ the nightly run
    def _auto_window(self) -> tuple:
        """(due now, next start) of the nightly run at the chosen time."""
        hours = self.coord.window_hours() if self.coord else 2.0      # longer while it waits for running jobs
        return daily_window(self.auto_settings()["time"], time.time(), self._saved().get("auto_ran_at", 0.0), hours)

    def next_auto(self) -> Optional[float]:
        """When the next automatic install starts, or None when it is off."""
        if self.auto_settings()["mode"] == "off":
            return None
        return self._auto_window()[1]

    def _auto_record(self, **rec) -> None:
        rec = {"at": time.time(), "mode": self.auto_settings()["mode"], **rec}
        self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "last_auto": rec}))

    def run_auto(self) -> None:
        """The nightly run: check, then install all updates or only security updates. Every
        outcome is kept (Updates → Settings) and logged, including when there was nothing to do."""
        mode = self.auto_settings()["mode"]
        if mode == "off":
            return
        # waits for backups, scans, scripts and a Talon update (tried again in 5 minutes)
        if self.coord and not self.coord.may_start("os_update", restarts=self.auto_settings()["restart"])[0]:
            return
        ran = time.time()
        self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "auto_ran_at": ran}))
        if self.progress.get("state") == "running":
            self._auto_record(result="skipped", ok=False, count=0, error="Updates were already being installed")
            return
        try:
            self.check()
        except Exception as e:   # noqa: BLE001
            self._auto_record(result="failed", ok=False, count=0, error=f"Could not check for updates: {e}")
            self.state.log_activity("system", f"Automatic updates: could not check for updates: {e}", "error", "updates")
            return
        s = self._saved()
        if s.get("error"):
            self._auto_record(result="failed", ok=False, count=0, error=s["error"])
            self.state.log_activity("system", f"Automatic updates: {s['error']}", "error", "updates")
            return
        pk = s.get("packages") or []
        names = [p["name"] for p in pk if mode == "all" or p["security"]]
        if not names:
            left = len(pk)
            self._auto_record(result="nothing", ok=True, count=0,
                              note=f"{left} other update(s) wait: only security updates install by themselves" if left else None)
            return
        self.state.log_activity("system", f"Automatic updates: installing {len(names)} update(s)", "info", "updates")
        self.install("system", only=None if mode == "all" else names, auto=True)

    def _after_auto(self, ok: bool, count: int, error: Optional[str]) -> None:
        a = self.auto_settings()
        if ok and self.notifier:
            self.notifier.send("os_updates", "Updates were installed automatically", f"{count} update(s) were installed automatically.")
        if not ok and self.notifier:
            self.notifier.send("os_updates", "Automatic updates failed", f"Installing {count} update(s) failed: {error}\nSee Talon under Updates → System.")
        if ok and a["restart"] and self.restart_needed() and not self.demo:
            if self.coord and self.coord.rules()["wait"] and self.coord.blocking(exclude="os_update"):
                # restarts once the backups, scans and scripts running now are done
                self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "restart_waiting": time.time()}))
                self.state.log_activity("system", "The restart to finish the updates waits for: " +
                                        ", ".join(j["name"] for j in self.coord.blocking(exclude="os_update")), "info", "updates")
                return
            self._restart()

    def _restart(self) -> None:
        run(["shutdown", "-r", "+1", "Talon: restart to finish the updates"], check=False)
        self.state.log_activity("system", "Restarting in a minute to finish the updates", "info", "updates")

    def restart_if_waiting(self, coord) -> bool:
        """The restart after the night's updates that waited for running jobs: when they are done,
        within WAIT_HOURS of the request, else in the next night's window."""
        since = self._saved().get("restart_waiting")
        if not since or coord.blocking(exclude="os_update"):
            return False
        from .coordinate import WAIT_HOURS
        now = time.time()
        if now - since > WAIT_HOURS * 3600 and not daily_window(self.auto_settings()["time"], now, 0.0, WAIT_HOURS)[0]:
            return False
        self.state.update(lambda d: d.__setitem__("os_updates", {k: v for k, v in (d.get("os_updates") or {}).items()
                                                                  if k != "restart_waiting"}))
        if not self.demo:
            self._restart()
        return True

    def report_automatic(self) -> None:
        """Log (and email) what unattended-upgrades installed since the last look."""
        if self.demo or not os.path.exists(UU_LOG):
            return
        since = self._saved().get("uu_seen", time.time() - 86400)
        found, newest = [], since
        for line in (read_file(UU_LOG) or "").splitlines()[-2000:]:
            m = re.match(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d),\d+ INFO Packages that will be upgraded: (.+)$", line)
            if not m:
                continue
            ts = time.mktime(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S"))
            if ts > since:
                found += m.group(2).split()
                newest = max(newest, ts)
        self.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "uu_seen": newest}))
        if found:
            msg = f"Installed update(s) automatically: {', '.join(found)}"
            self.state.log_activity("system", msg, "info", "updates")
            if self.notifier:
                extra = "\nThe NAS needs a restart to finish." if self.restart_needed() else ""
                self.notifier.send("os_updates", "Updates were installed automatically", msg + extra)

    def background_loop(self, stop: threading.Event) -> None:
        stop.wait(120)
        if not self.demo:
            try:
                a = self.auto_settings()
                self._apply_auto(a["mode"], a["restart"], a["time"])
            except Exception:   # noqa: BLE001
                pass
        last_check_loop = 0.0
        while not stop.is_set():
            try:
                if self.auto_settings()["mode"] != "off" and self._auto_window()[0]:
                    self.run_auto()
            except Exception:   # noqa: BLE001
                pass
            if time.time() - last_check_loop < 3600:
                stop.wait(300)
                continue
            last_check_loop = time.time()
            last = self._saved().get("checked_at") or 0
            hours = self.auto_settings()["interval_hours"]
            if hours and time.time() - last > hours * 3600:
                try:
                    self.check()
                except Exception:   # noqa: BLE001
                    pass
            try:
                self.report_automatic()
            except Exception:   # noqa: BLE001
                pass
            stop.wait(300)


def _stream(cmd: List[str], on_line: Callable[[str], None]):
    import subprocess
    env = dict(os.environ)
    env.update(ENV)
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env, bufsize=1)
    assert proc.stdout is not None
    for line in proc.stdout:
        on_line(line)
    err = proc.stderr.read() if proc.stderr else ""
    return proc.wait(), err


def _first_error(text: str) -> str:
    for line in (text or "").splitlines():
        line = line.strip()
        if line.startswith(("E:", "Err:")):
            return line.split(":", 1)[1].strip()
    return ""


def _vkey(v: str):
    return [int(x) if x.isdigit() else x for x in re.split(r"[.\-+~]", v)]


DEMO_PACKAGES: List[dict] = parse_simulation("""
Inst openssl [3.5.1-1] (3.5.1-1+deb13u2 Debian-Security:13/stable-security [amd64])
Inst samba [2:4.22.3+dfsg-4] (2:4.22.4+dfsg-1~deb13u1 Debian-Security:13/stable-security [amd64])
Inst linux-image-amd64 [6.12.48-1] (6.12.57-1 Debian-Security:13/stable-security [amd64])
Inst tzdata [2025b-4] (2025c-0+deb13u1 Debian:13.2/stable [all])
Inst curl [8.14.1-2] (8.14.1-2+deb13u1 Debian:13.2/stable [amd64])
Inst libcurl4t64 [8.14.1-2] (8.14.1-2+deb13u1 Debian:13.2/stable [amd64])
Inst python3-urllib3 [2.3.0-3] (2.3.0-3+deb13u1 Debian:13.2/stable [all])
Inst smartmontools [7.4-3] (7.4-3+deb13u1 Debian:13.2/stable [amd64])
""")
