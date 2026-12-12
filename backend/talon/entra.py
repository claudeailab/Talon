"""Microsoft Entra ID (Azure AD) app used for OneDrive.

Sign-in uses the OAuth 2.0 authorization code flow with PKCE: the browser
opens Microsoft's consent page in a popup, Microsoft redirects back to
``https://<nas>/api/onedrive/callback`` and Talon exchanges the code for
tokens with the app's client secret. Only the standard library is used.
"""
from __future__ import annotations

import base64
import hashlib
import json
import re
import secrets
import ssl
import urllib.error
import urllib.parse
import urllib.request
from typing import Optional, Tuple

from .util import UserError, natural

LOGIN = "https://login.microsoftonline.com"
GRAPH = "https://graph.microsoft.com/v1.0"
SCOPES = "offline_access User.Read Files.ReadWrite"
LOGIN_SCOPES = "openid profile email User.Read"      # signing in to Talon itself
GUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
ACCOUNT_TYPES = {"common": "Personal and work or school accounts",
                 "organizations": "Work or school accounts",
                 "consumers": "Personal Microsoft accounts"}
ACCOUNTS = {"common": "Work or school and personal accounts can connect OneDrive",
            "consumers": "Personal accounts can connect OneDrive",
            "tenant": "Accounts of your organization can connect OneDrive"}
ORIGIN_RE = re.compile(r"^https?://[A-Za-z0-9.\-\[\]:]+$")


def tenant_of(cfg: dict) -> str:
    """Authority segment: common / organizations / consumers / <tenant id>."""
    t = (cfg.get("tenant") or "common").strip()
    return t if t in ACCOUNT_TYPES or GUID_RE.match(t) else "common"


DOMAIN_RE = re.compile(r"^(?=.{3,253}$)[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$")


def resolve_tenant(text: str) -> str:
    """Work or school: the tenant ID, or the organization's email domain (for
    example contoso.com), which Microsoft's public sign-in metadata turns into
    the tenant ID. Personal accounts: "consumers"."""
    t = (text or "").strip().lower()
    if t in ("consumers", "common", "organizations") or GUID_RE.match(t):
        return t
    if "@" in t:
        t = t.split("@", 1)[1]
    if not DOMAIN_RE.match(t):
        raise UserError("Enter your organization's email domain (for example contoso.com) or its tenant ID")
    status, text_ = _request(f"{LOGIN}/{t}/v2.0/.well-known/openid-configuration")
    m = re.search(r"/([0-9a-fA-F-]{36})/v2\.0", _json(text_).get("issuer", "")) if status == 200 else None
    if not m:
        raise UserError(f"Microsoft does not know an organization with the domain {t}. "
                        "Check the domain, or enter the tenant ID from the app's Overview page.")
    return m.group(1).lower()


PERSONAL_TENANT = "9188040d-6c67-4c5b-b112-36a304b66dad"   # personal Microsoft accounts


def tenant_from_token(access_token: str) -> Optional[str]:
    """The tenant ID inside a work or school access token (a JWT); personal
    account tokens are not readable and give None."""
    try:
        part = access_token.split(".")[1]
        tid = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))).get("tid")
    except (IndexError, ValueError):
        return None
    if not isinstance(tid, str) or not GUID_RE.match(tid) or tid.lower() == PERSONAL_TENANT:
        return None
    return tid.lower()


def redirect_uri(origin: str) -> str:
    origin = (origin or "").rstrip("/")
    if not ORIGIN_RE.match(origin):
        raise UserError("Invalid web interface address")
    return origin + "/api/onedrive/callback"


def configured(cfg: dict) -> bool:
    return bool(cfg.get("client_id") and cfg.get("client_secret"))


def validate(cfg: dict) -> dict:
    out = {"tenant": tenant_of(cfg), "client_id": (cfg.get("client_id") or "").strip(),
           "client_secret": cfg.get("client_secret") or ""}
    if out["client_id"] and not GUID_RE.match(out["client_id"]):
        raise UserError("Application (client) ID must look like 00000000-0000-0000-0000-000000000000")
    t = (cfg.get("tenant") or "common").strip()
    if t not in ACCOUNT_TYPES and not GUID_RE.match(t):
        raise UserError("Directory (tenant) ID must look like 00000000-0000-0000-0000-000000000000")
    return out


# ---------------------------------------------------------------- HTTP helpers
def _request(url: str, data: Optional[dict] = None, token: Optional[str] = None,
             timeout: float = 20) -> Tuple[int, str]:
    body = urllib.parse.urlencode(data).encode() if data is not None else None
    headers = {"User-Agent": "Talon-NAS"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, data=body, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ssl.create_default_context()) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except (urllib.error.URLError, OSError) as e:
        raise UserError(f"Cannot reach Microsoft: {getattr(e, 'reason', e)}") from e


def _json(text: str) -> dict:
    try:
        return json.loads(text)
    except ValueError:
        return {}


def _error_codes(payload: dict, text: str = "") -> set:
    codes = set(payload.get("error_codes") or [])
    codes |= {int(c) for c in re.findall(r"AADSTS(\d+)", text or payload.get("error_description", ""))}
    return codes


def explain(codes: set, fallback: str) -> str:
    known = {
        700016: "The Application (client) ID was not found. Check the ID and the account type.",
        7000215: "The client secret is wrong. Copy the secret *Value*, not its ID.",
        7000222: "The client secret has expired. Create a new one in the Entra portal.",
        90002: "The directory (tenant) was not found.",
        50011: "The redirect URI is not registered on the app. Add the address shown in Talon.",
        500113: "The app has no redirect URI. Add the address shown in Talon.",
        50194: "The app only allows accounts of its own organization. Choose 'Work or school "
               "accounts' with your tenant ID, or change Supported account types in the portal.",
        700054: "The app does not allow the requested sign-in. Check the platform is 'Web'.",
        65001: "Permission was not granted. Allow the requested access when signing in.",
        7000218: "A client secret is required. Enter it in Talon.",
    }
    for c in codes:
        if c in known:
            return known[c]
    return fallback


# ---------------------------------------------------------------- connection test
def test(cfg: dict, origin: str) -> list:
    """Check app ID, secret and redirect URI against Microsoft. Returns check results."""
    cfg = validate(cfg)
    checks = []
    if not cfg["client_id"] or not cfg["client_secret"]:
        raise UserError("Enter the Application (client) ID and the client secret first")
    tenant = cfg["tenant"]
    redirect = redirect_uri(origin)

    # 1. App and secret: redeem a deliberately invalid code. "Invalid code" means
    #    Microsoft accepted the client ID and secret.
    status, text = _request(f"{LOGIN}/{tenant}/oauth2/v2.0/token", {
        "client_id": cfg["client_id"], "client_secret": cfg["client_secret"],
        "grant_type": "authorization_code", "code": "talon-connection-test",
        "redirect_uri": redirect, "scope": SCOPES})
    payload = _json(text)
    codes = _error_codes(payload, text)
    app_ok = bool(codes & {70000, 9002313, 54005, 70008, 900144}) or status == 200
    checks.append({"name": "Application ID and client secret", "ok": app_ok,
                   "detail": "Accepted by Microsoft" if app_ok else
                   explain(codes, payload.get("error_description", text[:200]).split("\r\n")[0])})
    if not app_ok:
        return checks

    # 2. Which accounts the app allows, and the redirect URI: Microsoft's sign-in
    #    page shows AADSTS errors for an unregistered redirect URI.
    authority = detect_onedrive_authority(cfg, redirect)
    q = urllib.parse.urlencode({"client_id": cfg["client_id"], "response_type": "code",
                                "redirect_uri": redirect, "scope": SCOPES,
                                "response_mode": "query", "state": "talon-test"})
    status, text = _request(f"{LOGIN}/{authority}/oauth2/v2.0/authorize?{q}")
    codes = _error_codes({}, text)
    ok = status == 200 and not codes
    checks.append({"name": "Redirect URI", "ok": ok,
                   "detail": redirect if ok else explain(codes, f"Microsoft returned HTTP {status}")})
    checks.append({"name": "Accounts", "ok": True, "detail": ACCOUNTS.get(authority, ACCOUNTS["tenant"])})
    # 3. One organization: may the app read its users (Users → Entra ID Users)?
    if GUID_RE.match(tenant):
        try:
            directory_users(app_token(cfg)["access_token"], limit=1)
            checks.append({"name": "Directory users (Entra ID Users)", "ok": True,
                           "detail": "The app can read your organization's users"})
        except UserError as e:
            checks.append({"name": "Directory users (Entra ID Users)", "ok": False, "detail": str(e)})
    return checks


# ---------------------------------------------------------------- sign-in
def new_pkce() -> Tuple[str, str]:
    verifier = secrets.token_urlsafe(64)[:96]
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=")
    return verifier, challenge.decode()


def onedrive_authority(cfg: dict) -> str:
    """Where OneDrive signs in: "common" when the app allows work or school and
    personal accounts, "consumers" for personal accounts only, else the tenant.
    Detected from the app itself (see detect_onedrive_authority)."""
    a = (cfg.get("onedrive_authority") or "").strip()
    return a if a in ACCOUNT_TYPES or GUID_RE.match(a) else tenant_of(cfg)


def _allows(client_id: str, authority: str, redirect: str) -> bool:
    """Does Microsoft's sign-in page accept this app at this authority?"""
    q = urllib.parse.urlencode({"client_id": client_id, "response_type": "code", "redirect_uri": redirect,
                                "scope": SCOPES, "response_mode": "query", "state": "talon-probe"})
    status, text = _request(f"{LOGIN}/{authority}/oauth2/v2.0/authorize?{q}")
    if status != 200 or 'id="errorCode"' in text or 'id="errorDescription"' in text:   # personal account error page
        return False
    codes = _error_codes({}, text) | {int(c) for c in re.findall(r'"sErrorCode":"(\d+)"', text)}
    return not (codes - {50058})   # 50058: nobody is signed in yet, the sign-in page is shown


def detect_onedrive_authority(cfg: dict, redirect: str) -> str:
    """Which accounts the app registration allows, so nobody has to choose an
    account type: its own organization, personal accounts, or both."""
    # Microsoft checks the app before sign-in only at "consumers" and "organizations";
    # every app allows its own organization.
    if not _allows(cfg["client_id"], "consumers", redirect):
        return tenant_of(cfg)
    return "common" if _allows(cfg["client_id"], "organizations", redirect) else "consumers"


def authorize_url(cfg: dict, redirect: str, state: str, challenge: str) -> str:
    q = urllib.parse.urlencode({
        "client_id": cfg["client_id"], "response_type": "code", "redirect_uri": redirect,
        "response_mode": "query", "scope": SCOPES, "state": state, "prompt": "select_account",
        "code_challenge": challenge, "code_challenge_method": "S256"})
    return f"{LOGIN}/{onedrive_authority(cfg)}/oauth2/v2.0/authorize?{q}"


def _token(cfg: dict, data: dict, scope: str = SCOPES, authority: Optional[str] = None) -> dict:
    data = {"client_id": cfg["client_id"], "client_secret": cfg["client_secret"],
            "scope": scope, **data}
    status, text = _request(f"{LOGIN}/{authority or onedrive_authority(cfg)}/oauth2/v2.0/token", data)
    payload = _json(text)
    if status != 200 or "access_token" not in payload:
        raise UserError(explain(_error_codes(payload, text),
                                payload.get("error_description", "Sign-in failed").split("\r\n")[0]))
    return payload


def redeem_code(cfg: dict, code: str, redirect: str, verifier: str) -> dict:
    return _token(cfg, {"grant_type": "authorization_code", "code": code,
                        "redirect_uri": redirect, "code_verifier": verifier})


def login_url(cfg: dict, redirect: str, state: str, challenge: str, nonce: str) -> str:
    """Sign in to Talon with a Microsoft account (OpenID Connect)."""
    q = urllib.parse.urlencode({
        "client_id": cfg["client_id"], "response_type": "code", "redirect_uri": redirect,
        "response_mode": "query", "scope": LOGIN_SCOPES, "state": state, "nonce": nonce,
        "prompt": "select_account", "code_challenge": challenge, "code_challenge_method": "S256"})
    return f"{LOGIN}/{tenant_of(cfg)}/oauth2/v2.0/authorize?{q}"


def login_identity(cfg: dict, code: str, redirect: str, verifier: str, nonce: str) -> dict:
    """Redeem a sign-in code and return who signed in: {tid, oid, email, name}.

    The ID token comes straight from Microsoft's token endpoint over TLS, in
    exchange for the code and the app's client secret, so its signature does not
    need checking (OpenID Connect Core 3.1.3.7); audience and nonce are checked."""
    t = _token(cfg, {"grant_type": "authorization_code", "code": code,
                     "redirect_uri": redirect, "code_verifier": verifier}, LOGIN_SCOPES, tenant_of(cfg))
    try:
        part = t["id_token"].split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    except (KeyError, IndexError, ValueError):
        raise UserError("Microsoft did not return who signed in") from None
    if claims.get("aud") != cfg["client_id"] or claims.get("nonce") != nonce:
        raise UserError("The Microsoft sign-in could not be verified. Try again.")
    if not claims.get("tid") or not claims.get("oid"):
        raise UserError("Microsoft did not return who signed in")
    return {"tid": claims["tid"], "oid": claims["oid"],
            "email": claims.get("email") or claims.get("preferred_username") or "",
            "name": claims.get("name") or ""}


def app_token(cfg: dict) -> dict:
    """A token for the app itself (client credentials), to read the directory's
    users. Needs a tenant ID and the Application permission User.Read.All with
    admin consent."""
    data = {"client_id": cfg["client_id"], "client_secret": cfg["client_secret"],
            "grant_type": "client_credentials", "scope": "https://graph.microsoft.com/.default"}
    status, text = _request(f"{LOGIN}/{tenant_of(cfg)}/oauth2/v2.0/token", data)
    payload = _json(text)
    codes = _error_codes(payload, text)
    if codes & {700016, 7000229}:
        # Microsoft knows the app (sign-in works) but not in this directory: the app was
        # registered in another tenant, or it was never approved in this one
        raise UserError("The app is not registered in the directory with this Directory (tenant) ID, "
                        "or the Application (client) ID is wrong. In Entra, open the app's Overview page "
                        "and copy both IDs from there into Settings → Entra ID: the Directory (tenant) ID "
                        "shown next to its Application (client) ID.")
    if status != 200 or "access_token" not in payload:
        raise UserError(explain(codes,
                                payload.get("error_description", "Could not read the directory").split("\r\n")[0]))
    return payload


def directory_users(token: str, limit: int = 5000) -> list:
    """The directory's users: [{id, name, upn, email, enabled}]."""
    url = GRAPH + "/users?$select=id,displayName,userPrincipalName,mail,accountEnabled&$top=999"
    out = []
    while url and len(out) < limit:
        status, text = _request(url, token=token)
        payload = _json(text)
        if status == 403:
            raise UserError("The Entra ID app may not read the directory. In the Entra portal add the "
                            "Application permission User.Read.All (Microsoft Graph) and click Grant admin consent.")
        if status != 200:
            raise UserError(f"Entra ID: {(payload.get('error') or {}).get('message') or f'HTTP {status}'}")
        for u in payload.get("value", []):
            out.append({"id": u["id"], "name": u.get("displayName") or "", "upn": u.get("userPrincipalName") or "",
                        "email": u.get("mail") or "", "enabled": u.get("accountEnabled", True)})
        url = payload.get("@odata.nextLink")
    return out


def refresh(cfg: dict, refresh_token: str) -> dict:
    return _token(cfg, {"grant_type": "refresh_token", "refresh_token": refresh_token})


# ---------------------------------------------------------------- Microsoft Graph
def graph(token: str, path: str) -> dict:
    status, text = _request(GRAPH + path, token=token)
    payload = _json(text)
    if status != 200:
        msg = (payload.get("error") or {}).get("message") or f"HTTP {status}"
        raise UserError(f"OneDrive: {msg}")
    return payload


def account_info(token: str) -> dict:
    me = graph(token, "/me?$select=displayName,userPrincipalName,mail")
    drive = graph(token, "/me/drive?$select=id,driveType,quota")
    quota = drive.get("quota") or {}
    return {"name": me.get("displayName") or "", "email": me.get("mail") or me.get("userPrincipalName") or "",
            "drive_id": drive.get("id"), "drive_type": drive.get("driveType") or "personal",
            "used": quota.get("used") or 0, "total": quota.get("total") or 0}


def list_items(token: str, path: str) -> list:
    """Folders first, then files: [{name, folder, size}]."""
    path = path.strip("/")
    url = "/me/drive/root/children" if not path else \
        f"/me/drive/root:/{urllib.parse.quote(path)}:/children"
    data = graph(token, url + "?$select=name,folder,file,size&$top=999")
    items = [{"name": i["name"], "folder": "folder" in i, "size": i.get("size") or 0}
             for i in data.get("value", []) if "folder" in i or "file" in i]
    return sorted(items, key=lambda i: (not i["folder"], natural(i["name"])))
