"""Scheduled → Tonight: the plan of everything Talon runs by itself, where jobs meet, the rules
that make them wait for each other, and restarting or powering off once jobs are done."""
import time

from talon import coordinate as co


def at(h, m=0, day=0):
    return time.mktime((2026, 11, 27 + day, h, m, 0, 0, 0, -1))


def _backup(client, name="USB Archive", when="daily", hhmm="02:00"):
    r = client.post("/api/backup", json={"name": name, "disk_uuid": "demo-sdj1", "when": when, "time": hhmm,
                                         "eject": False, "keep_days": 30, "disk_label": "", "run_now": False,
                                         "sources": [{"volume": "tank", "folders": ["Documents"]}]})
    assert r.status_code == 200, r.text
    return r.json()


def _script(client, name, sched):
    r = client.post("/api/scheduled", json={"name": name, "script": "true", "run_as": "root", "timeout": 60,
                                            "schedule": sched, "notify": "failure", "skip_if_running": True})
    assert r.status_code == 200, r.text
    return r.json()


def _night(client):
    nas = client.app.state.nas
    _backup(client)
    _script(client, "Clean old downloads", {"kind": "daily", "time": "03:00"})
    assert client.put("/api/update/settings", json={"auto_install": True, "auto_time": "03:00"}).status_code == 200
    assert client.put("/api/os-update/auto", json={"mode": "security", "time": "03:00", "restart": True}).status_code == 200
    return nas


def test_occurrences():
    assert co.last_occurrence("02:00", at(1)) == at(2, day=-1)
    assert co.last_occurrence("02:00", at(2)) == at(2)
    assert co.occurrences("02:00", at(1), at(1, day=2)) == [at(2), at(2, day=1)]
    friday = time.localtime(at(12)).tm_wday
    assert co.occurrences("02:00", at(1), at(1, day=8), friday) == [at(2), at(2, day=7)]


def test_plan_and_conflicts(client):
    nas = _night(client)
    items = nas.coord.plan(at(12), at(12, day=1))
    kinds = {i["kind"] for i in items}
    assert {"backup", "script", "talon_update", "os_update"} <= kinds and "system" not in kinds
    nas.state.update(lambda d: d.__setitem__("ramlog", {"enabled": True}))      # SD-card protection on
    assert any(i["kind"] == "system" for i in nas.coord.plan(at(12), at(12, day=1)))
    os_item = next(i for i in items if i["kind"] == "os_update")
    assert os_item["restarts"] == "nas" and os_item["installs"]
    # rules on (the default): nothing breaks, the updates wait
    cs = nas.coord.conflicts(items)
    titles = [c["title"] for c in cs]
    assert any(t.startswith("System updates at 03:00 restarts the NAS while Script") for t in titles)
    assert any(t.startswith("Talon update at 03:00 restarts Talon") for t in titles)
    assert any("both start around 03:00" in t for t in titles)
    assert all(c["level"] == "info" for c in cs)
    # rules off: a restart stops jobs and two installers can fail
    client.put("/api/scheduling/rules", json={"wait": False, "one_installer": False})
    cs = nas.coord.conflicts(items)
    assert cs[0]["level"] == "error" and all(c["notify"] for c in cs if c["level"] == "error")
    # each one comes with a time where it meets nothing
    fix = next(c["fix"] for c in cs if c["move"]["kind"] == "os_update")
    assert fix and fix["time"] >= "03:30"


def test_backup_restart_conflict_and_fix(client):
    nas = client.app.state.nas
    t = _backup(client, hhmm="02:30")
    nas.state.update(lambda d: d["usb_backup"][t["id"]].update(last={"at": at(2, 30, -1), "duration": 2 * 3600}))
    client.put("/api/os-update/auto", json={"mode": "all", "time": "03:00", "restart": True})
    client.put("/api/scheduling/rules", json={"wait": False})
    items = nas.coord.plan(at(12), at(12, day=1))
    c = next(c for c in nas.coord.conflicts(items) if c["move"]["kind"] == "os_update")
    assert c["level"] == "error" and "unfinished backup version" in c["text"]
    assert c["fix"]["time"] == "05:00"
    # Move: the system updates' own setting changes
    r = client.post("/api/scheduling/move", json={"ref": c["fix"]["ref"], "time": c["fix"]["time"]})
    assert r.status_code == 200, r.text
    assert nas.osupdate.auto_settings()["time"] == "05:00"
    assert client.post("/api/scheduling/move", json={"ref": {"kind": "backup", "id": t["id"]}, "time": "9:99"}).status_code == 400


def test_heavy_jobs_meet(client):
    nas = client.app.state.nas
    _backup(client, "One", hhmm="02:00")
    _backup(client, "Two", hhmm="02:10")
    cs = nas.coord.conflicts(nas.coord.plan(at(12), at(12, day=1)))
    assert [c["level"] for c in cs] == ["warning"] and not cs[0]["notify"]
    client.put("/api/scheduling/rules", json={"apart": True})
    cs = nas.coord.conflicts(nas.coord.plan(at(12), at(12, day=1)))
    assert [c["level"] for c in cs] == ["info"]


def test_overview_api(client):
    _night(client)
    d = client.get("/api/scheduling?days=7").json()
    assert d["rules"] == co.RULE_DEFAULTS and len(d["lanes"]) == len(co.LANES)
    assert d["end"] - d["start"] == 7 * 86400
    assert sum(1 for i in d["items"] if i["kind"] == "backup") == 7
    r = client.get("/api/scheduling/running").json()
    assert r == {"running": [], "blocking": [], "pending_power": None}


def test_may_start_waits_for_running_jobs(client):
    nas = client.app.state.nas
    c = nas.coord
    assert c.may_start("os_update") == (True, [])
    nas.backup.progress["x"] = {"state": "running", "started": time.time(), "percent": 10}
    ok, waits = c.may_start("os_update")
    assert not ok and waits[0]["kind"] == "backup"
    assert c.may_start("os_update", restarts=False)[0]          # no restart: nothing to wait for
    assert any("waits for" in a["message"] for a in nas.state.activity.entries())
    assert c.may_start_heavy("antivirus")                       # heavy jobs meet unless "apart"
    c.save_rules({"apart": True}, "admin")
    assert not c.may_start_heavy("antivirus")
    c.save_rules({"wait": False}, "admin")
    assert c.may_start("os_update")[0]
    del nas.backup.progress["x"]
    # one installer at a time
    nas.osupdate.progress = {"state": "running", "started": time.time()}
    ok, waits = c.may_start("talon_update")
    assert not ok and waits[0]["kind"] == "os_update"
    assert not c.may_start_heavy("backup")                      # nothing heavy while updates install


def test_talon_update_waits(client, monkeypatch):
    from talon import update
    nas = client.app.state.nas
    u = nas.coord.updater
    monkeypatch.setattr(update, "fetch_latest_release",
                        lambda repo: {"tag": "v9.0.0", "name": "v9", "notes": "", "url": "", "published_at": ""})
    calls = []
    monkeypatch.setattr(u, "start", lambda user: calls.append(user) or {})
    u.set_auto_install(True)
    u.set_auto_time("03:00")
    nas.backup.progress["x"] = {"state": "running", "started": time.time()}
    assert u.auto_step(at(3, 5)) == "waiting" and not calls
    assert u.auto_step(at(5, 30)) == "waiting"                  # waits up to 3 hours
    assert u.auto_step(at(6, 30)) is None                       # then the next night
    del nas.backup.progress["x"]
    assert u.auto_step(at(3, 5, 1)) == "started" and calls == ["system"]


def test_catch_up_after_the_nas_was_off(client):
    nas = client.app.state.nas
    t = _backup(client)
    task = lambda: nas.backup._tasks()[t["id"]]
    assert not nas.backup.daily_due(task(), at(12))              # first seen: from now on
    assert not nas.backup.daily_due(task(), at(1, day=1))
    assert nas.backup.daily_due(task(), at(2, day=1))
    assert nas.backup.daily_due(task(), at(9, day=1))           # was off at 02:00: runs when back
    assert not nas.backup.daily_due(task(), at(15, day=1))      # more than 12 hours late: next night
    nas.coord.save_rules({"catch_up": False}, "admin")
    assert not nas.backup.daily_due(task(), at(9, day=1))
    nas.coord.save_rules({"catch_up": True}, "admin")
    nas.backup._mark_daily(t["id"], at(2, 1, day=1))
    assert not nas.backup.daily_due(task(), at(9, day=1))       # ran: not again
    # catch-up off, but Talon was running at 02:00: it only waited for other jobs (up to 3 hours)
    nas.coord.save_rules({"catch_up": False}, "admin")
    nas.coord.started = at(1, day=1)
    assert nas.backup.daily_due(task(), at(4, 30, day=2))
    assert not nas.backup.daily_due(task(), at(5, 30, day=2))
    nas.coord.save_rules({"catch_up": True}, "admin")
    # a new time counts from the change: moving it during the day does not start it at once
    real = time.time
    time.time = lambda: at(14, day=2)
    try:
        nas.backup.update(t["id"], {"time": "05:00"}, "admin")
    finally:
        time.time = real
    assert not nas.backup.daily_due(task(), at(14, 1, day=2))
    assert nas.backup.daily_due(task(), at(5, day=3))
    # the virus scan the same way
    av = nas.antivirus
    av.settings = lambda: {"schedule": "daily", "time": "02:30", "weekday": 6, "volumes": []}
    assert not av.scan_due(at(12))
    assert av.scan_due(at(8, day=1))
    av._mark_scheduled(at(8, day=1))
    assert not av.scan_due(at(9, day=1))


def test_restart_when_jobs_are_done(client):
    nas = client.app.state.nas
    done = []
    nas.p.power = lambda action: done.append(action)
    r = client.post("/api/system/power", json={"action": "poweroff", "when": "idle"})     # nothing runs: now
    assert r.status_code == 200 and not r.json()["waiting"] and done == ["poweroff"]
    nas.backup.progress["x"] = {"state": "running", "started": time.time()}
    r = client.post("/api/system/power", json={"action": "poweroff", "when": "idle"}).json()
    assert r["waiting"] and done == ["poweroff"]
    assert client.get("/api/scheduling/running").json()["pending_power"]["action"] == "poweroff"
    assert nas.coord.power_due() is None
    del nas.backup.progress["x"]
    assert nas.coord.power_due()["action"] == "poweroff"
    assert nas.coord.pending_power is None
    # cancelled: nothing happens
    nas.backup.progress["x"] = {"state": "running", "started": time.time()}
    client.post("/api/system/power", json={"action": "reboot", "when": "idle"})
    assert client.delete("/api/system/power").status_code == 200
    del nas.backup.progress["x"]
    assert nas.coord.power_due() is None


def test_os_restart_waits(client):
    nas = client.app.state.nas
    os_ = nas.osupdate
    restarted = []
    os_._restart = lambda: restarted.append(1)
    os_.demo = False
    nas.state.update(lambda d: d.__setitem__("os_updates", {**(d.get("os_updates") or {}), "restart_waiting": time.time()}))
    nas.backup.progress["x"] = {"state": "running", "started": time.time()}
    assert not os_.restart_if_waiting(nas.coord)
    del nas.backup.progress["x"]
    assert os_.restart_if_waiting(nas.coord) and restarted == [1]
    assert not os_.restart_if_waiting(nas.coord)                # once


def test_evening_email(client):
    nas = _night(client)
    sent = []
    nas.notifier.send = lambda event, subject, body: sent.append((event, subject, body))
    assert nas.coord.evening_email(at(12)) is None              # before 18:00
    assert nas.coord.evening_email(at(19)) == [] and not sent   # rules on: nothing goes wrong
    client.put("/api/scheduling/rules", json={"wait": False, "one_installer": False})
    assert nas.coord.evening_email(at(20)) is None              # once a day
    bad = nas.coord.evening_email(at(19, day=1))
    assert bad and sent and sent[0][0] == "schedule" and "Suggested: Move" in sent[0][2]
