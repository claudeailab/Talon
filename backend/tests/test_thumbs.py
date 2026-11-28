"""Picture previews for the Browser page."""
import io

import pytest

from talon import thumbs


def test_thumbnail_of_a_picture(tmp_path):
    Image = pytest.importorskip("PIL.Image")
    p = tmp_path / "photo.jpg"
    Image.new("RGB", (1200, 800), (200, 30, 30)).save(p, "JPEG")
    data, etag = thumbs.thumbnail(str(p), 64)
    small = Image.open(io.BytesIO(data))
    assert small.format == "JPEG" and max(small.size) == 64
    assert thumbs.thumbnail(str(p), 64)[1] == etag                     # from memory
    (tmp_path / "notes.txt").write_text("x")
    assert thumbs.thumbnail(str(tmp_path / "notes.txt"), 64) is None
    (tmp_path / "broken.png").write_bytes(b"not a picture")
    assert thumbs.thumbnail(str(tmp_path / "broken.png"), 64) is None


def test_thumb_api(client):
    Image = pytest.importorskip("PIL.Image")
    nas = client.app.state.nas
    vol = client.get("/api/volumes").json()[0]["name"]
    root = nas.files._root(vol)
    buf = io.BytesIO()
    Image.new("RGB", (400, 300), (0, 120, 200)).save(buf, "PNG")
    with open(f"{root}/sunset.png", "wb") as f:
        f.write(buf.getvalue())
    r = client.get("/api/files/thumb", params={"volume": vol, "path": "sunset.png", "size": 320})
    assert r.status_code == 200 and r.headers["content-type"] == "image/jpeg"
    again = client.get("/api/files/thumb", params={"volume": vol, "path": "sunset.png", "size": 320},
                       headers={"If-None-Match": r.headers["etag"]})
    assert again.status_code == 304
    assert client.get("/api/files/thumb", params={"volume": vol, "path": "missing.png"}).status_code in (400, 404)


def test_previews_are_saved_on_the_volume(tmp_path):
    Image = pytest.importorskip("PIL.Image")
    p = tmp_path / "photo.jpg"
    Image.new("RGB", (900, 600), (10, 160, 60)).save(p, "JPEG")
    cache = tmp_path / ".talon-thumbs"
    data, etag = thumbs.thumbnail(str(p), 320, str(cache))
    saved = list(cache.rglob("*.jpg"))
    assert len(saved) == 1 and saved[0].read_bytes() == data
    thumbs.clear_memory()
    assert thumbs.thumbnail(str(p), 320, str(cache)) == (data, etag)     # read back from the volume
    assert thumbs.BUDGET <= 16 * 2**20
