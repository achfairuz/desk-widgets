"""Ngobrol: a two-way voice call between the phone and the PM (contract: docs/mobile-api.md "Ngobrol").

The phone and the Mac join the same Agora RTC channel. The phone publishes its microphone, which Agora Real-Time STT
turns into text; the app sends final sentences to /pm/send. The PM answers with `deskctl reply`; this module turns
that answer into something that can be said aloud and queues it for the "PM voice" bot in the macOS app
(Sources/VoiceBot.swift), which speaks it with `say` and publishes the audio to the channel.

    voice-call.json   written here, read by the app: the one call (channel, bot token, queue of things to say)
    voice-bot.json    written by the app: whether it can speak, whether the bot joined, what it is saying

The Mac only makes outgoing connections. A call ends on request, at its time limit, or when the phone has not sent a
heartbeat for HEARTBEAT_TIMEOUT seconds; the app checks the same limits itself in case this server is gone.
"""

import os
import re
import secrets
import threading
import time
import unicodedata

from . import core, voice_agora

BOT_UID = 90                  # the "PM voice" bot; the STT bot is 100..999, the phone >= 1000
HEARTBEAT_SEC = 15            # how often the phone should send one
HEARTBEAT_TIMEOUT = 60
DEFAULT_MAX_MINUTES = 15
DEFAULT_VOICE = "Damayanti"
STT_IDLE_SEC = 120            # the phone may mute its microphone while the PM talks
MIN_CALL_SEC = 60
FILLER_AFTER = 3.0
FILLER_TEXT = "Sebentar, saya kerjakan."
TAG = "[HP · suara]"          # in front of what the PM receives; skills/deskwidgets/SKILL.md reacts to it
MAX_SPOKEN = 600
ON_SCREEN = "Detail ada di layar."
QUEUE_LIMIT = 10
TURN_LIMIT = 20

_lock = threading.RLock()     # start / end / tick of this server process (core.locked() guards the files)


def call_path():
    return core.path("voice-call.json")


def bot_path():
    return core.path("voice-bot.json")


def settings(c=None):
    if c is None:
        try:
            c = core.load_config()
        except core.DeskError:
            c = {}
    v = c.get("voice") if isinstance(c.get("voice"), dict) else {}
    tts = v.get("tts") if isinstance(v.get("tts"), dict) else {}
    call = v.get("call") if isinstance(v.get("call"), dict) else {}

    def number(x, default):
        return x if isinstance(x, (int, float)) and not isinstance(x, bool) else default
    rate = number(tts.get("rate"), 0)
    return {"voice": str(tts.get("voice") or DEFAULT_VOICE),
            "rate": int(min(400, max(80, rate))) if rate > 0 else 0,      # words per minute, 0 = the voice's own
            "maxMinutes": min(60, max(1, number(call.get("maxMinutes"), DEFAULT_MAX_MINUTES))),
            "filler": call.get("filler", True) is not False}


# ---------------------------------------------------------------------------------------------------------
# Text that can be said aloud


def spoken_text(text, limit=MAX_SPOKEN):
    """A PM message without what cannot be read aloud (code, tables, URLs, markdown, emoji), at most about `limit`
    characters. Says "Detail ada di layar." when something was left out."""
    t = str(text or "").replace("\r", "")
    left_out = False
    t, n = re.subn(r"(?ms)^[ \t]*(```|~~~).*?(?:^[ \t]*\1[ \t]*$|\Z)", "\n", t)
    left_out |= n > 0
    t = re.sub(r"!\[[^\]]*\]\([^)]*\)", " ", t)
    t = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", t)
    t, n = re.subn(r"<?\b(?:https?|ftp|file|deskwidgets)://[^\s>)\]]+>?", " ", t)
    left_out |= n > 0
    lines = []
    for line in t.split("\n"):
        s = line.strip()
        if s.startswith("|") or (s.count("|") >= 2 and re.search(r"-{3}", s)):
            left_out = True
            continue
        if s.startswith("[gambar]"):
            left_out = True
            continue
        s = re.sub(r"^(?:>\s*)+", "", s)
        s = re.sub(r"^#{1,6}\s+", "", s)
        if re.fullmatch(r"[-*_=\s]{3,}", s):
            continue
        s = re.sub(r"^(?:[-*+•]\s+)(?:\[[ xX]\]\s*)?", "", s)
        if s:
            lines.append(s)
    t = ""
    for s in lines:
        if t:
            t += " " if t[-1] in ".!?:;," else ". "
        t += s
    t = t.replace("`", "").replace("**", "").replace("__", "").replace("~~", "")
    t = re.sub(r"(?<!\w)[*_]+|[*_]+(?!\w)", "", t)
    t = t.replace("[[", " ").replace("]]", " ")           # `say` reads [[…]] as commands
    t = re.sub(r"(?<=\w)#(?=\d)", " nomor ", t)          # "app#12"
    t = re.sub(r"#(?=\d)", "nomor ", t)
    t = re.sub(r"\s*(?:→|->|=>)\s*", " ke ", t)
    t = re.sub(r"\s*[·•—–]\s*", ", ", t)
    t = "".join(ch for ch in t if unicodedata.category(ch) not in ("So", "Sk", "Cs", "Co", "Cn", "Cc", "Cf")
                and ch not in "️⃣")
    t = re.sub(r"\(\s*\)", "", t)
    t = re.sub(r"\s+", " ", t)
    t = re.sub(r"\s+([.,!?;:])", r"\1", t).strip(" ,;:")
    if len(t) > limit:
        cut = t[:limit]
        ends = [m.end() for m in re.finditer(r"[.!?](?=\s)", cut)]
        if ends and ends[-1] >= limit // 2:
            cut = cut[:ends[-1]]
        else:
            cut = cut.rsplit(" ", 1)[0].rstrip(" ,;:") + "."
        t, left_out = cut, True
    if not re.search(r"\w", t):
        return "Jawabannya ada di layar."
    if left_out:
        t = t + ("" if t[-1] in ".!?" else ".") + " " + ON_SCREEN
    return t


# ---------------------------------------------------------------------------------------------------------
# State


def _load():
    d = core.load_or(call_path(), None)
    return d if isinstance(d, dict) and d.get("id") else None


def _save(d):
    core.write_atomic(call_path(), d)


def active():
    d = _load()
    return d if d and d.get("state") == "active" else None


def active_for(device_id):
    d = active()
    return d if d and device_id and d.get("device") == device_id else None


def _alive(pid):
    if not isinstance(pid, int) or pid <= 0:
        return False
    if os.name == "posix":
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        except OSError:
            pass
    return True


def bot_info():
    """What the macOS app last wrote, or None when it is not running."""
    d = core.load_or(bot_path(), None)
    return d if isinstance(d, dict) and _alive(d.get("pid")) else None


def availability(c=None, decision=None):
    """Can a call be started now: {"available", "reason"?, "detail"?, "maxMinutes"}."""
    s = settings(c)
    out = {"available": False, "maxMinutes": s["maxMinutes"]}
    d = decision or voice_agora.decide(c)
    if d["mode"] != "agora":
        out.update(reason=d.get("reason") or "notConfigured", detail=d.get("detail"))
        return out
    bot = bot_info()
    if bot is None:
        out.update(reason="appNotRunning", detail="app DeskWidgets (macOS) tidak jalan atau masih versi lama")
    elif not bot.get("sdk"):
        out.update(reason="noSDK", detail="app dibangun tanpa SDK Agora RTC (./fetch-agora-sdk.sh lalu ./build.sh)")
    elif _seconds_left(d["usage"]) < MIN_CALL_SEC:
        out.update(reason="quota", detail="sisa kuota kurang dari 1 menit")
    else:
        out["available"] = True
    return out


def _seconds_left(usage):
    return int((usage["freeMinutes"] - usage["usedMinutes"]) * 60)


def start(device_id, c=None):
    """POST /api/mobile/voice/call."""
    with _lock:
        d = voice_agora.decide(c)
        a = availability(c, d)
        if not a["available"]:
            return {"mode": "device", "reason": a.get("reason"), "detail": a.get("detail")}
        old = active()
        if old:
            end(old["id"], "replaced", c=c)
        _, s, sec, _ = voice_agora.configured(c)
        cfg = settings(c)
        cid = secrets.token_hex(8)
        channel = "dwc-" + cid
        uid, stt_bot = voice_agora.new_uids()
        max_sec = int(min(cfg["maxMinutes"] * 60, _seconds_left(d["usage"])))
        ttl = max_sec + 120
        try:
            token = voice_agora.build_rtc_token(s["appId"], sec["appCertificate"], channel, uid, ttl)
            bot_token = voice_agora.build_rtc_token(s["appId"], sec["appCertificate"], channel, BOT_UID, ttl)
            agent = voice_agora.start_stt(s, sec, channel, uid, stt_bot, STT_IDLE_SEC, ttl)
        except core.DeskError as e:
            return {"mode": "device", "reason": "error", "detail": e.message}
        now = time.time()
        voice_agora.open_session(cid, agent, channel, device_id, kind="call", maxSec=max_sec, graceSec=120,
                                 rtcUsers=2)
        with core.locked():
            _save({"id": cid, "state": "active", "device": device_id, "appId": s["appId"], "channel": channel,
                   "phoneUid": uid, "botUid": BOT_UID, "botToken": bot_token, "agent": agent, "startedTs": now,
                   "heartbeatTs": now, "heartbeatTimeout": HEARTBEAT_TIMEOUT, "expiresTs": now + max_sec,
                   "serverPid": os.getpid(), "tts": {"voice": cfg["voice"], "rate": cfg["rate"]},
                   "filler": cfg["filler"], "turns": [], "seen": [], "queue": [], "waiting": None,
                   "interruptSeq": 0})
        return {"mode": "agora", "callId": cid, "appId": s["appId"], "channel": channel, "token": token, "uid": uid,
                "expiresAt": voice_agora.expires_at(now + max_sec), "maxSeconds": max_sec,
                "heartbeatSec": HEARTBEAT_SEC, "heartbeatTimeoutSec": HEARTBEAT_TIMEOUT,
                "stt": {"botUid": stt_bot, "language": s["language"], "protocol": s["sttProtocol"], "agentId": agent},
                "voiceBot": {"uid": BOT_UID}}


def end(call_id, reason="ended", device_id=None, c=None):
    """Close the call: the bot leaves (the app sees the state), STT stops, minutes are counted. Safe to repeat."""
    with _lock:
        now = time.time()
        with core.locked():
            d = _load()
            if not d or d["id"] != call_id or (device_id and d.get("device") != device_id):
                raise core.DeskError("panggilan tidak dikenal")
            if d.get("state") != "active":
                return {"ok": True, "callId": call_id, "state": "ended", "reason": d.get("reason"),
                        "seconds": d.get("seconds") or 0}
            # A phone that vanished stops being counted when it was given up on.
            stop = min(now, float(d.get("expiresTs") or now),
                       float(d.get("heartbeatTs") or now) + HEARTBEAT_TIMEOUT)
            seconds = round(max(0.0, stop - float(d.get("startedTs") or now)), 1)
        voice_agora.close_session(call_id, lambda entry: seconds)
        with core.locked():
            _save({"id": call_id, "state": "ended", "reason": reason, "device": d.get("device"), "seconds": seconds,
                   "endedTs": now})
        voice_agora.stop_stt(d.get("agent"), c)
        return {"ok": True, "callId": call_id, "state": "ended", "reason": reason, "seconds": seconds}


def status(d):
    """The view of one call for the phone (heartbeat and GET)."""
    out = {"ok": True, "callId": d["id"], "state": d.get("state") or "ended"}
    if out["state"] != "active":
        out.update(reason=d.get("reason"), seconds=d.get("seconds") or 0)
        return out
    bot = bot_info()
    mine = bot if bot and bot.get("callId") == d["id"] else None
    state = "gone" if bot is None else (mine.get("state") if mine else "joining")
    out.update(remainingSec=max(0, int(float(d.get("expiresTs") or 0) - time.time())),
               bot={"state": state, "detail": (mine or {}).get("detail") or ""},
               speaking=(mine or {}).get("speaking") or None, waiting=bool(d.get("waiting")))
    return out


def _mine(call_id, device_id):
    d = _load()
    if not d or d["id"] != call_id or d.get("device") != device_id:
        raise core.DeskError("panggilan tidak dikenal")
    return d


def get(call_id, device_id):
    return status(_mine(call_id, device_id))


def heartbeat(call_id, device_id):
    with core.locked():
        d = _mine(call_id, device_id)
        # A heartbeat that comes too late does not revive the call: the next tick ends it.
        if d.get("state") == "active" and time.time() - float(d.get("heartbeatTs") or 0) <= HEARTBEAT_TIMEOUT:
            d["heartbeatTs"] = time.time()
            _save(d)
    return status(d)


def interrupt(call_id, device_id):
    """The user cut in: forget what is queued and stop what is being said."""
    with core.locked():
        d = _mine(call_id, device_id)
        if d.get("state") == "active":
            d.update(queue=[], waiting=None, interruptSeq=int(d.get("interruptSeq") or 0) + 1,
                     heartbeatTs=time.time())
            _save(d)
    return status(d)


# ---------------------------------------------------------------------------------------------------------
# Turns: what the user said → what the PM answered → what is said aloud


def message_ids():
    return [m["id"] for m in core.messages_read()]


def add_turn(call_id, pane, item, seen):
    """The phone sent something in this call. `seen` = PM messages that existed before it was sent."""
    process()          # answers to the previous turn that were not looked at yet
    with core.locked():
        d = _load()
        if not d or d["id"] != call_id or d.get("state") != "active":
            return False
        d["turns"] = (d.get("turns") or [])[-TURN_LIMIT + 1:] + [{"pane": pane or "", "item": str(item or "")}]
        d["seen"] = _merge(d.get("seen"), seen)
        d["heartbeatTs"] = time.time()
        if not d.get("waiting"):
            d["waiting"] = {"since": time.time(), "filled": False}
        _save(d)
    return True


def _merge(old, new):
    old = list(old or [])
    have = set(old)
    return (old + [x for x in new if x not in have])[-200:]


def _related(m, turns):
    """Is this PM message an answer in this conversation: same PM pane and task as something the user said. A
    `notify` (not written as an answer) needs a positive match."""
    pane, item = str(m.get("pane") or ""), str(m.get("item") or "")
    for t in turns:
        if (t["pane"] and pane and t["pane"] != pane) or (t["item"] and item and t["item"] != item):
            continue
        if m.get("kind") == "reply" or (item and t["item"] == item) or (pane and t["pane"] == pane):
            return True
    return False


def process(now=None):
    """Queue what is new to say: each PM answer once, and the filler once while the user waits."""
    now = now or time.time()
    with core.locked():
        d = _load()
        if not d or d.get("state") != "active" or not d.get("turns"):
            return
        seen = set(d.get("seen") or [])
        queue = list(d.get("queue") or [])
        changed = False
        for m in core.messages_read():
            if m["id"] in seen:
                continue
            changed = True
            d["seen"] = _merge(d.get("seen"), [m["id"]])
            if not _related(m, d["turns"]):
                continue
            raw = str(m.get("body") or "")
            if m.get("kind") != "reply":
                raw = "\n".join(x for x in (str(m.get("title") or ""), raw) if x)
            queue.append({"id": "u-" + m["id"], "replyTo": m["id"], "kind": "reply", "text": spoken_text(raw),
                          "ts": now})
            d["waiting"] = None
        w = d.get("waiting")
        if d.get("filler") and w and not w.get("filled") and now - float(w.get("since") or now) >= FILLER_AFTER:
            w["filled"] = True
            queue.append({"id": "f-" + secrets.token_hex(4), "replyTo": "", "kind": "filler", "text": FILLER_TEXT,
                          "ts": now})
            changed = True
        if changed:
            d["queue"] = queue[-QUEUE_LIMIT:]
            _save(d)


def tick(now=None):
    """Called by the server twice a second. Returns the result of `end` when this tick closed the call."""
    now = now or time.time()
    d = active()
    if not d:
        return None
    reason = None
    if now - float(d.get("heartbeatTs") or 0) > HEARTBEAT_TIMEOUT:
        reason = "timeout"
    elif now >= float(d.get("expiresTs") or 0):
        reason = "limit"
    if reason:
        try:
            return end(d["id"], reason)
        except core.DeskError:
            return None
    process(now)
    return None


def shutdown():
    d = active()
    if d and d.get("serverPid") == os.getpid():
        try:
            end(d["id"], "serverStopped")
        except core.DeskError:
            pass
