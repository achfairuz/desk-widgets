"""The AI tools DeskWidgets can hand its MCP servers to, one class per configuration format.

A server in the DeskWidgets list is `{"type": "stdio", "command", "args", "env"}` or
`{"type": "http"|"sse", "url", "headers"}`; `render` turns that into the tool's own format and `normalize` reads it
back. Nothing here decides *which* servers may be touched: that is `mcp.py`."""

import json
import os
import shutil
import subprocess
import tempfile
import time

from . import core, mcp_toml

BACKUPS_KEPT = 5
# Keys written by DeskWidgets; everything else in an existing entry (timeout, trust, …) is kept on update.
OWN_KEYS = ("type", "command", "args", "env", "url", "httpUrl", "headers", "http_headers")


class TargetError(Exception):
    pass


def home():
    return os.environ.get("HOME") or os.path.expanduser("~")


def search_path():
    """Where `claude` / `codex` are looked up. The macOS app starts with a minimal PATH, so the usual install folders
    are added. DESKWIDGETS_MCP_PATH replaces the whole list (tests)."""
    override = os.environ.get("DESKWIDGETS_MCP_PATH")
    if override is not None:
        return override
    h = home()
    dirs = os.environ.get("PATH", "").split(os.pathsep)
    dirs += [os.path.join(h, ".local", "bin"), os.path.join(h, ".claude", "local"), os.path.join(h, ".npm-global", "bin"),
             "/opt/homebrew/bin", "/usr/local/bin"]
    return os.pathsep.join(d for i, d in enumerate(dirs) if d and d not in dirs[:i])


def which(name):
    return shutil.which(name, path=search_path())


def backup(target_id, src):
    """Copy of a config file before it is changed; the newest BACKUPS_KEPT per tool are kept (mode 600)."""
    if not os.path.isfile(src):
        return None
    folder = core.path("mcp-backups", target_id)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    stamp = "%s-%06d" % (time.strftime("%Y%m%d-%H%M%S"), int(time.time() * 1e6) % 1000000)
    dest = os.path.join(folder, "%s-%s" % (stamp, os.path.basename(src).lstrip(".")))
    with open(src, "rb") as f:
        data = f.read()
    fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    for old in sorted(os.listdir(folder))[:-BACKUPS_KEPT]:
        os.remove(os.path.join(folder, old))
    return dest


def write_config(p, text):
    """Atomic write that keeps the file's permissions (new files: 600, they may hold tokens) and follows symlinks."""
    real = os.path.realpath(p)
    folder = os.path.dirname(real)
    os.makedirs(folder, exist_ok=True)
    try:
        mode = os.stat(real).st_mode & 0o777
    except OSError:
        mode = 0o600
    fd, tmp = tempfile.mkstemp(dir=folder, prefix=".tmp-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
            f.write(text)
        os.chmod(tmp, mode)
        core._replace(tmp, real)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def _read(p):
    try:
        with open(p, encoding="utf-8", newline="") as f:
            return f.read()
    except FileNotFoundError:
        return None
    except (OSError, UnicodeDecodeError) as e:
        raise TargetError("tidak bisa membaca %s (%s)" % (p, type(e).__name__))


def _json_object(p, text):
    if text is None or not text.strip():
        return {}
    try:
        data = json.loads(text.lstrip("﻿"))
    except ValueError:
        raise TargetError("%s bukan JSON yang valid; tidak disentuh" % p)
    if not isinstance(data, dict) or not isinstance(data.get("mcpServers", {}), dict):
        raise TargetError("%s: format tidak dikenal; tidak disentuh" % p)
    return data


class Target(object):
    id = ""
    label = ""
    types = ("stdio", "http", "sse")
    default_remote = "http"     # type of a `url` entry that does not say

    def installed(self):
        raise NotImplementedError

    def path(self):
        raise NotImplementedError

    def read(self):
        """{name: raw entry} as configured now."""
        raise NotImplementedError

    def apply(self, changes, secrets=()):
        """changes: [(name, server or None to remove)]. Returns {name: error message} for the ones that failed."""
        raise NotImplementedError

    def render(self, server):
        if server["type"] == "stdio":
            out = {"command": server["command"], "args": list(server.get("args") or [])}
            if server.get("env"):
                out["env"] = dict(server["env"])
            return out
        out = {"url": server["url"]}
        if server.get("headers"):
            out["headers"] = dict(server["headers"])
        return out

    def normalize(self, raw):
        if not isinstance(raw, dict):
            return None
        if raw.get("command"):
            return {"type": "stdio", "command": str(raw["command"]), "args": [str(a) for a in raw.get("args") or []],
                    "env": {k: str(v) for k, v in (raw.get("env") or {}).items()}}
        url = raw.get("httpUrl") or raw.get("url")
        if not url:
            return None
        kind = str(raw.get("type") or "").lower()
        if raw.get("httpUrl") or kind in ("http", "streamable-http", "streamable_http"):
            kind = "http"
        elif kind != "sse":
            kind = self.default_remote
        headers = raw.get("headers") or raw.get("http_headers") or {}
        return {"type": kind, "url": str(url), "headers": {k: str(v) for k, v in headers.items()}}

    def same(self, raw, server):
        return self.normalize(raw) == self.normalize(self.render(server))

    def merged(self, old, server):
        out = {k: v for k, v in (old or {}).items() if k not in OWN_KEYS}
        out.update(self.render(server))
        return out


class JsonTarget(Target):
    """A JSON file with an `mcpServers` object."""

    def installed(self):
        return os.path.isdir(os.path.dirname(self.path()))

    def read(self):
        p = self.path()
        return dict(_json_object(p, _read(p)).get("mcpServers") or {})

    def apply(self, changes, secrets=()):
        p = self.path()
        data = _json_object(p, _read(p))
        servers = dict(data.get("mcpServers") or {})
        for name, server in changes:
            if server is None:
                servers.pop(name, None)
            else:
                servers[name] = self.merged(servers.get(name), server)
        data["mcpServers"] = servers
        backup(self.id, p)
        write_config(p, json.dumps(data, ensure_ascii=False, indent=2) + "\n")
        return {}


class ClaudeDesktop(JsonTarget):
    id = "claude-desktop"
    label = "Claude Desktop"
    types = ("stdio",)      # remote servers are added in the app (Connectors), not in this file

    def path(self):
        plat = core.platform_name()
        if plat == "darwin":
            base = os.path.join(home(), "Library", "Application Support")
        elif plat == "windows":
            base = os.environ.get("APPDATA") or os.path.join(home(), "AppData", "Roaming")
        else:
            base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(home(), ".config")
        return os.path.join(base, "Claude", "claude_desktop_config.json")


class Cursor(JsonTarget):
    id = "cursor"
    label = "Cursor"

    def path(self):
        return os.path.join(home(), ".cursor", "mcp.json")

    def normalize(self, raw):
        out = Target.normalize(self, raw)
        if out and out["type"] == "sse":    # Cursor picks the transport itself
            out["type"] = "http"
        return out


class Gemini(JsonTarget):
    id = "gemini"
    label = "Gemini CLI"
    default_remote = "sse"      # Gemini: `url` is SSE, `httpUrl` is streamable HTTP

    def path(self):
        return os.path.join(home(), ".gemini", "settings.json")

    def render(self, server):
        out = Target.render(self, server)
        if server["type"] == "http":
            out["httpUrl"] = out.pop("url")
        return out


class Codex(Target):
    id = "codex"
    label = "Codex"
    types = ("stdio", "http")

    def folder(self):
        return os.environ.get("CODEX_HOME") or os.path.join(home(), ".codex")

    def path(self):
        return os.path.join(self.folder(), "config.toml")

    def installed(self):
        return os.path.isdir(self.folder())

    def render(self, server):
        out = Target.render(self, server)
        if "headers" in out:
            out["http_headers"] = out.pop("headers")
        return out

    def read(self):
        p = self.path()
        try:
            return mcp_toml.servers((_read(p) or "").lstrip("﻿"))
        except mcp_toml.TomlError as e:
            raise TargetError("%s: %s; tidak disentuh" % (p, e))

    def apply(self, changes, secrets=()):
        p = self.path()
        text = _read(p) or ""
        bom = "﻿" if text.startswith("﻿") else ""
        new = text[len(bom):]
        failed = {}
        for name, server in changes:
            try:
                new = (mcp_toml.remove_server(new, name) if server is None
                       else mcp_toml.set_server(new, name, self.render(server)))
            except mcp_toml.TomlError as e:
                failed[name] = str(e)
        if bom + new != text:
            backup(self.id, p)
            write_config(p, bom + new)
        return failed


class ClaudeCode(Target):
    """Claude Code, user scope. ~/.claude.json is only read; every change goes through the `claude` CLI, because
    running sessions write that file too."""

    id = "claude"
    label = "Claude Code"
    default_remote = "http"

    def path(self):
        folder = os.environ.get("CLAUDE_CONFIG_DIR")
        return os.path.join(folder or home(), ".claude.json")

    def installed(self):
        return which("claude") is not None

    def read(self):
        p = self.path()
        return dict(_json_object(p, _read(p)).get("mcpServers") or {})

    def render(self, server):
        out = {"type": server["type"]}
        out.update(Target.render(self, server))
        return out

    def _run(self, args, secrets, stdin=None):
        env = dict(os.environ, PATH=search_path())
        try:
            r = subprocess.run([which("claude"), "mcp"] + args, input=stdin or "", env=env, cwd=home(),
                               capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
        except (OSError, subprocess.TimeoutExpired) as e:
            raise TargetError("claude mcp %s gagal (%s)" % (args[0], type(e).__name__))
        if r.returncode != 0:
            msg = (r.stderr or r.stdout or "").strip()
            for s in sorted(secrets, key=len, reverse=True):
                msg = msg.replace(json.dumps(s)[1:-1], "****").replace(s, "****")
            raise TargetError("claude mcp %s gagal: %s" % (args[0], " ".join(msg.split())[:300] or r.returncode))

    def _add(self, name, entry, secrets):
        # As an argument, the documented form: `claude` refuses "-" (stdin) inside a Claude Code session. A Windows
        # .cmd/.bat shim would let cmd.exe interpret the JSON, so only there it goes through stdin.
        text = json.dumps(entry, ensure_ascii=False)
        if (which("claude") or "").lower().endswith((".cmd", ".bat")):
            self._run(["add-json", "-s", "user", name, "-"], secrets, text)
        else:
            self._run(["add-json", "-s", "user", name, text], secrets)

    def apply(self, changes, secrets=()):
        failed = {}
        current = self.read()
        backup(self.id, self.path())
        for name, server in changes:
            old = current.get(name)
            try:
                if old is not None:
                    self._run(["remove", "-s", "user", name], secrets)
                if server is not None:
                    try:
                        self._add(name, self.merged(old, server), secrets)
                    except TargetError:
                        if old is not None:     # put the previous definition back
                            self._add(name, old, list(secrets) + _values(old))
                        raise
            except TargetError as e:
                failed[name] = str(e)
        return failed


def _values(entry):
    return [str(v) for k in ("env", "headers") for v in (entry.get(k) or {}).values() if str(v)]


def all_targets():
    return [ClaudeCode(), Codex(), ClaudeDesktop(), Cursor(), Gemini()]


ALIASES = {"claude": "claude", "claude-code": "claude", "codex": "codex", "claude-desktop": "claude-desktop",
           "desktop": "claude-desktop", "cursor": "cursor", "gemini": "gemini", "gemini-cli": "gemini"}
