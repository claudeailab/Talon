"""Small previews of pictures for the Browser page (thumbnails), light on the NAS.

- Made once and saved on the volume itself, in a hidden ".talon-thumbs" folder (the data
  disks, never an SD card system disk); backups leave it out (".talon-*"). Pictures
  elsewhere (USB disks) get previews from memory only.
- Only a few recent previews stay in memory: up to 16 MB, less on a small NAS
  (about 1/128 of its memory).
- One preview is made at a time (two on a NAS with 3 GB or more), so a folder of 500
  photos never floods the processor or the memory; very large pictures are skipped.
- HEIC/HEIF (iPhone photos) works when pillow-heif is installed (the installer tries).
Anything that cannot be read gives None, and the page shows the file's icon."""
from __future__ import annotations

import collections
import hashlib
import io
import os
import threading
import time
from typing import Optional, Tuple

SIZES = (64, 320)
MAX_SOURCE = 200 * 2**20             # larger files are not opened
MAX_PIXELS = 60_000_000              # nor pictures larger than this (decoding needs ~3 bytes each)
EXTENSIONS = {"jpg", "jpeg", "png", "gif", "webp", "bmp", "tif", "tiff", "heic", "heif"}
CACHE_DIR = ".talon-thumbs"          # at the top of a volume
CACHE_FILES = 40000                  # saved previews kept per volume (oldest go first)


def _memory() -> int:
    try:
        import psutil
        return int(psutil.virtual_memory().total)
    except Exception:   # noqa: BLE001
        return 2**30


_RAM = _memory()
BUDGET = max(4 * 2**20, min(16 * 2**20, _RAM // 128))
_busy = threading.BoundedSemaphore(1 if _RAM < 3 * 2**30 else 2)

_cache: "collections.OrderedDict[str, bytes]" = collections.OrderedDict()
_used = 0
_lock = threading.Lock()
_heif: Optional[bool] = None
_writes = 0


def is_picture(name: str) -> bool:
    return name.rsplit(".", 1)[-1].lower() in EXTENSIONS if "." in name else False


def _open_heif() -> None:
    global _heif
    if _heif is None:
        try:
            import pillow_heif  # type: ignore
            pillow_heif.register_heif_opener()
            _heif = True
        except Exception:   # noqa: BLE001 - not installed, or no package for this system
            _heif = False


def _remember(key: str, data: bytes) -> None:
    global _used
    with _lock:
        if key in _cache:
            return
        _cache[key] = data
        _used += len(data)
        while _used > BUDGET and _cache:
            _k, old = _cache.popitem(last=False)
            _used -= len(old)


def _saved(cache_dir: Optional[str], key: str) -> Optional[str]:
    return os.path.join(cache_dir, key[:2], key + ".jpg") if cache_dir else None


def _save(cache_dir: str, path: str, data: bytes) -> None:
    global _writes
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "wb") as f:
            f.write(data)
        os.replace(tmp, path)
    except OSError:
        return                                   # a read-only or full volume: memory only
    _writes += 1
    if _writes % 500 == 0:
        threading.Thread(target=_prune, args=(cache_dir,), daemon=True).start()


def _prune(cache_dir: str) -> None:
    """Keep the saved previews of a volume under CACHE_FILES (the oldest go)."""
    files = []
    for root, _dirs, names in os.walk(cache_dir):
        for n in names:
            p = os.path.join(root, n)
            try:
                files.append((os.stat(p).st_mtime, p))
            except OSError:
                pass
    if len(files) <= CACHE_FILES:
        return
    files.sort()
    for _m, p in files[: len(files) - CACHE_FILES * 4 // 5]:
        try:
            os.unlink(p)
        except OSError:
            pass


def thumbnail(path: str, size: int, cache_dir: Optional[str] = None) -> Optional[Tuple[bytes, str]]:
    """(JPEG bytes, ETag) of a picture at most size × size pixels, or None.
    cache_dir: the volume's .talon-thumbs folder, where previews are saved."""
    size = min(SIZES, key=lambda s: abs(s - int(size)))
    try:
        st = os.stat(path)
    except OSError:
        return None
    if st.st_size > MAX_SOURCE or not is_picture(path):
        return None
    key = hashlib.sha1(f"{path}|{st.st_mtime_ns}|{st.st_size}|{size}".encode()).hexdigest()
    with _lock:
        hit = _cache.get(key)
        if hit is not None:
            _cache.move_to_end(key)
            return hit, key
    saved = _saved(cache_dir, key)
    if saved:
        try:
            with open(saved, "rb") as f:
                data = f.read()
            _remember(key, data)
            return data, key
        except OSError:
            pass
    try:
        from PIL import Image, ImageOps  # type: ignore
    except ImportError:
        return None
    if path.lower().endswith((".heic", ".heif")):
        _open_heif()
        if not _heif:
            return None
    # one (or two) at a time; a picture that waits too long is shown as an icon for now
    if not _busy.acquire(timeout=20):
        return None
    try:
        with Image.open(path) as im:
            im.draft("RGB", (size * 2, size * 2))           # JPEG: decode at a smaller scale
            if im.size[0] * im.size[1] > MAX_PIXELS:
                return None
            im = ImageOps.exif_transpose(im)
            im.thumbnail((size, size))
            if im.mode not in ("RGB", "L"):
                bg = Image.new("RGB", im.size, (255, 255, 255))
                rgba = im.convert("RGBA")
                bg.paste(rgba, mask=rgba.split()[-1])
                im = bg
            out = io.BytesIO()
            im.save(out, "JPEG", quality=80, optimize=True)
    except Exception:   # noqa: BLE001 - a damaged or unusual picture: the icon is shown
        return None
    finally:
        _busy.release()
    data = out.getvalue()
    _remember(key, data)
    if saved and cache_dir:
        _save(cache_dir, saved, data)
    return data, key


def clear_memory() -> None:
    """For tests."""
    global _used
    with _lock:
        _cache.clear()
        _used = 0
    time.sleep(0)
