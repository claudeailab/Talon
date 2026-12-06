import io
import json
import tarfile
import time

import pytest

from talon import update, updater


def test_version_compare():
    assert update.is_newer("1.0.1", "1.0.0")
    assert update.is_newer("v2.0.0", "1.9.9")
    assert not update.is_newer("1.0.0", "1.0.0")
    assert not update.is_newer("0.9.0", "1.0.0")
    assert not update.is_newer("garbage", "1.0.0")


def test_check_keeps_last_good_result(tmp_path, monkeypatch):
    from talon.config import Config
    from talon.state import State
    cfg = Config(state_file=str(tmp_path / "s.json"), update_status_file=str(tmp_path / "u.json"))
    st = State(cfg.state_file)
    u = update.Updater(cfg, st)
    monkeypatch.setattr(update, "fetch_latest_release",
                        lambda repo: {"tag": "v9.0.0", "name": "v9", "notes": "n", "url": "u",
                                      "published_at": "x"})
    assert u.check(force=True)["latest"] == "9.0.0"
    assert u.info()["available"]

    def boom(repo):
        raise update.UserError("offline")
    monkeypatch.setattr(update, "fetch_latest_release", boom)
    r = u.check(force=True)
    assert r["latest"] == "9.0.0" and r["error"] == "offline"


def test_stale_running_status_reports_failed(tmp_path):
    from talon.config import Config
    from talon.state import State
    p = tmp_path / "u.json"
    p.write_text(json.dumps({"state": "running", "heartbeat": time.time() - 1000}))
    cfg = Config(state_file=str(tmp_path / "s.json"), update_status_file=str(p))
    assert update.Updater(cfg, State(cfg.state_file)).status()["state"] == "failed"


def test_extract_rejects_path_traversal(tmp_path):
    arc = tmp_path / "bad.tgz"
    with tarfile.open(arc, "w:gz") as tf:
        data = b"x"
        ti = tarfile.TarInfo("../evil")
        ti.size = len(data)
        tf.addfile(ti, io.BytesIO(data))
    with pytest.raises(Exception):
        updater.extract(str(arc), str(tmp_path / "out"))
    assert not (tmp_path / "evil").exists()


def test_demo_update_flow(client):
    info = client.get("/api/update").json()
    assert info["available"] and info["latest"] == "1.1.0"
    r = client.post("/api/update/install")
    assert r.status_code == 200 and r.json()["state"] == "running"
    assert client.post("/api/update/install").status_code == 400   # already running
    saw_restart = False
    for _ in range(300):
        h = client.get("/api/health")
        if h.status_code == 503:
            saw_restart = True
        elif h.json()["version"] == "1.1.0" and not h.json()["updating"]:
            break
        time.sleep(0.1)
    assert saw_restart
    assert client.get("/api/update/status").json()["state"] == "success"
    me = client.get("/api/auth/me")
    assert me.json()["version"] == "1.1.0"   # session survived
    assert me.headers["X-Talon-Version"] == "1.1.0"   # open pages see the new version and reload


def test_update_check_interval(client):
    assert client.get("/api/update").json()["interval_hours"] == 6
    assert client.put("/api/update/settings", json={"interval_hours": 24}).json()["interval_hours"] == 24
    assert client.get("/api/update").json()["interval_hours"] == 24
    assert client.put("/api/update/settings", json={"interval_hours": 0}).json()["interval_hours"] == 0
    for bad in (5, "x", None, -1):
        assert client.put("/api/update/settings", json={"interval_hours": bad}).status_code == 400


def test_update_auto_install_and_os_interval(client):
    assert client.get("/api/update").json()["auto_install"] is False
    assert client.put("/api/update/settings", json={"auto_install": True}).json()["auto_install"] is True
    assert client.get("/api/update").json()["interval_hours"] in (0, 1, 6, 12, 24, 168)   # untouched
    os_ = client.get("/api/os-update").json()
    assert os_["auto"]["interval_hours"] == 24
    assert client.put("/api/os-update/auto", json={"interval_hours": 168}).json()["auto"]["interval_hours"] == 168
    assert client.put("/api/os-update/auto", json={"interval_hours": 5}).status_code == 400
    # the time Talon updates install at
    assert client.get("/api/update").json()["auto_time"] == "03:00"
    assert client.put("/api/update/settings", json={"auto_time": "02:15"}).json()["auto_time"] == "02:15"
    assert client.put("/api/update/settings", json={"auto_time": "2:15pm"}).status_code == 400


def test_automatic_install_asks_github_first_and_retries(tmp_path, monkeypatch):
    from talon.config import Config
    from talon.state import State
    cfg = Config(state_file=str(tmp_path / "s.json"), update_status_file=str(tmp_path / "u.json"))
    st = State(cfg.state_file)
    u = update.Updater(cfg, st)
    at = lambda h, m=0: time.mktime((2026, 11, 27, h, m, 0, 0, 0, -1))
    calls = []
    monkeypatch.setattr(update, "fetch_latest_release",
                        lambda repo: {"tag": "v9.0.0", "name": "v9", "notes": "", "url": "", "published_at": ""})
    monkeypatch.setattr(u, "start", lambda user: calls.append(user) or {})
    assert u.auto_step(at(3, 5)) is None                      # off
    u.set_auto_install(True)
    assert u.auto_step(at(12)) is None                        # outside 03:00-05:00
    # "How often to check" is "only manually" and nothing was checked: it asks GitHub at 03:00
    u.set_interval(0)
    assert u.info()["latest"] is None
    assert u.auto_step(at(3, 5)) == "started" and calls == ["system"]
    assert u.auto_step(at(3, 10)) is None                     # once per night
    # a try that could not start is reported and tried again the next night
    def boom(user):
        raise update.UserError("systemd is busy")
    monkeypatch.setattr(u, "start", boom)
    assert u.auto_step(at(3, 5) + 86400) == "failed"
    assert any("could not start" in a["message"] for a in st.activity.entries())
    monkeypatch.setattr(u, "start", lambda user: calls.append(user) or {})
    assert u.auto_step(at(3, 20) + 86400) is None             # not twice in one night
    assert u.auto_step(at(3, 5) + 2 * 86400) == "started"


def test_daily_window():
    from talon.util import daily_window
    at = lambda h, m=0: time.mktime((2026, 11, 27, h, m, 0, 0, 0, -1))
    assert daily_window("03:00", at(1)) == (False, at(3))                        # before: today at 03:00
    assert daily_window("03:00", at(3, 30)) == (True, at(3, 30))                 # in the window, not run yet
    assert daily_window("03:00", at(3, 40), last_run=at(3, 31)) == (False, at(3) + 86400)   # done: tomorrow
    assert daily_window("03:00", at(6))[0] is False                              # the window has passed
    assert daily_window("23:30", at(0, 15) + 86400)[0] is True                   # 00:15: still in the window of 23:30


def test_parse_changelog():
    text = "# notes\n\n## 1.0.3\n- Three\n- Three b\n\n## 1.0.2\n\n## v1.0.1\n- One\nnot a change\n"
    assert update.parse_changelog(text) == [{"version": "1.0.3", "items": ["Three", "Three b"]},
                                            {"version": "1.0.1", "items": ["One"]}]


def test_changelog_asks_github_only_when_there_is_something_new(tmp_path, monkeypatch):
    import os
    from talon.config import Config
    from talon.state import State
    cfg = Config(state_file=str(tmp_path / "s.json"), update_status_file=str(tmp_path / "u.json"))
    st = State(cfg.state_file)
    u = update.Updater(cfg, st)
    calls = []

    def fake_get(url, timeout=15):
        calls.append(url)
        if url.endswith("CHANGELOG.md"):
            return b"## 9.0.2\n- Never released\n\n## 9.0.1\n- Newer\n\n## 9.0.0\n- Older\n"
        return json.dumps([{"tag_name": "v9.0.1", "published_at": "2026-11-26T15:04:36Z"},
                           {"tag_name": "v9.0.0", "published_at": "2026-11-23T12:00:00Z"}]).encode()
    monkeypatch.setattr(update, "_get", fake_get)

    # nothing saved: the installed CHANGELOG.md at once, GitHub asked in the background
    first = u.changelog()
    assert first["versions"] and first["versions"][0]["date"] is None
    for _ in range(50):
        if not u._changelog_busy:
            break
        time.sleep(0.05)
    cl = u.changelog()
    assert [v["version"] for v in cl["versions"]] == ["9.0.1", "9.0.0"]            # 9.0.2 was never released
    assert cl["versions"][0]["date"] == 1795705476.0                               # 2026-11-26 15:04:36 UTC

    # nothing new: no more questions, also after a restart (it is saved)
    asked = len(calls)
    assert not u._changelog_due(u._saved_changelog())
    again = update.Updater(cfg, st)
    assert [v["version"] for v in again.changelog()["versions"]] == ["9.0.1", "9.0.0"] and len(calls) == asked

    # something new: a newer version found by the update check, or Talon was updated
    st.update(lambda d: d.__setitem__("update_check", {"latest": "99.0.0"}))
    assert again._changelog_due(again._saved_changelog())
    st.update(lambda d: d.__setitem__("update_check", {}))
    again.current = "9.9.9"
    assert again._changelog_due(again._saved_changelog())

    # offline with nothing saved: the installed copy without dates; a failed try waits an hour
    os.remove(u._changelog_file)
    u._changelog = {}
    monkeypatch.setattr(update, "fetch_changelog", lambda repo, **kw: (_ for _ in ()).throw(update.UserError("Could not reach GitHub: down")))
    cl = u.changelog()
    assert cl["versions"][0]["date"] is None and cl["versions"][0]["items"]
    for _ in range(50):
        if not u._changelog_busy:
            break
        time.sleep(0.05)
    assert u.changelog()["error"].startswith("Could not reach GitHub") and not u._changelog_due(u._saved_changelog())


def test_changelog_api(client):
    for _ in range(50):                                 # the demo fills in made-up dates in the background
        cl = client.get("/api/update/changelog").json()
        if not cl["refreshing"] and all(v["date"] for v in cl["versions"]):
            break
        time.sleep(0.1)
    assert cl["versions"] and all(v["items"] for v in cl["versions"])
    assert any(v["version"] == cl["current"] for v in cl["versions"])            # the installed one is listed
    assert all(v["date"] for v in cl["versions"])

def test_release_feed_without_the_api(monkeypatch):
    """Update checks read GitHub's release feed (no hourly limit), skipping the iPhone app's
    release, and turn its notes into "- " lines."""
    feed = b"""<?xml version="1.0"?><feed>
  <entry><id>tag:github.com,2008:Repository/1/ios-app</id><updated>2026-12-05T10:00:00Z</updated>
    <link rel="alternate" type="text/html" href="https://github.com/o/r/releases/tag/ios-app"/>
    <content type="html">&lt;p&gt;app&lt;/p&gt;</content></entry>
  <entry><id>tag:github.com,2008:Repository/1/v1.0.9</id><updated>2026-12-04T17:46:28Z</updated>
    <link rel="alternate" type="text/html" href="https://github.com/o/r/releases/tag/v1.0.9"/>
    <content type="html">&lt;ul&gt;
&lt;li&gt;The NAS&amp;#39;s id&lt;/li&gt;
&lt;li&gt;&lt;strong&gt;Faster&lt;/strong&gt; checks&lt;/li&gt;
&lt;/ul&gt;</content></entry>
  <entry><id>tag:github.com,2008:Repository/1/v1.0.8</id><updated>2026-12-03T09:00:00Z</updated>
    <link rel="alternate" type="text/html" href="https://github.com/o/r/releases/tag/v1.0.8"/>
    <content type="html">&lt;ul&gt;&lt;li&gt;Older&lt;/li&gt;&lt;/ul&gt;</content></entry>
</feed>"""
    asked = []

    def fake(url, timeout=15, accept=""):
        asked.append(url)
        if url.endswith("releases.atom"):
            return feed
        if url.endswith("CHANGELOG.md"):
            return b"## 1.0.9\n- The NAS's id\n\n## 1.0.8\n- Older\n\n## 1.0.7\n- Never released\n\n## 1.0.6\n- Old\n"
        raise AssertionError(f"the API was asked: {url}")

    monkeypatch.setattr(update, "_get", fake)
    rel = update.fetch_latest_release("o/r")
    assert rel["tag"] == "v1.0.9" and rel["url"].endswith("/v1.0.9")
    assert rel["notes"] == "- The NAS's id\n- Faster checks"
    assert rel["published_at"] == "2026-12-04T17:46:28Z"
    # dates: from the feed and those saved before; 1.0.7 never got released (no date)
    cl = update.fetch_changelog("o/r", known={"1.0.6": 1000.0})
    assert [v["version"] for v in cl] == ["1.0.9", "1.0.8", "1.0.6"]
    assert not any("api.github.com" in u for u in asked)


def test_how_long_updates_take_here(tmp_path):
    """The update screen counts down from how long the steps took on this NAS before."""
    from talon.config import Config
    from talon.state import State
    cfg = Config(state_file=str(tmp_path / "s.json"), update_status_file=str(tmp_path / "u.json"))
    u = update.Updater(cfg, State(cfg.state_file))
    assert u.expected() is None                                   # the first update: no guess
    # the updater writes when each step began
    st = updater.Status(str(tmp_path / "w.json"))
    st.step("download", "x")
    assert set(st.data["times"]) == {"download"}
    for n, (a, b, c, d, e) in enumerate([(0, 4, 6, 30, 40), (0, 6, 8, 40, 52), (0, 5, 7, 300, 310)]):
        t0 = 1000.0 * (n + 1)
        u._remember({"state": "success", "times": {"download": t0 + a, "backup": t0 + b, "install": t0 + c,
                                                   "restart": t0 + d, "done": t0 + e}})
    u._remember({"state": "success", "times": {"download": 3000.0, "backup": 3005.0, "install": 3007.0,
                                               "restart": 3300.0, "done": 3310.0}})   # the same one again: once
    assert len(u.state.get("update_timings")) == 3
    assert u.expected() == {"download": 5, "backup": 2, "install": 32, "restart": 10}   # the median: one slow run doesn't count much
    u._remember({"state": "failed", "times": {}})
    assert len(u.state.get("update_timings")) == 3
