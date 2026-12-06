"""Self-update: release checks against GitHub and launching the updater.

The actual installation is done by ``talon.updater`` running in its own
transient systemd unit, so it survives the restart of the web service."""
from __future__ import annotations

import calendar
import concurrent.futures
import html
import json
import os
import re
import shutil
import statistics
import ssl
import threading
import time
import urllib.request
from typing import Optional

from . import __version__
from .util import TIME_RE, UserError, daily_window, read_file, run, write_atomic

CHECK_INTERVAL = 6 * 3600                 # default; changeable under Updates → Settings
INTERVAL_CHOICES = (0, 1, 6, 12, 24, 168)   # hours; 0 = only when "Check now" is clicked
HEARTBEAT_TIMEOUT = 180
# the steps of an update in order, and how many finished updates are kept to know how long they take here
STEP_ORDER = ["download", "backup", "install", "restart"]
TIMINGS_KEPT = 3
AUTO_TIME = "03:00"                        # automatic installs start at this time (changeable)
USER_AGENT = f"Talon-NAS/{__version__}"


def parse_version(v: str) -> Optional[tuple]:
    m = re.match(r"^v?(\d+)\.(\d+)\.(\d+)$", (v or "").strip())
    return tuple(int(x) for x in m.groups()) if m else None


def is_newer(latest: str, current: str) -> bool:
    a, b = parse_version(latest), parse_version(current)
    return bool(a and b and a > b)


def _api_error(e) -> UserError:
    if e.code in (403, 429):
        return UserError("GitHub is limiting requests from your internet address for now "
                         f"(HTTP {e.code}). Talon tries again later by itself.")
    return UserError(f"Update server returned HTTP {e.code}")


_ENTRY = re.compile(r"<entry>(.*?)</entry>", re.S)


def fetch_feed(repo: str, timeout: float = 15) -> list:
    """The newest releases (about ten) from GitHub's release feed, newest first: tag,
    version, date, link and notes. The feed is a normal web page, without the API's limit of
    60 requests an hour per internet address."""
    if not re.match(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", repo):
        raise UserError("Invalid update repository")
    text = _get(f"https://github.com/{repo}/releases.atom", timeout, accept="application/atom+xml").decode("utf-8", "replace")
    out = []
    for body in _ENTRY.findall(text):
        tag = re.search(r"<id>[^<]*/([^/<]+)</id>", body)
        if not tag or not parse_version(tag.group(1)):
            continue                                  # not a Talon release (e.g. the iPhone app's)
        link = re.search(r'<link[^>]*href="([^"]+)"', body)
        updated = re.search(r"<updated>([^<]+)</updated>", body)
        content = re.search(r"<content[^>]*>(.*?)</content>", body, re.S)
        notes = ""
        if content:
            page = html.unescape(content.group(1))
            items = [re.sub(r"<[^>]+>", "", li).strip() for li in re.findall(r"<li>(.*?)</li>", page, re.S)]
            notes = "\n".join(f"- {html.unescape(i)}" for i in items if i)
        out.append({"tag": tag.group(1), "version": tag.group(1).lstrip("v"),
                    "url": html.unescape(link.group(1)) if link else None,
                    "published_at": updated.group(1) if updated else None, "notes": notes})
    return out


def fetch_latest_release(repo: str, timeout: float = 15) -> dict:
    """The newest release: from the release feed, else (feed not readable) from the API."""
    if not re.match(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", repo):
        raise UserError("Invalid update repository")
    try:
        feed = fetch_feed(repo, timeout)
        if feed:
            top = max(feed, key=lambda r: parse_version(r["tag"]))
            return {"tag": top["tag"], "name": f"Talon {top['tag']}", "notes": top["notes"][:20000],
                    "url": top["url"], "published_at": top["published_at"]}
    except Exception:   # noqa: BLE001 - the API below is the fallback
        pass
    req = urllib.request.Request(
        f"https://api.github.com/repos/{repo}/releases/latest",
        headers={"Accept": "application/vnd.github+json", "User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ssl.create_default_context()) as r:
            data = json.load(r)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return {"tag": None}
        raise _api_error(e) from e
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise UserError(f"Could not reach GitHub: {getattr(e, 'reason', e)}") from e
    return {"tag": data.get("tag_name"), "name": data.get("name") or data.get("tag_name"),
            "notes": (data.get("body") or "")[:20000], "url": data.get("html_url"),
            "published_at": data.get("published_at")}


# ---------------------------------------------------------------- changelog
_PKG = os.path.dirname(os.path.abspath(__file__))
# the installer copies CHANGELOG.md next to the package; in a checkout it is two levels up
LOCAL_CHANGELOG = (os.path.join(os.path.dirname(_PKG), "CHANGELOG.md"),
                   os.path.join(os.path.dirname(os.path.dirname(_PKG)), "CHANGELOG.md"))


def parse_changelog(text: str) -> list:
    """CHANGELOG.md ("## 1.0.5" then "- change" lines) as [{"version", "items"}], newest first."""
    out: list = []
    for line in text.splitlines():
        m = re.match(r"^##\s+v?(\d+\.\d+\.\d+)\s*$", line)
        if m:
            out.append({"version": m.group(1), "items": []})
        elif out and line.startswith("- "):
            out[-1]["items"].append(line[2:].strip())
    return [v for v in out if v["items"]]


def _iso_ts(s) -> Optional[float]:
    try:
        return float(calendar.timegm(time.strptime(s, "%Y-%m-%dT%H:%M:%SZ"))) if s else None
    except (TypeError, ValueError):
        return None


def _get(url: str, timeout: float = 15, accept: str = "application/vnd.github+json"):
    req = urllib.request.Request(url, headers={"Accept": accept, "User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout, context=ssl.create_default_context()) as r:
        return r.read()


def fetch_changelog(repo: str, known: Optional[dict] = None) -> list:
    """The changelog from GitHub (it includes versions newer than the installed one) with
    each version's release date: from the release feed and the dates already known. The list
    of releases (the API, limited per hour) is asked only when a date is still missing."""
    if not re.match(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", repo):
        raise UserError("Invalid update repository")
    try:
        versions = parse_changelog(_get(f"https://raw.githubusercontent.com/{repo}/main/CHANGELOG.md").decode("utf-8", "replace"))
    except urllib.error.HTTPError as e:
        raise UserError(f"Update server returned HTTP {e.code}") from e
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise UserError(f"Could not reach GitHub: {getattr(e, 'reason', e)}") from e
    dates = {k: v for k, v in (known or {}).items() if v}
    feed: list = []
    try:
        feed = fetch_feed(repo)
        dates.update({r["version"]: _iso_ts(r["published_at"]) for r in feed})
    except Exception:   # noqa: BLE001 - the list of releases below has them too
        pass
    oldest = min((parse_version(r["version"]) for r in feed), default=None)
    # the feed has every release since its oldest one: a newer version without a date never
    # got released (its tests failed). Older ones are covered by the dates saved earlier.
    missing = [v for v in versions if not dates.get(v["version"])
               and (oldest is None or parse_version(v["version"]) < oldest)]
    if not missing or (dates and known and oldest is not None):
        return [{**v, "date": dates[v["version"]]} for v in versions if dates.get(v["version"])]
    rel_url = f"https://api.github.com/repos/{repo}/releases?per_page=100&page={{}}"
    try:
        with concurrent.futures.ThreadPoolExecutor(3) as pool:
            rels_by_page = list(pool.map(lambda n: json.loads(_get(rel_url.format(n))), (1, 2, 3)))
        n = 4
        while len(rels_by_page[-1]) == 100 and n <= 10:     # more than 300 releases
            rels_by_page.append(json.loads(_get(rel_url.format(n))))
            n += 1
        for rels in rels_by_page:
            for r in rels:
                dates[(r.get("tag_name") or "").lstrip("v")] = _iso_ts(r.get("published_at"))
    except urllib.error.HTTPError as e:
        raise _api_error(e) from e
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise UserError(f"Could not reach GitHub: {getattr(e, 'reason', e)}") from e
    # a version whose release failed (its tests did not pass) was never published: left out
    return [{**v, "date": dates[v["version"]]} for v in versions if dates.get(v["version"])]


def local_changelog() -> list:
    """The CHANGELOG.md installed with Talon, without dates (the first place that has one)."""
    for p in LOCAL_CHANGELOG:
        versions = parse_changelog(read_file(p))          # "" when the file is not there
        if versions:
            return [{**v, "date": None} for v in versions]
    return []


class Updater:
    """Checks for releases and starts / reports updates."""

    def __init__(self, cfg, state):
        self.cfg = cfg
        self.state = state
        self.current = __version__
        self._lock = threading.Lock()
        self.coord = None                  # the rules for scheduled jobs (coordinate.py), set by the app
        self._changelog: dict = {}
        self._changelog_busy = False
        # kept on disk, so the Changelog tab is there at once, also after Talon restarted
        self._changelog_file = os.path.join(os.path.dirname(os.path.abspath(cfg.state_file)), "changelog.json")

    # ------------------------------------------------------------ checking
    def check(self, force: bool = False) -> dict:
        cached = self.state.get("update_check") or {}
        if not force and cached and time.time() - cached.get("checked_at", 0) < self.interval() * 3600:
            return cached
        result = {"checked_at": time.time(), "error": None, "latest": None}
        try:
            rel = fetch_latest_release(self.cfg.repo)
            if rel.get("tag"):
                result.update(latest=rel["tag"].lstrip("v"), tag=rel["tag"], name=rel["name"],
                              notes=rel["notes"], url=rel["url"],
                              published_at=rel["published_at"])
        except UserError as e:
            result["error"] = str(e)
            if cached.get("latest"):          # keep the last good answer
                result = {**cached, "error": str(e), "checked_at": time.time()}
        self.state.update(lambda d: d.__setitem__("update_check", result))
        return result

    def changelog(self) -> dict:
        """Every version with its changes and release date, newest first, answered at once.

        The changes come with Talon (CHANGELOG.md is installed with it). GitHub is asked only
        when there is something new to learn: once after Talon was updated (the new entry and
        the release dates) and once when the update check found a newer version (what it brings,
        shown as New). In between the saved copy is used, without contacting anyone."""
        c = self._saved_changelog()
        due = self._changelog_due(c)
        if due:
            self.refresh_changelog_soon()
        if c.get("versions") and c.get("for") == self.current:
            versions = c["versions"]
        else:                                          # nothing saved for this version yet
            dates = {v["version"]: v.get("date") for v in c.get("versions") or []}
            versions = [{**v, "date": dates.get(v["version"])} for v in local_changelog()] or c.get("versions") or []
        return {"current": self.current, "versions": versions, "error": c.get("error"),
                "refreshing": due and self._changelog_busy}

    def _changelog_due(self, c: dict) -> bool:
        """Is there anything new on GitHub: Talon was updated, or a newer version is out that
        the saved copy does not have yet. A failed try waits an hour before the next."""
        if time.time() - c.get("failed_at", 0) < 3600:
            return False
        if not c.get("versions") or c.get("for") != self.current:
            return True
        latest = (self.state.get("update_check") or {}).get("latest")
        return bool(latest and is_newer(latest, self.current) and not any(v["version"] == latest for v in c["versions"]))

    def _saved_changelog(self) -> dict:
        if not self._changelog:
            try:
                with open(self._changelog_file) as fh:
                    data = json.load(fh)
                if isinstance(data, dict) and isinstance(data.get("versions"), list):
                    self._changelog = data
            except (OSError, ValueError):
                pass
        return self._changelog

    def _refresh_changelog(self) -> list:
        versions = self._fetch_changelog()
        self._changelog = {"versions": versions, "for": self.current, "at": time.time(), "error": None}
        try:
            write_atomic(self._changelog_file, json.dumps(self._changelog), 0o644)
        except OSError:
            pass
        return versions

    def refresh_changelog_soon(self) -> None:
        """Ask GitHub in the background (once at a time)."""
        if self._changelog_busy:
            return
        self._changelog_busy = True

        def work():
            try:
                self._refresh_changelog()
            except Exception as e:   # noqa: BLE001 - keep what is saved; try again in an hour
                self._changelog = {**self._changelog, "error": str(e), "failed_at": time.time()}
            finally:
                self._changelog_busy = False
        threading.Thread(target=work, daemon=True, name="changelog").start()

    def _fetch_changelog(self) -> list:
        known = {v["version"]: v.get("date") for v in self._saved_changelog().get("versions") or []}
        return fetch_changelog(self.cfg.repo, known=known)

    def interval(self) -> int:
        """Hours between automatic checks (0: never)."""
        h = self.state.get("update_interval")
        return h if h in INTERVAL_CHOICES else CHECK_INTERVAL // 3600

    def set_interval(self, hours) -> int:
        try:
            hours = int(hours)
        except (TypeError, ValueError):
            hours = -1
        if hours not in INTERVAL_CHOICES:
            raise UserError("Choose how often to check for updates")
        self.state.update(lambda d: d.__setitem__("update_interval", hours))
        return hours

    def auto_install(self) -> bool:
        return bool(self.state.get("update_auto_install"))

    def set_auto_install(self, on) -> bool:
        on = bool(on)
        self.state.update(lambda d: d.__setitem__("update_auto_install", on))
        return on

    def auto_time(self) -> str:
        t = self.state.get("update_auto_time")
        return t if isinstance(t, str) and TIME_RE.match(t) else AUTO_TIME

    def set_auto_time(self, t) -> str:
        t = str(t or "").strip()
        if not TIME_RE.match(t):
            raise UserError("Enter the time as hh:mm (24-hour)")
        self.state.update(lambda d: d.__setitem__("update_auto_time", t))
        return t

    def _auto_tried_at(self) -> float:
        tried = self.state.get("update_auto_tried")
        return float(tried.get("at") or 0) if isinstance(tried, dict) else 0.0   # older releases kept a version

    def auto_step(self, now: Optional[float] = None) -> Optional[str]:
        """The nightly automatic install, once per night in its window (the chosen time and
        two hours after). Asks GitHub first, whatever "How often to check" says, so a version
        that came out since the last check is installed too; a try that could not start is
        reported and tried again the next night. Returns what it did (for tests)."""
        now = time.time() if now is None else now
        hours = self.coord.window_hours() if self.coord else 2.0     # longer while it waits for running jobs
        if not self.auto_install() or not daily_window(self.auto_time(), now, self._auto_tried_at(), hours)[0]:
            return None
        if self.running():
            return None
        checked = (self.state.get("update_check") or {}).get("checked_at") or 0
        if self.cfg.update_check and now - checked > 1800:   # not every 5 minutes while it waits
            try:
                self.check(force=True)
            except Exception:   # noqa: BLE001 - the last good answer is kept
                pass
        info = self.info()
        if not info["available"]:
            return None                       # nothing new: looked again in the next 5 minutes
        # Talon restarts after installing: it waits for backups, scans, scripts and system updates
        if self.coord and not self.coord.may_start("talon_update")[0]:
            return "waiting"
        self.state.update(lambda d: d.__setitem__("update_auto_tried", {"version": info["latest"], "at": now}))
        try:
            self.start("system")
            return "started"
        except Exception as e:   # noqa: BLE001 - shown in Activity; tried again the next night
            self.state.log_activity("system", f"Automatic update to {info['latest']} could not start: {e}",
                                    "error", "updates")
            return "failed"

    def background_loop(self, stop: threading.Event) -> None:
        stop.wait(60)
        while not stop.is_set():
            if self.cfg.update_check and self._changelog_due(self._saved_changelog()):
                self.refresh_changelog_soon()              # only after an update, or when a new version is out
            if self.cfg.update_check and self.interval():
                try:
                    self.check()                  # only asks GitHub when the interval has passed
                except Exception:
                    pass
            try:
                self.auto_step()
            except Exception:   # noqa: BLE001 - never stops the loop
                pass
            stop.wait(300)

    def info(self) -> dict:
        c = self.state.get("update_check") or {}
        latest = c.get("latest")
        return {"current": self.current, "latest": latest,
                "available": bool(latest and is_newer(latest, self.current)),
                "name": c.get("name"), "notes": c.get("notes"), "url": c.get("url"),
                "published_at": c.get("published_at"), "checked_at": c.get("checked_at"),
                "error": c.get("error"), "repo": self.cfg.repo, "status": self.status(),
                "interval_hours": self.interval(), "auto_install": self.auto_install(), "auto_time": self.auto_time()}

    # ------------------------------------------------------------ status
    def status(self) -> dict:
        try:
            with open(self.cfg.update_status_file) as f:
                st = json.load(f)
        except (OSError, ValueError):
            return {"state": "idle"}
        if st.get("state") == "running" and time.time() - st.get("heartbeat", 0) > HEARTBEAT_TIMEOUT:
            st["state"] = "failed"
            st["error"] = "The updater stopped unexpectedly"
        return st

    def running(self) -> bool:
        return self.status().get("state") == "running"

    # ------------------------------------------------------------ how long updates take here
    def _remember(self, prev: dict) -> None:
        """Keeps how long each step of a finished update took (the last few), once."""
        t = prev.get("times") or {}
        if prev.get("state") != "success" or not all(isinstance(t.get(k), (int, float)) for k in STEP_ORDER + ["done"]):
            return
        took = {k: max(0.0, t[nxt] - t[k]) for k, nxt in zip(STEP_ORDER, STEP_ORDER[1:] + ["done"])}

        def add(d):
            runs = [r for r in d.get("update_timings", []) if r.get("at") != t["done"]]
            d["update_timings"] = ([{"at": t["done"], **took}] + runs)[:TIMINGS_KEPT]
        self.state.update(add)

    def expected(self) -> Optional[dict]:
        """Seconds each step usually takes on this NAS (the median of the last updates), or None."""
        runs = self.state.get("update_timings") or []
        if not runs:
            return None
        return {k: round(statistics.median(r[k] for r in runs), 1) for k in STEP_ORDER}

    # ------------------------------------------------------------ install
    def start(self, user: str) -> dict:
        with self._lock:
            if self.running():
                raise UserError("An update is already in progress")
            if user != "system" and self.coord and self.coord.rules()["one_installer"] and \
                    (self.coord.nas.osupdate.progress or {}).get("state") == "running":
                raise UserError("System updates are being installed. Update Talon when they are done.")
            info = self.info()
            if not info["available"]:
                raise UserError("No update available")
            if not os.path.isdir("/run/systemd/system") or not shutil.which("systemd-run"):
                raise UserError("Updating from the web interface requires systemd")
            tag = (self.state.get("update_check") or {}).get("tag")
            self._remember(self.status())
            initial = {"state": "running", "step": "starting", "from": self.current,
                       "target": info["latest"], "user": user, "started": time.time(),
                       "heartbeat": time.time(), "log": [f"Update to {tag} requested by {user}"],
                       "times": {"starting": time.time()}, "expect": self.expected()}
            write_atomic(self.cfg.update_status_file, json.dumps(initial), 0o600)
            python = os.path.join(self.cfg.prefix, "venv", "bin", "python")
            unit = f"talon-update-{int(time.time())}"
            run(["systemd-run", f"--unit={unit}", "--collect", "--quiet",
                 "--working-directory=/", f"--setenv=PYTHONPATH={self.cfg.prefix}/app",
                 "--setenv=PYTHONUNBUFFERED=1", "-p", "TimeoutStopSec=60",
                 python, "-m", "talon.updater", "--tag", tag, "--repo", self.cfg.repo,
                 "--port", str(self.cfg.port), "--prefix", self.cfg.prefix,
                 "--status", self.cfg.update_status_file])
            self.state.log_activity(user, f"Started update {self.current} → {info['latest']}",
                                    "warning")
            return initial


class DemoUpdater(Updater):
    """Simulated update for demo mode, including a fake service restart."""

    def __init__(self, cfg, state):
        super().__init__(cfg, state)
        self._status = {"state": "idle"}
        self.restarting_until = 0.0

    def _fetch_changelog(self) -> list:
        """The installed changelog, a release every three hours back from now, and the
        demo's pretend new version on top."""
        now = time.time()
        local = [{**v, "date": now - (i + 1) * 3 * 3600} for i, v in enumerate(local_changelog())]
        nxt = self.check().get("latest")
        new = [{"version": nxt, "items": ["A pretend new version, to try updates in the demo"], "date": now - 600}] if nxt and is_newer(nxt, self.current) else []
        return new + local

    def check(self, force: bool = False) -> dict:
        nxt = "1.1.0" if self.current == __version__ else self.current
        result = {"checked_at": time.time(), "error": None, "latest": nxt, "tag": f"v{nxt}",
                  "name": f"Talon v{nxt}", "url": None, "published_at": "2026-11-18T10:00:00Z",
                  "notes": "## What's new\n- Faster dashboard\n- Btrfs scrub scheduling\n"
                           "- Bug fixes and security updates"}
        self.state.update(lambda d: d.__setitem__("update_check", result))
        return result

    def background_loop(self, stop: threading.Event) -> None:
        self.check()

    def status(self) -> dict:
        return dict(self._status)

    def start(self, user: str) -> dict:
        info = self.info()
        if self.running():
            raise UserError("An update is already in progress")
        if not info["available"]:
            raise UserError("No update available")
        target = info["latest"]
        self._remember(self._status)
        self._status = {"state": "running", "step": "download", "from": self.current,
                        "target": target, "user": user, "started": time.time(),
                        "heartbeat": time.time(), "log": ["Downloading release…"],
                        "times": {}, "expect": self.expected()}

        def sim():
            for step, msg, secs in [("download", "Verifying release archive", 2),
                                    ("backup", "Backing up current version", 1.5),
                                    ("install", "Installing Talon " + target, 3),
                                    ("restart", "Restarting Talon service", 0)]:
                self._status.update(step=step, heartbeat=time.time())
                self._status["times"][step] = time.time()
                self._status["log"].append(msg)
                time.sleep(secs)
            self.restarting_until = time.time() + 5
            time.sleep(5)
            self.current = target
            self._status.update(state="success", step="done", finished=time.time())
            self._status["times"]["done"] = self._status["finished"]
            self._status["log"].append(f"Talon {target} is running")

        threading.Thread(target=sim, daemon=True).start()
        return self.status()


def health(updater: Updater) -> dict:
    return {"ok": True, "version": updater.current, "updating": updater.running()}


def read_status_file(path: str) -> dict:
    try:
        return json.loads(read_file(path) or "{}")
    except ValueError:
        return {}
