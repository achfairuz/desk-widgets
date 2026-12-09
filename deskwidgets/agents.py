"""Agent attention: find coding agents (Claude Code) in other terminal panes that wait for the user.

    deskctl agents [--once] [--json]       saved alerts, or one scan with --once
    deskctl watch-agents [--interval N]    scan every N seconds (default agents.interval, 5)

A pane counts when the terminal backend says its agent is blocked (herdr: `agent_status == "blocked"`); the visible
screen is read to name the dialog:

- trust      : "Is this a project you trust? … Yes, I trust this folder" (new folder)
- permission : "Do you want to proceed?" and the other tool permission prompts
- choice     : any other numbered menu / question (AskUserQuestion, exit menus, MCP input)
- other      : blocked, but the screen does not show a known dialog

READ-ONLY: the only commands are `herdr pane list`, `herdr agent list`, `herdr workspace list`, `herdr tab list` and
`herdr pane read`. Nothing is ever typed into a pane. "Open pane" runs `herdr agent focus <pane>` (focus only).

State lives in <data>/agent-attention.json (shared with the macOS app, which runs the same detector):

    {"version": 1, "updatedAt": "...", "source": "herdr", "problem": null,
     "alerts": [{"id", "key", "pane", "agent", "workspace", "tab", "cwd", "kind", "title", "snippet": [..],
                 "since", "seen", "dismissed"}]}

One alert per (pane, kind): it keeps its id while the pane stays blocked with the same kind of dialog, so the
notification and the popup appear once. "Abaikan" (dismiss) hides it until the kind changes or the pane is unblocked.
Alerts disappear by themselves when the pane is no longer blocked.
"""

import json
import os
import re
import shutil
import uuid

from . import backends, core

KINDS = ("trust", "permission", "choice", "other")
# Watched unless agents.kinds says otherwise: folder trust and permission prompts. Other menus (e.g. "Background work
# is running" when a session exits) are opt-in.
DEFAULT_KINDS = ("trust", "permission")
DEFAULT_INTERVAL = 5
MIN_INTERVAL = 2
KIND_TITLES = {"trust": "Trust this folder?", "permission": "Permission needed", "choice": "Question / choice",
               "other": "Waiting for you"}

# ---------------------------------------------------------------------------------------------------------
# Config


def settings(c=None):
    """Effective `agents` settings: enabled, interval (s), kinds, notify, source."""
    if c is None:
        try:
            c = core.load_config()
        except core.DeskError:
            c = {}
    a = c.get("agents") if isinstance(c.get("agents"), dict) else {}
    try:
        iv = float(a.get("interval", DEFAULT_INTERVAL))
    except (TypeError, ValueError):
        iv = DEFAULT_INTERVAL
    kinds = a.get("kinds")
    if isinstance(kinds, list):
        kinds = [k for k in kinds if k in KINDS]
    else:
        kinds = list(DEFAULT_KINDS)
    src = str(a.get("source") or "auto").lower()
    return {"enabled": a.get("enabled", True) is not False, "interval": max(MIN_INTERVAL, iv), "kinds": kinds,
            "notify": a.get("notify", True) is not False, "source": src}


# ---------------------------------------------------------------------------------------------------------
# Screen → dialog kind

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
OPTION_RE = re.compile(r"^(❯\s*)?(\d{1,2})\.\s+(.+)$")
FOOTERS = ("esc to cancel", "enter to confirm", "enter to select", "esc to exit")
SEP_CHARS = "▔─━═▁╌┄┈"
# Header line of a permission box ("Bash command", "Edit file", "Network request", …).
HEADER_RE = re.compile(r"^(?:[A-Z][\w()./ -]{0,40} )?(?:command|file|edit|request|fetch|search|tool)$", re.I)


def _is_sep(t):
    return len(t) >= 8 and t[0] in SEP_CHARS and all(ch == t[0] for ch in t)


def _strip_box(t):
    """Drop the box border Claude Code draws around some dialogs ("│ text │")."""
    t = t.strip()
    if t.startswith(("│", "╭", "╰")):
        t = t.lstrip("│╭╰─ ").rstrip()
    if t.endswith(("│", "╮", "╯")):
        t = t.rstrip("│╮╯─ ").rstrip()
    return t


def _clip(s, n=160):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[:n - 1].rstrip() + "…"


def classify(screen):
    """{"kind", "title", "snippet": [..], "options": [..], "selected": index or None} for the bottom of a pane's screen (never None)."""
    raw = ANSI_RE.sub("", screen or "").replace("\r", "").split("\n")
    lines = [_strip_box(l) for l in raw]
    while lines and not lines[-1]:
        lines.pop()
    bottom = lines[-45:]
    # The dialog sits after the last horizontal rule that has something below it.
    start = 0
    for i in range(len(bottom) - 1, -1, -1):
        if _is_sep(bottom[i]) and any(x for x in bottom[i + 1:]):
            start = i + 1
            break
    region = [l for l in bottom[start:]]
    low_region = "\n".join(region).lower()
    low_bottom = "\n".join(bottom[-30:]).lower()
    opts = []
    sel = None           # index of the option the cursor (❯) is on
    for l in region:
        m = OPTION_RE.match(l)
        if m:
            if m.group(1) and sel is None:
                sel = len(opts)
            opts.append(m.group(3).strip())
    first_opt = next((i for i, l in enumerate(region) if OPTION_RE.match(l)), None)
    head = [l for l in (region[:first_opt] if first_opt is not None else region)
            if l and not _is_sep(l) and not any(f in l.lower() for f in FOOTERS)]
    has_footer = any(f in low_region for f in FOOTERS)

    # 1. Folder trust (first start of Claude Code in a folder).
    if "trust this folder" in low_bottom or "do you trust the files" in low_bottom \
            or "is this a project you" in low_bottom:
        path = next((l for l in bottom[-30:] if l.startswith(("/", "~/")) or re.match(r"^[A-Za-z]:\\", l)), "")
        q = next((l for l in bottom[-30:] if "trust" in l.lower() and "?" in l), "Is this a project you trust?")
        q = q[:q.index("?") + 1]  # the sentence goes on after the question ("(Like your own code, …")
        return {"kind": "trust", "title": "Trust this folder?", "snippet": [_clip(q), _clip(path)] if path else [_clip(q)],
                "options": opts, "selected": sel}

    # 2. Tool permission ("Do you want to proceed?", "Do you want to make this edit to x?", …).
    q = next((l for l in reversed(head) if l.lower().startswith(("do you want to", "would you like to"))
              or "allow this connection?" in l.lower()), None)
    if q or (opts and "tab to amend" in low_region) or ("waiting for permission" in low_region and opts):
        q = q or "Do you want to proceed?"
        # "⚠ … will automatically block this request in 1:33": a countdown, not a stable detail.
        rest = [l for l in head if l != q and not l.startswith("⚠")]
        header = next((l for l in bottom[max(0, start - 15):] if HEADER_RE.match(l)), None)
        body = next((l for l in rest if l != header), "")
        title = header or "Permission"
        snippet = [_clip((header + ": " + body) if header and body else (header or body or title))] + [_clip(q)]
        return {"kind": "permission", "title": _clip(title, 60), "snippet": snippet, "options": opts, "selected": sel}

    # 3. Any other menu or question.
    if opts and (has_footer or len(opts) >= 2):
        head = [l for l in head if not ("☐" in l or "☒" in l or l.startswith("←"))] or head
        question = next((l for l in head if l.endswith("?")), head[0] if head else "Choose an option")
        return {"kind": "choice", "title": _clip(question, 60),
                "snippet": [_clip(question), _clip(" / ".join(opts[:4]), 120)], "options": opts, "selected": sel}
    if re.search(r"(?im)^\s*mcp server .+ requests your input\s*$", "\n".join(region)):
        return {"kind": "choice", "title": "MCP input", "snippet": [_clip(head[0] if head else "MCP input")],
                "options": opts, "selected": sel}

    # 4. Blocked without a recognised dialog.
    tail = [l for l in bottom if l and not _is_sep(l)][-2:]
    return {"kind": "other", "title": "Waiting for you", "snippet": [_clip(l) for l in tail], "options": opts, "selected": sel}


# ---------------------------------------------------------------------------------------------------------
# Screen → answerable dialog (PM popup). Same rules as Swift PMDialogParser: a Claude Code dialog sits at the bottom
# of the screen above an "Esc to cancel" / "Enter to select" footer.

DIALOG_FOOTERS = ("Esc to cancel", "Enter to confirm", "Enter to select")
DIALOG_SEP = "▔─━═▁"
OTHER_RE = re.compile(r"^(Type something|Other|Lainnya|Something else)", re.I)


def _dialog_sep(t):
    return len(t) >= 8 and t[0] in DIALOG_SEP and all(ch == t[0] for ch in t)


def parse_dialog(screen):
    """The Claude Code dialog at the bottom of a pane's screen, or None (no dialog: answered, or never there):

        {"kind": "permission" | "question", "tabs": [..], "title", "body": [..], "question",
         "options": [{"number", "label", "detail", "isOther"}], "cursor": option number under ❯, "multiSelect"}

    A tool permission ("Do you want to proceed?") is "permission"; AskUserQuestion and other menus are "question"."""
    lines = ANSI_RE.sub("", screen or "").replace("\r", "").split("\n")
    while lines and not lines[-1].strip():
        lines.pop()
    trimmed = [l.strip() for l in lines]
    bottom = max(0, len(trimmed) - 6)
    foot = next((i for i in range(len(trimmed) - 1, bottom - 1, -1)
                 if any(m in trimmed[i] for m in DIALOG_FOOTERS)), None)
    if foot is None:
        return None
    # Extra options below a rule (e.g. "Chat about this") have no question above them: retry from the rule above.
    end = foot
    for _ in range(3):
        d = _parse_region(lines, trimmed, end, trimmed[foot])
        if d:
            return d
        sep = next((i for i in range(end - 1, max(0, end - 45) - 1, -1) if _dialog_sep(trimmed[i])), None)
        if sep is None:
            break
        end = sep
    return None


def _parse_region(lines, trimmed, footer, footer_line):
    low = max(0, footer - 45)
    last = next((i for i in range(footer - 1, low - 1, -1) if OPTION_RE.match(trimmed[i])), None)
    if last is None:
        return None
    first = last
    i = last - 1
    while i >= low and not _dialog_sep(trimmed[i]):
        if OPTION_RE.match(trimmed[i]):
            first = i
        if trimmed[i].startswith("⏺"):
            break
        i -= 1
    start = next((j for j in range(first - 1, low - 1, -1) if _dialog_sep(trimmed[j])), low - 1) + 1
    tabs, head = [], []
    for l in trimmed[start:first]:
        if not l:
            continue
        if "☐" in l or "☒" in l or "✔ Submit" in l or l.startswith("←"):
            t = l.replace("←", "").replace("→", "")
            tabs = [x.strip() for x in re.split("[☐☒✔]", t) if x.strip() and x.strip() != "Submit"]
            continue
        head.append(l[1:].strip() if l.startswith("│") else l)   # question with a left bar "│ "
    opts, cursor, multi = [], 1, False
    for k in range(first, footer):
        raw, l = lines[k], trimmed[k]
        if _dialog_sep(l) or any(m in l for m in DIALOG_FOOTERS):
            break
        m = OPTION_RE.match(l)
        if m:
            label = m.group(3).strip()
            if label.startswith(("[ ]", "[✔]", "[x]", "☐", "☒")):
                multi = True
                label = label.lstrip("[]✔x ☐☒")
            if m.group(1):
                cursor = int(m.group(2))
            opts.append({"number": int(m.group(2)), "label": label, "detail": "", "isOther": bool(OTHER_RE.match(label))})
        elif l and opts and raw.startswith("  "):
            opts[-1]["detail"] += (" " if opts[-1]["detail"] else "") + l
    if not opts:
        return None
    if any(h.startswith(("Do you want to", "Would you like to")) for h in head) or "Tab to amend" in footer_line:
        q = next((h for h in reversed(head) if h.startswith(("Do you want", "Would you like"))), "Lanjutkan?")
        rest = [h for h in head if h != q]
        return {"kind": "permission", "tabs": [], "title": rest[0] if rest else None, "body": rest[1:7],
                "question": q, "options": opts, "cursor": cursor, "multiSelect": False}
    if not head:
        return None
    return {"kind": "question", "tabs": tabs if len(tabs) > 1 else [], "title": tabs[0] if len(tabs) == 1 else None,
            "body": [], "question": "\n".join(head), "options": opts, "cursor": cursor, "multiSelect": multi}


# ---------------------------------------------------------------------------------------------------------
# Sources (terminal backends that know which agent is blocked)


class Unsupported(object):
    """A backend that cannot tell which agent waits (tmux, Terminal.app, clipboard)."""
    kind = "unsupported"

    def __init__(self, name):
        self.name = name

    def problem(self):
        return ("deteksi agent belum didukung untuk backend %s (butuh herdr, yang tahu agent mana yang "
                "menunggu)" % self.name)

    def scan(self):
        return []

    def open_command(self, alert):
        return None


class HerdrSource(object):
    """herdr: `pane list` gives agent_status per pane; blocked panes are read with `pane read --source visible`."""
    kind = "herdr"

    def __init__(self, conf=None, runner=None):
        self.be = backends.HerdrBackend("-", conf or {})
        self.runner = runner or backends.run

    @property
    def dry(self):
        return self.runner is backends.run and backends.dry_run()

    def problem(self):
        if self.runner is not backends.run:
            return None
        if backends.dry_run():
            return "dry run: herdr tidak dipanggil"
        if not os.access(self.be.exe, os.X_OK):
            return "herdr tidak ditemukan di %s (atur terminal.herdrPath)" % self.be.exe
        return None

    def _c(self, args):
        return self.be._c(args)

    def _json(self, args):
        st, out, err = self.runner(self._c(args), 8)
        if st != 0:
            raise core.DeskError(backends.error_message(st, out, err, "herdr"))
        try:
            obj = json.loads(out)
        except ValueError:
            raise core.DeskError("herdr %s: keluaran tidak dikenal" % " ".join(args))
        return obj.get("result") if isinstance(obj, dict) and isinstance(obj.get("result"), dict) else {}

    def scan(self):
        panes = self._json(["pane", "list"]).get("panes") or []
        blocked = [p for p in panes if isinstance(p, dict) and p.get("agent_status") == "blocked" and p.get("pane_id")]
        if not blocked:
            return []
        names, wss, tabs = {}, {}, {}
        try:
            for a in self._json(["agent", "list"]).get("agents") or []:
                if isinstance(a, dict) and a.get("pane_id") and a.get("name"):
                    names[a["pane_id"]] = a["name"]
        except core.DeskError:
            pass
        try:
            for w in self._json(["workspace", "list"]).get("workspaces") or []:
                if isinstance(w, dict) and w.get("workspace_id"):
                    wss[w["workspace_id"]] = w.get("label") or w["workspace_id"]
        except core.DeskError:
            pass
        try:
            for t in self._json(["tab", "list"]).get("tabs") or []:
                if isinstance(t, dict) and t.get("tab_id"):
                    tabs[t["tab_id"]] = t.get("label") or t["tab_id"]
        except core.DeskError:
            pass
        out = []
        for p in blocked:
            pid = p["pane_id"]
            st, screen, _ = self.runner(self._c(["pane", "read", pid, "--source", "visible"]), 5)
            d = classify(screen if st == 0 else "")
            ws = p.get("workspace_id") or ""
            tab = p.get("tab_id") or ""
            out.append({
                "pane": pid,
                "agent": names.get(pid) or p.get("label") or p.get("terminal_title_stripped") or p.get("agent") or pid,
                "agentKind": p.get("agent") or "",
                "workspace": wss.get(ws, ws),
                "tab": tabs.get(tab, tab),
                "cwd": p.get("foreground_cwd") or p.get("cwd") or "",
                "kind": d["kind"], "title": d["title"], "snippet": d["snippet"],
            })
        return out

    def open_command(self, alert):
        return self._c(["agent", "focus", alert["pane"]])


def source(c=None, runner=None):
    if c is None:
        try:
            c = core.load_config()
        except core.DeskError:
            c = {}
    s = settings(c)
    t = c.get("terminal") if isinstance(c.get("terminal"), dict) else {}
    want = s["source"]
    if want == "auto":
        backend = core.eff(c)["backend"]
        if backend == "herdr":
            want = "herdr"
        else:
            h = backends.HerdrBackend("-", t)
            want = "herdr" if os.access(h.exe, os.X_OK) or shutil.which("herdr") else backend
    if want == "herdr":
        return HerdrSource(t, runner)
    return Unsupported(want)


# ---------------------------------------------------------------------------------------------------------
# State (agent-attention.json)


def state_path():
    return core.path("agent-attention.json")


def read_state():
    d = core.load_or(state_path(), {})
    if not isinstance(d, dict):
        d = {}
    alerts = d.get("alerts") if isinstance(d.get("alerts"), list) else []
    d["alerts"] = [a for a in alerts if isinstance(a, dict) and a.get("id") and a.get("pane")]
    return d


def alert_key(pane, kind):
    return "%s|%s" % (pane, kind)


def merge(prev, found, kinds=KINDS, now=None):
    """(alerts, fresh): the new alert list from the previous alerts and the blocked panes found now.

    - same (pane, kind) as before → same alert (id, since, dismissed kept), details refreshed
    - new (pane, kind) → new alert, listed in `fresh` (notify once)
    - pane gone or not blocked anymore → dropped (auto-clear)
    - kinds that are not watched are ignored
    """
    now = now or core.now_iso()
    old = {a.get("key") or alert_key(a.get("pane"), a.get("kind")): a for a in prev or []}
    alerts, fresh = [], []
    seen_keys = set()
    for f in found:
        if f.get("kind") not in kinds:
            continue
        key = alert_key(f["pane"], f["kind"])
        if key in seen_keys:
            continue
        seen_keys.add(key)
        a = dict(f)
        a["key"] = key
        o = old.get(key)
        if o:
            a["id"] = o["id"]
            a["since"] = o.get("since") or now
            a["dismissed"] = bool(o.get("dismissed"))
        else:
            a["id"] = uuid.uuid4().hex[:12]
            a["since"] = now
            a["dismissed"] = False
            fresh.append(a)
        a["seen"] = now
        alerts.append(a)
    return alerts, fresh


def _write_state(alerts, src, problem):
    st = {"version": 1, "updatedAt": core.now_iso(), "source": src, "problem": problem, "alerts": alerts}
    prev = core.load_or(state_path(), None)
    # Only rewrite when something other than the timestamps changed: watchers compare the file's mtime.
    def strip(d):
        if not isinstance(d, dict):
            return None
        return {"source": d.get("source"), "problem": d.get("problem"),
                "alerts": [{k: v for k, v in a.items() if k != "seen"} for a in d.get("alerts") or []
                           if isinstance(a, dict)]}
    if strip(prev) != strip(st):
        core.write_atomic(state_path(), st)
    return st


def notification(a):
    title = {"trust": "Agent asks: trust this folder?", "permission": "Agent needs permission",
             "choice": "Agent asks a question", "other": "Agent is waiting for you"}.get(a.get("kind"), "Agent needs you")
    where = " · ".join(x for x in (a.get("workspace"), a.get("tab")) if x)
    body = "%s%s" % (a.get("agent") or a.get("pane"), (" (%s)" % where) if where else "")
    snip = " ".join(a.get("snippet") or [])
    return title, (body + (" — " + snip if snip else ""))[:240]


def scan_once(c=None, runner=None, notify=True, os_level=True):
    """One detection pass: update agent-attention.json, notify new alerts. Returns {"state", "fresh"}."""
    if c is None:
        c = core.load_config()
    s = settings(c)
    if not s["enabled"]:
        with core.locked():
            st = _write_state([], "off", "deteksi agent dimatikan (agents.enabled = false)")
        return {"state": st, "fresh": []}
    src = source(c, runner)
    problem = src.problem()
    if getattr(src, "dry", False):
        # DESKWIDGETS_DRY_RUN: herdr is not called and the saved alerts stay as they are (UI tests seed them).
        st = read_state()
        st["problem"] = problem
        return {"state": st, "fresh": []}
    found, err = [], problem
    if not problem:
        try:
            found = src.scan()
        except core.DeskError as e:
            err = e.message
    with core.locked():
        prev = read_state()
        if err and not problem:
            # herdr hiccup: keep what we had instead of clearing every popup.
            alerts, fresh = prev["alerts"], []
        else:
            alerts, fresh = merge(prev["alerts"], found, s["kinds"])
        st = _write_state(alerts, src.kind, err)
    if notify and s["notify"]:
        for a in fresh[:3]:
            t, b = notification(a)
            backends.notify_os(t, b, os_level=os_level)
    return {"state": st, "fresh": fresh}


def _find(aid):
    st = read_state()
    a = next((x for x in st["alerts"] if x["id"] == aid or x["pane"] == aid), None)
    if not a:
        raise core.DeskError("tidak ada peringatan agent %r (lihat: deskctl agents)" % aid)
    return st, a


def dismiss(aid):
    with core.locked():
        st, a = _find(aid)
        a["dismissed"] = True
        core.write_atomic(state_path(), st)
    return a


def open_pane(aid, c=None):
    """Focus the pane of an alert (herdr agent focus). Returns (alert, error, command line)."""
    st, a = _find(aid)
    src = source(c)
    cmd = src.open_command(a)
    if cmd is None:
        return a, "backend ini tidak bisa membuka pane", ""
    line = cmd.describe()
    if backends.dry_run():
        backends._log_dry(cmd)
        return a, None, line
    status, out, err = backends.run(cmd, 8)
    return a, (None if status == 0 else backends.error_message(status, out, err, "herdr")), line


def public(st):
    """State for the web UI: open alerts first, with the command that opens the pane."""
    out = []
    for a in st.get("alerts") or []:
        a = dict(a)
        a["openCommand"] = "herdr agent focus %s" % a["pane"] if st.get("source") == "herdr" else ""
        out.append(a)
    return {"source": st.get("source"), "problem": st.get("problem"), "updatedAt": st.get("updatedAt"),
            "alerts": out, "settings": settings()}


def describe(a):
    where = "/".join(x for x in (a.get("workspace"), a.get("tab")) if x)
    return "%-10s %-22s %-18s %s%s" % (a.get("kind"), a.get("agent") or "-", where or "-", a.get("pane"),
                                       "  (abaikan)" if a.get("dismissed") else "")
