"""WebDAV: the shared folders over HTTPS, at https://<nas>/dav/.

For apps that cannot use SMB from outside the home network, for example a photo
backup app on a phone through a Cloudflare tunnel, and for file managers that
speak WebDAV. Sign in with a Talon user name and password (local users; Entra ID
users have no password Talon knows). Each user sees the shared folders they may
open, with the same Read or Read & write access as over SMB, including folder
permissions. Deleted files go to the shared folder's recycle bin when it is on.

The iPhone app also asks for picture previews (GET ?thumb=<size>), searches by name
(GET <folder>/?search=<text>, JSON) and shows the recycle bin (/dav/?recycle=list,
restore, delete: JSON; users see what they deleted themselves, administrators all) and finds
duplicates in the user's own folder (/dav/?duplicates=info, scan, stop, apply, undo: JSON).

Implements what clients use: OPTIONS, PROPFIND (depth 0 and 1), GET/HEAD (with
ranges), PUT, DELETE, MKCOL, MOVE, COPY, PROPPATCH and LOCK/UNLOCK (advisory, for
Windows and macOS Finder)."""
from __future__ import annotations

import asyncio
import base64
import email.utils
import errno
import hashlib
import html
import json
import mimetypes
import os
import secrets
import shutil
import tempfile
import threading
import time
import urllib.parse
from collections import deque
from typing import Dict, List, Optional, Tuple
from xml.etree import ElementTree as ET

from starlette.requests import Request

from . import thumbs
from .util import UserError, real_ip, via_tunnel, write_atomic
from .restore import KEEP_DAYS, RECYCLE
from .folderperms import has_default_acl
from starlette.responses import FileResponse, JSONResponse, Response


PREFIX = "/dav"
HIDDEN = {".recycle", ".versions", ".talon-quarantine", ".talon-thumbs", "lost+found"}
# administrators also see each mounted volume as "Volume <name>" (a shared folder's name
# cannot contain a space, so it never clashes with one)
VOLUME_PREFIX = "Volume "
ORDER = {"none": 0, "ro": 1, "rw": 2}
AUTH_CACHE_SECONDS = 300
FAIL_LIMIT, FAIL_WINDOW = 10, 300
# the app shows this many duplicate groups at a time (the biggest first)
DUP_GROUPS = 300
# a search stops after this many matches or seconds, so a huge volume cannot keep the NAS busy
SEARCH_MAX, SEARCH_SECONDS = 200, 8
# live view for administrators (Dashboard, Services → WebDAV → Connections): a user counts as
# uploading while a file arrives or within UPLOADING_GAP seconds of the last one; uploads more
# than SESSION_GAP apart start a new batch; clients unseen for a day are forgotten
UPLOADING_GAP, SESSION_GAP, FORGET_AFTER, SPEED_WINDOW = 20, 600, 86400, 10
# an upload that sends nothing for this long is ended (a phone that slept or lost its network
# mid-upload leaves the connection open); the dashboard stops calling it uploading sooner
PUT_IDLE, SILENT_AFTER = 180, 60


class DavError(Exception):
    def __init__(self, status: int, text: str = ""):
        super().__init__(text)
        self.status = status
        self.text = text


def _http_date(ts: float) -> str:
    return email.utils.formatdate(ts, usegmt=True)


def _iso(ts: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts))


def _etag(st: os.stat_result) -> str:
    return '"%x-%x"' % (int(st.st_mtime * 1000), st.st_size)


def _request_path(req: Request) -> str:
    """The request's path, decoded once from what the client sent (raw_path), so a name
    with "%20" in it stays itself whichever server runs Talon."""
    raw = req.scope.get("raw_path")
    if raw:
        return urllib.parse.unquote(raw.decode("utf-8", "replace").split("?", 1)[0])
    return req.scope.get("path", "")


class WebDav:
    """An ASGI app mounted at /dav."""

    def __init__(self, nas, platform, demo: bool = False):
        self.nas = nas
        self.p = platform
        self.demo = demo
        self._auth: Dict[str, Tuple[str, float]] = {}       # hash of the header -> (user, until)
        self._fails: Dict[str, List[float]] = {}
        self._locks: Dict[str, str] = {}
        self._lock = threading.Lock()
        self._counts: Dict[Tuple[str, str, str], int] = {}
        self._counts_flushed = time.time()
        self._users_cache: Tuple[float, Dict[str, dict]] = (0.0, {})
        # user -> what they are doing; kept on disk, so the dashboard still knows after a restart
        self._live_file = os.path.join(os.path.dirname(os.path.abspath(nas.cfg.state_file)), "webdav-live.json")
        self._live: Dict[str, dict] = self._load_live()
        self._live_saved = 0.0
        self._live_dirty = False

    def _load_live(self) -> Dict[str, dict]:
        try:
            with open(self._live_file) as f:
                saved = json.load(f)
        except (OSError, ValueError):
            return {}
        now = time.time()
        out = {}
        for user, e in (saved or {}).items():
            if isinstance(e, dict) and now - float(e.get("last_seen", 0)) < FORGET_AFTER:
                out[user] = {**e, "active": 0, "speed": deque()}     # nothing is being sent after a restart
        return out

    def _save_live(self, force: bool = False) -> None:
        """At most every 15 seconds (and when the dashboard asks), so the next start knows."""
        now = time.time()
        with self._lock:
            if not self._live_dirty or (not force and now - self._live_saved < 15):
                return
            data = {u: {k: v for k, v in e.items() if k != "speed"} for u, e in self._live.items()}
            self._live_saved, self._live_dirty = now, False
        try:
            write_atomic(self._live_file, json.dumps(data), 0o600)
        except OSError:
            pass

    def forget(self, user: str) -> None:
        """A user was changed, disabled or deleted: their sign-ins are checked again at once."""
        with self._lock:
            self._auth = {k: v for k, v in self._auth.items() if v[0] != user}
        self._users_cache = (0.0, {})

    def _users(self, fresh: bool = False) -> Dict[str, dict]:
        """The local users, refreshed every 30 seconds (each request needs them)."""
        at, users = self._users_cache
        if fresh or time.time() - at > 30:
            users = {u["name"]: u for u in self.nas.users()}
            self._users_cache = (time.time(), users)
        return users

    # ------------------------------------------------------------ on / off
    def enabled(self) -> bool:
        return bool((self.nas.state.get("webdav") or {}).get("enabled"))

    def set_enabled(self, on: bool, user: str) -> None:
        self.nas.state.update(lambda d: d.__setitem__("webdav", {"enabled": bool(on)}))
        self.nas.state.log_activity(user, f"WebDAV {'enabled' if on else 'disabled'}", "info", "services")

    def service_info(self) -> dict:
        on = self.enabled()
        return {"id": "webdav", "unit": None, "installed": True, "active": on, "enabled": on,
                "label": "WebDAV", "description": "Files over HTTPS for apps and remote access", "app": True}

    # ------------------------------------------------------------ ASGI
    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return
        request = Request(scope, receive)
        try:
            resp = await self._handle(request)
        except DavError as e:
            resp = Response(e.text, status_code=e.status, media_type="text/plain")
            if e.status == 401:
                resp.headers["WWW-Authenticate"] = 'Basic realm="Talon", charset="UTF-8"'
        except PermissionError:
            resp = Response("Forbidden", status_code=403)
        except FileNotFoundError:
            resp = Response("Not found", status_code=404)
        except UserError as e:
            resp = Response(str(e), status_code=400, media_type="text/plain")
        except OSError as e:
            if e.errno == errno.ENOSPC:
                resp = Response("The NAS is full", status_code=507, media_type="text/plain")
            elif e.errno == errno.EDQUOT:
                resp = Response("Your storage quota on the NAS is used up", status_code=507, media_type="text/plain")
            else:
                resp = Response(f"The NAS could not do this: {e.strerror or e}", status_code=500, media_type="text/plain")
        resp.headers["DAV"] = "1, 2"
        # Settings → Date format, so apps name folders the same way (the iPhone app's photo backup)
        resp.headers["X-Talon-Date-Format"] = (self.nas.state.get("settings") or {}).get("date_format") or "dd-mm-yyyy"
        resp.headers["MS-Author-Via"] = "DAV"
        # the same on every address of this NAS (home network, tunnel): the iPhone app checks
        # that its home and away addresses lead to the same NAS before it sends the password
        resp.headers["X-Talon-Id"] = self.nas_id()
        await resp(scope, receive, send)

    def nas_id(self) -> str:
        """A random id for this NAS, made once and kept in the state."""
        nid = getattr(self, "_nid", None) or self.nas.state.get("nas_id")
        if not nid:
            new = secrets.token_hex(16)
            nid = self.nas.state.update(lambda d: d.setdefault("nas_id", new))
        self._nid = nid
        return nid

    async def _handle(self, req: Request) -> Response:
        if not self.enabled():
            raise DavError(404, "WebDAV is turned off. An administrator can turn it on under Services.")
        if req.method == "OPTIONS" and not req.headers.get("authorization"):
            return self._options()
        user = await self._user(req)
        self._seen(req, user)
        self._flush_counts()
        rel = self._rel(_request_path(req))
        m = req.method.upper()
        if m == "OPTIONS":
            return self._options()
        if m == "PROPFIND":
            return await self._propfind(req, user, rel)
        if "recycle" in req.query_params and not rel:
            return await self._recycle(req, user, req.query_params.get("recycle", ""))
        if "duplicates" in req.query_params and not rel:
            return await self._duplicates(req, user, req.query_params.get("duplicates", ""))
        if m == "GET" and "search" in req.query_params:
            return await self._search(user, rel, req.query_params.get("search", ""))
        if m == "GET" and req.query_params.get("thumb"):
            return await self._thumb(user, rel, req.query_params.get("thumb", "64"))
        if m in ("GET", "HEAD"):
            return self._get(req, user, rel)
        if m == "PUT":
            return await self._put(req, user, rel)
        if m == "DELETE":
            return self._delete(user, rel)
        if m == "MKCOL":
            return self._mkcol(user, rel)
        if m in ("MOVE", "COPY"):
            return self._move_copy(req, user, rel, m == "MOVE")
        if m == "PROPPATCH":
            return await self._proppatch(req, user, rel)
        if m == "LOCK":
            return await self._lock_(req, user, rel)
        if m == "UNLOCK":
            return Response(status_code=204)
        raise DavError(405, "Method not allowed")

    def _options(self) -> Response:
        return Response(status_code=200, headers={
            "Allow": "OPTIONS, PROPFIND, PROPPATCH, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, LOCK, UNLOCK",
            "Content-Length": "0"})

    # ------------------------------------------------------------ sign-in
    async def _user(self, req: Request) -> str:
        ip = real_ip(req)   # behind a tunnel: the visitor, so a lockout only hits them
        hdr = req.headers.get("authorization", "")
        if not hdr.lower().startswith("basic "):
            raise DavError(401, "Sign in with your Talon user name and password")
        key = hashlib.sha256(hdr.encode()).hexdigest()
        now = time.time()
        with self._lock:
            hit = self._auth.get(key)
            if hit and hit[1] > now:
                return hit[0]
            fails = [t for t in self._fails.get(ip, []) if now - t < FAIL_WINDOW]
            self._fails[ip] = fails
        if len(fails) >= FAIL_LIMIT:
            raise DavError(429, "Too many failed sign-ins. Try again in 5 minutes.")
        try:
            user, _, password = base64.b64decode(hdr[6:]).decode("utf-8").partition(":")
        except (ValueError, UnicodeDecodeError):
            raise DavError(401, "Invalid sign-in") from None
        user = user.strip().lower()
        known = self._users()
        if user not in known:                  # a user added in the last 30 seconds
            known = self._users(fresh=True)
        ok = user in known and not known[user].get("disabled") and await _threaded(self.p.authenticate, user, password)
        if not ok:
            with self._lock:
                self._fails.setdefault(ip, []).append(now)
            self.nas.state.log_activity(user or "?", f"Failed WebDAV sign-in from {ip}", "warning", "signin")
            try:
                self.nas.notifier.login_failed(user, ip)
            except Exception:   # noqa: BLE001
                pass
            raise DavError(401, "Wrong user name or password")
        with self._lock:
            self._auth[key] = (user, now + AUTH_CACHE_SECONDS)
            if len(self._auth) > 500:
                self._auth = {k: v for k, v in self._auth.items() if v[1] > now}
        return user

    # ------------------------------------------------------------ paths and access
    @staticmethod
    def _rel(path: str) -> List[str]:
        """The path inside /dav as parts: [] is the list of shared folders. `path` is
        decoded already, once: decoding it again would turn a name like "My%20Doc.pdf"
        into another one."""
        if path.startswith(PREFIX):
            path = path[len(PREFIX):]
        parts = [p for p in path.split("/") if p not in ("", ".")]
        if any(p == ".." or "\x00" in p for p in parts):
            raise DavError(400, "Invalid path")
        if any(p in HIDDEN for p in parts):
            raise DavError(404, "Not found")
        return parts

    def _admin(self, user: str) -> bool:
        return bool((self._users().get(user) or {}).get("admin"))

    def _access(self, user: str, share: dict) -> str:
        if self._admin(user):                     # administrators may open every shared folder
            return "rw"
        groups = set((self._users().get(user) or {}).get("groups", []))
        best = share.get("users", {}).get(user, "none")
        for g, a in share.get("groups", {}).items():
            if g == self.nas.cfg.users_group or g in groups:
                if ORDER.get(a, 0) > ORDER.get(best, 0):
                    best = a
        return best

    def _share_dir(self, s: dict) -> Optional[str]:
        """The folder of a shared folder; in demo mode inside the Files sandbox."""
        if not s.get("path"):
            return None
        if not self.demo:
            return s["path"]
        vol = (self.nas.state.get("volumes") or {}).get(s["volume"]) or {}
        rel = os.path.relpath(s["path"], vol.get("mountpoint") or "/")
        path = os.path.join(self.nas.files._root(s["volume"]), rel)
        os.makedirs(path, exist_ok=True)
        return path

    def _shares(self, user: str) -> Dict[str, Tuple[dict, str]]:
        out = {}
        for s in self.nas.shares():
            s = {**s, "path": self._share_dir(s)}
            if s["path"] and os.path.isdir(s["path"]):
                a = self._access(user, s)
                if a != "none":
                    out[s["name"]] = (s, a)
        if (self._users().get(user) or {}).get("admin"):
            out.update(self._volumes())
        return out

    def _volumes(self) -> Dict[str, Tuple[dict, str]]:
        """Whole volumes, for administrators: any folder on them, e.g. for a photo backup
        that is not in a shared folder. Deleted items go to the volume's recycle bin."""
        out = {}
        for v in self.nas.files.volumes():
            if not v["mounted"]:
                continue
            try:
                path = self.nas.files._root(v["name"])
            except Exception:   # noqa: BLE001 - a volume that is not available right now
                continue
            if os.path.isdir(path):
                name = VOLUME_PREFIX + v["name"]
                out[name] = ({"name": name, "path": path, "volume": v["name"], "users": {}, "groups": {},
                              "smb": {"recycle_bin": True}}, "rw")
        return out

    def _resolve(self, user: str, parts: List[str], write: bool = False) -> Tuple[str, dict, str]:
        """(filesystem path, share, access) for a path inside a shared folder."""
        if not parts:
            raise DavError(403, "Choose a shared folder")
        shares = self._shares(user)
        hit = next((v for k, v in shares.items() if k.lower() == parts[0].lower()), None)
        if not hit:
            raise DavError(404, "Not found")
        share, access = hit
        root = os.path.realpath(share["path"])
        target = os.path.join(root, *parts[1:])
        real = os.path.realpath(target)
        if real != root and not real.startswith(root + os.sep):
            raise DavError(403, "Outside the shared folder")
        access = self._folder_access(user, share, root, target, access)
        if access == "none":                                  # a folder with custom permissions
            raise DavError(404, "Not found")
        if write and access != "rw":
            raise DavError(403, "You can only read this folder")
        return target, share, access

    def _check_inside(self, user: str, share: dict, root: str, path: str, access: str, need: str) -> None:
        """A folder that is copied, moved or deleted as a whole: every folder inside it with
        custom permissions must allow this user `need` too, else they would get around them."""
        perms = getattr(self.nas, "folder_perms", None)
        if not perms or self._admin(user) or not os.path.isdir(path) or os.path.islink(path):
            return
        base = os.path.realpath(path)
        for key in perms.rules():
            vol, _, rel = key.partition(":")
            try:
                folder, _r = self.nas.files.resolve(vol, rel, must_exist=False)
            except UserError:
                continue
            if folder.startswith(base + os.sep) and \
                    ORDER.get(perms.effective(user, root, folder, access), 0) < ORDER[need]:
                raise DavError(403, "A folder inside has its own permissions that don't allow this")

    def _vol_rel(self, share: dict, path: str) -> Optional[str]:
        """The path relative to its volume (how folder permissions are kept), or None."""
        try:
            return os.path.relpath(path, os.path.realpath(self.nas.files._root(share["volume"])))
        except Exception:   # noqa: BLE001 - a volume that is not available right now
            return None

    def _discard(self, user: str, share: dict, target: str) -> Optional[str]:
        """Deletes: to the shared folder's recycle bin when it has one (where it went, for
        Undo), else for good. Folder permissions inside it are forgotten."""
        root = os.path.realpath(share["path"])
        perms = getattr(self.nas, "folder_perms", None)
        vrel = self._vol_rel(share, target)
        if perms and vrel:
            perms.removed(share["volume"], vrel)
        if (share.get("smb") or {}).get("recycle_bin"):
            # the same as Files: each file inside is marked as deleted now (the bin's 30 days
            # count from then) and keeps its modified date; a second one with the same name
            # is "Copy #2 of …", which Restore puts back under its own name
            return self.nas.files._to_bin(root, target, user)
        if os.path.isdir(target) and not os.path.islink(target):
            shutil.rmtree(target)
        else:
            os.unlink(target)
        return None

    def _folder_access(self, user: str, share: dict, root: str, target: str, access: str) -> str:
        """Folder permissions (Files → Permissions) can narrow what the share allows."""
        perms = getattr(self.nas, "folder_perms", None)
        if not perms or self._admin(user):
            return access
        return perms.effective(user, root, target, access)

    def _href(self, parts: List[str], is_dir: bool) -> str:
        h = PREFIX + "/" + "/".join(urllib.parse.quote(p) for p in parts)
        return h + "/" if is_dir and not h.endswith("/") else h

    # ------------------------------------------------------------ PROPFIND
    async def _propfind(self, req: Request, user: str, parts: List[str]) -> Response:
        depth = req.headers.get("depth", "1")
        await req.body()
        entries: List[Tuple[List[str], Optional[os.stat_result], Optional[str]]] = []
        if not parts:
            entries.append(([], None, None))
            if depth != "0":
                for name, (share, _a) in sorted(self._shares(user).items(), key=lambda x: x[0].lower()):
                    entries.append(([name], os.stat(share["path"]), share["path"]))
        else:
            target, share, access = self._resolve(user, parts)
            if not os.path.lexists(target):
                raise DavError(404, "Not found")
            parts = [share["name"]] + parts[1:]
            st = os.stat(target)
            entries.append((parts, st, target))
            if depth != "0" and os.path.isdir(target):
                root = os.path.realpath(share["path"])
                admin = self._admin(user)
                with os.scandir(target) as it:
                    for e in sorted(it, key=lambda e: e.name.lower()):
                        if e.name in HIDDEN or e.name.startswith(".talon-upload-"):
                            continue
                        # a folder with custom permissions this user may not open: not even its name
                        if not admin and e.is_dir(follow_symlinks=False) and \
                                self._folder_access(user, share, root, e.path, access) == "none":
                            continue
                        try:
                            entries.append((parts + [e.name], e.stat(), e.path))
                        except OSError:
                            continue
        root = ET.Element("{DAV:}multistatus")
        for p, st, path in entries:
            r = ET.SubElement(root, "{DAV:}response")
            is_dir = st is None or (st is not None and _isdir(st))
            ET.SubElement(r, "{DAV:}href").text = self._href(p, is_dir)
            ps = ET.SubElement(r, "{DAV:}propstat")
            prop = ET.SubElement(ps, "{DAV:}prop")
            ET.SubElement(prop, "{DAV:}displayname").text = p[-1] if p else "Talon"
            rt = ET.SubElement(prop, "{DAV:}resourcetype")
            if is_dir:
                ET.SubElement(rt, "{DAV:}collection")
            if st is not None:
                ET.SubElement(prop, "{DAV:}getlastmodified").text = _http_date(st.st_mtime)
                ET.SubElement(prop, "{DAV:}creationdate").text = _iso(st.st_ctime)
                ET.SubElement(prop, "{DAV:}getetag").text = _etag(st)
                if not is_dir:
                    ET.SubElement(prop, "{DAV:}getcontentlength").text = str(st.st_size)
                    ET.SubElement(prop, "{DAV:}getcontenttype").text = mimetypes.guess_type(p[-1])[0] or "application/octet-stream"
                elif path:
                    try:
                        vfs = os.statvfs(path)
                        ET.SubElement(prop, "{DAV:}quota-available-bytes").text = str(vfs.f_bavail * vfs.f_frsize)
                        ET.SubElement(prop, "{DAV:}quota-used-bytes").text = str((vfs.f_blocks - vfs.f_bfree) * vfs.f_frsize)
                    except OSError:
                        pass
            sl = ET.SubElement(prop, "{DAV:}supportedlock")
            le = ET.SubElement(sl, "{DAV:}lockentry")
            ET.SubElement(ET.SubElement(le, "{DAV:}lockscope"), "{DAV:}exclusive")
            ET.SubElement(ET.SubElement(le, "{DAV:}locktype"), "{DAV:}write")
            ET.SubElement(ps, "{DAV:}status").text = "HTTP/1.1 200 OK"
        return _xml(root)

    # ------------------------------------------------------------ recycle bin (?recycle=…)
    async def _recycle(self, req: Request, user: str, action: str) -> Response:
        if action == "list":
            return JSONResponse(await _threaded(self._bin, user))
        if req.method.upper() != "POST" or action not in ("restore", "delete"):
            raise DavError(405, "Method not allowed")
        try:
            body = json.loads((await req.body()) or b"{}")
            picked = [(str(i["volume"]), str(i["id"])) for i in body.get("items") or []]
        except (ValueError, KeyError, TypeError):
            raise DavError(400, "Invalid request")
        n = await _threaded(self._bin_change, user, action, picked)
        return JSONResponse({"restored" if action == "restore" else "deleted": n})

    def _bin_place(self, user: str, volume: str, vid: str, admin: bool,
                   shares: Dict[str, Tuple[dict, str]]) -> Optional[Tuple[List[str], str]]:
        """For a recycle bin item: (where it was, as a /dav path, and who deleted it),
        or None when this user may not see it. Users see what they deleted themselves
        in shared folders they may still change; administrators see everything."""
        parts = os.path.normpath(vid).split(os.sep)
        if RECYCLE not in parts:            # OneDrive's previous versions: on the Browser page only
            return None
        i = parts.index(RECYCLE)
        if i + 2 >= len(parts):
            return None
        by, was = parts[i + 1], parts[:i] + parts[i + 2:-1]
        if admin:
            return [VOLUME_PREFIX + volume] + was, by
        if by != user:
            return None
        for name, (s, access) in shares.items():
            folder = [p for p in str(s.get("folder") or "").split("/") if p]
            if s.get("volume") == volume and access == "rw" and parts[:i] == folder:
                return [name] + was[len(folder):], by
        return None

    def _bin(self, user: str) -> dict:
        out: List[dict] = []
        restore = self.nas.restore
        admin, shares = self._admin(user), self._shares(user)
        for v in self.nas.files.volumes():
            if not v["mounted"]:
                continue
            try:
                items = restore.bin(v["name"])["items"]
            except Exception:   # noqa: BLE001 - a volume that is not available right now
                continue
            for it in items:
                hit = self._bin_place(user, v["name"], it["id"], admin, shares)
                if hit:
                    out.append({"volume": v["name"], "id": it["id"], "name": it["name"], "was_in": hit[0],
                                "by": it["by"], "deleted": it["deleted"], "size": it["size"]})
        out.sort(key=lambda i: -i["deleted"])
        return {"keep_days": KEEP_DAYS, "items": out}

    def _bin_change(self, user: str, action: str, picked: List[Tuple[str, str]]) -> int:
        by_volume: Dict[str, List[str]] = {}
        admin, shares = self._admin(user), self._shares(user)
        for volume, vid in picked:
            if not self._bin_place(user, volume, vid, admin, shares):
                raise DavError(403, "You may not change this item")
            by_volume.setdefault(volume, []).append(vid)
        n = 0
        for volume, ids in by_volume.items():
            try:
                if action == "restore":
                    n += self.nas.restore.restore_items(volume, ids)
                else:
                    n += self.nas.restore.delete_items(volume, ids)
            except Exception as e:   # noqa: BLE001 - UserError and friends
                raise DavError(400, str(e))
        if n:
            what = "Restored" if action == "restore" else "Deleted for good"
            self.nas.state.log_activity(user, f"WebDAV: {what} {n} item{'s' if n != 1 else ''} from the recycle bin",
                                        "info", "files")
        return n

    # ------------------------------------------------------------ duplicates (?duplicates=…)
    async def _duplicates(self, req: Request, user: str, action: str) -> Response:
        """Duplicates in the user's own folder (see dupes.py): only folders nobody else may
        open are searched and changed, whoever asks. The same checks as on the web page."""
        d = self.nas.duplicates
        if action == "info" and req.method.upper() == "GET":
            info = await _threaded(d.info, user, True)
            res = info.get("result")
            if res and len(res["groups"]) > DUP_GROUPS:           # the biggest first; the rest after a fix
                res["more"] = len(res["groups"]) - DUP_GROUPS
                res["groups"] = res["groups"][:DUP_GROUPS]
            return JSONResponse(info)
        if req.method.upper() != "POST" or action not in ("scan", "stop", "apply", "undo"):
            raise DavError(405, "Method not allowed")
        try:
            body = json.loads((await req.body()) or b"{}")
            if not isinstance(body, dict):
                raise ValueError
        except ValueError:
            raise DavError(400, "Invalid request")
        try:
            if action == "scan":
                return JSONResponse(await _threaded(d.scan, user, user, True))
            if action == "stop":
                if (d.progress.get("user") == user and d.progress.get("own")):
                    d.stop()
                return JSONResponse({"ok": True})
            if action == "apply":
                return JSONResponse(await _threaded(d.apply, user, str(body.get("scan") or ""),
                                                    body.get("choices") or [], user, True))
            return JSONResponse(await _threaded(d.undo, user, str(body.get("fix") or ""), user, True))
        except UserError as e:
            raise DavError(400, str(e))

    # ------------------------------------------------------------ search (?search=<text>)
    async def _search(self, user: str, parts: List[str], query: str) -> Response:
        """Files and folders whose name contains the text, in a folder and everything below it
        (or in everything the user may open), nearest first. Same access as browsing."""
        q = query.strip().lower()
        if len(q) < 2:
            raise DavError(400, "Type at least 2 characters")
        roots: List[Tuple[List[str], str, dict, str]] = []
        if not parts:
            # volumes first (administrators): a shared folder inside one is then not searched twice
            for name, (share, a) in sorted(self._shares(user).items(),
                                           key=lambda x: (not x[0].startswith(VOLUME_PREFIX), x[0].lower())):
                roots.append(([name], share["path"], share, a))
        else:
            target, share, a = self._resolve(user, parts)
            if not os.path.isdir(target):
                raise DavError(404, "Not found")
            roots.append(([share["name"]] + parts[1:], target, share, a))
        found, more = await _threaded(self._find, user, roots, q)
        return JSONResponse({"results": found, "more": more})

    def _find(self, user: str, roots: List[Tuple[List[str], str, dict, str]], q: str) -> Tuple[List[dict], bool]:
        out: List[dict] = []
        done: List[str] = []
        admin = self._admin(user)
        deadline = time.monotonic() + SEARCH_SECONDS
        for base, path, share, access in roots:
            real = os.path.realpath(path)
            if any(real == d or real.startswith(d + os.sep) for d in done):
                continue
            done.append(real)
            share_root = os.path.realpath(share["path"])
            todo = deque([(base, path)])
            while todo:
                if time.monotonic() > deadline:
                    return out, True
                where, folder = todo.popleft()
                try:
                    with os.scandir(folder) as it:
                        entries = sorted(it, key=lambda e: e.name.lower())
                except OSError:
                    continue
                for e in entries:
                    if e.name in HIDDEN or e.name.startswith(".talon-upload-"):
                        continue
                    try:
                        st = e.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    is_dir = _isdir(st)
                    if is_dir and not admin and self._folder_access(user, share, share_root, e.path, access) == "none":
                        continue                                  # a folder with custom permissions
                    if q in e.name.lower():
                        out.append({"path": where + [e.name], "folder": is_dir,
                                    "size": None if is_dir else st.st_size, "modified": st.st_mtime})
                        if len(out) >= SEARCH_MAX:
                            return out, True
                    if is_dir:
                        todo.append((where + [e.name], e.path))
        return out, False

    # ------------------------------------------------------------ previews (?thumb=<size>)
    async def _thumb(self, user: str, parts: List[str], size: str) -> Response:
        """A small preview of a picture, like the Browser page's (the iPhone app's file list):
        made one at a time and saved on the volume (see thumbs.py)."""
        if len(parts) < 2:
            raise DavError(404, "No preview")
        target, share, _a = self._resolve(user, parts)
        if not os.path.isfile(target):
            raise DavError(404, "Not found")
        try:
            cache = os.path.join(self.nas.files._root(share["volume"]), thumbs.CACHE_DIR)
        except Exception:   # noqa: BLE001 - no volume (or not available): memory only
            cache = None
        hit = await _threaded(thumbs.thumbnail, target, int(size) if size.isdigit() else 64, cache)
        if not hit:
            raise DavError(404, "No preview")
        data, etag = hit
        return Response(data, media_type="image/jpeg",
                        headers={"ETag": f'"{etag}"', "Cache-Control": "private, max-age=2592000"})

    # ------------------------------------------------------------ GET
    def _get(self, req: Request, user: str, parts: List[str]) -> Response:
        if not parts:
            return self._listing(user, [], [(n, True) for n in sorted(self._shares(user), key=str.lower)])
        target, share, access = self._resolve(user, parts)
        if not os.path.exists(target):
            raise DavError(404, "Not found")
        if os.path.isdir(target):
            root, admin = os.path.realpath(share["path"]), self._admin(user)
            items = sorted(((e.name, e.is_dir()) for e in os.scandir(target)
                            if e.name not in HIDDEN and not e.name.startswith(".talon-upload-")
                            and (admin or not e.is_dir(follow_symlinks=False)
                                 or self._folder_access(user, share, root, e.path, access) != "none")),
                           key=lambda x: (not x[1], x[0].lower()))
            return self._listing(user, [share["name"]] + parts[1:], items)
        st = os.stat(target)
        return FileResponse(target, stat_result=st, headers={"ETag": _etag(st), "Last-Modified": _http_date(st.st_mtime)},
                            content_disposition_type="inline")

    def _listing(self, user: str, parts: List[str], items: List[Tuple[str, bool]]) -> Response:
        rows = "".join(f'<li><a href="{html.escape(self._href(parts + [n], d))}">{html.escape(n)}{"/" if d else ""}</a></li>' for n, d in items)
        up = f'<p><a href="{html.escape(self._href(parts[:-1], True))}">↑ Up</a></p>' if parts else ""
        title = html.escape("/" + "/".join(parts))
        return Response(f"<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'>"
                        f"<title>Talon WebDAV {title}</title><body style='font:15px system-ui;margin:24px'>"
                        f"<h3>{title}</h3>{up}<ul>{rows}</ul><p style='color:#888'>Signed in as {html.escape(user)}</p>",
                        media_type="text/html")

    # ------------------------------------------------------------ PUT
    async def _put(self, req: Request, user: str, parts: List[str]) -> Response:
        if len(parts) < 2:
            raise DavError(403, "Files go inside a shared folder")
        target, share, _a = self._resolve(user, parts, write=True)
        if os.path.isdir(target):
            raise DavError(405, "A folder with this name exists")
        parent = os.path.dirname(target)
        if not os.path.isdir(parent):
            raise DavError(409, "The folder does not exist")
        existed = os.path.exists(target)
        folder = "/".join(parts[:-1])
        self._upload_start(user, parts[-1], folder)
        ok = False
        fd, tmp = tempfile.mkstemp(prefix=".talon-upload-", dir=parent)
        try:
            with os.fdopen(fd, "wb") as f:
                chunks = req.stream().__aiter__()
                while True:
                    try:
                        chunk = await asyncio.wait_for(chunks.__anext__(), PUT_IDLE)
                    except StopAsyncIteration:
                        break
                    except asyncio.TimeoutError:
                        raise DavError(408, "The upload stopped sending data") from None
                    f.write(chunk)
                    self._upload_bytes(user, len(chunk))
            mtime = req.headers.get("x-oc-mtime")              # Nextcloud-style clients send the original date
            if mtime and mtime.isdigit():
                os.utime(tmp, (time.time(), int(mtime)))
            os.replace(tmp, target)
            ok = True
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
        finally:
            self._upload_end(user, ok, os.path.getsize(target) if ok else 0)
        self._own(target, user)
        self._count(user, share["name"], "uploaded")
        st = os.stat(target)
        headers = {"ETag": _etag(st)}
        if req.headers.get("x-oc-mtime"):
            headers["X-OC-MTime"] = "accepted"
        return Response(status_code=204 if existed else 201, headers=headers)

    def _own(self, path: str, user: str) -> None:
        """Like Samba: owned by the user, group NAS users, readable and writable for the group."""
        if self.demo or os.geteuid() != 0:
            return
        try:
            import grp
            import pwd
            uid = pwd.getpwnam(user).pw_uid
            gid = grp.getgrnam(self.nas.cfg.users_group).gr_gid
            os.chown(path, uid, gid)
            if not has_default_acl(os.path.dirname(path)):       # else the folder permissions decide
                os.chmod(path, 0o2775 if os.path.isdir(path) else 0o664)
        except (KeyError, OSError):
            pass

    # ------------------------------------------------------------ DELETE / MKCOL
    def _delete(self, user: str, parts: List[str]) -> Response:
        if len(parts) < 2:
            raise DavError(403, "Shared folders cannot be deleted here")
        target, share, access = self._resolve(user, parts, write=True)
        if not os.path.lexists(target):
            raise DavError(404, "Not found")
        root = os.path.realpath(share["path"])
        self._check_inside(user, share, root, target, access, "rw")
        dest = self._discard(user, share, target)
        self._count(user, share["name"], "deleted")
        # tells the app where it went, for its Undo button
        vid = self._vol_rel(share, dest) if dest else None
        return Response(status_code=204, headers={"X-Talon-Recycled": urllib.parse.quote(f"{share['volume']}/{vid}")} if vid else {})

    def _mkcol(self, user: str, parts: List[str]) -> Response:
        if len(parts) < 2:
            raise DavError(403, "Create folders inside a shared folder")
        target, _share, _a = self._resolve(user, parts, write=True)
        if os.path.lexists(target):
            raise DavError(405, "It already exists")
        if not os.path.isdir(os.path.dirname(target)):
            raise DavError(409, "The parent folder does not exist")
        os.mkdir(target)
        self._own(target, user)
        return Response(status_code=201)

    # ------------------------------------------------------------ MOVE / COPY
    def _move_copy(self, req: Request, user: str, parts: List[str], move: bool) -> Response:
        if len(parts) < 2:
            raise DavError(403, "Shared folders cannot be moved here")
        src, share, access = self._resolve(user, parts, write=move)
        if not os.path.lexists(src):
            raise DavError(404, "Not found")
        # what is inside must be open to this user as well (read to copy, write to move)
        self._check_inside(user, share, os.path.realpath(share["path"]), src, access, "rw" if move else "ro")
        dest_hdr = req.headers.get("destination", "")
        if not dest_hdr:
            raise DavError(400, "Missing Destination")
        dpath = urllib.parse.urlparse(dest_hdr).path
        if not dpath.startswith(PREFIX + "/"):
            raise DavError(502, "The destination is not on this server")
        dparts = self._rel(urllib.parse.unquote(dpath))
        if len(dparts) < 2:
            raise DavError(403, "Choose a folder inside a shared folder")
        dest, dshare, daccess = self._resolve(user, dparts, write=True)
        if os.path.realpath(dest) == os.path.realpath(src):
            raise DavError(403, "Source and destination are the same")
        if os.path.isdir(src) and os.path.realpath(dest).startswith(os.path.realpath(src) + os.sep):
            raise DavError(409, "A folder cannot go inside itself")
        if os.path.realpath(src).startswith(os.path.realpath(dest) + os.sep):
            raise DavError(409, "A folder cannot be replaced by something inside it")
        if not os.path.isdir(os.path.dirname(dest)):
            raise DavError(409, "The destination folder does not exist")
        existed = os.path.lexists(dest)
        if existed:
            if req.headers.get("overwrite", "T").upper() == "F":
                raise DavError(412, "The destination exists")
            # what is replaced goes to the recycle bin, as when it is deleted
            self._check_inside(user, dshare, os.path.realpath(dshare["path"]), dest, daccess, "rw")
            self._discard(user, dshare, dest)
        if move:
            old, new = self._vol_rel(share, src), self._vol_rel(dshare, dest)
            shutil.move(src, dest)
            perms = getattr(self.nas, "folder_perms", None)
            if perms and old and new:
                perms.moved(share["volume"], old, dshare["volume"], new)   # its rules go with it
        elif os.path.isdir(src):
            shutil.copytree(src, dest, symlinks=True)
        else:
            shutil.copy2(src, dest)
            self._own(dest, user)
        self._count(user, dshare["name"], "moved" if move else "copied")
        return Response(status_code=204 if existed else 201)

    # ------------------------------------------------------------ PROPPATCH / LOCK
    async def _proppatch(self, req: Request, user: str, parts: List[str]) -> Response:
        target, share, _a = self._resolve(user, parts, write=True)
        if not os.path.lexists(target):
            raise DavError(404, "Not found")
        body = await req.body()
        names: List[str] = []
        try:
            for el in ET.fromstring(body or b"<x/>").iter():
                if el.tag.endswith("}prop"):
                    names += [c.tag for c in el]
        except ET.ParseError:
            pass
        root = ET.Element("{DAV:}multistatus")
        r = ET.SubElement(root, "{DAV:}response")
        ET.SubElement(r, "{DAV:}href").text = self._href([share["name"]] + parts[1:], os.path.isdir(target))
        ps = ET.SubElement(r, "{DAV:}propstat")
        prop = ET.SubElement(ps, "{DAV:}prop")
        for n in names:
            ET.SubElement(prop, n)
        ET.SubElement(ps, "{DAV:}status").text = "HTTP/1.1 200 OK"
        return _xml(root)

    async def _lock_(self, req: Request, user: str, parts: List[str]) -> Response:
        await req.body()
        token = req.headers.get("if", "").strip("()<> ") or f"opaquelocktoken:{secrets.token_hex(16)}"
        if parts and len(parts) >= 2:
            target, _s, _a = self._resolve(user, parts, write=True)
            if not os.path.lexists(target) and os.path.isdir(os.path.dirname(target)):
                open(target, "ab").close()                    # LOCK on a new name creates an empty file
                self._own(target, user)
        root = ET.Element("{DAV:}prop")
        al = ET.SubElement(ET.SubElement(root, "{DAV:}lockdiscovery"), "{DAV:}activelock")
        ET.SubElement(ET.SubElement(al, "{DAV:}locktype"), "{DAV:}write")
        ET.SubElement(ET.SubElement(al, "{DAV:}lockscope"), "{DAV:}exclusive")
        ET.SubElement(al, "{DAV:}depth").text = req.headers.get("depth", "0")
        ET.SubElement(ET.SubElement(al, "{DAV:}owner"), "{DAV:}href").text = user
        ET.SubElement(al, "{DAV:}timeout").text = "Second-3600"
        ET.SubElement(ET.SubElement(al, "{DAV:}locktoken"), "{DAV:}href").text = token
        resp = _xml(root, status=200)
        resp.headers["Lock-Token"] = f"<{token}>"
        return resp

    # ------------------------------------------------------------ live view (who is connected)
    @staticmethod
    def _app_name(ua: str) -> str:
        u = ua.lower()
        if u.startswith("talon/"):
            return "Talon NAS app"
        if "microsoft-webdav" in u:
            return "Windows"
        if "webdavfs" in u or "webdavlib" in u:
            return "macOS Finder"
        if "davfs" in u or "gvfs" in u or "dolphin" in u or "kio" in u:
            return "Linux"
        if "rclone" in u:
            return "rclone"
        return "WebDAV app"

    @staticmethod
    def _where(req: Request) -> str:
        if via_tunnel(req):
            return f"Remote · {real_ip(req)}"
        host = req.client.host if req.client else ""
        if host.startswith(("127.", "::1")):
            return "This NAS"
        if host.startswith(("10.", "192.168.", "169.254.", "fc", "fd", "fe80")) or \
                any(host.startswith(f"172.{n}.") for n in range(16, 32)):
            return "Home network"
        return "Internet"

    def _entry(self, user: str, now: float) -> dict:
        e = self._live.get(user)
        day = time.strftime("%Y-%m-%d", time.localtime(now))
        if e is None:
            e = self._live[user] = {"user": user, "app": "", "where": "", "last_seen": now, "active": 0,
                                    "file": "", "folder": "", "speed": deque(), "files": 0, "bytes": 0,
                                    "session_folder": "", "last_upload": 0.0, "day": day,
                                    "files_today": 0, "bytes_today": 0}
        if e["day"] != day:
            e.update(day=day, files_today=0, bytes_today=0)
        return e

    def _seen(self, req: Request, user: str) -> None:
        now = time.time()
        with self._lock:
            e = self._entry(user, now)
            e["last_seen"] = now
            e["app"] = self._app_name(req.headers.get("user-agent", ""))
            e["where"] = self._where(req)
            self._live_dirty = True
        self._save_live()

    def _upload_start(self, user: str, name: str, folder: str) -> None:
        now = time.time()
        with self._lock:
            e = self._entry(user, now)
            if now - e["last_upload"] > SESSION_GAP and not e["active"]:
                e.update(files=0, bytes=0)               # a new batch
            e["active"] += 1
            e.update(file=name, folder=folder, last_data=now, session_folder=folder.split("/")[0] if folder else "")

    def _upload_bytes(self, user: str, n: int) -> None:
        now = time.time()
        with self._lock:
            e = self._live.get(user)
            if e is not None:
                e["last_data"] = now
                e["speed"].append((now, n))
                while e["speed"] and now - e["speed"][0][0] > SPEED_WINDOW:
                    e["speed"].popleft()

    def _upload_end(self, user: str, ok: bool, size: int) -> None:
        now = time.time()
        with self._lock:
            e = self._entry(user, now)
            e["active"] = max(0, e["active"] - 1)
            if ok:
                e["files"] += 1
                e["bytes"] += size
                e["files_today"] += 1
                e["bytes_today"] += size
                e["last_upload"] = now
            self._live_dirty = True
        self._save_live()

    def connections(self) -> List[dict]:
        """Who used WebDAV in the last day and what they are doing, newest first; for administrators."""
        now = time.time()
        out = []
        with self._lock:
            for user in [u for u, e in self._live.items() if now - e["last_seen"] > FORGET_AFTER and not e["active"]]:
                del self._live[user]
            for e in self._live.values():
                self._entry(e["user"], now)              # new day: today's counts start again
                while e["speed"] and now - e["speed"][0][0] > SPEED_WINDOW:
                    e["speed"].popleft()
                # an open upload that has sent nothing for a while is not shown as uploading
                sending = bool(e["active"]) and now - e.get("last_data", 0) < SILENT_AFTER
                uploading = sending or (e["last_upload"] and now - e["last_upload"] < UPLOADING_GAP)
                status = "uploading" if uploading else "done" if e["files"] and now - e["last_upload"] < FORGET_AFTER else "idle"
                out.append({
                    "user": e["user"], "app": e["app"], "where": e["where"], "status": status,
                    "file": e["file"] if uploading else "", "folder": e["folder"],
                    "files": e["files"], "bytes": e["bytes"],
                    "speed": int(sum(n for _, n in e["speed"]) / SPEED_WINDOW) if uploading else 0,
                    "files_today": e["files_today"], "bytes_today": e["bytes_today"],
                    "last_seen": int(e["last_seen"]), "last_upload": int(e["last_upload"]) or None,
                })
        if self.demo and not out:
            out = _demo_connections(now)
        self._save_live(force=True)
        rank = {"uploading": 0, "done": 1, "idle": 2}
        return sorted(out, key=lambda c: (rank[c["status"]], -c["last_seen"]))

    # ------------------------------------------------------------ activity (summarised)
    def _count(self, user: str, share: str, what: str) -> None:
        with self._lock:
            self._counts[(user, share, what)] = self._counts.get((user, share, what), 0) + 1

    def _flush_counts(self, force: bool = False) -> None:
        if not force and time.time() - self._counts_flushed < 300:
            return
        with self._lock:
            counts, self._counts = self._counts, {}
            self._counts_flushed = time.time()
        for (user, share, what), n in sorted(counts.items()):
            self.nas.state.log_activity(user, f"WebDAV: {what} {n} item{'s' if n != 1 else ''} in {share}", "info", "files")


def _demo_connections(now: float) -> List[dict]:
    """Sample rows for demo mode, so the live view can be seen without a phone."""
    return [
        {"user": "alex", "app": "Talon NAS app", "where": "Remote (tunnel)", "status": "uploading",
         "file": "IMG_1402.HEIC", "folder": "Photos/2026/12-2026", "files": 31, "bytes": 214_000_000,
         "speed": 4_200_000, "files_today": 81, "bytes_today": 402_000_000,
         "last_seen": int(now), "last_upload": int(now - 2)},
        {"user": "emma", "app": "Talon NAS app", "where": "Home network", "status": "done",
         "file": "", "folder": "Family/Emma/2026/12-2026", "files": 18, "bytes": 96_000_000, "speed": 0,
         "files_today": 18, "bytes_today": 96_000_000, "last_seen": int(now - 1500), "last_upload": int(now - 1500)},
        {"user": "david", "app": "Windows", "where": "Home network", "status": "idle",
         "file": "", "folder": "", "files": 0, "bytes": 0, "speed": 0, "files_today": 0, "bytes_today": 0,
         "last_seen": int(now - 7200), "last_upload": None},
    ]


def _isdir(st: os.stat_result) -> bool:
    import stat
    return stat.S_ISDIR(st.st_mode)


def _xml(root: ET.Element, status: int = 207) -> Response:
    ET.register_namespace("d", "DAV:")
    body = b'<?xml version="1.0" encoding="utf-8"?>\n' + ET.tostring(root)
    return Response(body, status_code=status, media_type='application/xml; charset="utf-8"')


async def _threaded(fn, *args):
    from starlette.concurrency import run_in_threadpool
    return await run_in_threadpool(fn, *args)
