"""Duplicates: only identical files, never the only copy, nothing changed without approval,
and every fix can be undone (see talon/dupes.py)."""
import os
import time

import pytest


def root(tmp_path):
    return tmp_path / "demo-files" / "tank"


def put(path, data: bytes):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def wait(client, user):
    end = time.time() + 20
    while time.time() < end:
        d = client.get("/api/duplicates", params={"user": user}).json()
        if d["progress"]["state"] not in ("scanning", "fixing"):
            return d
        time.sleep(0.05)
    raise AssertionError("timeout")


def scan(client, user):
    r = client.post("/api/duplicates/scan", json={"user": user})
    assert r.status_code == 200, r.text
    d = wait(client, user)
    assert d["progress"]["state"] == "done", d["progress"]
    return d


def group_of(d, path):
    return next((g for g in d["result"]["groups"] if any(f["path"] == path for f in g["files"])), None)


def apply(client, user, d, choices):
    r = client.post("/api/duplicates/apply", json={"user": user, "scan": d["result"]["id"], "choices": choices})
    assert r.status_code == 200, r.text
    d = wait(client, user)
    assert d["progress"]["state"] == "fixed", d["progress"]
    return d


@pytest.fixture()
def tank(client, tmp_path):
    client.get("/api/duplicates", params={"user": "alice"})          # seeds the demo files
    return root(tmp_path)


def test_search_changes_nothing_and_suggests(client, tank):
    before = sorted(str(p) for p in tank.rglob("*"))
    d = scan(client, "alice")
    assert sorted(str(p) for p in tank.rglob("*")) == before
    g = group_of(d, "Documents/Lease agreement.pdf")
    paths = [f["path"] for f in g["files"]]
    assert set(paths) == {"Documents/Lease agreement.pdf", "Documents/Downloads/Lease agreement (1).pdf",
                          "Office/Contracts/Lease agreement.pdf"}
    assert "(1)" not in paths[g["keep"]] and "Downloads" not in paths[g["keep"]]
    plan = group_of(d, "Office/Projects/Plan.docx")
    assert plan["files"][plan["keep"]]["path"] == "Office/Projects/Plan.docx"


def test_fix_and_undo(client, tank):
    d = scan(client, "alice")
    g = group_of(d, "Documents/Lease agreement.pdf")
    kept = g["files"][g["keep"]]["path"]
    d = apply(client, "alice", d, [{"group": g["id"], "keep": g["keep"]}])
    assert d["progress"]["moved"] == 2
    left = [p for p in ("Documents/Lease agreement.pdf", "Documents/Downloads/Lease agreement (1).pdf",
                        "Office/Contracts/Lease agreement.pdf") if (tank / p).exists()]
    assert left == [kept]
    assert len(list((tank / ".recycle").rglob("*.pdf"))) >= 2
    fix = d["fixes"][0]
    r = client.post("/api/duplicates/undo", json={"user": "alice", "fix": fix["id"]})
    assert r.json()["restored"] == 2
    for p in ("Documents/Lease agreement.pdf", "Documents/Downloads/Lease agreement (1).pdf",
              "Office/Contracts/Lease agreement.pdf"):
        assert (tank / p).exists()
    assert client.post("/api/duplicates/undo", json={"user": "alice", "fix": fix["id"]}).status_code == 400


def test_same_size_and_name_but_different_contents(client, tank):
    put(tank / "Documents/A/report.txt", b"x" * 5000)
    put(tank / "Documents/B/report.txt", b"x" * 4999 + b"y")
    d = scan(client, "alice")
    assert group_of(d, "Documents/A/report.txt") is None


def test_same_file_through_two_shared_folders_is_not_a_copy(client, tank):
    put(tank / "Media/Photos/Only.jpg", os.urandom(3000))
    r = client.post("/api/shares", json={"name": "Photos", "volume": "tank", "folder": "Media/Photos",
                                         "users": {"alice": "rw"}})
    assert r.status_code == 200, r.text
    r = client.put("/api/shares/Media", json={**next(s for s in client.get("/api/shares").json() if s["name"] == "Media"),
                                              "users": {"alice": "rw"}})
    assert r.status_code == 200, r.text
    d = scan(client, "alice")
    assert group_of(d, "Photos/Only.jpg") is None and group_of(d, "Media/Photos/Only.jpg") is None


def test_links_hidden_empty_and_app_folders_are_left_alone(client, tank):
    a = put(tank / "Documents/linked.bin", os.urandom(2000))
    os.link(a, tank / "Documents/hardlink.bin")
    os.symlink(a, tank / "Documents/symlink.bin")
    put(tank / "Documents/empty1.txt", b"")
    put(tank / "Documents/empty2.txt", b"")
    same = os.urandom(2500)
    put(tank / "Documents/app/node_modules/x.js", same)
    put(tank / "Documents/app/.git/x.js", same)
    put(tank / "Documents/app/x.js", same)
    d = scan(client, "alice")
    for p in ("Documents/linked.bin", "Documents/empty1.txt", "Documents/app/x.js"):
        assert group_of(d, p) is None, p


def test_changed_after_the_search_is_skipped(client, tank):
    put(tank / "Documents/c1.dat", b"a" * 9000)
    put(tank / "Documents/Downloads/c1 (1).dat", b"a" * 9000)
    put(tank / "Documents/c2.dat", b"b" * 9000)
    put(tank / "Documents/Downloads/c2 (1).dat", b"b" * 9000)
    d = scan(client, "alice")
    g1, g2 = group_of(d, "Documents/c1.dat"), group_of(d, "Documents/c2.dat")
    put(tank / "Documents/Downloads/c1 (1).dat", b"a" * 8999 + b"!")     # a copy changed
    put(tank / "Documents/c2.dat", b"b" * 8999 + b"!")                   # the kept file changed
    d = apply(client, "alice", d, [{"group": g1["id"], "keep": g1["keep"]}, {"group": g2["id"], "keep": g2["keep"]}])
    assert d["progress"]["moved"] == 0
    for p in ("Documents/c1.dat", "Documents/Downloads/c1 (1).dat", "Documents/c2.dat", "Documents/Downloads/c2 (1).dat"):
        assert (tank / p).exists()


def test_read_only_copies_are_never_moved(client, tank):
    d = scan(client, "bob")                                  # bob may only read Documents and Media
    g = group_of(d, "Documents/Lease agreement.pdf")
    assert g and not g["fixable"]
    d = apply(client, "bob", d, [{"group": g["id"], "keep": 0}])
    assert d["progress"]["moved"] == 0
    assert (tank / "Documents/Downloads/Lease agreement (1).pdf").exists()


def test_server_always_keeps_one_copy(client, tank):
    d = scan(client, "alice")
    g = group_of(d, "Documents/Lease agreement.pdf")
    for keep in (-1, 3, None, True, "0"):
        r = client.post("/api/duplicates/apply", json={"user": "alice", "scan": d["result"]["id"],
                                                       "choices": [{"group": g["id"], "keep": keep}]})
        assert r.status_code == 400, keep
    r = client.post("/api/duplicates/apply", json={"user": "alice", "scan": "old", "choices": [{"group": g["id"], "keep": 0}]})
    assert r.status_code == 400
    assert all((tank / p).exists() for p in ("Documents/Lease agreement.pdf", "Documents/Downloads/Lease agreement (1).pdf"))


def test_undo_never_overwrites(client, tank):
    d = scan(client, "alice")
    g = group_of(d, "Office/Projects/Plan.docx")
    d = apply(client, "alice", d, [{"group": g["id"], "keep": g["keep"]}])
    put(tank / "Office/Projects/Copy of Plan.docx", b"new work")
    client.post("/api/duplicates/undo", json={"user": "alice", "fix": d["fixes"][0]["id"]})
    assert (tank / "Office/Projects/Copy of Plan.docx").read_bytes() == b"new work"
    assert (tank / "Office/Projects/Copy of Plan (restored).docx").stat().st_size == 52_000


def test_bad_user_names(client):
    for u in ("../x", "nobody", ""):
        assert client.get("/api/duplicates", params={"user": u}).status_code in (400, 422)
        assert client.post("/api/duplicates/apply", json={"user": u, "scan": "x", "choices": []}).status_code == 400
