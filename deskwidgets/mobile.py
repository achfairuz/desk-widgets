"""DeskWidgets Mobile: the data behind `/api/mobile/*` (contract: docs/mobile-api.md) and `deskctl mobile …`.

The phone reaches `deskctl serve --mobile` over the same Wi-Fi or Tailscale, always HTTPS (deskwidgets/lan.py).
This module holds pairing (QR / 6-digit code),
device tokens (only their SHA-256 is stored), and the views and actions of the app. Everything reuses what the
widgets already do: prompts go through backends.send_prompt (same routing as the Prompt widget), PM popups through
backends.answer_dialog, agents through deskwidgets/agents.py, tasks through the audit functions of core.

Files in the data folder (all written 0600):
    mobile-devices.json   {"devices": [{"id", "name", "platform", "tokenHash", "relayKey", "createdAt", "lastSeenAt"}]}
    mobile-pairing.json   {"code", "createdAt", "expiresAt", "fails", "lockedUntil"}   (also written by the macOS app)
    mobile-server.json    {"host", "port", "lan", "tailscale", "fp", "pid", "at"} while `deskctl serve --mobile` runs
    mobile-pm.json        {"items": [...]} messages the phone sent to the PM
    mobile-relay.json     {"macId"}: this Mac's name on the Agora relay
    relay-status.json     what the macOS app's relay is doing (written by Sources/RelayService.swift)

Relay (away from the Wi-Fi): the macOS app logs in to Agora Signaling and passes end-to-end encrypted requests on
to this server on 127.0.0.1 (Sources/RelayCore.swift). Here: the per-phone key and what `deskctl mobile status` shows.
"""

import base64
import datetime
import hashlib
import hmac
import os
import re
import secrets
import socket
import threading
import time
import unicodedata
import uuid
from urllib.parse import quote

from . import agents, backends, core, lan, voice_call

DEFAULT_PORT = 47823
PAIR_TTL = 5 * 60
PAIR_MAX_FAILS = 5
PAIR_LOCK = 5 * 60
PM_LIMIT = 200
PANE_RE = re.compile(r"^[A-Za-z0-9_:%.@$-]{1,60}$")
ITEM_RE = re.compile(r"^[A-Za-z0-9_.-]{1,20}$")
VIAS = ("voice", "text", "quick")


class ApiError(Exception):
    """An error for the phone: HTTP status, short code, Indonesian message."""

    def __init__(self, status, code, message):
        Exception.__init__(self, message)
        self.status = status
        self.code = code
        self.message = message


# ---------------------------------------------------------------------------------------------------------
# This Mac: name, addresses, running server


_mac_name = None


def mac_name():
    global _mac_name
    if _mac_name is None:
        name = ""
        if core.platform_name() == "darwin":
            st, out, _ = core._run_quiet(["/usr/sbin/scutil", "--get", "ComputerName"], timeout=2)
            name = out.strip() if st == 0 else ""
        _mac_name = name or socket.gethostname().split(".")[0] or "Mac"
    return _mac_name


def _is_tailscale(ip):
    """100.64.0.0/10 (the CGNAT range Tailscale hands out)."""
    m = re.fullmatch(r"(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})", ip or "")
    return bool(m) and int(m.group(1)) == 100 and 64 <= int(m.group(2)) <= 127


def tailscale_ip():
    """This computer's Tailscale IPv4, or "" when Tailscale is not running. `tailscale ip -4` (PATH, then the
    macOS app's CLI), then the network interfaces (ifconfig). DESKWIDGETS_TAILSCALE_IP overrides."""
    env = (os.environ.get("DESKWIDGETS_TAILSCALE_IP") or "").strip()
    if env:
        return env
    for exe in ("tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale",
                "/opt/homebrew/bin/tailscale"):
        st, out, _ = core._run_quiet([exe, "ip", "-4"], timeout=3)
        if st == 0:
            ip = next((l.strip() for l in out.splitlines() if _is_tailscale(l.strip())), "")
            if ip:
                return ip
    st, out, _ = core._run_quiet(["/sbin/ifconfig"], timeout=3)
    if st == 0:
        for m in re.finditer(r"inet (\d+\.\d+\.\d+\.\d+)", out):
            if _is_tailscale(m.group(1)):
                return m.group(1)
    return ""


def server_info_path():
    return core.path("mobile-server.json")


def server_info():
    """What a running `deskctl serve --mobile` wrote ({"host", "port", "pid"}), or None when it is not running."""
    d = core.load_or(server_info_path(), None)
    if not isinstance(d, dict) or not d.get("port"):
        return None
    pid = d.get("pid")
    if isinstance(pid, int) and pid > 0 and os.name == "posix":
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return None
        except OSError:
            pass
    return d


def write_server_info(port, lan_ips, tailscale, fp, token_file=""):
    core.write_atomic(server_info_path(), {
        "host": (list(lan_ips) + [tailscale])[0], "port": port, "lan": list(lan_ips), "tailscale": tailscale,
        "fp": fp, "tokenFile": token_file, "pid": os.getpid(), "at": core.now_iso()})


def addresses(use_lan=True):
    """{"lan": [ip…], "tailscale": ip or ""} of this computer now."""
    return {"lan": lan.lan_ips() if use_lan else [], "tailscale": tailscale_ip()}


def connection():
    """How the phone reaches this Mac: {"port", "fp", "addresses": {"lan", "tailscale"}}; in the pair answer and
    `home`, so the app follows a changed LAN address."""
    info = server_info()
    if info:
        found = {"lan": [x for x in info.get("lan") or [] if isinstance(x, str)],
                 "tailscale": str(info.get("tailscale") or "")}
    else:
        found = addresses()
    return {"port": int((info or {}).get("port") or DEFAULT_PORT), "fp": (info or {}).get("fp") or lan.fingerprint(),
            "addresses": found}


def clear_server_info():
    d = core.load_or(server_info_path(), None)
    if isinstance(d, dict) and d.get("pid") == os.getpid():
        try:
            os.remove(server_info_path())
        except OSError:
            pass


# ---------------------------------------------------------------------------------------------------------
# Pairing


def pairing_path():
    return core.path("mobile-pairing.json")


QR_MAX = 230        # bytes deskwidgets/qr.py can hold


def pair_url(port, code, name, lan_ips, tailscale, fp):
    """The QR code text: host/port = the first address to try, lan/ts = all of them, fp = certificate to pin."""
    hosts = list(lan_ips) + ([tailscale] if tailscale else [])
    n = name[:40]
    while True:
        url = "deskwidgets://pair?host=%s&port=%d&code=%s&name=%s" % (hosts[0], int(port), code, quote(n, safe=""))
        if lan_ips:
            url += "&lan=" + ",".join(lan_ips)
        if tailscale:
            url += "&ts=" + tailscale
        url += "&fp=" + fp
        if len(url) <= QR_MAX or not n:
            return url
        n = n[:-1]


def pair_start():
    """New 6-digit code (5 minutes, single use; replaces the previous one). Returns what `deskctl mobile pair`
    and the menu bar show: {"code", "expiresAt", "host", "port", "lan", "tailscale", "fp", "name", "url",
    "serverRunning"}."""
    running = server_info() is not None
    if not lan.fingerprint():
        try:
            lan.ensure_cert()
        except core.DeskError:
            pass                      # no openssl: no QR; `serve --mobile` says why
    conn = connection()
    found, port, fp = conn["addresses"], conn["port"], conn["fp"]
    hosts = found["lan"] + ([found["tailscale"]] if found["tailscale"] else [])
    code = "%06d" % secrets.randbelow(1000000)
    now = datetime.datetime.now().astimezone().replace(microsecond=0)
    exp = (now + datetime.timedelta(seconds=PAIR_TTL)).isoformat()
    with core.locked():
        d = core.load_or(pairing_path(), {})
        if not isinstance(d, dict):
            d = {}
        d.update({"code": code, "createdAt": now.isoformat(), "expiresAt": exp})
        core.write_atomic(pairing_path(), d)
    name = mac_name()
    url = pair_url(port, code, name, found["lan"], found["tailscale"], fp) if hosts and fp else ""
    return {"code": code, "expiresAt": exp, "host": hosts[0] if hosts else "", "port": port, "lan": found["lan"],
            "tailscale": found["tailscale"], "fp": fp, "name": name, "url": url, "serverRunning": running}


def pair(code, device_name, platform):
    """POST /api/mobile/pair → {"deviceToken", "deviceId", "macName", "profile", "port", "fp", "addresses",
    "relay"}."""
    code = str(code or "").strip()
    now = datetime.datetime.now().astimezone()
    with core.locked():
        d = core.load_or(pairing_path(), {})
        if not isinstance(d, dict):
            d = {}
        until = core.parse_iso(d.get("lockedUntil"))
        if until and until > now:
            mins = int((until - now).total_seconds() // 60) + 1
            raise ApiError(429, "locked", "Terlalu banyak kode salah. Coba lagi dalam %d menit." % mins)
        exp = core.parse_iso(d.get("expiresAt"))
        active = isinstance(d.get("code"), str) and re.fullmatch(r"\d{6}", d["code"]) and exp and exp > now
        if not active:
            raise ApiError(410, "expired", "Kode sudah tidak berlaku. Buat kode baru di Mac (Sambungkan HP).")
        if not re.fullmatch(r"\d{6}", code) or not hmac.compare_digest(code.encode(), d["code"].encode()):
            fails = int(d.get("fails") or 0) + 1
            d["fails"] = fails
            if fails >= PAIR_MAX_FAILS:
                d["fails"] = 0
                d["lockedUntil"] = (now + datetime.timedelta(seconds=PAIR_LOCK)).replace(microsecond=0).isoformat()
                d.pop("code", None)
            core.write_atomic(pairing_path(), d)
            if fails >= PAIR_MAX_FAILS:
                raise ApiError(429, "locked", "Terlalu banyak kode salah. Coba lagi dalam 5 menit.")
            raise ApiError(403, "wrong_code", "Kode salah (%d dari %d percobaan)." % (fails, PAIR_MAX_FAILS))
        for k in ("code", "expiresAt", "createdAt", "lockedUntil"):
            d.pop(k, None)
        d["fails"] = 0
        core.write_atomic(pairing_path(), d)
        token = secrets.token_urlsafe(32)
        dev = {"id": secrets.token_hex(6), "name": " ".join(str(device_name or "HP").split())[:60] or "HP",
               "platform": re.sub(r"[^a-z0-9_-]", "", str(platform or "").lower())[:20],
               "relayKey": _new_relay_key(), "tokenHash": _hash(token), "createdAt": core.now_iso(), "lastSeenAt": core.now_iso()}
        devs = devices()
        devs.append(dev)
        _devices_save(devs)
    return dict(connection(), deviceToken=token, deviceId=dev["id"], macName=mac_name(),
                profile=core.profile_name(core.load_config()), relay=relay_info(dev["id"]))


# ---------------------------------------------------------------------------------------------------------
# Devices


def devices_path():
    return core.path("mobile-devices.json")


def _hash(token):
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def devices():
    d = core.load_or(devices_path(), {})
    ds = d.get("devices") if isinstance(d, dict) and isinstance(d.get("devices"), list) else []
    return [x for x in ds if isinstance(x, dict) and x.get("id") and x.get("tokenHash")]


def _devices_save(devs):
    core.write_atomic(devices_path(), {"devices": devs})


def authenticate(token):
    """The device this token belongs to, or None. Touches lastSeenAt at most once a minute."""
    if not token or len(token) > 200:
        return None
    h = _hash(token)
    dev = next((d for d in devices() if hmac.compare_digest(str(d["tokenHash"]), h)), None)
    if not dev:
        return None
    seen = core.parse_iso(dev.get("lastSeenAt"))
    if not seen or (datetime.datetime.now().astimezone() - seen).total_seconds() > 60:
        with core.locked():
            devs = devices()
            for d in devs:
                if d["id"] == dev["id"]:
                    d["lastSeenAt"] = core.now_iso()
            _devices_save(devs)
    return dev


def revoke(key):
    """Remove a device by id (or exact name). Its token stops working at once."""
    k = str(key or "").strip()
    with core.locked():
        devs = devices()
        hit = [d for d in devs if d["id"] == k] or [d for d in devs if str(d.get("name") or "").lower() == k.lower()]
        if not hit:
            raise core.DeskError("perangkat %r tidak ada (lihat: deskctl mobile devices)" % k)
        _devices_save([d for d in devs if d not in hit])
    return hit


# ---------------------------------------------------------------------------------------------------------
# Relay (Agora Signaling, App ID only): configuration and the per-phone key

APP_ID_RE = re.compile(r"^[0-9a-fA-F]{32}$")


def _new_relay_key():
    return base64.b64encode(secrets.token_bytes(32)).decode("ascii")


def relay_app_id(c=None):
    """config.json relay.appId, or "" (relay off)."""
    c = c if c is not None else core.load_config()
    r = c.get("relay") if isinstance(c.get("relay"), dict) else {}
    v = str(r.get("appId") or "").strip()
    return v if APP_ID_RE.match(v) else ""


def mask(app_id):
    return "%s…%s" % (app_id[:4], app_id[-4:]) if app_id else ""


def mac_user_id():
    """This Mac's user id on the relay ("mac-<12 hex>"), made once."""
    p = core.path("mobile-relay.json")
    with core.locked():
        d = core.load_or(p, None)
        mid = d.get("macId") if isinstance(d, dict) else None
        if not (isinstance(mid, str) and re.fullmatch(r"[0-9a-f]{12}", mid)):
            mid = secrets.token_hex(6)
            core.write_atomic(p, {"macId": mid})
    return "mac-" + mid


def relay_info(device_id, c=None):
    """What one phone needs to use the relay; also GET /api/mobile/relay (direct connection only: it carries the
    key). A phone paired before the relay existed gets its key here."""
    app_id = relay_app_id(c)
    mac = mac_user_id()
    with core.locked():
        devs = devices()
        dev = next((d for d in devs if d["id"] == device_id), None)
        if dev is None:
            raise ApiError(401, "unauthorized", "Perangkat tidak dikenal.")
        if not dev.get("relayKey"):
            dev["relayKey"] = _new_relay_key()
            _devices_save(devs)
    return {"enabled": bool(app_id), "appId": app_id, "key": dev["relayKey"], "userId": "phone-" + device_id,
            "macUserId": mac}


def relay_status(c=None):
    """{"configured", "appId" (masked), "state", "detail", "lastRequestAt"}: config plus what the app last wrote."""
    app_id = relay_app_id(c)
    out = {"configured": bool(app_id), "appId": mask(app_id), "state": "off", "detail": "relay.appId belum diatur",
           "lastRequestAt": None}
    if not app_id:
        return out
    d = core.load_or(core.path("relay-status.json"), None)
    alive = isinstance(d, dict) and isinstance(d.get("pid"), int) and d["pid"] > 0
    if alive and os.name == "posix":
        try:
            os.kill(d["pid"], 0)
        except ProcessLookupError:
            alive = False
        except OSError:
            pass
    if not alive:
        out.update(state="appNotRunning", detail="app DeskWidgets (macOS) tidak jalan")
    else:
        out.update(state=str(d.get("state") or "?"), detail=str(d.get("detail") or ""),
                   lastRequestAt=d.get("lastRequestAt"))
    return out


# ---------------------------------------------------------------------------------------------------------
# Agents in the terminal panes (herdr; read-only)

RUNNER = None               # tests: a fake `backends.run`
_agents_lock = threading.Lock()
_agents_cache = {"ts": 0.0, "items": [], "panes": None}    # panes: every pane id herdr listed, None = unknown
_since = {}                 # pane → (status, since timestamp): when the pane's current status was first seen
_titles = {}                # pane → the job title of the agent in it (terminal title, "" when none)
CLOCK = time.time           # tests: a fake clock
TITLE_MAX = 80
STATUSES = ("working", "blocked", "done", "idle")


def _source(c=None):
    """The herdr source of deskwidgets/agents.py when panes can be read now, else None."""
    src = agents.source(c, RUNNER)
    if src.kind != "herdr" or src.problem():
        return None
    return src


def agents_list(c=None, max_age=3.0):
    """Every pane that runs an agent: [{"name", "workspace", "pane", "status", "detail", "minutes"}]."""
    now = CLOCK()
    with _agents_lock:
        if now - _agents_cache["ts"] < max_age:
            return [dict(a) for a in _agents_cache["items"]]
        src = _source(c)
        items, pane_ids = [], None
        if src is not None:
            try:
                panes = src._json(["pane", "list"]).get("panes") or []
            except core.DeskError:
                return [dict(a) for a in _agents_cache["items"]]      # herdr hiccup: keep the last answer
            names, wss, tabs = {}, {}, {}
            for args, key, idk, into in ((["agent", "list"], "agents", "pane_id", names),
                                         (["workspace", "list"], "workspaces", "workspace_id", wss),
                                         (["tab", "list"], "tabs", "tab_id", tabs)):
                try:
                    for x in src._json(args).get(key) or []:
                        if isinstance(x, dict) and x.get(idk) and (x.get("name") or x.get("label")):
                            into[x[idk]] = x.get("name") or x.get("label")
                except core.DeskError:
                    pass
            pane_ids = set(p["pane_id"] for p in panes if isinstance(p, dict) and p.get("pane_id"))
            used = set()
            for p in panes:
                if not isinstance(p, dict) or not p.get("pane_id") or not p.get("agent"):
                    continue
                pid = p["pane_id"]
                status = p.get("agent_status") if p.get("agent_status") in STATUSES else "idle"
                prev = _since.get(pid)
                if not prev or prev[0] != status:
                    _since[pid] = prev = (status, now)
                name = str(names.get(pid) or tabs.get(p.get("tab_id") or "") or pid)
                if name in used:
                    name = "%s %s" % (name, pid)
                used.add(name)
                ws = p.get("workspace_id") or ""
                _titles[pid] = _job_title(p.get("terminal_title_stripped") or p.get("terminal_title"),
                                          (names.get(pid), p.get("agent"), "claude"))
                items.append({"name": name, "workspace": wss.get(ws, ws), "pane": pid, "status": status,
                              "detail": str(p.get("terminal_title_stripped") or p.get("label") or ""),
                              "minutes": int((now - prev[1]) // 60)})
            for pid in [k for k in _since if k not in set(i["pane"] for i in items)]:
                _since.pop(pid, None)
                _titles.pop(pid, None)
        _agents_cache.update({"ts": now, "items": items, "panes": pane_ids})
        return [dict(a) for a in items]


def reset_cache():
    with _agents_lock:
        _agents_cache.update({"ts": 0.0, "items": [], "panes": None})
        _since.clear()
        _titles.clear()


def _job_title(raw, names=()):
    """What the agent in a pane is working on, from its terminal title: leading status icons (spinner, "✳", "◐")
    dropped, at most TITLE_MAX characters; "" when there is none or it is only the agent's own name."""
    t = str(raw or "").strip()
    i = 0
    while i < len(t) and (t[i].isspace() or t[i] in "·•" or unicodedata.category(t[i]).startswith("S")):
        i += 1
    t = " ".join(t[i:].split())
    if not t or t.lower() in set(str(n).strip().lower() for n in names if n):
        return ""
    return t if len(t) <= TITLE_MAX else t[:TITLE_MAX - 1].rstrip() + "…"


def _since_iso(pane, status):
    """ISO time since which `pane` has had `status` (as first seen by agents_list), None when unknown."""
    s = _since.get(pane)
    if not s or s[0] != status:
        return None
    return datetime.datetime.fromtimestamp(s[1]).astimezone().replace(microsecond=0).isoformat()


def agent_screen(name, lines=40, c=None):
    """GET /api/mobile/agents/<name>/screen: the last lines of that agent's pane (read only)."""
    a = next((x for x in agents_list(c) if x["name"] == name or x["pane"] == name), None)
    src = _source(c)
    if not a or src is None:
        raise ApiError(404, "not_found", "Agen %s tidak ditemukan." % name)
    try:
        n = max(1, min(200, int(lines)))
    except (TypeError, ValueError):
        n = 40
    st, out, err = src.runner(src._c(["pane", "read", a["pane"], "--source", "recent", "--lines", str(n)]), 5)
    if st != 0:
        raise ApiError(502, "read_failed", backends.error_message(st, out, err, "herdr"))
    text = agents.ANSI_RE.sub("", out).replace("\r", "")
    return {"name": a["name"], "pane": a["pane"], "status": a["status"], "text": "\n".join(text.split("\n")[-n - 1:])}


# ---------------------------------------------------------------------------------------------------------
# Actions (things that wait for the user): PM popups and agent permission prompts


def _dialogs(c):
    return core.hook_dialogs(backends.from_config(c).can_send_keys, c)


def _dialog_action(d):
    # Options of a dialog read from the PM pane's screen (question or permission), as shown in the terminal. A popup
    # whose screen could not be read has none: it is answered in the terminal (never a blind Enter).
    opts = [{"id": o["id"], "label": o["label"], "description": o.get("detail") or ""}
            for o in d["options"] if not o["isOther"]] if not d["multiSelect"] else []
    if d["canCancel"]:
        opts.append({"id": "cancel", "label": "Batalkan", "description": "Esc di terminal PM"})
    sub = "Izin · " if d["kind"] == "permission" and not d["fallback"] else ""
    if d["answerInTerminal"]:
        sub = "Jawab di terminal · "
    return {"id": "dlg-" + d["id"], "kind": "pmQuestion", "source": d.get("tab") or d.get("pane") or "PM",
            "pane": d.get("pane") or "", "at": d.get("at"), "title": d.get("question") or "PM menunggu tanggapan",
            "subtitle": sub + (d.get("title") or ""), "options": opts, "canReply": bool(d["canReply"])}


def _perm_action(a):
    snip = [s for s in (a.get("snippet") or []) if s]
    where = " · ".join(x for x in (a.get("workspace"), a.get("tab")) if x)
    return {"id": "perm-" + a["id"], "kind": "agentPermission", "agent": a.get("agent") or a["pane"],
            "pane": a["pane"], "at": a.get("since"), "title": snip[0] if snip else (a.get("title") or "Izin"),
            "subtitle": " — ".join(x for x in (snip[1] if len(snip) > 1 else "", where) if x),
            "options": [{"id": "allow", "label": "Izinkan", "description": ""},
                        {"id": "deny", "label": "Tolak", "description": ""}]}


def _perm_alerts():
    return [a for a in agents.read_state()["alerts"] if a.get("kind") == "permission" and not a.get("dismissed")]


def actions(c=None):
    c = c if c is not None else core.load_config()
    return [_dialog_action(d) for d in _dialogs(c)] + [_perm_action(a) for a in _perm_alerts()]


def _item(value):
    """The optional task id of a message ("#12" or "12"); None when absent."""
    s = str(value if value is not None else "").strip().lstrip("#")
    if s and not ITEM_RE.match(s):
        raise ApiError(400, "bad_request", "item tidak valid.")
    return s or None


def answer(action_id, body, c=None):
    """POST /api/mobile/actions/<id>/answer."""
    c = c if c is not None else core.load_config()
    aid = str(action_id)
    opt = str(body.get("optionId") or body.get("decision") or "").strip().lower()
    text = body.get("text").strip() if isinstance(body.get("text"), str) else ""
    if aid.startswith("dlg-"):
        d = next((x for x in _dialogs(c) if x["id"] == aid[4:]), None)
        if not d:
            raise ApiError(409, "gone", "Pertanyaan ini sudah tidak terbuka.")
        option = None
        if opt.startswith("opt-"):
            o = next((x for x in d["options"] if x["id"] == opt and not x["isOther"]), None)
            if not o or d["multiSelect"]:
                raise ApiError(400, "bad_request", "Opsi ini tidak ada; jawab di terminal.")
            action, option = "choose", o["number"]
        elif opt == "allow":
            if d["kind"] != "permission" or not d["options"]:
                raise ApiError(400, "bad_request", "Tidak bisa diizinkan dari sini; jawab di terminal.")
            action = "allow"
        elif opt in ("cancel", "deny"):
            if not d["canCancel"]:
                raise ApiError(400, "bad_request", "Tidak bisa dibatalkan dari sini; jawab di terminal.")
            action = "cancel"
        elif text:
            if not d["canReply"]:
                raise ApiError(400, "bad_request", "Pertanyaan ini tidak menerima teks; pilih salah satu opsi.")
            action = "reply"
        else:
            raise ApiError(400, "bad_request", "Isi optionId atau text.")
        err, r = backends.answer_dialog(d, action, text, _item(body.get("item")), core.profile_name(c), option=option)
        if err:
            raise ApiError(502, "send_failed", err)
        return {"ok": True, "id": aid, "sent": action, "pane": r.get("target")}
    if aid.startswith("perm-"):
        if opt not in ("allow", "deny"):
            raise ApiError(400, "bad_request", "decision harus allow atau deny.")
        a = next((x for x in _perm_alerts() if x["id"] == aid[5:]), None)
        if not a:
            raise ApiError(409, "gone", "Permintaan izin ini sudah tidak ada.")
        # Look at the pane again right now: a key is only ever sent into a permission prompt that is on screen.
        src = _source(c)
        if src is None:
            raise ApiError(409, "not_detected", "Layar agen tidak bisa diperiksa sekarang; jawab di terminal.")
        st, screen, _ = src.runner(src._c(["pane", "read", a["pane"], "--source", "visible"]), 5)
        d = agents.classify(screen if st == 0 else "")
        if st != 0 or d["kind"] != "permission":
            raise ApiError(409, "not_detected", "Prompt izin sudah tidak tampil di pane %s." % a["pane"])
        if opt == "allow":
            first = d["options"][0].lower() if d["options"] else ""
            if d.get("selected") != 0 or not first.startswith("yes"):
                raise ApiError(409, "not_detected", "Pilihan \"Yes\" tidak sedang disorot; jawab di terminal.")
        t = c.get("terminal") if isinstance(c.get("terminal"), dict) else {}
        err = backends.HerdrBackend(a["pane"], t).send_keys(["enter"] if opt == "allow" else ["esc"])
        if err:
            raise ApiError(502, "send_failed", err)
        return {"ok": True, "id": aid, "sent": opt, "pane": a["pane"]}
    raise ApiError(404, "not_found", "Aksi tidak dikenal.")


# ---------------------------------------------------------------------------------------------------------
# PM chat


def pm_path():
    return core.path("mobile-pm.json")


def _pm_mine():
    d = core.load_or(pm_path(), {})
    items = d.get("items") if isinstance(d, dict) and isinstance(d.get("items"), list) else []
    return [m for m in items if isinstance(m, dict) and m.get("id")]


def pm_target(c=None):
    """Where a message from the phone goes now: {"pane", "label"} (no terminal call)."""
    c = c if c is not None else core.load_config()
    r = core.route(c, alive=lambda b, p: None)
    return {"pane": r.get("target") or "", "label": r.get("tab") or r.get("target") or ""}


def _pm_panes(c):
    """(PM sessions whose pane still exists newest first, the pane that gets a message without `target` now). A herdr
    pane counts as gone only when herdr's pane list could be read; tmux panes are never probed."""
    agents_list(c)
    ids = _agents_cache["panes"]

    def alive(backend, pane):
        return False if backend == "herdr" and ids is not None and pane not in ids else None
    live = [s for s in core.sessions_read(c) if alive(s["backend"], s["pane"]) is not False]
    return live, core.route(c, alive=alive).get("target") or ""


def pm_sessions(c=None):
    """GET /api/mobile/pm/sessions: the PM sessions (pm-sessions.json, PM rules applied), newest first, with the
    state of the agent in each pane: `status` working | blocked | idle, `title` what the session works on (its
    terminal title, "" when unknown), `since` when that working/blocked status started (None when idle/unknown;
    first seen by this server, so a change while nobody asked is dated when it was noticed)."""
    c = c if c is not None else core.load_config()
    live, active = _pm_panes(c)
    by_pane = {a["pane"]: a["status"] for a in agents_list(c)}
    with _agents_lock:
        titles = dict(_titles)
        out = []
        for s in live:
            st = by_pane[s["pane"]] if by_pane.get(s["pane"]) in ("working", "blocked") else "idle"
            out.append({"pane": s["pane"], "label": core.session_label(s), "tab": s.get("tab") or "",
                        "workspace": s.get("workspace") or "", "status": st, "active": s["pane"] == active,
                        "lastAt": s.get("at"), "title": titles.get(s["pane"], ""),
                        "since": _since_iso(s["pane"], st) if st != "idle" else None})
    return {"items": out}


def pm_send(text, via="text", target=None, device=None, c=None, item=None):
    """POST /api/mobile/pm/send: forwarded exactly like the Prompt widget (same routing and history). With `item`
    (a task id of the active profile) the message goes to the PM tab that owns that task. A `via: "voice"` message of a
    phone that is in a call ("Ngobrol") is tagged so the PM answers aloud, and starts a turn of that call."""
    c = c if c is not None else core.load_config()
    text = text if isinstance(text, str) else ""
    if not text.strip():
        raise ApiError(400, "bad_request", "Pesan kosong.")
    if len(text) > 20000:
        raise ApiError(400, "bad_request", "Pesan terlalu panjang.")
    via = via if via in VIAS else "text"
    item = _item(item)
    pick = None
    if target not in (None, ""):
        if not isinstance(target, str) or not PANE_RE.match(target) or \
                not any(s["pane"] == target for s in core.sessions_read(c)):
            raise ApiError(400, "unknown_target", "Sesi PM %s tidak dikenal." % target)
        pick = target
    call = voice_call.active_for(device) if via == "voice" else None
    before = voice_call.message_ids() if call else []
    err, entry, be, r = backends.send_prompt(c, text, item=item, pick=pick, profile=core.profile_name(c),
                                             tag=voice_call.TAG if call else "")
    if err:
        raise ApiError(502, "send_failed", err)
    m = {"id": uuid.uuid4().hex[:12], "from": "me", "text": text.strip(), "at": core.now_iso(), "via": via,
         "historyId": entry["id"]}
    if item:
        m["item"] = item
    m["target"] = r.get("target") or ""
    if r["source"] not in ("fixed", "config"):      # a recorded PM session: its replies carry the same pane id
        m.update({"pane": r["target"], "paneBackend": r.get("backend") or ""})
    if device:
        m["device"] = device
    with core.locked():
        items = _pm_mine()
        items.append(m)
        core.write_atomic(pm_path(), {"items": items[-PM_LIMIT:]})
    out = {"id": m["id"], "state": "sent", "pane": m["target"], "label": r.get("tab") or "",
           "note": r.get("note") or ""}
    if call and voice_call.add_turn(call["id"], m.get("pane") or "", item, before):
        out["callId"] = call["id"]
    return out


def _ts(s):
    dt = core.parse_iso(s)
    return dt.timestamp() if dt else 0.0


def pm_messages(after=None, c=None, pane=None):
    """GET /api/mobile/pm/messages: what the phone sent ("me") and what the PM told the user ("pm": deskctl
    notify / reply), oldest first. `pane`: only that PM session's messages (those without a pane belong to the
    active session), and `pmWorking` is about that pane."""
    c = c if c is not None else core.load_config()
    only = pane or ""
    target = pm_target(c)
    by_pane = {a["pane"]: a["status"] for a in agents_list(c)}
    pm = []
    for m in core.messages_read():
        title, body = str(m.get("title") or ""), str(m.get("body") or "")
        text = body if m.get("kind") == "reply" else "\n".join(x for x in (title, body) if x)
        pm.append({"id": str(m["id"]), "from": "pm", "text": text, "at": m.get("at"), "via": "text",
                   "state": "received", "pane": m.get("pane") or "", "item": str(m.get("item") or "")})
    sess = {s["pane"]: s for s in core.sessions_read()}
    mine = _pm_mine()
    newest = {}
    for m in mine:
        newest[m.get("target") or m.get("pane") or ""] = m["id"]
    out = []
    for m in mine:
        # `pane` is only set for a recorded PM session; a message sent to terminal.target (which may be an agent
        # name) is answered by any later PM message.
        pane, at = m.get("pane") or "", _ts(m.get("at"))
        dest = m.get("target") or pane
        s = sess.get(pane) or {}
        if any(_ts(p["at"]) >= at and (not pane or not p["pane"] or p["pane"] == pane) for p in pm):
            state = "replied"
        elif newest.get(dest) == m["id"] and by_pane.get(dest) == "working":
            state = "working"
        elif s.get("event") == "UserPromptSubmit" and _ts(s.get("at")) >= at:
            state = "received"
        else:
            state = "sent"
        out.append({"id": m["id"], "from": "me", "text": m.get("text") or "", "at": m.get("at"),
                    "via": m.get("via") if m.get("via") in VIAS else "text", "state": state, "pane": dest,
                    "item": str(m.get("item") or "")})
    items = sorted(out + pm, key=lambda m: _ts(m["at"]))
    if after:
        i = next((n for n, m in enumerate(items) if m["id"] == after), None)
        if i is not None:
            items = items[i + 1:]
    if only:
        want = (only, "") if only == _pm_panes(c)[1] else (only,)
        items = [m for m in items if m["pane"] in want]
    return {"items": items, "pmWorking": by_pane.get(only or target["pane"]) == "working"}


# ---------------------------------------------------------------------------------------------------------
# Tasks (the active profile's list, as in the Tasks widget: audit.json, tasks-marketing.json, tasks-design.json)

SUMMARY = {"dikerjakan": ("berjalan", "revisi"), "review": ("review", "menunggu-pr"), "hold": ("hold",),
           "selesai": ("selesai",)}


def _task(it, n):
    hist = [h for h in (it.get("history") or []) if isinstance(h, dict) and h.get("at")]
    updated = hist[-1]["at"] if hist else (it.get("finishedAt") or it.get("startedAt") or it.get("createdAt"))
    iid = str(it.get("id") if it.get("id") is not None else n + 1)
    return {"id": iid, "num": int(iid) if iid.isdigit() else n + 1, "title": str(it.get("task") or ""),
            "area": str(it.get("area") or ""), "status": str(it.get("status") or "belum"),
            "pr": str(it.get("pr") or ""), "updatedAt": updated or None,
            "priority": str(it.get("priority") or "")}


def _counts(items):
    counts = {s: 0 for s in core.STATUSES}
    for t in items:
        counts[t["status"]] = counts.get(t["status"], 0) + 1
    summary = {k: sum(counts.get(s, 0) for s in v) for k, v in SUMMARY.items()}
    return counts, summary


def _task_list(c=None):
    c = c if c is not None else core.load_config()
    return core.audit_read(core.profile_name(c))


def tasks(status="", q=""):
    """GET /api/mobile/tasks?status=&q=. `status` is one audit status or a summary group (dikerjakan, review)."""
    items = [_task(it, n) for n, it in enumerate(_task_list()["items"])]
    counts, summary = _counts(items)
    st = str(status or "").strip().lower()
    if st:
        want = SUMMARY.get(st) if st in SUMMARY and st not in ("hold", "selesai") else (st,)
        items = [t for t in items if t["status"] in want]
    needle = str(q or "").strip().lower()
    if needle:
        items = [t for t in items if needle in t["title"].lower() or needle in t["area"].lower()
                 or needle.lstrip("#") == t["id"]]
    return {"items": items, "counts": dict(counts, **summary)}


def task_status(iid, status, c=None):
    """POST /api/mobile/tasks/<id>/status. Developer profile: the deskctl transitions (timer + schedule, like the
    web UI). Marketing / Design: manual mode (belum | berjalan | selesai), like the Tasks widget on the Mac."""
    c = c if c is not None else core.load_config()
    st = str(status or "").strip().lower()
    if not _task_list(c)["exists"]:
        raise ApiError(404, "not_found", "Belum ada daftar tugas di Mac.")
    cur = next((it for it in _task_list(c)["items"] if str(it.get("id")) == str(iid)), None)
    if cur is None:
        raise ApiError(404, "not_found", "Tugas #%s tidak ada." % iid)
    if core.profile_name(c) != "developer":
        if st not in core.MANUAL_STATUSES:
            raise ApiError(400, "bad_status", "Status harus salah satu dari: %s." % ", ".join(core.MANUAL_STATUSES))
        core.audit_manual_status(iid, st, core.profile_name(c))
    elif st == str(cur.get("status") or "belum"):
        pass
    elif st == "berjalan":
        (core.audit_resume if cur.get("status") == "hold" else core.audit_start)(iid, wait=False)
    elif st == "review":
        core.audit_review(iid, "", wait=False)
    elif st == "menunggu-pr":
        core.audit_waitpr(iid, "", wait=False)
    elif st == "hold":
        core.audit_hold(iid, "dari HP", wait=False)
    elif st == "selesai":
        core.audit_done(iid, "", wait=False)
    elif st == "belum":
        core.audit_manual_status(iid, "belum")
    else:
        raise ApiError(400, "bad_status", "Status %s tidak bisa diatur dari HP (pilih: belum, berjalan, "
                                          "menunggu-pr, review, hold, selesai)." % (st or "?"))
    return next(t for t in tasks()["items"] if t["id"] == str(iid))


# ---------------------------------------------------------------------------------------------------------
# Profile tools (catalog = ToolCatalog in Sources/ProfileTools.swift)

# id, label, bundle ids, .app name prefixes, web fallback, only listed when installed
TOOLS = {
    "design": [("figma", "Figma", ["com.figma.Desktop"], ["Figma"], "https://www.figma.com/files", False),
               ("figcraft", "FigCraft", ["ai.storyteller.figcraft"], ["FigCraft"], None, False),
               ("photoshop", "Photoshop", ["com.adobe.Photoshop"], ["Adobe Photoshop"], None, False),
               ("illustrator", "Illustrator", ["com.adobe.illustrator"], ["Adobe Illustrator"], None, True),
               ("sketch", "Sketch", ["com.bohemiancoding.sketch3"], ["Sketch"], None, True)],
    "developer": [("xcode", "Xcode", ["com.apple.dt.Xcode"], ["Xcode"], None, False),
                  ("android-studio", "Android Studio", ["com.google.android.studio"], ["Android Studio"], None, False),
                  ("vscode", "VS Code", ["com.microsoft.VSCode"], ["Visual Studio Code"], None, False),
                  ("terminal", "Terminal", ["com.apple.Terminal"], ["Terminal"], None, False),
                  ("github", "GitHub", ["com.github.GitHubClient"], ["GitHub Desktop"], "https://github.com/pulls", False)],
    "marketing": [("meta-ads", "Meta Ads", [], [], "https://adsmanager.facebook.com/", False),
                  ("analytics", "Analytics", [], [], "https://analytics.google.com/", False),
                  ("instagram", "Instagram", [], [], "https://www.instagram.com/", False),
                  ("tiktok", "TikTok", [], [], "https://www.tiktok.com/tiktokstudio", False),
                  ("canva", "Canva", ["com.canva.CanvaDesktop"], ["Canva"], "https://www.canva.com/", False)],
}
APP_DIRS = ["/Applications", "~/Applications", "/System/Applications", "/System/Applications/Utilities"]


def _app_path(prefixes):
    """Newest "<prefix>*.app" in the Applications folders (also one folder deeper, e.g. "Adobe Photoshop 2025/")."""
    if not prefixes or core.platform_name() != "darwin":
        return None
    low = [p.lower() for p in prefixes]

    def match(n):
        return n.endswith(".app") and any(n.lower().startswith(p) for p in low)
    for d in APP_DIRS:
        d = os.path.expanduser(d)
        try:
            names = sorted(os.listdir(d))
        except OSError:
            continue
        hit = [n for n in names if match(n)]
        if hit:
            return os.path.join(d, hit[-1])
        for sub in names:
            if not sub.endswith(".app") and any(sub.lower().startswith(p) for p in low):
                try:
                    inner = sorted(n for n in os.listdir(os.path.join(d, sub)) if match(n))
                except OSError:
                    continue
                if inner:
                    return os.path.join(d, sub, inner[-1])
    return None


def _tool_target(t):
    """(status, what to open): ("installed", app path) | ("web", url) | ("missing", None)."""
    app = _app_path(t[3])
    if app:
        return "installed", app
    return ("web", t[4]) if t[4] else ("missing", None)


def tools(c=None):
    c = c if c is not None else core.load_config()
    prof = core.profile_name(c)
    out = []
    for t in TOOLS[prof]:
        status, _ = _tool_target(t)
        if t[5] and status != "installed":
            continue
        out.append({"id": t[0], "label": t[1], "status": status})
    if prof == "design":
        out += [{"id": "figma-%s" % f.get("id"), "label": str(f.get("title") or f.get("url") or ""), "status": "web"}
                for f in _safe(core.figma_read)]
    return out


def _safe(fn):
    try:
        return fn()
    except core.DeskError:
        return []


def tool_open(tid, c=None):
    """POST /api/mobile/tools/<id>/open: open the app (or its web page, a Figma link, a saved link) on this Mac."""
    tid = str(tid)
    target = label = None
    for t in [x for ts in TOOLS.values() for x in ts]:
        if t[0] == tid:
            status, target = _tool_target(t)
            label = t[1]
            if status == "missing":
                raise ApiError(404, "not_installed", "%s belum terpasang di Mac." % label)
    if target is None:
        m = re.fullmatch(r"(figma|link)-([A-Za-z0-9_.-]{1,20})", tid)
        src = (_safe(core.figma_read) if m.group(1) == "figma" else _safe(core.links_read)) if m else []
        it = next((x for x in src if str(x.get("id")) == m.group(2)), None) if m else None
        if not it or not it.get("url"):
            raise ApiError(404, "not_found", "Alat %s tidak dikenal." % tid)
        target, label = os.path.expanduser(str(it["url"])), str(it.get("title") or it["url"])
    plat = core.platform_name()
    if plat == "darwin":
        cmd = backends.Cmd("/usr/bin/open", [target])
    elif plat == "linux":
        cmd = backends.Cmd("xdg-open", [target])
    else:
        cmd = backends.Cmd("cmd", ["/c", "start", "", target])
    if backends.dry_run():
        backends._log_dry(cmd)
    else:
        st, out, err = backends.run(cmd, 10)
        if st != 0:
            raise ApiError(502, "open_failed", backends.error_message(st, out, err, "open"))
    return {"ok": True, "id": tid, "label": label}


# ---------------------------------------------------------------------------------------------------------
# Profile, timer, home


def set_profile(name):
    v = core.norm_profile(name)
    if not v:
        raise ApiError(400, "bad_profile", "Profil tidak dikenal (pilih: %s)." % ", ".join(core.PROFILES))
    with core.locked():
        c = core.load_config()
        c["profile"] = dict(c.get("profile") if isinstance(c.get("profile"), dict) else {}, name=v)
        core.save_config(c)
    return {"profile": v}


def _timer_view(st):
    return {"state": st["state"], "running": st["state"] == "running", "remainingSec": int(round(st["remainingSec"])),
            "totalSec": int(round(st["totalSec"])), "label": st.get("label") or ""}


def timer(action, minutes=None, label=""):
    """POST /api/mobile/timer {action: start|pause|resume|stop, minutes?, label?} (the shared timer of the Mac)."""
    if minutes not in (None, ""):
        if isinstance(minutes, bool) or not isinstance(minutes, (int, float)) or not 0 < minutes <= 600:
            raise ApiError(400, "bad_request", "minutes harus 1-600.")
    else:
        minutes = ""
    cur = core.timer_state()
    if action == "start":
        st = core.timer_command("start", minutes, str(label or ""))
    elif action == "pause":
        st = core.timer_command("pause")
    elif action == "resume":
        st = core.timer_command("start", "", cur.get("label") or "")
    elif action == "stop":
        st = core.timer_command("reset")
    else:
        raise ApiError(400, "bad_request", "action harus start, pause, resume atau stop.")
    return _timer_view(st)


def home(c=None):
    c = c if c is not None else core.load_config()
    prof = core.profile_name(c)
    avail = core.profile_available(prof)
    running = [{"kind": "agent", "name": a["name"], "detail": a["detail"], "status": a["status"],
                "minutes": a["minutes"], "pane": a["pane"]} for a in agents_list(c) if a["status"] != "idle"]
    st = core.timer_state()
    if st["state"] in ("running", "paused"):
        running.append({"kind": "timer", "label": "Timer fokus", "detail": st.get("label") or "",
                        "remainingSec": int(round(st["remainingSec"])), "running": st["state"] == "running"})
    now = datetime.datetime.now().astimezone()
    for e in core.schedule_events():
        end = core.parse_iso(e.get("end")) or core.parse_iso(e.get("start"))
        if end and end > now:
            running.append({"kind": "schedule", "title": str(e.get("title") or ""), "start": e.get("start")})
    _, summary = _counts([_task(it, n) for n, it in enumerate(_task_list(c)["items"])])
    palette = []
    if "palette" in avail:
        for p in _safe(core.palette_read):
            palette += [x for x in (p.get("colors") or []) if isinstance(x, str) and x not in palette]
    kpi = [{"id": str(k.get("id")), "label": str(k.get("label") or ""), "current": k.get("current"),
            "target": k.get("target"), "unit": str(k.get("unit") or "")} for k in _safe(core.kpi_read)] if "kpi" in avail else []
    channels = [{"id": str(i.get("id")), "date": i.get("date"), "title": str(i.get("title") or ""),
                 "channel": str(i.get("channel") or ""), "status": str(i.get("status") or "")}
                for i in _safe(core.content_upcoming)] if prof == "marketing" else []
    links = [{"id": "link-%s" % l.get("id"), "label": str(l.get("title") or l.get("url") or ""),
              "url": str(l.get("url") or "")} for l in _safe(core.links_read)] if "links" in avail else []
    ideas = []   # Rencana Ide: open ideas (not selesai / dibuang), nearest target first, at most 20
    if core.default_on_enabled(c, "ideas"):
        for t, its in core.ideas_grouped(_safe(core.ideas_read) or []):
            ideas += [{"id": str(i.get("id")), "title": str(i.get("title") or ""), "target": t,
                       "targetLabel": core.idea_target_label(t), "priority": str(i.get("priority") or "Sedang"),
                       "status": i["status"], "taskId": str(i.get("taskId") or "")}
                      for i in its if i["status"] not in ("selesai", "dibuang")]
        ideas = ideas[:20]
    return {"mac": {"name": mac_name(), "connected": True}, "connection": connection(), "profile": prof,
            "pmTarget": pm_target(c),
            "actions": actions(c), "running": running, "tasksSummary": summary, "tools": tools(c),
            "palette": palette, "kpi": kpi, "channels": channels, "links": links, "ideas": ideas}


# ---------------------------------------------------------------------------------------------------------
# Events for GET /api/mobile/events (translated from the web UI's hub events)

PM_TOPICS = {"messages", "history", "mobilepm", "sessions"}
HOME_TOPICS = {"audit", "config", "timer", "schedule", "agents", "dialog", "sessions", "tools"}


def translate(event, data):
    """Hub event → [(mobile event, data)]: `home` (fetch home again), `pm` (messages changed), `action`."""
    out = []
    if event == "change":
        topics = set(data.get("topics") or [])
        if topics & PM_TOPICS:
            out.append(("pm", {}))
        if topics & HOME_TOPICS:
            out.append(("home", {"topics": sorted(topics & HOME_TOPICS)}))
    elif event == "pmdialog" and data.get("open"):
        a = {"id": "dlg-%s" % data.get("id"), "kind": "pmQuestion",
             "title": str(data.get("message") or "PM menunggu jawaban")[:200]}
        if data.get("pane"):
            a["pane"] = data["pane"]
        out.append(("action", a))
    elif event == "pmdialog":
        out.append(("home", {"topics": ["dialog"]}))
    return out


def new_permission_actions(known):
    """Agent permission prompts that are not in `known` yet (a set of alert ids, updated here) → `action` events."""
    alerts = _perm_alerts()
    fresh = [a for a in alerts if a["id"] not in known]
    known.clear()
    known.update(a["id"] for a in alerts)
    return [("action", {"id": "perm-" + a["id"], "kind": "agentPermission", "agent": a.get("agent") or a["pane"],
                        "title": _perm_action(a)["title"]}) for a in fresh]
