"""Small helpers: command execution, validation, atomic file writes."""
from __future__ import annotations

import os
import re
import subprocess
import tempfile
import time
from typing import Callable, Iterable, Optional, Sequence, Tuple

Logger = Callable[[str], None]


class CommandError(RuntimeError):
    def __init__(self, cmd: Sequence[str], code: int, stdout: str, stderr: str):
        self.cmd = list(cmd)
        self.code = code
        self.stdout = stdout
        self.stderr = stderr
        msg = (stderr or stdout or "").strip().splitlines()
        super().__init__(f"`{' '.join(cmd)}` failed ({code}): {msg[-1] if msg else 'no output'}")


class UserError(ValueError):
    """An error caused by invalid user input; shown verbatim in the UI."""


def run(cmd: Sequence[str], *, input: Optional[str] = None, check: bool = True,
        timeout: Optional[float] = 600, log: Optional[Logger] = None,
        env: Optional[dict] = None) -> subprocess.CompletedProcess:
    if log:
        log("$ " + " ".join(cmd))
    full_env = None
    if env:
        full_env = dict(os.environ)
        full_env.update(env)
    try:
        cp = subprocess.run(list(cmd), input=input, capture_output=True, text=True,
                            timeout=timeout, env=full_env)
    except FileNotFoundError as e:
        if check:
            raise CommandError(cmd, 127, "", f"command not found: {cmd[0]}") from e
        return subprocess.CompletedProcess(list(cmd), 127, "", f"command not found: {cmd[0]}")
    if log:
        out = (cp.stdout or "").strip()
        err = (cp.stderr or "").strip()
        if out:
            log(out[-4000:])
        if err:
            log(err[-4000:])
    if check and cp.returncode != 0:
        raise CommandError(cmd, cp.returncode, cp.stdout, cp.stderr)
    return cp


def write_atomic(path: str, content: str, mode: int = 0o644) -> None:
    d = os.path.dirname(path) or "."
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".talon-")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(content)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_file(path: str, default: str = "") -> str:
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return default


# ---- validation -----------------------------------------------------------

VOLUME_NAME_RE = re.compile(r"^[a-z][a-z0-9_-]{0,23}$")
SHARE_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")
USER_NAME_RE = re.compile(r"^[a-z_][a-z0-9_-]{0,31}$")
NFS_CLIENT_RE = re.compile(r"^(\*|[A-Za-z0-9*?.:_-]+(/[0-9]{1,3})?|@[A-Za-z0-9_.-]+)$")
DEVICE_RE = re.compile(r"^[A-Za-z0-9_-]+$")
RESERVED_SHARES = {"global", "homes", "printers", "print$", "ipc$"}


def require(pattern: re.Pattern, value: str, what: str) -> str:
    if not isinstance(value, str) or not pattern.match(value):
        raise UserError(f"Invalid {what}: {value!r}")
    return value


def human_bytes(n: float) -> str:
    """Like Windows and the web interface: 1 GB = 1024**3 bytes."""
    units = ["B", "KB", "MB", "GB", "TB", "PB"]
    i = 0
    while n >= 1024 and i < len(units) - 1:
        n /= 1024.0
        i += 1
    return f"{n:.1f} {units[i]}" if i else f"{int(n)} B"


def natural(text) -> list:
    """Sort key: alphabetical, case ignored, numbers in order ("Disk 2" before "Disk 10")."""
    return [int(p) if p.isdigit() else p.casefold() for p in re.split(r"(\d+)", str(text or ""))]


def by_name(items: Iterable[dict], key: str = "name") -> list:
    """Lists shown in Talon are alphabetical (by name, or another text field)."""
    return sorted(items, key=lambda x: natural(x.get(key)))


def unique(items: Iterable[str]) -> list:
    seen, out = set(), []
    for x in items:
        if x not in seen:
            seen.add(x)
            out.append(x)
    return out


# date and time formats (Settings → General); strftime patterns for emails and logs
DATE_FORMATS = {"dd-mm-yyyy": "%d-%m-%Y", "dd/mm/yyyy": "%d/%m/%Y", "dd.mm.yyyy": "%d.%m.%Y",
                "mm/dd/yyyy": "%m/%d/%Y", "yyyy-mm-dd": "%Y-%m-%d"}
TIME_FORMATS = {"24h": "%H:%M", "12h": "%I:%M %p"}


def date_pattern(settings: Optional[dict], with_time: bool = False) -> str:
    s = settings or {}
    d = DATE_FORMATS.get(s.get("date_format", ""), DATE_FORMATS["dd-mm-yyyy"])
    return f"{d} {TIME_FORMATS.get(s.get('time_format', ''), TIME_FORMATS['24h'])}" if with_time else d


TIME_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")


def daily_window(hhmm: str, now: float, last_run: float = 0.0, hours: float = 2.0) -> Tuple[bool, float]:
    """A job that runs once a day, starting at hh:mm (local time) and allowed to start until
    `hours` later (if the NAS was off or busy at hh:mm). Works across midnight.
    Returns (due now, when it starts next): due when inside the window and it has not run
    since the window opened; the next start is now when due, else the next hh:mm."""
    h, m = (int(x) for x in hhmm.split(":"))
    lt = time.localtime(now)
    start = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, h, m, 0, 0, 0, -1))
    if start > now:                                   # the latest window that opened
        start -= 86400
    due = now < start + hours * 3600 and last_run < start
    return due, (now if due else start + 86400)


# ------------------------------------------------------------ the visitor's real address
def _proxy(host: str) -> bool:
    """A peer that may forward requests for others: this computer or the home network
    (Cloudflare's cloudflared, a reverse proxy, a Docker bridge)."""
    import ipaddress
    try:
        a = ipaddress.ip_address(host)
    except ValueError:
        return False
    return a.is_loopback or a.is_private or a.is_link_local


def real_ip(request) -> str:
    """Who is really asking. Behind a Cloudflare tunnel every request comes from the
    tunnel's address, so failed sign-ins would lock everyone out and Activity would show
    127.0.0.1. Cloudflare passes the visitor's address in CF-Connecting-IP (other proxies
    in X-Forwarded-For); it is believed only when the request comes from a local proxy,
    so nobody on the internet can pretend to be someone else."""
    peer = request.client.host if request.client else ""
    if peer and _proxy(peer):
        def ok(a: str) -> bool:
            return bool(a) and len(a) <= 45 and all(c in "0123456789abcdefABCDEF.:" for c in a)
        cf = (request.headers.get("cf-connecting-ip") or "").strip()
        if ok(cf):
            return cf
        # each proxy adds the address it got the request from at the end; what comes
        # before may be made up by the visitor. So the last address that is not a
        # proxy of the home network (nginx, Caddy, Traefik, a Docker bridge) is theirs.
        hops = [h.strip() for h in (request.headers.get("x-forwarded-for") or "").split(",") if h.strip()]
        for h in reversed(hops):
            if ok(h) and not _proxy(h):
                return h
        if hops and ok(hops[-1]):
            return hops[-1]
    return peer or "?"


def via_tunnel(request) -> bool:
    """The request came through Cloudflare (or another proxy) from outside."""
    peer = request.client.host if request.client else ""
    return bool(peer and _proxy(peer) and (request.headers.get("cf-connecting-ip") or request.headers.get("x-forwarded-for")))
