def test_emails_have_no_pictures_and_link_to_where_talon_was_opened(client):
    nas = client.app.state.nas
    n = nas.notifier
    # no address seen yet: no button (an address is never guessed)
    text, html = n.compose("usb_backup", "Backup X completed", "Backup X to Disk completed.")
    assert "<img" not in html and "http" not in text.split("-- ")[0]
    # the web interface opened at home and from outside: both are remembered
    assert client.get("/api/auth/me", headers={"Host": "192.168.1.10:8443", "X-Forwarded-Proto": "https"}).status_code == 200
    assert client.get("/api/auth/me", headers={"Host": "nas.example.com"}).status_code == 200
    assert nas.state.get("web_address") == {"home": "https://192.168.1.10:8443", "away": "http://nas.example.com"}
    text, html = n.compose("raid", "RAID md0 is degraded", "RAID md0 is degraded\nDisk sdc failed")
    assert "<img" not in html and 'href="http://nas.example.com/raid"' in html and "https://192.168.1.10:8443/raid" in html
    assert "Open RAID in Talon: http://nas.example.com/raid" in text and "Disk sdc failed" in text
    assert "You get this because" in text
    # a made-up host header is not taken
    client.get("/api/auth/me", headers={"Host": "evil.com/<x>"})
    assert nas.state.get("web_address")["away"] == "http://nas.example.com"


def test_backup_email_tells_what_happened(client):
    from talon.mailview import Mail
    nas = client.app.state.nas
    task = {"id": "t1", "name": "JMS583", "disk_name": "Backup Disk 2", "disk_uuid": "none", "keep_days": 30,
            "when": "daily", "time": "01:50"}
    p = {"started": 1000.0, "finished": 1840.0, "copied": 1248, "deleted": 37}
    m = nas.backup._mail(task, [{"label": "tank/Documents"}], p, None, "; the disk can be unplugged")
    assert isinstance(m, Mail) and m.status == "ok"
    text, html = nas.notifier.compose("usb_backup", "Backup JMS583 completed", "", m)
    assert "1,248 files" in text and "37 files" in text and "14 min" in text and "Daily at 01:50" in text
    assert "can be unplugged" in text
    bad = nas.backup._mail(task, [], p, "The backup disk is full", "")
    assert bad.status == "bad" and "The backup disk is full" in nas.notifier.compose("usb_backup", "x", "", bad)[0]
