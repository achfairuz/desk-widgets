"""Voice for DeskWidgets Mobile: Agora RTC token + Real-Time Speech-to-Text session, with a usage log.

The phone joins an Agora RTC channel and publishes its microphone; Agora's Real-Time STT agent joins the same channel
and sends the transcript back to the phone as RTC data-stream messages. The Mac is never reachable from the internet:
it only makes outgoing HTTPS calls to api.agora.io and hands the phone a short-lived RTC token.

    config.json            agora.appId, agora.enabled (default true), agora.freeMinutes (300),
                           agora.switchAtRemaining (30), agora.language ("id-ID"), agora.sttProtocol ("protobuf"|"json")
    agora-secrets.json     {"appCertificate", "customerId", "customerSecret"}   (mode 600, never sent to the phone)
    voice-usage.json       {"version": 2, "stt": {"seconds", "sessions"}, "rtc": {"2026-12": {"seconds", "sessions"}},
                            "open": {id: {...}}, "lastError": {...}}

The free 300 minutes of Real-Time STT are given once per company, so `stt` is a running total that is never reset;
the free RTC audio minutes are per month, so `rtc` is kept per month (one minute per participant).

Mode "device" (speech recognition of the phone itself) is used when Agora is not configured, when the remaining
quota is below switchAtRemaining, or for ERROR_COOLDOWN seconds after Agora refused a token / REST call.

Stdlib only. The token is Agora AccessToken2 ("007…"), same bytes as AgoraIO/Tools DynamicKey (RtcTokenBuilder2).
"""

import base64
import datetime
import hashlib
import hmac
import json
import os
import secrets
import struct
import time
import urllib.error
import urllib.request
import zlib

from . import backends, core

DEFAULT_FREE_MINUTES = 300     # Real-Time STT: 300 minutes free ONCE per company (not per month)
RTC_FREE_MINUTES = 10000       # RTC: free participant minutes per month (shown only, never blocks)
DEFAULT_SWITCH_AT = 30
DEFAULT_LANGUAGE = "id-ID"
TOKEN_TTL = 600            # seconds: one voice session is short (push to talk)
SESSION_MAX_SEC = 600      # a session that is never ended is closed and counted with at most this much
ERROR_COOLDOWN = 600       # seconds in device mode after an Agora error
STT_IDLE_SEC = 30          # Agora stops the STT agent when nobody talks in the channel for this long
API_BASE = "https://api.agora.io/api/speech-to-text/v1/projects"

# ---------------------------------------------------------------------------------------------------------
# AccessToken2

PRIV_JOIN, PRIV_AUDIO, PRIV_VIDEO, PRIV_DATA = 1, 2, 3, 4
SERVICE_RTC = 1


def _u16(x):
    return struct.pack("<H", int(x))


def _u32(x):
    return struct.pack("<I", int(x))


def _str(b):
    b = b.encode("utf-8") if isinstance(b, str) else b
    return _u16(len(b)) + b


def _is_hex32(s):
    if not isinstance(s, str) or len(s) != 32:
        return False
    try:
        bytes.fromhex(s)
    except ValueError:
        return False
    return True


def build_rtc_token(app_id, app_certificate, channel, uid, expire=TOKEN_TTL, privileges=None, issue_ts=None,
                    salt=None):
    """AccessToken2 for one RTC channel + uid. `privileges` = {privilege id: seconds}; default: join + publish
    audio + publish data stream for `expire` seconds. Raises DeskError when the app id / certificate are not
    32 hex characters (Agora's own builder returns "" then)."""
    if not _is_hex32(app_id) or not _is_hex32(app_certificate):
        raise core.DeskError("agora.appId / appCertificate harus 32 karakter heksadesimal")
    issue_ts = int(time.time()) if issue_ts is None else int(issue_ts)
    salt = secrets.randbelow(99999999) + 1 if salt is None else int(salt)
    if privileges is None:
        privileges = {PRIV_JOIN: expire, PRIV_AUDIO: expire, PRIV_DATA: expire}
    signing = hmac.new(_u32(issue_ts), app_certificate.encode("utf-8"), hashlib.sha256).digest()
    signing = hmac.new(_u32(salt), signing, hashlib.sha256).digest()
    service = _u16(SERVICE_RTC) + _u16(len(privileges)) + b"".join(
        _u16(k) + _u32(v) for k, v in sorted(privileges.items()))
    service += _str(channel) + _str("" if not uid else str(uid))
    info = _str(app_id) + _u32(issue_ts) + _u32(expire) + _u32(salt) + _u16(1) + service
    signature = hmac.new(signing, info, hashlib.sha256).digest()
    return "007" + base64.b64encode(zlib.compress(_str(signature) + info)).decode("ascii")


def parse_token(token):
    """Decode an RTC AccessToken2 (for tests / `deskctl`): app id, times, channel, uid, privileges, signature."""
    if not isinstance(token, str) or not token.startswith("007"):
        raise core.DeskError("bukan token 007")
    try:
        buf = zlib.decompress(base64.b64decode(token[3:]))

        def take_str(b):
            n = struct.unpack("<H", b[:2])[0]
            return b[2:2 + n], b[2 + n:]
        sig, info = take_str(buf)
        app_id, b = take_str(info)
        issue_ts, expire, salt, count = struct.unpack("<IIIH", b[:14])
        b = b[14:]
        out = {"appId": app_id.decode(), "issueTs": issue_ts, "expire": expire, "salt": salt, "signature": sig,
               "info": info, "services": count}
        if count:
            typ, n = struct.unpack("<HH", b[:4])
            b = b[4:]
            privs = {}
            for _ in range(n):
                k, v = struct.unpack("<HI", b[:6])
                privs[k] = v
                b = b[6:]
            out.update({"service": typ, "privileges": privs})
            if typ == SERVICE_RTC:
                ch, b = take_str(b)
                uid, b = take_str(b)
                out.update({"channel": ch.decode(), "uid": uid.decode()})
        return out
    except (ValueError, struct.error, zlib.error) as e:
        raise core.DeskError("token tidak bisa dibaca: %s" % e)


def verify_token(token, app_certificate):
    p = parse_token(token)
    signing = hmac.new(_u32(p["issueTs"]), app_certificate.encode("utf-8"), hashlib.sha256).digest()
    signing = hmac.new(_u32(p["salt"]), signing, hashlib.sha256).digest()
    return hmac.compare_digest(hmac.new(signing, p["info"], hashlib.sha256).digest(), p["signature"])


# ---------------------------------------------------------------------------------------------------------
# Settings + secrets


def secrets_path():
    return core.path("agora-secrets.json")


def usage_path():
    return core.path("voice-usage.json")


def _pos_number(v, default):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0 else default


def settings(c=None):
    if c is None:
        try:
            c = core.load_config()
        except core.DeskError:
            c = {}
    a = c.get("agora") if isinstance(c.get("agora"), dict) else {}
    proto = str(a.get("sttProtocol") or "protobuf").lower()
    return {"appId": str(a.get("appId") or "").strip(), "enabled": a.get("enabled", True) is not False,
            "freeMinutes": _pos_number(a.get("freeMinutes"), DEFAULT_FREE_MINUTES),
            "switchAtRemaining": _pos_number(a.get("switchAtRemaining"), DEFAULT_SWITCH_AT),
            "language": str(a.get("language") or DEFAULT_LANGUAGE),
            "sttProtocol": proto if proto in ("protobuf", "json") else "protobuf"}


def load_secrets():
    """(secrets dict, problem). The file must be readable by its owner only (chmod 600)."""
    p = secrets_path()
    try:
        st = os.stat(p)
    except OSError:
        return {}, "agora-secrets.json belum ada"
    if os.name == "posix" and st.st_mode & 0o077:
        return {}, "agora-secrets.json harus berizin 600 (chmod 600 '%s')" % p
    d = core.load_or(p, None)
    if not isinstance(d, dict):
        return {}, "agora-secrets.json tidak valid"
    return {k: str(d.get(k) or "").strip() for k in ("appCertificate", "customerId", "customerSecret")}, None


def configured(c=None):
    """(ok, settings, secrets, problem): app id + certificate + REST credentials all present."""
    s = settings(c)
    if not s["enabled"]:
        return False, s, {}, "agora.enabled = false"
    sec, problem = load_secrets()
    if problem:
        return False, s, sec, problem
    if not _is_hex32(s["appId"]):
        return False, s, sec, "agora.appId belum diatur (deskctl config set agora.appId <32 hex>)"
    if not _is_hex32(sec["appCertificate"]):
        return False, s, sec, "appCertificate belum diisi di agora-secrets.json"
    if not sec["customerId"] or not sec["customerSecret"]:
        return False, s, sec, "customerId / customerSecret belum diisi di agora-secrets.json"
    return True, s, sec, None


# ---------------------------------------------------------------------------------------------------------
# Usage (voice-usage.json)


def _month(dt=None):
    return (dt or datetime.datetime.now()).strftime("%Y-%m")


def _counter(v):
    v = v if isinstance(v, dict) else {}
    return {"seconds": float(v.get("seconds") or 0), "sessions": int(v.get("sessions") or 0)}


def _usage_load():
    """voice-usage.json, migrated from the monthly format: every old month is added to the STT total (and is that
    month's RTC time). Also catches what an older server still running writes after the migration."""
    d = core.load_or(usage_path(), {})
    if not isinstance(d, dict):
        d = {}
    d["version"] = 2
    d["stt"] = _counter(d.get("stt"))
    if not isinstance(d.get("rtc"), dict):
        d["rtc"] = {}
    if not isinstance(d.get("open"), dict):
        d["open"] = {}
    old = d.pop("months", None)
    if isinstance(old, dict):
        for month, v in old.items():
            c = _counter(v)
            _add(d["stt"], c["seconds"], c["sessions"])
            _add(d["rtc"].setdefault(month, _counter(None)), c["seconds"], c["sessions"])
    return d


def _add(counter, seconds, sessions=1):
    counter["seconds"] = round(float(counter.get("seconds") or 0) + max(0.0, float(seconds)), 1)
    counter["sessions"] = int(counter.get("sessions") or 0) + sessions


def _count(d, entry, seconds):
    """Add one finished session: STT total, plus RTC minutes of every participant (`rtcUsers`)."""
    _add(d["stt"], seconds)
    month = entry.get("month") or _month()
    users = entry.get("rtcUsers") or 1
    _add(d["rtc"].setdefault(month, _counter(None)), seconds * users)


def _sweep(d, now=None):
    """Close sessions that were never ended: counted with their longest possible length. True if changed."""
    now = now or time.time()

    def limit(s):
        return float(s.get("maxSec") or SESSION_MAX_SEC)
    stale = [k for k, s in d["open"].items()
             if not isinstance(s, dict) or now - float(s.get("startedTs") or 0) > limit(s) + float(s.get("graceSec") or 0)]
    for k in stale:
        s = d["open"].pop(k)
        if isinstance(s, dict):
            _count(d, s, limit(s))
    return bool(stale)


def open_session(sid, agent, channel, device, **extra):
    """Remember a running STT agent until `close_session` (or the sweep) counts it."""
    now = time.time()
    with core.locked():
        u = _usage_load()
        _sweep(u, now)
        u["open"][sid] = dict({"startedTs": now, "at": core.now_iso(), "month": _month(), "agent": agent,
                               "channel": channel, "device": device}, **extra)
        core.write_atomic(usage_path(), u)


def close_session(sid, seconds_of):
    """Remove an open session and count `seconds_of(entry)` seconds. Returns (entry, seconds) or (None, 0)."""
    with core.locked():
        u = _usage_load()
        s = u["open"].pop(sid, None)
        if not isinstance(s, dict):
            return None, 0.0
        used = max(0.0, float(seconds_of(s)))
        _count(u, s, used)
        core.write_atomic(usage_path(), u)
    return s, used


def usage(c=None, now=None):
    s = settings(c)
    with core.locked():
        raw = core.load_or(usage_path(), None)
        d = _usage_load()
        if _sweep(d) or (isinstance(raw, dict) and "months" in raw):
            core.write_atomic(usage_path(), d)
    month = _month(now)
    rtc = _counter(d["rtc"].get(month))
    return {"usedMinutes": round(d["stt"]["seconds"] / 60.0, 1), "freeMinutes": s["freeMinutes"],
            "switchAtRemaining": s["switchAtRemaining"], "scope": "total", "resetAt": None,
            "rtc": {"month": month, "usedMinutes": round(rtc["seconds"] / 60.0, 1), "freeMinutes": RTC_FREE_MINUTES}}


def _last_error(d=None):
    d = d if d is not None else _usage_load()
    e = d.get("lastError")
    if isinstance(e, dict) and time.time() - float(e.get("ts") or 0) < ERROR_COOLDOWN:
        return e
    return None


def _set_error(message):
    with core.locked():
        d = _usage_load()
        d["lastError"] = {"ts": time.time(), "at": core.now_iso(), "message": str(message)[:300]}
        core.write_atomic(usage_path(), d)


def clear_error():
    with core.locked():
        d = _usage_load()
        if d.pop("lastError", None) is not None:
            core.write_atomic(usage_path(), d)


def decide(c=None):
    """{"mode": "agora"|"device", "agoraAvailable", "reason"?, "detail"?, "usage"} (GET /api/mobile/voice/config)."""
    ok, s, _, problem = configured(c)
    u = usage(c)
    out = {"mode": "device", "agoraAvailable": False, "usage": u}
    if not ok:
        out.update({"reason": "notConfigured", "detail": problem})
    elif u["freeMinutes"] - u["usedMinutes"] < u["switchAtRemaining"]:
        out.update({"reason": "quota", "detail": "sisa kuota %.1f menit < %s" % (
            u["freeMinutes"] - u["usedMinutes"], u["switchAtRemaining"])})
    elif _last_error():
        out.update({"reason": "error", "detail": _last_error().get("message")})
    else:
        out.update({"mode": "agora", "agoraAvailable": True})
    return out


# ---------------------------------------------------------------------------------------------------------
# Real-Time STT REST (outgoing HTTPS only)


def _http(method, url, body, auth, timeout=8):
    """(status, parsed JSON or text). Replaced in tests."""
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Basic " + base64.b64encode(auth.encode("utf-8")).decode("ascii"))
    req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw, status = r.read(), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read(), e.code
    except (urllib.error.URLError, OSError, ValueError) as e:
        return 0, str(getattr(e, "reason", e))
    try:
        return status, json.loads(raw.decode("utf-8")) if raw else {}
    except ValueError:
        return status, raw.decode("utf-8", "replace")[:300]


HTTP = _http


def _rest(method, url, body, sec):
    if HTTP is _http and backends.dry_run():
        return 200, {"agent_id": "dry-run", "status": "RUNNING"}
    return HTTP(method, url, body, "%s:%s" % (sec["customerId"], sec["customerSecret"]))


def new_uids():
    """(phone uid, STT bot uid): the bot is 100..999, never equal to the phone's uid (>= 1000)."""
    return secrets.randbelow(2000000000) + 1000, secrets.randbelow(900) + 100


def start_stt(s, sec, channel, uid, bot, idle=STT_IDLE_SEC, ttl=TOKEN_TTL):
    """Start Agora's STT agent in `channel`, listening to `uid` only. Returns the agent id; raises DeskError (and
    remembers the error, so the phone uses its own speech recognition for a while)."""
    try:
        bot_token = build_rtc_token(s["appId"], sec["appCertificate"], channel, bot, ttl)
    except core.DeskError as e:
        _set_error(e.message)
        raise
    body = {"languages": [s["language"]], "name": channel, "maxIdleTime": idle,
            "rtcConfig": {"channelName": channel, "pubBotUid": str(bot), "pubBotToken": bot_token,
                          "subscribeAudioUids": [str(uid)], "enableJsonProtocol": s["sttProtocol"] == "json"}}
    status, resp = _rest("POST", "%s/%s/join" % (API_BASE, s["appId"]), body, sec)
    agent = resp.get("agent_id") if isinstance(resp, dict) else None
    if status != 200 or not agent:
        msg = "Agora STT menolak (HTTP %s): %s" % (status, json.dumps(resp, ensure_ascii=False)[:200])
        _set_error(msg)
        raise core.DeskError(msg)
    return agent


def stop_stt(agent, c=None):
    """True/False = the agent left or not; None = nothing to call. Not stopped: Agora ends the agent itself once
    the channel is idle."""
    ok, s, sec, _ = configured(c)
    if not ok or not agent:
        return None
    status, _ = _rest("POST", "%s/%s/agents/%s/leave" % (API_BASE, s["appId"], agent), None, sec)
    return status == 200


def expires_at(ts):
    return core.utc_iso(datetime.datetime.fromtimestamp(ts, datetime.timezone.utc))


def start_session(device_id="", c=None):
    """POST /api/mobile/voice/session. Agora: token for the phone + a running STT agent; else {"mode": "device"}."""
    d = decide(c)
    if d["mode"] != "agora":
        return {"mode": "device", "reason": d.get("reason") or "notConfigured", "detail": d.get("detail")}
    _, s, sec, _ = configured(c)
    sid = secrets.token_hex(8)
    channel = "dw-" + sid
    uid, bot = new_uids()
    try:
        token = build_rtc_token(s["appId"], sec["appCertificate"], channel, uid)
        agent = start_stt(s, sec, channel, uid, bot)
    except core.DeskError as e:
        _set_error(e.message)
        return {"mode": "device", "reason": "error", "detail": e.message}
    now = time.time()
    open_session(sid, agent, channel, device_id)
    return {"mode": "agora", "sessionId": sid, "appId": s["appId"], "channel": channel, "token": token, "uid": uid,
            "expiresAt": expires_at(now + TOKEN_TTL),
            "stt": {"botUid": bot, "language": s["language"], "protocol": s["sttProtocol"], "agentId": agent}}


def end_session(sid, seconds=None, c=None):
    """POST /api/mobile/voice/session/<id>/end: stop the STT agent and add the session to the usage.
    `seconds` from the phone is trusted only up to the session's real age."""
    now = time.time()

    def used(s):
        age = max(0.0, now - float(s.get("startedTs") or now))
        given = isinstance(seconds, (int, float)) and not isinstance(seconds, bool)
        return min(max(0.0, min(float(seconds), age + 2)) if given else age, SESSION_MAX_SEC)
    with core.locked():
        entry = _usage_load()["open"].get(sid)
    call = isinstance(entry, dict) and entry.get("kind") == "call"     # ended with /voice/call/<id>/end
    s, sec_used = (None, 0.0) if call else close_session(sid, used)
    if s is None:
        raise core.DeskError("sesi suara tidak dikenal atau sudah ditutup")
    stopped = stop_stt(s.get("agent"), c)
    return {"ok": True, "seconds": round(sec_used, 1), "sttStopped": stopped, "usage": usage(c)}
