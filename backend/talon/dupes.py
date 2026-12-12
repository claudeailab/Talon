"""Duplicates: find files stored more than once in the shared folders one user can open,
suggest which copy to keep, and move the extra copies to the recycle bin when the
administrator approves. Every fix can be undone.

Safety, in this order (each has a test in tests/test_dupes.py):
- Only files with exactly the same contents count: same size, then SHA-256 of the whole
  file. Names and dates never decide.
- A file is never a copy of itself: the same file reached twice (shared folders inside
  each other, hard links) is found by its device and inode and counted once. Hard-linked
  files, links, empty files, hidden files and app/system folders are left alone.
- Nothing happens when searching. A fix needs the administrator's approval.
- One copy of every group always stays; the server checks it, whatever the page sends.
- Right before a copy is moved, Talon checks that the copy and the kept file are the
  same files as in the search (inode, size, modified time) and compares them byte by
  byte. Anything changed is skipped.
- A copy is renamed into the volume's recycle bin (the same disk: one step, nothing is
  copied), then compared with the kept file again; if it differs it goes back.
- From the iPhone app (any user, `own`): only the shared folders that are the user's alone
  (nobody else may open them; administrators aside) are searched and changed, and the copies
  go to that folder's own recycle bin, so they show under Recently deleted in the app.
- Undo puts every copy back. A new file in its place is never overwritten: the copy
  comes back as "name (restored).ext".
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import stat
import threading
import time
import uuid
from typing import Dict, List, Optional, Tuple

from .util import UserError, natural

CHUNK = 1024 * 1024
HEAD = 64 * 1024
# folders where copies are made on purpose or that belong to an app or the system
SKIP_DIRS = {"node_modules", "@eadir", "#recycle", "$recycle.bin", "system volume information",
             "#snapshot", "@recycle", "lost+found", "__pycache__"}
SKIP_SUFFIXES = (".app", ".photoslibrary", ".fcpbundle", ".imovielibrary", ".aplibrary", ".lrdata",
                 ".bundle", ".framework", ".sparsebundle", ".sparseimage", ".backupdb")
COPY_NAME = re.compile(r"(\(\d+\)|\bcopy\b|copy #\d+|- copy|kopie|kopia)", re.I)
TEMP_FOLDERS = {"downloads", "download", "temp", "tmp", "desktop", "old", "backup", "copies", "copy"}
ORDER = {"none": 0, "ro": 1, "rw": 2}
KEEP_FIXES = 20


def same_contents(a: str, b: str) -> bool:
    """Byte-by-byte comparison of two files."""
    try:
        if os.path.getsize(a) != os.path.getsize(b):
            return False
        with open(a, "rb") as fa, open(b, "rb") as fb:
            while True:
                x, y = fa.read(CHUNK), fb.read(CHUNK)
                if x != y:
                    return False
                if not x:
                    return True
    except OSError:
        return False


def _digest(path: str, limit: Optional[int] = None) -> Optional[str]:
    h = hashlib.sha256()
    left = limit
    try:
        with open(path, "rb") as f:
            while True:
                n = CHUNK if left is None else min(CHUNK, left)
                if n <= 0:
                    break
                b = f.read(n)
                if not b:
                    break
                h.update(b)
                if left is not None:
                    left -= len(b)
    except OSError:
        return None
    return h.hexdigest()


def _skip_dir(name: str) -> bool:
    low = name.lower()
    return name.startswith(".") or low in SKIP_DIRS or low.endswith(SKIP_SUFFIXES)


class Duplicates:
    def __init__(self, nas):
        self.nas = nas
        self.dir = os.path.join(os.path.dirname(os.path.abspath(nas.cfg.state_file)), "duplicates")
        self.progress: dict = {"state": "idle"}
        self._stop = False
        self._lock = threading.Lock()
        self._results: Dict[str, dict] = {}

    # ------------------------------------------------------------ storage
    def _file(self, key: str) -> str:
        if not re.fullmatch(r"[a-z_][a-z0-9_-]*(\.own)?", key or ""):
            raise UserError("Invalid user name")
        return os.path.join(self.dir, f"{key}.json")

    @staticmethod
    def _key(user: str, own: bool) -> str:
        """Where a user's results are kept: the app's own-folder search apart from the web page's."""
        return user + ".own" if own else user

    def _load(self, user: str) -> dict:
        if user not in self._results:
            try:
                with open(self._file(user)) as f:
                    self._results[user] = json.load(f)
            except (OSError, ValueError):
                self._results[user] = {"result": None, "fixes": []}
        return self._results[user]

    def _save(self, user: str) -> None:
        os.makedirs(self.dir, mode=0o700, exist_ok=True)
        tmp = self._file(user) + ".tmp"
        with open(tmp, "w") as f:
            json.dump(self._results[user], f)
        os.replace(tmp, self._file(user))

    # ------------------------------------------------------------ whose folders
    def _user(self, name: str) -> dict:
        u = next((u for u in self.nas.users() if u["name"] == name), None)
        if not u:
            raise UserError(f"User {name} not found")
        return u

    def _granted(self, u: dict, s: dict) -> str:
        """What a shared folder's own settings give a user (administrators' right to open
        every folder aside)."""
        groups = set(u.get("groups", []))
        access = (s.get("users") or {}).get(u["name"], "none")
        for g, a in (s.get("groups") or {}).items():
            if (g == self.nas.cfg.users_group or g in groups) and ORDER.get(a, 0) > ORDER.get(access, 0):
                access = a
        return access

    def folders(self, name: str, own: bool = False) -> List[dict]:
        """The shared folders the user can open: name, access, volume, folder and its path.
        `own`: only the ones that are the user's alone: the user may change it, and no other
        user may open it (administrators, who may open every folder, aside)."""
        u = self._user(name)
        others = [o for o in self.nas.users() if o["name"] != name and not o.get("admin")] if own else []
        out = []
        for s in self.nas.shares():
            if (s.get("smb") or {}).get("time_machine"):
                continue                        # Time Machine backups are not touched
            if own:
                if self._granted(u, s) != "rw" or any(self._granted(o, s) != "none" for o in others):
                    continue
                access = "rw"
            else:
                access = "rw" if u.get("admin") else self._granted(u, s)
            if access == "none":
                continue
            try:
                root = self.nas.files._root(s["volume"])
            except UserError:
                continue
            path = os.path.realpath(os.path.join(root, s["folder"]))
            if not (path == root or path.startswith(root + os.sep)) or not os.path.isdir(path):
                continue
            out.append({"share": s["name"], "access": access, "volume": s["volume"], "root": root, "path": path})
        return out

    def _access(self, user: str, folder: dict, path: str) -> str:
        return self.nas.folder_perms.effective(user, folder["path"], path, folder["access"])

    # ------------------------------------------------------------ info
    def info(self, user: str, own: bool = False) -> dict:
        self._user(user)
        # the progress first: once it says done, the result read after it is the new one
        prog = dict(self.progress)
        mine = prog.get("user") == user and bool(prog.get("own")) == own
        busy = prog if mine else (
            {"state": "busy", **({} if own else {"user": prog.get("user")})} if prog.get("state") in ("scanning", "fixing") else {"state": "idle"})
        data = self._load(self._key(user, own))
        res = data.get("result")
        folders = [{"share": f["share"], "access": f["access"]} for f in self.folders(user, own)]
        return {"user": user, "folders": folders, "progress": busy,
                "result": self._public(res) if res else None,
                "fixes": [{**{k: v for k, v in fx.items() if k != "moved"}, "count": len(fx["moved"])}
                          for fx in data.get("fixes", [])]}

    @staticmethod
    def _public(res: dict) -> dict:
        groups = []
        for g in res["groups"]:
            groups.append({"id": g["id"], "size": g["size"], "keep": g["keep"], "reason": g["reason"],
                           "fixable": g["fixable"],
                           "files": [{"path": f["path"], "modified": f["mtime_ns"] / 1e9, "writable": f["writable"]}
                                     for f in g["files"]]})
        return {"id": res["id"], "at": res["at"], "files": res["files"], "stopped": res.get("stopped", False),
                "groups": groups}

    # ------------------------------------------------------------ search
    def scan(self, user: str, actor: str, own: bool = False) -> dict:
        folders = self.folders(user, own)
        if not folders:
            raise UserError("You have no folder of your own on this NAS" if own else f"{user} cannot open any shared folder")
        with self._lock:
            if self.progress.get("state") in ("scanning", "fixing"):
                raise UserError("A search or fix is already running")
            self._stop = False
            self.progress = {"state": "scanning", "user": user, "own": own, "phase": "Listing files", "done": 0,
                             "total": 0, "file": "", "started": time.time()}
        where = f"{user}'s own folder" if own else f"{user}'s shared folders"
        self.nas.state.log_activity(actor, f"Started searching for duplicates in {where}", "info", "files")
        threading.Thread(target=self._scan, args=(user, folders, own), daemon=True).start()
        return self.progress

    def stop(self) -> None:
        self._stop = True

    def _scan(self, user: str, folders: List[dict], own: bool = False) -> None:
        p = self.progress
        try:
            files: List[dict] = []
            seen = set()
            for fo in folders:
                for dirpath, dirs, names in os.walk(fo["path"], followlinks=False):
                    if self._stop:
                        break
                    dirs[:] = [d for d in dirs if not _skip_dir(d)]
                    for n in names:
                        if n.startswith("."):
                            continue
                        full = os.path.join(dirpath, n)
                        try:
                            st = os.lstat(full)
                        except OSError:
                            continue
                        # regular files with one name only; links and empty files are left alone
                        if not stat.S_ISREG(st.st_mode) or st.st_size == 0 or st.st_nlink != 1:
                            continue
                        if (st.st_dev, st.st_ino) in seen:
                            continue                # the same file through another shared folder
                        access = self._access(user, fo, full)
                        if access == "none":
                            continue
                        seen.add((st.st_dev, st.st_ino))
                        files.append({"abs": full, "volume": fo["volume"],
                                      "vrel": os.path.relpath(full, fo["root"]),
                                      "path": fo["share"] + "/" + os.path.relpath(full, fo["path"]),
                                      "share": fo["share"], "size": st.st_size, "mtime_ns": st.st_mtime_ns,
                                      "dev": st.st_dev, "ino": st.st_ino, "writable": access == "rw"})
                    p["done"] = len(files)
            by_size: Dict[int, List[dict]] = {}
            for f in files:
                by_size.setdefault(f["size"], []).append(f)
            cands = [g for g in by_size.values() if len(g) > 1]
            p.update(phase="Comparing contents", done=0, total=sum(len(g) for g in cands), scanned=len(files))
            groups: List[List[dict]] = []
            for g in cands:
                if self._stop:
                    break
                heads: Dict[str, List[dict]] = {}
                for f in g:
                    p["file"] = f["path"]
                    h = _digest(f["abs"], HEAD)
                    p["done"] += 1
                    if h:
                        heads.setdefault(h, []).append(f)
                for hg in heads.values():
                    if len(hg) < 2:
                        continue
                    full: Dict[str, List[dict]] = {}
                    for f in hg:
                        if self._stop:
                            break
                        p["file"] = f["path"]
                        h = _digest(f["abs"])
                        if h:
                            full.setdefault(h, []).append(f)
                    groups += [fg for fg in full.values() if len(fg) > 1]
            out = []
            for i, g in enumerate(sorted(groups, key=lambda g: -g[0]["size"] * (len(g) - 1))):
                g.sort(key=lambda f: natural(f["path"]))
                keep, reason = self.suggest(g)
                out.append({"id": f"g{i}", "size": g[0]["size"], "files": g, "keep": keep, "reason": reason,
                            "fixable": any(f["writable"] for j, f in enumerate(g) if j != keep)})
            res = {"id": uuid.uuid4().hex[:12], "at": time.time(), "files": len(files), "groups": out,
                   "stopped": self._stop}
            key = self._key(user, own)
            data = self._load(key)
            data["result"] = res
            self._save(key)
            p.update(state="stopped" if self._stop else "done", file="", finished=time.time())
        except Exception as e:  # noqa: BLE001 - shown on the page
            p.update(state="error", error=str(e), finished=time.time())

    @staticmethod
    def suggest(files: List[dict]) -> Tuple[int, str]:
        """Which copy to keep, and why: one the user cannot change, then one not named like
        a copy, not in Downloads or a temporary folder, then the oldest, then the shortest path."""
        def copyish(f):
            return bool(COPY_NAME.search(os.path.splitext(os.path.basename(f["path"]))[0]))

        def temp(f):
            return any(part.lower() in TEMP_FOLDERS for part in f["path"].split("/")[1:-1])

        def score(i):
            f = files[i]
            return (f["writable"], copyish(f), temp(f), f["mtime_ns"], len(f["path"]), f["path"])
        keep = min(range(len(files)), key=score)
        k = files[keep]
        others = [f for i, f in enumerate(files) if i != keep]
        if not k["writable"]:
            why = "Keeps the copy in a read-only folder"
        elif any(copyish(f) for f in others) and not copyish(k):
            why = "The others are named like copies"
        elif any(temp(f) for f in others) and not temp(k):
            why = "The others are in Downloads or a temporary folder"
        else:
            why = "Keeps the oldest copy"
        return keep, why

    # ------------------------------------------------------------ fix
    def apply(self, user: str, scan_id: str, choices: List[dict], actor: str, own: bool = False) -> dict:
        self._user(user)
        data = self._load(self._key(user, own))
        res = data.get("result")
        if not res or res["id"] != scan_id:
            raise UserError("The search results changed; look at them again")
        groups = {g["id"]: g for g in res["groups"]}
        plan = []
        for c in choices or []:
            g = groups.get(str(c.get("group")))
            keep = c.get("keep")
            if not g:
                raise UserError("Unknown duplicate group")
            if not isinstance(keep, int) or isinstance(keep, bool) or not 0 <= keep < len(g["files"]):
                raise UserError("Choose the copy to keep")
            plan.append((g, keep))
        if not plan:
            raise UserError("Nothing selected")
        with self._lock:
            if self.progress.get("state") in ("scanning", "fixing"):
                raise UserError("A search or fix is already running")
            self._stop = False
            self.progress = {"state": "fixing", "user": user, "own": own, "phase": "Moving copies to the recycle bin",
                             "done": 0, "total": len(plan), "file": "", "started": time.time()}
        threading.Thread(target=self._apply, args=(user, plan, actor, own), daemon=True).start()
        return self.progress

    @staticmethod
    def _unchanged(f: dict) -> bool:
        try:
            st = os.lstat(f["abs"])
        except OSError:
            return False
        return (stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and st.st_dev == f["dev"] and st.st_ino == f["ino"]
                and st.st_size == f["size"] and st.st_mtime_ns == f["mtime_ns"])

    def _apply(self, user: str, plan: List[Tuple[dict, int]], actor: str, own: bool = False) -> None:
        p = self.progress
        moved, skipped = [], 0
        key = self._key(user, own)
        try:
            folders = {f["share"]: f for f in self.folders(user, own)}  # the access now, not at the search
            for g, keep in plan:
                p["done"] += 1
                kept = g["files"][keep]
                if not self._unchanged(kept):
                    skipped += len(g["files"]) - 1
                    continue
                for i, f in enumerate(g["files"]):
                    if i == keep:
                        continue
                    p["file"] = f["path"]
                    fo = folders.get(f["share"])
                    if (not f["writable"] or not fo or self._access(user, fo, f["abs"]) != "rw"
                            or (f["dev"], f["ino"]) == (kept["dev"], kept["ino"])
                            or not self._unchanged(f) or not same_contents(kept["abs"], f["abs"])):
                        skipped += 1
                        continue
                    root = self.nas.files._root(f["volume"])
                    # own folder: its own recycle bin, which the app shows under Recently deleted
                    dest = self.nas.files._to_bin(fo["path"] if own else root, f["abs"], actor)
                    if not same_contents(kept["abs"], dest) or not self._unchanged(kept):
                        # changed in the moment between: put it back
                        if not os.path.lexists(f["abs"]):
                            os.rename(dest, f["abs"])
                        skipped += 1
                        continue
                    moved.append({"volume": f["volume"], "path": f["vrel"], "bin": os.path.relpath(dest, root),
                                  "size": f["size"], "shown": f["path"]})
            fix = {"id": uuid.uuid4().hex[:12], "at": time.time(), "by": actor, "bytes": sum(m["size"] for m in moved),
                   "skipped": skipped, "undone": None, "moved": moved}
            data = self._load(key)
            data["fixes"] = ([fix] + data.get("fixes", []))[:KEEP_FIXES]
            gone = {(m["volume"], m["path"]) for m in moved}
            res = data.get("result")
            if res:
                for g in res["groups"]:
                    kept = g["files"][g["keep"]]
                    g["files"] = [f for f in g["files"] if (f["volume"], f["vrel"]) not in gone]
                    g["keep"] = next((i for i, f in enumerate(g["files"]) if f is kept), 0)
                res["groups"] = [g for g in res["groups"] if len(g["files"]) > 1]
            self._save(key)
            self.nas.state.log_activity(
                actor, f"Duplicates of {user}: moved {len(moved)} extra cop{'y' if len(moved) == 1 else 'ies'} "
                       f"to the recycle bin ({_size(fix['bytes'])})" + (f", skipped {skipped} that changed" if skipped else ""),
                "info", "files")
            p.update(state="fixed", fix=fix["id"], moved=len(moved), skipped=skipped, file="", finished=time.time())
        except Exception as e:  # noqa: BLE001
            p.update(state="error", error=str(e), finished=time.time())

    def undo(self, user: str, fix_id: str, actor: str, own: bool = False) -> dict:
        self._user(user)
        key = self._key(user, own)
        data = self._load(key)
        fix = next((f for f in data.get("fixes", []) if f["id"] == fix_id), None)
        if not fix:
            raise UserError("Fix not found")
        if fix.get("undone"):
            raise UserError("This fix was undone already")
        back, missing, renamed = 0, 0, 0
        for m in fix["moved"]:
            try:
                src, root = self.nas.files.resolve(m["volume"], m["bin"])
                dest, _ = self.nas.files.resolve(m["volume"], m["path"], must_exist=False)
            except UserError:
                missing += 1                    # restored or emptied from the recycle bin meanwhile
                continue
            if not os.path.isfile(src) or os.path.islink(src) or os.path.getsize(src) != m["size"]:
                missing += 1
                continue
            stem, ext = os.path.splitext(dest)
            n = 1
            while os.path.lexists(dest):        # never overwrite a file that is there now
                dest = f"{stem} (restored{'' if n == 1 else ' ' + str(n)}){ext}"
                n += 1
            if dest != os.path.join(root, m["path"]):
                renamed += 1
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            os.rename(src, dest)
            back += 1
        fix["undone"] = time.time()
        self._save(key)
        self.nas.state.log_activity(actor, f"Duplicates of {user}: undid a fix, {back} file{'' if back == 1 else 's'} back"
                                    + (f", {missing} no longer in the recycle bin" if missing else ""), "info", "files")
        return {"restored": back, "missing": missing, "renamed": renamed}


def _size(n: int) -> str:
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1000 or unit == "TB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1000
    return str(n)
