"""Terminal backends on the Python side (port of Sources/TerminalBackend.swift) + OS notifications.

- herdr     : `herdr agent prompt`, `herdr pane send-keys/send-text/read`
- tmux      : `tmux load-buffer -` (text on stdin) + `paste-buffer -p` (bracketed paste) + `send-keys Enter`,
              `capture-pane` to read. On Windows the same commands run as `wsl tmux …`.
- terminal  : Terminal.app / iTerm2 via AppleScript (macOS only); script on stdin, values as argv.
- clipboard : copy the text to the clipboard (pbcopy / wl-copy / xclip / xsel / clip.exe) and notify
              "text ready to paste"; works everywhere, answers nothing by itself.

No command ever goes through a shell: every call is an argument list, user text travels on stdin or as one argv
item. DESKWIDGETS_DRY_RUN=1 logs the commands to prompt-dryrun.log instead of running them.
"""

import os
import shutil
import subprocess
import sys
import time

from . import core


class Cmd(object):
    def __init__(self, exe, args, stdin=None, env=None, delay=0.0, stdin_bytes=None):
        self.exe = exe
        self.args = list(args)
        self.stdin = stdin
        self.stdin_bytes = stdin_bytes
        self.env = env or {}
        self.delay = delay

    def argv(self):
        return [self.exe] + self.args

    def describe(self):
        import re

        def q(s):
            return s if re.match(r"^[A-Za-z0-9_./:=@%+-]+$", s) else "'" + s.replace("'", "'\\''") + "'"
        line = " ".join(["%s=%s" % (k, q(v)) for k, v in sorted(self.env.items())] + [q(x) for x in self.argv()])
        if self.stdin is not None:
            line += " <<< " + q(self.stdin)
        elif self.stdin_bytes is not None:
            line += " <<< (%d bytes)" % len(self.stdin_bytes)
        return line

    def __repr__(self):
        return "Cmd(%s)" % self.describe()


def dry_run():
    return os.environ.get("DESKWIDGETS_DRY_RUN", "").strip().lower() in ("1", "true", "yes", "on")


def _env(extra):
    env = dict(os.environ)
    if core.platform_name() != "windows":
        env["PATH"] = (env.get("PATH", "") + ":" if env.get("PATH") else "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    env.update(extra)
    return env


def run(c, timeout=20):
    """Run one command. Returns (status, stdout, stderr); never raises."""
    try:
        data = c.stdin_bytes if c.stdin_bytes is not None else (c.stdin.encode("utf-8") if c.stdin is not None else None)
        p = subprocess.run(c.argv(), input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           stdin=None if data is not None else subprocess.DEVNULL,
                           env=_env(c.env), timeout=timeout)
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        return -2, "", "%s tidak merespons (%d dtk)" % (os.path.basename(c.exe), timeout)
    except OSError as e:
        return -1, "", "%s tidak bisa dijalankan: %s" % (os.path.basename(c.exe), e)


def error_message(status, out, err, tool):
    import json
    for s in (err, out):
        try:
            obj = json.loads(s)
            e = obj.get("error") if isinstance(obj, dict) else None
            if isinstance(e, dict):
                msg, code = e.get("message") or "", e.get("code") or ""
                return code if not msg else (msg if not code else "%s (%s)" % (msg, code))
        except ValueError:
            pass
    raw = err.strip()
    return raw[:200] if raw else "%s gagal (exit %s)" % (tool, status)


def _log_dry(c):
    line = "%s %s\n" % (core.utc_iso(), c.describe())
    try:
        core.ensure_dir()
        with open(core.path("prompt-dryrun.log"), "a", encoding="utf-8") as f:
            f.write(line)
    except OSError:
        pass


def paste_wrapped(text):
    return "\x1b[200~" + text + "\x1b[201~" if "\n" in text else text


KEYS = ("up", "down", "enter", "esc")


class Backend(object):
    kind = "?"
    can_read = False
    can_send_keys = False

    def __init__(self, target="", conf=None):
        self.target = target
        self.conf = conf or {}

    @property
    def tool(self):
        return self.kind

    @property
    def label(self):
        return "%s %s" % (self.kind, self.target)

    def problem(self):
        return None

    def send_commands(self, text):
        raise NotImplementedError

    def key_commands(self, keys):
        return []

    def literal_commands(self, text):
        return []

    def read_command(self, lines=40):
        return None

    def info(self):
        return {"kind": self.kind, "target": self.target, "label": self.label, "canRead": self.can_read,
                "canSendKeys": self.can_send_keys, "problem": self.problem(), "dryRun": dry_run()}

    def execute(self, cmds, timeout=20):
        p = self.problem()
        if p:
            return p
        dry = dry_run()
        for c in cmds:
            if dry:
                _log_dry(c)
            else:
                st, out, err = run(c, timeout)
                if st != 0:
                    return error_message(st, out, err, self.tool)
            if c.delay > 0 and not dry:
                time.sleep(c.delay)
        return None

    def send(self, text):
        """Send text + Enter. None = ok, else an error message."""
        return self.execute(self.send_commands(text))

    def send_keys(self, keys):
        if not self.can_send_keys:
            return "Backend %s tidak bisa mengirim tombol; jawab di terminal." % self.kind
        return self.execute(self.key_commands(keys), timeout=5)

    def send_literal(self, text):
        if not self.can_send_keys:
            return "Backend %s tidak bisa mengetik tanpa Enter; jawab di terminal." % self.kind
        return self.execute(self.literal_commands(text), timeout=5)

    def read(self, lines=40):
        p = self.problem()
        if p:
            return None, p
        c = self.read_command(lines)
        if c is None:
            return None, "backend %s tidak membaca layar" % self.kind
        st, out, err = run(c, 5)
        return (out, None) if st == 0 else (None, error_message(st, out, err, self.tool))


class HerdrBackend(Backend):
    kind = "herdr"
    can_read = True
    can_send_keys = True

    def __init__(self, target="", conf=None):
        Backend.__init__(self, target, conf)
        home = os.path.expanduser("~")
        t = self.conf
        self.exe = os.path.expanduser(t.get("herdrPath") or "") or next(
            (p for p in [home + "/.local/bin/herdr", "/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"]
             if os.access(p, os.X_OK)), shutil.which("herdr") or home + "/.local/bin/herdr")
        self.socket = os.path.expanduser(t.get("herdrSocket") or "") or os.environ.get("HERDR_SOCKET_PATH") \
            or os.path.join(home, ".config", "herdr", "herdr.sock")

    def problem(self):
        if not self.target:
            return "Target PM belum diatur: deskctl config set-backend herdr <pane|agent>"
        if not dry_run() and not os.access(self.exe, os.X_OK):
            return "herdr tidak ditemukan di %s (atur terminal.herdrPath)" % self.exe
        return None

    def _c(self, args, delay=0.0):
        return Cmd(self.exe, args, env={"HERDR_SOCKET_PATH": self.socket}, delay=delay)

    def send_commands(self, text):
        return [self._c(["agent", "prompt", self.target, text])]

    def key_commands(self, keys):
        return [self._c(["pane", "send-keys", self.target, k], delay=0.15) for k in keys]

    def literal_commands(self, text):
        return [self._c(["pane", "send-text", self.target, text])]

    def read_command(self, lines=40):
        return self._c(["pane", "read", self.target, "--lines", str(lines)])


class TmuxBackend(Backend):
    kind = "tmux"
    can_read = True
    can_send_keys = True

    def __init__(self, target="", conf=None, plat=None):
        Backend.__init__(self, target, conf)
        self.wsl = core.platform_name(plat) == "windows"
        if self.wsl:
            self.exe, self.pre = "wsl", ["tmux"]
        else:
            tp = os.path.expanduser(self.conf.get("tmuxPath") or "")
            self.exe = tp or next((p for p in ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
                                   if os.access(p, os.X_OK)), "tmux")
            self.pre = []
        self.app = self.conf.get("app") or ""
        self.buffer = "deskwidgets-%d" % os.getpid()

    @property
    def label(self):
        return ("wsl tmux %s" if self.wsl else "tmux %s") % self.target

    def problem(self):
        if not self.target:
            return "Target PM belum diatur: deskctl config set-backend tmux <session:window.pane>"
        if not dry_run():
            if "/" in self.exe and not os.access(self.exe, os.X_OK):
                return "tmux tidak ditemukan di %s (atur terminal.tmuxPath)" % self.exe
            if "/" not in self.exe and not shutil.which(self.exe):
                return "%s tidak ditemukan di PATH" % self.exe
        return None

    def _c(self, args, stdin=None, delay=0.0):
        return Cmd(self.exe, self.pre + args, stdin=stdin, delay=delay)

    def send_commands(self, text):
        # Text via stdin → tmux buffer → paste (bracketed, -p) → separate Enter.
        return [self._c(["load-buffer", "-b", self.buffer, "-"], stdin=text),
                self._c(["paste-buffer", "-p", "-d", "-b", self.buffer, "-t", self.target], delay=0.25),
                self._c(["send-keys", "-t", self.target, "Enter"])]

    def key_commands(self, keys):
        names = {"up": "Up", "down": "Down", "enter": "Enter", "esc": "Escape"}
        return [self._c(["send-keys", "-t", self.target, names[k]], delay=0.15) for k in keys]

    def literal_commands(self, text):
        return [self._c(["send-keys", "-t", self.target, "-l", "--", text])]

    def read_command(self, lines=40):
        return self._c(["capture-pane", "-p", "-J", "-t", self.target])


TERMINAL_FIND = '''
on findTab(spec)
    tell application "Terminal"
        if spec is "" then return selected tab of front window
        if spec starts with "/dev/" then
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is spec then return t
                end repeat
            end repeat
            error "Tab Terminal dengan tty " & spec & " tidak ditemukan"
        end if
        set AppleScript's text item delimiters to ":"
        set parts to text items of spec
        set AppleScript's text item delimiters to ""
        set w to window ((item 1 of parts) as integer)
        if (count of parts) > 1 then return tab ((item 2 of parts) as integer) of w
        return selected tab of w
    end tell
end findTab
'''

ITERM_FIND = '''
on findSession(spec)
    tell application "iTerm2"
        if spec is "" then return current session of current window
        if spec starts with "/dev/" then
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is spec then return s
                    end repeat
                end repeat
            end repeat
            error "Sesi iTerm2 dengan tty " & spec & " tidak ditemukan"
        end if
        set AppleScript's text item delimiters to ":"
        set parts to text items of spec
        set AppleScript's text item delimiters to ""
        set w to window ((item 1 of parts) as integer)
        if (count of parts) > 1 then return current session of tab ((item 2 of parts) as integer) of w
        return current session of w
    end tell
end findSession
'''


class AppleTerminalBackend(Backend):
    kind = "terminal"
    can_read = False

    def __init__(self, target="", conf=None):
        Backend.__init__(self, target, conf)
        self.app = self.conf.get("app") or "Terminal"
        self.iterm = self.app.lower().startswith("iterm")
        self.can_send_keys = self.iterm

    @property
    def tool(self):
        return "osascript"

    @property
    def label(self):
        return "%s %s" % ("iTerm2" if self.iterm else "Terminal", self.target or "front tab")

    def problem(self):
        if core.platform_name() != "darwin" and not dry_run():
            return "backend terminal (AppleScript) hanya ada di macOS; pakai tmux atau clipboard"
        return None

    @property
    def write_script(self):
        if self.iterm:
            return ITERM_FIND + '''
on run argv
    set s to my findSession(item 1 of argv)
    tell application "iTerm2"
        if item 3 of argv is "nl" then
            tell s to write text (item 2 of argv)
        else
            tell s to write text (item 2 of argv) newline no
        end if
    end tell
    return "ok"
end run
'''
        return TERMINAL_FIND + '''
on run argv
    set t to my findTab(item 1 of argv)
    tell application "Terminal" to do script (item 2 of argv) in t
    return "ok"
end run
'''

    def _osa(self, args, delay=0.0):
        # Script on stdin ("-"), values in argv: no user text ever becomes AppleScript code.
        return Cmd("/usr/bin/osascript", ["-"] + args, stdin=self.write_script, delay=delay)

    def send_commands(self, text):
        return [self._osa([self.target, paste_wrapped(text), "nl"])]

    def key_commands(self, keys):
        seq = {"up": "\x1b[A", "down": "\x1b[B", "enter": "\r", "esc": "\x1b"}
        return [self._osa([self.target, seq[k], "raw"], delay=0.15) for k in keys]

    def literal_commands(self, text):
        return [self._osa([self.target, text, "raw"])]


def clipboard_command(text, plat=None, env=None):
    """The command that puts `text` on the clipboard for this OS, or None when no tool is available."""
    env = os.environ if env is None else env
    p = core.platform_name(plat)
    if p == "darwin":
        return Cmd("pbcopy", [], stdin=text)
    if p == "windows":
        # clip.exe reads UTF-16 LE with a BOM as Unicode.
        return Cmd("clip", [], stdin_bytes=b"\xff\xfe" + text.encode("utf-16-le"))
    if env.get("WAYLAND_DISPLAY") and shutil.which("wl-copy"):
        return Cmd("wl-copy", [], stdin=text)
    if shutil.which("xclip"):
        return Cmd("xclip", ["-selection", "clipboard"], stdin=text)
    if shutil.which("xsel"):
        return Cmd("xsel", ["--clipboard", "--input"], stdin=text)
    if shutil.which("wl-copy"):
        return Cmd("wl-copy", [], stdin=text)
    if shutil.which("clip.exe"):  # WSL
        return Cmd("clip.exe", [], stdin_bytes=b"\xff\xfe" + text.encode("utf-16-le"))
    return None


class NoRouteBackend(Backend):
    """core.route() found no live PM session (terminal.target is a pane that is gone): every send fails with the
    reason instead of typing into a dead pane."""
    kind = "none"

    def __init__(self, error, conf=None):
        Backend.__init__(self, "", conf)
        self.error = error

    @property
    def label(self):
        return "tanpa sesi PM"

    def problem(self):
        return self.error

    def send_commands(self, text):
        return []

    def send_keys(self, keys):
        return self.error

    def send_literal(self, text):
        return self.error


class ClipboardBackend(Backend):
    kind = "clipboard"
    can_read = False
    can_send_keys = False

    @property
    def label(self):
        return "clipboard"

    def problem(self):
        if clipboard_command("x") is None and not dry_run():
            return "tidak ada alat clipboard (pasang wl-clipboard, xclip, atau xsel)"
        return None

    def send_commands(self, text):
        c = clipboard_command(text)
        return [c] if c else []

    def send(self, text):
        err = Backend.send(self, text)
        if err is None:
            notify_os("DeskWidgets", "Text copied — paste it into the PM terminal.")
        return err


def from_config(c=None):
    c = c if c is not None else core.load_config()
    e = core.eff(c)
    t = c.get("terminal") if isinstance(c.get("terminal"), dict) else {}
    kind = e["backend"]
    if kind == "tmux":
        return TmuxBackend(e["target"], t)
    if kind == "terminal":
        return AppleTerminalBackend(e["target"], t)
    if kind == "clipboard":
        return ClipboardBackend(e["target"], t)
    return HerdrBackend(e["target"], t)


def for_route(r, c=None):
    """Backend for a core.route() result: the routed pane on its own backend (herdr/tmux), else the config one."""
    c = c if c is not None else core.load_config()
    t = c.get("terminal") if isinstance(c.get("terminal"), dict) else {}
    if r and r.get("source") == "none":
        return NoRouteBackend(r.get("error") or "tidak ada sesi PM yang hidup", t)
    if not r or r.get("source") in ("fixed", "config"):
        return from_config(c)
    if r.get("backend") == "tmux":
        return TmuxBackend(r.get("target") or "", t)
    return HerdrBackend(r.get("target") or "", t)


def routed(c=None, origin=None, pick=None, item=None, profile=None):
    """(backend, route) for text going to a PM session; see core.route(). `item`: the task the text is about
    (it goes to the pane that owns the task); `profile`: whose task list that id belongs to."""
    c = c if c is not None else core.load_config()
    owner = core.item_owner(item, profile)
    repo = core.item_repo(item, profile, c) if item else None
    r = core.route(c, origin=origin, pick=pick, owner=owner, repo=repo)
    return for_route(r, c), r


def send_prompt(c, text, item=None, images=(), parent=None, pick=None, profile=None, tag=""):
    """Send a prompt to a PM session the way the Prompt widget does (routing, prefix, prompt-history.json).
    Returns (error or None, history entry, backend, route). Used by the web UI and the mobile API."""
    # A prompt about a task goes to the pane that owns it; else a reply in a conversation goes back to the pane of
    # its first prompt; else the active PM session.
    origin = None
    if parent:
        root = next((e for e in core.history_read() if e.get("id") == parent), None)
        origin = core.hook_origin(root)
    be, r = routed(c, origin=origin, pick=pick, item=item, profile=profile)
    # `tag` is read by the PM (e.g. "[HP · suara]") and is not part of the history entry.
    msg = core.prompt_message(item, "%s %s" % (tag, text.strip()) if tag else text, images, core.eff(c)["prefix"])
    err = be.send(msg)
    status = "gagal" if err else ("dry-run" if dry_run() else "terkirim")
    entry = core.history_add(item, text.strip(), status, err, images, parent,
                             pane=r["target"] if r["source"] not in ("fixed", "config", "none") else None,
                             pane_backend=r["backend"], tab=r.get("tab"))
    return err, entry, be, r


def _moves(d, number):
    """Arrow keys from the option under the cursor to option `number` (like pressing them one by one)."""
    cur = int(d.get("cursor") or 1)
    return (["down"] if number > cur else ["up"]) * abs(number - cur)


def answer_dialog(d, action, text="", item=None, profile=None, option=None):
    """Answer a PM popup in the session that asked (its pane, not terminal.target). Returns (error or None, route).

    - "choose": option `option` of a dialog read from the screen (arrows + Enter)
    - "allow" : Enter on the highlighted option of a permission dialog read from the screen
    - "cancel": Esc
    - "reply" : a dialog read from the screen with a "Type something" option: arrows to it, the text, Enter;
                otherwise the text as a message + Enter
    Only reply text about a task (`item`) may go to the task's owner; keys always go to the pane showing the
    prompt. The hook event is removed when sent (a dialog read from the screen: once its pane shows no dialog,
    so the next question of the same dialog still pops up)."""
    other = next((o for o in d.get("options") or [] if o.get("isOther")), None) if d.get("fromScreen") else None
    keys_only = action != "reply" or other is not None
    be, r = routed(origin=core.hook_origin(d), item=None if keys_only else item, profile=profile)
    if action == "choose":
        err = be.send_keys(_moves(d, int(option)) + ["enter"])
    elif action == "allow":
        err = be.send_keys(["enter"])
    elif action == "cancel":
        err = be.send_keys(["esc"])
    elif other is not None:
        err = (be.send_keys(_moves(d, other["number"])) if _moves(d, other["number"]) else None) \
            or be.send_literal(text) or be.send_keys(["enter"])
    else:
        err = be.send(text)
    if not err:
        if d.get("fromScreen"):
            core.hook_mark_answered(d["id"])
            core.hook_forget_screen(d)
        else:
            core.hook_clear(d["id"])
    return err, r


# ---------------------------------------------------------------------------------------------------------
# OS notifications

_listeners = []


def add_notify_listener(fn):
    _listeners.append(fn)


def remove_notify_listener(fn):
    if fn in _listeners:
        _listeners.remove(fn)


def notify_os(title, body, os_level=True):
    """Desktop notification: SSE `notify` event for the web UI / Tauri shell (always), plus macOS osascript
    or Linux notify-send. Windows is left to the Tauri shell."""
    for fn in list(_listeners):
        try:
            fn(title, body)
        except Exception:
            pass
    if not os_level or dry_run() or os.environ.get("DESKWIDGETS_NO_OS_NOTIFY") == "1":
        return
    p = core.platform_name()
    try:
        if p == "darwin":
            script = 'on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run\n'
            subprocess.Popen(["/usr/bin/osascript", "-", title, body], stdin=subprocess.PIPE,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).communicate(script.encode(), timeout=5)
        elif p == "linux" and shutil.which("notify-send"):
            subprocess.Popen(["notify-send", "--app-name=DeskWidgets", title, body],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        pass


if __name__ == "__main__":  # pragma: no cover
    sys.exit("not a script")
