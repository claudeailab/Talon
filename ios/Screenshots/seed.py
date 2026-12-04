"""Fills a demo Talon with photos for the App Store screenshots (see ios/Screenshots/README.md).

    python seed.py https://127.0.0.1 <pictures dir>

Downloads the pictures (photos from picsum.photos, under the Unsplash licence) to <pictures
dir>, puts them on the NAS, and leaves them there for the simulator's photo library.
"""
import os
import sys
import time
from email.utils import formatdate

import httpx

BASE, PICS = sys.argv[1].rstrip("/"), sys.argv[2]
USER, PASSWORD = "alice", "talon"

# file name on the NAS → picture, days ago (the file's date)
PLACES = {
    "Media/Photos/Beach sunset.jpg": ("110", 40),
    "Media/Photos/2025/Lake.jpg": ("11", 400),
    "Media/Photos/2026/Birthday.jpg": ("82", 200),
}
SUMMER = ["10", "15", "16", "17", "28", "29", "37", "49", "54", "57", "58", "76", "85", "100", "106", "43"]
NAMES = ["Cliff walk", "Waterfall", "Harbour", "Garden path", "River", "Mountains", "Coast",
         "Old town", "Summit", "Street", "Lighthouse", "Bike", "Harvest", "Beach", "Blossom", "Bridge at night"]


def download() -> None:
    os.makedirs(PICS, exist_ok=True)
    with httpx.Client(follow_redirects=True, timeout=60) as web:
        for pic in {p for p, _ in PLACES.values()} | set(SUMMER):
            r = web.get(f"https://picsum.photos/id/{pic}/1600/1200")
            r.raise_for_status()
            with open(os.path.join(PICS, pic + ".jpg"), "wb") as f:
                f.write(r.content)


def main() -> None:
    download()
    api = httpx.Client(base_url=BASE, verify=False, headers={"X-Requested-With": "talon"}, timeout=30)
    for _ in range(60):
        try:
            if api.post("/api/auth/login", json={"username": "admin", "password": "talon"}).status_code == 200:
                break
        except httpx.HTTPError:
            pass
        time.sleep(1)
    else:
        sys.exit("Talon did not start")
    api.post("/api/services/webdav/enable").raise_for_status()
    media = next(s for s in api.get("/api/shares").json() if s["name"] == "Media")
    media["users"] = {**media.get("users", {}), "alice": "rw"}
    api.put("/api/shares/Media", json=media).raise_for_status()

    dav = httpx.Client(base_url=BASE + "/dav", verify=False, auth=(USER, PASSWORD), timeout=60)

    def put(path: str, pic: str, days: int) -> None:
        with open(os.path.join(PICS, pic + ".jpg"), "rb") as f:
            body = f.read()
        mtime = time.time() - days * 86400
        r = dav.put("/" + path, content=body, headers={"X-OC-Mtime": str(int(mtime)), "Last-Modified": formatdate(mtime, usegmt=True)})
        r.raise_for_status()

    for path, (pic, days) in PLACES.items():
        put(path, pic, days)
    dav.request("MKCOL", "/Media/Photos/Summer 2026")
    for i, (pic, name) in enumerate(zip(SUMMER, NAMES)):
        put(f"Media/Photos/Summer 2026/{name}.jpg", pic, 150 - i)
    print("Seeded", len(PLACES) + len(SUMMER), "photos")


if __name__ == "__main__":
    main()
