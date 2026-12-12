"""Shared data layer for deskctl and the web server.

Every file format here is a contract with the macOS app (Sources/*.swift): audit.json, notes/<date>.txt,
pm-messages.json, prompt-history.json, pm-hook-event.json, timer-command.json, calendar-queue/, config.json.
Both the CLI and the HTTP server call the functions in this module, so the semantics stay identical.

Functions that change data return a Result with the lines the CLI prints (out → stdout, err → stderr).
Errors raise DeskError; the CLI prints "deskctl: <message>" and exits with its code.
"""

import contextlib
import datetime
import json
import ntpath
import os
import posixpath
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zlib

# ---------------------------------------------------------------------------------------------------------
# Errors and results


class DeskError(Exception):
    """A user-facing error. `code` is the CLI exit status (2 = usage)."""

    def __init__(self, message, code=1):
        Exception.__init__(self, message)
        self.message = message
        self.code = code


class Result(object):
    def __init__(self):
        self.out = []
        self.err = []
        self.data = {}

    def say(self, line):
        self.out.append(line)

    def warn(self, line):
        self.err.append(line)

    def extend(self, other):
        self.out.extend(other.out)
        self.err.extend(other.err)

    def as_dict(self):
        d = dict(self.data)
        d["log"] = list(self.out)
        if self.err:
            d["warnings"] = list(self.err)
        return d


# ---------------------------------------------------------------------------------------------------------
# Paths


def platform_name(plat=None):
    """"darwin", "windows" or "linux" (anything else is treated like linux)."""
    p = plat or sys.platform
    if p == "darwin":
        return "darwin"
    if p.startswith("win") or p == "cygwin":
        return "windows"
    return "linux"


def default_data_dir(plat=None, env=None, home=None):
    """Data folder when DESKWIDGETS_HOME is not set.

    macOS: ~/Library/Application Support/DeskWidgets (unchanged, shared with the app)
    Linux: $XDG_DATA_HOME/deskwidgets or ~/.local/share/deskwidgets
    Windows: %APPDATA%\\DeskWidgets (fallback ~/AppData/Roaming/DeskWidgets)
    """
    env = os.environ if env is None else env
    home = home or os.path.expanduser("~")
    p = platform_name(plat)
    # Join with the separator of the target platform (not the host), so the result is the same
    # whichever OS computes it; on the host itself this is identical to os.path.join.
    if p == "darwin":
        return posixpath.join(home, "Library", "Application Support", "DeskWidgets")
    if p == "windows":
        base = env.get("APPDATA") or ntpath.join(home, "AppData", "Roaming")
        return ntpath.join(base, "DeskWidgets")
    base = env.get("XDG_DATA_HOME") or posixpath.join(home, ".local", "share")
    return posixpath.join(base, "deskwidgets")


def data_dir(plat=None, env=None, home=None):
    env = os.environ if env is None else env
    h = env.get("DESKWIDGETS_HOME")
    if h:
        return os.path.expanduser(h)
    return default_data_dir(plat, env, home)


def path(*parts):
    return os.path.join(data_dir(), *parts)


def ensure_dir():
    d = data_dir()
    os.makedirs(d, exist_ok=True)
    return d


# ---------------------------------------------------------------------------------------------------------
# Time


def now_iso():
    return datetime.datetime.now().astimezone().replace(microsecond=0).isoformat()


def utc_iso(dt=None):
    """ISO 8601 in UTC without fractions ("2026-12-01T06:00:00Z") — the format Swift's .iso8601 decodes."""
    dt = dt or datetime.datetime.now(datetime.timezone.utc)
    return dt.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(s):
    """ISO 8601 → aware datetime (local tz when naive); None when invalid. Accepts a trailing "Z"."""
    if not isinstance(s, str) or not s:
        return None
    t = s.strip()
    if t.endswith("Z") or t.endswith("z"):
        t = t[:-1] + "+00:00"
    # Python 3.9 fromisoformat does not accept fractions other than 3 or 6 digits.
    m = re.match(r"^(.*T\d\d:\d\d:\d\d)\.(\d+)(.*)$", t)
    if m:
        t = m.group(1) + "." + (m.group(2) + "000000")[:6] + m.group(3)
    try:
        dt = datetime.datetime.fromisoformat(t)
    except ValueError:
        return None
    return dt.astimezone() if dt.tzinfo else dt.astimezone()


def today_str():
    return datetime.datetime.now().strftime("%Y-%m-%d")


# ---------------------------------------------------------------------------------------------------------
# Files and locking

_tlock = threading.RLock()

try:  # POSIX
    import fcntl as _fcntl  # noqa: E402
except ImportError:  # Windows
    _fcntl = None
try:
    import msvcrt as _msvcrt  # noqa: E402
except ImportError:
    _msvcrt = None


@contextlib.contextmanager
def locked():
    """Serialize read-modify-write of data files between threads and between deskctl processes."""
    with _tlock:
        d = ensure_dir()
        fh = None
        try:
            fh = open(os.path.join(d, ".deskctl.lock"), "a+")
            if _fcntl is not None:
                _fcntl.flock(fh.fileno(), _fcntl.LOCK_EX)
            elif _msvcrt is not None:
                fh.seek(0)
                for _ in range(100):
                    try:
                        _msvcrt.locking(fh.fileno(), _msvcrt.LK_NBLCK, 1)
                        break
                    except OSError:
                        time.sleep(0.05)
        except OSError:
            pass
        try:
            yield
        finally:
            if fh is not None:
                try:
                    if _fcntl is not None:
                        _fcntl.flock(fh.fileno(), _fcntl.LOCK_UN)
                    elif _msvcrt is not None:
                        fh.seek(0)
                        _msvcrt.locking(fh.fileno(), _msvcrt.LK_UNLCK, 1)
                except OSError:
                    pass
                fh.close()


def _replace(tmp, dest):
    # Windows: os.replace fails while another process has the file open; retry briefly.
    for i in range(20):
        try:
            os.replace(tmp, dest)
            return
        except PermissionError:
            if i == 19:
                raise
            time.sleep(0.05)


def write_text_atomic(p, text, suffix=".txt"):
    d = os.path.dirname(p)
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".tmp-", suffix=suffix)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
            f.write(text)
        _replace(tmp, p)
    except BaseException:
        with contextlib.suppress(OSError):
            os.remove(tmp)
        raise


def write_atomic(p, obj):
    write_text_atomic(p, json.dumps(obj, ensure_ascii=False, indent=2) + "\n", suffix=".json")


def write_bytes_atomic(p, data):
    d = os.path.dirname(p)
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".tmp-", suffix=".bin")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        _replace(tmp, p)
    except BaseException:
        with contextlib.suppress(OSError):
            os.remove(tmp)
        raise


def load(p):
    with open(p, encoding="utf-8") as f:
        return json.load(f)


def load_or(p, default):
    try:
        return load(p)
    except (OSError, ValueError):
        return default


def read_note(p):
    """Note text with line endings normalised to "\\n" (other editors may write CRLF on Windows)."""
    t = read_text(p)
    return None if t is None else t.replace("\r\n", "\n")


def read_text(p):
    try:
        with open(p, encoding="utf-8", newline="") as f:
            return f.read()
    except FileNotFoundError:
        return None


# ---------------------------------------------------------------------------------------------------------
# Config (same rules as Sources/Config.swift)

WIDGETS = ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr", "emulator"]
NEW_WIDGETS = ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr"]
DEFAULT_TEMPLATES = [{"label": "Status?", "text": "Status?"}, {"label": "Mulai item ini", "text": "Mulai item ini"},
                     {"label": "Tandai selesai", "text": "Tandai selesai"}, {"label": "Buka PR", "text": "Buka PR"},
                     {"label": "Merge aja", "text": "merge aja"}]
DEFAULT_PREFIX = "[Widget Audit #{item}]"
# Profiles (config.json profile.name, native macOS app): developer keeps WIDGETS / widgets.enabled; the others use
# widgets.byProfile.<name> and never get the PM/AI widgets (prompt, pmDialog, herdr, emulator).
PROFILES = ("developer", "marketing", "design")
COMMON_WIDGETS = ["audit", "calendar", "schedule", "timer", "notes"]
EXTRA_WIDGETS = ["links", "kpi", "palette", "moodboard"]  # kept for compatibility; see profile_available
# One "profile tool" widget per profile (native macOS app, ProfileTools.swift). On by default in its own profile only,
# switched off through widgets.disabled like the island; never written to widgets.enabled / widgets.byProfile.
PROFILE_TOOLS = {"developer": "devtools", "marketing": "channels", "design": "designtools"}
PROFILE_DEFAULTS = {"marketing": ["audit", "calendar", "schedule", "timer", "notes", "links", "kpi"],
                    "design": ["audit", "timer", "notes", "palette", "moodboard"]}
BACKENDS = ("herdr", "tmux", "terminal", "clipboard")
# Widgets that are on by default in every profile, old and new configs alike (native macOS app). They are switched
# off by listing them in widgets.disabled; widgets.enabled (and the web UI, which rewrites it) never turns them off.
# ideas = Rencana Ide (ideas.json): a window widget in every profile, so old configs get it without a migration.
DEFAULT_ON_WIDGETS = ["island", "ideas"]


def config_path():
    return path("config.json")


def _exe(paths):
    return next((p for p in paths if os.access(p, os.X_OK)), None)


def detect_backend(plat=None):
    home = os.path.expanduser("~")
    p = platform_name(plat)
    if p == "windows":
        return "tmux" if shutil.which("wsl") and os.environ.get("DESKWIDGETS_WSL_TMUX") == "1" else "clipboard"
    if _exe([home + "/.local/bin/herdr", "/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"]):
        return "herdr"
    if _exe(["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]) or shutil.which("tmux"):
        return "tmux"
    return "terminal" if p == "darwin" else "clipboard"


def new_install_config():
    return {"version": 2, "repos": [], "terminal": {"backend": detect_backend(), "target": ""},
            "widgets": {"enabled": list(NEW_WIDGETS)}}


def load_config():
    p = config_path()
    try:
        c = load(p)
        if not isinstance(c, dict):
            raise ValueError
    except FileNotFoundError:
        ensure_dir()
        c = new_install_config()
        write_atomic(p, c)
    except Exception:
        raise DeskError("config.json tidak valid: %s" % p)
    c.setdefault("repos", [])
    return c


def save_config(c):
    write_atomic(config_path(), c)


def norm_widget(w):
    l = w.lower()
    if l in ("timeline", "jadwal", "schedule"):
        return "schedule"
    if l in ("pmdialog", "pm-dialog", "dialog"):
        return "pmDialog"
    if l in ("kalender", "calendar"):
        return "calendar"
    if l in ("catatan", "notes"):
        return "notes"
    if l in ("tugas", "tasks", "audit"):
        return "audit"
    if l in ("tautan", "link", "links"):
        return "links"
    if l in ("target", "kpi"):
        return "kpi"
    if l in ("palet", "palette"):
        return "palette"
    if l == "moodboard":
        return "moodboard"
    if l in ("island", "dynamic-island", "dynamicisland", "dynamic_island"):
        return "island"
    if l in ("ideas", "ide", "idea", "rencana-ide", "rencanaide", "rencana"):
        return "ideas"
    if l in ("devtools", "dev-tools", "alat-dev"):
        return "devtools"
    if l in ("designtools", "design-tools", "alat-desain", "alatdesain"):
        return "designtools"
    if l in ("channels", "kanal", "kanal-marketing", "marketing-channels"):
        return "channels"
    return w


def default_on_enabled(c, w):
    """A default-on widget (DEFAULT_ON_WIDGETS) is on unless it is listed in widgets.disabled."""
    ws = c.get("widgets") if isinstance(c.get("widgets"), dict) else {}
    off = ws.get("disabled") if isinstance(ws.get("disabled"), list) else []
    return w not in [norm_widget(x) for x in off if isinstance(x, str)]


def set_default_on(c, w, on):
    """Switch a default-on widget for every profile (widgets.disabled; other keys kept)."""
    ws = dict(c.get("widgets")) if isinstance(c.get("widgets"), dict) else {}
    off = [norm_widget(x) for x in ws.get("disabled", []) if isinstance(x, str)] if isinstance(ws.get("disabled"), list) else []
    off = [x for x in off if x != w] + ([] if on else [w])
    if off:
        ws["disabled"] = off
    else:
        ws.pop("disabled", None)
    c["widgets"] = ws


def norm_profile(name):
    """Profile name as stored in config ("desain" accepted); None when unknown."""
    l = str(name or "").strip().lower()
    if l in ("marketing", "pemasaran"):
        return "marketing"
    if l in ("design", "desain", "designer"):
        return "design"
    return "developer" if l == "developer" else None


def profile_name(c):
    p = c.get("profile") if isinstance(c.get("profile"), dict) else {}
    return norm_profile(p.get("name")) or "developer"


def profile_available(name):
    """Widgets that can be switched on in this profile (menu order)."""
    if name == "developer":
        return list(WIDGETS) + ["ideas", "devtools"]
    if name == "marketing":
        return COMMON_WIDGETS + ["links", "kpi", "palette", "ideas", "channels"]
    return COMMON_WIDGETS + ["palette", "moodboard", "links", "ideas", "designtools"]


def profile_widgets(c):
    """Listed widgets of the current profile (widgets.enabled / byProfile; same rules as Sources/Config.swift).
    Profile tool widgets and default-on widgets (Rencana Ide) are never part of this list, even when written into it
    by hand (see active_widgets)."""
    name = profile_name(c)
    tools = list(PROFILE_TOOLS.values()) + DEFAULT_ON_WIDGETS
    if name == "developer":
        return [x for x in eff(c)["widgets"] if x not in tools]
    w = c.get("widgets") if isinstance(c.get("widgets"), dict) else {}
    by = w.get("byProfile") if isinstance(w.get("byProfile"), dict) else {}
    ws = [norm_widget(x) for x in by[name] if isinstance(x, str)] if isinstance(by.get(name), list) else PROFILE_DEFAULTS[name]
    return [x for x in profile_available(name) if x in ws and x not in tools]


def active_widgets(c):
    """profile_widgets plus Rencana Ide and the profile's tool widget when they are on (widgets.disabled), in
    profile_available order (the tool comes last); developer keeps the order of widgets.enabled."""
    tool = PROFILE_TOOLS[profile_name(c)]
    return profile_widgets(c) + [w for w in ("ideas", tool) if default_on_enabled(c, w)]


def repos(c):
    # [{"owner","name","label"}] with owner filled (old repos without owner use "org").
    out = []
    for r in c.get("repos", []):
        if not isinstance(r, dict) or not str(r.get("name", "")).strip():
            continue
        name = str(r["name"]).strip()
        owner = str(r.get("owner") or c.get("org") or "").strip()
        if "/" in name:
            owner, name = name.split("/", 1)
        out.append({"owner": owner, "name": name, "label": str(r.get("label") or name).strip()})
    return out


def eff(c):
    # Effective values (same as the app): an old config without "version" = old install.
    legacy = "version" not in c
    t = c.get("terminal") if isinstance(c.get("terminal"), dict) else {}
    w = (c.get("widgets") or {}).get("enabled") if isinstance(c.get("widgets"), dict) else None
    p = c.get("prompt") if isinstance(c.get("prompt"), dict) else {}
    rs = repos(c)
    d = c.get("default") or (rs[0]["name"] if rs else "")
    for r in rs:
        if d.lower() in (r["name"].lower(), r["label"].lower()):
            d = r["name"]
    return {
        "legacy": legacy,
        "backend": (t.get("backend") or "herdr").lower(),
        "target": t.get("target") or "",
        "app": t.get("app") or "Terminal",
        # terminal.follow: "active" (default) = the Prompt widget sends to the PM session used last
        # (pm-sessions.json); "fixed" = always terminal.target. Answers to a popup/message go to its own pane.
        "follow": "fixed" if str(t.get("follow") or "").strip().lower() == "fixed" else "active",
        "widgets": [norm_widget(x) for x in w] if isinstance(w, list) else (list(WIDGETS) if legacy else list(NEW_WIDGETS)),
        "prefix": p.get("prefix", DEFAULT_PREFIX),
        "templates": p.get("templates") if isinstance(p.get("templates"), list) else DEFAULT_TEMPLATES,
        "calendar": ((c.get("calendar") or {}).get("name") or "Audit UI"),
        "repos": rs, "default": d,
        "pm": c.get("pm") if isinstance(c.get("pm"), dict) else {},
    }


def find_repo(c, s):
    rs = repos(c)
    l = s.lower()
    if "/" in l:
        return next((r for r in rs if (r["owner"] + "/" + r["name"]).lower() == l), None)
    return next((r for r in rs if r["label"].lower() == l), None) or next((r for r in rs if r["name"].lower() == l), None)


def resolve_repo(c, s):
    r = find_repo(c, s)
    if not r:
        return s
    dup = sum(1 for x in repos(c) if x["name"].lower() == r["name"].lower()) > 1
    return (r["owner"] + "/" + r["name"]) if dup else r["name"]


def normalize_pr(s, c=None):
    # "#809" -> "<default>#809"; "app#809" -> repo name; "org/repo#5" kept; URLs and other text untouched.
    c = c if c is not None else load_config()
    default = eff(c)["default"]

    def sub(m):
        repo = resolve_repo(c, m.group(1)) if m.group(1) else default
        return ("%s#%s" % (repo, m.group(2))) if repo else ("#" + m.group(2))
    return re.sub(r"(?<![\w/])(?:([A-Za-z][\w.-]*(?:/[\w.-]+)?)#|#)(\d{1,7})\b", sub, s)


def pr_url(c, key):
    # "<repo>#<n>" -> GitHub PR URL (owner from the per-repo config).
    if "#" not in key:
        return None
    repo, n = key.rsplit("#", 1)
    default = eff(c)["default"]
    r = find_repo(c, repo) if repo else (find_repo(c, default) if default else None)
    if r:
        return "https://github.com/%s/%s/pull/%s" % (r["owner"], r["name"], n)
    if "/" in repo:
        return "https://github.com/%s/pull/%s" % (repo, n)
    return ("https://github.com/%s/%s/pull/%s" % (c["org"], repo, n)) if c.get("org") and repo else None


def pr_keys(text, c):
    """PR references in free text → keys "<repo>#<n>" (port of AuditDetail.prNumbers)."""
    if not text:
        return []
    out = []

    def add(k):
        if k not in out:
            out.append(k)
    consumed = []
    for m in re.finditer(r"github\.com/([^/\s]+)/([^/\s]+)/pull/(\d{1,7})", text):
        full = "%s/%s" % (m.group(1), m.group(2))
        repo = resolve_repo(c, full) if find_repo(c, full) else full
        add("%s#%s" % (repo, m.group(3)))
        consumed.append(m.span())
    default = eff(c)["default"]
    for m in re.finditer(r"(?:([A-Za-z][A-Za-z0-9_.-]*(?:/[A-Za-z0-9_.-]+)?)#|#|\b)(\d{1,7})\b", text):
        a, b = m.span()
        if any(a < y and x < b for x, y in consumed):
            continue
        repo = resolve_repo(c, m.group(1)) if m.group(1) else default
        add("%s#%s" % (repo, m.group(2)))
    return out


def pr_chip(c, key):
    if "#" in key:
        repo, n = key.rsplit("#", 1)
    else:
        repo, n = eff(c)["default"], key
    r = find_repo(c, repo) if repo else None
    label = ("%s #%s" % (r["label"] if r else repo, n)) if repo else "#" + n
    url = pr_url(c, "%s#%s" % (repo, n)) if repo else None
    return {"key": key, "label": label, "url": url}


# ---------------------------------------------------------------------------------------------------------
# Timer (timer-command.json is read by the macOS app; timer-state.json is the shared state for the web UI)

TIMER_DEFAULT_SEC = 25 * 60


def _num(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return float(v)
    if isinstance(v, str):
        try:
            return float(v)
        except ValueError:
            return None
    return None


def timer_state():
    """Current timer state, with the remaining time computed for "now"."""
    s = load_or(path("timer-state.json"), {})
    if not isinstance(s, dict):
        s = {}
    total = _num(s.get("totalSec")) or TIMER_DEFAULT_SEC
    state = s.get("state") if s.get("state") in ("running", "paused", "idle") else "idle"
    remaining = _num(s.get("remainingSec"))
    remaining = total if remaining is None else remaining
    ends = parse_iso(s.get("endsAt")) if state == "running" else None
    finished = False
    if state == "running" and ends:
        remaining = max(0.0, (ends - datetime.datetime.now().astimezone()).total_seconds())
        if remaining <= 0:
            state, finished = "finished", True
    return {"state": state, "totalSec": total, "remainingSec": remaining, "label": s.get("label") or None,
            "endsAt": s.get("endsAt") if state == "running" else None, "finished": finished,
            "seq": s.get("seq"), "updatedAt": s.get("updatedAt")}


def _apply_timer(cur, action, minutes, label):
    now = datetime.datetime.now().astimezone()
    total = cur["totalSec"]
    remaining = cur["remainingSec"]
    state = cur["state"]
    lab = cur["label"]
    m = _num(minutes)
    if action == "reset":
        state = "idle"
        remaining = total
        if m and m > 0:
            total = remaining = min(m, 600) * 60
        lab = None
    elif action == "pause":
        if state == "running":
            state = "paused"
    else:  # start
        if m and m > 0:
            total = remaining = min(m, 600) * 60
        lab = label or None
        if remaining <= 0 or state == "finished":
            remaining = total
        state = "running"
    st = {"state": state, "totalSec": total, "remainingSec": round(remaining, 3), "label": lab,
          "updatedAt": now_iso()}
    if state == "running":
        st["endsAt"] = (now + datetime.timedelta(seconds=remaining)).isoformat()
    return st


def timer_command(action, minutes="", label=""):
    """Same file as before (timer-command.json for the macOS app) + timer-state.json for the web UI."""
    if action not in ("start", "pause", "reset"):
        raise DeskError("aksi timer tidak dikenal: %s" % action, 2)
    with locked():
        cmd = {"seq": int(time.time() * 1000), "action": action}
        if minutes not in ("", None):
            ms = str(minutes)
            try:
                cmd["minutes"] = float(ms) if "." in ms else int(ms)
            except ValueError:
                raise DeskError("menit harus angka", 2)
        if label:
            cmd["label"] = label
        write_atomic(path("timer-command.json"), cmd)
        st = _apply_timer(timer_state(), action, cmd.get("minutes"), label)
        st["seq"] = cmd["seq"]
        write_atomic(path("timer-state.json"), st)
    return timer_state()


# ---------------------------------------------------------------------------------------------------------
# Calendar / schedule
#
# macOS: commands go to calendar-queue/ and the app writes them to Calendar (EventKit), as before.
# Every command is also applied to schedule.json, the local schedule that the web UI shows on every OS.


def _schedule_load():
    d = load_or(path("schedule.json"), {})
    ev = d.get("events") if isinstance(d, dict) else None
    return [e for e in ev if isinstance(e, dict) and e.get("key")] if isinstance(ev, list) else []


def _schedule_save(events):
    limit = datetime.datetime.now().astimezone() - datetime.timedelta(days=45)
    keep = [e for e in events if (parse_iso(e.get("end")) or parse_iso(e.get("start")) or limit) >= limit]
    keep.sort(key=lambda e: e.get("start") or "")
    write_atomic(path("schedule.json"), {"events": keep})


def schedule_apply(cmd):
    """Apply one calendar command to schedule.json; returns a result dict like the app's."""
    op = str(cmd.get("op") or "").lower()
    key = cmd.get("key")
    with locked():
        events = _schedule_load()
        cur = next((e for e in events if e.get("key") == key), None) if key else None
        if op == "add":
            title = cmd.get("title")
            if not title:
                return {"ok": False, "error": "title kosong"}
            if cur and cmd.get("ifMissing"):
                return {"ok": True, "op": "add", "key": key, "note": "acara sudah ada, dibiarkan"}
            start = parse_iso(cmd.get("start")) or datetime.datetime.now().astimezone()
            end = parse_iso(cmd.get("end"))
            if end:
                end = max(end, start + datetime.timedelta(minutes=1))
            else:
                end = start + datetime.timedelta(minutes=max(1.0, _num(cmd.get("minutes")) or 30))
            if not key:
                key = "sched-" + uuid.uuid4().hex[:10]
            ev = cur if cur is not None else {"key": key}
            ev.update({"title": title, "kind": str(cmd.get("kind") or "audit").lower(),
                       "start": start.replace(microsecond=0).isoformat(), "end": end.replace(microsecond=0).isoformat()})
            if isinstance(cmd.get("notes"), str):
                ev["notes"] = cmd["notes"]
            if cur is None:
                events.append(ev)
            _schedule_save(events)
            return {"ok": True, "op": "add", "key": key}
        if op == "get":
            if not cur:
                return {"ok": False, "error": "acara untuk key '%s' tidak ditemukan" % (key or "")}
            return {"ok": True, "op": "get", "key": key, "title": cur.get("title", ""),
                    "start": cur.get("start"), "end": cur.get("end")}
        if op in ("end", "delete"):
            if not cur:
                return {"ok": False, "error": "acara untuk key '%s' tidak ditemukan" % (key or "")}
            if op == "delete":
                events = [e for e in events if e is not cur]
            else:
                start = parse_iso(cur.get("start")) or datetime.datetime.now().astimezone()
                end = parse_iso(cmd.get("end")) or datetime.datetime.now().astimezone()
                cur["end"] = max(end, start + datetime.timedelta(minutes=1)).replace(microsecond=0).isoformat()
            _schedule_save(events)
            return {"ok": True, "op": op, "key": key}
        return {"ok": False, "error": "op tidak dikenal: %s" % op}


def schedule_events(day=None):
    """Events of one day (YYYY-MM-DD, default today) from schedule.json, sorted by start."""
    day = day or today_str()
    out = []
    for e in _schedule_load():
        s, en = parse_iso(e.get("start")), parse_iso(e.get("end"))
        if not s:
            continue
        en = en or s
        lo = s.astimezone().replace(tzinfo=None)
        hi = en.astimezone().replace(tzinfo=None)
        day0 = datetime.datetime.strptime(day, "%Y-%m-%d")
        day1 = day0 + datetime.timedelta(days=1)
        if lo < day1 and hi >= day0:
            out.append(dict(e))
    out.sort(key=lambda e: parse_iso(e["start"]))
    return out


def _app_running():
    if platform_name() != "darwin" or not shutil.which("pgrep"):
        return False
    try:
        return subprocess.run(["pgrep", "-x", "DeskWidgets"], stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=5).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def cal_cmd(cmd, res, wait=True):
    """Send a calendar command: local schedule.json always; on macOS also to the app (Calendar via EventKit).

    `wait`: wait for the app's answer (max DESKWIDGETS_CAL_WAIT seconds, default 8) like the old deskctl.
    """
    local = schedule_apply(dict(cmd))
    if platform_name() != "darwin":
        if local.get("ok"):
            msg = "jadwal: %s ok" % local.get("op")
            if local.get("key"):
                msg += " key=%s" % local["key"]
            if local.get("op") == "get":
                msg += " %s - %s %s" % (local.get("start"), local.get("end"), local.get("title"))
            if local.get("note"):
                msg += " (%s)" % local["note"]
            res.say(msg)
        else:
            res.warn("jadwal: GAGAL - %s" % local.get("error"))
        return
    q, r = path("calendar-queue"), path("calendar-results")
    os.makedirs(q, exist_ok=True)
    os.makedirs(r, exist_ok=True)
    import random
    name = "%d-%d-%d.json" % (int(time.time()), os.getpid(), random.randint(0, 32767))
    write_text_atomic(os.path.join(q, name), json.dumps(cmd, ensure_ascii=False) + "\n", suffix=".tmp")
    if not _app_running():
        res.warn("deskctl: Desk Widgets tidak berjalan; perintah kalender diantrikan dan dijalankan saat app dibuka.")
        return
    if not wait:
        return
    try:
        limit = float(os.environ.get("DESKWIDGETS_CAL_WAIT", "8"))
    except ValueError:
        limit = 8.0
    rp = os.path.join(r, name)
    for _ in range(int(limit * 5)):
        if os.path.isfile(rp):
            try:
                rr = load(rp)
                if rr.get("ok"):
                    msg = "kalender: %s ok" % rr.get("op")
                    if rr.get("calendar"):
                        msg += " (%s / %s)" % (rr.get("calendar"), rr.get("source"))
                    if rr.get("key"):
                        msg += " key=%s" % rr["key"]
                    if rr.get("op") == "get":
                        msg += " %s - %s %s" % (rr.get("start"), rr.get("end"), rr.get("title"))
                    res.say(msg)
                    if rr.get("note"):
                        res.say("kalender: " + rr["note"])
                else:
                    res.warn("kalender: GAGAL - %s" % rr.get("error"))
            except (OSError, ValueError, AttributeError):
                pass
            with contextlib.suppress(OSError):
                os.remove(rp)
            return
        time.sleep(0.2)
    res.warn("deskctl: belum ada jawaban dari app untuk perintah kalender (%s)." % name)


def schedule_add(title, hm, minutes, res=None, wait=True):
    res = res or Result()
    if not re.fullmatch(r"[0-9]{1,2}[:.][0-9]{2}", hm or "") or not re.fullmatch(r"[0-9]+", str(minutes)):
        raise DeskError("pakai: deskctl schedule \"<judul>\" <HH:MM> <menit>", 2)
    h, m = map(int, hm.replace(".", ":").split(":"))
    if h > 23 or m > 59:
        raise DeskError("jam tidak valid: %s" % hm, 2)
    start = datetime.datetime.now().astimezone().replace(hour=h, minute=m, second=0, microsecond=0)
    key = "sched-" + start.strftime("%Y%m%d-%H%M") + "-" + str(abs(hash(title)) % 100000)
    cmd = {"op": "add", "key": key, "title": title, "start": start.isoformat(), "minutes": int(minutes)}
    cal_cmd(cmd, res, wait)
    res.data["key"] = key
    return res


# ---------------------------------------------------------------------------------------------------------
# Audit (audit.json)

STATUSES = ["belum", "berjalan", "menunggu-pr", "review", "revisi", "hold", "selesai", "dibatalkan"]
# menunggu-pr: code finished, PR not opened yet (review = PR is open). hold: paused for now (not cancelled);
# holdFrom keeps the status to go back to with `audit resume`.
HOLD_FIELDS = ("holdFrom", "holdReason", "heldAt", "holdTimerSec")


# Each profile has its own task list, same format as audit.json (Sources/AuditWidget.swift AuditStore.fileURL):
# developer = audit.json (the PM's audit), marketing = tasks-marketing.json, design = tasks-design.json.
# TASKS_PROFILE picks the file for the audit_* functions below (None = developer); `deskctl audit/task --profile`.
TASKS_PROFILE = None


def tasks_file(profile=None):
    prof = norm_profile(profile) or "developer"
    return "audit.json" if prof == "developer" else "tasks-%s.json" % prof


def audit_path(profile=None):
    return path(tasks_file(profile or TASKS_PROFILE))


def _cal_key(key):
    """Calendar event key of a task: another profile's list has its own ids, so its keys get a prefix
    ("marketing-audit-1") and never touch the developer's audit-1."""
    f = tasks_file(TASKS_PROFILE)
    return key if f == "audit.json" else "%s-%s" % (f[len("tasks-"):-len(".json")], key)


def _audit_name():
    return os.path.basename(audit_path())


@contextlib.contextmanager
def tasks_profile(profile):
    """Run audit_* on the task list of `profile` (developer/marketing/design)."""
    global TASKS_PROFILE
    old, TASKS_PROFILE = TASKS_PROFILE, norm_profile(profile) or "developer"
    try:
        yield
    finally:
        TASKS_PROFILE = old


def add_history(it, kind, note="", **extra):
    h = it.get("history")
    if not isinstance(h, list):
        h = []
    e = {"at": now_iso(), "kind": kind}
    if note:
        e["note"] = note
    e.update({k: v for k, v in extra.items() if v not in (None, "")})
    # The PM session (pane) that changed the task, so a question about it can go back there.
    for k, v in origin_tag().items():
        e.setdefault(k, v)
    h.append(e)
    it["history"] = h
    set_owner(it)


# The task owner = the PM session (pane) that changed the task last, stored in item["owner"]. A prompt that
# carries the task's id goes back to that pane (route(item=…); Sources/PMSessions.swift TaskOwners).
OWNER_KEYS = ("pane", "paneBackend", "tab", "tabId", "workspaceId", "at")


def owner_tag(env=None, c=None):
    """The "owner" record of the PM session running this command; None outside herdr/tmux and for agent
    sessions (DESKWIDGETS_ROLE other than pm, or a herdr workspace not in pm.workspaces)."""
    o = origin_from_env(env)
    if not o:
        return None
    env = os.environ if env is None else env
    role = str(env.get("DESKWIDGETS_ROLE") or "").strip().lower()
    if role and role != "pm":
        return None
    if c is None:
        try:
            c = load_config()
        except DeskError:
            c = {}
    t = {"pane": o["pane"], "paneBackend": o["backend"], "at": now_iso()}
    t.update({k: o[k] for k in ("tabId", "workspaceId") if o.get(k)})
    tab = ""
    if o["backend"] == "tmux":
        tab = _tmux_label(o["pane"], c)
    else:
        lay = herdr_layout(c)
        if lay:
            tid = lay["panes"].get(o["pane"]) or o.get("tabId") or ""
            wid = o.get("workspaceId") or o["pane"].split(":")[0]
            rules = pm_rules(c)
            if not pm_workspace_ok(lay["workspaces"].get(wid, ""), rules) and not _herdr_pm_tab(o, rules, c, lay):
                return None
            tab = lay["tabs"].get(tid, "")
    tab = tab or _known_tab(o)
    if tab:
        t["tab"] = tab
    return t


def set_owner(it):
    t = owner_tag()
    if t:
        it["owner"] = t


def task_owner(it):
    """{"backend","pane","tab"} of the PM session that owns the task, or None. Tasks written before "owner"
    existed: the newest history entry that carries a pane."""
    if not isinstance(it, dict):
        return None
    h = it.get("history") if isinstance(it.get("history"), list) else []
    for d in [it.get("owner")] + list(reversed(h)):
        o = hook_origin(d)
        if o and o["backend"] in ROUTE_BACKENDS:
            return o
    return None


def item_owner(iid, profile=None):
    """task_owner() of task `iid` in the task list of `profile` (default: the current one); None when there is no
    such task."""
    iid = str(iid or "").lstrip("#")
    if not iid:
        return None
    return task_owner(next((i for i in audit_read(profile)["items"] if str(i.get("id")) == iid), None))


def _audit_load(missing_ok=False):
    """The current task list; `missing_ok`: a missing audit.json is an empty list (audit add creates the file)."""
    p = audit_path()
    if not os.path.exists(p):
        if tasks_file(TASKS_PROFILE) != "audit.json":
            return {"title": "Tugas", "items": []}      # a profile's own list starts empty
        if missing_ok:
            return {"title": "Audit UI", "items": []}
        raise DeskError("audit.json belum ada (tambah tugas pertama: deskctl audit add …, atau deskctl audit init <file.json>)", 2)
    try:
        d = load(p)
    except ValueError:
        raise DeskError("%s tidak valid: %s" % (_audit_name(), p))
    if not isinstance(d, dict):
        raise DeskError("%s tidak valid: %s" % (_audit_name(), p))
    return d


def _find(data, iid):
    for it in data.get("items", []):
        if str(it.get("id")) == str(iid):
            return it
    raise DeskError("tugas id %r tidak ada di %s" % (str(iid), _audit_name()))


def _save_audit(d):
    d["updatedAt"] = now_iso()
    write_atomic(audit_path(), d)


def _open_event_key(it, iid, status):
    """Calendar key of the event still open for a task in `status` (berjalan/revisi), else None.

    After `audit resume` the open event has its own key (calKey); otherwise audit-<id> / revisi-<id>-<n>.
    """
    if status not in ("berjalan", "revisi"):
        return None
    if it.get("calKey"):
        return it["calKey"]
    if status == "berjalan":
        return _cal_key("audit-%s" % iid)
    return _cal_key("revisi-%s-%d" % (iid, int(it.get("revisions") or 0)))


def _leave_status(it, iid, status):
    """Clear hold/resume bookkeeping when a task changes status; returns the open event key to end."""
    key = _open_event_key(it, iid, status)
    it.pop("calKey", None)
    for k in HOLD_FIELDS:
        it.pop(k, None)
    return key


def _item_timer_labels(it):
    t = "#%s %s" % (it.get("id"), it.get("task", ""))
    return (t, "Revisi " + t)


def _item_timer(it):
    """Timer state when the shared timer currently belongs to this task (by label), else None."""
    st = timer_state()
    if st.get("label") in _item_timer_labels(it) and st.get("state") in ("running", "paused", "finished"):
        return st
    return None


def audit_read(profile=None):
    """audit.json (or the list of `profile`) for display: {title, updatedAt, items, exists}; never raises for a
    missing file."""
    p = audit_path(profile)
    if not os.path.exists(p):
        return {"exists": False, "title": "Audit UI", "items": []}
    try:
        d = load(p)
        if not isinstance(d, dict):
            raise ValueError
    except (OSError, ValueError):
        return {"exists": True, "error": "%s tidak valid" % os.path.basename(p), "title": "Audit UI", "items": []}
    items = [i for i in d.get("items", []) if isinstance(i, dict)]
    return {"exists": True, "title": d.get("title") or "Audit UI", "updatedAt": d.get("updatedAt"), "items": items}


def audit_init(src):
    res = Result()
    try:
        data = load(src)
    except (OSError, ValueError) as e:
        raise DeskError("tidak bisa membaca %s: %s" % (src, e))
    if not isinstance(data, dict) or not isinstance(data.get("items"), list):
        raise DeskError("JSON harus berbentuk {\"title\":..., \"items\":[...]}")
    data.setdefault("updatedAt", now_iso())
    with locked():
        write_atomic(audit_path(), data)
    done = sum(1 for i in data["items"] if i.get("status") == "selesai")
    res.say("%s dimuat: %d tugas, %d selesai" % (_audit_name(), len(data["items"]), done))
    return res


def audit_list():
    res = Result()
    d = _audit_load(missing_ok=True)
    res.say(d.get("title", "Audit UI"))
    for i in d.get("items", []):
        st = i.get("status", "belum")
        n = int(i.get("revisions") or 0)
        if n > 1 or (n == 1 and st != "revisi"):
            st += " \u21bb%d" % n
        res.say("%-4s %-11s %-7s %-6s %s" % (i.get("id"), st, i.get("priority", ""), i.get("estimateMin", ""), i.get("task", "")))
    return res


def parse_estimate(est):
    e = str(est).strip().lower()
    m = re.fullmatch(r"(?:(\d+)\s*j)?\s*(?:(\d+)\s*m?)?", e)
    if not e or not m or not (m.group(1) or m.group(2)):
        raise DeskError("estimasi harus menit, mis. 90, 90m, 2j, 1j30 (bukan %r)" % str(est))
    minutes = int(m.group(1) or 0) * 60 + int(m.group(2) or 0)
    if minutes <= 0:
        raise DeskError("estimasi harus lebih dari 0 menit")
    return minutes


def audit_add(area, task, prio, est, note=""):
    res = Result()
    if not area or not task:
        raise DeskError("pakai: deskctl audit add \"<area>\" \"<tugas>\" <Tinggi|Sedang|Rendah> <estimasi menit> [catatan]", 2)
    p = str(prio).strip().capitalize()
    if p not in ("Tinggi", "Sedang", "Rendah"):
        raise DeskError("prioritas harus Tinggi, Sedang, atau Rendah (bukan %r)" % str(prio))
    minutes = parse_estimate(est)
    with locked():
        d = _audit_load(missing_ok=True)
        items = d.setdefault("items", [])
        nums = [int(str(i.get("id"))) for i in items if str(i.get("id", "")).isdigit()]
        iid = str(max(nums) + 1 if nums else len(items) + 1)
        it = {"id": iid, "area": area, "task": task, "scale": "", "priority": p, "status": "belum",
              "estimateMin": minutes, "createdAt": now_iso()}
        if note:
            it["note"] = note
        set_owner(it)
        items.append(it)
        _save_audit(d)
    res.say("audit #%s ditambahkan: %s (%s, estimasi %d menit)" % (iid, task, p, minutes))
    _audit_log(it, "Ditambahkan", "%s, %s" % (p, "%d menit" % minutes))
    res.data["item"] = it
    return res


def audit_start(iid, wait=True):
    res = Result()
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        _leave_status(it, iid, it.get("status"))
        it["status"] = "berjalan"
        it["startedAt"] = now_iso()
        it.pop("finishedAt", None)
        it.setdefault("createdAt", it["startedAt"])
        add_history(it, "mulai")
        _save_audit(d)
    est = int(float(it.get("estimateMin") or 30))
    label = "#%s %s" % (it.get("id"), it.get("task", ""))
    res.say("audit #%s: berjalan (estimasi %s menit)" % (iid, est))
    _audit_log(it, "Berjalan")
    timer_command("start", str(est), label)
    res.say("timer: %s menit, label \"%s\"" % (est, label))
    cal_cmd({"op": "add", "key": _cal_key("audit-" + str(iid)), "title": "[Audit] " + label, "start": it["startedAt"],
             "minutes": est}, res, wait)
    res.data["item"] = it
    return res


def audit_review(iid, pr="", wait=True):
    res = Result()
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        prev = it.get("status")
        own_timer = prev in ("hold", "menunggu-pr") and _item_timer(it)
        end_key = _leave_status(it, iid, prev)
        it["status"] = "review"
        if pr:
            it["pr"] = normalize_pr(pr)
        add_history(it, "review", ("PR %s" % it["pr"]) if it.get("pr") else "")
        n = sum(1 for h in it["history"] if h.get("kind") == "review")
        _save_audit(d)
    res.say("audit #%s: review%s" % (iid, (" (PR %s)" % it["pr"]) if it.get("pr") else ""))
    _audit_log(it, "Review", it.get("pr", ""))
    # From hold / menunggu-pr the timer may belong to another task by now: reset only our own.
    if prev not in ("hold", "menunggu-pr") or own_timer:
        timer_command("reset")
        res.say("timer: reset")
    title = "[Review] #%s %s" % (it.get("id"), it.get("task", ""))
    if it.get("pr"):
        title += " \u00b7 PR %s" % it["pr"]
    if end_key:
        cal_cmd({"op": "end", "key": end_key}, res, wait)
    cal_cmd({"op": "add", "kind": "review", "key": _cal_key("review-%s-%d" % (iid, n)), "title": title, "start": now_iso(),
             "minutes": 15}, res, wait)
    res.data["item"] = it
    return res


def audit_revise(iid, note, minutes=30, wait=True):
    res = Result()
    if not note:
        raise DeskError("pakai: deskctl audit revise <id> \"<catatan singkat>\" [menit]", 2)
    if not re.fullmatch(r"[0-9]+", str(minutes)):
        raise DeskError("menit harus angka", 2)
    mins = int(minutes)
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        end_key = _leave_status(it, iid, it.get("status"))
        it["status"] = "revisi"
        it["revisions"] = n = int(it.get("revisions") or 0) + 1
        it["revisionStartedAt"] = now_iso()
        it["revisionMin"] = mins
        it.pop("finishedAt", None)
        add_history(it, "revisi", note)
        _save_audit(d)
    res.say("audit #%s: revisi ke-%d (%s)" % (iid, n, note))
    _audit_log(it, "Revisi ke-%d" % n, note)
    label = "Revisi #%s %s" % (it.get("id"), it.get("task", ""))
    timer_command("start", str(mins), label)
    res.say("timer: %d menit, label \"%s\"" % (mins, label))
    if end_key:
        cal_cmd({"op": "end", "key": end_key}, res, wait)
    cal_cmd({"op": "add", "kind": "revisi", "key": _cal_key("revisi-%s-%d" % (iid, n)),
             "title": "[Revisi] #%s %s" % (it.get("id"), it.get("task", "")),
             "notes": note, "start": it["revisionStartedAt"], "minutes": mins}, res, wait)
    res.data["item"] = it
    return res


def audit_done(iid, pr="", wait=True):
    res = Result()
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        prev = it.get("status")
        own_timer = prev in ("hold", "menunggu-pr") and _item_timer(it)
        end_key = _leave_status(it, iid, prev)
        it["status"] = "selesai"
        it["finishedAt"] = now_iso()
        if pr:
            it["pr"] = normalize_pr(pr)
        add_history(it, "selesai", ("PR %s" % it["pr"]) if it.get("pr") else "")
        _save_audit(d)
    res.say("audit #%s: selesai%s" % (iid, (" (PR %s)" % it["pr"]) if it.get("pr") else ""))
    _audit_log(it, "Selesai", it.get("pr", ""))
    if prev not in ("hold", "menunggu-pr") or own_timer:
        timer_command("reset")
        res.say("timer: reset")
    # Only the event still open (berjalan/revisi) ends now; after review, menunggu-pr or hold it already ended.
    if end_key:
        cal_cmd({"op": "end", "key": end_key}, res, wait)
    res.data["item"] = it
    return res


def audit_cancel(iid, reason, wait=True):
    res = Result()
    if not reason:
        raise DeskError("pakai: deskctl audit cancel <id> \"<alasan>\"", 2)
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        prev = it.get("status", "belum")
        if prev == "dibatalkan":
            raise DeskError("tugas #%s sudah dibatalkan" % iid)
        own_timer = prev == "hold" and _item_timer(it)
        end_key = _leave_status(it, iid, prev)
        it["status"] = "dibatalkan"
        it["cancelledAt"] = now_iso()
        add_history(it, "batal", reason)
        _save_audit(d)
    res.say("audit #%s: dibatalkan (%s)" % (iid, reason))
    _audit_log(it, "Batal", reason)
    if prev in ("berjalan", "revisi") or own_timer:
        timer_command("reset")
        res.say("timer: reset")
    if end_key:
        cal_cmd({"op": "end", "key": end_key}, res, wait)
    res.data["item"] = it
    return res


def audit_waitpr(iid, note="", wait=True):
    """Code finished but the PR is not opened yet (`review` = PR open). Ends the open event, resets the timer."""
    res = Result()
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        prev = it.get("status", "belum")
        if prev in ("selesai", "dibatalkan"):
            raise DeskError("tugas #%s sudah %s" % (iid, prev))
        own_timer = prev in ("berjalan", "revisi") or (prev == "hold" and _item_timer(it))
        end_key = _leave_status(it, iid, prev)
        it["status"] = "menunggu-pr"
        it["waitPrAt"] = now_iso()
        it.pop("finishedAt", None)
        add_history(it, "menunggu-pr", note)
        _save_audit(d)
    res.say("audit #%s: menunggu PR%s" % (iid, (" (%s)" % note) if note else ""))
    _audit_log(it, "Menunggu PR", note)
    if own_timer:
        timer_command("reset")
        res.say("timer: reset")
    if end_key:
        cal_cmd({"op": "end", "key": end_key}, res, wait)
    res.data["item"] = it
    return res


def audit_hold(iid, reason="", wait=True):
    """Pause a task (not cancelled): remembers the status to go back to, pauses its timer, ends today's event."""
    res = Result()
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        prev = it.get("status", "belum")
        if prev == "hold":
            raise DeskError("tugas #%s sudah hold (pakai: deskctl audit resume %s)" % (iid, iid))
        if prev in ("selesai", "dibatalkan"):
            raise DeskError("tugas #%s sudah %s" % (iid, prev))
        tst = _item_timer(it) if prev in ("berjalan", "revisi") else None
        end_key = _leave_status(it, iid, prev)
        it["status"] = "hold"
        it["holdFrom"] = prev
        it["heldAt"] = now_iso()
        if reason:
            it["holdReason"] = reason
        if tst:
            it["holdTimerSec"] = int(round(tst["remainingSec"]))
        add_history(it, "hold", reason, **{"from": prev})
        _save_audit(d)
    res.say("audit #%s: hold (dari %s)%s" % (iid, prev, (": " + reason) if reason else ""))
    _audit_log(it, "Hold", reason)
    if tst and tst.get("state") == "running":
        timer_command("pause")
        res.say("timer: dijeda (sisa %s)" % _fmt_sec(it.get("holdTimerSec") or 0))
    if end_key:
        cal_cmd({"op": "end", "key": end_key}, res, wait)
    res.data["item"] = it
    return res


def _fmt_sec(sec):
    sec = max(0, int(sec))
    return "%d:%02d" % (sec // 60, sec % 60)


def audit_resume(iid, wait=True):
    """Back to the status before `hold` (default berjalan); berjalan/revisi resume the timer and get a new event."""
    res = Result()
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        if it.get("status") != "hold":
            raise DeskError("tugas #%s tidak sedang hold (status %s)" % (iid, it.get("status", "belum")))
        to = it.get("holdFrom")
        to = to if to in ("belum", "berjalan", "menunggu-pr", "review", "revisi") else "berjalan"
        left = _num(it.get("holdTimerSec"))
        reason = it.get("holdReason", "")
        for k in HOLD_FIELDS:
            it.pop(k, None)
        it.pop("calKey", None)
        it["status"] = to
        add_history(it, "lanjut", "", to=to)
        n = sum(1 for h in it["history"] if isinstance(h, dict) and h.get("kind") == "lanjut")
        task = "#%s %s" % (it.get("id"), it.get("task", ""))
        ev = None
        if to in ("berjalan", "revisi"):
            if to == "berjalan":
                full = int(float(it.get("estimateMin") or 30))
                label, kind, key = task, "audit", _cal_key("audit-%s-%d" % (iid, n))
                title = "[Audit] " + task
            else:
                full = int(float(it.get("revisionMin") or 30))
                label, kind = "Revisi " + task, "revisi"
                key = _cal_key("revisi-%s-%d-%d" % (iid, int(it.get("revisions") or 0), n))
                title = "[Revisi] " + task
            mins = (left / 60.0) if left and left > 0 else float(full)
            it["calKey"] = key
            ev = {"op": "add", "kind": kind, "key": key, "title": title, "start": now_iso(),
                  "minutes": max(1, int(round(mins)))}
        _save_audit(d)
    res.say("audit #%s: lanjut, status %s%s" % (iid, to, (" (hold: %s)" % reason) if reason else ""))
    _audit_log(it, "Lanjut (%s)" % to)
    if ev:
        m = round(mins, 2)
        m = int(m) if m == int(m) else m
        timer_command("start", str(m), label)
        res.say("timer: %s menit, label \"%s\"" % (m, label))
        cal_cmd(ev, res, wait)
    res.data["item"] = it
    return res


def audit_resync(wait=True):
    res = Result()
    d = _audit_load()
    today = datetime.datetime.now().astimezone().date()
    cmds = []
    for it in d.get("items", []):
        st = it.get("status", "belum")
        iid = str(it.get("id"))
        start = parse_iso(it.get("startedAt"))
        if not start or start.date() != today or st == "belum":
            continue
        title = "[Audit] #%s %s" % (iid, it.get("task", ""))
        cmd = {"op": "add", "kind": "audit", "key": _cal_key("audit-" + iid), "title": title, "start": start.isoformat()}
        if st == "berjalan":
            cmd.update({"minutes": int(float(it.get("estimateMin") or 30)), "ifMissing": True})
            cmds.append(("# ", "audit #%s: berjalan, pastikan acara ada" % iid))
        else:
            hist = [h for h in it.get("history") or [] if isinstance(h, dict)]

            def first(kind):
                ts = [t for t in (parse_iso(h.get("at")) for h in hist if h.get("kind") == kind) if t and t >= start]
                return min(ts) if ts else None
            firsts = [(t, k) for t, k in ((first(k), k) for k in ("review", "revisi", "menunggu-pr", "hold")) if t]
            end, why = min(firsts) if firsts else (None, "")
            if not end:
                end, why = parse_iso(it.get("finishedAt")), "finishedAt"
            if not end:
                cmds.append(("# ", "audit #%s: %s tanpa waktu akhir, dilewati" % (iid, st)))
                continue
            cmd["end"] = end.isoformat()
            cmds.append(("# ", "audit #%s: %s, acara %s - %s (%s)" % (iid, st, start.strftime("%H:%M:%S"),
                                                                     end.strftime("%H:%M:%S"), why)))
        cmds.append(("", cmd))
    if not cmds:
        res.say("audit resync: tidak ada tugas yang dimulai hari ini")
        return res
    for kind, v in cmds:
        if kind:
            res.say(v)
        else:
            cal_cmd(v, res, wait)
    return res


def audit_set(iid, field, value):
    res = Result()
    if field == "id":
        raise DeskError("id tidak bisa diubah")
    with locked():
        d = _audit_load()
        it = _find(d, iid)
        if value == "":
            it.pop(field, None)
        elif field == "pr":
            it[field] = normalize_pr(value)
        elif field == "estimateMin":
            try:
                it[field] = int(float(value))
            except ValueError:
                raise DeskError("estimateMin harus angka")
        elif field in ("startedAt", "finishedAt") and value == "now":
            it[field] = now_iso()
        else:
            it[field] = value
        if field != "owner":
            set_owner(it)
        _save_audit(d)
    res.say("audit #%s: %s = %r" % (iid, field, it.get(field)))
    res.data["item"] = it
    return res


MANUAL_STATUSES = ("belum", "berjalan", "selesai")


def audit_manual_status(iid, status, profile=None):
    """Manual task mode (Marketing / Design profiles; port of ManualTasks.setStatus in Sources/TaskManual.swift):
    belum | berjalan | selesai with the same time fields and history as deskctl, but no timer and no calendar.
    `profile` picks that profile's list without touching TASKS_PROFILE (the server is multi-threaded)."""
    res = Result()
    if status not in MANUAL_STATUSES:
        raise DeskError("status harus salah satu dari: %s" % ", ".join(MANUAL_STATUSES))
    with locked():
        p = audit_path(profile)
        d = load(p) if profile and os.path.exists(p) else _audit_load()
        it = _find(d, iid)
        if str(it.get("status") or "belum").lower() != status:
            for k in HOLD_FIELDS + ("calKey",):
                it.pop(k, None)
            it["status"] = status
            now = now_iso()
            if status == "berjalan":
                it["startedAt"] = now
                it.pop("finishedAt", None)
                it.setdefault("createdAt", now)
                add_history(it, "mulai")
            elif status == "selesai":
                it["finishedAt"] = now
                add_history(it, "selesai")
            else:
                it.pop("startedAt", None)
                it.pop("finishedAt", None)
                add_history(it, "belum")
            d["updatedAt"] = now_iso()
            write_atomic(p, d)
    res.say("audit #%s: %s" % (iid, status))
    res.data["item"] = it
    return res


# ---------------------------------------------------------------------------------------------------------
# Widgets of the Marketing / Design profiles: links.json, kpi.json, palette.json (same files as the macOS app)


def _list_load(name, key):
    """(document, list) of a {key: [...]} data file; a missing file is an empty list."""
    p = path(name)
    if not os.path.exists(p):
        items = []
        return {key: items}, items
    try:
        d = load(p)
    except ValueError:
        raise DeskError("%s tidak valid: %s" % (name, p))
    if not isinstance(d, dict):
        raise DeskError("%s tidak valid: %s" % (name, p))
    items = [i for i in d.get(key, []) if isinstance(i, dict)] if isinstance(d.get(key), list) else []
    d[key] = items
    for n, it in enumerate(items):  # entries written by hand may have no id: number them like the app does
        it.setdefault("id", str(n + 1))
    return d, items


def _next_id(items):
    nums = [int(str(i.get("id"))) for i in items if str(i.get("id", "")).isdigit()]
    return str(max(nums) + 1 if nums else len(items) + 1)


def _pick(items, key, field, what):
    """Entry by id, else by name (case-insensitive)."""
    k = str(key).strip()
    for it in items:
        if str(it.get("id")) == k:
            return it
    for it in items:
        if str(it.get(field, "")).strip().lower() == k.lower():
            return it
    raise DeskError("%s %r tidak ada" % (what, k))


def links_read():
    return _list_load("links.json", "links")[1]


def links_add(title, url):
    res = Result()
    url = str(url).strip()
    if not url:
        raise DeskError("pakai: deskctl links add \"<judul>\" <url|path>", 2)
    with locked():
        d, items = _list_load("links.json", "links")
        it = {"id": _next_id(items), "title": str(title).strip() or url, "url": url}
        items.append(it)
        write_atomic(path("links.json"), d)
    res.say("tautan #%s ditambahkan: %s -> %s" % (it["id"], it["title"], it["url"]))
    res.data["link"] = it
    return res


def links_remove(key):
    res = Result()
    with locked():
        d, items = _list_load("links.json", "links")
        it = _pick(items, key, "title", "tautan")
        items.remove(it)
        write_atomic(path("links.json"), d)
    res.say("tautan #%s dihapus: %s" % (it.get("id"), it.get("title") or it.get("url")))
    return res


def _number(v, what):
    try:
        n = float(str(v).strip().replace(",", "."))
    except ValueError:
        raise DeskError("%s harus angka, mis. 1000 atau 2.5 (bukan %r)" % (what, str(v)))
    if n != n or n in (float("inf"), float("-inf")):
        raise DeskError("%s harus angka" % what)
    return int(n) if n == int(n) else n


def _fmt_num(n):
    return ("%g" % n) if isinstance(n, float) else str(n)


def kpi_read():
    return _list_load("kpi.json", "items")[1]


def kpi_line(it):
    t, c = it.get("target") or 0, it.get("current") or 0
    pct = ("%d%%" % round(c / t * 100)) if isinstance(t, (int, float)) and t > 0 and isinstance(c, (int, float)) else "-"
    unit = (" " + str(it["unit"])) if it.get("unit") else ""
    return "%-4s %-28s %s / %s%s  %s" % (it.get("id"), it.get("label", ""), _fmt_num(c), _fmt_num(t), unit, pct)


def kpi_add(label, target, current=0, unit=""):
    res = Result()
    label = str(label).strip()
    if not label:
        raise DeskError("pakai: deskctl kpi add \"<label>\" <target> [capaian] [satuan]", 2)
    with locked():
        d, items = _list_load("kpi.json", "items")
        it = {"id": _next_id(items), "label": label, "target": _number(target, "target"),
              "current": _number(current, "capaian"), "unit": str(unit).strip()}
        items.append(it)
        write_atomic(path("kpi.json"), d)
    res.say("target #%s ditambahkan: %s" % (it["id"], kpi_line(it).split(None, 1)[1]))
    res.data["item"] = it
    return res


def kpi_set(key, value, field="current"):
    """Set `current` (or `target`); a value starting with "+" is added to the present one."""
    res = Result()
    with locked():
        d, items = _list_load("kpi.json", "items")
        it = _pick(items, key, "label", "target")
        v = str(value).strip()
        n = _number(v[1:] if v.startswith("+") else v, "target" if field == "target" else "capaian")
        if v.startswith("+"):
            old = it.get(field) if isinstance(it.get(field), (int, float)) else 0
            n = old + n
            n = int(n) if n == int(n) else n
        it[field] = n
        write_atomic(path("kpi.json"), d)
    res.say(kpi_line(it))
    res.data["item"] = it
    return res


def kpi_remove(key):
    res = Result()
    with locked():
        d, items = _list_load("kpi.json", "items")
        it = _pick(items, key, "label", "target")
        items.remove(it)
        write_atomic(path("kpi.json"), d)
    res.say("target #%s dihapus: %s" % (it.get("id"), it.get("label")))
    return res


def norm_hex(s):
    """"#abc" / "aabbcc" -> "#AABBCC"; None when it is not a hex colour."""
    h = str(s).strip().lstrip("#").upper()
    if len(h) == 3:
        h = "".join(ch * 2 for ch in h)
    return ("#" + h) if re.fullmatch(r"[0-9A-F]{6}", h) else None


def _hexes(colors):
    out = []
    for c in colors:
        h = norm_hex(c)
        if not h:
            raise DeskError("warna harus hex #RRGGBB atau #RGB (bukan %r)" % str(c))
        if h not in out:
            out.append(h)
    return out


def palette_read():
    return _list_load("palette.json", "palettes")[1]


def palette_new(name, colors=()):
    res = Result()
    name = str(name).strip()
    if not name:
        raise DeskError("pakai: deskctl palette new \"<nama>\" [hex...]", 2)
    cs = _hexes(colors)
    with locked():
        d, items = _list_load("palette.json", "palettes")
        if any(str(i.get("name", "")).strip().lower() == name.lower() for i in items):
            raise DeskError("palet %r sudah ada (tambah warna: deskctl palette add)" % name)
        it = {"id": _next_id(items), "name": name, "colors": cs}
        items.append(it)
        write_atomic(path("palette.json"), d)
    res.say("palet #%s dibuat: %s %s" % (it["id"], name, " ".join(cs)))
    res.data["palette"] = it
    return res


def palette_add(key, colors):
    res = Result()
    cs = _hexes(colors)
    if not cs:
        raise DeskError("pakai: deskctl palette add \"<palet>\" <hex>...", 2)
    with locked():
        d, items = _list_load("palette.json", "palettes")
        it = _pick(items, key, "name", "palet")
        cur = [norm_hex(c) or str(c) for c in it.get("colors", [])] if isinstance(it.get("colors"), list) else []
        it["colors"] = cur + [c for c in cs if c not in cur]
        write_atomic(path("palette.json"), d)
    res.say("palet #%s %s: %s" % (it.get("id"), it.get("name"), " ".join(it["colors"])))
    res.data["palette"] = it
    return res


def palette_remove(key, color=None):
    """Remove one colour from a palette, or the whole palette when `color` is None."""
    res = Result()
    with locked():
        d, items = _list_load("palette.json", "palettes")
        it = _pick(items, key, "name", "palet")
        if color is None:
            items.remove(it)
            res.say("palet #%s dihapus: %s" % (it.get("id"), it.get("name")))
        else:
            h = norm_hex(color)
            cur = [norm_hex(c) or str(c) for c in it.get("colors", [])] if isinstance(it.get("colors"), list) else []
            if not h or h not in cur:
                raise DeskError("warna %r tidak ada di palet %s" % (str(color), it.get("name")))
            it["colors"] = [c for c in cur if c != h]
            res.say("palet #%s %s: %s dihapus" % (it.get("id"), it.get("name"), h))
        write_atomic(path("palette.json"), d)
    return res


# ---------------------------------------------------------------------------------------------------------
# Rencana Ide (ideas.json, same file as Sources/IdeasWidget.swift): ideas for later, not tasks being worked on.
# {"ideas": [{"id": "1", "title": "...", "note": "...", "target": "bulan ini|bulan depan|kuartal ini|nanti|2027-01",
#             "priority": "Tinggi|Sedang|Rendah", "status": "ide|direncanakan|dikerjakan|selesai|dibuang",
#             "createdAt": "<iso>", "updatedAt": "<iso>", "taskId": "12", "taskProfile": "developer",
#             "repo": "stack", "appliedAt": "<iso>", "appliedTo": "stack/pm"}]}
# repo = repo label (repos[]) the idea belongs to; appliedAt / appliedTo = when / to which PM pane "Terapkan" sent it.

IDEA_STATUSES = ["ide", "direncanakan", "dikerjakan", "selesai", "dibuang"]
IDEA_TARGETS = ["bulan ini", "bulan depan", "kuartal ini", "nanti"]
IDEA_PRIOS = ["Tinggi", "Sedang", "Rendah"]
_MONTHS_ID = ["Jan", "Feb", "Mar", "Apr", "Mei", "Jun", "Jul", "Agu", "Sep", "Okt", "Nov", "Des"]


def norm_idea_target(s):
    """"bulan ini" / "bulan depan" / "kuartal ini" / "nanti" / "YYYY-MM"; aliases accepted, "" = nanti."""
    l = re.sub(r"[\s_-]+", " ", str(s or "").strip().lower())
    if l in ("", "nanti", "later", "someday", "kapan kapan", "suatu saat"):
        return "nanti"
    if l in ("bulan ini", "bulanini", "ini", "this month", "month"):
        return "bulan ini"
    if l in ("bulan depan", "depan", "next month", "next"):
        return "bulan depan"
    if l in ("kuartal ini", "kuartal", "q", "quarter", "this quarter"):
        return "kuartal ini"
    m = re.fullmatch(r"(\d{4})\s(\d{1,2})", l)
    if m and 1 <= int(m.group(2)) <= 12:
        return "%s-%02d" % (m.group(1), int(m.group(2)))
    raise DeskError("target harus bulan-ini, bulan-depan, kuartal-ini, nanti, atau bulan YYYY-MM (bukan %r)" % str(s))


def norm_idea_status(s):
    l = str(s or "").strip().lower()
    for st, aliases in (("ide", ("ide", "idea", "baru")),
                        ("direncanakan", ("direncanakan", "rencana", "plan", "planned", "rencanakan")),
                        ("dikerjakan", ("dikerjakan", "kerjakan", "doing", "wip", "berjalan", "jalan")),
                        ("selesai", ("selesai", "done", "beres")),
                        ("dibuang", ("dibuang", "buang", "drop", "dropped", "batal", "dibatalkan"))):
        if l in aliases:
            return st
    raise DeskError("status ide harus %s (bukan %r)" % (", ".join(IDEA_STATUSES), str(s)))


def next_idea_status(st):
    """Click on the status chip: ide -> direncanakan -> dikerjakan -> selesai -> ide; dibuang -> ide."""
    i = IDEA_STATUSES.index(st) if st in IDEA_STATUSES[:4] else 3
    return IDEA_STATUSES[(i + 1) % 4]


def _norm_idea_prio(s):
    p = str(s or "").strip().capitalize() or "Sedang"
    if p in ("High", "H"):
        p = "Tinggi"
    if p in ("Medium", "M"):
        p = "Sedang"
    if p in ("Low", "L"):
        p = "Rendah"
    if p not in IDEA_PRIOS:
        raise DeskError("prioritas harus Tinggi, Sedang, atau Rendah (bukan %r)" % str(s))
    return p


def idea_target_rank(target, today=None):
    """Sort key of a target group: nearest first (a month in the past first of all), "nanti" last."""
    t = today or datetime.date.today()
    now = t.year * 12 + t.month - 1
    if target == "bulan ini":
        return (now, 0)
    if target == "bulan depan":
        return (now + 1, 1)
    if target == "kuartal ini":
        return (now + 2 - (t.month - 1) % 3, 2)
    m = re.fullmatch(r"(\d{4})-(\d{2})", str(target or ""))
    if m:
        return (int(m.group(1)) * 12 + int(m.group(2)) - 1, 3)
    return (10 ** 9, 9)


def idea_target_label(target):
    m = re.fullmatch(r"(\d{4})-(\d{2})", str(target or ""))
    if m and 1 <= int(m.group(2)) <= 12:
        return "%s %s" % (_MONTHS_ID[int(m.group(2)) - 1], m.group(1))
    return str(target or "nanti").capitalize()


def ideas_read():
    items = _list_load("ideas.json", "ideas")[1]
    for it in items:   # written by hand: fill what the widget needs
        it["status"] = it.get("status") if it.get("status") in IDEA_STATUSES else "ide"
        try:
            it["target"] = norm_idea_target(it.get("target"))
        except DeskError:
            it["target"] = "nanti"
    return items


def ideas_grouped(items, today=None):
    """[(target, [ideas])], groups nearest first; open ideas before selesai/dibuang, then priority, then id."""
    groups = {}
    for it in items:
        groups.setdefault(it.get("target") or "nanti", []).append(it)

    def key(it):
        closed = it.get("status") in ("selesai", "dibuang")
        prio = IDEA_PRIOS.index(it["priority"]) if it.get("priority") in IDEA_PRIOS else 1
        iid = str(it.get("id", ""))
        return (closed, prio, int(iid) if iid.isdigit() else 10 ** 9, iid)
    return [(t, sorted(groups[t], key=key)) for t in sorted(groups, key=lambda g: idea_target_rank(g, today))]


def idea_line(it):
    link = ("  -> tugas #%s%s" % (it["taskId"], "" if not it.get("taskProfile") or it.get("taskProfile") == "developer"
                                  else " (%s)" % it["taskProfile"])) if it.get("taskId") else ""
    if it.get("appliedAt"):
        link += "  -> dikirim ke PM %s" % (it.get("repo") or it.get("appliedTo") or "?")
    elif it.get("repo"):
        link += "  [%s]" % it["repo"]
    return "%-4s %-13s %-7s %s%s" % (it.get("id"), it.get("status", "ide"), it.get("priority", ""), it.get("title", ""), link)


def ideas_list():
    res = Result()
    items = ideas_read()
    if not items:
        res.say("belum ada ide (tambah: deskctl ide add \"<judul>\" [target] [prioritas] [catatan])")
    for target, its in ideas_grouped(items):
        res.say("== %s ==" % idea_target_label(target))
        for it in its:
            res.say(idea_line(it))
            if it.get("note"):
                res.say("     %s" % it["note"])
    res.data["ideas"] = items
    return res


def idea_add(title, target="", prio="", note=""):
    res = Result()
    title = str(title).strip()
    if not title:
        raise DeskError("pakai: deskctl ide add \"<judul>\" [target] [prioritas] [catatan]", 2)
    t, p = norm_idea_target(target), _norm_idea_prio(prio)
    with locked():
        d, items = _list_load("ideas.json", "ideas")
        now = now_iso()
        it = {"id": _next_id(items), "title": title, "target": t, "priority": p, "status": "ide", "createdAt": now}
        if str(note).strip():
            it["note"] = str(note).strip()
        items.append(it)
        write_atomic(path("ideas.json"), d)
    res.say("ide #%s ditambahkan: %s (%s, %s)" % (it["id"], title, t if t in IDEA_TARGETS else idea_target_label(t), p))
    res.data["idea"] = it
    return res


IDEA_FIELDS = {"judul": "title", "title": "title", "catatan": "note", "note": "note", "target": "target",
               "prio": "priority", "prioritas": "priority", "priority": "priority", "status": "status", "repo": "repo"}


def _norm_idea_repo(v, c=None):
    """Repo label of `v` (label, name or owner/name from repos[]); "" / "-" clears the field."""
    v = str(v or "").strip()
    if v in ("", "-"):
        return ""
    c = c if c is not None else load_config()
    r = find_repo(c, v)
    if not r:
        raise DeskError("repo %r tidak ada di config (pilihan: %s)" % (v, ", ".join(x["label"] for x in repos(c)) or "-"))
    return r["label"]


def idea_set(key, field, value):
    res = Result()
    f = IDEA_FIELDS.get(str(field).strip().lower())
    if not f:
        raise DeskError("field ide harus judul, catatan, target, prio, status, atau repo (bukan %r)" % str(field))
    v = str(value).strip()
    if f == "title" and not v:
        raise DeskError("judul ide tidak boleh kosong")
    v = {"target": norm_idea_target, "priority": _norm_idea_prio, "status": norm_idea_status,
         "repo": _norm_idea_repo}.get(f, lambda x: x)(v)
    with locked():
        d, items = _list_load("ideas.json", "ideas")
        it = _pick(items, key, "title", "ide")
        if f in ("note", "repo") and not v:
            it.pop(f, None)
        else:
            it[f] = v
        it["updatedAt"] = now_iso()
        write_atomic(path("ideas.json"), d)
    res.say(idea_line(it))
    res.data["idea"] = it
    return res


def idea_status(key, status):
    return idea_set(key, "status", status)


def idea_remove(key):
    res = Result()
    with locked():
        d, items = _list_load("ideas.json", "ideas")
        it = _pick(items, key, "title", "ide")
        items.remove(it)
        write_atomic(path("ideas.json"), d)
    res.say("ide #%s dihapus: %s" % (it.get("id"), it.get("title")))
    return res


def idea_to_task(key, est="30", profile=None):
    """Make the idea a task in the task list of `profile` (default: the active profile; same as `deskctl task add`,
    area "Ide") and mark it dikerjakan with a link to the task id."""
    prof = norm_profile(profile) or profile_name(load_config())
    _, items = _list_load("ideas.json", "ideas")
    it = _pick(items, key, "title", "ide")
    if it.get("taskId"):
        raise DeskError("ide #%s sudah jadi tugas #%s (%s)" % (it.get("id"), it["taskId"], it.get("taskProfile") or "developer"))
    prio = it.get("priority") if it.get("priority") in IDEA_PRIOS else "Sedang"
    with tasks_profile(prof):
        r = audit_add("Ide", str(it.get("title") or "").strip(), prio, est, str(it.get("note") or ""))
    tid = r.data["item"]["id"]
    with locked():
        d, items = _list_load("ideas.json", "ideas")
        cur = next((i for i in items if str(i.get("id")) == str(it.get("id"))), None)
        if cur is not None:
            cur.update({"status": "dikerjakan", "taskId": tid, "taskProfile": prof, "updatedAt": now_iso()})
            write_atomic(path("ideas.json"), d)
            it = cur
    res = Result()
    res.extend(r)
    res.say("ide #%s: dikerjakan -> tugas #%s (%s)" % (it.get("id"), tid, tasks_file(prof)))
    res.data.update({"idea": it, "task": r.data["item"]})
    return res


# "Terapkan" (apply): send an idea to the PM session of its repo so the PM works on it. Same rules as
# Sources/IdeasWidget.swift Ideas.matchRepo / Ideas.applyText.

def _repo_terms(c, r):
    raw = {}
    for x in c.get("repos", []) if isinstance(c.get("repos"), list) else []:
        if isinstance(x, dict) and str(x.get("name") or "").strip().split("/")[-1].lower() == r["name"].lower() and \
                str(x.get("label") or str(x.get("name")).split("/")[-1]).strip().lower() == r["label"].lower():
            raw = x
            break
    kw = raw.get("keywords")
    kw = [k for k in (kw.split(",") if isinstance(kw, str) else kw if isinstance(kw, list) else [])
          if isinstance(k, str) and k.strip()]
    return [r["label"], r["name"], r["owner"] + "/" + r["name"]], [k.strip() for k in kw]


def _mentions(text, terms):
    t = str(text or "").lower()
    return any(re.search(r"(?<![\w./-])" + re.escape(x.lower()) + r"(?![\w-])", t) for x in terms if x and x != "/")


def idea_repo_match(it, c=None):
    """Which repo an idea belongs to: {"repo": repos(c) entry or None, "via": "field|teks|kata kunci|", "choices": [...]}.
    In order: (1) the idea's "repo" field; (2) a repo label / name / owner/name named in the title or note ("stack",
    "tickethub-app", "app#12"); (3) repos[].keywords. Exactly one repo wins; several (or none) = no guess: "repo" is
    None and "choices" lists the candidates (the repos that matched, else every repo)."""
    c = c if c is not None else load_config()
    rs = repos(c)
    if it.get("repo"):
        r = find_repo(c, str(it["repo"]).strip())
        if r:
            return {"repo": r, "via": "field", "choices": [r]}
    text = "%s\n%s" % (it.get("title") or "", it.get("note") or "")
    for via, idx in (("teks", 0), ("kata kunci", 1)):
        hit = [r for r in rs if _mentions(text, _repo_terms(c, r)[idx])]
        if len(hit) == 1:
            return {"repo": hit[0], "via": via, "choices": hit}
        if len(hit) > 1:
            return {"repo": None, "via": "", "choices": hit}
    return {"repo": None, "via": "", "choices": rs}


def idea_apply_text(it):
    """The prompt "Terapkan" sends to the repo's PM."""
    t = it.get("target") or "nanti"
    lines = ["[Widget Ide #%s] Terapkan ide: %s" % (it.get("id"), str(it.get("title") or "").strip())]
    if str(it.get("note") or "").strip():
        lines.append(str(it["note"]).strip())
    lines.append("Target: %s · Prioritas: %s" % (idea_target_label(t) if re.fullmatch(r"\d{4}-\d{2}", t) else t,
                                                 it.get("priority") or "Sedang"))
    lines.append("Buat tugasnya (deskctl audit add) lalu kerjakan sesuai alur biasa.")
    return "\n".join(lines)


def idea_apply(key, repo=None, c=None, claude=None, lay=None):
    """Send idea `key` to the PM session of its repo (idea_repo_match, or `repo`), then mark it dikerjakan with
    repo / appliedAt / appliedTo. No live PM for that repo, or an unclear repo: DeskError, the idea is unchanged.
    `claude(b, p)` / `lay` (herdr_layout(), False = do not ask herdr): for tests."""
    from . import backends   # backends imports core
    c = c if c is not None else load_config()
    _, items = _list_load("ideas.json", "ideas")
    it = _pick(items, key, "title", "ide")
    if repo:
        r = find_repo(c, str(repo).strip())
        if not r:
            raise DeskError("repo %r tidak ada di config (pilihan: %s)" % (repo, ", ".join(x["label"] for x in repos(c)) or "-"))
    else:
        m = idea_repo_match(it, c)
        r = m["repo"]
        if not r:
            if not m["choices"]:
                raise DeskError("belum ada repo di config (deskctl repo add …)")
            raise DeskError("ide #%s: repo belum jelas — pilih salah satu dengan --repo <label>: %s" % (
                it.get("id"), ", ".join(x["label"] for x in m["choices"])), 2)
    e = eff(c)
    if lay is None:
        lay = (herdr_layout(c) or False) if e["backend"] == "herdr" or any(
            s.get("backend") == "herdr" for s in sessions_read(c)) else False
    x = repo_pm(c, r, claude or (lambda b, p: pane_claude(b, p, c)), lay=lay)
    if not x:
        raise DeskError("tidak ada sesi PM yang hidup untuk repo %s; ide #%s tidak diubah (jalankan PM %s dulu, "
                        "atau atur repos[].pm / repos[].path)" % (r["label"], it.get("id"), r["label"]))
    be = backends.for_route({"source": "repo", "backend": x["backend"], "target": x["pane"]}, c)
    err = be.send(idea_apply_text(it))
    where = "PM %s (%s)" % (r["label"], x["tab"] or x["pane"])
    if err:
        raise DeskError("gagal mengirim ide #%s ke %s: %s" % (it.get("id"), where, err))
    with locked():
        d, items = _list_load("ideas.json", "ideas")
        cur = next((i for i in items if str(i.get("id")) == str(it.get("id"))), None)
        if cur is not None:
            now = now_iso()
            cur.update({"status": "dikerjakan", "repo": r["label"], "appliedAt": now,
                        "appliedTo": x["tab"] or x["pane"], "updatedAt": now})
            write_atomic(path("ideas.json"), d)
            it = cur
    res = Result()
    res.say("ide #%s dikirim ke %s%s" % (it.get("id"), where, " (dry-run)" if backends.dry_run() else ""))
    res.data.update({"idea": it, "repo": r, "pm": x})
    return res


# ---------------------------------------------------------------------------------------------------------
# PM messages (pm-messages.json, last 50)


# ---------------------------------------------------------------------------------------------------------
# Profile tool widgets (native macOS app, ProfileTools.swift): design-tools.json (Figma links of Alat Desain) and
# content-plan.json (content calendar of Kanal Marketing)

CONTENT_STATUSES = ["ide", "draft", "terjadwal", "tayang"]
_CONTENT_STATUS_ALIASES = {"idea": "ide", "ide": "ide", "draft": "draft", "terjadwal": "terjadwal",
                           "scheduled": "terjadwal", "jadwal": "terjadwal", "tayang": "tayang",
                           "published": "tayang", "live": "tayang", "posted": "tayang"}


def figma_read():
    return _list_load("design-tools.json", "figma")[1]


def norm_figma_url(url):
    """https:// added when there is no scheme; only figma.com (and its subdomains) is accepted."""
    from urllib.parse import urlsplit
    u = str(url or "").strip()
    if not u:
        raise DeskError("pakai: deskctl tools figma add <url> [\"<judul>\"]", 2)
    if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", u):
        u = "https://" + u
    try:
        parts = urlsplit(u)
        host = (parts.hostname or "").lower()
    except ValueError:
        host, parts = "", None
    if not parts or parts.scheme.lower() not in ("http", "https") or not (host == "figma.com" or host.endswith(".figma.com")):
        raise DeskError("bukan tautan Figma: %s (harus alamat figma.com, mis. https://www.figma.com/design/...)" % url)
    return u


def figma_title(url):
    """Title from the last part of the URL path ("Landing-Page" -> "Landing Page"), else the URL itself."""
    from urllib.parse import unquote, urlsplit
    seg = [s for s in urlsplit(url).path.split("/") if s]
    t = unquote(seg[-1]).replace("-", " ").strip() if seg else ""
    return t or url


def figma_add(url, title=""):
    res = Result()
    u = norm_figma_url(url)
    with locked():
        d, items = _list_load("design-tools.json", "figma")
        it = {"id": _next_id(items), "title": str(title or "").strip() or figma_title(u), "url": u}
        items.append(it)
        write_atomic(path("design-tools.json"), d)
    res.say("figma #%s ditambahkan: %s -> %s" % (it["id"], it["title"], it["url"]))
    res.data["figma"] = it
    return res


def figma_remove(key):
    res = Result()
    with locked():
        d, items = _list_load("design-tools.json", "figma")
        it = _pick(items, key, "title", "tautan Figma")
        items.remove(it)
        write_atomic(path("design-tools.json"), d)
    res.say("figma #%s dihapus: %s" % (it.get("id"), it.get("title") or it.get("url")))
    res.data["figma"] = it
    return res


def norm_content_status(s):
    st = _CONTENT_STATUS_ALIASES.get(str(s or "").strip().lower())
    if not st:
        raise DeskError("status tidak dikenal: %s (pilih: %s)" % (s, " ".join(CONTENT_STATUSES)))
    return st


def parse_plan_date(s, today=None):
    """YYYY-MM-DD, hari-ini/today, besok/tomorrow, or +N (days from today) -> "YYYY-MM-DD"."""
    t = today or datetime.date.today()
    v = str(s or "").strip().lower()
    if v in ("hari-ini", "today"):
        return t.isoformat()
    if v in ("besok", "tomorrow"):
        return (t + datetime.timedelta(days=1)).isoformat()
    m = re.fullmatch(r"\+(\d{1,4})", v)
    if m:
        return (t + datetime.timedelta(days=int(m.group(1)))).isoformat()
    if DATE_RE.match(v):
        try:
            return datetime.date.fromisoformat(v).isoformat()
        except ValueError:
            pass
    raise DeskError("tanggal tidak valid: %r (pakai YYYY-MM-DD, hari-ini, besok, atau +N)" % str(s))


def content_read():
    """Content plan entries sorted by date (then id)."""
    items = _list_load("content-plan.json", "items")[1]
    return sorted(items, key=lambda i: (str(i.get("date") or "9999"), int(i["id"]) if str(i.get("id")).isdigit() else 0))


def content_line(it):
    return "%-4s %-10s %-9s %-12s %s" % (it.get("id"), it.get("date") or "-", it.get("status") or "ide",
                                        it.get("channel") or "-", it.get("title") or "")


def content_add(date, title, channel="", status="ide"):
    res = Result()
    title = str(title or "").strip()
    if not title:
        raise DeskError("pakai: deskctl content add <tanggal> \"<judul>\" [kanal] [status]", 2)
    day = parse_plan_date(date)
    st = norm_content_status(status or "ide")
    with locked():
        d, items = _list_load("content-plan.json", "items")
        it = {"id": _next_id(items), "date": day, "title": title, "channel": str(channel or "").strip(), "status": st}
        items.append(it)
        write_atomic(path("content-plan.json"), d)
    res.say("konten #%s ditambahkan: %s" % (it["id"], content_line(it).split(None, 1)[1]))
    res.data["item"] = it
    return res


def _content_change(key, field, value, verb):
    res = Result()
    with locked():
        d, items = _list_load("content-plan.json", "items")
        it = _pick(items, key, "title", "konten")
        it[field] = value
        write_atomic(path("content-plan.json"), d)
    res.say("konten #%s %s: %s" % (it.get("id"), verb, content_line(it).split(None, 1)[1]))
    res.data["item"] = it
    return res


def content_status(key, status):
    return _content_change(key, "status", norm_content_status(status), "status")


def content_move(key, date):
    return _content_change(key, "date", parse_plan_date(date), "dipindah")


def content_remove(key):
    res = Result()
    with locked():
        d, items = _list_load("content-plan.json", "items")
        it = _pick(items, key, "title", "konten")
        items.remove(it)
        write_atomic(path("content-plan.json"), d)
    res.say("konten #%s dihapus: %s" % (it.get("id"), it.get("title")))
    res.data["item"] = it
    return res


def content_upcoming(days=7, today=None):
    """Entries dated today .. today+days-1."""
    t = today or datetime.date.today()
    lo, hi = t.isoformat(), (t + datetime.timedelta(days=days - 1)).isoformat()
    return [i for i in content_read() if lo <= str(i.get("date") or "") <= hi]


def tools_summary(c=None):
    c = c if c is not None else load_config()
    prof = profile_name(c)
    tool = PROFILE_TOOLS[prof]
    figma = figma_read()
    week = content_upcoming(7)
    return {"profile": prof, "tool": tool, "toolOn": default_on_enabled(c, tool), "figma": figma,
            "contentNext7Days": len(week), "content": week}


def messages_path():
    return path("pm-messages.json")


def messages_read():
    d = load_or(messages_path(), {})
    msgs = d.get("messages") if isinstance(d, dict) and isinstance(d.get("messages"), list) else []
    return [m for m in msgs if isinstance(m, dict) and m.get("id")]


def _append_message(m):
    with locked():
        d = load_or(messages_path(), {})
        if not isinstance(d, dict):
            d = {}
        msgs = d.get("messages") if isinstance(d.get("messages"), list) else []
        msgs.append(m)
        d["messages"] = msgs[-50:]
        write_atomic(messages_path(), d)


def notify(title, body="", item="", url="", env_origin=True):
    res = Result()
    if not title:
        raise DeskError("pakai: deskctl notify \"<judul>\" \"<isi>\" [--item <id>] [--url <link>]", 2)
    item = (item or "").lstrip("#")
    m = {"id": uuid.uuid4().hex[:12], "at": now_iso(), "title": title, "body": body or ""}
    if item:
        m["item"] = item
    if url:
        m["url"] = url
    o = origin_from_env() if env_origin else None
    if o:
        # The session that sent the news becomes the active one (only a PM session: pm_session_check); a reply to
        # this message goes back to its pane.
        sess = None
        try:
            ok, _, role, ws = pm_session_check(o, os.environ, os.getcwd())
            if ok:
                sess = session_touch(o, "notify", os.getcwd(), role=role, workspace=ws)
        except Exception:
            sess = None
        m.update({"pane": o["pane"], "paneBackend": o["backend"]})
        tab = (sess or {}).get("tab") or _known_tab(o)
        if tab:
            m["tab"] = tab
    _append_message(m)
    res.say("kabar PM terkirim ke widget: %s%s (id %s)" % (title, (" #" + item) if item else "", m["id"]))
    note_autolog("PM: " + _clip(title, 80) + ((" (#%s)" % item) if item else ""))
    res.data["message"] = m
    return res


def reply(body, item="", env_origin=True):
    res = Result()
    if not body:
        raise DeskError("pakai: deskctl reply \"<teks>\" [--item <id>]", 2)
    item = (item or "").lstrip("#")
    m = {"id": uuid.uuid4().hex[:12], "at": now_iso(), "kind": "reply", "title": "Balasan PM", "body": body}
    if item:
        m["item"] = item
    if env_origin:
        m.update(origin_tag())
    _append_message(m)
    res.say("balasan PM terkirim ke widget%s (id %s)" % ((" #" + item) if item else "", m["id"]))
    res.data["message"] = m
    return res


# ---------------------------------------------------------------------------------------------------------
# Notes (notes/<YYYY-MM-DD>.txt)

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def notes_dir():
    return path("notes")


def notes_file(day):
    if not DATE_RE.match(day or ""):
        raise DeskError("tanggal harus YYYY-MM-DD: %r" % day, 2)
    datetime.datetime.strptime(day, "%Y-%m-%d")
    return os.path.join(notes_dir(), day + ".txt")


def notes_migrate():
    # Once (same as the app): old notes.txt → today's file, placed before the existing text.
    base = ensure_dir()
    ndir = notes_dir()
    os.makedirs(ndir, exist_ok=True)
    marker, legacy = os.path.join(ndir, ".migrated"), os.path.join(base, "notes.txt")
    if os.path.exists(marker):
        return
    p = notes_file(today_str())
    if os.path.exists(legacy):
        lo = read_note(legacy) or ""
        if lo:
            cur = read_note(p) or ""
            merged = lo + (("" if lo.endswith("\n") else "\n") + cur if cur else "")
            write_text_atomic(p, merged)
            os.replace(legacy, os.path.join(base, "notes.txt.migrated"))
    open(marker, "w").close()


def note_append(text):
    res = Result()
    with locked():
        notes_migrate()
        now = datetime.datetime.now()
        p = notes_file(now.strftime("%Y-%m-%d"))
        old = read_note(p) or ""
        line = now.strftime("%H:%M") + " " + text
        sep = "" if (old == "" or old.endswith("\n")) else "\n"
        write_text_atomic(p, old + sep + line + "\n")
    res.say("catatan: " + line + "  (" + os.path.basename(p) + ")")
    return res


def _autolog_enabled():
    c = load_or(config_path(), {})
    n = c.get("notes") if isinstance(c, dict) else None
    v = n.get("autoLog", True) if isinstance(n, dict) else True
    return v not in (False, "false", "0", 0, "off", "no")


def _clip(text, n):
    t = " ".join(str(text or "").split())
    return t if len(t) <= n else t[:n - 1].rstrip() + "\u2026"


def note_autolog(text):
    """Append "HH:MM <text>" to today's notes (status changes, PM news) unless notes.autoLog is false.

    Append-only under the same lock as `deskctl note`, so the app/web editor (baseline merge in notes_save)
    keeps the line. Skips a line identical to the last one. Never raises: logging must not break a command.
    """
    try:
        if not _autolog_enabled():
            return None
        with locked():
            notes_migrate()
            now = datetime.datetime.now()
            p = notes_file(now.strftime("%Y-%m-%d"))
            old = read_note(p) or ""
            last = next((l for l in reversed(old.split("\n")) if l.strip()), "")
            if re.sub(r"^\d{1,2}[:.]\d{2} ", "", last) == text:
                return None
            line = now.strftime("%H:%M") + " " + text
            sep = "" if (old == "" or old.endswith("\n")) else "\n"
            write_text_atomic(p, old + sep + line + "\n")
            return line
    except Exception:  # noqa: BLE001 - best effort
        return None


def _audit_log(it, label, extra=""):
    """Notes line for an audit status change: "#42 → Review · app#817 — <task, max 60 chars>"."""
    t = "#%s \u2192 %s" % (it.get("id"), label)
    if extra:
        t += " \u00b7 " + _clip(extra, 80)
    if it.get("task"):
        t += " \u2014 " + _clip(it["task"], 60)
    note_autolog(t)


def notes_get(day=None):
    day = day or today_str()
    notes_migrate()
    p = notes_file(day)
    text = read_note(p)
    try:
        mtime = os.path.getmtime(p)
    except OSError:
        mtime = None
    return {"date": day, "text": text or "", "exists": text is not None, "readOnly": day < today_str(),
            "mtime": mtime}


def notes_dates():
    try:
        names = os.listdir(notes_dir())
    except OSError:
        return []
    out = []
    for n in names:
        if n.endswith(".txt") and DATE_RE.match(n[:-4]):
            p = os.path.join(notes_dir(), n)
            try:
                if os.path.getsize(p) > 0:
                    out.append(n[:-4])
            except OSError:
                pass
    return sorted(out, reverse=True)


def notes_save(day, text, baseline=None):
    """Save the user's text. When the file changed on disk since `baseline` was read, merge like the app:
    lines appended on disk are kept at the end; any other change is backed up to notes.conflict-<ts>.txt."""
    if day < today_str():
        raise DeskError("catatan tanggal lampau hanya bisa dibaca")
    with locked():
        notes_migrate()
        p = notes_file(day)
        disk = read_note(p) or ""
        merged = text.replace("\r\n", "\n")
        conflict = None
        if baseline is not None and disk != baseline:
            if disk.startswith(baseline):
                suffix = disk[len(baseline):]
                if merged and not merged.endswith("\n") and not suffix.startswith("\n"):
                    merged += "\n"
                merged += suffix
            else:
                conflict = "notes.conflict-%d.txt" % int(time.time())
                write_text_atomic(path(conflict), disk)
        if merged != disk:
            write_text_atomic(p, merged)
    r = notes_get(day)
    if conflict:
        r["conflictBackup"] = conflict
    return r


# ---------------------------------------------------------------------------------------------------------
# PM sessions (pm-sessions.json) and reply routing
#
# Several PM sessions (Claude Code) can run at once, each in its own herdr/tmux pane. Every deskctl call made from
# such a session knows its pane from the environment (HERDR_PANE_ID, or TMUX_PANE). deskctl hook / notify / reply /
# audit record that "origin pane" in what they write, so an answer goes back to the session that asked.
# pm-sessions.json lists the panes that sent a UserPromptSubmit/Notification hook or a notify, newest first;
# the first one is the "active" session (the one used last). Panes that no longer exist are dropped.

SESSIONS_LIMIT = 20
ROUTE_BACKENDS = ("herdr", "tmux")
# False in `deskctl serve`: the server may itself run in a pane, which is not the origin of web UI actions.
ORIGIN_FROM_ENV = True


def sessions_path():
    return path("pm-sessions.json")


def origin_from_env(env=None):
    """The pane this process runs in: {"backend","pane"[,"tabId","workspaceId"]}, or None outside herdr/tmux."""
    if env is None:
        if not ORIGIN_FROM_ENV:
            return None
        env = os.environ
    p = str(env.get("HERDR_PANE_ID") or "").strip()
    if p:
        o = {"backend": "herdr", "pane": p}
        for k, ek in (("tabId", "HERDR_TAB_ID"), ("workspaceId", "HERDR_WORKSPACE_ID")):
            if str(env.get(ek) or "").strip():
                o[k] = str(env[ek]).strip()
        return o
    p = str(env.get("TMUX_PANE") or "").strip()
    if p:
        return {"backend": "tmux", "pane": p}
    return None


def herdr_exe(c=None):
    t = (c or {}).get("terminal") if isinstance((c or {}).get("terminal"), dict) else {}
    home = os.path.expanduser("~")
    return os.path.expanduser(t.get("herdrPath") or "") or _exe(
        [home + "/.local/bin/herdr", "/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"]) or shutil.which("herdr")


def tmux_exe(c=None):
    t = (c or {}).get("terminal") if isinstance((c or {}).get("terminal"), dict) else {}
    return os.path.expanduser(t.get("tmuxPath") or "") or _exe(
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]) or shutil.which("tmux")


def _run_quiet(argv, timeout=3, env=None):
    """(status, stdout, stderr); status None when the tool cannot be run at all."""
    try:
        e = dict(os.environ)
        e["PATH"] = e.get("PATH", "") + os.pathsep + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        e.update(env or {})
        p = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL,
                           timeout=timeout, env=e)
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return None, "", ""


def herdr_json(args, c=None):
    """Run `herdr <args>`; (result dict, error code). (None, None) when herdr cannot be asked at all."""
    exe = herdr_exe(c)
    if not exe:
        return None, None
    t = (c or {}).get("terminal") if isinstance((c or {}).get("terminal"), dict) else {}
    sock = os.path.expanduser(t.get("herdrSocket") or "")
    st, out, err = _run_quiet([exe] + list(args), env={"HERDR_SOCKET_PATH": sock} if sock else None)
    if st is None:
        return None, None
    for s in (out, err):
        try:
            obj = json.loads(s)
        except ValueError:
            continue
        if isinstance(obj, dict) and isinstance(obj.get("error"), dict):
            return None, str(obj["error"].get("code") or "error")
        if isinstance(obj, dict) and st == 0:
            return obj.get("result") if isinstance(obj.get("result"), dict) else {}, None
    return None, ("error" if st != 0 else None)


def pane_alive(backend, pane, c=None):
    """True/False when the pane is known to exist / be gone; None when it cannot be checked."""
    if not pane:
        return False
    if backend == "herdr":
        r, code = herdr_json(["pane", "get", pane], c)
        if r is not None:
            return True
        if code in ("pane_not_found", "not_found", "invalid_pane", "invalid_target"):
            return False
        return None
    if backend == "tmux":
        # DESKWIDGETS_DRY_RUN: tmux is not run (TmuxBackend only logs then), so the route does not depend on
        # whether this machine has tmux installed or a tmux server running (e.g. a CI runner with neither).
        if os.environ.get("DESKWIDGETS_DRY_RUN", "").strip().lower() in ("1", "true", "yes", "on"):
            return None
        exe = tmux_exe(c)
        if not exe:
            return None
        st, out, err = _run_quiet([exe, "display-message", "-p", "-t", pane, "#{pane_id}"])
        if st is None:
            return None
        return st == 0
    return None


SHELLS = ("sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "pwsh", "powershell", "cmd", "login")


def pane_claude(backend, pane, c=None):
    """True/False when the pane is known to hold / not hold a Claude session; None when it cannot be checked.
    herdr: the agent detected in the pane. tmux: Claude Code names its process after its version, so any
    foreground command that is not a plain shell counts."""
    if not pane:
        return False
    if backend == "herdr":
        r, code = herdr_json(["pane", "get", pane], c)
        if r is not None:
            p = r.get("pane") if isinstance(r.get("pane"), dict) else {}
            return p.get("agent") == "claude"
        return False if code in ("pane_not_found", "not_found", "invalid_pane", "invalid_target") else None
    if backend == "tmux":
        if os.environ.get("DESKWIDGETS_DRY_RUN", "").strip().lower() in ("1", "true", "yes", "on"):
            return None
        exe = tmux_exe(c)
        if not exe:
            return None
        st, out, _ = _run_quiet([exe, "display-message", "-p", "-t", pane, "#{pane_id} #{pane_current_command}"])
        if st is None:
            return None
        parts = out.split()
        if st != 0 or len(parts) < 2:
            return False
        return parts[1].lstrip("-").lower() not in SHELLS
    return None


def herdr_layout(c=None):
    """{"panes": {pane_id: tab_id}, "tabs": {tab_id: label}, "workspaces": {ws_id: label}} or None."""
    panes, _ = herdr_json(["pane", "list"], c)
    if panes is None:
        return None
    tabs, _ = herdr_json(["tab", "list"], c)
    wss, _ = herdr_json(["workspace", "list"], c)
    out = {"panes": {}, "tabs": {}, "workspaces": {}, "paneLabels": {}, "agents": {}}
    for p in panes.get("panes") or []:
        if isinstance(p, dict) and p.get("pane_id"):
            out["panes"][p["pane_id"]] = p.get("tab_id") or ""
            out["paneLabels"][p["pane_id"]] = str(p.get("label") or "")
            out["agents"][p["pane_id"]] = str(p.get("agent") or "")
    for t in (tabs or {}).get("tabs") or []:
        if isinstance(t, dict) and t.get("tab_id"):
            out["tabs"][t["tab_id"]] = str(t.get("label") or "")
    for w in (wss or {}).get("workspaces") or []:
        if isinstance(w, dict) and w.get("workspace_id"):
            out["workspaces"][w["workspace_id"]] = str(w.get("label") or "")
    return out


def _tmux_label(pane, c=None):
    exe = tmux_exe(c)
    if not exe:
        return ""
    st, out, _ = _run_quiet([exe, "display-message", "-p", "-t", pane, "#{session_name}:#{window_name}"])
    return out.strip() if st == 0 else ""


# Which sessions are PM sessions (same rules in Sources/PMSessions.swift PMRules):
# - pm.workspaces (default ["pm"], [] = any): a herdr pane in another workspace (stack/app/bot, where programmer
#   and github agents run) never counts, whatever its cwd or DESKWIDGETS_ROLE. A pane known to be in one of these
#   workspaces always counts: PM sessions `cd` into repos and worktrees.
# - DESKWIDGETS_ROLE=pm (recorded as "role": "pm") counts; any other role never does.
# - Only when the workspace is unknown (tmux, pm.workspaces []): pm.cwd (a path or a list), and the session cwd
#   must be EXACTLY one of them (every worktree lives below the home folder). Without pm.cwd: pm.acceptAllSessions.
DEFAULT_PM_WORKSPACES = ["pm"]
# - pm.tabs (default ["pm"], [] = off): a herdr pane in a tab with this label (or pane label "<ws>/pm") is the PM
#   session of its workspace (one PM per repo workspace: stack/pm, app/pm…) even when that workspace is not in
#   pm.workspaces. Other tabs of those workspaces (prog-1, github) still never count.
DEFAULT_PM_TABS = ["pm"]


def _str_list(v):
    if isinstance(v, str):
        v = [v]
    return [x.strip() for x in v if isinstance(x, str) and x.strip()] if isinstance(v, list) else []


def _real(p):
    return os.path.normcase(os.path.realpath(os.path.expanduser(p)))


def pm_rules(c=None):
    """{"cwds": [realpath…], "workspaces": [lowercase…] ([] = any), "acceptAll": bool} from config pm.*."""
    if c is None:
        try:
            c = load_config()
        except DeskError:
            c = {}
    pm = c.get("pm") if isinstance(c.get("pm"), dict) else {}
    ws = pm.get("workspaces", DEFAULT_PM_WORKSPACES)
    tabs = pm.get("tabs", DEFAULT_PM_TABS)
    return {"cwds": [_real(x) for x in _str_list(pm.get("cwd"))],
            "workspaces": [x.lower() for x in _str_list(ws)],
            "tabs": [x.lower() for x in _str_list(tabs)],
            "acceptAll": bool(pm.get("acceptAllSessions"))}


def pm_tab_ok(tab, rules, pane_label=""):
    """A herdr pane in a PM tab of a repo workspace: tab label one of pm.tabs (default ["pm"]), or a pane label
    "<workspace>/<pm tab>" (bash ~/.claude/herdr/setup-tim.sh names the PM pane of workspace stack "stack/pm")."""
    t = str(tab or "").strip().lower()
    if t and t in rules.get("tabs", []):
        return True
    pl = str(pane_label or "").strip().lower()
    return "/" in pl and pl.rsplit("/", 1)[1] in rules.get("tabs", [])


def pm_workspace_ok(name, rules):
    """False only when the workspace name is known and not one of pm.workspaces."""
    return not (name and rules["workspaces"] and str(name).strip().lower() not in rules["workspaces"])


def pm_workspace_listed(name, rules):
    """True when the workspace name is known and one of pm.workspaces."""
    return bool(name) and str(name).strip().lower() in rules["workspaces"]


def pm_cwd_ok(cwd, rules, role=""):
    if role:
        return role == "pm"
    if rules["cwds"]:
        return bool(cwd) and _real(cwd) in rules["cwds"]
    return rules["acceptAll"]


def pm_session_ok(s, rules):
    """A pm-sessions.json entry still counts as a PM session under the current rules?"""
    if s.get("backend", "herdr") == "herdr" and s.get("workspace") and pm_tab_ok(s.get("tab"), rules):
        return True                                  # "<ws>/pm" tab of a repo workspace
    if not pm_workspace_ok(s.get("workspace"), rules):
        return False
    if s.get("role") == "pm" or pm_workspace_listed(s.get("workspace"), rules):
        return True
    if rules["cwds"]:
        return pm_cwd_ok(s.get("cwd") or "", rules)
    return True             # recorded while the rules accepted it (acceptAllSessions / older entry)


def _sessions_valid(ss, rules):
    return [s for s in ss if isinstance(s, dict) and s.get("pane") and s.get("backend") in ROUTE_BACKENDS
            and pm_session_ok(s, rules)]


def sessions_read(c=None):
    """PM sessions, newest first. Entries that break the PM rules (agent panes, other workspaces, a cwd that is
    not exactly pm.cwd) are left out; the next session_touch drops them from the file."""
    d = load_or(sessions_path(), {})
    ss = d.get("sessions") if isinstance(d, dict) and isinstance(d.get("sessions"), list) else []
    return _sessions_valid(ss, pm_rules(c))


def session_label(s):
    """Short name for the UI: the herdr tab label, else the pane id."""
    if not isinstance(s, dict):
        return ""
    return str(s.get("tab") or s.get("pane") or "")


def _known_tab(origin):
    """The tab label already recorded for this pane (no herdr call)."""
    for s in sessions_read():
        if s.get("pane") == origin.get("pane") and s.get("backend") == origin.get("backend"):
            return s.get("tab") or ""
    return ""


def origin_tag(env=None):
    """Origin pane fields to store in a record ({} outside herdr/tmux): pane, backend, tab (if already known)."""
    o = origin_from_env(env)
    if not o:
        return {}
    t = {"pane": o["pane"], "paneBackend": o["backend"]}
    tab = _known_tab(o)
    if tab:
        t["tab"] = tab
    return t


def session_touch(origin, event, cwd="", session_id="", c=None, role="", workspace=""):
    """Mark a PM session as the active one (newest first); refresh tab labels and drop panes that are gone, and
    entries that are not PM sessions under the current rules (pm_session_ok)."""
    if not origin or not origin.get("pane") or origin.get("backend") not in ROUTE_BACKENDS:
        return None
    rules = pm_rules(c)
    lay = herdr_layout(c) if origin["backend"] == "herdr" or any(
        s.get("backend") == "herdr" for s in sessions_read()) else None
    tlabel = _tmux_label(origin["pane"], c) if origin["backend"] == "tmux" else ""
    with locked():
        d = load_or(sessions_path(), {})
        if not isinstance(d, dict):
            d = {}
        raw = [s for s in (d.get("sessions") if isinstance(d.get("sessions"), list) else [])
               if isinstance(s, dict) and s.get("pane") and s.get("backend") in ROUTE_BACKENDS]
        prev = next((s for s in raw if s["pane"] == origin["pane"] and s["backend"] == origin["backend"]), {})
        old = [s for s in raw if s is prev or pm_session_ok(s, rules)]
        e = dict(prev)
        e.update({"pane": origin["pane"], "backend": origin["backend"], "at": now_iso(), "event": event or ""})
        if role == "pm":
            e["role"] = "pm"
        else:
            e.pop("role", None)
        if workspace:
            e["workspace"] = workspace
        for k in ("tabId", "workspaceId"):
            if origin.get(k):
                e[k] = origin[k]
        if cwd:
            e["cwd"] = cwd
        if session_id:
            e["session"] = session_id
        if tlabel:
            e["tab"] = tlabel
        rest = [s for s in old if s is not prev]
        out = []
        for i, s in enumerate([e] + rest):
            if s["backend"] == "herdr" and lay is not None and s["pane"] in lay["panes"]:
                s = dict(s)
                tid = lay["panes"][s["pane"]] or s.get("tabId") or ""
                if tid:
                    s["tabId"] = tid
                    if lay["tabs"].get(tid):
                        s["tab"] = lay["tabs"][tid]
                wid = s.get("workspaceId") or (tid.split(":")[0] if ":" in tid else "")
                if wid and lay["workspaces"].get(wid):
                    s["workspaceId"] = wid
                    s["workspace"] = lay["workspaces"][wid]
            elif s["backend"] == "herdr" and lay is not None and i > 0:
                continue                                       # pane closed
            if i > 0 and not pm_session_ok(s, rules):
                continue                                       # workspace label now known: not a PM workspace
            out.append(s)
        d["sessions"] = out[:SESSIONS_LIMIT]
        write_atomic(sessions_path(), d)
    return out[0] if out else e


def sessions_prune(c=None, alive=None):
    """Drop sessions whose pane is gone (herdr pane list / tmux). Returns the remaining list."""
    alive = alive or (lambda b, p: pane_alive(b, p, c))
    ss = sessions_read(c)
    gone = [s for s in ss if alive(s["backend"], s["pane"]) is False]
    keys = set((s["backend"], s["pane"]) for s in gone)
    rules = pm_rules(c)
    with locked():
        d = load_or(sessions_path(), {})
        cur = d.get("sessions") if isinstance(d, dict) and isinstance(d.get("sessions"), list) else []
        keep = [s for s in _sessions_valid(cur, rules) if (s.get("backend"), s.get("pane")) not in keys]
        if len(keep) != len(cur):         # also drops entries that are not PM sessions (pm_session_ok)
            d = d if isinstance(d, dict) else {}
            d["sessions"] = keep
            write_atomic(sessions_path(), d)
    return [s for s in ss if (s["backend"], s["pane"]) not in keys]


# ---------------------------------------------------------------------------------------------------------
# PM per repo
#
# One PM session per repo (herdr: workspace "stack" with tab "pm"; tmux/other terminals: a pane or a session that
# works in the repo folder). When the owner of a task is gone, text about the task goes to the PM of the task's repo.
# Config per repo (all optional): repos[].pm = pane/target of that repo's PM ("pm:0.1" for tmux, "w2:p1" for herdr;
# terminal.backend herdr/tmux only), repos[].path = local folder of the repo (a PM session whose cwd is in it is that
# repo's PM), repos[].workspace = herdr workspace (default: the repo label). Same rules in Sources/PMSessions.swift
# RepoPM.

PR_REF = re.compile(r"(?<![\w/])(?:([A-Za-z][\w.-]*(?:/[\w.-]+)?)#|#)(\d{1,7})\b")


def repo_conf(c, repo):
    """{"pm","path","workspace"} for repo dict `repo` (from repos(c)): the raw repos[] entry, defaults filled."""
    raw = {}
    for r in c.get("repos", []) if isinstance(c.get("repos"), list) else []:
        if not isinstance(r, dict):
            continue
        n = str(r.get("name") or "").strip()
        if n.split("/")[-1].lower() == repo["name"].lower() and \
                str(r.get("label") or n.split("/")[-1]).strip().lower() == repo["label"].lower():
            raw = r
            break
    path_ = str(raw.get("path") or "").strip()
    return {"pm": str(raw.get("pm") or "").strip(), "path": _real(path_) if path_ else "",
            "workspace": str(raw.get("workspace") or repo["label"]).strip().lower()}


def task_repo(it, c):
    """The repo (repos(c) entry) task `it` belongs to, or None: field "repo", then the PR references in "pr" and in
    the task text ("stack#760"; "#760" = the default repo)."""
    if not isinstance(it, dict):
        return None
    if it.get("repo"):
        r = find_repo(c, str(it["repo"]).split("#")[0].strip())
        if r:
            return r
    default = eff(c)["default"]
    for f in ("pr", "task", "title"):
        v = it.get(f)
        for t in (v if isinstance(v, list) else [v]):
            for m in PR_REF.finditer(str(t or "")):
                r = find_repo(c, m.group(1)) if m.group(1) else (find_repo(c, default) if default else None)
                if r:
                    return r
    return None


def item_repo(iid, profile=None, c=None):
    """task_repo() of task `iid` (ids are strings: "81", "#81" and 81 all match); None when unknown."""
    iid = str(iid or "").lstrip("#").strip()
    if not iid:
        return None
    c = c if c is not None else load_config()
    try:
        items = audit_read(profile)["items"]
    except DeskError:
        return None
    return task_repo(next((i for i in items if str(i.get("id")) == iid), None), c)


def repo_pm_candidates(c, repo, sessions=None, lay=None):
    """Panes that may hold the PM of `repo`, best first: repos[].pm, recorded PM sessions in the repo folder or the
    repo's herdr workspace, herdr panes "<ws>/pm" (lay: herdr_layout(), False = do not ask herdr)."""
    e = eff(c)
    rc = repo_conf(c, repo)
    rules = pm_rules(c)
    out = []
    if rc["pm"] and e["backend"] in ROUTE_BACKENDS:
        out.append({"backend": e["backend"], "pane": rc["pm"], "tab": "", "via": "repos[].pm"})
    for s in (sessions if sessions is not None else sessions_read(c)):
        cwd = s.get("cwd") or ""
        if (rc["path"] and cwd and _inside(_real(cwd), rc["path"])) or \
                (str(s.get("workspace") or "").lower() == rc["workspace"] and pm_tab_ok(s.get("tab"), rules)):
            out.append({"backend": s["backend"], "pane": s["pane"], "tab": session_label(s), "via": "sesi"})
    if lay is None and (e["backend"] == "herdr" or any(x["backend"] == "herdr" for x in out)):
        lay = herdr_layout(c)
    if lay:
        wids = [w for w, l in lay["workspaces"].items() if l.strip().lower() == rc["workspace"]]
        for pane, tid in sorted(lay["panes"].items()):
            if (pane.split(":")[0] in wids or tid.split(":")[0] in wids) and \
                    pm_tab_ok(lay["tabs"].get(tid, ""), rules, lay.get("paneLabels", {}).get(pane, "")) and \
                    lay.get("agents", {}).get(pane) == "claude":
                out.append({"backend": "herdr", "pane": pane,
                            "tab": lay.get("paneLabels", {}).get(pane) or lay["tabs"].get(tid, ""), "via": "herdr"})
    seen, uniq = set(), []
    for x in out:
        if (x["backend"], x["pane"]) not in seen:
            seen.add((x["backend"], x["pane"]))
            uniq.append(x)
    return uniq


def repo_pm(c, repo, claude, skip=(), sessions=None, lay=None):
    """The first repo_pm_candidates() pane that still holds Claude (claude(b, p) not False), else None."""
    if not repo:
        return None
    for x in repo_pm_candidates(c, repo, sessions, lay):
        if x["pane"] not in skip and claude(x["backend"], x["pane"]) is not False:
            return x
    return None


def route(c=None, origin=None, pick=None, alive=None, owner=None, claude=None, repo=None, layout=None):
    """Where to send text. Returns {"backend","target","source","tab","note"}.

    `owner` (item_owner(): the text is about a task) wins over origin and pick while its pane still holds a
    Claude session; otherwise the other rules apply and `note` says why.

    `repo` (item_repo(): the repo of that task): when the owner is gone, the PM of that repo (repo_pm) gets the text.

    source: "owner", "repo" (PM of the task's repo), "origin" (the pane that asked: popup / message / prompt reply),
    "picked" (session chosen in the Prompt widget), "active" (PM session used last), "fixed" (terminal.follow =
    fixed), "config" (terminal.target, nothing recorded yet) or "none": terminal.target is a herdr/tmux pane that is
    gone and no live PM session is known; then "error" says so and nothing may be sent (never to a dead pane).
    `note` explains a fallback (origin pane gone). Backends that cannot check a pane (terminal, clipboard) always
    keep terminal.target.
    """
    c = c if c is not None else load_config()
    e = eff(c)
    alive = alive or (lambda b, p: pane_alive(b, p, c))
    claude = claude or (lambda b, p: pane_claude(b, p, c))
    lay = layout

    def find_pm(rp, skip=()):
        nonlocal lay
        if not rp:
            return None
        if lay is None:
            lay = (herdr_layout(c) or False) if e["backend"] == "herdr" or any(
                s.get("backend") == "herdr" for s in sessions_read(c)) else False
        return repo_pm(c, rp, claude, skip, lay=lay)

    def pm_name(rp, x):
        return "PM %s (%s)" % (rp["label"], x["tab"] or x["pane"])
    note = None
    gone = None
    if isinstance(owner, dict) and owner.get("pane") and (owner.get("backend") or "herdr") in ROUTE_BACKENDS:
        wb = owner.get("backend") or "herdr"
        if claude(wb, owner["pane"]) is not False:
            tab = next((session_label(s) for s in sessions_read(c) if s["pane"] == owner["pane"]), "")
            return {"backend": wb, "target": owner["pane"], "source": "owner",
                    "tab": tab or owner.get("tab") or "", "note": None}
        gone = "tab pemilik tugas %s sudah tidak berisi sesi Claude" % (
            ("%s (%s)" % (owner["tab"], owner["pane"])) if owner.get("tab") else owner["pane"])
        if isinstance(origin, dict) and origin.get("pane") == owner["pane"]:
            origin = None
        x = find_pm(repo, skip=(owner["pane"],))
        if x:
            return {"backend": x["backend"], "target": x["pane"], "source": "repo", "tab": x["tab"] or "",
                    "note": "%s — dikirim ke %s" % (gone, pm_name(repo, x))}
    if isinstance(origin, dict) and origin.get("pane"):
        ob = origin.get("backend") or origin.get("paneBackend") or "herdr"
        if ob in ROUTE_BACKENDS:
            if alive(ob, origin["pane"]) is not False:
                return {"backend": ob, "target": origin["pane"], "source": "origin",
                        "tab": origin.get("tab") or "",
                        "note": ("%s — dikirim ke %s" % (gone, origin.get("tab") or origin["pane"])) if gone else None}
            note = "pane asal %s sudah tidak ada" % (
                ("%s (%s)" % (origin["tab"], origin["pane"])) if origin.get("tab") else origin["pane"])
    note = "; ".join(x for x in (gone, note) if x) or None
    ss = sessions_read(c)
    cands = []
    if pick:
        cands += [("picked", s) for s in ss if s["pane"] == pick]
    if e["follow"] != "fixed" or not e["target"]:
        cands += [("active", s) for s in ss if s["pane"] != pick]
    for src, s in cands:
        if alive(s["backend"], s["pane"]) is False:
            continue
        r = {"backend": s["backend"], "target": s["pane"], "source": src, "tab": session_label(s), "note": None}
        if note:
            r["note"] = "%s — dikirim ke sesi aktif %s" % (note, session_label(s))
        return r
    if e["backend"] in ROUTE_BACKENDS and e["target"] and alive(e["backend"], e["target"]) is False:
        # terminal.target is a pane that is gone: never send there. A live PM session (even with follow fixed),
        # else the PM of the task's repo / the default repo, else an error.
        dead = "terminal.target %s sudah tidak ada" % e["target"]
        why = "; ".join(x for x in (note, dead) if x)
        tried = set(s["pane"] for _, s in cands)
        for s in ss:
            if s["pane"] in tried or alive(s["backend"], s["pane"]) is False:
                continue
            return {"backend": s["backend"], "target": s["pane"], "source": "active", "tab": session_label(s),
                    "note": "%s — dikirim ke sesi PM %s" % (why, session_label(s))}
        rp = repo or (find_repo(c, e["default"]) if e["default"] else None)
        x = find_pm(rp)
        if x:
            return {"backend": x["backend"], "target": x["pane"], "source": "repo", "tab": x["tab"] or "",
                    "note": "%s — dikirim ke %s" % (why, pm_name(rp, x))}
        err = "tidak ada sesi PM yang hidup%s (%s); pilih sesi di widget atau atur terminal.target" % (
            (" untuk repo %s" % rp["label"]) if rp else "", why)
        return {"backend": e["backend"], "target": "", "source": "none", "tab": "", "note": None, "error": err}
    r = {"backend": e["backend"], "target": e["target"], "source": "fixed" if e["follow"] == "fixed" else "config",
         "tab": "", "note": None}
    if note:
        r["note"] = "%s — dikirim ke terminal.target %s" % (note, e["target"] or "(kosong)")
    return r


# ---------------------------------------------------------------------------------------------------------
# Hook (Claude Code) → pm-hook-event.json

HOOK_MAX_AGE = 30 * 60


def hook_event_path():
    return path("pm-hook-event.json")


def _hook_log(msg):
    log = path("hook.log")
    try:
        if os.path.exists(log) and os.path.getsize(log) > 256 * 1024:
            os.replace(log, log + ".1")
        with open(log, "a", encoding="utf-8") as f:
            f.write("%s %s\n" % (now_iso(), msg))
    except OSError:
        pass


def _inside(child, parent):
    c = os.path.normcase(child)
    p = os.path.normcase(parent).rstrip("/\\")
    return c == p or c.startswith(p + os.sep) or c.startswith(p + "/")


HOOK_EVENTS_LIMIT = 10
# Hook events that make a session the active one (the user just typed in it, or it waits for the user).
ACTIVE_EVENTS = ("UserPromptSubmit", "Notification")


def hook_events(obj=None):
    """Open hook events, oldest first. pm-hook-event.json holds the newest event at the top level (the format
    older readers know) plus "events": one per session/pane, so popups of several PM sessions never mix."""
    if obj is None:
        obj = load_or(hook_event_path(), None)
    if not isinstance(obj, dict):
        return []
    evs = obj.get("events")
    if isinstance(evs, list):
        return [e for e in evs if isinstance(e, dict) and e.get("id")]
    return [obj] if obj.get("id") else []


def _hook_write(events):
    events = events[-HOOK_EVENTS_LIMIT:]
    if not events:
        with contextlib.suppress(OSError):
            os.remove(hook_event_path())
        return
    top = dict(events[-1])
    top["events"] = events
    write_atomic(hook_event_path(), top)


def _hook_matches(e, sid, pane):
    """A clear from session `sid` / pane `pane` closes this event?"""
    if sid and e.get("session"):
        return e["session"] == sid
    if pane and e.get("pane"):
        return e["pane"] == pane
    return True


def herdr_workspace_label(wid, c=None):
    """Label of herdr workspace `wid` ("pm", "stack", …); "" when unknown or herdr cannot be asked."""
    if not wid:
        return ""
    r, _ = herdr_json(["workspace", "list"], c)
    for w in (r or {}).get("workspaces") or []:
        if isinstance(w, dict) and w.get("workspace_id") == wid:
            return str(w.get("label") or "")
    return ""


def _herdr_pm_tab(origin, rules, c=None, lay=None):
    """The herdr pane `origin` sits in a PM tab (pm_tab_ok)?"""
    if not rules.get("tabs"):
        return False
    lay = lay if lay is not None else herdr_layout(c)
    if not lay:
        return False
    tid = lay["panes"].get(origin["pane"]) or origin.get("tabId") or ""
    return pm_tab_ok(lay["tabs"].get(tid, ""), rules, lay.get("paneLabels", {}).get(origin["pane"], ""))


def pm_session_check(origin, env, cwd, c=None):
    """(ok, reason, role, workspace label) for the session that runs a hook / notify (rules: pm_rules)."""
    rules = pm_rules(c)
    role = str(env.get("DESKWIDGETS_ROLE") or "").strip().lower()
    if role and role != "pm":
        return False, "DESKWIDGETS_ROLE=%s" % role, role, ""
    ws = ""
    if origin and origin.get("backend") == "herdr" and rules["workspaces"]:
        wid = origin.get("workspaceId") or (origin["pane"].split(":")[0] if ":" in origin["pane"] else "")
        ws = herdr_workspace_label(wid, c)
        if not pm_workspace_ok(ws, rules):
            if _herdr_pm_tab(origin, rules, c):
                return True, "", role, ws               # the PM tab of a repo workspace (stack/pm)
            return False, "workspace %s" % ws, role, ws
        if pm_workspace_listed(ws, rules):
            return True, "", role, ws
    if not pm_cwd_ok(cwd, rules, role):
        return False, ("cwd bukan pm.cwd" if rules["cwds"] else "pm.cwd kosong"), role, ws
    return True, "", role, ws


def hook(raw, clear=False, env=None, cwd=None):
    """Handle one Claude Code hook event (JSON text). Never raises; prints nothing."""
    env = os.environ if env is None else env
    ensure_dir()
    ev = hook_event_path()
    origin = origin_from_env(env)
    if clear and not os.path.exists(ev) and not origin:
        return
    try:
        h = json.loads(raw) if raw and raw.strip() else {}
    except ValueError:
        h = {}
    if not isinstance(h, dict):
        h = {}
    cwd = h.get("cwd") or cwd or os.getcwd()
    event = h.get("hook_event_name") or ""
    if event not in ACTIVE_EVENTS and not os.path.exists(ev):
        return                      # PostToolUse / Stop with no popup open: nothing to do (no herdr call)
    try:
        c = load_config()
    except DeskError:
        c = {}
    ok, why, role, ws = pm_session_check(origin, env, cwd, c)
    if not ok:
        _hook_log("abaikan %s dari %s (bukan sesi PM: %s)" % (event or "?", cwd, why))
        return
    sid = h.get("session_id") or ""
    msg = str(h.get("message") or "")
    typ = h.get("notification_type") or ""
    if event == "Notification" and not typ:
        l = msg.lower()
        typ = "permission_prompt" if "permission" in l else ("idle_prompt" if "waiting for your input" in l else "other")
    # Only a permission request is a popup. idle_prompt ("Claude is waiting for your input", sent a minute after
    # every answer) and other notifications are logged only, and do not make the session the active one.
    if event == "Notification" and typ != "permission_prompt":
        _hook_log("catat %s%s (tanpa popup): %s" % (typ, (" pane " + origin["pane"]) if origin else "", msg[:80]))
        return
    sess = None
    if origin and event in ACTIVE_EVENTS:
        try:
            sess = session_touch(origin, event, cwd, sid, c, role=role, workspace=ws)
        except Exception as e:  # never disturb the session
            _hook_log("sesi PM tidak tercatat: %s" % e)
    if clear or (event and event != "Notification"):
        if not os.path.exists(ev):
            return
        with locked():
            evs = hook_events()
            keep = [e for e in evs if not _hook_matches(e, sid, origin and origin["pane"])]
            if len(keep) != len(evs):
                _hook_write(keep)
                _hook_log("tutup popup (%s)%s" % (event or "clear", (" pane " + origin["pane"]) if origin else ""))
        return
    e = {"id": uuid.uuid4().hex[:12], "at": now_iso(), "type": typ, "message": msg, "cwd": cwd}
    if sid:
        e["session"] = sid
    if role == "pm":
        e["role"] = "pm"
    if ws:
        e["workspace"] = ws
    if origin:
        e["pane"] = origin["pane"]
        e["paneBackend"] = origin["backend"]
        tab = (sess or {}).get("tab") or _known_tab(origin)
        if tab:
            e["tab"] = tab
    with locked():
        evs = [x for x in hook_events() if not (
            (sid and x.get("session") == sid) or (origin and x.get("pane") == origin["pane"])
            or (not sid and not origin and not x.get("session") and not x.get("pane")))]
        _hook_write(evs + [e])
    _hook_log("popup %s%s: %s" % (typ, (" pane " + origin["pane"]) if origin else "", msg[:80]))


def hook_origin(d):
    """Origin of a hook event / dialog / message for route(): {"backend","pane","tab"} or None."""
    if not isinstance(d, dict) or not d.get("pane"):
        return None
    return {"backend": d.get("paneBackend") or "herdr", "pane": d["pane"], "tab": d.get("tab") or ""}


HOOK_SCREEN_TTL = 1.0             # seconds a pane read is reused (the web UI asks for /state often)
_hook_screens = {}                # (backend, pane) -> (time, screen or None)
_hook_answered = set()            # events answered from a popup: cleared once their pane shows no dialog
_hook_lock = threading.Lock()


def read_pane_screen(origin, c=None):
    """Bottom 40 lines of the pane a hook event came from (herdr/tmux), or None when it cannot be read.
    Dry run (tests, `--dry-run`) never runs herdr/tmux: None."""
    if not origin or origin.get("backend") not in ("herdr", "tmux"):
        return None
    if os.environ.get("DESKWIDGETS_DRY_RUN") == "1":
        return None
    key = (origin["backend"], origin["pane"])
    now = time.time()
    with _hook_lock:
        hit = _hook_screens.get(key)
        if hit and now - hit[0] < HOOK_SCREEN_TTL:
            return hit[1]
    from . import backends
    try:
        be = backends.for_route({"source": "origin", "backend": origin["backend"], "target": origin["pane"]}, c)
        out, err = be.read(40)
    except Exception:          # noqa: BLE001 - a broken herdr/tmux must not break the popup endpoints
        out, err = None, "read failed"
    screen = out if not err else None
    with _hook_lock:
        _hook_screens[key] = (now, screen)
    return screen


def hook_forget_screen(d):
    """Drop the cached screen of a popup's pane (after answering it) so the next read is fresh."""
    o = hook_origin(d)
    if o:
        with _hook_lock:
            _hook_screens.pop((o["backend"], o["pane"]), None)


def hook_mark_answered(event_id):
    with _hook_lock:
        _hook_answered.add(event_id)


def _hook_dialog_from(obj, can_send_keys, pending=0, screen=None):
    """The popup of one hook event. Claude Code sends permission_prompt for AskUserQuestion too, so the event alone
    does not say what is asked: `screen(origin)` reads the pane it came from (same rules as Swift
    PMDialogWatcher.resolveHook). A dialog on the screen → that dialog (question + real options, answered with keys in
    that pane); a readable screen without a dialog → None (already answered); unreadable / no pane → a neutral popup
    with no options (never a blind Enter)."""
    at = parse_iso(obj.get("at"))
    if not at or (datetime.datetime.now().astimezone() - at).total_seconds() >= HOOK_MAX_AGE:
        return None
    if not hook_is_permission(obj):
        return None             # idle_prompt and other notifications never pop up (older files may still hold one)
    msg = obj.get("message") or ""
    where = os.path.basename(str(obj.get("cwd") or "").rstrip("/\\")) or None
    # paneBackend must travel with the pane: hook_origin() takes a missing one as herdr, so a tmux popup would be
    # answered through herdr, or in another session when herdr says it has no such pane.
    base = {"id": obj["id"], "at": obj.get("at"), "pane": obj.get("pane") or None,
            "paneBackend": obj.get("paneBackend") or None, "tab": obj.get("tab") or None, "pending": pending}
    origin = hook_origin(obj)
    text = (screen or read_pane_screen)(origin) if origin else None
    if text is not None:
        from . import agents
        p = agents.parse_dialog(text)
        if not p:
            with _hook_lock:
                answered = obj["id"] in _hook_answered
                _hook_answered.discard(obj["id"])
            if answered:
                hook_clear(obj["id"])
            return None
        opts = [dict(o, id="opt-%d" % o["number"]) for o in p["options"]]
        other = any(o["isOther"] for o in opts)
        sig = "|".join([p["question"]] + p["tabs"] + [o["label"] for o in opts])
        return dict(base, key="%s:%x" % (obj["id"], zlib.crc32(sig.encode("utf-8"))), kind=p["kind"],
                    title=p["title"] or where, body=p["body"], tabs=p["tabs"], question=p["question"], options=opts,
                    cursor=p["cursor"], multiSelect=p["multiSelect"], fromScreen=True, fallback=False,
                    canCancel=True, canReply=other and not p["multiSelect"], answerInTerminal=p["multiSelect"])
    return dict(base, key=obj["id"], kind="permission", title=where, body=[], tabs=[], question=msg or None,
                options=[], cursor=1, multiSelect=False, fromScreen=False, fallback=True, canCancel=False,
                canReply=False, answerInTerminal=True)


def hook_is_permission(obj):
    """Only a permission request is a popup: type permission_prompt (an event without a type: "permission" in
    the message)."""
    typ = str(obj.get("type") or "")
    return typ == "permission_prompt" if typ else "permission" in str(obj.get("message") or "").lower()


def hook_dialog(can_send_keys, can_read=False, screen=None):
    """The PM popup from the newest open hook event (same rules as PMDialogWatcher), or None.
    The dialog carries its pane/tab; "pending" counts the other sessions still waiting."""
    try:
        c = load_config()
    except DeskError:
        c = {}
    mode = (c.get("pm") or {}).get("hookPopups", "auto") if isinstance(c.get("pm"), dict) else "auto"
    if mode == "off":
        return None
    # The web UI does not watch the terminal screen itself, so hook events are shown on every backend unless "off".
    live = hook_dialogs(can_send_keys, c, screen)
    if not live:
        return None
    d = live[-1]
    d["pending"] = len(live) - 1
    return d


def hook_dialogs(can_send_keys, c=None, screen=None):
    """Every open PM popup (one per session/pane), oldest first; [] when pm.hookPopups is "off"."""
    if c is None:
        try:
            c = load_config()
        except DeskError:
            c = {}
    if isinstance(c.get("pm"), dict) and c["pm"].get("hookPopups", "auto") == "off":
        return []
    rules = pm_rules(c)
    evs = [e for e in hook_events() if pm_session_ok(e, rules)][-6:]     # one pane read per event
    read = screen or (lambda o: read_pane_screen(o, c))
    return [d for d in (_hook_dialog_from(e, can_send_keys, screen=read) for e in evs) if d]


def hook_clear(event_id):
    with locked():
        evs = hook_events()
        keep = [e for e in evs if e.get("id") != event_id]
        if len(keep) != len(evs):
            _hook_write(keep)
            return True
    return False


# ---------------------------------------------------------------------------------------------------------
# Prompt (prompt-history.json, prompt-images/)

HISTORY_LIMIT = 12
MAX_IMAGES = 4
IMAGE_MAX_BYTES = 15 * 1024 * 1024


def prompt_prefix(item, template):
    t = (template or "").strip()
    if item:
        if "{item}" in t:
            return t.replace("{item}", item)
        return "#%s" % item if not t else "%s #%s" % (t, item)
    return t.replace(" #{item}", "").replace("#{item}", "").replace("{item}", "").strip()


def prompt_message(item, text, images=(), template=DEFAULT_PREFIX):
    body = (text or "").strip()
    head = prompt_prefix(item, template)
    lines = [body if not head else (head if not body else "%s %s" % (head, body))]
    lines += ["[gambar] %s" % p for p in images]
    return "\n".join(lines)


def images_dir():
    return path("prompt-images")


def image_kind(data):
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "png"
    if data[:3] == b"\xff\xd8\xff":
        return "jpg"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    if data[:2] == b"BM":
        return "bmp"
    return None


def image_save(data):
    """Store an uploaded image in prompt-images/ (same naming as the app); returns {name, path}."""
    if not data:
        raise DeskError("gambar kosong")
    if len(data) > IMAGE_MAX_BYTES:
        raise DeskError("gambar terlalu besar (maks. 15 MB)")
    ext = image_kind(data)
    if not ext:
        raise DeskError("bukan gambar PNG/JPEG/GIF/WebP/BMP")
    d = images_dir()
    os.makedirs(d, exist_ok=True)
    now = datetime.datetime.now()
    stem = now.strftime("%Y%m%d-%H%M%S-") + "%03d" % (now.microsecond // 1000)
    name = "%s.%s" % (stem, ext)
    n = 1
    while os.path.exists(os.path.join(d, name)):
        name = "%s-%d.%s" % (stem, n, ext)
        n += 1
    write_bytes_atomic(os.path.join(d, name), data)
    return {"name": name, "path": os.path.join(d, name)}


def image_path(name):
    """Absolute path of an image in prompt-images/ by its file name; None when the name is not safe."""
    if not name or "/" in name or "\\" in name or name.startswith(".") or not re.fullmatch(r"[A-Za-z0-9._-]+", name):
        return None
    p = os.path.join(images_dir(), name)
    return p if os.path.isfile(p) else None


def images_cleanup(days=7):
    limit = time.time() - days * 86400
    try:
        for n in os.listdir(images_dir()):
            p = os.path.join(images_dir(), n)
            with contextlib.suppress(OSError):
                if os.path.isfile(p) and os.path.getmtime(p) < limit:
                    os.remove(p)
    except OSError:
        pass


def history_path():
    return path("prompt-history.json")


def history_read():
    d = load_or(history_path(), [])
    return [e for e in d if isinstance(e, dict) and e.get("id")][:HISTORY_LIMIT] if isinstance(d, list) else []


def history_add(item, text, status, error=None, images=(), parent=None, pane=None, pane_backend=None, tab=None):
    """Insert a PromptHistoryEntry exactly like the app encodes it (UUID, ISO 8601 UTC). `pane` = the PM session
    the prompt went to (replies in the same conversation go back there)."""
    e = {"id": str(uuid.uuid4()).upper(), "date": utc_iso(), "text": text, "status": status}
    if pane:
        e["pane"] = pane
        e["paneBackend"] = pane_backend or "herdr"
        if tab:
            e["tab"] = tab
    if item:
        e["item"] = item
    if error:
        e["error"] = error
    if images:
        e["images"] = list(images)
    if parent:
        e["parent"] = parent
    with locked():
        h = load_or(history_path(), [])
        if not isinstance(h, list):
            h = []
        h.insert(0, e)
        del h[HISTORY_LIMIT:]
        write_text_atomic(history_path(), json.dumps(h, ensure_ascii=False, indent=2), suffix=".json")
    return e
