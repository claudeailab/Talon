#!/usr/bin/env python3
"""App Store Connect steps of the hand-started App Store upload (ci.yml, jobs appstore-*).

  appstore.py plan
      Which version to upload: the one in ios/project.yml, raised when Apple has already
      approved, is reviewing or sells it (it is closed for new builds), or has a higher one.
      Writes version=... to $GITHUB_OUTPUT. Runs before the Mac starts, so a closed version
      or a wrong key costs no macOS minutes.

  appstore.py prepare BUILD
      The same as finish, for a build uploaded earlier (its version comes from Apple).

  appstore.py submit VERSION BUILD
      Submits App Store version VERSION for Apple's review, only if build BUILD is the one it
      has (what the owner said yes to). Started by hand, after the owner's yes, each time.

  appstore.py certs
      Lists the signing certificates; writes their IDs to $GITHUB_OUTPUT (certs=- ID ID ...).

  appstore.py clean - ID ID ...
      Revokes every certificate not in the given list (the list taken before the upload): the
      temporary ones the upload's automatic signing created. Their private keys went with the
      build machine, so nothing can use them; apps on the App Store and in TestFlight are not
      affected.

  appstore.py revoke ID ...
      Revokes the given certificates (leftovers of earlier uploads).

  appstore.py finish VERSION BUILD
      After the upload: waits until Apple has processed the build, gives it the notes of
      ios/WHATS_NEW.md in TestFlight and gets the App Store version ready: creates it (or
      renames the one being prepared), sets What's New and picks the build. Submitting it for
      review is left to the owner. Problems here are warnings: the upload itself is done.

Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY (the .p8 text) in the environment, and PyJWT
with cryptography. ASC_API overrides Apple's address (tests).
"""
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import jwt

API = os.environ.get("ASC_API", "https://api.appstoreconnect.apple.com")
ROOT = Path(__file__).resolve().parents[2]
PROJECT = ROOT / "ios" / "project.yml"
NOTES = ROOT / "ios" / "WHATS_NEW.md"
# states of a version that is still being prepared: it takes new builds and changes
OPEN = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED",
        "INVALID_BINARY", "READY_FOR_REVIEW"}
WAIT = int(os.environ.get("ASC_WAIT", "2700"))    # how long Apple may take to process the build
POLL = int(os.environ.get("ASC_POLL", "30"))


class Apple(Exception):
    pass


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900,
                       "aud": "appstoreconnect-v1"},
                      os.environ["ASC_KEY"], algorithm="ES256",
                      headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def call(method, path, body=None, params=None, tries=3):
    url = path if path.startswith("http") else API + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    data = json.dumps(body).encode() if body is not None else None
    for attempt in range(tries):
        req = urllib.request.Request(url, data=data, method=method, headers={
            "Authorization": "Bearer " + token(), "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            text = e.read().decode(errors="replace")
            if e.code >= 500 and attempt + 1 < tries:
                time.sleep(10)
                continue
            try:
                text = "; ".join(f"{x.get('title')}: {x.get('detail')}" for x in json.loads(text)["errors"])
            except (ValueError, KeyError, TypeError):
                pass
            raise Apple(f"{method} {path} → {e.code}: {text}") from None
        except (urllib.error.URLError, TimeoutError) as e:
            if attempt + 1 < tries:
                time.sleep(10)
                continue
            raise Apple(f"{method} {path}: {e}") from None


def every(path, params=None):
    """All items of a list, page by page."""
    out, page = [], call("GET", path, params=params)
    while True:
        out += page.get("data", [])
        nxt = page.get("links", {}).get("next")
        if not nxt:
            return out
        page = call("GET", nxt)


def key(v):
    n = [int(x) for x in re.findall(r"\d+", v)][:3]
    return tuple(n + [0] * (3 - len(n)))


def raise_version(v):
    n = [int(x) for x in re.findall(r"\d+", v)] or [1, 0]
    n[-1] += 1
    return ".".join(map(str, n))


def project():
    text = PROJECT.read_text()
    version = re.search(r'MARKETING_VERSION:\s*"?([\d.]+)"?', text).group(1)
    bundle = re.search(r"PRODUCT_BUNDLE_IDENTIFIER:\s*(\S+)", text).group(1)   # the app comes first
    return version, bundle


def app(bundle):
    apps = call("GET", "/v1/apps", params={"filter[bundleId]": bundle})["data"]
    if not apps:
        raise Apple(f"No app with the bundle ID {bundle} in App Store Connect")
    return apps[0]


def state(v):
    a = v["attributes"]
    return a.get("appVersionState") or a.get("appStoreState") or ""


def versions(app_id):
    return every(f"/v1/apps/{app_id}/appStoreVersions", {"filter[platform]": "IOS", "limit": "200"})


def choose(wanted, found):
    """The version to upload. found: (versionString, state) of every App Store version."""
    closed = [s for s, st in found if st not in OPEN]
    preparing = [s for s, st in found if st in OPEN]
    version = max([wanted] + preparing, key=key)       # one prepared by hand in App Store Connect
    if closed and key(version) <= key(max(closed, key=key)):
        version = raise_version(max(closed, key=key))
    return version


def summary(text):
    print(text)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write(text + "\n")


def plan():
    wanted, bundle = project()
    a = app(bundle)
    found = [(v["attributes"]["versionString"], state(v)) for v in versions(a["id"])]
    for s, st in sorted(found, key=lambda x: key(x[0])):
        print(f"At Apple: {s} {st}")
    version = choose(wanted, found)
    if version != wanted:
        summary(f"ios/project.yml says {wanted}, which Apple has closed or passed: uploading **{version}** "
                f"(ios/project.yml is raised to it after the upload).")
    else:
        summary(f"Uploading version **{version}**.")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as f:
            f.write(f"version={version}\n")


def wait_for_build(app_id, number):
    end = time.time() + WAIT
    while True:
        try:
            builds = call("GET", "/v1/builds", params={"filter[app]": app_id, "filter[version]": number})["data"]
        except Apple as e:
            print(f"Asking Apple failed, trying again: {e}")
            builds = []
        if builds:
            b = builds[0]
            st = b["attributes"].get("processingState")
            if st == "VALID":
                return b
            if st in ("FAILED", "INVALID"):
                raise Apple(f"Apple could not process build {number} ({st}); see the email from Apple")
            print(f"Build {number}: {st}")
        else:
            print(f"Build {number}: not listed by Apple yet")
        if time.time() > end:
            raise Apple(f"Build {number} is still not processed after {WAIT // 60} minutes")
        time.sleep(POLL)


def notes():
    try:
        text = NOTES.read_text().strip()
    except OSError:
        return ""
    return text[:4000]


def testflight(build, text, locale):
    locs = every(f"/v1/builds/{build['id']}/betaBuildLocalizations")
    for loc in locs:
        call("PATCH", f"/v1/betaBuildLocalizations/{loc['id']}", {"data": {
            "type": "betaBuildLocalizations", "id": loc["id"], "attributes": {"whatsNew": text}}})
    if not locs:
        call("POST", "/v1/betaBuildLocalizations", {"data": {
            "type": "betaBuildLocalizations", "attributes": {"locale": locale, "whatsNew": text},
            "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})


def store_version(app_id, version):
    found = versions(app_id)
    for v in found:
        if v["attributes"]["versionString"] == version:
            if state(v) in OPEN:
                return v
            raise Apple(f"Version {version} is {state(v)} at Apple: it can no longer be changed")
    for v in found:
        if state(v) in OPEN:      # Apple allows one version in preparation: give it this number
            old = v["attributes"]["versionString"]
            call("PATCH", f"/v1/appStoreVersions/{v['id']}", {"data": {
                "type": "appStoreVersions", "id": v["id"], "attributes": {"versionString": version}}})
            print(f"Renamed the version being prepared from {old} to {version}")
            return v
    v = call("POST", "/v1/appStoreVersions", {"data": {
        "type": "appStoreVersions", "attributes": {"platform": "IOS", "versionString": version},
        "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
    print(f"Created version {version}")
    return v


def finish(version, number):
    _, bundle = project()
    a = app(bundle)
    app_id, locale = a["id"], a["attributes"].get("primaryLocale") or "en-US"
    text = notes()
    build = wait_for_build(app_id, number)
    summary(f"Build {version} ({number}) is processed and in TestFlight.")
    problems = []
    if text:
        try:
            testflight(build, text, locale)
            summary("TestFlight's What to Test: ios/WHATS_NEW.md.")
        except Apple as e:
            problems.append(f"TestFlight notes: {e}")
    try:
        v = store_version(app_id, version)
        if text:
            for loc in every(f"/v1/appStoreVersions/{v['id']}/appStoreVersionLocalizations"):
                call("PATCH", f"/v1/appStoreVersionLocalizations/{loc['id']}", {"data": {
                    "type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": {"whatsNew": text}}})
        call("PATCH", f"/v1/appStoreVersions/{v['id']}/relationships/build",
             {"data": {"type": "builds", "id": build["id"]}})
        summary(f"App Store version {version} is ready with this build"
                + (" and What's New from ios/WHATS_NEW.md" if text else "")
                + ". Nothing was submitted: open App Store Connect → Talon NAS → "
                  f"iOS App {version} → **Add for Review**, then **Submit for Review**.")
    except Apple as e:
        problems.append(f"App Store version: {e}")
    for p in problems:
        print(f"::warning::{p}")
        summary(f"- Not done: {p}")


def prepare(number):
    _, bundle = project()
    build = wait_for_build(app(bundle)["id"], number)
    version = call("GET", f"/v1/builds/{build['id']}/preReleaseVersion")["data"]["attributes"]["version"]
    finish(version, number)


def submit(version, number):
    _, bundle = project()
    app_id = app(bundle)["id"]
    found = [v for v in versions(app_id) if v["attributes"]["versionString"] == version]
    if not found or state(found[0]) not in OPEN:
        raise Apple(f"Version {version} is not waiting to be submitted at Apple"
                    + (f" (it is {state(found[0])})" if found else ""))
    v = found[0]
    build = call("GET", f"/v1/appStoreVersions/{v['id']}/build").get("data")
    if not build or build["attributes"].get("version") != number:
        have = build["attributes"].get("version") if build else "none"
        raise Apple(f"Version {version} has build {have}, not {number}: nothing was submitted")
    for loc in every(f"/v1/appStoreVersions/{v['id']}/appStoreVersionLocalizations"):
        print(f"What's New ({loc['attributes'].get('locale')}):\n{loc['attributes'].get('whatsNew')}")
    drafts = every("/v1/reviewSubmissions", {"filter[app]": app_id, "filter[platform]": "IOS",
                                              "filter[state]": "READY_FOR_REVIEW"})
    if drafts:
        sub = drafts[0]
    else:
        sub = call("POST", "/v1/reviewSubmissions", {"data": {
            "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
    try:
        call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
            "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
            "appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
    except Apple as e:
        if not drafts or "409" not in str(e):
            raise
        print(f"Already in the review draft: {e}")
    call("PATCH", f"/v1/reviewSubmissions/{sub['id']}", {"data": {
        "type": "reviewSubmissions", "id": sub["id"], "attributes": {"submitted": True}}})
    summary(f"Submitted version {version} (build {number}) for Apple's review.")


def certificates():
    certs = every("/v1/certificates", {"limit": "200"})
    for c in certs:
        a = c["attributes"]
        print(f"{c['id']}  {a.get('certificateType')}  {a.get('displayName') or a.get('name')}"
              f"  expires {(a.get('expirationDate') or '')[:10]}")
    return certs


def certs():
    found = certificates()
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as f:
            f.write("certs=- " + " ".join(c["id"] for c in found) + "\n")


def revoke(ids):
    for i in ids:
        call("DELETE", f"/v1/certificates/{i}")
        summary(f"Revoked the temporary signing certificate {i}.")


def clean(known):
    if known[:1] != ["-"]:
        raise Apple("No list of the certificates from before the upload: nothing was revoked")
    new = [c for c in certificates() if c["id"] not in set(known[1:])]
    if not new:
        print("The upload left no certificate behind")
    revoke([c["id"] for c in new])


def main():
    try:
        if sys.argv[1:2] == ["plan"]:
            plan()
        elif sys.argv[1:2] == ["prepare"] and len(sys.argv) == 3 and sys.argv[2].isdigit():
            prepare(sys.argv[2])
        elif sys.argv[1:2] == ["submit"] and len(sys.argv) == 4 and sys.argv[3].isdigit():
            submit(sys.argv[2], sys.argv[3])
        elif sys.argv[1:2] == ["certs"]:
            certs()
        elif sys.argv[1:2] == ["clean"]:
            clean(sys.argv[2:])
        elif sys.argv[1:2] == ["revoke"] and len(sys.argv) > 2:
            revoke(sys.argv[2:])
        elif sys.argv[1:2] == ["finish"] and len(sys.argv) == 4:
            finish(sys.argv[2], sys.argv[3])
        else:
            sys.exit(__doc__)
    except Apple as e:
        print(f"::error::{e}")
        sys.exit(1)


if __name__ == "__main__":
    main()
