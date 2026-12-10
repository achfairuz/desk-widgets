"""`deskctl serve`: local HTTP server for the cross-platform web UI (stdlib only, Python 3.9+).

    deskctl serve [--host 127.0.0.1] [--port 47823] [--open] [--token-file PATH] [--mobile]

- Binds to localhost by default and prints one line `DESKWIDGETS_READY http://127.0.0.1:<port>` when ready.
- A random token per session is written to <data>/serve-token (or --token-file). Every /api endpoint except
  /api/health needs it in the `X-DeskWidgets-Token` header (EventSource and <img> may pass `?token=` instead,
  only for GET /api/events and GET /api/images/*). The page itself holds no secret: the UI is opened with
  `/?token=…` once and keeps the token in sessionStorage.
- The Host header must name this server (DNS rebinding) and a browser Origin, when sent, must be this server or the
  desktop shell (tauri://localhost, http(s)://tauri.localhost); cross-site requests are refused (CSRF).
- GET /api/events streams Server-Sent Events: `change` {"topics": [...]} when data files change, `notify`
  {"title", "body"} for desktop notifications (the Windows shell shows these), `pmdialog` {"open": true, "id",
  "type", "message", "pane"} / {"open": false, "id"} when a PM popup appears or closes, `agents` {"open": bool, "count"}
  when the list of agents waiting for the user changes, `ping` keep-alives.
- A second thread runs the agent detector (deskwidgets/agents.py) every `agents.interval` seconds unless
  `agents.enabled` is false; it only reads panes.
- A third thread checks the PRs of tasks in review / menunggu-pr for merge conflicts (deskwidgets/conflicts.py,
  `gh api`, read-only) every `conflicts.interval` seconds (default 300) unless `conflicts.enabled` is false, and
  right away when the set of watched PRs changes. Results land in pr-conflicts.json; audit items get
  `conflict` / `conflictPrs`.
- `--mobile` also serves /api/mobile/* to the DeskWidgets Mobile app (docs/mobile-api.md) on this computer's LAN
  address(es) and, when there is one, its Tailscale address: always HTTPS with the self-signed certificate of
  deskwidgets/lan.py (the phone pins its SHA-256), announced as `_deskwidgets._tcp`. Pairing by QR / 6-digit code,
  then `Authorization: Bearer <device token>` (deskwidgets/mobile.py, deskwidgets/voice_agora.py). `--no-lan`
  leaves the LAN out; `--host <ip>` listens on that address only. Public addresses are never listened on, and
  clients with one are dropped. Those network listeners only get /api/mobile/* and /api/health, never the web UI or
  its API. GET /api/mobile/events is the same hub translated to `home` / `pm` / `action` / `ping`. Prints
  `DESKWIDGETS_MOBILE https://<ip>:<port>` per address and writes mobile-server.json while it runs.
"""

import argparse
import hmac
import json
import mimetypes
import os
import queue
import re
import secrets
import signal
import socket
import sys
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit, unquote

from . import VERSION, agents, backends, conflicts, core, lan, mobile, voice_agora, voice_call

DEFAULT_PORT = 47823
WEB_DIR = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "web")
MAX_BODY = 16 * 1024 * 1024
MAX_REMOTE_BODY = 1024 * 1024         # the phone only sends small JSON
REMOTE_TIMEOUT = 60                   # idle network connections are dropped (SSE pings every 15 s)
HANDSHAKE_TIMEOUT = 10
SYNC_SECONDS = 20                     # how often --mobile looks for a new LAN / Tailscale address
TAURI_ORIGINS = ("tauri://localhost", "http://tauri.localhost", "https://tauri.localhost")

# Widgets of the web UI → config.json widgets.enabled ids.
WEB_WIDGETS = [
    ("audit", "audit"), ("schedule", "schedule"), ("timer", "timer"), ("notes", "notes"), ("prompt", "prompt"),
    ("messages", "prompt"), ("pmdialog", "pmDialog"), ("agents", "agents"), ("herdr", "herdr"), ("emulator", "emulator"),
]
UNSUPPORTED = ("emulator", "herdr")  # need the macOS app (adb mirror / herdr window)


def web_widgets(c):
    e = core.eff(c)
    on = set(e["widgets"])
    out = []
    for wid, cid in WEB_WIDGETS:
        enabled = cid in on or (wid == "schedule" and "calendar" in on)
        if wid == "agents":  # not a widgets.enabled id: switched by agents.enabled
            enabled = agents.settings(c)["enabled"]
        supported = wid not in UNSUPPORTED
        if wid == "herdr" and e["backend"] != "herdr":
            enabled = False
        out.append({"id": wid, "configId": cid, "enabled": enabled, "supported": supported,
                    "visible": enabled and supported})
    return out


THEMES = ("auto", "light", "dark", "pastel", "anime", "comic")


def theme_name(c):
    """config.json theme.name when it is a known web theme, else "" (the UI keeps its own choice)."""
    t = c.get("theme") if isinstance(c.get("theme"), dict) else {}
    n = t.get("name")
    return n if isinstance(n, str) and n in THEMES else ""


def public_config(c):
    e = core.eff(c)
    ts = []
    for t in e["templates"]:
        if isinstance(t, dict) and str(t.get("label") or "").strip():
            ts.append({"label": str(t["label"]), "text": str(t.get("text") or t["label"])})
    return {"backend": e["backend"], "target": e["target"], "app": e["app"], "widgets": e["widgets"],
            "prefix": e["prefix"], "templates": ts, "repos": e["repos"], "default": e["default"],
            "calendar": e["calendar"], "legacy": e["legacy"], "theme": theme_name(c), "path": core.config_path()}


def sessions_view(c=None):
    """PM sessions for the web UI (newest = active first) and where a new prompt goes. No herdr calls."""
    c = c if c is not None else core.load_config()
    e = core.eff(c)
    ss = [{"pane": s["pane"], "backend": s["backend"], "tab": core.session_label(s), "workspace": s.get("workspace") or "",
           "at": s.get("at")} for s in core.sessions_read()]
    use = ss[0] if ss and (e["follow"] != "fixed" or not e["target"]) else None
    return {"follow": e["follow"], "sessions": ss,
            "target": {"pane": use["pane"], "tab": use["tab"], "source": "active"} if use else
                      {"pane": e["target"], "tab": "", "source": "fixed" if e["follow"] == "fixed" else "config"}}


NAME_RE = re.compile(r"^[A-Za-z0-9_.-]{1,100}$")
PANE_RE = re.compile(r"^[A-Za-z0-9_:%.@$-]{1,60}$")
ITEM_RE = re.compile(r"^[A-Za-z0-9_.-]{1,20}$")


def config_update(key, value):
    """The limited set of config keys the web UI may change."""
    with core.locked():
        c = core.load_config()
        if key == "widgets.enabled":
            if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
                raise core.DeskError("widgets.enabled must be a list of ids")
            ws = [core.norm_widget(v) for v in value]
            bad = [w for w in ws if w not in core.WIDGETS]
            if bad:
                raise core.DeskError("unknown widget: %s" % ", ".join(bad))
            c["widgets"] = dict(c.get("widgets") or {}, enabled=[w for w in core.WIDGETS if w in ws])
        elif key == "prompt.templates":
            if not isinstance(value, list) or len(value) > 30:
                raise core.DeskError("prompt.templates must be a list (max 30)")
            ts = []
            for t in value:
                if not isinstance(t, dict) or not isinstance(t.get("label"), str) or not t["label"].strip():
                    raise core.DeskError("each template needs a label")
                text = t.get("text") if isinstance(t.get("text"), str) and t.get("text") else t["label"]
                if len(t["label"]) > 80 or len(text) > 4000:
                    raise core.DeskError("template too long")
                ts.append({"label": t["label"].strip(), "text": text})
            c["prompt"] = dict(c.get("prompt") or {}, templates=ts)
        elif key == "repos":
            if not isinstance(value, list) or len(value) > 50:
                raise core.DeskError("repos must be a list (max 50)")
            rs = []
            for r in value:
                if not isinstance(r, dict):
                    raise core.DeskError("each repo is {owner, name, label}")
                owner, name = str(r.get("owner") or "").strip(), str(r.get("name") or "").strip()
                label = str(r.get("label") or name).strip()
                if not NAME_RE.match(owner) or not NAME_RE.match(name) or not NAME_RE.match(label):
                    raise core.DeskError("invalid repo: owner, name and label use letters, digits, . _ -")
                rs.append({"owner": owner, "name": name, "label": label})
            c["repos"] = rs
            if rs and not any(c.get("default", "").lower() in (r["name"].lower(), r["label"].lower()) for r in rs):
                c["default"] = rs[0]["name"]
        elif key == "terminal.backend":
            if value not in core.BACKENDS:
                raise core.DeskError("backend must be one of %s" % ", ".join(core.BACKENDS))
            c["terminal"] = dict(c.get("terminal") if isinstance(c.get("terminal"), dict) else {}, backend=value)
        elif key == "terminal.target":
            if not isinstance(value, str) or len(value) > 200 or "\n" in value:
                raise core.DeskError("invalid target")
            c["terminal"] = dict(c.get("terminal") if isinstance(c.get("terminal"), dict) else {}, target=value)
        elif key == "theme.name":
            if value not in THEMES:
                raise core.DeskError("theme must be one of %s" % ", ".join(THEMES))
            # keep theme.wallpaperDir (native macOS app) untouched
            c["theme"] = dict(c.get("theme") if isinstance(c.get("theme"), dict) else {}, name=value)
        else:
            raise core.DeskError("key %r cannot be changed from the web UI" % key)
        core.save_config(c)
    return public_config(c)


def audit_view(c=None):
    c = c if c is not None else core.load_config()
    a = core.audit_read()
    bad = conflicts.conflicts_by_item(conflicts.read_state(), c, a["items"])
    for it in a["items"]:
        it["prs"] = [core.pr_chip(c, k) for k in core.pr_keys(str(it.get("pr") or ""), c)]
        keys = bad.get(str(it.get("id")), [])
        it["conflict"] = bool(keys)
        it["conflictPrs"] = keys
        for chip in it["prs"]:
            if chip["key"] in keys:
                chip["conflict"] = True
    return a


def history_view():
    out = []
    for e in core.history_read():
        e = dict(e)
        e["imageNames"] = [os.path.basename(p) for p in (e.get("images") or []) if isinstance(p, str)]
        out.append(e)
    return out


# ---------------------------------------------------------------------------------------------------------
# Change watcher + SSE hub


class Hub(object):
    TOPICS = {
        "audit": ("audit.json", "tasks-marketing.json", "tasks-design.json", "pr-conflicts.json"), "config": ("config.json",), "messages": ("pm-messages.json",),
        "history": ("prompt-history.json",), "dialog": ("pm-hook-event.json",), "timer": ("timer-state.json",),
        "sessions": ("pm-sessions.json",),
        "schedule": ("schedule.json",), "agents": ("agent-attention.json",),
        # DeskWidgets Mobile: messages sent from the phone, and the data of the profile widgets shown on its home.
        "mobilepm": ("mobile-pm.json",),
        "voicebot": ("voice-bot.json",),     # Ngobrol: what the PM voice bot of the macOS app is saying
        "tools": ("links.json", "kpi.json", "palette.json", "design-tools.json", "content-plan.json"),
    }

    def __init__(self, interval=0.5, agent_runner=None, conflict_runner=None):
        self.interval = interval
        self.agent_runner = agent_runner
        self.conflict_runner = conflict_runner
        self.conflicts_next = 0.0
        self.conflicts_watch = None
        self.agents_next = 0.0
        self.agents_open = None
        self.clients = []
        self.mobile_clients = []
        self.known_perms = set()
        self.speaking = None              # utterance id the phones were last told about
        self.call_lock = threading.Lock()
        mobile.new_permission_actions(self.known_perms)     # prompts already open are not news
        self.lock = threading.Lock()
        self.stopped = threading.Event()
        self.sigs = {}
        self.known_msgs = set(m["id"] for m in core.messages_read())
        ev = core.load_or(core.hook_event_path(), None)
        self.known_dialog = ev.get("id") if isinstance(ev, dict) else None
        self.timer_done_seq = None
        st = core.timer_state()
        if st["finished"]:
            self.timer_done_seq = st.get("seq")
        self.thread = threading.Thread(target=self._run, name="deskwidgets-watch", daemon=True)
        backends.add_notify_listener(self._on_notify)

    def start(self):
        self._scan(initial=True)
        self.thread.start()
        # Agent detection calls herdr (up to a few seconds): its own thread, so file changes stay instant.
        threading.Thread(target=self._agents_run, name="deskwidgets-agents", daemon=True).start()
        # PR conflict check calls gh (network): its own thread too.
        threading.Thread(target=self._conflicts_run, name="deskwidgets-conflicts", daemon=True).start()

    def _conflicts_run(self):
        while not self.stopped.wait(1.0):
            try:
                self._conflicts_tick()
            except Exception as e:  # keep watching whatever happens
                sys.stderr.write("deskctl serve: conflict check error: %s\n" % e)

    def _agents_run(self):
        while not self.stopped.wait(0.5):
            try:
                self._agents_tick()
            except Exception as e:  # keep watching whatever happens
                sys.stderr.write("deskctl serve: agent watcher error: %s\n" % e)

    def stop(self):
        self.stopped.set()
        backends.remove_notify_listener(self._on_notify)
        with self.lock:
            for q in self.clients + self.mobile_clients:
                q.put(None)

    def subscribe(self, mobile_client=False):
        q = queue.Queue(maxsize=200)
        with self.lock:
            (self.mobile_clients if mobile_client else self.clients).append(q)
        return q

    def unsubscribe(self, q):
        with self.lock:
            for clients in (self.clients, self.mobile_clients):
                if q in clients:
                    clients.remove(q)

    @staticmethod
    def _put(clients, event, data):
        msg = "event: %s\ndata: %s\n\n" % (event, json.dumps(data, ensure_ascii=False))
        for q in list(clients):
            try:
                q.put_nowait(msg)
            except queue.Full:
                pass

    def broadcast(self, event, data):
        with self.lock:
            self._put(self.clients, event, data)
            for ev, d in mobile.translate(event, data):
                self._put(self.mobile_clients, ev, d)

    def broadcast_mobile(self, event, data):
        with self.lock:
            self._put(self.mobile_clients, event, data)

    def _on_notify(self, title, body):
        self.broadcast("notify", {"title": title, "body": body})

    @staticmethod
    def _sig(p):
        try:
            st = os.stat(p)
            return (st.st_mtime_ns, st.st_size)
        except OSError:
            return None

    def _signatures(self):
        sigs = {t: tuple(self._sig(core.path(f)) for f in files) for t, files in self.TOPICS.items()}
        nd = core.notes_dir()
        try:
            names = sorted(n for n in os.listdir(nd) if n.endswith(".txt"))
        except OSError:
            names = []
        sigs["notes"] = tuple((n, self._sig(os.path.join(nd, n))) for n in names)
        return sigs

    def _scan(self, initial=False):
        sigs = self._signatures()
        changed = [t for t, s in sigs.items() if self.sigs.get(t) != s]
        self.sigs = sigs
        if initial:
            return
        if changed:
            self.broadcast("change", {"topics": sorted(changed)})
        if "messages" in changed:
            self._new_messages()
        if "dialog" in changed:
            self._new_dialog()
        if "agents" in changed:
            self._agents_changed()
            for ev, d in mobile.new_permission_actions(self.known_perms):
                self.broadcast_mobile(ev, d)
        if "voicebot" in changed:
            self._speaking_changed()
        self._timer_check()

    def _speaking_changed(self):
        """`pmSpeaking` for phones on the event stream (a phone in the call also gets it on the RTC data stream)."""
        bot = voice_call.bot_info() or {}
        now = bot.get("speaking") if isinstance(bot.get("speaking"), dict) else None
        before, self.speaking = self.speaking, now
        if before and (not now or now.get("id") != before.get("id")):
            self.broadcast_mobile("pmSpeaking", dict(before, state="end"))
        if now and (not before or now.get("id") != before.get("id")):
            self.broadcast_mobile("pmSpeaking", dict(now, state="start"))

    def _voice_tick(self):
        ended = voice_call.tick()
        if ended:
            self.broadcast_mobile("call", {"callId": ended["callId"], "state": "ended", "reason": ended["reason"]})

    def _os_level(self):
        # On macOS the app posts its own notifications while it runs.
        return not core._app_running()

    def _new_messages(self):
        fresh = [m for m in core.messages_read() if m["id"] not in self.known_msgs]
        self.known_msgs.update(m["id"] for m in fresh)
        if not fresh:
            return
        osl = self._os_level()
        for m in fresh[-3:]:
            title = ("PM reply" if m.get("kind") == "reply" else "PM · %s" % (m.get("title") or ""))
            if m.get("item"):
                title += " #%s" % m["item"]
            backends.notify_os(title, str(m.get("body") or "")[:200], os_level=osl)

    def _new_dialog(self):
        obj = core.load_or(core.hook_event_path(), None)
        did = obj.get("id") if isinstance(obj, dict) else None
        if did and did != self.known_dialog:
            self.known_dialog = did
            self.broadcast("pmdialog", {"open": True, "id": did, "type": obj.get("type") or "",
                                        "message": str(obj.get("message") or "")[:500],
                                        "pane": obj.get("pane") or ""})
            # permission_prompt is also sent for a multiple-choice question (AskUserQuestion): neutral title.
            backends.notify_os("PM is waiting for you", str(obj.get("message") or "")[:200], os_level=self._os_level())
        elif not did:
            if self.known_dialog:
                self.broadcast("pmdialog", {"open": False, "id": self.known_dialog})
            self.known_dialog = None

    def _agents_tick(self):
        """Run the agent detector when it is due (its own interval, not the file-watch interval)."""
        now = time.time()
        if now < self.agents_next:
            return
        try:
            c = core.load_config()
        except core.DeskError:
            c = {}
        s = agents.settings(c)
        self.agents_next = now + s["interval"]
        agents.scan_once(c, runner=self.agent_runner, os_level=self._os_level())

    def _conflicts_tick(self):
        """Check PR conflicts when due (shared with the macOS app via checkedAt) or when the watched PRs change."""
        try:
            c = core.load_config()
        except core.DeskError:
            return
        s = conflicts.settings(c)
        if not s["enabled"]:
            if conflicts.read_state().get("prs"):
                conflicts.check_once(c, runner=self.conflict_runner)   # clears the badges
            return
        items = core.audit_read()["items"]
        watch = tuple(sorted((t["item"], t["pr"]) for t in conflicts.targets(c, items)))
        now = time.time()
        changed = watch != self.conflicts_watch
        if not changed and now < self.conflicts_next:
            return
        self.conflicts_watch = watch
        self.conflicts_next = now + min(s["interval"], 60)
        st = conflicts.read_state()
        saved = tuple(sorted((str(e["item"]), e["pr"]) for e in st["prs"]))
        if saved == watch and not conflicts.is_due(st, s["interval"]):
            return   # another process (macOS app, deskctl) checked these PRs recently
        conflicts.check_once(c, runner=self.conflict_runner, os_level=self._os_level(), items=items)

    def _agents_changed(self):
        st = agents.read_state()
        open_ = [a for a in st["alerts"] if not a.get("dismissed")]
        sig = tuple(sorted(a["id"] for a in open_))
        if sig != self.agents_open:
            self.agents_open = sig
            self.broadcast("agents", {"open": bool(open_), "count": len(open_)})

    def _timer_check(self):
        st = core.timer_state()
        if st["finished"] and st.get("seq") != self.timer_done_seq:
            self.timer_done_seq = st.get("seq")
            self.broadcast("change", {"topics": ["timer"]})
            backends.notify_os("Timer finished", st.get("label") or "Time is up.", os_level=self._os_level())

    def _run(self):
        last_cleanup = 0.0
        while not self.stopped.wait(self.interval):
            try:
                self._scan()
                self._voice_tick()
                if time.time() - last_cleanup > 3600:
                    last_cleanup = time.time()
                    core.images_cleanup()
            except Exception as e:  # keep watching whatever happens
                sys.stderr.write("deskctl serve: watcher error: %s\n" % e)


# ---------------------------------------------------------------------------------------------------------
# HTTP


class HTTPError(Exception):
    def __init__(self, status, message):
        Exception.__init__(self, message)
        self.status = status
        self.message = message


class Server(ThreadingHTTPServer):
    """One listener. With `tls` it is a network listener for the phone (HTTPS, mobile API only); without, the
    local one for the web UI."""
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, addr, token, hub, mobile_api=False, tls=None, names=()):
        self.token = token
        self.hub = hub
        self.mobile_api = mobile_api      # serve /api/mobile/* (deskctl serve --mobile)
        self.tls = tls
        self.extra = []                   # the network listeners that go with this local one
        self.shutting_down = threading.Event()
        if ":" in addr[0]:
            self.address_family = socket.AF_INET6
        ThreadingHTTPServer.__init__(self, addr, Handler)
        port = self.server_address[1]
        host = addr[0]
        if tls is None:
            hosts = {"127.0.0.1", "localhost", "[::1]"}
            if host not in ("0.0.0.0", "::", "", "127.0.0.1", "localhost", "::1"):
                hosts.add("[%s]" % host if ":" in host else host)
        else:                             # only the names the phone can have used for this listener
            hosts = {"[%s]" % host if ":" in host else host}
            hosts.update(n.lower() for n in names if n)
        for h in (os.environ.get("DESKWIDGETS_ALLOWED_HOSTS") or "").split(","):
            if h.strip():
                hosts.add(h.strip())
        self.allowed_hosts = set("%s:%d" % (h, port) for h in hosts)
        scheme = "http://" if tls is None else "https://"
        self.allowed_origins = set(scheme + h for h in self.allowed_hosts)
        if tls is None:
            self.allowed_origins |= set(TAURI_ORIGINS)
        for o in (os.environ.get("DESKWIDGETS_ALLOWED_ORIGINS") or "").split(","):
            if o.strip():
                self.allowed_origins.add(o.strip().rstrip("/"))

    def verify_request(self, request, client_address):
        return self.tls is None or lan.client_allowed(client_address[0])

    def finish_request(self, request, client_address):
        # Runs in the request's own thread, so a slow TLS handshake never holds up the accept loop.
        if self.tls is None:
            return ThreadingHTTPServer.finish_request(self, request, client_address)
        try:
            request.settimeout(HANDSHAKE_TIMEOUT)
            conn = self.tls.wrap_socket(request, server_side=True)
        except OSError:                   # plain HTTP, a scanner, a phone that refused the certificate
            return
        try:
            conn.settimeout(REMOTE_TIMEOUT)
            ThreadingHTTPServer.finish_request(self, conn, client_address)
        finally:
            self.shutdown_request(conn)

    def start(self):
        threading.Thread(target=self.serve_forever, kwargs={"poll_interval": 0.25}, name="deskwidgets-http",
                         daemon=True).start()

    def stop(self):
        self.shutting_down.set()
        self.shutdown()
        self.server_close()


class Handler(BaseHTTPRequestHandler):
    server_version = "DeskWidgets/" + VERSION
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        if os.environ.get("DESKWIDGETS_SERVE_LOG") == "1":
            sys.stderr.write("deskctl serve: %s\n" % (fmt % args))

    # -- plumbing ------------------------------------------------------------------------------------------

    def _security_headers(self):
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "no-store")
        origin = self.headers.get("Origin")
        if origin and origin.rstrip("/") in self.server.allowed_origins and origin.rstrip("/") in TAURI_ORIGINS:
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Vary", "Origin")

    def _send(self, status, body, ctype="application/json; charset=utf-8", extra=None):
        data = body if isinstance(body, bytes) else body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self._security_headers()
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def _json(self, obj, status=200):
        self._send(status, json.dumps(obj, ensure_ascii=False))

    MOBILE_CODES = {400: "bad_request", 401: "unauthorized", 403: "forbidden", 404: "not_found",
                    405: "method_not_allowed", 409: "conflict", 413: "too_large", 415: "bad_content_type",
                    500: "internal"}

    def _is_mobile(self):
        return urlsplit(self.path).path.startswith("/api/mobile/")

    MOBILE_MESSAGES = {"host not allowed": "Alamat (Host) ini tidak diizinkan.", "origin not allowed": "Origin tidak diizinkan.",
                       "cross-site request refused": "Permintaan lintas situs ditolak.",
                       "Content-Type must be application/json": "Content-Type harus application/json.",
                       "invalid JSON": "JSON tidak valid.", "JSON object expected": "Isi harus objek JSON.",
                       "body too large": "Isi terlalu besar.", "internal error": "Kesalahan di server Mac."}

    def _error(self, status, message, code=None):
        if self._is_mobile():      # contract of docs/mobile-api.md: {"error": <code>, "message": <Indonesian text>}
            return self._json({"error": code or self.MOBILE_CODES.get(status, "error"),
                               "message": self.MOBILE_MESSAGES.get(message, message)}, status)
        self._json({"ok": False, "error": message}, status)

    def _is_local(self):
        return self.server.tls is None and self.client_address[0] in ("127.0.0.1", "::1", "::ffff:127.0.0.1")

    def _check_host(self):
        host = (self.headers.get("Host") or "").strip().lower()
        if host not in self.server.allowed_hosts:
            raise HTTPError(403, "host not allowed")
        origin = self.headers.get("Origin")
        if origin and origin.rstrip("/").lower() not in set(o.lower() for o in self.server.allowed_origins):
            raise HTTPError(403, "origin not allowed")
        if self.headers.get("Sec-Fetch-Site") == "cross-site" and not origin:
            raise HTTPError(403, "cross-site request refused")

    def _check_relayed(self, p):
        """A request the macOS app took from the Agora relay (it comes from 127.0.0.1): only the mobile API, and
        nothing that has to happen on a direct connection (pairing, the relay key, the event stream)."""
        if not self._is_local() or not p.startswith("/api/mobile/") or \
                p[len("/api/mobile/"):].split("/")[0] in ("pair", "events", "relay"):
            raise HTTPError(403, "not available through the relay")

    def _check_token(self, allow_query=False, query=None):
        tok = self.headers.get("X-DeskWidgets-Token") or ""
        if not tok and allow_query and query is not None:
            tok = (query.get("token") or [""])[0]
        if not tok or not hmac.compare_digest(tok.encode(), self.server.token.encode()):
            raise HTTPError(401, "missing or wrong X-DeskWidgets-Token")

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > (MAX_BODY if self.server.tls is None else MAX_REMOTE_BODY):
            raise HTTPError(413, "body too large")
        return self.rfile.read(n) if n > 0 else b""

    def _json_body(self):
        ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()
        raw = self._body()
        if ctype != "application/json":
            raise HTTPError(415, "Content-Type must be application/json")
        if not raw:
            return {}
        try:
            obj = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            raise HTTPError(400, "invalid JSON")
        if not isinstance(obj, dict):
            raise HTTPError(400, "JSON object expected")
        return obj

    def _dispatch(self, method):
        try:
            u = urlsplit(self.path)
            p = unquote(u.path)
            q = parse_qs(u.query)
            self._check_host()
            if method == "OPTIONS":
                self.send_response(204)
                self._security_headers()
                self.send_header("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE")
                self.send_header("Access-Control-Allow-Headers", "Content-Type, X-DeskWidgets-Token")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            if self.headers.get("X-DeskWidgets-Relay-Device") is not None:
                self._check_relayed(p)
            if p.startswith("/api/mobile/"):
                self._mobile(method, p[len("/api/mobile"):], q)
            elif not self._is_local() and p != "/api/health":
                # Other computers (LAN, Tailscale) only get the mobile API, never the web UI or its API.
                raise HTTPError(403, "only /api/mobile is served on this address")
            elif p.startswith("/api/") or p == "/api":
                self._api(method, p[len("/api"):], q)
            elif method in ("GET", "HEAD"):
                self._static(p)
            else:
                raise HTTPError(405, "method not allowed")
        except HTTPError as e:
            self._error(e.status, e.message)
        except mobile.ApiError as e:
            self._error(e.status, e.message, e.code)
        except core.DeskError as e:
            self._error(400, e.message)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:  # pragma: no cover - last resort
            sys.stderr.write("deskctl serve: error %s %s: %r\n" % (method, self.path, e))
            try:
                self._error(500, "internal error")
            except Exception:
                pass

    def do_GET(self):
        self._dispatch("GET")

    def do_HEAD(self):
        self._dispatch("HEAD")

    def do_POST(self):
        self._dispatch("POST")

    def do_PUT(self):
        self._dispatch("PUT")

    def do_DELETE(self):
        self._dispatch("DELETE")

    def do_OPTIONS(self):
        self._dispatch("OPTIONS")

    # -- static --------------------------------------------------------------------------------------------

    CSP = ("default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; script-src 'self'; "
           "connect-src 'self'; object-src 'none'; base-uri 'none'; form-action 'none'")

    def _static(self, p):
        name = "index.html" if p in ("/", "/index.html") else p.lstrip("/")
        if not re.fullmatch(r"[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)?", name) or ".." in name:
            raise HTTPError(404, "not found")
        full = os.path.realpath(os.path.join(WEB_DIR, name))
        if not full.startswith(os.path.realpath(WEB_DIR) + os.sep) or not os.path.isfile(full):
            raise HTTPError(404, "not found")
        with open(full, "rb") as f:
            data = f.read()
        ctype = mimetypes.guess_type(full)[0] or "application/octet-stream"
        if ctype.startswith("text/") or ctype in ("application/javascript", "image/svg+xml", "application/json"):
            ctype += "; charset=utf-8"
        if full.endswith(".js"):
            ctype = "text/javascript; charset=utf-8"
        self._send(200, data, ctype, {"Content-Security-Policy": self.CSP})

    # -- api -----------------------------------------------------------------------------------------------

    def _api(self, method, p, q):
        if p == "/health" and method in ("GET", "HEAD"):
            return self._json({"ok": True, "version": VERSION})
        if p == "/events" and method == "GET":
            self._check_token(True, q)
            return self._events()
        m = re.fullmatch(r"/images/([A-Za-z0-9._-]+)", p)
        if m and method in ("GET", "HEAD"):
            self._check_token(True, q)
            return self._image(m.group(1))
        self._check_token()
        if self.headers.get("Sec-Fetch-Site") == "cross-site":
            raise HTTPError(403, "cross-site request refused")
        route = (method, p)
        if route == ("GET", "/relay/actions"):      # the macOS app's relay: short notices for new actions
            return self._json({"items": [{"id": a["id"], "kind": a["kind"], "title": str(a["title"])[:200]}
                                         for a in mobile.actions()]})
        if route == ("GET", "/state"):
            return self._json(self._state())
        if route == ("GET", "/config"):
            return self._json(public_config(core.load_config()))
        if route == ("POST", "/config"):
            b = self._json_body()
            if "key" not in b:
                raise HTTPError(400, "key required")
            return self._json({"ok": True, "config": config_update(str(b["key"]), b.get("value")),
                               "widgets": web_widgets(core.load_config())})
        if route == ("GET", "/backend"):
            return self._json(backends.from_config().info())
        if route == ("GET", "/audit"):
            return self._json(audit_view())
        if route == ("POST", "/audit"):
            b = self._json_body()
            r = core.audit_add(str(b.get("area") or ""), str(b.get("task") or ""), str(b.get("priority") or ""),
                               str(b.get("estimate") or ""), str(b.get("note") or ""))
            return self._json(dict(r.as_dict(), ok=True))
        m = re.fullmatch(r"/audit/([A-Za-z0-9_.-]{1,20})/(start|review|revise|done|cancel|waitpr|hold|resume|set)", p)
        if m and method == "POST":
            return self._audit_action(m.group(1), m.group(2), self._json_body())
        if route == ("GET", "/notes"):
            day = (q.get("date") or [core.today_str()])[0]
            return self._json(core.notes_get(day))
        if route == ("GET", "/notes/dates"):
            return self._json({"dates": core.notes_dates(), "today": core.today_str()})
        if route == ("PUT", "/notes"):
            b = self._json_body()
            if not isinstance(b.get("text"), str):
                raise HTTPError(400, "text required")
            base = b.get("baseline") if isinstance(b.get("baseline"), str) else None
            return self._json(dict(core.notes_save(str(b.get("date") or core.today_str()), b["text"], base), ok=True))
        if route == ("POST", "/notes/append"):
            b = self._json_body()
            text = str(b.get("text") or "").strip()
            if not text:
                raise HTTPError(400, "text required")
            return self._json(dict(core.note_append(text).as_dict(), ok=True))
        if route == ("GET", "/timer"):
            return self._json(core.timer_state())
        if route == ("POST", "/timer"):
            b = self._json_body()
            action = str(b.get("action") or "")
            mins = b.get("minutes")
            if mins not in (None, ""):
                if isinstance(mins, bool) or not isinstance(mins, (int, float)) or not 0 < mins <= 600:
                    raise HTTPError(400, "minutes must be 1-600")
            return self._json({"ok": True, "timer": core.timer_command(action, "" if mins in (None, "") else mins,
                                                                       str(b.get("label") or ""))})
        if route == ("GET", "/schedule"):
            day = (q.get("date") or [core.today_str()])[0]
            if not core.DATE_RE.match(day):
                raise HTTPError(400, "date must be YYYY-MM-DD")
            return self._json({"date": day, "events": core.schedule_events(day)})
        if route == ("POST", "/schedule"):
            b = self._json_body()
            title = str(b.get("title") or "").strip()
            if not title:
                raise HTTPError(400, "title required")
            r = core.schedule_add(title, str(b.get("time") or ""), str(b.get("minutes") or ""), wait=False)
            return self._json(dict(r.as_dict(), ok=True))
        m = re.fullmatch(r"/schedule/([A-Za-z0-9_.:-]{1,80})", p)
        if m and method == "DELETE":
            res = core.Result()
            core.cal_cmd({"op": "delete", "key": m.group(1)}, res, wait=False)
            return self._json(dict(res.as_dict(), ok=True))
        if route == ("GET", "/prompt/history"):
            return self._json({"history": history_view()})
        if route == ("GET", "/route"):
            return self._route_preview()
        if route == ("POST", "/prompt"):
            return self._prompt(self._json_body())
        if route == ("POST", "/prompt/images"):
            ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()
            if not ctype.startswith("image/"):
                raise HTTPError(415, "Content-Type must be image/*")
            r = core.image_save(self._body())
            return self._json({"ok": True, "name": r["name"], "path": r["path"]})
        if route == ("GET", "/messages"):
            return self._json({"messages": core.messages_read()})
        if route == ("POST", "/messages/notify"):
            b = self._json_body()
            r = core.notify(str(b.get("title") or ""), str(b.get("body") or ""), str(b.get("item") or ""),
                            str(b.get("url") or ""), env_origin=False)
            return self._json(dict(r.as_dict(), ok=True))
        if route == ("POST", "/messages/reply"):
            b = self._json_body()
            r = core.reply(str(b.get("text") or ""), str(b.get("item") or ""), env_origin=False)
            return self._json(dict(r.as_dict(), ok=True))
        if route == ("GET", "/dialog"):
            be = backends.from_config()
            return self._json({"dialog": core.hook_dialog(be.can_send_keys, be.can_read)})
        if route == ("POST", "/dialog/answer"):
            return self._answer(self._json_body())
        if route == ("GET", "/conflicts"):
            return self._json(conflicts.public(conflicts.read_state()))
        if route == ("GET", "/agents"):
            return self._json(agents.public(agents.read_state()))
        m = re.fullmatch(r"/agents/([A-Za-z0-9]{1,40})/(dismiss|open)", p)
        if m and method == "POST":
            self._json_body()
            if m.group(2) == "dismiss":
                agents.dismiss(m.group(1))
                return self._json({"ok": True, "agents": agents.public(agents.read_state())})
            a, err, line = agents.open_pane(m.group(1))
            if err:
                return self._json({"ok": False, "error": err, "command": line}, 502)
            return self._json({"ok": True, "command": line})
        raise HTTPError(404, "no such endpoint")

    def _state(self):
        c = core.load_config()
        be = backends.from_config(c)
        return {
            "ok": True, "version": VERSION, "platform": core.platform_name(), "today": core.today_str(),
            "widgets": web_widgets(c), "config": public_config(c), "backend": be.info(),
            "audit": audit_view(c), "timer": core.timer_state(), "notes": core.notes_get(),
            "noteDates": core.notes_dates(), "schedule": core.schedule_events(),
            "messages": core.messages_read(), "history": history_view(),
            "dialog": core.hook_dialog(be.can_send_keys, be.can_read),
            "sessions": sessions_view(c),
            "agents": agents.public(agents.read_state()),
            "conflicts": conflicts.public(conflicts.read_state()),
        }

    def _audit_action(self, iid, action, b):
        if action == "start":
            r = core.audit_start(iid, wait=False)
        elif action == "review":
            r = core.audit_review(iid, str(b.get("pr") or ""), wait=False)
        elif action == "revise":
            r = core.audit_revise(iid, str(b.get("note") or ""), str(b.get("minutes") or 30), wait=False)
        elif action == "done":
            r = core.audit_done(iid, str(b.get("pr") or ""), wait=False)
        elif action == "cancel":
            r = core.audit_cancel(iid, str(b.get("reason") or ""), wait=False)
        elif action == "waitpr":
            r = core.audit_waitpr(iid, str(b.get("note") or ""), wait=False)
        elif action == "hold":
            r = core.audit_hold(iid, str(b.get("reason") or ""), wait=False)
        elif action == "resume":
            r = core.audit_resume(iid, wait=False)
        else:
            field = str(b.get("field") or "")
            if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]{0,40}", field):
                raise HTTPError(400, "invalid field")
            r = core.audit_set(iid, field, str(b.get("value") if b.get("value") is not None else ""))
        return self._json(dict(r.as_dict(), ok=True))

    def _route_preview(self):
        """Where a prompt about ?item= would go right now ("→ <tab>" next to the send button)."""
        q = parse_qs(urlsplit(self.path).query)
        item = (q.get("item") or [""])[0].lstrip("#")
        if item and not ITEM_RE.match(item):
            raise HTTPError(400, "invalid item")
        return self._json(backends.routed(item=item)[1])

    def _prompt(self, b):
        text = b.get("text") if isinstance(b.get("text"), str) else ""
        item = str(b.get("item") or "").lstrip("#") or None
        if item and not ITEM_RE.match(item):
            raise HTTPError(400, "invalid item")
        names = b.get("images") or []
        if not isinstance(names, list) or len(names) > core.MAX_IMAGES:
            raise HTTPError(400, "max %d images" % core.MAX_IMAGES)
        paths = []
        for n in names:
            pth = core.image_path(str(n))
            if not pth:
                raise HTTPError(400, "unknown image %r" % n)
            paths.append(pth)
        if not text.strip() and not paths:
            raise HTTPError(400, "empty prompt")
        if len(text) > 20000:
            raise HTTPError(400, "prompt too long")
        parent = b.get("parent") if isinstance(b.get("parent"), str) and re.fullmatch(r"[0-9A-Fa-f-]{36}", b.get("parent")) else None
        pick = b.get("pane") if isinstance(b.get("pane"), str) and PANE_RE.match(b.get("pane")) else None
        err, entry, be, r = backends.send_prompt(core.load_config(), text, item, paths, parent, pick)
        return self._json({"ok": err is None, "error": err, "entry": entry, "backend": be.info(), "route": r,
                           "clipboard": be.kind == "clipboard"}, 200 if err is None else 502)

    def _answer(self, b):
        be0 = backends.from_config()
        d = core.hook_dialog(be0.can_send_keys, be0.can_read)
        if not d or d["id"] != b.get("id"):
            raise HTTPError(409, "this dialog is no longer open")
        action = b.get("action")
        text = str(b.get("text") or "").strip()
        option = None
        if action == "choose":
            try:
                option = int(b.get("option"))
            except (TypeError, ValueError):
                raise HTTPError(400, "option number required")
            if d["multiSelect"] or not any(o["number"] == option and not o["isOther"] for o in d["options"]):
                raise HTTPError(400, "no such option; answer in the terminal")
        elif action == "allow":
            if d["kind"] != "permission" or not d["options"]:
                raise HTTPError(400, "cannot allow from here; answer in the terminal")
        elif action == "reply":
            if not d["canReply"] or not text:
                raise HTTPError(400, "reply text required")
        elif action == "cancel":
            if not d["canCancel"]:
                raise HTTPError(400, "cannot cancel from here; answer in the terminal")
        else:
            raise HTTPError(400, "action must be choose, allow, cancel or reply")
        # Answer the session that asked (its pane), not terminal.target.
        err, r = backends.answer_dialog(d, action, text, option=option)
        if err:
            return self._json({"ok": False, "error": err, "route": r}, 502)
        return self._json({"ok": True, "route": r})

    def _image(self, name):
        pth = core.image_path(name)
        if not pth:
            raise HTTPError(404, "not found")
        with open(pth, "rb") as f:
            data = f.read()
        ext = name.rsplit(".", 1)[-1].lower()
        ctype = {"png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                 "webp": "image/webp", "bmp": "image/bmp", "heic": "image/heic", "tiff": "image/tiff"}.get(ext)
        if not ctype:
            raise HTTPError(404, "not found")
        self._send(200, data, ctype)

    # -- mobile api (docs/mobile-api.md) ---------------------------------------------------------------------

    def _mobile_device(self, q=None):
        auth = (self.headers.get("Authorization") or "").strip()
        tok = auth[7:].strip() if auth[:7].lower() == "bearer " else ""
        if not tok and q is not None:
            tok = (q.get("token") or [""])[0]
        dev = mobile.authenticate(tok)
        relayed = self.headers.get("X-DeskWidgets-Relay-Device")
        if not dev or (relayed is not None and relayed != dev["id"]):
            raise mobile.ApiError(401, "unauthorized", "Token perangkat tidak dikenal. Sambungkan ulang HP ini.")
        return dev

    def _mobile(self, method, p, q):
        if not self.server.mobile_api:
            raise mobile.ApiError(404, "mobile_disabled", "API mobile tidak aktif (jalankan: deskctl serve --mobile).")
        if self.headers.get("Sec-Fetch-Site") == "cross-site":
            raise HTTPError(403, "cross-site request refused")
        route = (method, p)
        if route == ("POST", "/pair"):
            b = self._json_body()
            return self._json(mobile.pair(b.get("code"), b.get("deviceName"), b.get("platform")))
        if route == ("GET", "/events"):
            self._mobile_device(q)
            return self._events(mobile_client=True)
        dev = self._mobile_device()
        if route == ("GET", "/relay"):
            return self._json(mobile.relay_info(dev["id"]))
        if route == ("GET", "/home"):
            return self._json(mobile.home())
        if route == ("GET", "/tasks"):
            return self._json(mobile.tasks((q.get("status") or [""])[0], (q.get("q") or [""])[0]))
        m = re.fullmatch(r"/tasks/([A-Za-z0-9_.-]{1,20})/status", p)
        if m and method == "POST":
            return self._json(mobile.task_status(m.group(1), self._json_body().get("status")))
        if route == ("GET", "/pm/messages"):
            return self._json(mobile.pm_messages((q.get("after") or [""])[0], pane=(q.get("pane") or [""])[0]))
        if route == ("GET", "/pm/sessions"):
            return self._json(mobile.pm_sessions())
        if route == ("POST", "/pm/send"):
            b = self._json_body()
            return self._json(mobile.pm_send(b.get("text"), b.get("via"), b.get("target"), dev["id"],
                                             item=b.get("item")))
        m = re.fullmatch(r"/actions/((?:dlg|perm)-[A-Za-z0-9]{1,40})/answer", p)
        if m and method == "POST":
            return self._json(mobile.answer(m.group(1), self._json_body()))
        if route == ("GET", "/agents"):
            return self._json({"items": mobile.agents_list()})
        m = re.fullmatch(r"/agents/([^/]{1,120})/screen", p)
        if m and method == "GET":
            return self._json(mobile.agent_screen(m.group(1), (q.get("lines") or ["40"])[0]))
        if route == ("POST", "/profile"):
            return self._json(mobile.set_profile(self._json_body().get("profile")))
        m = re.fullmatch(r"/tools/([A-Za-z0-9_.-]{1,40})/open", p)
        if m and method == "POST":
            self._body()
            return self._json(mobile.tool_open(m.group(1)))
        if route == ("POST", "/timer"):
            b = self._json_body()
            return self._json(mobile.timer(str(b.get("action") or ""), b.get("minutes"), b.get("label")))
        if route == ("GET", "/voice/config"):
            d = voice_agora.decide()
            return self._json(dict(d, call=voice_call.availability(decision=d)))
        if route == ("POST", "/voice/session"):
            self._body()
            return self._json(voice_agora.start_session(dev["id"]))
        m = re.fullmatch(r"/voice/session/([a-f0-9]{1,40})/end", p)
        if m and method == "POST":
            ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()
            b = self._json_body() if ctype == "application/json" else (self._body() and {})
            try:
                return self._json(voice_agora.end_session(m.group(1), (b or {}).get("seconds")))
            except core.DeskError as e:
                raise mobile.ApiError(404, "not_found", e.message)
        if route == ("POST", "/voice/call"):
            self._body()
            return self._json(voice_call.start(dev["id"]))
        m = re.fullmatch(r"/voice/call/([a-f0-9]{1,40})(?:/(end|heartbeat|interrupt))?", p)
        if m and method == ("POST" if m.group(2) else "GET"):
            cid, action = m.groups()
            if action:
                self._body()
            try:
                if action == "end":
                    r = voice_call.end(cid, "ended", dev["id"])
                    return self._json(dict(r, usage=voice_agora.usage()))
                fn = {"heartbeat": voice_call.heartbeat, "interrupt": voice_call.interrupt, None: voice_call.get}[action]
                return self._json(fn(cid, dev["id"]))
            except core.DeskError as e:
                raise mobile.ApiError(404, "not_found", e.message)
        raise mobile.ApiError(404, "not_found", "Endpoint tidak ada.")

    def _events(self, mobile_client=False):
        hub = self.server.hub
        qq = hub.subscribe(mobile_client)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Connection", "close")
            self.send_header("X-Accel-Buffering", "no")
            self._security_headers()
            self.end_headers()
            self.close_connection = True
            self.wfile.write(("retry: 2000\nevent: hello\ndata: %s\n\n" % json.dumps({"version": VERSION})).encode())
            self.wfile.flush()
            while not self.server.shutting_down.is_set():
                try:
                    msg = qq.get(timeout=15)
                except queue.Empty:
                    msg = "event: ping\ndata: {}\n\n" if mobile_client else ": ping\n\n"
                if msg is None:
                    break
                self.wfile.write(msg.encode("utf-8"))
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            hub.unsubscribe(qq)


# ---------------------------------------------------------------------------------------------------------


def write_token(token, token_file=None):
    p = token_file or core.path("serve-token")
    d = os.path.dirname(os.path.abspath(p))
    os.makedirs(d, exist_ok=True)
    tmp = p + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(token + "\n")
    os.replace(tmp, p)
    return p


def make_server(host="127.0.0.1", port=DEFAULT_PORT, token=None, interval=0.5, agent_runner=None,
                conflict_runner=None, mobile_api=False):
    """Build (server, hub) without serving; used by `main` and the tests. `mobile_api` switches /api/mobile/* on;
    network listeners for the phone are added with `add_remote`."""
    core.ensure_dir()
    hub = Hub(interval, agent_runner, conflict_runner)
    token = token or secrets.token_urlsafe(32)
    return Server((host, port), token, hub, mobile_api), hub


def add_remote(srv, ip, tls, port=None, names=()):
    """An HTTPS listener on `ip` that shares the token and hub of `srv` (same port unless given); in srv.extra."""
    x = Server((ip, srv.server_address[1] if port is None else port), srv.token, srv.hub, srv.mobile_api, tls, names)
    srv.extra.append(x)
    return x


class Network(object):
    """The phone-facing listeners of `deskctl serve --mobile`. `sync()` follows the computer's addresses (another
    Wi-Fi, Tailscale starting) and keeps mobile-server.json and the Bonjour announcement up to date."""

    def __init__(self, srv, tls, fp, finder, token_file=""):
        self.token_file = token_file
        self.srv = srv
        self.tls = tls
        self.fp = fp
        self.finder = finder              # () → {"lan": [ip…], "tailscale": ip or ""}
        self.port = srv.server_address[1]
        self.names = (lan.local_hostname(),)
        self.listeners = {}               # ip → Server
        self.failed = set()
        self.bonjour = None
        self.written = None

    def sync(self, out=None):
        found = self.finder()
        want = [ip for ip in found["lan"] + [found["tailscale"]] if ip]
        for ip in [ip for ip in self.listeners if ip not in want]:
            x = self.listeners.pop(ip)
            self.srv.extra.remove(x)
            x.stop()
        for ip in want:
            if ip in self.listeners:
                continue
            try:
                x = add_remote(self.srv, ip, self.tls, names=self.names)
            except OSError as e:
                if ip not in self.failed:
                    sys.stderr.write("deskctl serve: cannot listen on %s:%d: %s\n" % (ip, self.port, e))
                    self.failed.add(ip)
                continue
            self.failed.discard(ip)
            x.start()
            self.listeners[ip] = x
            if out:
                out.write("DESKWIDGETS_MOBILE https://%s:%d\n" % (ip, self.port))
                out.flush()
        now = ([ip for ip in found["lan"] if ip in self.listeners],
               found["tailscale"] if found["tailscale"] in self.listeners else "")
        if now != self.written:
            self.written = now
            mobile.write_server_info(self.port, now[0], now[1], self.fp, self.token_file)
        if now[0] and self.bonjour is None:
            self.bonjour = lan.bonjour_start(self.port, mobile.mac_name(), self.fp)
        elif not now[0]:
            lan.bonjour_stop(self.bonjour)
            self.bonjour = None

    def stop(self):
        lan.bonjour_stop(self.bonjour)
        for x in self.listeners.values():
            x.stop()
        self.listeners.clear()
        del self.srv.extra[:]
        mobile.clear_server_info()


def main(argv=None):
    ap = argparse.ArgumentParser(prog="deskctl serve", description="DeskWidgets web UI server")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=DEFAULT_PORT)
    ap.add_argument("--open", action="store_true", help="open the dashboard in the default browser")
    ap.add_argument("--token-file", default=None)
    ap.add_argument("--mobile", action="store_true",
                    help="serve /api/mobile for the DeskWidgets Mobile app over HTTPS on this computer's LAN and "
                         "Tailscale addresses (or only --host), besides 127.0.0.1")
    ap.add_argument("--no-lan", action="store_true", help="with --mobile: do not listen on the local network")
    a = ap.parse_args(argv)
    core.ORIGIN_FROM_ENV = False      # this process's own pane is not the origin of web UI actions
    local = ("127.0.0.1", "localhost", "::1")
    finder = None
    if a.mobile:
        # 127.0.0.1 stays plain HTTP for the web UI; everything the phone reaches is a separate HTTPS listener.
        chosen = a.host if a.host not in local else ""
        a.host = "127.0.0.1"
        if chosen:
            if not lan.client_allowed(chosen):
                sys.stderr.write("deskctl serve: --mobile only listens on a LAN or Tailscale address, not on %s\n" % chosen)
                return 2
            ts = mobile._is_tailscale(chosen)
            finder = lambda: {"lan": [] if ts else [chosen], "tailscale": chosen if ts else ""}
        else:
            finder = lambda: mobile.addresses(use_lan=not a.no_lan)
    elif a.host not in local:
        sys.stderr.write("deskctl serve: warning: listening on %s, not only on this computer\n" % a.host)
    try:
        srv, hub = make_server(a.host, a.port, mobile_api=a.mobile)
    except OSError as e:
        sys.stderr.write("deskctl serve: cannot listen on %s:%d: %s\n" % (a.host, a.port, e))
        return 1
    token_path = write_token(srv.token, a.token_file)
    port = srv.server_address[1]
    host = "127.0.0.1" if a.host in ("0.0.0.0", "127.0.0.1") else ("[::1]" if a.host in ("::", "::1") else a.host)
    url = "http://%s:%d" % (host, port)
    stop = threading.Event()

    def on_signal(signum, frame):
        stop.set()
    for s in ("SIGTERM", "SIGINT", "SIGHUP", "SIGBREAK"):
        if hasattr(signal, s):
            try:
                signal.signal(getattr(signal, s), on_signal)
            except (ValueError, OSError):
                pass
    hub.start()
    srv.start()
    sys.stdout.write("DESKWIDGETS_READY %s\n" % url)
    sys.stdout.flush()
    network = None
    if a.mobile:
        try:
            tls, fp = lan.ensure_cert()
            network = Network(srv, tls, fp, finder, os.path.abspath(token_path))
            network.sync(sys.stdout)
        except core.DeskError as e:
            sys.stderr.write("deskctl serve: warning: %s; the mobile API is on 127.0.0.1 only\n" % e.message)
        if network and not network.listeners:
            sys.stderr.write("deskctl serve: warning: no LAN or Tailscale address yet; the mobile API is on "
                             "127.0.0.1 only until the Mac joins a network\n")
        if not network or not network.listeners:
            sys.stdout.write("DESKWIDGETS_MOBILE http://127.0.0.1:%d\n" % port)
            sys.stdout.flush()
    sys.stderr.write("deskctl serve: token in %s\n" % token_path)
    if a.open:
        threading.Thread(target=webbrowser.open, args=("%s/?token=%s" % (url, srv.token),), daemon=True).start()
    try:
        next_sync = time.time() + SYNC_SECONDS
        while not stop.wait(0.5):
            if network and time.time() >= next_sync:
                try:
                    network.sync(sys.stdout)
                except Exception as e:    # keep serving whatever happens
                    sys.stderr.write("deskctl serve: network check error: %s\n" % e)
                next_sync = time.time() + SYNC_SECONDS
    except KeyboardInterrupt:
        pass
    hub.stop()
    voice_call.shutdown()          # no call is left running (and counting) without a server
    if network:
        network.stop()
    srv.stop()
    # Close the file before removing it: Windows cannot delete a file that is still open.
    try:
        with open(token_path, encoding="utf-8") as f:
            ours = f.read().strip() == srv.token
        if ours:
            os.remove(token_path)
    except OSError:
        pass
    return 0
