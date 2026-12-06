import base64


def _auth(user="admin", pw="talon"):
    return {"Authorization": "Basic " + base64.b64encode(f"{user}:{pw}".encode()).decode()}


def test_webdav_off_by_default_then_files_round_trip(client):
    assert client.request("PROPFIND", "/dav/", headers=_auth()).status_code == 404
    assert client.post("/api/services/webdav/enable").status_code == 200
    assert client.request("PROPFIND", "/dav/").status_code == 401
    assert client.request("PROPFIND", "/dav/", headers=_auth(pw="wrong")).status_code == 401
    r = client.request("PROPFIND", "/dav/", headers={**_auth(), "Depth": "1"})
    assert r.status_code == 207 and "<d:href>/dav/Documents/</d:href>" in r.text
    h = _auth()
    assert client.request("MKCOL", "/dav/Documents/Camera Roll", headers=h).status_code == 201
    assert client.request("MKCOL", "/dav/Documents/Camera Roll", headers=h).status_code == 405
    assert client.put("/dav/Documents/Camera Roll/IMG_1.jpg", content=b"x" * 1000, headers=h).status_code == 201
    assert client.put("/dav/Documents/Camera Roll/IMG_1.jpg", content=b"y" * 10, headers=h).status_code == 204
    assert client.put("/dav/Documents/missing/IMG.jpg", content=b"x", headers=h).status_code == 409
    g = client.get("/dav/Documents/Camera Roll/IMG_1.jpg", headers=h)
    assert g.status_code == 200 and g.content == b"y" * 10
    part = client.get("/dav/Documents/Camera Roll/IMG_1.jpg", headers={**h, "Range": "bytes=2-4"})
    assert part.status_code == 206 and part.content == b"yyy"
    r = client.request("PROPFIND", "/dav/Documents/Camera%20Roll/", headers={**h, "Depth": "1"})
    assert "IMG_1.jpg" in r.text and "<d:getcontentlength>10</d:getcontentlength>" in r.text
    mv = client.request("MOVE", "/dav/Documents/Camera Roll/IMG_1.jpg",
                        headers={**h, "Destination": "https://nas/dav/Documents/Camera%20Roll/IMG_2.jpg"})
    assert mv.status_code == 201
    assert client.get("/dav/Documents/Camera Roll/IMG_1.jpg", headers=h).status_code == 404
    assert client.request("DELETE", "/dav/Documents/Camera Roll/IMG_2.jpg", headers=h).status_code == 204
    assert client.request("LOCK", "/dav/Documents/new.txt", headers=h).status_code == 200
    assert client.request("OPTIONS", "/dav/").headers["DAV"] == "1, 2"


def test_webdav_respects_share_permissions(client):
    client.post("/api/services/webdav/enable")
    assert client.post("/api/users", json={"name": "zoe", "password": "longenough1"}).status_code == 200
    shares = {s["name"]: s for s in client.get("/api/shares").json()}
    doc = shares["Documents"]
    doc["groups"] = {}
    doc["users"] = {"zoe": "ro"}
    assert client.put("/api/shares/Documents", json=doc).status_code == 200
    z = _auth("zoe", "longenough1")
    listing = client.request("PROPFIND", "/dav/", headers={**z, "Depth": "1"}).text
    assert "/dav/Documents/" in listing
    assert client.put("/dav/Documents/x.txt", content=b"x", headers=z).status_code == 403
    assert client.request("PROPFIND", "/dav/Documents/%2e%2e/%2e%2e/etc", headers=z).status_code == 400
    assert client.request("PROPFIND", "/dav/Documents/.recycle", headers=z).status_code == 404


def test_folder_permissions(client):
    from conftest import wait_job
    client.post("/api/services/webdav/enable")
    for n in ("zoe", "max"):
        assert client.post("/api/users", json={"name": n, "password": "longenough1"}).status_code == 200
    vol = next(s for s in client.get("/api/shares").json() if s["name"] == "Documents")
    vol["users"] = {**vol["users"], "zoe": "rw", "max": "rw"}
    assert client.put("/api/shares/Documents", json=vol).status_code == 200
    folder = vol["folder"]
    assert client.post("/api/files/folder", json={"volume": vol["volume"], "path": folder, "name": "Salaries"}).status_code == 200
    info = client.get("/api/folder-perms", params={"volume": vol["volume"], "path": f"{folder}/Salaries"}).json()
    assert info["share"] == "Documents" and info["custom"] is None and not info["share_root"]
    # the shared folder itself is edited under Shared Folders
    assert client.put("/api/folder-perms", json={"volume": vol["volume"], "path": folder, "custom": True,
                                                  "users": {"zoe": "rw"}}).status_code == 400
    assert client.put("/api/folder-perms", json={"volume": vol["volume"], "path": f"{folder}/Salaries",
                                                  "custom": True}).status_code == 400          # nobody
    job = client.put("/api/folder-perms", json={"volume": vol["volume"], "path": f"{folder}/Salaries", "custom": True,
                                                 "users": {"zoe": "rw"}}).json()
    assert wait_job(client, job)["status"] == "success"
    items = client.get("/api/files", params={"volume": vol["volume"], "path": folder}).json()["items"]
    assert next(i for i in items if i["name"] == "Salaries")["custom"] is True
    z, m = _auth("zoe", "longenough1"), _auth("max", "longenough1")
    assert client.put("/dav/Documents/Salaries/pay.txt", content=b"1", headers=z).status_code == 201
    assert client.request("PROPFIND", "/dav/Documents/Salaries/", headers={**m, "Depth": "1"}).status_code == 404
    assert client.get("/dav/Documents/Salaries/pay.txt", headers=m).status_code == 404
    # renaming keeps the rule
    assert client.post("/api/files/rename", json={"volume": vol["volume"], "path": f"{folder}/Salaries", "name": "Pay"}).status_code == 200
    assert client.get("/api/folder-perms", params={"volume": vol["volume"], "path": f"{folder}/Pay"}).json()["custom"]["users"] == {"zoe": "rw"}
    # search finds only what each user may open
    found = client.get("/dav/Documents/?search=PAY", headers=z).json()
    assert found["results"][0]["path"] == ["Documents", "Pay"] and found["results"][0]["folder"] is True
    assert ["Documents", "Pay", "pay.txt"] in [r["path"] for r in found["results"]] and found["more"] is False
    assert client.get("/dav/?search=pay", headers=m).json()["results"] == []
    assert client.get("/dav/?search=p", headers=z).status_code == 400


def test_administrators_also_see_whole_volumes(client):
    client.post("/api/services/webdav/enable")
    vol = client.get("/api/volumes").json()[0]["name"]
    h = _auth()
    listing = client.request("PROPFIND", "/dav/", headers={**h, "Depth": "1"}).text
    assert f"/dav/Volume%20{vol}/" in listing
    assert client.request("MKCOL", f"/dav/Volume {vol}/iPhone backup", headers=h).status_code == 201
    assert client.put(f"/dav/Volume {vol}/iPhone backup/IMG_1.HEIC", content=b"x" * 10, headers=h).status_code == 201
    assert client.get(f"/dav/Volume {vol}/iPhone backup/IMG_1.HEIC", headers=h).content == b"x" * 10
    assert client.request("DELETE", f"/dav/Volume {vol}/iPhone backup/IMG_1.HEIC", headers=h).status_code == 204
    # a user who is not an administrator sees only the shared folders (and can sign in at once)
    assert client.post("/api/users", json={"name": "zoe", "password": "longenough1"}).status_code == 200
    z = _auth("zoe", "longenough1")
    assert "/dav/Volume%20" not in client.request("PROPFIND", "/dav/", headers={**z, "Depth": "1"}).text
    assert client.request("PROPFIND", f"/dav/Volume {vol}/", headers={**z, "Depth": "1"}).status_code == 404


def test_webdav_tells_the_date_format(client):
    client.post("/api/services/webdav/enable")
    r = client.request("PROPFIND", "/dav/", headers={**_auth(), "Depth": "0"})
    assert r.headers["X-Talon-Date-Format"] == "dd-mm-yyyy"
    assert client.put("/api/settings", json={"date_format": "yyyy-mm-dd"}).status_code == 200
    r = client.request("PROPFIND", "/dav/", headers={**_auth(), "Depth": "0"})
    assert r.headers["X-Talon-Date-Format"] == "yyyy-mm-dd"


def test_webdav_picture_previews(client):
    import io
    import pytest
    Image = pytest.importorskip("PIL.Image")
    client.post("/api/services/webdav/enable")
    buf = io.BytesIO()
    Image.new("RGB", (800, 600), (250, 120, 0)).save(buf, "JPEG")
    h = _auth()
    assert client.put("/dav/Documents/beach.jpg", content=buf.getvalue(), headers=h).status_code == 201
    r = client.get("/dav/Documents/beach.jpg?thumb=128", headers=h)
    assert r.status_code == 200 and r.headers["content-type"] == "image/jpeg"
    assert max(Image.open(io.BytesIO(r.content)).size) <= 320
    assert client.get("/dav/Documents/beach.jpg?thumb=128").status_code == 401
    assert client.put("/dav/Documents/notes.txt", content=b"x", headers=h).status_code == 201
    assert client.get("/dav/Documents/notes.txt?thumb=64", headers=h).status_code == 404


def test_recycle_bin_from_the_app(client):
    import urllib.parse
    client.post("/api/services/webdav/enable")
    for n in ("zoe", "max"):
        assert client.post("/api/users", json={"name": n, "password": "longenough1"}).status_code == 200
    doc = next(s for s in client.get("/api/shares").json() if s["name"] == "Documents")
    doc["users"] = {**doc["users"], "zoe": "rw", "max": "rw"}
    doc["smb"]["recycle_bin"] = True
    assert client.put("/api/shares/Documents", json=doc).status_code == 200
    z, m = _auth("zoe", "longenough1"), _auth("max", "longenough1")
    assert client.request("MKCOL", "/dav/Documents/Bills", headers=z).status_code == 201
    assert client.put("/dav/Documents/Bills/march.pdf", content=b"pdf", headers=z).status_code == 201
    assert client.put("/dav/Documents/Bills/april.pdf", content=b"pdf2", headers=z).status_code == 201
    d = client.request("DELETE", "/dav/Documents/Bills/march.pdf", headers=z)
    assert d.status_code == 204
    volume, vid = urllib.parse.unquote(d.headers["X-Talon-Recycled"]).split("/", 1)
    # zoe sees what she deleted, where it was; max sees nothing
    items = client.get("/dav/?recycle=list", headers=z).json()["items"]
    assert [(i["name"], i["was_in"], i["by"]) for i in items] == [("march.pdf", ["Documents", "Bills"], "zoe")]
    assert client.get("/dav/?recycle=list", headers=m).json()["items"] == []
    pick = {"items": [{"volume": volume, "id": vid}]}
    assert client.post("/dav/?recycle=restore", json=pick, headers=m).status_code == 403
    assert client.post("/dav/?recycle=restore", json=pick, headers=z).json() == {"restored": 1}
    assert client.get("/dav/Documents/Bills/march.pdf", headers=z).content == b"pdf"
    # a whole folder: undo puts it back in one piece; delete for good empties the bin
    d = client.request("DELETE", "/dav/Documents/Bills/", headers=z)
    volume, vid = urllib.parse.unquote(d.headers["X-Talon-Recycled"]).split("/", 1)
    assert len(client.get("/dav/?recycle=list", headers=z).json()["items"]) == 2
    assert client.get("/dav/?recycle=list", headers=_auth()).json()["items"][0]["was_in"][0].startswith("Volume ")
    assert client.post("/dav/?recycle=restore", json={"items": [{"volume": volume, "id": vid}]}, headers=z).json() == {"restored": 1}
    assert client.get("/dav/Documents/Bills/april.pdf", headers=z).content == b"pdf2"
    assert client.request("DELETE", "/dav/Documents/Bills/april.pdf", headers=z).status_code == 204
    gone = [{"volume": i["volume"], "id": i["id"]} for i in client.get("/dav/?recycle=list", headers=z).json()["items"]]
    assert client.post("/dav/?recycle=delete", json={"items": gone}, headers=z).json() == {"deleted": 1}
    assert client.get("/dav/?recycle=list", headers=z).json()["items"] == []
    assert client.post("/dav/?recycle=restore", json={"items": [{"volume": volume, "id": "../../etc/passwd"}]}, headers=z).status_code == 403


def test_users_get_only_the_shared_folders_given_to_them(client):
    client.post("/api/services/webdav/enable")
    assert client.post("/api/users", json={"name": "zoe", "password": "longenough1"}).status_code == 200
    assert client.post("/api/shares", json={"name": "Private", "volume": "tank", "users": {}, "groups": {}}).status_code == 200
    z = _auth("zoe", "longenough1")
    assert "/dav/Private/" not in client.request("PROPFIND", "/dav/", headers={**z, "Depth": "1"}).text
    # the administrator opens it anyway, in every way
    assert client.put("/dav/Private/a.txt", content=b"x", headers=_auth()).status_code == 201
    assert "@nasadmins" in client.app.state.nas.p.smb_conf.split("[Private]")[1].split("[")[0]
    # given to zoe from her user
    assert client.put("/api/users/zoe/shares", json={"shares": {"Private": "ro"}}).status_code == 200
    assert "/dav/Private/" in client.request("PROPFIND", "/dav/", headers={**z, "Depth": "1"}).text
    assert client.put("/dav/Private/b.txt", content=b"x", headers=z).status_code == 403
    assert client.put("/api/users/zoe/shares", json={"shares": {"Private": "none"}}).status_code == 200
    assert "/dav/Private/" not in client.request("PROPFIND", "/dav/", headers={**z, "Depth": "1"}).text
    assert client.put("/api/users/zoe/shares", json={"shares": {"Nope": "ro"}}).status_code == 400


def test_live_connections_for_the_dashboard(client):
    client.post("/api/services/webdav/enable")
    h = {**_auth(), "User-Agent": "Talon/239 CFNetwork/3826 Darwin/25.0.0"}
    assert client.request("MKCOL", "/dav/Documents/Phone", headers=h).status_code == 201
    for i in range(2):
        assert client.put(f"/dav/Documents/Phone/IMG_{i}.jpg", content=b"x" * 1000, headers=h).status_code == 201
    r = client.get("/api/webdav/connections")
    assert r.status_code == 200 and r.json()["enabled"] is True
    me = next(c for c in r.json()["connections"] if c["user"] == "admin")
    assert me["app"] == "Talon NAS app" and me["status"] == "uploading"
    assert me["files"] == 2 and me["bytes"] == 2000 and me["files_today"] == 2
    assert me["folder"] == "Documents/Phone" and me["file"] == "IMG_1.jpg"


def test_real_visitor_address_behind_a_tunnel():
    from types import SimpleNamespace as NS
    from talon.util import real_ip, via_tunnel

    def req(peer, **headers):
        return NS(client=NS(host=peer), headers={k.replace("_", "-"): v for k, v in headers.items()})

    # through cloudflared on this computer: the visitor's address from Cloudflare
    assert real_ip(req("127.0.0.1", cf_connecting_ip="203.0.113.7")) == "203.0.113.7"
    assert via_tunnel(req("127.0.0.1", cf_connecting_ip="203.0.113.7"))
    # a proxy on the home network, X-Forwarded-For: the last address that is not a proxy
    assert real_ip(req("192.168.1.20", x_forwarded_for="8.8.8.8, 10.0.0.1")) == "8.8.8.8"
    # what the visitor puts in front themselves is not believed (it would get round the lockout)
    assert real_ip(req("192.168.1.20", x_forwarded_for="6.6.6.6, 8.8.8.8")) == "8.8.8.8"
    # someone on the home network through the proxy
    assert real_ip(req("192.168.1.20", x_forwarded_for="192.168.1.40")) == "192.168.1.40"
    # straight from the internet the header is not believed (nobody can pretend)
    assert real_ip(req("8.8.4.4", cf_connecting_ip="1.2.3.4")) == "8.8.4.4"
    # rubbish in the header is ignored
    assert real_ip(req("127.0.0.1", cf_connecting_ip="<script>")) == "127.0.0.1"
    assert not via_tunnel(req("192.168.1.5"))


def test_same_nas_id_on_every_answer(client):
    """The iPhone app compares X-Talon-Id on its home and away addresses before signing in."""
    client.post("/api/services/webdav/enable")
    first = client.request("OPTIONS", "/dav/")
    nid = first.headers.get("X-Talon-Id")
    assert nid and len(nid) == 32
    assert client.request("PROPFIND", "/dav/", headers=_auth()).headers["X-Talon-Id"] == nid
    assert client.request("PROPFIND", "/dav/", headers=_auth(pw="wrong")).headers["X-Talon-Id"] == nid
    assert client.app.state.nas.state.get("nas_id") == nid


def test_duplicates_in_the_users_own_folder_from_the_app(client):
    import time
    client.post("/api/services/webdav/enable")
    for n in ("zoe", "max"):
        assert client.post("/api/users", json={"name": n, "password": "longenough1"}).status_code == 200
    assert client.post("/api/shares", json={"name": "Zoe", "volume": "tank", "users": {"zoe": "rw"}, "groups": {}}).status_code == 200
    assert client.post("/api/shares", json={"name": "Family", "volume": "tank", "users": {"zoe": "rw", "max": "rw"},
                                            "groups": {}}).status_code == 200
    z, m = _auth("zoe", "longenough1"), _auth("max", "longenough1")
    for p in ("Zoe/a.jpg", "Zoe/Downloads/a (1).jpg", "Family/a.jpg", "Family/b.txt", "Zoe/b.txt"):
        if p.count("/") == 2:
            client.request("MKCOL", "/dav/" + p.rsplit("/", 1)[0], headers=z)
        body = b"photo" * 100 if "a" in p.rsplit("/", 1)[1][:1] else b"text"
        assert client.put("/dav/" + p, content=body, headers=z).status_code == 201

    def wait(h):
        end = time.time() + 20
        while time.time() < end:
            d = client.get("/dav/?duplicates=info", headers=h).json()
            if d["progress"]["state"] not in ("scanning", "fixing"):
                return d
            time.sleep(0.05)
        raise AssertionError("timeout")

    # only zoe's own folder: the copies in Family (shared with max) are not searched
    d = client.get("/dav/?duplicates=info", headers=z).json()
    assert [f["share"] for f in d["folders"]] == ["Zoe"] and d["result"] is None
    assert client.post("/dav/?duplicates=scan", json={}, headers=z).status_code == 200
    d = wait(z)
    assert d["progress"]["state"] == "done"
    paths = sorted(f["path"] for g in d["result"]["groups"] for f in g["files"])
    assert paths == ["Zoe/Downloads/a (1).jpg", "Zoe/a.jpg"]
    # max has no folder of their own, and sees nothing of zoe's
    assert client.get("/dav/?duplicates=info", headers=m).json()["folders"] == []
    assert client.post("/dav/?duplicates=scan", json={}, headers=m).status_code == 400
    assert client.get("/dav/?duplicates=info", headers=m).json()["result"] is None
    # the administrator's page keeps its own search apart
    assert client.get("/api/duplicates", params={"user": "zoe"}).json()["result"] is None
    # the fix: the copy goes to Recently deleted in the app, and Undo brings it back
    g = d["result"]["groups"][0]
    assert g["files"][g["keep"]]["path"] == "Zoe/a.jpg"
    r = client.post("/dav/?duplicates=apply", json={"scan": d["result"]["id"], "choices": [{"group": g["id"], "keep": g["keep"]}]},
                    headers=z)
    assert r.status_code == 200, r.text
    d = wait(z)
    assert d["progress"]["moved"] == 1 and d["result"]["groups"] == []
    items = client.get("/dav/?recycle=list", headers=z).json()["items"]
    assert [(i["name"], i["was_in"]) for i in items] == [("a (1).jpg", ["Zoe", "Downloads"])]
    assert client.get("/dav/Zoe/Downloads/a (1).jpg", headers=z).status_code == 404
    assert client.post("/dav/?duplicates=undo", json={"fix": d["fixes"][0]["id"]}, headers=z).json()["restored"] == 1
    assert client.get("/dav/Zoe/Downloads/a (1).jpg", headers=z).status_code == 200
    # once the folder is shared with someone else, nothing in it is changed any more
    assert client.post("/dav/?duplicates=scan", json={}, headers=z).status_code == 200
    d = wait(z)
    g = d["result"]["groups"][0]
    assert client.put("/api/users/max/shares", json={"shares": {"Zoe": "ro"}}).status_code == 200
    assert client.get("/dav/?duplicates=info", headers=z).json()["folders"] == []
    client.post("/dav/?duplicates=apply", json={"scan": d["result"]["id"], "choices": [{"group": g["id"], "keep": g["keep"]}]},
                headers=z)
    d = wait(z)
    assert d["progress"]["moved"] == 0 and d["progress"]["skipped"] == 1
    assert client.get("/dav/Zoe/Downloads/a (1).jpg", headers=z).status_code == 200
    assert client.get("/dav/?duplicates=nope", headers=z).status_code == 405


def test_a_silent_upload_ends_and_is_not_shown_as_uploading(client, monkeypatch):
    import asyncio
    import time
    from starlette.requests import Request
    from talon import webdav
    client.post("/api/services/webdav/enable")
    dav = next(r.app for r in client.app.routes if isinstance(getattr(r, "app", None), webdav.WebDav))
    # the dashboard: an open upload that sends nothing for a minute is not "uploading"
    dav._upload_start("admin", "IMG_0286.MOV", "Documents")
    assert next(c for c in dav.connections() if c["user"] == "admin")["status"] == "uploading"
    dav._live["admin"]["last_data"] = time.time() - 61
    assert next(c for c in dav.connections() if c["user"] == "admin")["status"] != "uploading"
    dav._upload_end("admin", False, 0)
    # the NAS ends an upload that stops sending data, and nothing is left behind
    monkeypatch.setattr(webdav, "PUT_IDLE", 0.2)
    sent = [{"type": "http.request", "body": b"abc", "more_body": True}]

    async def receive():
        if sent:
            return sent.pop()
        await asyncio.sleep(10)                     # the phone went quiet

    scope = {"type": "http", "method": "PUT", "path": "/dav/Documents/IMG_0286.MOV", "headers": [], "query_string": b""}
    try:
        asyncio.run(dav._put(Request(scope, receive), "admin", ["Documents", "IMG_0286.MOV"]))
        raise AssertionError("not ended")
    except webdav.DavError as e:
        assert e.status == 408
    assert dav._live["admin"]["active"] == 0
    assert client.get("/dav/Documents/IMG_0286.MOV", headers=_auth()).status_code == 404


def test_phone_uploads_are_remembered_after_a_restart(client):
    from talon import webdav
    client.post("/api/services/webdav/enable")
    h = {**_auth(), "User-Agent": "Talon/239 CFNetwork/3826 Darwin/25.0.0"}
    assert client.put("/dav/Documents/IMG_1.jpg", content=b"x" * 100, headers=h).status_code == 201
    before = client.get("/api/webdav/connections").json()["connections"]
    assert before[0]["files_today"] == 1
    # Talon restarts (an update): a new WebDAV service reads what the old one saved
    old = next(r.app for r in client.app.routes if isinstance(getattr(r, "app", None), webdav.WebDav))
    new = webdav.WebDav(old.nas, old.p)
    after = new.connections()
    assert [(c["user"], c["files_today"], c["last_upload"]) for c in after] == [("admin", 1, before[0]["last_upload"])]


def test_webdav_keeps_folder_permissions_and_the_recycle_bin(client):
    """Copying, moving or deleting a folder can't get round a folder inside with its own
    permissions; deleted and replaced things go to the recycle bin with their dates."""
    import os
    import urllib.parse
    from conftest import wait_job
    client.post("/api/services/webdav/enable")
    for n in ("zoe", "max"):
        assert client.post("/api/users", json={"name": n, "password": "longenough1"}).status_code == 200
    doc = next(s for s in client.get("/api/shares").json() if s["name"] == "Documents")
    doc["users"] = {**doc["users"], "zoe": "rw", "max": "rw"}
    doc["smb"]["recycle_bin"] = True
    assert client.put("/api/shares/Documents", json=doc).status_code == 200
    z, m = _auth("zoe", "longenough1"), _auth("max", "longenough1")
    assert client.request("MKCOL", "/dav/Documents/Dept", headers=z).status_code == 201
    assert client.request("MKCOL", "/dav/Documents/Dept/Salaries", headers=z).status_code == 201
    assert client.put("/dav/Documents/Dept/Salaries/pay.txt", content=b"1", headers=z).status_code == 201
    assert client.put("/dav/Documents/Dept/plan.txt", content=b"p", headers=z).status_code == 201
    job = client.put("/api/folder-perms", json={"volume": doc["volume"], "path": f"{doc['folder']}/Dept/Salaries",
                                                 "custom": True, "users": {"zoe": "rw"}}).json()
    assert wait_job(client, job)["status"] == "success"
    # max does not even see the name
    assert "Salaries" not in client.request("PROPFIND", "/dav/Documents/Dept/", headers={**m, "Depth": "1"}).text
    assert "Salaries" not in client.get("/dav/Documents/Dept/", headers=m).text
    assert "Salaries" in client.request("PROPFIND", "/dav/Documents/Dept/", headers={**z, "Depth": "1"}).text
    for verb in ("COPY", "MOVE"):
        r = client.request(verb, "/dav/Documents/Dept", headers={**m, "Destination": "/dav/Documents/Mine"})
        assert r.status_code == 403
    assert client.request("DELETE", "/dav/Documents/Dept/", headers=m).status_code == 403
    assert client.get("/dav/Documents/Mine/Salaries/pay.txt", headers=m).status_code == 404
    # zoe may: moving takes the rule along
    assert client.request("MOVE", "/dav/Documents/Dept", headers={**z, "Destination": "/dav/Documents/Team"}).status_code == 201
    assert client.get("/dav/Documents/Team/Salaries/pay.txt", headers=m).status_code == 404
    assert client.get("/dav/Documents/Team/Salaries/pay.txt", headers=z).content == b"1"
    # a folder can't be replaced by something inside it (that deleted everything)
    r = client.request("MOVE", "/dav/Documents/Team/plan.txt", headers={**z, "Destination": "/dav/Documents/Team"})
    assert r.status_code == 409 and client.get("/dav/Documents/Team/plan.txt", headers=z).status_code == 200
    # replacing (Overwrite: T) puts the old one in the recycle bin
    assert client.put("/dav/Documents/a.txt", content=b"old", headers=z).status_code == 201
    assert client.put("/dav/Documents/b.txt", content=b"new", headers=z).status_code == 201
    assert client.request("MOVE", "/dav/Documents/b.txt", headers={**z, "Destination": "/dav/Documents/a.txt"}).status_code == 204
    assert client.get("/dav/Documents/a.txt", headers=z).content == b"new"
    assert "a.txt" in [i["name"] for i in client.get("/dav/?recycle=list", headers=z).json()["items"]]
    # a deleted folder: the files inside count as deleted now and keep their date
    root = client.app.state.nas.files._root(doc["volume"])
    plan = os.path.join(root, doc["folder"].strip("/"), "Team", "plan.txt")
    os.utime(plan, (1e9, 1e9))
    d = client.request("DELETE", "/dav/Documents/Team/", headers=z)
    volume, vid = urllib.parse.unquote(d.headers["X-Talon-Recycled"]).split("/", 1)
    binned = os.path.join(root, vid, "plan.txt")
    assert os.stat(binned).st_mtime == 1e9 and os.stat(binned).st_ctime > 1e9
    # the same name deleted twice: both come back under their own name
    assert client.put("/dav/Documents/n.txt", content=b"1", headers=z).status_code == 201
    assert client.request("DELETE", "/dav/Documents/n.txt", headers=z).status_code == 204
    assert client.put("/dav/Documents/n.txt", content=b"2", headers=z).status_code == 201
    d = client.request("DELETE", "/dav/Documents/n.txt", headers=z)
    volume, vid = urllib.parse.unquote(d.headers["X-Talon-Recycled"]).split("/", 1)
    assert client.post("/dav/?recycle=restore", json={"items": [{"volume": volume, "id": vid}]}, headers=z).json() == {"restored": 1}
    assert client.get("/dav/Documents/n.txt", headers=z).content == b"2"


def test_webdav_names_with_percent_signs(client):
    client.post("/api/services/webdav/enable")
    h = _auth()
    # the name really is "My%20Doc.pdf" (e.g. a download saved over SMB)
    assert client.put("/dav/Documents/My%2520Doc.pdf", content=b"d", headers=h).status_code == 201
    listing = client.request("PROPFIND", "/dav/Documents/", headers={**h, "Depth": "1"}).text
    assert "/dav/Documents/My%2520Doc.pdf" in listing
    assert client.get("/dav/Documents/My%2520Doc.pdf", headers=h).content == b"d"
    assert client.request("MOVE", "/dav/Documents/My%2520Doc.pdf",
                          headers={**h, "Destination": "/dav/Documents/100%2525.pdf"}).status_code == 201
    assert client.get("/dav/Documents/100%2525.pdf", headers=h).content == b"d"


def test_a_changed_user_signs_in_again_at_once(client):
    client.post("/api/services/webdav/enable")
    assert client.post("/api/users", json={"name": "zoe", "password": "longenough1"}).status_code == 200
    z = _auth("zoe", "longenough1")
    assert client.request("PROPFIND", "/dav/", headers={**z, "Depth": "0"}).status_code == 207
    assert client.put("/api/users/zoe", json={"password": "longenough2"}).status_code == 200
    assert client.request("PROPFIND", "/dav/", headers={**z, "Depth": "0"}).status_code == 401
    z2 = _auth("zoe", "longenough2")
    assert client.request("PROPFIND", "/dav/", headers={**z2, "Depth": "0"}).status_code == 207
    assert client.delete("/api/users/zoe").status_code == 200
    assert client.request("PROPFIND", "/dav/", headers={**z2, "Depth": "0"}).status_code == 401
