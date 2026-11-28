"""Small previews of pictures for the Browser page (thumbnails).

Made with Pillow when a picture is shown, kept in memory only (no writes to an SD
card), and cached by the browser. HEIC/HEIF (iPhone photos) works when pillow-heif is
installed (the installer tries; some systems have no ready-made package for it).
Anything that cannot be read gives None, and the page shows the file's icon."""
from __future__ import annotations

import collections
import hashlib
import io
import os
import threading
from typing import Optional, Tuple

SIZES = (64, 320)
BUDGET = 48 * 2**20                  # bytes of thumbnails kept in memory
MAX_SOURCE = 200 * 2**20             # larger files are not opened
EXTENSIONS = {"jpg", "jpeg", "png", "gif", "webp", "bmp", "tif", "tiff", "heic", "heif"}

_cache: "collections.OrderedDict[str, bytes]" = collections.OrderedDict()
_used = 0
_lock = threading.Lock()
_heif: Optional[bool] = None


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


def thumbnail(path: str, size: int) -> Optional[Tuple[bytes, str]]:
    """(JPEG bytes, ETag) of a picture at most size × size pixels, or None."""
    global _used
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
    try:
        from PIL import Image, ImageOps  # type: ignore
    except ImportError:
        return None
    if path.lower().endswith((".heic", ".heif")):
        _open_heif()
        if not _heif:
            return None
    try:
        with Image.open(path) as im:
            im.draft("RGB", (size * 2, size * 2))           # JPEG: decode at a smaller scale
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
    data = out.getvalue()
    with _lock:
        _cache[key] = data
        _used += len(data)
        while _used > BUDGET and _cache:
            _k, old = _cache.popitem(last=False)
            _used -= len(old)
    return data, key
